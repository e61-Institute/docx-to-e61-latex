#!/usr/bin/env bash
# Compiles a staged conversion and rasterises page 1 so the result can
# actually be looked at -- "a skill that emits .tex it has never compiled is
# worth very little" (brief). Never hand a conversion over without running
# this first, and never trust a zero exit code alone: read build.log for
# warnings (undefined references, overfull boxes, missing figure files)
# even on a successful compile, and look at page1.png.
set -uo pipefail

BUILD_DIR="$1"
if [[ -z "$BUILD_DIR" ]]; then
  echo "usage: verify_build.sh BUILD_DIR" >&2
  exit 1
fi
cd "$BUILD_DIR"

echo "== latexmk -xelatex =="
latexmk -xelatex -interaction=nonstopmode -halt-on-error main.tex > build.log 2>&1
STATUS=$?

if [[ $STATUS -ne 0 ]]; then
  echo "COMPILE FAILED (exit $STATUS). Relevant error context from main.log:" >&2
  grep -n -A 5 '^!' main.log 2>/dev/null | head -100 >&2
  echo "" >&2
  echo "Full log: $BUILD_DIR/build.log and $BUILD_DIR/main.log" >&2
  exit 1
fi

echo "== compiled OK -- checking for warnings worth surfacing =="
grep -n "Undefined \(references\|control sequence\)\|Overfull \\\\hbox\|LaTeX Warning" main.log > warnings.log || true
if [[ -s warnings.log ]]; then
  echo "warnings found (see $BUILD_DIR/warnings.log):"
  cat warnings.log
else
  echo "no warnings."
fi

echo "== rasterising page 1 =="
rm -f page1-*.png
pdftoppm -png -r 150 -f 1 -l 1 main.pdf page1
# pdftoppm zero-pads the page number to match the document's total page
# count (page1-01.png for a 10-99 page doc, page1-001.png for 100+, etc.),
# not always "page1-1.png" -- glob for whatever it actually produced rather
# than assuming the unpadded name (confirmed missed on a real 12-page note).
PAGE1_PNG=$(ls page1-*.png 2>/dev/null | head -1)
if [[ -n "$PAGE1_PNG" ]]; then
  echo "wrote $BUILD_DIR/$PAGE1_PNG -- look at it before calling this conversion done."
else
  echo "pdftoppm did not produce a page1-*.png -- check main.pdf exists and is not empty." >&2
  exit 1
fi

echo "== done: $BUILD_DIR/main.pdf =="
