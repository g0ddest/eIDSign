import Foundation
import Testing
@testable import EIDSignCore

@Suite struct PDFFileTests {
    private func catalog(_ f: PDFFile) throws -> PDFDict {
        let rootRef = try #require(f.trailer["Root"])
        return try #require(try f.resolve(rootRef).dictValue)
    }

    @Test(arguments: ["classic", "multipage", "objstm", "linearized", "rotated", "cropbox", "form",
                      "annots-indirect", "annots-shared-empty", "annots-shared", "already-signed", "pdfa1", "docmdp-p1"])
    func loadsCorpus(name: String) throws {
        let f = try PDFFile(data: TestEnv.pdf(name))
        let root = try catalog(f)
        #expect(root["Type"] == .name("Catalog"))
        #expect(!f.wasReconstructed)
        #expect(f.size > 0)
        #expect(!f.objectRefs.isEmpty)
    }

    @Test func xrefKinds() throws {
        #expect(try !PDFFile(data: TestEnv.pdf("classic")).lastXRefIsStream)
        #expect(try PDFFile(data: TestEnv.pdf("objstm")).lastXRefIsStream)
    }

    @Test(arguments: ["encrypted-user", "encrypted-owner"])
    func rejectsEncrypted(name: String) {
        #expect(throws: PDFError.encrypted) { _ = try PDFFile(data: TestEnv.pdf(name)) }
    }

    @Test func reconstructsBrokenXRef() throws {
        let f = try PDFFile(data: TestEnv.pdf("broken-xref"))
        #expect(f.wasReconstructed)
        let root = try catalog(f)
        #expect(root["Type"] == .name("Catalog"))
        let good = try PDFFile(data: TestEnv.pdf("classic"))
        #expect(Set(f.objectRefs).isSuperset(of: good.objectRefs))
        #expect(f.size >= good.size)
    }

    /// A broken-xref file whose /Info is the "Universal PDF" marker some producers write (`/Universal PDF(...)`: a bare
    /// keyword inside a dictionary, which our parser rejects and lenient readers tolerate). Object 5 has a readable
    /// definition and a later unreadable one.
    static let unreadableInfoPDF: Data = {
        let lines: [String] = [
            "%PDF-1.4",
            "1 0 obj<</Type/Catalog/Pages 2 0 R>>endobj",
            "2 0 obj<</Type/Pages/Kids[3 0 R]/Count 1>>endobj",
            "3 0 obj<</Type/Page/Parent 2 0 R/MediaBox[0 0 100 100]>>endobj",
            "4 0 obj<</Universal PDF(The process that creates this PDF constitutes a trade secret)/Title(t)>>endobj",
            "5 0 obj(readable)endobj",
            "5 0 obj<</X Y>>endobj",
            "trailer<</Size 6/Root 1 0 R/Info 4 0 R>>",                 // no startxref: forces reconstruction
        ]
        return Data((lines.joined(separator: "\n") + "\n").utf8)
    }()

    /// Reconstruction keeps an object it cannot parse at its offset (it exists for every lenient reader): a rebuilt
    /// table must never free it. A real file lost its document information this way. A readable definition wins.
    @Test func reconstructionKeepsObjectsItCannotParse() throws {
        let src = Self.unreadableInfoPDF
        let f = try PDFFile(data: src)
        #expect(f.wasReconstructed)
        let info = try #require(src.range(of: Data("4 0 obj".utf8))?.lowerBound)
        #expect(f.objectRefs.contains(ObjRef(num: 4, gen: 0)))
        #expect(f.objectOffset(ObjRef(num: 4, gen: 0)) == info)
        let readable = try #require(src.range(of: Data("5 0 obj(readable)".utf8))?.lowerBound)
        #expect(f.objectOffset(ObjRef(num: 5, gen: 0)) == readable)
        #expect(try f.object(ObjRef(num: 5, gen: 0)) == .string(Data("readable".utf8)))
        #expect(try catalog(f)["Type"] == .name("Catalog"))
    }

    @Test func notAPDF() {
        #expect(throws: PDFError.notAPDF) { _ = try PDFFile(data: Data("hello".utf8)) }
    }

    @Test func followsPrevChainNewestWins() throws {
        let f = try PDFFile(data: TestEnv.pdf("already-signed"))
        let root = try catalog(f)
        #expect(root["AcroForm"] != nil)
        // The catalog object lives in the first revision; startxref points at a later one.
        let rootRef = try #require(f.trailer["Root"]?.refValue)
        let first = try #require(f.objectOffset(rootRef))
        #expect(first > 0)
        #expect(f.startXRef > first)
    }

    @Test func resolvesObjectsInsideObjectStreams() throws {
        let f = try PDFFile(data: TestEnv.pdf("objstm"))
        let compressed = f.objectRefs.filter { f.objectOffset($0) == nil }
        #expect(!compressed.isEmpty)
        for ref in compressed { _ = try f.object(ref) }
        let types = try compressed.compactMap { try f.object($0).dictValue?["Type"]?.nameValue }
        #expect(types.contains("Page"))
    }

