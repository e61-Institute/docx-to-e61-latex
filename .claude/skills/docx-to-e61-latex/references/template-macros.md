# `e61-research-note.cls` macro inventory

Derived from `e61-research-note.cls` (built on `book`, compiled with **XeLaTeX only** —
fonts are loaded directly via `fontspec` from `./fonts/`). This file is the source of
truth for the conversion skill: every structural element pandoc produces must map to
something in this list, not to generic `article`-class LaTeX.

Numbering: figures/tables/equations/footnotes run continuously (`1, 2, 3, ...`) through
the main body; chapters are unused/unnumbered in the body. `\appendix` switches to
lettered chapters (`A`, `B`, ...) with figures/tables renumbered per-chapter (`A.1`, `A.2`).

## 1. Front matter (set before `\maketitle`, inside the preamble/top of `document`)

All of these are plain `\def`/`\newcommand` macros that stash a value for `\maketitle`
to typeset into the title-page banner. **None of them are optional in practice** except
`\NoteNumber` — pandoc will never produce these, they must come from a semantic
extraction pass over page one of the Word draft.

| Macro | Arg | Required? | Notes |
|---|---|---|---|
| `\title{...}` | 1, body text | **required** (native LaTeX/book command) | Rendered `\MakeUppercase`'d in the banner. Keep short — it's set in a 20pt display font in a 155mm-wide box. |
| `\SubTitle{...}` | 1 | **required** | e.g. `e61 Research Note \textbar\ 22 November 2024`. Freeform text, shown top-left of the banner above the title. |
| `\NoteNumber{...}` | 1 | optional (default: blank, prints nothing) | e.g. `2025-03`. Appended to `\SubTitle` as `\ |\ No.~<n>`. If the Word draft has no note number, leave unset rather than guessing — do **not** fabricate one. |
| `\author{...}` | 1, body text | **required** (native LaTeX/book command) | Single field — multiple authors go in one `\author{}` call, e.g. `Jane Smith and John Doe`, joined however the draft joins them (comma list, "and", etc.) |
| `\maketitle` | none | **required**, called once, immediately after front matter is set | Draws the green banner (logo/subtitle/title/author) via absolute TikZ nodes, then switches to the `e61-research-note` page style for the rest of the note. Must come after `\title`/`\SubTitle`/`\NoteNumber`/`\author` are all set. |

There is **no dedicated abstract macro** — abstracts/key-points in e61 notes go in
`summarybox` (see §2), immediately after `\maketitle`. There is **no JEL-code macro** and
**no acknowledgements/disclaimer macro** in this `.cls`; those are set as plain body text
(the class does not special-case them). Convention for the extraction pass:
- Key-points / "we find that" box → `summarybox` (§2).
- JEL codes → a short line of body text right after the summary box (e.g. `\textbf{JEL codes:} D14, G51`), not a macro.
- Acknowledgements / disclaimer → a `\footnote` off the title (attach to the author name or
  the first heading) or a short italicised paragraph before the first section — match
  whatever placement the source note uses; flag it in the conversion report either way
  since there's no canonical macro for reviewers to check against.

Document class + preamble boilerplate every note needs (from `research_note.tex`), not
macros but required setup:
```latex
\documentclass[10pt,openany,leqno]{e61-research-note}
\usepackage{prettyneq}          % fixes \neq spacing — always include if the note has any math
\pagestyle{e61-research-note}
\renewcommand*{\bibfont}{\small}
\addbibresource{references.bib}
```
compiled with `xelatex` (via `latexmk -xelatex`), never `pdflatex`.

## 2. Boxed content (body)

