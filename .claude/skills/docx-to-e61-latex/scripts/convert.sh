#!/usr/bin/env bash
# Orchestrates one docx -> e61 LaTeX conversion. Each step is deliberately a
# separate, independently-testable script (see references/ for why each one
# exists) rather than one monolith, so a failure in one stage is easy to
# isolate and re-run.
#
# Usage:
#   convert.sh INPUT.docx OUTPUT_DIR \
#       [--bib SOURCE_REFERENCES.bib] \
#       [--chart-sources CHART_DIR] \
#       [--figure-mapping MAPPING.json] \
#       [--template-repo PATH_TO_research-note-template_CLONE] \
#       [--offline]
#
# By default this ALWAYS fetches the latest e61-research-note.cls/fonts/
# prettyneq via fetch_template.sh before converting -- see that script for
# why: the copies vendored into assets/ are a frozen snapshot that will
# drift from the real template as it evolves, and converting against a
# stale class without anyone noticing is worse than the cost of a git pull.
#
# --template-repo points fetch_template.sh at a specific existing clone
# instead of letting it resolve one itself (still pulls latest inside it).
# --offline skips fetch_template.sh entirely and uses the vendored assets/
# copy as-is -- only for genuinely no-network situations; note in the
# conversion report that the class may not be current when you use this.
set -euo pipefail

SKILL_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

INPUT_DOCX=""
OUTPUT_DIR=""
BIB=""
CHART_SOURCES=""
FIGURE_MAPPING=""
TEMPLATE_REPO=""
OFFLINE=""

POSITIONAL=()
while [[ $# -gt 0 ]]; do
  case "$1" in
    --bib) BIB="$2"; shift 2 ;;
    --chart-sources) CHART_SOURCES="$2"; shift 2 ;;
    --figure-mapping) FIGURE_MAPPING="$2"; shift 2 ;;
    --template-repo) TEMPLATE_REPO="$2"; shift 2 ;;
    --offline) OFFLINE=1; shift ;;
    *) POSITIONAL+=("$1"); shift ;;
  esac
done
set -- "${POSITIONAL[@]}"
INPUT_DOCX="$1"
OUTPUT_DIR="$2"

if [[ -z "$INPUT_DOCX" || -z "$OUTPUT_DIR" ]]; then
  echo "usage: convert.sh INPUT.docx OUTPUT_DIR [--bib FILE] [--chart-sources DIR] [--figure-mapping FILE] [--template-repo DIR] [--offline]" >&2
  exit 1
fi

mkdir -p "$OUTPUT_DIR"
OUTPUT_DIR="$(cd "$OUTPUT_DIR" && pwd)"

echo "== staging class/fonts/skeleton =="
if [[ -n "$OFFLINE" ]]; then
  echo "WARNING: --offline set -- using this skill's vendored .cls, which may be stale. Note this in the conversion report." >&2
elif [[ -z "$TEMPLATE_REPO" ]]; then
  TEMPLATE_REPO="$("$SKILL_DIR/scripts/fetch_template.sh")" || {
    echo "WARNING: fetch_template.sh failed (no network/git?) -- falling back to vendored assets/, which may be stale." >&2
    OFFLINE=1
  }
fi

if [[ -n "$OFFLINE" ]]; then
  cp "$SKILL_DIR/assets/e61-research-note.cls" "$OUTPUT_DIR/"
  cp "$SKILL_DIR/assets/prettyneq.sty" "$OUTPUT_DIR/"
  cp -r "$SKILL_DIR/assets/fonts" "$OUTPUT_DIR/"
  cp -r "$SKILL_DIR/assets/figures" "$OUTPUT_DIR/"
else
  echo "using template from $TEMPLATE_REPO"
  cp "$TEMPLATE_REPO/e61-research-note.cls" "$OUTPUT_DIR/"
  cp "$TEMPLATE_REPO/prettyneq.sty" "$OUTPUT_DIR/"
  mkdir -p "$OUTPUT_DIR/fonts"
  cp "$TEMPLATE_REPO"/fonts/*.ttf "$OUTPUT_DIR/fonts/"
  mkdir -p "$OUTPUT_DIR/figures"
  cp "$TEMPLATE_REPO/figures/e61_logo1.pdf" "$OUTPUT_DIR/figures/" 2>/dev/null || true
fi
cp "$SKILL_DIR/assets/main.tex" "$OUTPUT_DIR/"

if [[ -n "$OFFLINE" ]]; then
  printf '{"source": "vendored (offline)", "note": "may not be the latest e61-research-note.cls -- re-run without --offline when network/git is available"}\n' \
    > "$OUTPUT_DIR/report_template.json"
else
  TEMPLATE_SHA="$(git -C "$TEMPLATE_REPO" rev-parse HEAD 2>/dev/null || echo unknown)"
  printf '{"source": "%s", "commit": "%s"}\n' "$TEMPLATE_REPO" "$TEMPLATE_SHA" > "$OUTPUT_DIR/report_template.json"
fi

if [[ -n "$BIB" ]]; then
  cp "$BIB" "$OUTPUT_DIR/references_source.bib"
else
  cp "$SKILL_DIR/assets/references.bib" "$OUTPUT_DIR/references_source.bib"
fi

echo "== extracting front matter =="
python3 "$SKILL_DIR/scripts/extract_frontmatter.py" "$INPUT_DOCX" \
  --out "$OUTPUT_DIR/frontmatter.tex" \
  --report "$OUTPUT_DIR/report_frontmatter.json" \
  --boundary-out "$OUTPUT_DIR/frontmatter_boundary.txt"

echo "== running pandoc + e61.lua =="
E61_FIGURE_MANIFEST="$OUTPUT_DIR/figures_manifest.json" \
E61_FRONTMATTER_BOUNDARY_FILE="$OUTPUT_DIR/frontmatter_boundary.txt" \
pandoc -f docx -t latex \
  --lua-filter="$SKILL_DIR/scripts/lua/e61.lua" \
  --wrap=preserve \
  --extract-media="$OUTPUT_DIR/media" \
  -o "$OUTPUT_DIR/body_raw.tex" \
  "$INPUT_DOCX"

echo "== resolving figures =="
FIG_ARGS=(--manifest "$OUTPUT_DIR/figures_manifest.json" --media-dir "$OUTPUT_DIR/media" \
  --figures-dir "$OUTPUT_DIR/figures" --report "$OUTPUT_DIR/report_figures.json")
[[ -n "$CHART_SOURCES" ]] && FIG_ARGS+=(--chart-sources "$CHART_SOURCES")
[[ -n "$FIGURE_MAPPING" ]] && FIG_ARGS+=(--mapping "$FIGURE_MAPPING")
python3 "$SKILL_DIR/scripts/resolve_figures.py" "${FIG_ARGS[@]}"

echo "== resolving citations =="
python3 "$SKILL_DIR/scripts/resolve_citations.py" "$OUTPUT_DIR/body_raw.tex" \
  --bib "$OUTPUT_DIR/references_source.bib" \
  --out "$OUTPUT_DIR/body.tex" \
  --report "$OUTPUT_DIR/report_citations.json"
cp "$OUTPUT_DIR/references_source.bib" "$OUTPUT_DIR/references.bib"

echo ""
echo "== staged at $OUTPUT_DIR =="
echo "Next: read the report_*.json files, resolve anything unclassified/unresolved/TODO by hand"
echo "(boxes especially -- see SKILL.md, they are not auto-detected), then run:"
echo "  $SKILL_DIR/scripts/verify_build.sh $OUTPUT_DIR"