    @Test func resolveLeavesNonReferencesAlone() throws {
        let f = try PDFFile(data: TestEnv.pdf("classic"))
        #expect(try f.resolve(.int(5)) == .int(5))
    }

    @Test func danglingReferenceIsNull() throws {
        let f = try PDFFile(data: TestEnv.pdf("classic"))
        #expect(try f.object(ObjRef(num: 9999, gen: 0)) == .null)
        #expect(try f.resolve(.ref(ObjRef(num: 9999, gen: 0))) == .null)
    }

    @Test func freeEntryIsNull() throws {
        let f = try PDFFile(data: TestEnv.pdf("classic"))
        #expect(try f.object(ObjRef(num: 0, gen: 65535)) == .null)
    }

    @Test func generationMismatchIsNull() throws {
        let f = try PDFFile(data: TestEnv.pdf("classic"))
        let rootRef = try #require(f.trailer["Root"]?.refValue)
        #expect(try f.object(ObjRef(num: rootRef.num, gen: 3)) == .null)
        #expect(try f.object(rootRef).dictValue != nil)
    }

    @Test func nonDictionaryRootFailsAtLoad() {
        var pdf = Data("%PDF-1.4\n".utf8)
        let o1 = pdf.count
        pdf += Data("1 0 obj\n42\nendobj\n".utf8)
        let xref = pdf.count
        pdf += Data(("xref\n0 2\n0000000000 65535 f \n" + String(format: "%010d 00000 n \n", o1)
            + "trailer\n<< /Size 2 /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n").utf8)
        #expect(throws: PDFError.self) { _ = try PDFFile(data: pdf) }
    }

