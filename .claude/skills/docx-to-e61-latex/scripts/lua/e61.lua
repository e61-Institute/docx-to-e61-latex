--[[
e61.lua — pandoc Lua filter for docx-to-e61-latex.

Fixes the things pandoc's docx->latex writer gets wrong for this class (see
references/pandoc-recipe.md for why each of these is needed):

  1. Drops the leading front-matter blocks (title/author/key-points/JEL/
     acknowledgements) from the body — extract_frontmatter.py handles those
     separately, straight from the .docx, so leaving them here would emit
     them twice.
  2. Pairs each bare `\includegraphics` with its adjacent "Figure N: ..."
     caption paragraph and emits a real `figure` environment with a
     `\label{fig:N}`.
  3. Rewrites every pandoc Table into a booktabs `table`/`tabular` (no
     longtable, no minipage columns), folding a trailing "Note: ..." row in
     as the class's example table does.
  4. Rewrites "Figure N" / "Table N" prose mentions into `\Cref{fig:N}` /
     `\Cref{tab:N}` (or lowercase `\cref` when the sentence used lowercase),
     once a real label N has been assigned.

Boxes (`Boxx`/`summarybox`) and citations are NOT handled here — see
SKILL.md and resolve_citations.py respectively; there's no reliable docx-
native signal for "this paragraph is an e61 callout box", so that mapping
needs a semantic read of the document, not AST pattern-matching.

Every image is left flagged with a TODO comment above it: this filter has
no access to a project's source-chart directory, so figure *source*
resolution (finding the real chart file, converting SVG->PDF) is left to
resolve_figures.py, which runs on the output of this filter and either
fills in the TODO or leaves it for a human — see overleaf-gotchas.md.
]]

local stringify = pandoc.utils.stringify

-- ------------------------------------------------------------------
-- helpers
-- ------------------------------------------------------------------

-- Render a list of pandoc Inlines to a LaTeX string via pandoc's own writer,
-- so we inherit all its escaping/smart-quote/etc. behaviour instead of
-- reinventing it.
local function inlines_to_latex(inlines)
  local doc = pandoc.Pandoc({ pandoc.Plain(inlines) })
  local out = pandoc.write(doc, "latex")
  return (out:gsub("%s+$", ""))
end

local function blocks_to_latex(blocks)
  local doc = pandoc.Pandoc(blocks)
  local out = pandoc.write(doc, "latex")
  -- Collapse pandoc's --wrap=preserve line breaks within a single logical
  -- cell/note into plain spaces -- these end up inside a single LaTeX
  -- argument (a table cell, a \multicolumn note), where a raw newline is
  -- harmless but makes the generated .tex harder to read/diff.
  out = out:gsub("%s*\n%s*", " ")
  return (out:gsub("%s+$", ""))
end

-- Does this Para/Plain consist of exactly one Image (ignoring surrounding
-- whitespace)? Returns the Image inline if so.
local function sole_image(block)
  if block.t ~= "Para" and block.t ~= "Plain" then return nil end
  local found = nil
  for _, inl in ipairs(block.content) do
    if inl.t == "Image" then
      if found then return nil end -- more than one image, bail
      found = inl
    elseif inl.t ~= "Space" and inl.t ~= "SoftBreak" then
      return nil -- some other content mixed in with the image
    end
  end
  return found
end

-- Is this an empty/whitespace-only block? (pandoc sometimes leaves these
-- from blank Word paragraphs between a figure and its caption)
local function is_blank(block)
  if block.t ~= "Para" and block.t ~= "Plain" then return false end
  return #stringify(block.content):gsub("%s", "") == 0
end

-- Does this block's text look like "Figure 3: ..." / "Table 2 - ..." /
-- "Box 1 ..."? Returns (kind, number, rest) where kind is "Figure"/"Table"/"Box".
local function match_caption(block)
  if block.t ~= "Para" and block.t ~= "Plain" then return nil end
  local text = stringify(block.content)
  local kind, num, rest = text:match("^%s*(Figure)%s+(%d+)%s*[:%.%-–]?%s*(.*)$")
  if not kind then
    kind, num, rest = text:match("^%s*(Table)%s+(%d+)%s*[:%.%-–]?%s*(.*)$")
  end
  if not kind then
    kind, num, rest = text:match("^%s*(Box)%s+(%d+)%s*[:%.%-–]?%s*(.*)$")
  end
  if kind then return kind, num, rest end
  return nil
