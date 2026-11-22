import CoreGraphics
import Foundation
import Testing
@testable import EIDSignCore

@Suite struct PDFDocumentModelTests {
    // MARK: - Corpus (from the brief)

    @Test func flattensNestedPageTreeInOrder() throws {
        #expect(try PDFDocumentModel(data: TestEnv.pdf("multipage")).pages.map { Int($0.mediaBox.width) } == [600, 601, 602, 603, 604])
        let pages = try PDFDocumentModel(data: TestEnv.pdf("multipage")).pages
        #expect(pages.map(\.index) == [0, 1, 2, 3, 4])
    }

    @Test func pageGeometry() throws {
        #expect(try PDFDocumentModel(data: TestEnv.pdf("rotated")).pages.map(\.rotate) == [0, 90, 270])
        let c = try PDFDocumentModel(data: TestEnv.pdf("cropbox")).pages[0]
        #expect(c.cropBox == CGRect(x: 36, y: 36, width: 540, height: 720))
        #expect(c.mediaBox == CGRect(x: 0, y: 0, width: 612, height: 792))
    }

    @Test func pagesInsideObjectStreams() throws {
        let data = try TestEnv.pdf("objstm")
        let model = try PDFDocumentModel(data: data)
        let f = model.file
        let expected = try f.objectRefs.filter { try f.object($0).dictValue?["Type"]?.nameValue == "Page" }.count
        #expect(expected > 0)
        #expect(model.pages.count == expected)
        for p in model.pages { #expect(try f.object(p.ref).dictValue?["Type"]?.nameValue == "Page") }
    }

    @Test func formsAndSignatures() throws {
        let s = try PDFDocumentModel(data: TestEnv.pdf("already-signed"))
        #expect(s.signedFieldCount == 1)
        #expect(s.signatureFieldNames == ["Signature1"])
        #expect(s.uniqueSignatureFieldName() == "Signature2")
        #expect(try PDFDocumentModel(data: TestEnv.pdf("form")).uniqueSignatureFieldName() == "Signature1")
    }

    @Test func flags() throws {
        #expect(try PDFDocumentModel(data: TestEnv.pdf("pdfa1")).isPDFA1)
        #expect(try !PDFDocumentModel(data: TestEnv.pdf("classic")).isPDFA1)
        #expect(try PDFDocumentModel(data: TestEnv.pdf("docmdp-p1")).docMDPPermission == 1)
        #expect(try PDFDocumentModel(data: TestEnv.pdf("classic")).docMDPPermission == nil)
    }

    // MARK: - Synthetic documents

    /// Builds a classic-xref PDF; `objects[i]` is the body of object `i + 1` (object 1 must be the catalog).
    private func makePDF(_ objects: [String]) -> Data {
        var pdf = Data("%PDF-1.4\n".utf8)
        var offsets: [Int] = []
        for (i, body) in objects.enumerated() {
            offsets.append(pdf.count)
            pdf += Data("\(i + 1) 0 obj\n\(body)\nendobj\n".utf8)
        }
        let xref = pdf.count
        var table = "xref\n0 \(objects.count + 1)\n0000000000 65535 f \n"
        for o in offsets { table += String(format: "%010d 00000 n \n", o) }
        table += "trailer\n<< /Size \(objects.count + 1) /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n"
        return pdf + Data(table.utf8)
    }

    private func model(_ objects: [String]) throws -> PDFDocumentModel {
        try PDFDocumentModel(data: makePDF(objects))
    }

    private func stream(_ dict: String, _ body: String) -> String {
        "<< \(dict) /Length \(body.utf8.count) >>\nstream\n\(body)\nendstream"
    }

    // MARK: - Page tree

    @Test func pageTreeCycleTerminates() throws {
        let m = try model([
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Kids [2 0 R 3 0 R 4 0 R] /Count 2 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 100 100] >>",
            "<< /Type /Pages /Kids [2 0 R 4 0 R] /Parent 2 0 R >>",
        ])
        #expect(m.pages.count == 1)
    }

    @Test func samePageReferencedTwiceIsListedOnce() throws {
        let m = try model([
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Kids [3 0 R 3 0 R] >>",
            "<< /Type /Page /MediaBox [0 0 100 100] >>",
        ])
        #expect(m.pages.count == 1)
    }

