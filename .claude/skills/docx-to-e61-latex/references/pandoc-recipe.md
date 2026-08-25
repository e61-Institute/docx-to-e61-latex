# Pandoc recipe

## What pandoc already does correctly, unassisted

Verified against pandoc 3.1.3 (`pandoc -f docx -t latex`) on a synthetic test draft:

- **Special characters** — `% & _ $ #` are auto-escaped (`\%`, `\&`, `\_`, `\$`, `\#`).
  Don't add an extra escaping pass; if you do, you'll double-escape pandoc's output.
- **Smart quotes / en-dashes** — curly quotes become `` `` '' `` and en-dashes become
  `--` automatically (this is pandoc's `smart` extension, on by default for docx input).
- **Headings** — Word "Heading 1..4" → `\section`/`\subsection`/`\subsubsection`/
  `\paragraph` respectively (pandoc's default level mapping when no `--top-level-division`
  is given). This lines up with this class's heading levels (§6 of `template-macros.md`)
  with no extra flag needed — do **not** pass `--top-level-division=chapter` or `part`,
  it would push H1 to `\chapter`, which this class doesn't use in the body.
- **Emphasis, footnotes, plain lists, OMML equations** — round-trip cleanly to
  `\textbf`/`\textit`, `\footnote{}`, `itemize`/`enumerate`, and native LaTeX math.

## What it gets wrong (and the filter fixes)

Confirmed by running the baseline conversion (no filter) on a test draft:

1. **Title-page fields are inert body text.** A Word "Title" style paragraph comes out
   as a bare, untagged paragraph — not even wrapped in a heading command. Author/date/
   JEL/acknowledgement lines are indistinguishable from body prose to pandoc. This is why
   front matter is handled by `extract_frontmatter.py` reading the **raw .docx** directly
   (via `python-docx`), never by asking pandoc to do it — see that script and
   `template-macros.md` §1.

2. **Images are bare `\includegraphics`, never a `figure` environment.** Pandoc does not
   pair an image with a following/preceding caption-like paragraph — even a genuine Word
   "Caption"-styled paragraph comes through as a separate plain paragraph. The lua filter
   (`lua/e61.lua`) does this pairing itself: it looks for a `Para` block that is (a)
   immediately before or after an `Image`-only paragraph, and (b) starts with
   `Figure`/`Table`/`Box` + a number + a colon/dash, in bold or a Caption-ish style name.
   It strips that numbering prefix (the class's caption macro re-adds "Figure N:") and
   emits a proper figure with the caption **above** the image (house style) inside a
   minipage sized to the figure's actual display width, so the caption's left edge lines
   up with the image's rather than the page's — single-panel figures are centred at half
   the text width (theme61 charts are designed at that scale), while a paragraph with two
   or more images placed side by side (independent charts an author placed together to
   save space, not panels of one figure) spans close to the full text width, one minipage
   per image, each with its own sequential label and caption.

3. **Tables default to `longtable` with fragile `minipage` columns.** Every column comes
   out as `>{\raggedright\arraybackslash}p{...}`, and a merged header cell becomes
   `\multicolumn{2}{l@{}}{\begin{minipage}...}` — visually close to Word's grid but not
   `booktabs`, and prone to breaking on nested formatting. The filter rewrites every
   `Table` block from the pandoc AST into a plain `table`/`tabular` with
   `\toprule`/`\midrule`/`\bottomrule`, `\multicolumn` for genuine merges, `\num{}` around
   numeric-looking cells, and `\sym{}` around trailing significance stars (`*`, `**`,
   `***`). A note paragraph immediately following the table (e.g. "Note: * p<0.1...") is
   folded into the table as a `\multicolumn{n}{l}{...}` footer row, matching the
   `research_note.tex` example table, rather than left as a stray paragraph after it.
   Plain non-wrapping `l`/`c`/`r` columns are fine for short numeric/text cells (the
   common case), but a table with genuinely long prose cells overflows the page outright
   with them — confirmed on a real note where a scenario-description table ran 678pt past
   the text width. Whenever any column's longest cell exceeds ~20 characters, the whole
   table switches to wrapping `>{\raggedright\arraybackslash}p{width}` columns instead,
   sized proportionally to each column's longest cell. A single-column table (one cell per
   row) is treated as a `Boxx` callout instead of a data table — see `SKILL.md`'s box
   handling — since that's a common Word trick for a bordered/shaded box, and a genuine
   one-column data table is rare enough that the heuristic is safe.
   A table nested inside a `Boxx` (i.e. inside another table's cell) is **not**
   re-processed by this pass — it falls through as pandoc's own raw `longtable` output,
   which is why `assets/main.tex` loads `longtable` even though the `.cls` doesn't: without
   it, that fallback fails to compile outright rather than just looking different from the
   rest of the note's tables.

4. **Cross-reference prose is dead text.** "Figure 1 shows...", "(Figure 2)", "see Table 1"
   survive as literal numerals with no link to the actual float. The filter runs a second
   pass over every inline run in the document, after all figures/tables/boxes have been
   assigned labels in reading order, and rewrites `Figure <n>` / `Table <n>` → `\Cref{fig:n}`
   / `\Cref{tab:n}`, and `Box <n>` → `Box~\ref{box:n}` (cleveref doesn't know the `Boxx`
   tcolorbox counter — confirmed by test-compiling `\Cref{box:...}`, which raises "Cref
   reference format for label type `tcb@cnt@Boxx' undefined"). Only numerals that match an
   actual assigned label are rewritten; anything else (e.g. "the third quarter of 2024",
   a genuine prose number, or a reference to a figure in a *different* document) is left
   as plain text rather than guessed at.

5. **Citations degrade to plain parenthetical text, with no field metadata.** A Word/
   Zotero `CITATION` field's cached display text (e.g. `(Fitzgerald, 2020)`) is exactly
   what pandoc emits — confirmed by round-tripping a real `ADDIN ZOTERO_ITEM` field
   through pandoc; the field code itself is silently discarded and only the display text
   survives. There is no reconstructible key at this stage. `resolve_citations.py`
   pattern-matches `(Surname, Year)`/`(Surname Year)`-shaped text against the author/year
   of every entry in the project's `.bib` and replaces confident, *unambiguous* matches
   with `\parencite{key}`; everything else is left as plain text and listed in the
   conversion report for a human to resolve — never guess a key from a name+year alone
   when the `.bib` has zero or multiple candidates.

## Exact invocation

```bash
pandoc -f docx -t latex \
    --lua-filter=lua/e61.lua \
    --wrap=preserve \
    --extract-media=media \
    -o body_raw.tex \
    "$INPUT_DOCX"
```

- `--extract-media=media` dumps every embedded image as a file under `media/media/*`
  (pandoc's own nesting) — these are the **rasters to relink away from**, never ship them
  as final figures (see `overleaf-gotchas.md`).
- `--wrap=preserve` keeps line breaks close to the source, which makes diffing the
  generated `.tex` against the Word draft easier when reviewing.
- Do not pass `--standalone` — the output is a body fragment `\input{}`-ed into
  `assets/main.tex`, not a full document (that skeleton already has the `\documentclass`,
  front matter, and `\begin{document}`/`\end{document}`).
- Do not add `--biblatex`/`--citeproc` — citation handling here is deliberately its own
  pass (`resolve_citations.py`) working against this project's `.bib`, not pandoc's
  generic citeproc pipeline, because the whole problem is that the Word fields carry no
  usable citation key for citeproc to resolve in the first place.

Run `pandoc -f docx -t latex -o /tmp/baseline.tex "$INPUT_DOCX"` (no filter) once at the
start of every conversion and keep it around — it's the fastest way to spot anything the
filter mis-handled, by diffing filtered vs. unfiltered output.
