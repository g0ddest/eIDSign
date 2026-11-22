#!/usr/bin/env python
"""Generates the committed PDF test corpus in Tests/EIDSignCoreTests/Fixtures/pdf.

Run with:  .venv/bin/python -I scripts/make-pdf-corpus.py
Signatures use the generated test PKI only (Fixtures/pki).
"""
import io
import re
import shutil
import sys
from pathlib import Path

import pikepdf
from pikepdf import Array, Dictionary, Name, Pdf, String

ROOT = Path(__file__).resolve().parent.parent
OUT = ROOT / "Tests/EIDSignCoreTests/Fixtures/pdf"
PKI = ROOT / "Tests/EIDSignCoreTests/Fixtures/pki"


def content_stream(pdf: Pdf, label: str, w: float, h: float):
    text = f"BT /F1 18 Tf 40 {int(h) - 60} Td ({label}) Tj ET\n40 40 {int(w) - 80} 60 re S\n"
    return pdf.make_stream(text.encode("ascii"))


def font(pdf: Pdf):
    return pdf.make_indirect(
        Dictionary(Type=Name.Font, Subtype=Name.Type1, BaseFont=Name.Helvetica)
    )


def make_page(pdf: Pdf, parent, label: str, w=612, h=792, media_box=True, **extra):
    page = Dictionary(
        Type=Name.Page,
        Parent=parent,
        Resources=Dictionary(Font=Dictionary(F1=font(pdf))),
        Contents=content_stream(pdf, label, w, h),
    )
    if media_box:
        page["/MediaBox"] = Array([0, 0, w, h])
    for k, v in extra.items():
        page["/" + k] = v
    return pdf.make_indirect(page)


def flat_pdf(labels_and_sizes, page_extra_by_index=None):
    """New PDF whose pages hang directly off the root /Pages node."""
    page_extra_by_index = page_extra_by_index or {}
    pdf = Pdf.new()
    pages = pdf.Root.Pages
    kids = Array()
    for i, (label, w, h) in enumerate(labels_and_sizes):
        kids.append(make_page(pdf, pages, label, w, h, **page_extra_by_index.get(i, {})))
    pages.Kids = kids
    pages.Count = len(kids)
    return pdf


def save(pdf: Pdf, name: str, **kwargs):
    kwargs.setdefault("object_stream_mode", pikepdf.ObjectStreamMode.disable)
    kwargs.setdefault("static_id", True)
    pdf.save(OUT / name, **kwargs)


def classic():
    save(flat_pdf([("classic", 612, 792)]), "classic.pdf")


def multipage():
    pdf = Pdf.new()
    root_pages = pdf.Root.Pages
    node_a = pdf.make_indirect(Dictionary(Type=Name.Pages, Parent=root_pages, Kids=Array(), Count=0))
    node_b = pdf.make_indirect(
        Dictionary(Type=Name.Pages, Parent=root_pages, Kids=Array(), Count=0,
                   MediaBox=Array([0, 0, 603, 800]))
    )
    for i in range(5):
        node = node_a if i < 3 else node_b
        # Page index 3 has no /MediaBox of its own: it inherits width 603 from node_b.
        page = make_page(pdf, node, f"page {i}", 600 + i, 800, media_box=(i != 3))
        node.Kids.append(page)
        node.Count += 1
    root_pages.Kids = Array([node_a, node_b])
    root_pages.Count = 5
    save(pdf, "multipage.pdf")


def objstm():
    pdf = flat_pdf([("objstm 1", 612, 792), ("objstm 2", 612, 792)])
    save(pdf, "objstm.pdf", object_stream_mode=pikepdf.ObjectStreamMode.generate)


def linearized():
    save(flat_pdf([("linearized", 612, 792)]), "linearized.pdf", linearize=True)


def rotated():
    pdf = flat_pdf(
        [(f"rotate {r}", 612, 792) for r in (0, 90, 270)],
        {i: {"Rotate": r} for i, r in enumerate((0, 90, 270))},
    )
    save(pdf, "rotated.pdf")


def cropbox():
    pdf = flat_pdf([("cropbox", 612, 792)], {0: {"CropBox": Array([36, 36, 576, 756])}})
    save(pdf, "cropbox.pdf")


def form():
    pdf = flat_pdf([("form", 612, 792)])
    page = pdf.pages[0].obj
    field = pdf.make_indirect(
        Dictionary(
            Type=Name.Annot, Subtype=Name.Widget, FT=Name.Tx, T=String("name"), V=String(""),
            Rect=Array([100, 600, 300, 630]), F=4, P=page, DA=String("/Helv 12 Tf 0 g"),
        )
    )
    page.Annots = Array([field])
    pdf.Root.AcroForm = Dictionary(
        Fields=Array([field]),
        DA=String("/Helv 0 Tf 0 g"),
        DR=Dictionary(Font=Dictionary(Helv=font(pdf))),
    )
    save(pdf, "form.pdf")