    @Test func danglingAndNonDictionaryKidsAreSkipped() throws {
        let m = try model([
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Kids [99 0 R 4 0 R 3 0 R null 7] /Count 9 >>",
            "<< /Type /Page /MediaBox [0 0 100 100] >>",
            "42",
        ])
        #expect(m.pages.map(\.ref) == [ObjRef(num: 3, gen: 0)])
    }

    @Test func excessiveDepthIsCapped() throws {
        var objects = ["<< /Type /Catalog /Pages 2 0 R >>"]
        let depth = 200
        for i in 0..<depth { objects.append("<< /Type /Pages /Kids [\(i + 3) 0 R] >>") }
        objects.append("<< /Type /Page /MediaBox [0 0 100 100] >>")
        #expect(throws: PDFError.self) { _ = try model(objects) }
    }

    @Test func missingPagesOrNoPagesIsMalformed() {
        #expect(throws: PDFError.self) { _ = try model(["<< /Type /Catalog >>"]) }
        #expect(throws: PDFError.self) {
            _ = try model(["<< /Type /Catalog /Pages 2 0 R >>", "<< /Type /Pages /Kids [] /Count 0 >>"])
        }
        #expect(throws: PDFError.self) {
            _ = try model(["<< /Type /Catalog /Pages 2 0 R >>", "<< /Type /Pages /Kids [5 0 R] >>"])
        }
    }

    // MARK: - Geometry

    private func pageModel(_ pageEntries: String, pagesEntries: String = "") throws -> PDFPageInfo {
        try model([
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Kids [3 0 R] \(pagesEntries) >>",
            "<< /Type /Page /Parent 2 0 R \(pageEntries) >>",
        ]).pages[0]
    }

    @Test(arguments: [(-90, 270), (45, 0), (450, 90), (360, 0), (180, 180), (-360, 0), (-45, 0)])
    func rotateNormalization(raw: Int, expected: Int) throws {
        #expect(try pageModel("/Rotate \(raw)").rotate == expected)
    }

    @Test func rotateIsInherited() throws {
        #expect(try pageModel("", pagesEntries: "/Rotate 90").rotate == 90)
        #expect(try pageModel("/Rotate 180", pagesEntries: "/Rotate 90").rotate == 180)
        #expect(try pageModel("").rotate == 0)
    }

    @Test func mediaBoxNormalizedAndDefaulted() throws {
        #expect(try pageModel("/MediaBox [100 200 0 0]").mediaBox == CGRect(x: 0, y: 0, width: 100, height: 200))
        #expect(try pageModel("/MediaBox [0 0 100.5 200.25]").mediaBox == CGRect(x: 0, y: 0, width: 100.5, height: 200.25))
        #expect(try pageModel("").mediaBox == CGRect(x: 0, y: 0, width: 612, height: 792))
        #expect(try pageModel("/MediaBox [0 0 100]").mediaBox == CGRect(x: 0, y: 0, width: 612, height: 792))
        #expect(try pageModel("/MediaBox [0 0 /A 100]").mediaBox == CGRect(x: 0, y: 0, width: 612, height: 792))
        // An invalid own box falls back to the inherited one.
        #expect(try pageModel("/MediaBox [0 0 100]", pagesEntries: "/MediaBox [0 0 300 400]").mediaBox
            == CGRect(x: 0, y: 0, width: 300, height: 400))
    }

    @Test func cropBoxDefaultsAndIntersection() throws {
        let page = try pageModel("/MediaBox [0 0 200 200]")
        #expect(page.cropBox == page.mediaBox)
        #expect(try pageModel("/MediaBox [0 0 200 200] /CropBox [100 100 400 400]").cropBox
            == CGRect(x: 100, y: 100, width: 100, height: 100))
        #expect(try pageModel("/MediaBox [0 0 200 200] /CropBox [300 300 400 400]").cropBox
            == CGRect(x: 0, y: 0, width: 200, height: 200))
        #expect(try pageModel("/MediaBox [0 0 200 200] /CropBox [10 10 10 50]").cropBox
            == CGRect(x: 0, y: 0, width: 200, height: 200))
    }

    // MARK: - Fields

    private func formModel(_ fields: String, extra: [String] = []) throws -> PDFDocumentModel {
        try model([
            "<< /Type /Catalog /Pages 2 0 R /AcroForm << /Fields [\(fields)] >> >>",
            "<< /Type /Pages /Kids [3 0 R] >>",
            "<< /Type /Page /MediaBox [0 0 100 100] >>",
        ] + extra)
    }

    @Test func nestedFieldNamesAndInheritedFieldType() throws {
        let m = try formModel("4 0 R 7 0 R", extra: [
            "<< /T (outer) /FT /Sig /Kids [5 0 R 6 0 R] >>",
            "<< /T (inner) /Parent 4 0 R /V << /Type /Sig >> >>",
            "<< /T (other) /Parent 4 0 R >>",
            "<< /T (text) /FT /Tx >>",
        ])
        #expect(m.signatureFieldNames == ["outer.inner", "outer.other"])
        #expect(m.signedFieldCount == 1)
    }

    @Test func widgetKidsWithoutTitleDoNotDuplicateTheField() throws {
        let m = try formModel("4 0 R", extra: [
            "<< /T (sig) /FT /Sig /Kids [5 0 R 6 0 R] >>",
            "<< /Parent 4 0 R /Subtype /Widget >>",
            "<< /Parent 4 0 R /Subtype /Widget >>",
        ])
        #expect(m.signatureFieldNames == ["sig"])
        #expect(m.signedFieldCount == 0)
    }

    @Test func utf16BEAndPDFDocEncodedNames() throws {
        // <FEFF041F0440> = "Пр"; (caf\351) = "café" in PDFDocEncoding.
        let m = try formModel("4 0 R 5 0 R", extra: [
            "<< /T <FEFF041F0440> /FT /Sig >>",
            "<< /T (caf\\351) /FT /Sig >>",
        ])
        #expect(m.signatureFieldNames == ["Пр", "café"])
    }

    @Test func uniqueNameSkipsEveryExistingFieldName() throws {
        let m = try formModel("4 0 R 5 0 R", extra: [
            "<< /T (Signature1) /FT /Tx >>",
            "<< /T (Signature2) /FT /Sig >>",
        ])
        #expect(m.uniqueSignatureFieldName() == "Signature3")
    }

    @Test func fieldTreeCycleTerminates() throws {
        let m = try formModel("4 0 R", extra: [
            "<< /T (a) /FT /Sig /Kids [4 0 R 5 0 R] >>",
            "<< /T (b) /Kids [4 0 R] >>",
        ])
        #expect(m.signatureFieldNames.count <= 2)
        #expect(m.uniqueSignatureFieldName() == "Signature1")
    }

    @Test func danglingFieldsAreIgnored() throws {
        let m = try formModel("99 0 R 4 0 R", extra: ["<< /T (s) /FT /Sig >>"])
        #expect(m.signatureFieldNames == ["s"])
    }

    @Test func noAcroFormMeansNoFields() throws {
        let m = try PDFDocumentModel(data: TestEnv.pdf("classic"))
        #expect(m.signatureFieldNames.isEmpty)
        #expect(m.signedFieldCount == 0)
        #expect(m.uniqueSignatureFieldName() == "Signature1")
    }

    // MARK: - Flags

    private func metadataModel(_ dict: String, _ xmp: String) throws -> PDFDocumentModel {
        try model([
            "<< /Type /Catalog /Pages 2 0 R /Metadata 4 0 R >>",
            "<< /Type /Pages /Kids [3 0 R] >>",
            "<< /Type /Page /MediaBox [0 0 100 100] >>",
            stream(dict, xmp),
        ])
    }

    @Test(arguments: [
        "<rdf:Description pdfaid:part=\"1\" pdfaid:conformance=\"B\"/>",
        "<rdf:Description pdfaid:part='1'/>",
        "<pdfaid:part>1</pdfaid:part>",
        "<pdfaid:part xmlns:pdfaid=\"http://www.aiim.org/pdfa/ns/id/\">1</pdfaid:part>",
    ])
    func pdfa1Forms(xmp: String) throws {
        #expect(try metadataModel("/Type /Metadata /Subtype /XML", xmp).isPDFA1)
    }

    @Test func otherPDFAPartsAndBrokenMetadataAreNotPDFA1() throws {
        #expect(try !metadataModel("/Type /Metadata", "<pdfaid:part>2</pdfaid:part>").isPDFA1)
        #expect(try !metadataModel("/Type /Metadata", "<pdfaid:part>12</pdfaid:part>").isPDFA1)
        #expect(try !metadataModel("/Type /Metadata /Filter /FlateDecode", "not flate data").isPDFA1)
        #expect(try !metadataModel("/Type /Metadata /Filter /DCTDecode", "pdfaid:part=\"1\"").isPDFA1)
    }

    @Test(arguments: [
        "<rdf:Description pdfaid:part=\"10\"/>",
        "<pdfaid:part>1x</pdfaid:part>",
        "<pdfaid:part>10</pdfaid:part>",
        "<pdfaid:partner>1</pdfaid:partner>",
        "<pdfaid:part>1",
    ])
    func pdfa1Rejections(xmp: String) throws {
        #expect(try !metadataModel("/Type /Metadata", xmp).isPDFA1)
    }

    @Test func pdfa1DetectionIsLinearOnHostileXMP() throws {
        let xmp = String(repeating: "<pdfaid:part ", count: 16_000)
        let start = ContinuousClock.now
        #expect(try !metadataModel("/Type /Metadata", xmp).isPDFA1)
        #expect(ContinuousClock.now - start < .seconds(2))
    }

    @Test func selfListingFieldKidsAreLinear() throws {
        let kids = String(repeating: "4 0 R ", count: 8000)
        let start = ContinuousClock.now
        let m = try formModel("4 0 R", extra: ["<< /T (a) /FT /Sig /Kids [\(kids)] >>"])
        #expect(m.signatureFieldNames == ["a"])
        #expect(ContinuousClock.now - start < .seconds(2))
    }

    private func permsModel(_ sigDict: String) throws -> PDFDocumentModel {
        try model([
            "<< /Type /Catalog /Pages 2 0 R /Perms << /DocMDP 4 0 R >> >>",
            "<< /Type /Pages /Kids [3 0 R] >>",
            "<< /Type /Page /MediaBox [0 0 100 100] >>",
            sigDict,
        ])
    }

    /// Whole-number reals are numbers too: `/Rotate 90.0` rotates, and DocMDP `/P 1.0` forbids changes (misreading it
    /// as the default 2 would let us sign a no-changes certified document and break the certification).
    @Test func wholeNumberRealsAreAccepted() throws {
        #expect(try pageModel("/Rotate 90.0").rotate == 90)
        #expect(try pageModel("/Rotate -90.0").rotate == 270)
        #expect(try pageModel("/Rotate 90.5").rotate == 0)          // not a whole number: ignored, as before
        #expect(try pageModel("", pagesEntries: "/Rotate 180.0").rotate == 180)
        let certified = try permsModel("<< /Reference [<< /TransformMethod /DocMDP /TransformParams << /P 1.0 >> >>] >>")
        #expect(certified.docMDPPermission == 1)
        #expect(throws: PDFError.certifiedNoChangesAllowed) { _ = try SignaturePreparer.prepare(document: certified, spec: .fixture()) }
        #expect(try permsModel("<< /Reference [<< /TransformMethod /DocMDP /TransformParams << /P 3.0 >> >>] >>")
            .docMDPPermission == 3)
    }

    @Test func docMDPParameters() throws {
        #expect(try permsModel("<< /Type /Sig /Reference [<< /TransformMethod /DocMDP /TransformParams << /P 3 >> >>] >>")
            .docMDPPermission == 3)
        // The DocMDP entry wins over an earlier non-DocMDP one.
        #expect(try permsModel("<< /Reference [<< /TransformMethod /UR3 >> << /TransformMethod /DocMDP /TransformParams << /P 1 >> >>] >>")
            .docMDPPermission == 1)
        // Without /P, DocMDP defaults to 2.
        #expect(try permsModel("<< /Reference [<< /TransformMethod /DocMDP /TransformParams << >> >>] >>").docMDPPermission == 2)
        #expect(try permsModel("<< /Reference [<< /TransformMethod /DocMDP >>] >>").docMDPPermission == 2)
    }
}
