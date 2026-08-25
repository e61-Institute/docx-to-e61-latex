---
name: docx-to-e61-latex
description: Convert a Word (.docx) draft of an e61 Institute research note into LaTeX that compiles against this repo's e61-research-note.cls and drops straight into Overleaf, with no manual re-formatting. Use this whenever someone hands over a Word draft of an e61 research note (or micronote) and wants it turned into the e61 LaTeX template, mentions moving a note "from Word to LaTeX" or "into Overleaf", or asks to reformat a .docx into e61 house style. This is not generic docx-to-LaTeX conversion — pandoc alone gets headings, emphasis, footnotes and equations right but mishandles front matter, figures, cross-references, citations and tables for this specific class, which is the actual point of this skill. Always run the verification build (compile + rasterise page 1) before handing over output, and always produce the conversion report alongside the .tex.
---

# docx-to-e61-latex

Turns a Word draft into LaTeX for `e61-research-note.cls` (this repo). Pandoc's
default `docx -> latex` output already handles headings, emphasis, footnotes,
lists and OMML equations correctly — see `references/pandoc-recipe.md` for what's
verified to just work. The actual job is the five things pandoc gets wrong for
this class, all handled by the pipeline below: **front matter, figures,
cross-references, citations, tables**.

Read `references/template-macros.md` before converting anything you haven't
converted before in this session — it's the full inventory of what this `.cls`
actually defines, derived from the class file itself. Every structural element
in your output should map to a macro in that file. If you're tempted to write
plain `article`-class LaTeX (`\section*` for something that should be a
`summarybox`, a bare `\includegraphics` with no `figure` wrapper, a `tabular`
that isn't `booktabs`), stop and check the inventory first.

## Workflow

1. **Get the inputs.** You need the `.docx`, and ideally the note's `.bib` (for
   citation resolution) and access to the source chart files (an R project's
   output folder, or wherever `save_e61()` wrote its SVGs) for figure relinking.
   If the user hasn't mentioned source charts, ask — silently shipping the
   embedded raster instead of the real chart is exactly the failure mode this
   skill exists to avoid (see `references/overleaf-gotchas.md`).

2. **Run the pipeline**:
   ```bash
   scripts/convert.sh DRAFT.docx OUTPUT_DIR \
       [--bib SOURCE.bib] \
       [--chart-sources CHART_DIR] \
       [--figure-mapping mapping.json] \
       [--template-repo /path/to/research-note-template/clone] \
       [--offline]
   ```
   This runs, in order: **`fetch_template.sh`** (pulls the latest
   `e61-research-note.cls`/fonts/`prettyneq.sty` — see below), then
   `extract_frontmatter.py` (front matter, straight off the `.docx`), `pandoc`
   with `lua/e61.lua` (body: figures, tables, cross-references),
   `resolve_figures.py` (source-chart relinking), `resolve_citations.py`
   (citation keys against the `.bib`). Each stage writes its own
   `report_*.json` into `OUTPUT_DIR` — read all of them, including
   `report_template.json`.

   **Pulling the latest template is the default, not optional.** Before
   staging anything, `convert.sh` calls `fetch_template.sh`, which either
   `git pull`s in place (if you're already running inside a
   `research-note-template` clone — true whenever this skill lives in the
   template repo itself) or clones/updates a cached copy elsewhere. This
   matters because the `.cls` vendored into `assets/` is a frozen snapshot
   from whenever this skill was last updated — converting against a stale
   copy of the class (missing a package fix, an added macro) is exactly the
   kind of silent drift this step exists to prevent. Only pass `--offline`
   (falls back to the vendored copy, and flags it in `report_template.json`)
   when there's genuinely no network/git access, and say so in your hand-off
   to the user. `--template-repo DIR` points `fetch_template.sh` at a
   specific clone instead of resolving one itself (still pulls latest inside
   it first).