end

-- Does this block look like a table footnote, e.g. "Note: * p<0.1 ..." ?
local function match_table_note(block)
  if block.t ~= "Para" and block.t ~= "Plain" then return nil end
  local text = stringify(block.content)
  if text:match("^%s*[Nn]ote:") or text:match("^%s*%*+%s*p%s*[<>]") then
    return blocks_to_latex({ block })
  end
  return nil
end

-- ------------------------------------------------------------------
-- label bookkeeping — filled in as we walk the doc, consumed by the
-- second (Inlines) pass below to rewrite prose cross-references.
-- ------------------------------------------------------------------
local fig_labels = {} -- number-in-source-order -> "fig:N"
local tab_labels = {} -- number-in-source-order -> "tab:N"
local next_fig = 1
local next_tab = 1

-- One entry per figure, written out as JSON at the end so
-- resolve_figures.py can match each extracted raster's caption against a
-- source-chart directory without having to re-parse the generated .tex.
local figure_manifest = {}

local function json_escape(s)
  return (s:gsub('[%c"\\]', function(c)
    if c == '"' then return '\\"'
    elseif c == '\\' then return '\\\\'
    else return string.format('\\u%04x', string.byte(c)) end
  end))
end

local function write_figure_manifest(path)
  local parts = {}
  for _, entry in ipairs(figure_manifest) do
    table.insert(parts, string.format(
      '{"stem":"%s","caption":"%s","label":"%s"}',
      json_escape(entry.stem), json_escape(entry.caption), json_escape(entry.label)))
  end
  local f = io.open(path, "w")
  if f then
    f:write("[" .. table.concat(parts, ",") .. "]")
    f:close()
  else
    io.stderr:write("e61.lua: could not write figure manifest to " .. path .. "\n")
  end
end

-- ------------------------------------------------------------------
-- table -> booktabs tabular
-- ------------------------------------------------------------------

local function align_letter(align)
  if align == "AlignLeft" then return "l"
  elseif align == "AlignCenter" then return "c"
  elseif align == "AlignRight" then return "r"
  else return "l" end
end

-- Wrap a cell's rendered LaTeX with \num{}/\sym{} when it looks like a
-- plain number (optionally with trailing significance stars), so tables
-- match the siunitx conventions in template-macros.md §4.
local function dress_numeric(latex)
  local core, stars = latex:match("^(%-?[%d%.,]+%%?)(%**)$")
  if core then
    -- siunitx's `group-digits=integer` (set in the .cls) re-inserts
    -- thousands grouping for display -- \num{} expects clean digits, not
    -- Word's own comma-grouped "65,585" (which siunitx would otherwise
    -- misread as 65.585, comma-as-decimal-marker). Strip commas first and
    -- let siunitx regenerate the grouping, matching the class's own
    -- example table (`\num{65585}`, not `\num{65,585}`).
    local percent = core:match("%%$") and "%" or ""
    local digits = core:gsub(",", ""):gsub("%%$", "")
    if stars ~= "" then
      return "\\num{" .. digits .. percent .. "}\\sym{" .. stars .. "}"
    end
    return "\\num{" .. digits .. percent .. "}"
  end
  return latex
end

local function render_row(cells, colspecs)
  local parts = {}
  local col_i = 1
  for _, cell in ipairs(cells) do
    local latex = dress_numeric(blocks_to_latex(cell.contents))
    local span = cell.col_span or 1
    if span > 1 then
      local align = align_letter(cell.alignment ~= "AlignDefault" and cell.alignment
        or (colspecs[col_i] and colspecs[col_i][1]) or "AlignLeft")
      table.insert(parts, string.format("\\multicolumn{%d}{%s}{%s}", span, align, latex))
    else
      table.insert(parts, latex)
    end
    col_i = col_i + span
  end
  return table.concat(parts, " & ") .. " \\\\"
end

