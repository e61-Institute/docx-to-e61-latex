# docx-to-e61-latex

A Claude Skill that converts a Word (`.docx`) draft of an e61 Institute
research note into LaTeX for `e61-research-note.cls`
([research-note-template](https://github.com/e61-Institute/research-note-template)),
ready to drop into Overleaf.

This repo exists separately from `research-note-template` so that the
template's own zip download (what users actually drag into Overleaf) stays
free of automation tooling, test fixtures, and vendored fonts.

Start at [`.claude/skills/docx-to-e61-latex/SKILL.md`](.claude/skills/docx-to-e61-latex/SKILL.md)
for how to use it. Requires Claude Code (or another environment with shell
access) — see that file's workflow section, and
[`references/pandoc-recipe.md`](.claude/skills/docx-to-e61-latex/references/pandoc-recipe.md)
for the pandoc/LaTeX toolchain it needs.

**Note (temporary):** `scripts/fetch_template.sh` is currently pinned to the
`claude/read-md-session-context-l8mn96` branch of `research-note-template`
rather than `main` — see `SKILL.md`'s design-decisions section for why.
Remove that pin once that branch's `.cls` cleanup merges to `main`.
