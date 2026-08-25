#!/usr/bin/env python3
"""Turn surviving "(Surname, Year)" / "Surname (Year)" text into \\parencite{}/
\\textcite{} keys against this project's references.bib.

Word/Zotero CITATION fields degrade to plain display text once pandoc reads
them -- there is no field metadata left to recover a key from (verified by
round-tripping an actual ADDIN ZOTERO_ITEM field through pandoc; see
references/pandoc-recipe.md, point 5). The only reliable signal left is the
same surname + year a human reviewer would use, matched against the .bib
that ships with the note.

This is intentionally conservative: it only rewrites a match when exactly
one .bib entry has that surname+year. Zero matches or several equally
plausible entries (e.g. two 2020 papers by different people with the same
surname, or a co-authored entry where "et al." collapses several distinct
entries) are left as plain text and reported -- guessing a citation key
silently would be a worse outcome than leaving a person to fix it, and the
brief is explicit that unresolved citations must surface in the report
rather than being invented.
"""
import argparse
import json
import re
import sys
from pathlib import Path
from collections import defaultdict

BIB_ENTRY_RE = re.compile(r"@\w+\{\s*([^,]+),(.*?)\n\}", re.DOTALL)
FIELD_RE = re.compile(r"(\w+)\s*=\s*\{(.*?)\}\s*,?\s*$", re.MULTILINE)

PAREN_CITE_RE = re.compile(
    r"\(([A-Z][A-Za-z'\-]+)(?:\s+et al\.?)?,?\s+(\d{4}[a-z]?)\)"
)
NARRATIVE_CITE_RE = re.compile(
    r"\b([A-Z][A-Za-z'\-]+)(?:\s+et al\.?)?\s+\((\d{4}[a-z]?)\)"
)


def parse_bib(path):
    """Very small bibtex reader: enough to get (key, first-author surname,
    year) out of each entry without pulling in a full bibtex dependency."""
    text = Path(path).read_text()
    entries = []
    for m in BIB_ENTRY_RE.finditer(text):
        key, body = m.group(1).strip(), m.group(2)
        fields = {fm.group(1).lower(): fm.group(2) for fm in FIELD_RE.finditer(body)}
        author = fields.get("author", "")
        year = fields.get("year", "").strip()
        first_author = re.split(r"\s+and\s+", author)[0].strip()
        surname = first_author.split(",")[0].strip() if "," in first_author else first_author.split()[-1] if first_author else ""
        if surname and year:
            entries.append({"key": key, "surname": surname, "year": year})
    return entries


def build_index(entries):
    idx = defaultdict(list)
    for e in entries:
        idx[(e["surname"].lower(), e["year"])].append(e["key"])
    return idx


def resolve(text, index, report):
    def try_replace(m, template, narrative):
        surname, year = m.group(1), m.group(2)
        keys = index.get((surname.lower(), year))
        if keys and len(keys) == 1:
            return template.format(key=keys[0]), True
        report.append({
            "text": m.group(0), "surname": surname, "year": year,
            "candidates": keys or [],
            "reason": "no matching .bib entry" if not keys else "ambiguous: multiple .bib entries match",
        })
        return m.group(0), False

    def paren_sub(m):
        result, _ = try_replace(m, r"\parencite{{{key}}}", narrative=False)
        return result

    def narrative_sub(m):
        result, _ = try_replace(m, r"\textcite{{{key}}}", narrative=True)
        return result

    # Narrative form first ("Fitzgerald (2020)") so the parenthetical regex
    # doesn't also fire on the "(2020)" part of it.
    text = NARRATIVE_CITE_RE.sub(narrative_sub, text)
    text = PAREN_CITE_RE.sub(paren_sub, text)
    return text


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("tex_in")
    ap.add_argument("--bib", required=True)
    ap.add_argument("--out", required=True)
    ap.add_argument("--report", required=True)
    args = ap.parse_args()

    entries = parse_bib(args.bib)
    index = build_index(entries)

    text = Path(args.tex_in).read_text()
    report = []
    new_text = resolve(text, index, report)
    Path(args.out).write_text(new_text)
    Path(args.report).write_text(json.dumps({"unresolved_citations": report}, indent=2))

    n_found = len(PAREN_CITE_RE.findall(text)) + len(NARRATIVE_CITE_RE.findall(text))
    print(f"resolved {n_found - len(report)}/{n_found} citation-like mention(s) against {args.bib}")
    if report:
        print(f"WARNING: {len(report)} unresolved citation(s) -- see {args.report}", file=sys.stderr)


if __name__ == "__main__":
    main()
