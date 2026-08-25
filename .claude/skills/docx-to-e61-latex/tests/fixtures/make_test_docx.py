"""Build a synthetic e61-style Word draft to test the docx-to-e61-latex skill.

No real e61 research notes were available in this session, so this constructs a
plausible draft exercising the five hard parts called out in the brief: front
matter, a raster figure with no recoverable source chart, a prose cross-reference,
a Zotero-style citation field, and a table with a merged header cell + footnote.
"""
import docx
from docx import Document
from docx.shared import Inches, Pt, RGBColor
from docx.enum.text import WD_ALIGN_PARAGRAPH
from docx.oxml.ns import qn
from docx.oxml import OxmlElement
from PIL import Image, ImageDraw
import os

OUT_DIR = os.path.dirname(os.path.abspath(__file__))

def make_placeholder_png(path, text, size=(900, 500), color=(210, 230, 230)):
    img = Image.new("RGB", size, color=color)
    d = ImageDraw.Draw(img)
    d.rectangle([10, 10, size[0]-10, size[1]-10], outline=(80, 100, 100), width=3)
    d.text((30, 30), text, fill=(20, 40, 40))
    img.save(path)

def add_zotero_field(paragraph, display_text):
    """Insert a raw CITATION field code, like Word/Zotero would leave behind."""
    run = paragraph.add_run()
    fld_begin = OxmlElement('w:r')
    r_pr = OxmlElement('w:fldChar')
    r_pr.set(qn('w:fldCharType'), 'begin')
    fld_begin.append(r_pr)
    paragraph._p.append(fld_begin)

    instr = OxmlElement('w:r')
    instr_text = OxmlElement('w:instrText')
    instr_text.set(qn('xml:space'), 'preserve')
    instr_text.text = ' ADDIN ZOTERO_ITEM CSL_CITATION {"citationItems":[{"id":1,"uris":["http://zotero.org/users/local/ABC123"]}]} '
    instr.append(instr_text)
    paragraph._p.append(instr)

    fld_sep = OxmlElement('w:r')
    sep = OxmlElement('w:fldChar')
    sep.set(qn('w:fldCharType'), 'separate')
    fld_sep.append(sep)
    paragraph._p.append(fld_sep)

    result = OxmlElement('w:r')
    t = OxmlElement('w:t')
    t.text = display_text
    result.append(t)
    paragraph._p.append(result)

    fld_end = OxmlElement('w:r')
    end = OxmlElement('w:fldChar')
    end.set(qn('w:fldCharType'), 'end')
    fld_end.append(end)
    paragraph._p.append(fld_end)

