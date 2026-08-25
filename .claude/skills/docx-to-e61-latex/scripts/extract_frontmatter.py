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
    extract_frontmatter.py DRAFT.docx --out frontmatter.tex --report report.json \
        --boundary-out frontmatter_boundary.txt

The front-matter zone is not "everything before the first Heading 1" --
real drafts routinely have substantial un-headed intro prose (an
"Introduction" with no heading of its own, e.g. right after the summary
box) before their first numbered section, and that prose is body text, not
more front matter. Treating it as front matter silently drops it (found by
converting a real note: 13 paragraphs of genuine introduction text got
eaten this way). So instead this scans a GREEDY PREFIX: it keeps
classifying paragraphs as front-matter fields for as long as they keep
matching a known pattern (title/subtitle+note-number/author/key-points
heading+bullets/JEL/acknowledgements), and stops at the first paragraph
that doesn't -- that paragraph, and everything after, is body text.
A level-1 heading is still an absolute backstop (stops the scan even if
something after it would otherwise pattern-match) in case a false-positive
match ever fires deep into the real body.

--boundary-out writes the exact plain text of the last paragraph consumed
as front matter (empty if none). e61.lua reads this (via the
E61_FRONTMATTER_BOUNDARY_FILE env var convert.sh sets) and drops leading
body blocks up to and including whichever block's text matches it, rather
than independently guessing a boundary from pandoc's own parse -- the two
tools would otherwise have no way to agree on where the split falls.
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


NOTE_NUMBER_RE = re.compile(r"\bNo\.\s*([\w][\w\-./]*)")
JEL_RE = re.compile(r"^\s*JEL\s+codes?\s*:?\s*(.*)$", re.IGNORECASE)
ACK_RE = re.compile(r"^\s*(Acknowledge?ments?|Disclaimer)\s*:?\s*(.*)$", re.IGNORECASE)
KEY_POINTS_RE = re.compile(r"key\s*(points?|findings?)|summary", re.IGNORECASE)


def classify_frontmatter(paragraphs):
    """Greedy-prefix scan: classify paragraphs as front-matter fields for as
    long as they keep matching a known pattern, then stop at the first one
    that doesn't (or at a level-1 heading, an absolute backstop) -- see the
    file-header comment for why this replaced a fixed "up to the first H1"
    slice. Returns (fields, unclassified, stop_index, boundary_text):
    stop_index is the paragraph index body text starts at; boundary_text is
    the plain text of the last paragraph consumed (for e61.lua to sync to).
    """
    fields = {
        "title": None, "subtitle": None, "note_number": None, "author": None,
        "key_points_intro": None, "key_points_bullets": [], "jel": None,
        "acknowledgements": None,
    }
    unclassified = []
    in_key_points = False
    boundary_text = ""

    for i, p in enumerate(paragraphs):
        text = paragraph_text(p)
        if not text:
            continue  # blank paragraphs don't end the scan or count as boundary
        style = p.style.name if p.style else ""

        if is_heading(p):
            if heading_level(p) == 1:
                return fields, unclassified, i, boundary_text
            if KEY_POINTS_RE.search(text):
                in_key_points = True
                boundary_text = text
                continue
            # Any other heading here (e.g. "Introduction") means the real
            # body has started -- stop, don't guess further.
            return fields, unclassified, i, boundary_text

        # JEL/acknowledgements lines are recognised by their own markers
        # regardless of whether we're still inside the "Key points" block --
        # in practice they follow directly after the bullet list with no
        # heading in between, so `in_key_points` would otherwise still be
        # true and swallow them as bullets.
        m = JEL_RE.match(text)
        if m:
            fields["jel"] = m.group(1).strip()
            in_key_points = False
            boundary_text = text
            continue

        m = ACK_RE.match(text)
        if m:
            fields["acknowledgements"] = text
            in_key_points = False
            boundary_text = text
            continue

        if in_key_points:
            if style.lower().startswith("list") or p.paragraph_format.left_indent:
                fields["key_points_bullets"].append(text)
            elif fields["key_points_intro"] is None:
                fields["key_points_intro"] = text
            else:
                fields["key_points_bullets"].append(text)
            boundary_text = text
            continue

        if "title" in style.lower() and fields["title"] is None:
            fields["title"] = text
            boundary_text = text
            continue

        if fields["subtitle"] is None and ("research note" in text.lower() or "|" in text):
            m2 = NOTE_NUMBER_RE.search(text)
            if m2:
                fields["note_number"] = m2.group(1)
                fields["subtitle"] = re.sub(NOTE_NUMBER_RE, "", text).strip(" |")
            else:
                fields["subtitle"] = text
            boundary_text = text
            continue

        if fields["title"] is not None and fields["author"] is None and len(text.split()) <= 8:
            # Short line right after the title, before Key points -- almost
            # always the author list in this document shape.
            fields["author"] = text
            boundary_text = text
            continue

        # First paragraph that doesn't match anything: front matter is over.
        # (Still recorded in `unclassified` for the report, since it's useful
        # to see exactly what the scan stopped on -- e.g. to confirm it
        # wasn't actually a mis-formatted front-matter field.)
        unclassified.append({"style": style, "text": text, "reason": "did not match any known front-matter pattern -- treated as start of body"})
        return fields, unclassified, i, boundary_text

    return fields, unclassified, len(paragraphs), boundary_text


