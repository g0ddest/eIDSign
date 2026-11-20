import AppKit
import CoreGraphics
import Foundation
import PDFKit
import Testing
@testable import MDSignCore

@Suite struct SignaturePreparerTests {
    private let rect = CGRect(x: 50, y: 50, width: 200, height: 70)

    private func prepare(_ name: String, _ spec: SignatureFieldSpec) throws -> PreparedSignature {
        try SignaturePreparer.prepare(document: PDFDocumentModel(data: TestEnv.pdf(name)), spec: spec)
    }

    @Test func byteRangeCoversEverythingButContents() throws {
        let p = try prepare("classic", .fixture(rect: rect))
        #expect(p.byteRange[0] == 0); #expect(p.data[p.byteRange[1]] == UInt8(ascii: "<"))
        #expect(p.data[p.byteRange[2] - 1] == UInt8(ascii: ">")); #expect(p.byteRange[2] + p.byteRange[3] == p.data.count)
        #expect(p.contentsHexRange.count == 65_536)
        #expect(p.reservedBytes == 32_768)
        #expect(p.contentsHexRange.lowerBound == p.byteRange[1] + 1)
        #expect(p.contentsHexRange.upperBound == p.byteRange[2] - 1)
    }

    @Test func originalBytesStayPrefix() throws {
        let src = try TestEnv.pdf("classic")
        let p = try prepare("classic", .fixture(rect: rect))
        #expect(p.data.prefix(src.count) == src)
    }

    @Test func fieldStructure() throws {
        let spec = SignatureFieldSpec.fixture(rect: rect)
        let p = try prepare("classic", spec)
        let data = p.data
        let f = try PDFFile(data: data)
        let widget = try TestPDF.widget(data, page: 0)
        #expect(widget["FT"] == .name("Sig"))
        #expect(widget["Subtype"] == .name("Widget"))
        #expect(widget["F"] == .int(132))
        #expect(widget["T"] == .string(Data("Signature1".utf8)))
        let model = try PDFDocumentModel(data: data)
        #expect(widget["P"] == .ref(model.pages[0].ref))
        let r = try #require(widget["Rect"]?.arrayValue)
        #expect(try r.map { try #require(numeric($0)) } == [50, 50, 250, 120])

        let sig = try TestPDF.sigDict(data)
        #expect(sig["SubFilter"] == .name("ETSI.CAdES.detached"))
        #expect(sig["Filter"] == .name("Adobe.PPKLite"))
        #expect(sig["M"] == .string(Data(PDFDate.string(spec.signingDate).utf8)))
        #expect(sig["ByteRange"]?.arrayValue?.compactMap(\.intValue) == p.byteRange)
        #expect(sig["Contents"]?.stringBytes?.count == 32_768)

        let catalog = try TestPDF.catalog(data)
        let acro = try #require(try f.resolve(catalog["AcroForm"] ?? .null).dictValue)
        #expect(acro["SigFlags"] == .int(3))
        let fields = try #require(try f.resolve(acro["Fields"] ?? .null).arrayValue)
        let annots = try annotsOf(f, model.pages[0].ref)
        #expect(fields.contains { annots.contains($0) })
        #expect(try TestPDF.esicLevel(data) == 2)
        #expect(model.signatureFieldNames == ["Signature1"])
        #expect(try TestPDF.streams(data, widget, "AP").count == 1)
    }

    private func annotsOf(_ f: PDFFile, _ page: ObjRef) throws -> [PDFObject] {
        let pageDict = try #require(try f.object(page).dictValue)
        return try #require(try f.resolve(pageDict["Annots"] ?? .null).arrayValue)
    }

    private func numeric(_ o: PDFObject) -> Double? {
        switch o { case .int(let i): Double(i); case .real(let d): d; default: nil }
    }

    @Test func nonASCIITextStringsAreUTF16BE() throws {
        var spec = SignatureFieldSpec.fixture(rect: rect)
        spec.signerName = "Ion Popescu Ș"; spec.reason = "Sunt de acord"; spec.location = "Chișinău"
        let sig = try TestPDF.sigDict(prepare("classic", spec).data)
        #expect(sig["Name"]?.stringBytes?.prefix(2) == Data([0xFE, 0xFF]))
        #expect(sig["Location"]?.stringBytes?.prefix(2) == Data([0xFE, 0xFF]))
        #expect(sig["Reason"] == .string(Data("Sunt de acord".utf8)))
    }

    @Test func invisibleSignature() throws {
        let data = try prepare("classic", .fixture()).data
        let w = try TestPDF.widget(data, page: 0)
        let r = try #require(w["Rect"]?.arrayValue)
        #expect(try r.map { try #require(numeric($0)) } == [0, 0, 0, 0])
        #expect(w["AP"] == nil)
    }

