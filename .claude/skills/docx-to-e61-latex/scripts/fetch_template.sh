#!/usr/bin/env bash
# Resolves a fresh, up-to-date checkout of e61-Institute/research-note-template
# and prints its path on the last line of stdout. convert.sh calls this by
# default before every conversion -- the .cls vendored into assets/ is a
# frozen snapshot from whenever this skill was last updated, and it *will*
# drift from the real template as that repo evolves (new packages, fixed
# bugs, new macros). Relying on it silently would mean converting notes
# against a stale class without anyone noticing. This script is what makes
# "pull the latest template" the default behaviour rather than an opt-in
# flag -- see SKILL.md's workflow.
#
# Two cases:
#   1. Already running inside a clone of research-note-template (uncommon --
#      this skill lives in its own repo precisely so research-note-template's
#      zip download stays free of automation tooling; but if someone's
#      working copy happens to have both checked out in the same place,
#      prefer it) -- pull latest in place rather than cloning a second copy.
#   2. The normal case: not inside one -- clone fresh into a cache dir and
#      reuse/update that cache on subsequent runs instead of re-cloning
#      every time.
#
# Falls back to the vendored assets/ copy only if explicitly told to via
# convert.sh --offline, or if this script fails outright (no network, no
# git) and convert.sh catches that -- see convert.sh for the fallback logic.
#
# TEMPORARY BRANCH PIN: the .cls cleanup this skill was built and tested
# against (embedded fonts via Path=./fonts/ for every font family, incl.
# captions) lives on research-note-template's claude/read-md-session-context-l8mn96
# branch, not yet merged to main. main's .cls currently sets the caption
# font to bare "Arial" with no embedded path, which fails to compile
# anywhere Arial isn't installed system-wide -- confirmed by pulling main
# directly. Pin to the cleanup branch until it merges; once it has,
# delete the E61_TEMPLATE_BRANCH default below (or set it to "" / the
# real default branch) so this goes back to tracking main normally.
set -euo pipefail

REPO_URL="${E61_TEMPLATE_REPO_URL:-https://github.com/e61-Institute/research-note-template.git}"
CACHE_DIR="${E61_TEMPLATE_CACHE:-$HOME/.cache/docx-to-e61-latex/research-note-template}"
BRANCH="${E61_TEMPLATE_BRANCH:-claude/read-md-session-context-l8mn96}"

REPO_ROOT="$(git rev-parse --show-toplevel 2>/dev/null || true)"
if [[ -n "$REPO_ROOT" && -f "$REPO_ROOT/e61-research-note.cls" ]]; then
  CURRENT_BRANCH="$(git -C "$REPO_ROOT" rev-parse --abbrev-ref HEAD 2>/dev/null || echo "")"
  if [[ -n "$BRANCH" && "$CURRENT_BRANCH" != "$BRANCH" ]]; then
    echo "warning: live checkout at $REPO_ROOT is on branch '$CURRENT_BRANCH', not the pinned '$BRANCH' -- its .cls may not match what this skill was tested against (see the TEMPORARY BRANCH PIN comment above)." >&2
  fi
  if git -C "$REPO_ROOT" pull --ff-only >&2 2>&1; then
    echo "using live checkout at $REPO_ROOT (pulled latest on $CURRENT_BRANCH)" >&2
  else
    echo "warning: could not fast-forward pull in $REPO_ROOT (local commits? offline?) -- using it as-is, may not be latest" >&2
  fi
  echo "$REPO_ROOT"
  exit 0
fi

if [[ -d "$CACHE_DIR/.git" ]]; then
  if git -C "$CACHE_DIR" fetch --depth 1 origin "$BRANCH" >&2 2>&1 \
      && git -C "$CACHE_DIR" checkout -B "$BRANCH" "origin/$BRANCH" >&2 2>&1; then
    echo "updated cached template clone at $CACHE_DIR (branch $BRANCH)" >&2
  else
    echo "warning: could not update cached template clone at $CACHE_DIR -- using it as-is, may not be latest" >&2
  fi
else
  mkdir -p "$(dirname "$CACHE_DIR")"
  echo "cloning $REPO_URL (branch $BRANCH) to $CACHE_DIR" >&2
  git clone --depth 1 --branch "$BRANCH" "$REPO_URL" "$CACHE_DIR" >&2
fi
echo "$CACHE_DIR"