3. **Resolve what the pipeline flagged, using judgement, not more regex:**
   - `report_frontmatter.json` — `unclassified_paragraphs` are front-matter-zone
     text the extractor didn't recognise (title/subtitle/author/key
     points/JEL/acknowledgements). Read them and place them by hand in
     `frontmatter.tex` using the real macros from `template-macros.md` §1-2.
   - **Boxes (`Boxx`): one real docx-native signal is handled automatically,
     everything else needs a manual read.** A single-column pandoc `Table`
     (i.e. a single-cell Word table, with a heading paragraph inside the
     cell for the title) is a common Word trick for a bordered/shaded
     callout and `e61.lua` converts it straight into `\begin{Boxx}[label=
     box:N]{Title}...\end{Boxx}` automatically — confirmed on a real note
     where two distinct "Box N: ..." asides were both authored exactly this
     way (rendering a genuine data table as `tabular` would have both looked
     wrong *and* failed to compile: a heading command and multi-paragraph
     content don't survive being flattened into one tabular cell). It's
     still flagged with a `% TODO(box)` comment in `body.tex` since the
     heuristic (any single-column table is a box) could misfire on a
     genuine one-column data table — check it reads right. For anything
     else that reads like a boxed callout but *isn't* a single-cell table
     (an in-text aside, a shaded paragraph, a "Box 1: ..." heading with no
     table at all), there's no other reliable docx-native signal — read the
     body and wrap it in `\begin{Boxx}[label=box:...]{Title}...\end{Boxx}`
     by hand.
   - `report_figures.json` — anything `UNRESOLVED` is using the embedded
     raster as a placeholder, with a `% TODO(figure source)` comment already
     sitting above its `\includegraphics` in `body.tex`. Don't clear a TODO by
     deleting the comment; clear it by actually finding the source chart (ask
     the user, search the project the note came from) and re-running
     `resolve_figures.py` with `--chart-sources`/`--figure-mapping` pointed at
     it, or by manually dropping the converted PDF into `OUTPUT_DIR/figures/`.
   - `report_citations.json` — unresolved citations get zero or multiple `.bib`
     candidates; per the brief, don't guess a key from a name+year alone.
     Either ask the user which entry they meant, add the missing entry to the
     `.bib`, or leave it as plain text and say so in your hand-off — never
     silently invent a `\cite{}` key.
   - Any `% TODO(table)` in `body.tex` means a table didn't round-trip to
     `booktabs` cleanly (merged cells, nested structure) — reformat it by hand
     using `template-macros.md` §4 as the reference for the target shape.

4. **Verify before handing anything over** — non-negotiable:
   ```bash
   scripts/verify_build.sh OUTPUT_DIR
   ```
   This runs `latexmk -xelatex -interaction=nonstopmode` and rasterises page 1
   to `OUTPUT_DIR/page1-1.png`. Look at the image — a zero exit code does not
   mean the note looks right (a broken title banner, a figure at the wrong
   scale, or a wall of overfull boxes can all "succeed"). If you have real
   past notes to compare against, rasterise every page of both and check them
   side by side, not just page 1. If the compile fails, `verify_build.sh`
   prints the relevant `! ...` error lines from `main.log` — fix and re-run,
   don't hand over `.tex` you haven't personally watched compile.

5. **Package the deliverable**: zip `OUTPUT_DIR`'s contents flat (no nested
   project folder) so it uploads to Overleaf as-is — see
   `references/overleaf-gotchas.md` for exactly what needs to travel
   (`main.tex`, `frontmatter.tex`, `body.tex`, `references.bib`,
   `e61-research-note.cls`, `prettyneq.sty`, `fonts/`, `figures/`). Hand over
   the zip plus a short conversion report built from the `report_*.json`
   files: every TODO, every unresolved citation, every dropped/flagged
   element, and a reminder that Overleaf's compiler must be set to XeLaTeX.

## Design decisions

These were open questions before building this skill; resolved as follows —
revisit them if the way this skill actually gets used doesn't match.