def build():
    fig1 = os.path.join(OUT_DIR, "chart_wages.png")
    fig2 = os.path.join(OUT_DIR, "chart_regional.png")
    make_placeholder_png(fig1, "Wage growth by industry, 2015-2025")
    make_placeholder_png(fig2, "Regional employment shares")

    doc = Document()

    # --- Page one: front matter (no cls macros exist in Word - just styled text) ---
    p = doc.add_paragraph()
    r = p.add_run("e61 Research Note | 14 August 2026 | No. 2026-11")
    r.bold = True

    h = doc.add_heading("Wages, inflation and the cost-of-living squeeze", level=0)

    p = doc.add_paragraph()
    r = p.add_run("Aaron Wong and Priya Kapoor")
    r.italic = True

    doc.add_heading("Key points", level=2)
    kp = doc.add_paragraph()
    kp.add_run("We find that real wage growth remained negative through most of 2024 "
                "before turning positive in early 2025.")
    for bullet in [
        "Nominal wage growth accelerated to 4.2 per cent over the year to June 2025.",
        "Inflation eased faster than wages adjusted, restoring real wage growth.",
        "Regional disparities in wage growth remain large, especially outside capital cities.",
    ]:
        b = doc.add_paragraph(style="List Bullet")
        b.add_run(bullet)

    p = doc.add_paragraph()
    p.add_run("JEL codes: ").bold = True
    p.add_run("E24, E31, J31")

    p = doc.add_paragraph()
    r = p.add_run(
        "Acknowledgements: the authors thank colleagues at the e61 Institute for "
        "helpful comments. The views expressed are those of the authors and not "
        "necessarily those of e61 Institute staff or affiliates."
    )
    r.italic = True
    r.font.size = Pt(9)

    # --- Body ---
    doc.add_heading("Introduction", level=1)
    doc.add_paragraph(
        "Australian households have experienced a sustained squeeze on living "
        "standards since 2021, driven by a combination of high inflation and "
        "sluggish nominal wage growth."
    )
    p = doc.add_paragraph("Earlier work has documented this pattern in detail ")
    add_zotero_field(p, "(Fitzgerald, 2020)")
    p.add_run(", and related evidence on regional labour markets is discussed below.")

    doc.add_heading("Data and methodology", level=1)
    doc.add_paragraph(
        "We use quarterly Wage Price Index and Consumer Price Index data from the "
        "Australian Bureau of Statistics, combined with payroll microdata."
    )

    doc.add_heading("Results", level=1)
    doc.add_paragraph(
        "Figure 1 shows nominal wage growth by industry over the past decade. "
        "As shown in Figure 1, mining and professional services led the recovery."
    )
    fig_p = doc.add_paragraph()
    fig_p.alignment = WD_ALIGN_PARAGRAPH.CENTER
    run = fig_p.add_run()
    run.add_picture(fig1, width=Inches(5))
    cap = doc.add_paragraph()
    cap.add_run("Figure 1: Nominal wage growth by industry").bold = True

    doc.add_paragraph(
        "Turning to regional patterns (Figure 2), employment growth outside "
        "capital cities lagged the national average across most of the period "
        "considered in this note."
    )
    fig_p2 = doc.add_paragraph()
    fig_p2.alignment = WD_ALIGN_PARAGRAPH.CENTER
    run2 = fig_p2.add_run()
    run2.add_picture(fig2, width=Inches(5))
    cap2 = doc.add_paragraph()
    cap2.add_run("Figure 2: Regional employment shares").bold = True

    doc.add_paragraph(
        "Table 1 summarises regression estimates of wage growth on regional and "
        "industry controls; see Table 1 for the full set of coefficients."
    )

    # --- Table with a merged header cell + a footnote row ---
    table = doc.add_table(rows=4, cols=3)
    table.style = "Table Grid"
    # Merge top-left header cell across two columns
    hdr_cells = table.rows[0].cells
    hdr_cells[0].text = "Variable"
    merged = hdr_cells[1].merge(hdr_cells[2])
    merged.text = "Model estimates"

    sub_cells = table.rows[1].cells
    sub_cells[0].text = ""
    sub_cells[1].text = "(1) Baseline"
    sub_cells[2].text = "(2) With controls"

    row2 = table.rows[2].cells
    row2[0].text = "Within CC = 1"
    row2[1].text = "0.063***"
    row2[2].text = "-0.081***"

    row3 = table.rows[3].cells
    row3[0].text = "Observations"
    row3[1].text = "65,585"
    row3[2].text = "47,277"

    note_p = doc.add_paragraph()
    note_run = note_p.add_run("Note: * p<0.1, ** p<0.05, *** p<0.01. Standard errors clustered by region.")
    note_run.italic = True
    note_run.font.size = Pt(8)

    cap3 = doc.add_paragraph()
    cap3.add_run("Table 1: Selected coefficients from wage growth regression").bold = True

    doc.add_paragraph(
        "Overall, these results are consistent with a broad-based, if uneven, "
        "recovery in real wages through 2025."
    )

    doc.save(os.path.join(OUT_DIR, "test_note_hard.docx"))
    print("wrote", os.path.join(OUT_DIR, "test_note_hard.docx"))

if __name__ == "__main__":
    build()
