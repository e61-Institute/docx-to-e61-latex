"""Second synthetic test draft: caption-before-image, narrative + unresolved
citations, no JEL/acknowledgements (front matter should degrade gracefully
when those fields are simply absent, not error)."""
import os
from docx import Document
from docx.shared import Inches, Pt
from docx.enum.text import WD_ALIGN_PARAGRAPH
from PIL import Image, ImageDraw

OUT_DIR = os.path.dirname(os.path.abspath(__file__))

def make_placeholder_png(path, text, size=(900, 500), color=(230, 220, 200)):
    img = Image.new("RGB", size, color=color)
    d = ImageDraw.Draw(img)
    d.rectangle([10, 10, size[0]-10, size[1]-10], outline=(100, 80, 60), width=3)
    d.text((30, 30), text, fill=(40, 30, 20))
    img.save(path)

def build():
    fig1 = os.path.join(OUT_DIR, "chart_migration.png")
    make_placeholder_png(fig1, "Interstate migration, 2018-2025")

    doc = Document()
    p = doc.add_paragraph()
    p.add_run("e61 Research Note | 3 March 2026").bold = True
    doc.add_heading("Where Australians are moving and why", level=0)
    p = doc.add_paragraph()
    p.add_run("Sam Nguyen").italic = True

    doc.add_heading("Key points", level=2)
    kp = doc.add_paragraph()
    kp.add_run("Interstate migration to regional areas has not reversed since the pandemic peak.")
    b = doc.add_paragraph(style="List Bullet")
    b.add_run("Net interstate migration to regional Queensland remains elevated.")

    doc.add_heading("Introduction", level=1)
    doc.add_paragraph(
        "Smith (2020) argues that remote work permanently shifted migration patterns, "
        "though Nguyen and Patel (2099) find limited long-run effects."
    )
    doc.add_paragraph(
        "This finding is consistent with related work (Ziffer, 2020)."
    )

    doc.add_heading("Migration patterns", level=1)
    cap = doc.add_paragraph()
    cap.add_run("Figure 1: Interstate migration by destination state").bold = True
    fig_p = doc.add_paragraph()
    fig_p.alignment = WD_ALIGN_PARAGRAPH.CENTER
    run = fig_p.add_run()
    run.add_picture(fig1, width=Inches(5))
    doc.add_paragraph(
        "As Figure 1 illustrates, Queensland and Western Australia recorded the largest net inflows."
    )

    doc.save(os.path.join(OUT_DIR, "test_note_simple.docx"))
    print("wrote", os.path.join(OUT_DIR, "test_note_simple.docx"))

if __name__ == "__main__":
    build()