    @Test func indirectAnnotsArrayIsUpdated() throws {
        let src = try TestEnv.pdf("annots-indirect")
        let before = try PDFFile(data: src)
        let model = try PDFDocumentModel(file: before)
        let pageDict = try #require(try before.object(model.pages[0].ref).dictValue)
        let oldAnnots = try #require(try before.resolve(pageDict["Annots"] ?? .null).arrayValue)
        #expect(pageDict["Annots"]?.refValue != nil)

        let data = try prepare("annots-indirect", .fixture(rect: rect)).data
        let after = try PDFFile(data: data)
        let newAnnots = try annotsOf(after, model.pages[0].ref)
        #expect(newAnnots.count == oldAnnots.count + 1)
        #expect(Array(newAnnots.prefix(oldAnnots.count)) == oldAnnots)
    }

    @Test func existingFormFieldsKept() throws {
        let data = try prepare("form", .fixture(rect: rect)).data
        let names = try PDFDocumentModel(data: data).signatureFieldNames
        #expect(names == ["Signature1"])
        let model = try PDFDocumentModel(data: data)
        #expect(model.uniqueSignatureFieldName() == "Signature2")
        let f = try PDFFile(data: data)
        let catalog = try TestPDF.catalog(data)
        let acro = try #require(try f.resolve(catalog["AcroForm"] ?? .null).dictValue)
        let fields = try #require(try f.resolve(acro["Fields"] ?? .null).arrayValue)
        let fieldNames = try fields.compactMap { try f.resolve($0).dictValue?["T"]?.stringBytes }.map { String(decoding: $0, as: UTF8.self) }
        #expect(fieldNames.contains("name")); #expect(fieldNames.contains("Signature1"))
    }

    @Test func existingSignatureGetsNextName() throws {
        let data = try prepare("already-signed", .fixture(rect: rect)).data
        let w = try TestPDF.widget(data, page: 0)
        #expect(w["T"] == .string(Data("Signature2".utf8)))
    }

    @Test func refusesCertifiedNoChanges() {
        #expect(throws: PDFError.certifiedNoChangesAllowed) { _ = try prepare("docmdp-p1", .fixture()) }
    }

    @Test func pageOutOfRange() {
        #expect(throws: PDFError.pageOutOfRange(99)) { _ = try prepare("classic", .fixture(page: 99)) }
    }

