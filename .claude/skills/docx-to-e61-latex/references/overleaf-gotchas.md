# Overleaf / build gotchas

## SVG figures — the reason this skill exists

e61 charts are built in R with `theme61::save_e61()`, which writes SVG. **Overleaf's
standard compile cannot render SVG** — it requires `\includesvg` (svg package) with
`--shell-escape` invoking Inkscape as an external converter, and Overleaf restricts
`--shell-escape` on its default compiler for security reasons. A note that ships SVGs
and relies on shell-escape will compile locally (if the author has Inkscape) and then
fail, confusingly, the moment it's opened in Overleaf.

The fix used throughout this skill: **never reference an SVG from the `.tex`.** Every
figure must be a PDF (preferred — vector, scales cleanly, matches how `sample fig
1/2.pdf` already ship in `figures/`) or PNG. Concretely:

- If the source `.R` script / chart output directory is available, convert its SVG to
  PDF once, ahead of time, with `rsvg-convert -f pdf -o chart.pdf chart.svg` (bundled
  with this skill's environment via `librsvg2-bin`) and reference the PDF.
  Inkscape (`inkscape chart.svg --export-type=pdf`) generally preserves embedded text
  better if it's available, but Overleaf itself must never be asked to do this
  conversion — it happens before the zip is built, on the machine running this skill.
- If no source chart is available — only the rasterised PNG Word embedded — do **not**
  silently ship that PNG as if it were the real figure. Ship it (so the note still
  compiles and something is visible) but prepend a loud `% TODO: ...` comment directly
  above the `\includegraphics` call, and list it in the conversion report. A silent
  placeholder is worse than an ugly one: a raster that quietly replaces a vector chart
  will pass review unnoticed and ship in the published PDF looking soft/pixelated at
  print resolution.

## Flat, self-contained paths for Overleaf upload

Overleaf projects are simplest as a flat zip that unpacks to one directory with no
nested project structure to reconcile. Keep every asset path relative and shallow:
`figures/<name>.pdf`, `fonts/<name>.ttf`, no `../` anywhere, no absolute paths. The
`.cls`'s `\graphicspath{{./figures/}}` means `\includegraphics{chart}` (no extension,
no path) is enough once the file lives in `figures/`.

## Fonts

`fontspec` loads `PTSans-*.ttf` and `BebasNeue Bold.ttf` directly from `./fonts/` — this
only works under XeLaTeX/LuaLaTeX (never pdfLaTeX) and only if the `fonts/` directory is
actually present in the uploaded zip. Always carry `fonts/` through verbatim; don't
assume Overleaf or the reader's system has these fonts installed.

## Compiler setting

Overleaf defaults new projects to pdfLaTeX. This class requires **XeLaTeX**. Say this
explicitly in the conversion report's hand-off note — it's a one-click Overleaf menu
change (Menu → Settings → Compiler → XeLaTeX) but a silent default will produce a wall
of `fontspec`/`Undefined control sequence` errors that look nothing like a font problem
to someone unfamiliar with the class.

## `\includegraphics` and merged/oddly-named files

Filenames pandoc extracts (or that come straight from a Word attachment) sometimes
contain spaces (`sample fig 2.pdf` in this repo's own example, `Screenshot 2025-01-01 at
2.30.15 pm.png`) or mixed case. LaTeX handles spaces in `\includegraphics` filenames fine
as long as they're not wrapped oddly, but prefer renaming to
`fig-<slug>.pdf`/`tab-<slug>.pdf` when copying into `figures/` during conversion — it
avoids a class of copy-paste errors when a human later edits the `.tex` by hand in
Overleaf, and keeps the zip's file listing self-explanatory.

## Verify before handing off

Never hand over `.tex` the skill hasn't compiled itself. `verify_build.sh` runs
`latexmk -xelatex -interaction=nonstopmode` and then rasterises page 1 with `pdftoppm`
so the result can actually be looked at, not just checked for a zero exit code — a
document can "compile" with pages of overfull boxes, a broken title banner, or a figure
rendered at the wrong scale and still return exit code 0.
