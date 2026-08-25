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

-- Does this Para/Plain consist of two or more Images and nothing else
-- (ignoring whitespace)? Word authors commonly place related-but-distinct
-- charts side by side in one paragraph purely to save vertical space --
-- confirmed on a real note where two independent, differently-captioned
-- charts sat in a single paragraph like this. Returns a list of Image
-- inlines, or nil if this isn't that shape (including the single-image
-- case, which sole_image already handles).
local function multi_image(block)
  if block.t ~= "Para" and block.t ~= "Plain" then return nil end
  local found = {}
  for _, inl in ipairs(block.content) do
    if inl.t == "Image" then
      table.insert(found, inl)
    elseif inl.t ~= "Space" and inl.t ~= "SoftBreak" then
      return nil
    end
  end
  if #found >= 2 then return found end
  return nil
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
local next_box = 1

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

-- A plain l/c/r tabular column is horizontal mode -- a cell containing a
-- list, or more than one block (multiple paragraphs), needs its own
-- vertical-mode box or LaTeX fails outright ("Something's wrong--perhaps a
-- missing \item"), confirmed on a real note's policy-options table where a
-- cell held a bulleted list. Wrapping in \parbox sidesteps this regardless
-- of the column's own alignment spec.
local function cell_needs_parbox(cell)
  if #cell.contents > 1 then return true end
  local t = cell.contents[1] and cell.contents[1].t
  return t == "BulletList" or t == "OrderedList" or t == "DefinitionList" or t == "BlockQuote"
end

local function render_row(cells, colspecs)
  local parts = {}
  local col_i = 1
  for _, cell in ipairs(cells) do
    local latex = blocks_to_latex(cell.contents)
    if cell_needs_parbox(cell) then
      latex = "\\parbox[t]{4cm}{" .. latex .. "}"
    else
      latex = dress_numeric(latex)
    end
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

-- Max plain-text length seen in each column (attributing a spanned cell's
-- length to the span's first column -- an approximation, but fine for
-- deciding "is this column prose or short data").
local function max_col_text_len(tbl)
  local maxlen = {}
  for i = 1, #tbl.colspecs do maxlen[i] = 0 end
  local function scan_row(row)
    local col_i = 1
    for _, cell in ipairs(row.cells) do
      local len = #stringify(cell.contents)
      if maxlen[col_i] and len > maxlen[col_i] then maxlen[col_i] = len end
      col_i = col_i + (cell.col_span or 1)
    end
  end
  for _, row in ipairs(tbl.head.rows) do scan_row(row) end
  for _, body in ipairs(tbl.bodies) do
    for _, row in ipairs(body.body) do scan_row(row) end
  end
  return maxlen
end

local function table_to_latex(tbl, caption_text, label, note_latex)
  local colspecs = tbl.colspecs
  local col_letters = {}
  -- Plain l/c/r columns don't wrap -- fine for short numeric/text cells
  -- (the common case), but a table with genuinely long prose cells
  -- overflows the page outright (confirmed on a real note: a
  -- scenario-description table ran 678pt past the text width). Switch the
  -- whole table to wrapping p{} columns, sized proportionally to each
  -- column's longest cell, whenever any column looks like prose.
  local maxlen = max_col_text_len(tbl)
  local any_wide, total = false, 0
  for i = 1, #colspecs do
    if maxlen[i] > 20 then any_wide = true end
    total = total + math.max(maxlen[i], 1)
  end
  if any_wide then
    for i = 1, #colspecs do
      local frac = math.max(0.92 * (maxlen[i] / total), 0.08)
      table.insert(col_letters, string.format(">{\\raggedright\\arraybackslash}p{%.2f\\textwidth}", frac))
    end
  else
    for _, spec in ipairs(colspecs) do
      table.insert(col_letters, align_letter(spec[1]))
    end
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

local function process_blocks(blocks, meta_title)
  -- Drop the leading front-matter blocks (title/author/key-points/JEL/
  -- acknowledgements) -- extract_frontmatter.py handles those separately,
  -- straight from the .docx. Real drafts routinely have substantial
  -- un-headed intro prose before their first numbered section (confirmed
  -- converting a real note -- 13 paragraphs of genuine "Introduction" text
  -- got silently eaten when this used to cut at the first Header), so the
  -- cut point can't just be "the first level-1 Header". Instead,
  -- extract_frontmatter.py records the exact text of the last paragraph it
  -- consumed as front matter, and we drop blocks up to and including
  -- whichever one matches that text -- see that script's file-header
  -- comment for the full reasoning.
  local boundary_text = nil
  local boundary_path = os.getenv("E61_FRONTMATTER_BOUNDARY_FILE")
  if boundary_path then
    local f = io.open(boundary_path, "r")
    if f then
      local content = f:read("a")
      f:close()
      content = content:gsub("^%s+", ""):gsub("%s+$", "")
      if content ~= "" then boundary_text = content end
    end
  end

  -- A List block's items aren't top-level Para/Plain blocks in pandoc's
  -- AST, so if the boundary text is e.g. the last "Key points" bullet, it
  -- lives inside a BulletList/OrderedList item -- check those too. Since we
  -- can't split a list mid-item at this granularity (nor would we want to:
  -- every bullet in that list is front matter, already extracted), a match
  -- inside a list drops the *whole* list block.
  local function list_contains_text(list_block, text)
    for _, item in ipairs(list_block.content) do
      for _, itemblock in ipairs(item) do
        if (itemblock.t == "Para" or itemblock.t == "Plain") and stringify(itemblock.content) == text then
          return true
        end
      end
    end
    return false
  end

  local start = 1
  local found = false
  if boundary_text then
    for i, b in ipairs(blocks) do
      if (b.t == "Para" or b.t == "Plain" or b.t == "Header") and stringify(b.content) == boundary_text then
        start = i + 1
        found = true
        break
      elseif (b.t == "BulletList" or b.t == "OrderedList") and list_contains_text(b, boundary_text) then
        start = i + 1
        found = true
        break
      end
    end
  end
  if not found and boundary_text and meta_title and meta_title == boundary_text then
    -- pandoc's docx reader can promote a "Title"-styled paragraph straight
    -- into document metadata instead of leaving it as a body block at all
    -- (confirmed: happened for a real note whose only front matter was its
    -- title, with no subtitle/author/key-points/etc. to also match) -- if
    -- the whole front-matter zone was just that title, there is nothing
    -- left to drop, and start=1 (unchanged) is exactly correct, not a guess.
    found = true
  end
  if not found and boundary_text then
    -- Genuinely couldn't place it. Do NOT fall back to cutting at the first
    -- level-1 Header here -- that was the original bug this boundary-text
    -- approach replaced (it silently ate real body content on a real note
    -- with no heading before its first section). Defaulting to "drop
    -- nothing" risks the title/author appearing twice -- annoying and
    -- visible -- which is a far safer failure mode than invisibly losing
    -- real paragraphs, so that's the default here.
    io.stderr:write("e61.lua: could not find frontmatter boundary text in pandoc's parse or " ..
      "its metadata title -- not dropping any body blocks, so front matter may appear twice; " ..
      "check the body manually.\n")
  end

  local out = {}
  local i = start
  local in_appendix = false
  while i <= #blocks do
    local b = blocks[i]

    -- ---- Appendix marker ----
    -- Word has no "start the appendix here" feature a casual author would
    -- find, so some authors mark it by hand with a plain paragraph reading
    -- "Appendix: ..." or just "Appendix" -- confirmed on a real note that
    -- did exactly this (and referred forward to "the Appendix" in its own
    -- prose). Anchored to the start of the paragraph so it doesn't fire on
    -- prose that merely mentions "the Appendix" mid-sentence.
    if not in_appendix and (b.t == "Para" or b.t == "Plain") and stringify(b.content):match("^%s*Appendix%s*:?%s*.*$") then
      in_appendix = true
      table.insert(out, pandoc.RawBlock("latex",
        "% TODO(appendix): everything from here to the end of the document was moved into "
        .. "\\appendix based on a plain \"Appendix: ...\" marker paragraph in the source -- "
        .. "confirm this is really where it should start.\n\\appendix"))
      i = i + 1
      goto continue
    end

    -- Inside the appendix, this class uses lettered \chapter headings, not
    -- \section, for each top-level heading (see template-macros.md §7) --
    -- pandoc's own writer has one fixed heading-level mapping for the
    -- whole document, so a Header block can't just be left alone and
    -- expected to come out differently past this point; it has to be
    -- rewritten to raw LaTeX here instead.
    if in_appendix and b.t == "Header" and b.level == 1 then
      local title_latex = inlines_to_latex(b.content)
      table.insert(out, pandoc.RawBlock("latex", "\\chapter{" .. title_latex .. "}"))
      i = i + 1
      goto continue
    end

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

      -- Single-panel figures are centred at half the text width, not full
      -- width -- theme61 charts are designed at that scale. The caption
      -- must sit above the image (house style) and left-align against the
      -- image's own left edge, not the page's -- both requirements only
      -- work together if caption and image share one box (a minipage) of
      -- the figure's actual display width, since raggedright alone is
      -- relative to whatever width it's typeset in.
      table.insert(out, pandoc.RawBlock("latex",
        "% TODO(figure source): no source chart matched for '" .. basename .. "' -- "
        .. "using the embedded raster as a placeholder. Relink to the theme61 "
        .. "save_e61() output (converted to PDF) before publishing.\n"
        .. "\\begin{figure}[h]\n\\centering\n\\begin{minipage}{0.5\\textwidth}\n"
        .. "\\captionof{figure}{" .. caption_text .. "}\n\\label{" .. label .. "}\n"
        .. "\\centering\n\\includegraphics[width=\\linewidth]{" .. src .. "}\n"
        .. "\\end{minipage}\n\\end{figure}"))

      i = caption_idx and (caption_idx + 1) or (i + 1)
      goto continue
    end

    -- ---- Multi-image paragraphs (independent charts placed side by side)
    -- No adjacent-caption matching here: when this shape has occurred (a
    -- real note), none of the images had captions in the source at all, and
    -- there's no reliable way to tell which of N adjacent caption-shaped
    -- paragraphs (if any existed) belongs to which image. Each panel gets
    -- its own sequential fig label and a placeholder caption to fill in by
    -- hand, laid out with the class's own minipage pattern (see
    -- research_note.tex's "Additional coefficient graphs" appendix figure)
    -- rather than a true multi-panel subfigure, since these are typically
    -- independent charts the author placed together to save space, not
    -- panels of one figure.
    local imgs = multi_image(b)
    if imgs then
      local n = #imgs
      -- A 2-panel figure (the common case) should span the full text
      -- width, unlike a single-panel figure at half width -- 0.98/n per
      -- panel gets there with just enough gap between panels to read as
      -- separate figures rather than one.
      local width = string.format("%.2f", 0.98 / n)
      local panels = {}
      for _, img in ipairs(imgs) do
        local label = "fig:" .. tostring(next_fig)
        fig_labels[tostring(next_fig)] = label
        next_fig = next_fig + 1
        local basename = stringify(img.src):gsub("^.*[/\\]", "")
        local src = basename:gsub("%.%w+$", "")
        table.insert(figure_manifest, { stem = src, caption = "", label = label })
        -- Caption above the image (house style), left-aligned against the
        -- panel's own left edge -- both panel and caption share this
        -- minipage's width, same reasoning as the single-figure case above.
        table.insert(panels, "\\begin{minipage}{" .. width .. "\\textwidth}\n"
          .. "  \\captionof{figure}{UNCAPTIONED FIGURE -- add a caption}\n"
          .. "  \\label{" .. label .. "}\n"
          .. "  \\centering\n  \\includegraphics[width=\\linewidth]{" .. src .. "}\n"
          .. "\\end{minipage}")
      end
      table.insert(out, pandoc.RawBlock("latex",
        "% TODO(figure source): " .. n .. " charts placed side by side with no captions in "
        .. "the source -- each needs a source chart relinked (see resolve_figures.py) and a "
        .. "real caption written by hand.\n"
        .. "\\begin{figure}[htb]\n\\centering\n" .. table.concat(panels, "\n") .. "\n\\end{figure}"))
      i = i + 1
      goto continue
    end

    -- ---- Single-column "tables" that are actually a Boxx callout ----
    -- A common Word authoring trick for a bordered/shaded callout box is a
    -- single-cell table (Word has no plainer way to get a border+shading a
    -- casual author would find) -- confirmed on a real note where two
    -- distinct "Box N: ..." asides were both authored this way, each with
    -- a heading paragraph *inside* the table cell. Rendering that as a data
    -- table doesn't just look wrong, it doesn't compile: a heading command
    -- and multi-paragraph content (itemize, footnotes) can't survive being
    -- flattened into a single tabular cell. A genuine one-column data table
    -- is rare enough in practice that this heuristic is safe.
    if b.t == "Table" and #b.colspecs == 1 then
      local cell_blocks = {}
      local function add_row(row)
        for _, cell in ipairs(row.cells) do
          for _, blk in ipairs(cell.contents) do table.insert(cell_blocks, blk) end
        end
      end
      for _, row in ipairs(b.head.rows) do add_row(row) end
      for _, body in ipairs(b.bodies) do
        for _, row in ipairs(body.body) do add_row(row) end
      end

      local title_text, body_blocks = nil, {}
      for _, blk in ipairs(cell_blocks) do
        if not title_text and blk.t == "Header" then
          title_text = stringify(blk.content)
        else
          table.insert(body_blocks, blk)
        end
      end

      -- The Boxx macro itself prints "Box N: <title>" -- strip a
      -- "Box 1: "-style prefix from the extracted heading if present, so
      -- it doesn't end up doubled ("Box 1: Box 1: ...").
      local stripped_title = title_text
      if title_text then
        local rest = title_text:match("^%s*Box%s+%d+%s*[:%.%-–]?%s*(.*)$")
        stripped_title = rest or title_text
      end

      local label = "box:" .. tostring(next_box)
      next_box = next_box + 1
      local title_latex = stripped_title and inlines_to_latex({ pandoc.Str(stripped_title) }) or ""

      table.insert(out, pandoc.RawBlock("latex",
        "% TODO(box): converted from a single-cell Word table -- confirm this reads correctly as a Boxx callout.\n"
        .. "\\begin{Boxx}[label=" .. label .. "]{" .. title_latex .. "}"))
      for _, blk in ipairs(body_blocks) do table.insert(out, blk) end
      table.insert(out, pandoc.RawBlock("latex", "\\end{Boxx}"))

      i = i + 1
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
      local meta_title = doc.meta and doc.meta.title and stringify(doc.meta.title) or nil
      doc.blocks = process_blocks(doc.blocks, meta_title)
      write_figure_manifest(os.getenv("E61_FIGURE_MANIFEST") or "figures_manifest.json")
      return doc
    end
  },
  {
    Inlines = xref_inlines
  }
}
