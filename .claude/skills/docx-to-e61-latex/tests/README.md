# Test fixtures

No real e61 research notes were available when this skill was built, so
`fixtures/test_note_hard.docx` and `fixtures/test_note_simple.docx` are
synthetic stand-ins constructed to exercise the five hard parts (see
`make_test_docx.py`/`make_test_docx2.py` for exactly what each one contains:
front matter with JEL codes and acknowledgements, a Zotero-style citation
field, figures with the caption both before and after the image, a merged
table header cell with a significance-stars footnote, and both resolvable
and unresolvable citations).

**Replace these with real past notes as soon as some are available** — per
the brief, testing should ultimately compare this skill's output against the
actually-published PDF of 2-3 real notes, page by page, which these
synthetic fixtures can't do (there's no "correct" answer to check against,
only "does it compile and does the mapping look right").

## Smoke test

```bash
SKILL=.claude/skills/docx-to-e61-latex
"$SKILL/scripts/convert.sh" "$SKILL/tests/fixtures/test_note_hard.docx" /tmp/e2e_hard \
    --bib references.bib   # this repo's references.bib has the Fitzgerald20/Ziffer20
                            # entries the fixtures cite, for exercising citation resolution
"$SKILL/scripts/verify_build.sh" /tmp/e2e_hard
# then look at /tmp/e2e_hard/page1-1.png

"$SKILL/scripts/convert.sh" "$SKILL/tests/fixtures/test_note_simple.docx" /tmp/e2e_simple --bib references.bib
"$SKILL/scripts/verify_build.sh" /tmp/e2e_simple
```

Both should compile cleanly. Expected, not bugs: `report_figures.json` shows
every figure `UNRESOLVED` (no `--chart-sources` was passed, and Word's
embedded rasters have no real source chart behind them by construction);
`report_citations.json` for `test_note_simple.docx` shows two unresolved
citations (`Smith (2020)`, `Patel (2099)`) because those authors don't exist
in `references.bib` — that's the "don't guess a key" behaviour working as
intended, not a failure to fix.

Regenerate the fixtures with `python3 fixtures/make_test_docx.py` /
`make_test_docx2.py` (needs `python-docx` and `Pillow`) if you need to tweak
what they contain.
