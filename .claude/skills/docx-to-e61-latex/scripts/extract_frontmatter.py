#!/usr/bin/env python3
"""Semantic extraction pass over page one of an e61 Word draft.

Pandoc has no idea that a Word "Title" paragraph should become \\title{...},
or that a "Key points" section is this class's summarybox -- to pandoc these
are just body paragraphs (see references/pandoc-recipe.md, point 1). This
script reads the .docx directly with python-docx and maps the front-matter
paragraphs onto this class's real macros (references/template-macros.md §1-2).

It is deliberately conservative: anything it isn't confident about is left
out of frontmatter.tex and reported instead, rather than guessed at, per the
brief's instruction that unresolved things should surface in a report, not
be silently invented.

Usage:
    extract_frontmatter.py DRAFT.docx --out frontmatter.tex --report report.json

The e61.lua pandoc filter drops everything before the first level-1 heading
from the body it produces (see e61.lua's file-header comment) on the
assumption that this script has already turned that same span into
frontmatter.tex -- the two must be run against the same document so that
boundary lines up.
"""
import argparse
import json
import re
import subprocess
import sys

from docx import Document
from docx.oxml.ns import qn


def latex_escape(text):
    """Escape text for LaTeX the same way pandoc would, so front matter and
    body text produced by the pandoc filter look consistent (same quote
    style, same %&_$# escaping) -- see pandoc-recipe.md."""
    if not text:
        return text
    result = subprocess.run(
        ["pandoc", "-f", "markdown+smart", "-t", "latex"],
        input=text, capture_output=True, text=True, check=True,
    )
    return result.stdout.strip()


def paragraph_text(p):
    return p.text.strip()


def is_heading(p):
    return p.style is not None and p.style.name.lower().startswith("heading")


def heading_level(p):
    m = re.search(r"(\d+)", p.style.name)
    return int(m.group(1)) if m else None


def find_body_start(paragraphs):
    """Index of the first Heading-1 paragraph -- everything before this is
    the front-matter zone this script owns; everything from here on is the
    body pandoc/e61.lua owns. Falls back to the whole document if no H1 is
    found (unusual, but better to over-scan than silently emit nothing)."""
    for i, p in enumerate(paragraphs):
        if is_heading(p) and heading_level(p) == 1:
            return i
    return len(paragraphs)


NOTE_NUMBER_RE = re.compile(r"\bNo\.\s*([\w][\w\-./]*)")
JEL_RE = re.compile(r"^\s*JEL\s+codes?\s*:?\s*(.*)$", re.IGNORECASE)
ACK_RE = re.compile(r"^\s*(Acknowledge?ments?|Disclaimer)\s*:?\s*(.*)$", re.IGNORECASE)
KEY_POINTS_RE = re.compile(r"key\s*(points?|findings?)|summary", re.IGNORECASE)


def classify_frontmatter(paragraphs):
    """Walk the front-matter zone once, pattern-matching each paragraph
    against the field types listed in template-macros.md §1. Returns the
    extracted fields plus a list of anything left unclassified."""
    fields = {
        "title": None, "subtitle": None, "note_number": None, "author": None,
        "key_points_intro": None, "key_points_bullets": [], "jel": None,
        "acknowledgements": None,
    }
    unclassified = []
    in_key_points = False

    for p in paragraphs:
        text = paragraph_text(p)
        if not text:
            continue
        style = p.style.name if p.style else ""

        if is_heading(p):
            if KEY_POINTS_RE.search(text):
                in_key_points = True
                continue
            in_key_points = False
            # A heading other than "key points" inside the front-matter zone
            # (e.g. a stray "Introduction" mis-tagged as H1 further down
            # shouldn't reach here since find_body_start already cut there;
            # anything else is unexpected -- flag it).
            unclassified.append({"style": style, "text": text, "reason": "unexpected heading in front-matter zone"})
            continue

        # JEL/acknowledgements lines are recognised by their own markers
        # regardless of whether we're still inside the "Key points" block --
        # in practice they follow directly after the bullet list with no
        # heading in between, so `in_key_points` would otherwise still be
        # true and swallow them as bullets.
        m = JEL_RE.match(text)
        if m:
            fields["jel"] = m.group(1).strip()
            in_key_points = False
            continue

        m = ACK_RE.match(text)
        if m:
            fields["acknowledgements"] = text
            in_key_points = False
            continue

        if in_key_points:
            if style.lower().startswith("list") or p.paragraph_format.left_indent:
                fields["key_points_bullets"].append(text)
            elif fields["key_points_intro"] is None:
                fields["key_points_intro"] = text
            else:
                fields["key_points_bullets"].append(text)
            continue

        if "title" in style.lower() and fields["title"] is None:
            fields["title"] = text
            continue

        if fields["subtitle"] is None and ("research note" in text.lower() or "|" in text):
            m2 = NOTE_NUMBER_RE.search(text)
            if m2:
                fields["note_number"] = m2.group(1)
                fields["subtitle"] = re.sub(NOTE_NUMBER_RE, "", text).strip(" |")
            else:
                fields["subtitle"] = text
            continue

        if fields["title"] is not None and fields["author"] is None and len(text.split()) <= 8:
            # Short line right after the title, before Key points -- almost
            # always the author list in this document shape.
            fields["author"] = text
            continue

        unclassified.append({"style": style, "text": text, "reason": "did not match any known front-matter pattern"})

    return fields, unclassified