def render_frontmatter_tex(fields):
    lines = []
    lines.append(r"% Generated by extract_frontmatter.py -- review before compiling.")
    if fields["title"]:
        lines.append(r"\title{%s}" % latex_escape(fields["title"]))
    else:
        lines.append(r"\title{TODO: TITLE NOT FOUND}")
    # \SubTitle{} must always be called even with empty text: the .cls has
    # \def\@NoteNumber{} as a default but no equivalent for \@SubTitle, so
    # skipping this call on a draft with no subtitle/date line crashes
    # \maketitle with an undefined-control-sequence error (confirmed against
    # the .cls directly -- a real draft with no subtitle line hit exactly
    # this).
    lines.append(r"\SubTitle{%s}" % latex_escape(fields["subtitle"] or ""))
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
    ap.add_argument("--boundary-out", required=True,
                     help="output file: plain text of the last paragraph consumed as front matter")
    args = ap.parse_args()

    doc = Document(args.docx)
    paragraphs = doc.paragraphs
    fields, unclassified, stop_index, boundary_text = classify_frontmatter(paragraphs)

    if stop_index == 0:
        print("warning: not even a title was recognised as front matter -- check the draft's "
              "heading/paragraph styles; frontmatter.tex will be mostly TODOs.", file=sys.stderr)

    author_from_metadata = False
    if not fields["author"]:
        # Not every draft has an explicit byline paragraph -- Word tracks
        # authorship as document metadata regardless (confirmed: a real
        # draft with no author line in the body had one here), so fall back
        # to it rather than leaving a field a human has to fill in for no
        # reason. Still flagged in the report since metadata can be stale
        # (e.g. someone else did a final edit pass).
        meta_author = (doc.core_properties.author or "").strip()
        if meta_author:
            fields["author"] = meta_author
            author_from_metadata = True

    tex = render_frontmatter_tex(fields)
    with open(args.out, "w") as f:
        f.write(tex)

    with open(args.boundary_out, "w") as f:
        f.write(boundary_text)

    missing = [k for k in ("title", "author") if not fields[k]]
    notes = []
    if fields["acknowledgements"]:
        notes.append("acknowledgements placement has no canonical macro in this .cls -- "
                      "confirm it against the published version of this note.")
    if author_from_metadata:
        notes.append(f"author {fields['author']!r} came from the .docx's own metadata "
                      "(no byline paragraph found in the document) -- confirm it's actually "
                      "correct, metadata can be stale if someone else did a final edit pass.")
    report = {
        "fields_found": {k: v for k, v in fields.items() if v},
        "missing_required_fields": missing,
        "unclassified_paragraphs": unclassified,
        "note": " ".join(notes) or None,
    }
    with open(args.report, "w") as f:
        json.dump(report, f, indent=2)

    print(f"wrote {args.out} (front matter ends after: {boundary_text[:60]!r})")
    if missing:
        print(f"WARNING: missing required field(s): {', '.join(missing)}", file=sys.stderr)
    if unclassified:
        print(f"note: front matter scan stopped at: {unclassified[-1]['text'][:80]!r} -- see {args.report}", file=sys.stderr)


if __name__ == "__main__":
    main()