local function table_to_latex(tbl, caption_text, label, note_latex)
  local colspecs = tbl.colspecs
  local col_letters = {}
  for _, spec in ipairs(colspecs) do
    table.insert(col_letters, align_letter(spec[1]))
  end
  local colspec_str = table.concat(col_letters, "")

  local lines = {}
  table.insert(lines, "\\begin{table}[ht]")
  table.insert(lines, "\\centering")
  if caption_text then
    table.insert(lines, "\\caption{" .. caption_text .. "}")
  end
  if label then
    table.insert(lines, "\\label{" .. label .. "}")
  end
  table.insert(lines, "\\begin{tabular}{" .. colspec_str .. "}")
  table.insert(lines, "\\toprule")

  for _, headrow in ipairs(tbl.head.rows) do
    table.insert(lines, render_row(headrow.cells, colspecs))
  end
  table.insert(lines, "\\midrule")

  for _, body in ipairs(tbl.bodies) do
    for _, row in ipairs(body.body) do
      table.insert(lines, render_row(row.cells, colspecs))
    end
  end
  table.insert(lines, "\\bottomrule")

  if note_latex then
    local ncols = #colspecs
    table.insert(lines, string.format("\\multicolumn{%d}{l}{%s}\\\\", ncols, note_latex))
  end

  table.insert(lines, "\\end{tabular}")
  table.insert(lines, "\\end{table}")
  return table.concat(lines, "\n")
end

-- ------------------------------------------------------------------
-- main block-level pass
-- ------------------------------------------------------------------