def render_frontmatter_tex(fields):
    lines = []
    lines.append(r"% Generated by extract_frontmatter.py -- review before compiling.")
    if fields["title"]:
        lines.append(r"\title{%s}" % latex_escape(fields["title"]))
    else:
        lines.append(r"\title{TODO: TITLE NOT FOUND}")
    if fields["subtitle"]:
        lines.append(r"\SubTitle{%s}" % latex_escape(fields["subtitle"]))
    if fields["note_number"]:
        lines.append(r"\NoteNumber{%s}" % latex_escape(fields["note_number"]))
    if fields["author"]:
        lines.append(r"\author{%s}" % latex_escape(fields["author"]))
    else:
        lines.append(r"\author{TODO: AUTHOR NOT FOUND}")
    lines.append(r"\maketitle")
    lines.append("")

    if fields["key_points_intro"] or fields["key_points_bullets"]:
        lines.append(r"\begin{summarybox}")
        lines.append(r"\setlist[itemize,1]{nosep,itemsep=2pt,labelindent=0pt, leftmargin=5mm,")
        lines.append(r"before={\vspace{0.25\baselineskip}},after={\vspace{0.1\baselineskip}}}")
        lines.append(r"\setstretch{1}")
        if fields["key_points_intro"]:
            lines.append(latex_escape(fields["key_points_intro"]))
        if fields["key_points_bullets"]:
            lines.append(r"\begin{itemize}[noitemsep]")
            for b in fields["key_points_bullets"]:
                lines.append(r"    \item %s" % latex_escape(b))
            lines.append(r"\end{itemize}")
        lines.append(r"\end{summarybox}")
        lines.append("")

    if fields["jel"]:
        lines.append(r"\textbf{JEL codes:} %s" % latex_escape(fields["jel"]))
        lines.append("")

    if fields["acknowledgements"]:
        # No dedicated macro for this in the .cls (template-macros.md §1) --
        # a small italic paragraph right after the summary box/JEL line is
        # the placement used in this skill's test drafts; flag it in the
        # report regardless so a human confirms placement against house
        # style for this particular note.
        lines.append(r"{\footnotesize\itshape %s\par}" % latex_escape(fields["acknowledgements"]))
        lines.append("")

    return "\n".join(lines) + "\n"


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("docx")
    ap.add_argument("--out", required=True, help="output .tex snippet path")
    ap.add_argument("--report", required=True, help="output JSON report path")
    args = ap.parse_args()

    doc = Document(args.docx)
    paragraphs = doc.paragraphs
    body_start = find_body_start(paragraphs)
    frontmatter_paragraphs = paragraphs[:body_start]

    if not frontmatter_paragraphs:
        print("warning: no level-1 heading found -- treating the whole document as front matter, "
              "which is almost certainly wrong. Check the draft's heading styles.", file=sys.stderr)

    fields, unclassified = classify_frontmatter(frontmatter_paragraphs)

    tex = render_frontmatter_tex(fields)
    with open(args.out, "w") as f:
        f.write(tex)

    missing = [k for k in ("title", "author") if not fields[k]]
    report = {
        "fields_found": {k: v for k, v in fields.items() if v},
        "missing_required_fields": missing,
        "unclassified_paragraphs": unclassified,
        "note": "acknowledgements placement has no canonical macro in this .cls -- "
                "confirm it against the published version of this note." if fields["acknowledgements"] else None,
    }
    with open(args.report, "w") as f:
        json.dump(report, f, indent=2)

    print(f"wrote {args.out}")
    if missing:
        print(f"WARNING: missing required field(s): {', '.join(missing)}", file=sys.stderr)
    if unclassified:
        print(f"WARNING: {len(unclassified)} front-matter paragraph(s) left unclassified -- see {args.report}", file=sys.stderr)


if __name__ == "__main__":
    main()
