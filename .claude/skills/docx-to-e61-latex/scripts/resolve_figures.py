#!/usr/bin/env python3
"""Relink each figure to its source chart file instead of shipping the
rasterised PNG Word embedded (see references/overleaf-gotchas.md: Overleaf
cannot compile SVG, and a silently-shipped raster is worse than a flagged
gap because it looks fine until someone checks print quality).

Word's embedded image filenames ("image1.png", "image2.png", ...) carry no
relationship to the source chart's filename, so this can't be a simple
name match. It uses, in order of preference:

  1. An explicit --mapping JSON ({"fig:1": "/path/to/chart.svg", ...} or
     keyed by the figure's caption text) -- always correct when supplied,
     because a human or an upstream step (e.g. reading the note's R
     project directly) made the match deliberately.
  2. A fuzzy match between each figure's caption (from the manifest e61.lua
     writes) and filenames under --chart-sources, accepted only above a
     high similarity threshold -- good enough to save time on the obvious
     cases, not confident enough to trust blindly.
  3. Otherwise: copy the extracted raster through unchanged and flag it.

Either way, every figure ends up with *something* in figures/<stem>.<ext>
so the note still compiles -- the report is what distinguishes "confirmed
source chart" from "placeholder, needs a human".
"""
import argparse
import difflib
import json
import re
import shutil
import subprocess
import sys
from pathlib import Path

VECTOR_EXT = {".svg"}
DIRECT_COPY_EXT = {".pdf", ".png", ".jpg", ".jpeg"}


def slugify(text):
    return re.sub(r"[^a-z0-9]+", " ", text.lower()).strip()


def find_extracted(media_dir, stem):
    """pandoc --extract-media nests under media/media/<name>.<ext>."""
    for p in Path(media_dir).rglob(f"{stem}.*"):
        return p
    return None


def best_fuzzy_match(caption, candidates):
    if not caption or not candidates:
        return None
    caption_slug = slugify(caption)
    names = {slugify(c.stem): c for c in candidates}
    match = difflib.get_close_matches(caption_slug, names.keys(), n=1, cutoff=0.6)
    return names[match[0]] if match else None


def convert_svg_to_pdf(svg_path, out_pdf):
    try:
        subprocess.run(["rsvg-convert", "-f", "pdf", "-o", str(out_pdf), str(svg_path)],
                        check=True, capture_output=True)
        return True
    except (FileNotFoundError, subprocess.CalledProcessError) as e:
        print(f"warning: could not convert {svg_path} to PDF ({e}); "
              f"install librsvg2-bin (rsvg-convert) or Inkscape", file=sys.stderr)
        return False


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--manifest", required=True, help="figures_manifest.json from e61.lua")
    ap.add_argument("--media-dir", required=True, help="pandoc --extract-media output dir")
    ap.add_argument("--figures-dir", required=True, help="output figures/ directory")
    ap.add_argument("--chart-sources", default=None, help="directory of candidate source chart files")
    ap.add_argument("--mapping", default=None, help="JSON: {label_or_caption: source_path}")
    ap.add_argument("--report", required=True)
    args = ap.parse_args()

    manifest = json.loads(Path(args.manifest).read_text()) if Path(args.manifest).exists() else []
    figures_dir = Path(args.figures_dir)
    figures_dir.mkdir(parents=True, exist_ok=True)

    mapping = {}
    if args.mapping and Path(args.mapping).exists():
        mapping = json.loads(Path(args.mapping).read_text())

    candidates = []
    if args.chart_sources and Path(args.chart_sources).is_dir():
        candidates = [p for p in Path(args.chart_sources).rglob("*")
                      if p.suffix.lower() in VECTOR_EXT | DIRECT_COPY_EXT]

    results = []
    for entry in manifest:
        stem, caption, label = entry["stem"], entry.get("caption", ""), entry["label"]
        source = None
        method = None

        if label in mapping:
            source = Path(mapping[label]); method = "explicit mapping (label)"
        elif caption in mapping:
            source = Path(mapping[caption]); method = "explicit mapping (caption)"
        else:
            match = best_fuzzy_match(caption, candidates)
            if match:
                source = match; method = "fuzzy caption match"

        resolved = False
        if source and source.exists():
            dest_ext = ".pdf" if source.suffix.lower() in VECTOR_EXT else source.suffix.lower()
            dest = figures_dir / f"{stem}{dest_ext}"
            if source.suffix.lower() in VECTOR_EXT:
                resolved = convert_svg_to_pdf(source, dest)
            else:
                shutil.copy(source, dest)
                resolved = True

        if resolved:
            results.append({"stem": stem, "label": label, "caption": caption,
                             "status": "resolved", "method": method, "source": str(source)})
            continue

        # Fallback: copy the embedded raster through so the note still compiles.
        extracted = find_extracted(args.media_dir, stem)
        if extracted:
            shutil.copy(extracted, figures_dir / f"{stem}{extracted.suffix.lower()}")
        results.append({"stem": stem, "label": label, "caption": caption,
                         "status": "UNRESOLVED -- using embedded raster placeholder",
                         "method": None, "source": None})

    unresolved = [r for r in results if r["status"] != "resolved"]
    Path(args.report).write_text(json.dumps({"figures": results}, indent=2))

    print(f"resolved {len(results) - len(unresolved)}/{len(results)} figure(s) to a source chart")
    for r in unresolved:
        print(f"  UNRESOLVED: {r['label']} ({r['caption']!r}) -- see {args.report}", file=sys.stderr)


if __name__ == "__main__":
    main()