| Environment | Args | Required? | Purpose |
|---|---|---|---|
| `\begin{summarybox}[tcolorbox-opts] ... \end{summarybox}` | 1 optional (raw tcolorbox key-values, almost never needed) | used once, right after `\maketitle` | Untitled shaded box (grey background) for the "key findings" / abstract summary. Body is usually a short intro sentence + a plain `itemize` list. `research_note.tex` locally loosens the itemize spacing inside the box (`\setlist[itemize,1]{...}` + `\setstretch{1}`) — copy that pattern, don't invent new spacing. |
| `\begin{Boxx}[label=...]{Title text} ... \end{Boxx}` | 1 optional (tcolorbox opts, put `label=box:foo` here), 1 required (title, may be empty `{}` for just "Box N") | as needed | Titled, outlined, **auto-numbered** box ("Box 1", "Box 2", ...) via its own `tcbcounter`. Reference with `\ref{box:foo}` (no `\Cref` support for boxes — the type name isn't registered with `cleveref`; write "Box~\ref{box:foo}" by hand). |

## 3. Cross-references

Figures/tables/equations use the standard LaTeX counters (`\thefigure`, `\thetable`,
`\theequation`), so `\label{fig:...}` / `\label{tab:...}` / `\label{eq:...}` work
out of the box with `\ref{}`. **The `.cls` does not load `cleveref`** — if the
converted note should use `\Cref{fig:...}` (recommended so "Figure 3" text tracks
automatically and pandoc's dead cross-ref prose gets replaced with something live),
add `\usepackage{cleveref}` to the generated preamble (after `hyperref`, which the
class already loads — cleveref requires hyperref to be loaded first, which it is).
Boxes and appendix sections use plain `\ref{}` regardless (see §2, §7).

Label prefix convention to keep consistent: `fig:`, `tab:`, `eq:`, `box:`, `app:` (for
appendix section labels, see `\label{app:regs}` in `research_note.tex`).

## 4. Figures & tables (body)

Standard `graphicx`-based `figure`/`table` floats — nothing custom here except caption
styling, which is set globally and should **not** be overridden per-figure:

- Captions: bold, 10pt, left-aligned (`raggedright`) for figures, centred for tables,
  label separator is a colon (e.g. **Figure 1:** ...). This matches theme61's
  left-aligned chart titles — don't add `\centering` to figure captions.
- `\graphicspath{{./figures/}}` is set by the class — all `\includegraphics` calls use a
  bare filename (or filename relative to `figures/`), never an absolute/`.. /` path.
- `booktabs` is loaded — tables should use `\toprule`/`\midrule`/`\bottomrule`, never
  Word's default all-ruled grid.
- `\sym{a}` — typesets a superscript significance star/symbol correctly both inside and
  outside `siunitx` table columns, e.g. `\num{0.063}\sym{***}`.
- `\num{...}` (siunitx) — use for every numeric table cell so digit grouping/decimal
  alignment is consistent; siunitx is configured with `group-digits=integer` and accepts
  `( ) [ ] - + *` as input symbols (so parenthesised standard errors paste in directly).
- `sidewaystable`/`sidewaysfigure` (`rotating`), `wrapfigure` (`wrapfig`), `[H]` placement
  (`float`), `\FloatBarrier` (`placeins`) are all available for wide tables/figures — use
  them instead of fighting float placement.
- `\mylengtht` / `\mylengthc`: convenience lengths for a `p{...}` column that exactly
  fills `\textwidth` / `\columnwidth` once `\tabcolsep` and rule width are subtracted.

**SVG note (critical for this skill):** e61 charts are authored in R via `save_e61()` and
exported as SVG. Overleaf cannot compile SVG without `--shell-escape` + Inkscape, which
Overleaf's standard compile restricts. Every figure in the output must be a raster/vector
format Overleaf compiles directly — **PDF** (preferred, vector) or PNG. Never ship an
`.svg` into the assets folder expecting it to compile.

## 5. Lists

| Command | Notes |
|---|---|
| `itemize` / `enumerate` | Restyled globally (tight spacing, specific label indents) — just use them plain, don't add packages like `paralist`. |
| `Citemize` (`\begin{Citemize}...\end{Citemize}`) | e61-branded bullet list: large teal (`green1`) bullet instead of a dot. Use for a "branded" bullet list outside boxes (main body emphasis lists); inside `summarybox`/`Boxx` the convention in `research_note.tex` is to fall back to plain `itemize` with locally tightened spacing, not `Citemize`. |
| `Cenumerate` (`\begin{Cenumerate}...\end{Cenumerate}`) | e61-branded numbered list: circled number (`\circled{N.}`) instead of a plain "N.". |
| `\circled{text}` | Standalone command (not list-specific) — small filled teal circle containing short text/a number, via TikZ. |

## 6. Headings (body)

Do not hand-style headings — always use the semantic sectioning commands and let the
class's `\titleformat` rules render them:

| Command | Numbered form | Notes |
|---|---|---|
| `\chapter{...}` | Not used/numbered in the main body (`\thechapter` is blank) — reserved internally for the title page + appendix. **Never emit `\chapter` in the body of a note; only in `\appendix`.** | |
| `\section{...}` | `\thesection` = `1, 2, 3, ...` | 18pt, teal (`green3`). Use `\section*{...}` is not defined — for an unnumbered section use `\section{...}` normally (numbered) unless the source explicitly wants no number, in which case the class's numberless titleformat variant is invoked automatically by LaTeX's own `*` form. |
| `\subsection{...}` | `\thesubsection` = `1.1, 1.2, ...` | 10pt bold. |
| `\subsubsection{...}` | `\thesubsubsection` = `1.1.1, ...` | 10pt italic. |
| `\paragraph{...}` | `\theparagraph` | 10pt bold, 70%-black — lowest heading level pandoc will emit from a Word "Heading 4"; map Word heading levels 1-4 to `section`/`subsection`/`subsubsection`/`paragraph` in that order (never straight to `chapter`). |

House style for heading/caption text (from the brief, not the `.cls`, but must be
applied by the conversion pass): **sentence case**, not Title Case — "Data and methodology",
not "Data And Methodology".

## 7. Appendix

| Command | Notes |
|---|---|
| `\appendix` | Redefined by this class (not `book`'s default). From this point: chapters become lettered (`\chapter{...}` → "APPENDIX A: ..." banner heading, mirroring the title page), figures/tables restart at 0 and number per-chapter (`A.1`, `B.2`, ...). Call once, after `\printbibliography` and before the first appendix `\chapter`. |
| `\chapter{Title}` (post-`\appendix` only) | Each appendix chapter gets a green banner heading (like the title page) with the e61 logo and "APPENDIX \MakeUppercase{title}". Title is auto-uppercased — write it in normal case in the source. |
| `\section{...}` etc. inside appendix chapters | Same heading commands as the body; numbering is now chapter-relative (`\thesection` = `A.1`). |

`research_note.tex`'s appendix (`\chapter{EXAMPLE MICRONOTE! ...}`) is written in all
caps in the source even though the class uppercases automatically — that's a quirk of
the example file, not a requirement; write appendix chapter titles in normal case.

**Finding the appendix boundary in a Word draft.** Word has no "start the appendix here"
feature a casual author would find, so `e61.lua` looks for the same kind of manual
signal it uses for boxes: a plain paragraph starting with "Appendix" (e.g. "Appendix:
Fiscal sustainability note") — confirmed on a real note that marked its appendix exactly
this way, and referred forward to "the Appendix" in its own body prose. When found,
everything from that paragraph to the end of the document is wrapped in `\appendix`, and
every top-level (Word Heading 1) heading from there on becomes `\chapter{...}` instead of
`\section{...}`. This is flagged with a `% TODO(appendix)` comment since the heuristic
(a paragraph starting with the word "Appendix") could misfire on a body paragraph that
happens to start a sentence that way — confirm it's really the right split point. If a
draft has no such marker at all, its appendix (if any) needs to be identified and
restructured by hand — there's no other reliable signal to detect it from.

## 8. Bibliography

- Backend: `biblatex` + `biber`, style `apa`, `natbib=true`. Cite with `\parencite{key}`
  (author-date, parenthetical — matches `research_note.tex`) or `\textcite{key}` for
  narrative citations ("Smith (2020) finds..."). Plain `\cite{}` also works (natbib
  compatibility) but prefer `\parencite`/`\textcite` to match house style.
- References file: a `.bib` alongside the note, loaded via
  `\addbibresource{references.bib}` in the preamble (already in the skeleton).
- Print with `\printbibliography[heading=subbibliography, title={References}]` — this
  exact call, not a bare `\printbibliography`, so the section is titled "References"
  and numbered like other sections rather than getting biblatex's own chapter-level
  heading.
- `\setlength\bibitemsep{0.33\baselineskip}` and `\renewcommand*{\bibfont}{\small}` are
  already applied (the latter in `research_note.tex`, not the class — keep it in the
  skeleton preamble).

## 9. Colours (for reference, not to be hand-used in body text)

`green0` (title banner background), `green1` (accent teal, `Citemize` bullets), `green3`
(section headings, box frames), `gray1` (`summarybox` background), `boxback` (`Boxx`
background). These are wired into the macros above — a converted note should essentially
never call `\color{}` directly.

## 10. What pandoc gets right, unassisted

Per the brief: headings (map to `\section`/`\subsection`/etc, see §6), emphasis
(`\textbf`/`\textit`), footnotes, plain `itemize`/`enumerate` lists, and OMML equations
(Word equation objects → LaTeX math). These need no special macro mapping beyond the
heading-level rewrite in §6 — pandoc's default LaTeX output for these is compatible with
this class.