    @Test func embeddingPadsAndOverflows() throws {
        let p = try prepare("classic", .fixture(rect: rect))
        let cms = Data((0..<100).map { UInt8($0) })
        let out = try p.embedding(cms: cms)
        #expect(out.count == p.data.count)
        let hex = out[p.contentsHexRange]
        #expect(hex.prefix(200) == Data(cms.map { String(format: "%02X", $0) }.joined().utf8))
        #expect(hex.dropFirst(200).allSatisfy { $0 == UInt8(ascii: "0") })
        #expect(out[..<p.contentsHexRange.lowerBound] == p.data[..<p.contentsHexRange.lowerBound])
        #expect(out[p.contentsHexRange.upperBound...] == p.data[p.contentsHexRange.upperBound...])
        #expect(throws: PDFError.contentsOverflow(needed: 40_000, available: 32_768)) {
            _ = try p.embedding(cms: Data(count: 40_000))
        }
    }

    @Test func digestMatchesByteRange() throws {
        let p = try prepare("classic", .fixture(rect: rect))
        #expect(p.signedBytesDigest().count == 32)
        // Embedding must not change the signed bytes.
        let out = try p.embedding(cms: Data(repeating: 7, count: 500))
        let q = PreparedSignature(data: out, byteRange: p.byteRange, contentsHexRange: p.contentsHexRange)
        #expect(q.signedBytesDigest() == p.signedBytesDigest())
    }

    @Test func pdfa1ForcesOpaque() throws {
        let data = try prepare("pdfa1", .fixture(rect: rect)).data
        let w = try TestPDF.widget(data, page: 0)
        let form = try #require(try TestPDF.streams(data, w, "AP").first)
        let f = try PDFFile(data: data)
        let res = try #require(try f.resolve(form.dict["Resources"] ?? .null).dictValue)
        let xo = try #require(try f.resolve(res["XObject"] ?? .null).dictValue)
        let imRef = try #require(xo["Im1"])
        guard case .stream(let img) = try f.resolve(imRef) else { Issue.record("no image"); return }
        #expect(img.dict["SMask"] == nil)
    }

    @Test func transparentImageGetsSMask() throws {
        let data = try prepare("classic", .fixture(rect: rect)).data
        let w = try TestPDF.widget(data, page: 0)
        let form = try #require(try TestPDF.streams(data, w, "AP").first)
        let f = try PDFFile(data: data)
        let res = try #require(try f.resolve(form.dict["Resources"] ?? .null).dictValue)
        let xo = try #require(try f.resolve(res["XObject"] ?? .null).dictValue)
        let imRef = try #require(xo["Im1"])
        guard case .stream(let img) = try f.resolve(imRef) else { Issue.record("no image"); return }
        #expect(img.dict["SMask"]?.refValue != nil)
    }

    /// classic.pdf with the first page's /Rotate set to 180 (incremental update).
    private func classicRotated180() throws -> Data {
        let src = try TestEnv.pdf("classic")
        let f = try PDFFile(data: src)
        let model = try PDFDocumentModel(file: f)
        var page = try #require(try f.object(model.pages[0].ref).dictValue)
        page["Rotate"] = .int(180)
        var u = IncrementalUpdate(file: f)
        u.set(model.pages[0].ref, .dict(page))
        return u.write().data
    }

    @Test(arguments: [0, 1, 2]) func stampUprightOnRotatedPages(page: Int) throws {
        let data = try TestEnv.pdf("rotated")
        let model = try PDFDocumentModel(data: data)
        try assertStampUpright(data: data, page: page, rotate: model.pages[page].rotate)
    }

    @Test func stampUprightOnRotate180() throws {
        try assertStampUpright(data: classicRotated180(), page: 0, rotate: 180)
    }

    private func assertStampUpright(data: Data, page: Int, rotate: Int) throws {
        let model = try PDFDocumentModel(data: data)
        let info = model.pages[page]
        #expect(info.rotate == rotate)
        // Stamp occupies a 200x80 unrotated rect, i.e. 200 wide x 80 tall in page space.
        let stampRect = CGRect(x: 100, y: 200, width: 200, height: 80)
        let prepared = try SignaturePreparer.prepare(document: model, spec: .fixture(page: page, rect: stampRect))
        let out = try prepared.embedding(cms: Data(repeating: 1, count: 64))

        // PDFKit does not paint /Widget annotations on pages with /Rotate != 0 (poppler does, and so does PDFKit
        // for the identical appearance on a /Stamp). Re-label the widget in-place (same byte length) so PDFKit
        // renders the very same appearance stream.
        var rendered = out
        let widgetName = Data("/Subtype /Widget".utf8)
        let r = try #require(rendered.range(of: widgetName, options: .backwards))
        rendered.replaceSubrange(r, with: Data("/Subtype /Stamp ".utf8))
        let doc = try #require(PDFDocument(data: rendered))
        let pdfPage = try #require(doc.page(at: page))
        let W = info.cropBox.width, H = info.cropBox.height
        let screen = (rotate % 180 == 0) ? CGSize(width: W, height: H) : CGSize(width: H, height: W)
        let thumb = pdfPage.thumbnail(of: screen, for: .cropBox)
        let cg = try #require(thumb.cgImage(forProposedRect: nil, context: nil, hints: nil))
        let rep = NSBitmapImageRep(cgImage: cg)
        let scale = CGFloat(rep.pixelsWide) / screen.width

        // Map an unrotated point to screen coordinates (y up) for the displayed page.
        func toScreen(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            let dx = x - info.cropBox.minX, dy = y - info.cropBox.minY
            switch rotate {
            case 90: return CGPoint(x: dy, y: W - dx)
            case 180: return CGPoint(x: W - dx, y: H - dy)
            case 270: return CGPoint(x: H - dy, y: dx)
            default: return CGPoint(x: dx, y: dy)
            }
        }
        let c = toScreen(stampRect.midX, stampRect.midY)
        let displayedHeight = rotate % 180 == 0 ? stampRect.height : stampRect.width
        func color(atScreenY sy: CGFloat) throws -> (r: Double, g: Double, b: Double) {
            let px = Int(c.x * scale), py = Int((screen.height - sy) * scale)
            let col = try #require(rep.colorAt(x: px, y: py)?.usingColorSpace(.sRGB))
            return (col.redComponent, col.greenComponent, col.blueComponent)
        }
        let top = try color(atScreenY: c.y + displayedHeight / 4)
        let bottom = try color(atScreenY: c.y - displayedHeight / 4)
        #expect(top.r > 0.8 && top.b < 0.3, "top should be red, got \(top)")
        #expect(bottom.b > 0.8 && bottom.r < 0.3, "bottom should be blue, got \(bottom)")
    }

    @Test(.enabled(if: TestEnv.integration)) func preservesExistingSignature() throws {
        let p = try prepare("already-signed", .fixture(rect: rect))
        let out = try p.embedding(cms: Data(repeating: 1, count: 64))
        let result = try ExternalTools.pdfsig(out)
        let text = result.stdout + result.stderr
        let first = try #require(text.range(of: "Signature #1"))
        let second = text.range(of: "Signature #2")
        let section = text[first.lowerBound..<(second?.lowerBound ?? text.endIndex)]
        #expect(section.contains("Signature is Valid."), "\(text)")
    }
}