**One-shot migration, not a re-runnable sync.** This skill assumes the Word
draft is migrated to LaTeX once, after which the `.tex` is the source of
truth and further edits happen there (through Overleaf review rounds). It
does **not** attempt to be safely re-run against a revised Word draft without
clobbering LaTeX-side edits — that's a materially different, harder design
(you'd need to diff against the previous conversion and merge, not just
regenerate). If it turns out this conversion happens repeatedly per note
(e.g. Word stays the reviewed copy across several rounds), that's worth a
follow-up design before extending this skill, not a reason to bolt a merge
step onto the current pipeline.

**Macros come from a fresh pull by default, with a vendored copy only as a
fallback.** `assets/` vendors `e61-research-note.cls`, `prettyneq.sty`, and
`fonts/` so this skill still works with zero network access, but a vendored
copy *will* drift from the real template as the class evolves — new
packages, fixed bugs, new macros landing in `research-note-template` that
this skill's snapshot doesn't know about. `convert.sh` therefore always runs
`fetch_template.sh` first (pull-in-place if you're already inside a clone,
otherwise clone/update a cache) unless `--offline` is explicitly passed. This
was originally an opt-in `--template-repo` flag; it's now the default
because relying on a possibly-stale vendored `.cls` without anyone noticing
is worse than the cost of a `git pull`.

**Temporary: pinned to a branch, not `main`.** `fetch_template.sh` currently
clones `research-note-template@claude/read-md-session-context-l8mn96`, not
the repo's default branch. That branch has the `.cls` cleanup (embedded
fonts via `Path=./fonts/` for every font family) this skill was built and
tested against; `main` still sets the caption font to bare `Arial` with no
embedded path, which fails to compile anywhere Arial isn't installed
system-wide (confirmed by pulling `main` directly during testing). Once that
branch merges to `main`, remove the `E61_TEMPLATE_BRANCH` default in
`fetch_template.sh` so it goes back to tracking the real default branch —
don't leave this pin in place after the merge, it'll silently stop tracking
`main`'s future changes.

**Figures are relinked to source charts, with loud TODOs for gaps — never
silent placeholders, never just extracting the embedded raster and calling it
done.** See `references/overleaf-gotchas.md` for the full reasoning: a raster
that quietly stands in for a vector chart looks fine in a quick review and
ships looking soft in the published PDF. Every figure gets *something* usable
so the note still compiles, but resolution status is always visible in the
report.

## Worth knowing, not blocking

Word-to-LaTeX conversion is inherently lossy and one-way — reviewers can't
track-change the `.tex`. Given e61 already works in R with `theme61`, a
`.qmd`-based workflow (one source producing both a reviewable `.docx` and a
publication PDF through this `.cls`, with charts generated inline) would
avoid this problem entirely for *new* notes. That's a bigger conversation
than this skill and out of scope here — mention it if a user seems to be
running this conversion routinely (dozens of times a year) rather than
occasionally, since at that frequency the pipeline itself is a signal that
the underlying workflow might be worth changing.

## Reference files

- `references/template-macros.md` — the macro inventory. Read this first.
- `references/pandoc-recipe.md` — exactly what pandoc gets right/wrong for
  this class, and the precise invocation `convert.sh` uses.
- `references/overleaf-gotchas.md` — SVG/Overleaf compile restrictions, flat
  zip layout, fonts, compiler setting, why verification is non-negotiable.
- `scripts/fetch_template.sh` — resolves/updates the live `.cls` this skill
  converts against; read its header comment for the pull-in-place vs. clone
  logic and when the vendored `assets/` fallback kicks in.
- `scripts/extract_frontmatter.py`, `scripts/resolve_figures.py`,
  `scripts/resolve_citations.py` — read their docstrings; each explains why
  its particular problem can't just be pattern-matched away.
- `scripts/lua/e61.lua` — the pandoc AST filter; see its file-header comment
  for what it does and, as importantly, what it deliberately leaves alone.
- `assets/main.tex` — the skeleton every conversion assembles into.