local function process_blocks(blocks)
  -- Drop everything before the first *top-level* (level-1, i.e. \section)
  -- Header — that's front matter (title/author/key-points/JEL/
  -- acknowledgements, which are typically a level-2+ "Key points" heading
  -- or plain paragraphs), handled separately by extract_frontmatter.py.
  local first_header = nil
  for i, b in ipairs(blocks) do
    if b.t == "Header" and b.level == 1 then first_header = i; break end
  end
  local start = first_header or 1

  local out = {}
  local i = start
  while i <= #blocks do
    local b = blocks[i]

    -- ---- Figures ----
    local img = sole_image(b)
    if img then
      local caption_block, caption_idx, consumed_prev = nil, nil, false

      -- Prefer a caption immediately after (skipping one blank block).
      local j = i + 1
      if blocks[j] and is_blank(blocks[j]) then j = j + 1 end
      if blocks[j] then
        local kind = match_caption(blocks[j])
        if kind == "Figure" then caption_block = blocks[j]; caption_idx = j end
      end

      -- Otherwise a caption immediately before (already sitting in `out`).
      if not caption_block and #out > 0 then
        local kind = match_caption(out[#out])
        if kind == "Figure" then
          caption_block = out[#out]
          table.remove(out)
          consumed_prev = true
        end
      end

      local label = "fig:" .. tostring(next_fig)
      fig_labels[tostring(next_fig)] = label
      next_fig = next_fig + 1

      local caption_plain = nil
      local caption_text = "UNCAPTIONED FIGURE -- add a caption"
      if caption_block then
        local _, _, rest = match_caption(caption_block)
        caption_plain = rest
        -- rest is plain text pulled via stringify in match_caption; render it
        -- through pandoc's own writer so LaTeX specials get escaped.
        caption_text = inlines_to_latex({ pandoc.Str(rest) })
      end

      local basename = stringify(img.src):gsub("^.*[/\\]", "")
      -- Bare filename, no directory, no extension -- matches this class's
      -- convention (\graphicspath{{./figures/}}, \includegraphics{name}
      -- with no extension in research_note.tex) so resolve_figures.py can
      -- drop in whichever of figures/<name>.pdf or figures/<name>.png
      -- ends up being the right one without touching this .tex again.
      local src = basename:gsub("%.%w+$", "")

      table.insert(figure_manifest, {
        stem = src,
        caption = caption_plain or "",
        label = label,
      })

      table.insert(out, pandoc.RawBlock("latex",
        "% TODO(figure source): no source chart matched for '" .. basename .. "' -- "
        .. "using the embedded raster as a placeholder. Relink to the theme61 "
        .. "save_e61() output (converted to PDF) before publishing.\n"
        .. "\\begin{figure}[h]\n\\centering\n\\includegraphics[width=0.8\\textwidth]{"
        .. src .. "}\n\\caption{" .. caption_text .. "}\n\\label{" .. label .. "}\n"
        .. "\\end{figure}"))

      i = caption_idx and (caption_idx + 1) or (i + 1)
      goto continue
    end

    -- ---- Tables ----
    if b.t == "Table" then
      local caption_block, caption_idx = nil, nil
      local note_block, note_idx = nil, nil

      -- Look in a small forward window (table, [note], [caption] or
      -- table, [caption], [note] -- both orders occur in practice) and one
      -- block back, for caption/note paragraphs.
      for k = i + 1, math.min(i + 3, #blocks) do
        if not blocks[k] or is_blank(blocks[k]) then goto next_k end
        if not caption_block and match_caption(blocks[k]) == "Table" then
          caption_block = blocks[k]; caption_idx = k
        elseif not note_block and match_table_note(blocks[k]) then
          note_block = blocks[k]; note_idx = k
        else
          break -- first non-matching block ends the window
        end
        ::next_k::
      end
      if not caption_block and #out > 0 and match_caption(out[#out]) == "Table" then
        caption_block = out[#out]
        table.remove(out)
      end

      local label = "tab:" .. tostring(next_tab)
      tab_labels[tostring(next_tab)] = label
      next_tab = next_tab + 1

      local caption_text = nil
      if caption_block then
        local _, _, rest = match_caption(caption_block)
        caption_text = inlines_to_latex({ pandoc.Str(rest) })
      end
      local note_latex = note_block and match_table_note(note_block) or nil

      -- Merged cells, nested formatting, or an unusual column structure can
      -- all make the booktabs rewrite below throw -- fall back to pandoc's
      -- own (uglier but valid) longtable output with a loud TODO rather
      -- than let one malformed table abort the whole conversion. Flag it in
      -- the report as "target booktabs" is a should, not a compile
      -- requirement (see references/pandoc-recipe.md, point 3).
      local ok, rendered = pcall(table_to_latex, b, caption_text, label, note_latex)
      if not ok then
        io.stderr:write("e61.lua: table " .. label .. " did not round-trip to booktabs (" ..
          tostring(rendered) .. ") -- falling back to pandoc's default table output\n")
        rendered = "% TODO(table): this table did not convert cleanly to booktabs -- "
          .. "reformat by hand, see references/pandoc-recipe.md point 3.\n"
          .. blocks_to_latex({ b })
      end
      table.insert(out, pandoc.RawBlock("latex", rendered))

      -- Advance past whichever of caption/note we consumed (largest index).
      local last = i
      if caption_idx then last = math.max(last, caption_idx) end
      if note_idx then last = math.max(last, note_idx) end
      i = last + 1
      goto continue
    end

    table.insert(out, b)
    i = i + 1
    ::continue::
  end

  return out
end

-- ------------------------------------------------------------------
-- prose cross-reference rewrite: "Figure 3" / "figure 3" -> \Cref{fig:3} /
-- \cref{fig:3}, same for Table. Runs after process_blocks so fig_labels/
-- tab_labels are fully populated regardless of forward references.
-- ------------------------------------------------------------------

local function xref_inlines(inlines)
  local out = {}
  local i = 1
  while i <= #inlines do
    local a, b, c = inlines[i], inlines[i + 1], inlines[i + 2]
    local matched = false
    if a and a.t == "Str" and b and b.t == "Space" and c and c.t == "Str" then
      local prefix, word = a.text:match("^(%(?)(%a+)$")
      local num, suffix = c.text:match("^(%d+)([%.,%)%s]*)$")
      if word and num then
        local lower = word:lower()
        local labels, kind
        if lower == "figure" then labels, kind = fig_labels, "fig"
        elseif lower == "table" then labels, kind = tab_labels, "tab" end
        if labels and labels[num] then
          local macro = (word:sub(1,1) == word:sub(1,1):upper()) and "\\Cref" or "\\cref"
          if prefix ~= "" then table.insert(out, pandoc.Str(prefix)) end
          table.insert(out, pandoc.RawInline("latex", macro .. "{" .. labels[num] .. "}"))
          if suffix ~= "" then table.insert(out, pandoc.Str(suffix)) end
          i = i + 3
          matched = true
        end
      end
    end
    if not matched then
      table.insert(out, inlines[i])
      i = i + 1
    end
  end
  return out
end

return {
  {
    Pandoc = function(doc)
      doc.blocks = process_blocks(doc.blocks)
      write_figure_manifest(os.getenv("E61_FIGURE_MANIFEST") or "figures_manifest.json")
      return doc
    end
  },
  {
    Inlines = xref_inlines
  }
}