def annots_indirect():
    pdf = flat_pdf([("annots", 612, 792)])
    page = pdf.pages[0].obj
    annot = pdf.make_indirect(
        Dictionary(
            Type=Name.Annot, Subtype=Name.Text, Rect=Array([100, 600, 120, 620]),
            Contents=String("note"), F=4, P=page,
        )
    )
    page.Annots = pdf.make_indirect(Array([annot]))
    save(pdf, "annots-indirect.pdf")


def annots_shared():
    """Two pages listing one indirect /Annots array, as page-duplicating tools and object-merging optimizers write
    them: an empty array, and one holding a text annotation."""
    for name, with_note in (("annots-shared-empty", False), ("annots-shared", True)):
        pdf = flat_pdf([(f"{name} 1", 612, 792), (f"{name} 2", 612, 792)])
        items = Array()
        if with_note:
            items.append(pdf.make_indirect(
                Dictionary(
                    Type=Name.Annot, Subtype=Name.Text, Rect=Array([100, 600, 120, 620]),
                    Contents=String("shared note"), F=4,
                )
            ))
        shared = pdf.make_indirect(items)
        for page in pdf.pages:
            page.obj.Annots = shared
        save(pdf, f"{name}.pdf")


def pdfa1():
    pdf = flat_pdf([("pdfa1", 612, 792)])
    with pdf.open_metadata(set_pikepdf_as_editor=False) as meta:
        meta["pdfaid:part"] = "1"
        meta["pdfaid:conformance"] = "B"
        meta["dc:title"] = "PDF/A-1 test"
    save(pdf, "pdfa1.pdf")


def encrypted():
    for name, user in (("encrypted-user", "user"), ("encrypted-owner", "")):
        pdf = flat_pdf([(name, 612, 792)])
        save(pdf, f"{name}.pdf", encryption=pikepdf.Encryption(user=user, owner="owner"))


def broken_xref():
    data = (OUT / "classic.pdf").read_bytes()
    start = int(re.search(rb"startxref\s+(\d+)", data).group(1))
    head, tail = data[:start], data[start:]
    m = re.match(rb"xref\s+", tail)
    pos = m.end()
    out = bytearray(tail)
    shifted = 0
    while True:
        sub = re.compile(rb"(\d+) (\d+)\s*\n").match(tail, pos)
        if not sub:
            break
        count = int(sub.group(2))
        pos = sub.end()
        for _ in range(count):
            entry = tail[pos:pos + 20]
            if entry[17:18] == b"n":
                off = int(entry[:10]) + 7
                out[pos:pos + 10] = b"%010d" % off
                shifted += 1
            pos += 20
    assert shifted > 0
    (OUT / "broken-xref.pdf").write_bytes(head + bytes(out))


def sign(src: str, dst: str, certify: bool):
    from pyhanko.keys import load_cert_from_pemder
    from pyhanko.pdf_utils.incremental_writer import IncrementalPdfFileWriter
    from pyhanko.sign import fields, signers

    signer = signers.SimpleSigner.load(
        str(PKI / "signer-rsa.key.pem"), str(PKI / "signer-rsa.pem"),
        ca_chain_files=(str(PKI / "sub-ca.pem"), str(PKI / "root-ca.pem")),
        key_passphrase=None,
    )
    with open(OUT / src, "rb") as inf:
        writer = IncrementalPdfFileWriter(inf)
        fields.append_signature_field(writer, fields.SigFieldSpec("Signature1", box=(40, 600, 240, 660)))
        meta = signers.PdfSignatureMetadata(
            field_name="Signature1",
            certify=certify,
            docmdp_permissions=fields.MDPPerm.NO_CHANGES if certify else None,
        )
        out = signers.sign_pdf(writer, meta, signer=signer)
    (OUT / dst).write_bytes(out.getvalue())


def main():
    OUT.mkdir(parents=True, exist_ok=True)
    classic()
    multipage()
    objstm()
    linearized()
    rotated()
    cropbox()
    form()
    annots_indirect()
    annots_shared()
    pdfa1()
    encrypted()
    broken_xref()
    # Signed variants start from their own small base file.
    save(flat_pdf([("signed base", 612, 792)]), "_signed-base.pdf")
    sign("_signed-base.pdf", "already-signed.pdf", certify=False)
    sign("_signed-base.pdf", "docmdp-p1.pdf", certify=True)
    (OUT / "_signed-base.pdf").unlink()
    print("corpus written to", OUT)


if __name__ == "__main__":
    sys.exit(main())