    @Test func concurrentObjectAccessIsSafe() throws {
        let f = try PDFFile(data: TestEnv.pdf("objstm"))
        let refs = f.objectRefs
        nonisolated(unsafe) var failures = 0
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: 200) { i in
            do { _ = try f.object(refs[i % refs.count]) } catch { lock.withLock { failures += 1 } }
        }
        #expect(failures == 0)
    }

    // MARK: - Hostile input

    /// Minimal two-object PDF with a classic xref whose trailer carries `extraTrailer`.
    private func miniPDF(prev: ((Int) -> Int)? = nil, size: Int = 3) -> Data {
        var pdf = Data("%PDF-1.4\n".utf8)
        let o1 = pdf.count
        pdf += Data("1 0 obj\n<< /Type /Catalog /Pages 2 0 R >>\nendobj\n".utf8)
        let o2 = pdf.count
        pdf += Data("2 0 obj\n<< /Type /Pages /Kids [] /Count 0 >>\nendobj\n".utf8)
        let xref = pdf.count
        func line(_ o: Int) -> String { String(format: "%010d 00000 n \n", o) }
        var table = "xref\n0 3\n0000000000 65535 f \n" + line(o1) + line(o2)
        table += "trailer\n<< /Size \(size) /Root 1 0 R"
        if let prev { table += " /Prev \(prev(xref))" }
        table += " >>\nstartxref\n\(xref)\n%%EOF\n"
        pdf += Data(table.utf8)
        return pdf
    }

    @Test func wellFormedMiniPDFLoadsWithoutReconstruction() throws {
        let f = try PDFFile(data: miniPDF())
        #expect(!f.wasReconstructed)
        #expect(f.objectRefs == [ObjRef(num: 1, gen: 0), ObjRef(num: 2, gen: 0)])
    }

    @Test func prevLoopTriggersReconstruction() throws {
        let f = try PDFFile(data: miniPDF(prev: { $0 }))
        #expect(f.wasReconstructed)
        let root = try catalog(f)
        #expect(root["Type"] == .name("Catalog"))
    }

    @Test func prevOutOfRangeTriggersReconstruction() throws {
        let f = try PDFFile(data: miniPDF(prev: { _ in 99_999_999 }))
        #expect(f.wasReconstructed)
    }

    @Test func absurdSizeDoesNotCrash() throws {
        let f = try PDFFile(data: miniPDF(size: Int.max))
        #expect(f.size < 1000)
        _ = try f.object(ObjRef(num: 1, gen: 0))
    }

    @Test(arguments: ["/W [1 100 1]", "/W [1 2]", "/W [-1 2 1]", "/W [4 8 8 8]", "/Size 2000000000000 /W [1 2 1]",
                      "/Index [0 2000000000000] /W [1 2 1]", "/Index [-5 3] /W [1 2 1]",
                      "/Index [9223372036854775807 5] /W [1 2 1]"])
    func hostileXRefStreamFallsBackToReconstruction(entry: String) throws {
        var pdf = Data("%PDF-1.5\n".utf8)
        pdf += Data("1 0 obj\n<< /Type /Catalog /Pages 2 0 R >>\nendobj\n".utf8)
        pdf += Data("2 0 obj\n<< /Type /Pages /Kids [] /Count 0 >>\nendobj\n".utf8)
        let xref = pdf.count
        let body = Data([0, 0, 0, 1, 0, 9, 0])
        var dict = "<< /Type /XRef /Root 1 0 R /Length \(body.count) "
        if !entry.contains("/Size") { dict += "/Size 3 " }
        dict += entry + " >>"
        pdf += Data("3 0 obj\n\(dict)\nstream\n".utf8) + body + Data("\nendstream\nendobj\nstartxref\n\(xref)\n%%EOF\n".utf8)
        let f = try PDFFile(data: pdf)
        #expect(f.wasReconstructed)
        #expect(f.size < 1000)
        let root = try catalog(f)
        #expect(root["Type"] == .name("Catalog"))
    }

    @Test func garbageAfterHeaderThrowsMalformedNotCrash() {
        let data = Data("%PDF-1.4\nthis is not a pdf body at all\n".utf8)
        #expect(throws: PDFError.self) { _ = try PDFFile(data: data) }
    }

    // MARK: - Reconstruction bounds and encryption

    private let catalogBody = "1 0 obj\n<< /Type /Catalog /Pages 2 0 R >>\nendobj\n2 0 obj\n<< /Type /Pages /Kids [] /Count 0 >>\nendobj\n"

    @Test func hugeObjectStreamMemberNumberIsIgnored() throws {
        for num in ["9223372036854775807", "4611686018427387904"] {
            let body = "\(num) 0 << /A 1 >>"
            let pdf = Data(("%PDF-1.5\n" + catalogBody
                + "3 0 obj\n<< /Type /ObjStm /N 1 /First \(num.count + 3) /Length \(body.utf8.count) >>\nstream\n\(body)\nendstream\nendobj\nstartxref\n99999\n%%EOF\n").utf8)
            let f = try PDFFile(data: pdf)
            #expect(f.wasReconstructed)
            #expect(f.size < 100)
            #expect(f.objectRefs.allSatisfy { $0.num < 100 })
        }
    }

    @Test func hugePlainObjectNumberIsIgnored() throws {
        let pdf = Data(("%PDF-1.4\n" + catalogBody + "9999999999 0 obj\n<< /A 1 >>\nendobj\nstartxref\n99999\n%%EOF\n").utf8)
        let f = try PDFFile(data: pdf)
        #expect(f.wasReconstructed)
        #expect(f.size == 3)
    }

    @Test func truncatedEncryptedFileIsStillRejected() throws {
        let data = try TestEnv.pdf("encrypted-user")
        let cut = try #require(data.range(of: Data("xref".utf8), options: .backwards)).lowerBound
        #expect(throws: PDFError.encrypted) { _ = try PDFFile(data: data.prefix(cut)) }
    }

    @Test func encryptedFileWithDamagedTrailerKeywordIsStillRejected() throws {
        var data = try TestEnv.pdf("encrypted-user")
        while let r = data.range(of: Data("trailer".utf8)) { data.replaceSubrange(r, with: Data("trailXX".utf8)) }
        #expect(throws: PDFError.encrypted) { _ = try PDFFile(data: data) }
    }

    @Test func unterminatedStringCandidatesReconstructInLinearTime() {
        let data = Data("%PDF-1.4\n".utf8) + Data(String(repeating: "1 0 obj (", count: 22_000).utf8)
        let start = ContinuousClock.now
        #expect(throws: PDFError.self) { _ = try PDFFile(data: data) }
        #expect(ContinuousClock.now - start < .seconds(5))
    }

    @Test func compressedXRefStreamBombIsRejectedQuickly() throws {
        let rows = (1 << 24) - 1
        let body = Flate.encode(Data(repeating: 1, count: rows))
        var pdf = Data(("%PDF-1.5\n" + catalogBody).utf8)
        let xref = pdf.count
        pdf += Data("3 0 obj\n<< /Type /XRef /Root 1 0 R /Size \(rows) /W [0 1 0] /Filter /FlateDecode /Length \(body.count) >>\nstream\n".utf8)
        pdf += body + Data("\nendstream\nendobj\nstartxref\n\(xref)\n%%EOF\n".utf8)
        let start = ContinuousClock.now
        let f = try PDFFile(data: pdf)
        #expect(f.wasReconstructed)
        #expect(f.size < 100)
        #expect(ContinuousClock.now - start < .seconds(5))
    }

    @Test func xrefEntryExposesStreamPlacement() throws {
        let classic = try PDFFile(data: TestEnv.pdf("classic"))
        let rootRef = try #require(classic.trailer["Root"]?.refValue)
        guard case .inUse(let off, _)? = classic.xrefEntry(rootRef.num) else { Issue.record("not in use"); return }
        #expect(off == classic.objectOffset(rootRef))
        #expect(classic.xrefEntry(0) == .free)
        #expect(classic.xrefEntry(99999) == nil)
        let objstm = try PDFFile(data: TestEnv.pdf("objstm"))
        let compressed = try #require(objstm.objectRefs.first { objstm.objectOffset($0) == nil })
        guard case .compressed(let stream, _)? = objstm.xrefEntry(compressed.num) else { Issue.record("not compressed"); return }
        #expect(objstm.objectOffset(ObjRef(num: stream, gen: 0)) != nil)
    }
}
