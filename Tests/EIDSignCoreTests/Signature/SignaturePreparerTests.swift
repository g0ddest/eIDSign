import AppKit
import CoreGraphics
import Foundation
import ImageIO
import PDFKit
import Testing
@testable import EIDSignCore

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

    // MARK: Arrays other pages list as /Annots are never modified

    /// Pages 1 and 2 list one indirect /Annots array. Signing page 1 must leave that array as it is (page 2 would list
    /// the widget and show the stamp too): page 1 gets its own direct array with the old items plus the widget.
    @Test(arguments: ["annots-shared-empty", "annots-shared"]) func sharedAnnotsArrayIsLeftUntouched(name: String) async throws {
        let src = try TestEnv.pdf(name)
        let before = try PDFFile(data: src)
        let model = try PDFDocumentModel(file: before)
        let shared = try #require(try before.object(model.pages[0].ref).dictValue?["Annots"]?.refValue)
        #expect(try before.object(model.pages[1].ref).dictValue?["Annots"]?.refValue == shared)
        let sharedItems = try #require(try before.object(shared).arrayValue)

        var options = SigningOptions(); options.tsaURL = nil   // a real (software key) signature, B-B, for pdfsig
        let signed = try await TestEnv.signer(http: FakeHTTPClient.pki()).sign(
            pdf: src, field: .fixture(page: 0, rect: rect), identity: TestEnv.identity("signer-rsa"), options: options,
            pin: TestEnv.pin).pdf

        let after = try PDFFile(data: signed)
        let annots1 = try annotsOf(after, model.pages[0].ref), annots2 = try annotsOf(after, model.pages[1].ref)
        #expect(annots1.count == sharedItems.count + 1)
        #expect(Array(annots1.prefix(sharedItems.count)) == sharedItems)
        let widget = try #require(annots1.last)
        #expect(!annots2.contains(widget))
        #expect(annots2 == sharedItems)
        #expect(try after.object(model.pages[1].ref).dictValue?["Annots"]?.refValue == shared)
        // The shared object was not rewritten: same value, still served from its original offset.
        #expect(try after.object(shared) == .array(sharedItems))
        #expect(after.objectOffset(shared) == before.objectOffset(shared))
        #expect(try PDFDocumentModel(data: signed).signatureFieldNames == ["Signature1"])

        if TestEnv.integration {
            let q = try await ExternalTools.qpdfCheck(signed)
            #expect(q.status == 0, Comment(rawValue: q.stdout + q.stderr))
            #expect(q.stdout.contains("No syntax or stream encoding errors found"), Comment(rawValue: q.stdout))
            let s = try await ExternalTools.pdfsig(signed)
            #expect(s.stdout.contains("Signature is Valid."), Comment(rawValue: s.stdout))
            #expect(s.stdout.contains("Total document signed"), Comment(rawValue: s.stdout))
        }
    }

    /// Some generators reuse one array object as a page's /Annots and as /AcroForm /Fields. Signing another page must
    /// not touch it either: the new field goes into a fresh /Fields array, and the first page keeps only its own field.
    @Test func fieldsArrayThatIsAnotherPagesAnnotsIsLeftUntouched() throws {
        let base = try PDFFile(data: TestEnv.pdf("multipage"))
        let model = try PDFDocumentModel(file: base)
        var u = IncrementalUpdate(file: base)
        let fieldRef = u.allocate(), arrayRef = u.allocate()
        u.set(fieldRef, .dict(PDFDict([
            ("Type", .name("Annot")), ("Subtype", .name("Widget")), ("FT", .name("Tx")), ("T", .string(Data("name".utf8))),
            ("Rect", .array([100, 600, 300, 630].map { PDFObject.int($0) })), ("P", .ref(model.pages[0].ref)),
        ])))
        u.set(arrayRef, .array([.ref(fieldRef)]))
        var page1 = try #require(try base.object(model.pages[0].ref).dictValue)
        page1["Annots"] = .ref(arrayRef)
        u.set(model.pages[0].ref, .dict(page1))
        var catalog = try #require(try base.object(model.catalogRef).dictValue)
        catalog["AcroForm"] = .dict(PDFDict([("Fields", .ref(arrayRef))]))
        u.set(model.catalogRef, .dict(catalog))
        let input = u.write().data

        let prepared = try SignaturePreparer.prepare(document: PDFDocumentModel(data: input), spec: .fixture(page: 1, rect: rect))
        let before = try PDFFile(data: input), after = try PDFFile(data: prepared.data)
        #expect(try after.object(arrayRef) == .array([.ref(fieldRef)]))
        #expect(after.objectOffset(arrayRef) == before.objectOffset(arrayRef))
        #expect(try annotsOf(after, model.pages[0].ref) == [.ref(fieldRef)])
        let widget = try #require(try annotsOf(after, model.pages[1].ref).last)
        let acro = try #require(try after.resolve(TestPDF.catalog(prepared.data)["AcroForm"] ?? .null).dictValue)
        #expect(try after.resolve(acro["Fields"] ?? .null).arrayValue == [.ref(fieldRef), widget])
    }

    /// The same reuse on the signed page itself is fine: one array, updated once, lists the new widget for both roles.
    @Test func fieldsArrayThatIsTheSignedPagesAnnotsIsUpdatedInPlace() throws {
        let base = try PDFFile(data: TestEnv.pdf("classic"))
        let model = try PDFDocumentModel(file: base)
        var u = IncrementalUpdate(file: base)
        let arrayRef = u.allocate()
        u.set(arrayRef, .array([]))
        var page = try #require(try base.object(model.pages[0].ref).dictValue)
        page["Annots"] = .ref(arrayRef)
        u.set(model.pages[0].ref, .dict(page))
        var catalog = try #require(try base.object(model.catalogRef).dictValue)
        catalog["AcroForm"] = .dict(PDFDict([("Fields", .ref(arrayRef))]))
        u.set(model.catalogRef, .dict(catalog))
        let input = u.write().data

        let prepared = try SignaturePreparer.prepare(document: PDFDocumentModel(data: input), spec: .fixture(rect: rect))
        let after = try PDFFile(data: prepared.data)
        let annots = try #require(try after.object(arrayRef).arrayValue)
        #expect(annots.count == 1)
        #expect(try after.object(model.pages[0].ref).dictValue?["Annots"] == .ref(arrayRef))
        let acro = try #require(try after.resolve(TestPDF.catalog(prepared.data)["AcroForm"] ?? .null).dictValue)
        #expect(acro["Fields"] == .ref(arrayRef))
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

    private func stampImage(_ data: Data) throws -> PDFStream {
        let w = try TestPDF.widget(data, page: 0)
        let form = try #require(try TestPDF.streams(data, w, "AP").first)
        let f = try PDFFile(data: data)
        let res = try #require(try f.resolve(form.dict["Resources"] ?? .null).dictValue)
        let xo = try #require(try f.resolve(res["XObject"] ?? .null).dictValue)
        let imRef = try #require(xo["Im1"])
        guard case .stream(let img) = try f.resolve(imRef) else { throw PDFError.malformed("no image") }
        return img
    }

    @Test func pdfa1UsesICCBasedSRGB() throws {
        let data = try prepare("pdfa1", .fixture(rect: rect)).data
        let img = try stampImage(data)
        let cs = try #require(img.dict["ColorSpace"]?.arrayValue)
        #expect(cs.first == .name("ICCBased"))
        let f = try PDFFile(data: data)
        guard case .stream(let icc) = try f.resolve(try #require(cs.last)) else { Issue.record("no ICC stream"); return }
        #expect(icc.dict["N"] == .int(3))
        let profile = try icc.decodedData()
        #expect(profile.count > 128)
        #expect(Data(profile.dropFirst(36).prefix(4)) == Data("acsp".utf8))
        #expect(img.dict["SMask"] == nil)
    }

    @Test func nonPDFAKeepsDeviceRGB() throws {
        let img = try stampImage(prepare("classic", .fixture(rect: rect)).data)
        #expect(img.dict["ColorSpace"] == .name("DeviceRGB"))
    }

    /// classic.pdf whose first page /Annots is replaced by `annots(file, page)`.
    private func classicWithAnnots(_ annots: (PDFFile, PDFDict) -> PDFObject) throws -> Data {
        let src = try TestEnv.pdf("classic")
        let f = try PDFFile(data: src)
        let model = try PDFDocumentModel(file: f)
        var page = try #require(try f.object(model.pages[0].ref).dictValue)
        page["Annots"] = annots(f, page)
        var u = IncrementalUpdate(file: f)
        u.set(model.pages[0].ref, .dict(page))
        return u.write().data
    }

    private func assertSignedStructure(_ data: Data) async throws {
        let f = try PDFFile(data: data)
        let model = try PDFDocumentModel(file: f)
        let pageDict = try #require(try f.object(model.pages[0].ref).dictValue)
        let contents = try f.resolve(pageDict["Contents"] ?? .null)
        if case .null = contents { Issue.record("page lost its content") }
        let annots = try #require(try f.resolve(pageDict["Annots"] ?? .null).arrayValue)
        let widget = try TestPDF.widget(data, page: 0)
        #expect(widget["FT"] == .name("Sig"))
        #expect(annots.count == 1)
        #expect(model.signatureFieldNames == ["Signature1"])
        let acro = try #require(try f.resolve(try TestPDF.catalog(data)["AcroForm"] ?? .null).dictValue)
        let fields = try #require(try f.resolve(acro["Fields"] ?? .null).arrayValue)
        #expect(fields.count == 1)
        if TestEnv.integration {
            let r = try await ExternalTools.qpdfCheck(data)
            #expect(r.status == 0, "\(r.stdout)\(r.stderr)")
        }
    }

    @Test func danglingAnnotsReferenceIsIgnored() async throws {
        // The dangling number is exactly the one the preparer allocates for the widget (file size + 1).
        let src = try classicWithAnnots { f, _ in .ref(ObjRef(num: f.size + 1, gen: 0)) }
        let prepared = try SignaturePreparer.prepare(document: PDFDocumentModel(data: src), spec: .fixture(rect: rect))
        try await assertSignedStructure(prepared.data)
    }

    @Test func wrongGenerationAnnotsReferenceIsIgnored() async throws {
        // /Annots "N 1 R" where "N 0" is the page's content stream: must not overwrite the content.
        let src = try classicWithAnnots { _, page in
            .ref(ObjRef(num: page["Contents"]?.refValue?.num ?? 0, gen: 1))
        }
        let prepared = try SignaturePreparer.prepare(document: PDFDocumentModel(data: src), spec: .fixture(rect: rect))
        try await assertSignedStructure(prepared.data)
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

    @Test(.enabled(if: TestEnv.integration), arguments: [0, 1, 2]) func stampUprightInPopplerOnRotatedPages(page: Int) async throws {
        let data = try TestEnv.pdf("rotated")
        let model = try PDFDocumentModel(data: data)
        try await assertStampUprightInPoppler(data: data, page: page, rotate: model.pages[page].rotate)
    }

    @Test(.enabled(if: TestEnv.integration)) func stampUprightInPopplerOnRotate180() async throws {
        try await assertStampUprightInPoppler(data: classicRotated180(), page: 0, rotate: 180)
    }

    private let stampRect = CGRect(x: 100, y: 200, width: 200, height: 80)

    private func signedOutput(_ data: Data, page: Int, rotate: Int) throws -> (out: Data, info: PDFPageInfo) {
        let model = try PDFDocumentModel(data: data)
        let info = model.pages[page]
        #expect(info.rotate == rotate)
        let prepared = try SignaturePreparer.prepare(document: model, spec: .fixture(page: page, rect: stampRect))
        return (try prepared.embedding(cms: Data(repeating: 1, count: 64)), info)
    }

    /// Displayed page size and the screen points (y down, 1 unit = 1 pt) a quarter of the stamp's displayed
    /// height above and below its centre.
    private func probePoints(_ info: PDFPageInfo, rotate: Int) -> (screen: CGSize, top: CGPoint, bottom: CGPoint) {
        let W = info.cropBox.width, H = info.cropBox.height
        let screen = rotate % 180 == 0 ? CGSize(width: W, height: H) : CGSize(width: H, height: W)
        let dx = stampRect.midX - info.cropBox.minX, dy = stampRect.midY - info.cropBox.minY
        let c: CGPoint
        switch rotate {   // unrotated point -> screen point, y up
        case 90: c = CGPoint(x: dy, y: W - dx)
        case 180: c = CGPoint(x: W - dx, y: H - dy)
        case 270: c = CGPoint(x: H - dy, y: dx)
        default: c = CGPoint(x: dx, y: dy)
        }
        let q = (rotate % 180 == 0 ? stampRect.height : stampRect.width) / 4
        return (screen, CGPoint(x: c.x, y: screen.height - (c.y + q)), CGPoint(x: c.x, y: screen.height - (c.y - q)))
    }

    private func expectRedOverBlue(top: (r: Double, g: Double, b: Double), bottom: (r: Double, g: Double, b: Double)) {
        #expect(top.r > 0.8 && top.b < 0.3, "top should be red, got \(top)")
        #expect(bottom.b > 0.8 && bottom.r < 0.3, "bottom should be blue, got \(bottom)")
    }

    private func assertStampUpright(data: Data, page: Int, rotate: Int) throws {
        let (out, info) = try signedOutput(data, page: page, rotate: rotate)
        let doc = try #require(PDFDocument(data: out))
        let pdfPage = try #require(doc.page(at: page))
        let probe = probePoints(info, rotate: rotate)
        let thumb = pdfPage.thumbnail(of: probe.screen, for: .cropBox)
        let cg = try #require(thumb.cgImage(forProposedRect: nil, context: nil, hints: nil))
        let rep = NSBitmapImageRep(cgImage: cg)
        let scale = CGFloat(rep.pixelsWide) / probe.screen.width
        func color(_ p: CGPoint) throws -> (r: Double, g: Double, b: Double) {
            let col = try #require(rep.colorAt(x: Int(p.x * scale), y: Int(p.y * scale))?.usingColorSpace(.sRGB))
            return (col.redComponent, col.greenComponent, col.blueComponent)
        }
        let top = try color(probe.top), bottom = try color(probe.bottom)
        if rotate == 0 {
            expectRedOverBlue(top: top, bottom: bottom)
        } else {
            // Known PDFKit defect (macOS 27, reproduced also with PDFKit's own `PDFPage.rotation = 90` on an
            // unrotated page): /Subtype /Widget annotations are not painted on pages with /Rotate != 0 whatever
            // the appearance (/Matrix, content-stream rotation, /MK /R, field/widget split, /F). The same
            // appearance renders upright in PDFKit as a /Stamp and in poppler as a widget (see the poppler tests).
            withKnownIssue("PDFKit does not paint widget annotations on rotated pages") {
                expectRedOverBlue(top: top, bottom: bottom)
            }
        }
    }

    private func assertStampUprightInPoppler(data: Data, page: Int, rotate: Int) async throws {
        let (out, info) = try signedOutput(data, page: page, rotate: rotate)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("eidsign-poppler-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let pdf = dir.appendingPathComponent("in.pdf")
        try out.write(to: pdf)
        let run = try await ExternalTools.run("pdftoppm", ["-png", "-r", "72", "-f", "\(page + 1)", "-l", "\(page + 1)",
                                                      pdf.path, dir.appendingPathComponent("out").path])
        #expect(run.status == 0, "\(run.stderr)")
        let png = try #require(try FileManager.default.contentsOfDirectory(atPath: dir.path).first { $0.hasPrefix("out") && $0.hasSuffix(".png") })
        let source = try #require(CGImageSourceCreateWithURL(dir.appendingPathComponent(png) as CFURL, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let ctx = try #require(CGContext(data: &pixels, width: image.width, height: image.height, bitsPerComponent: 8,
                                         bytesPerRow: image.width * 4, space: space,
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let probe = probePoints(info, rotate: rotate)
        #expect(abs(CGFloat(image.width) - probe.screen.width) <= 1)
        func color(_ p: CGPoint) -> (r: Double, g: Double, b: Double) {
            let i = (Int(p.y) * image.width + Int(p.x)) * 4   // bitmap rows are top-first
            return (Double(pixels[i]) / 255, Double(pixels[i + 1]) / 255, Double(pixels[i + 2]) / 255)
        }
        expectRedOverBlue(top: color(probe.top), bottom: color(probe.bottom))
    }

    @Test(.enabled(if: TestEnv.integration)) func preservesExistingSignature() async throws {
        let p = try prepare("already-signed", .fixture(rect: rect))
        let out = try p.embedding(cms: Data(repeating: 1, count: 64))
        let result = try await ExternalTools.pdfsig(out)
        let text = result.stdout + result.stderr
        let first = try #require(text.range(of: "Signature #1"))
        let second = text.range(of: "Signature #2")
        let section = text[first.lowerBound..<(second?.lowerBound ?? text.endIndex)]
        #expect(section.contains("Signature is Valid."), "\(text)")
    }
}
