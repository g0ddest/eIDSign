import Foundation
import Testing
@testable import EIDSignCore

@Suite struct IncrementalUpdateTests {
    private func marked(_ name: String) throws -> (src: Data, file: PDFFile, ref: ObjRef, out: Data) {
        let src = try TestEnv.pdf(name)
        let f = try PDFFile(data: src)
        var u = IncrementalUpdate(file: f)
        let r = u.allocate()
        u.set(r, .dict(PDFDict([("Marker", .int(42))])))
        let rootRef = try #require(f.trailer["Root"]?.refValue)
        u.set(rootRef, try f.object(rootRef))
        return (src, f, r, u.write().data)
    }

    @Test(arguments: ["classic", "objstm", "already-signed", "broken-xref"])
    func updateRoundTrips(name: String) throws {
        let (src, f, r, out) = try marked(name)
        #expect(out.prefix(src.count) == src)
        let g = try PDFFile(data: out)
        #expect(try g.object(r).dictValue?["Marker"] == .int(42))
        #expect(g.lastXRefIsStream == f.lastXRefIsStream)
        #expect(g.trailer["Prev"]?.intValue == (f.wasReconstructed ? nil : f.startXRef))
        #expect(!g.wasReconstructed)
        #expect(g.trailer["Root"] == f.trailer["Root"])
        // Every earlier object is still reachable with the same value.
        for ref in f.objectRefs where ref != f.trailer["Root"]?.refValue {
            #expect(try g.object(ref) == f.object(ref))
        }
    }

    /// A PDF embedded in a larger container (bytes before `%PDF-`) without a usable startxref: the rebuilt table of
    /// the update counts offsets from the header, as qpdf and other readers expect.
    @Test func fullTableIsHeaderRelativeWhenBytesPrecedeTheHeader() throws {
        let junk = Data((0..<71).map { UInt8(truncatingIfNeeded: $0 &* 7 &+ 0x80) })
        let body = Data(("%PDF-1.4\n1 0 obj<</Type/Catalog/Pages 2 0 R>>endobj\n"
            + "2 0 obj<</Type/Pages/Kids[3 0 R]/Count 1>>endobj\n"
            + "3 0 obj<</Type/Page/Parent 2 0 R/MediaBox[0 0 100 100]>>endobj\n"
            + "trailer<</Size 4/Root 1 0 R>>\n").utf8)       // no startxref: forces reconstruction
        let src = junk + body
        let f = try PDFFile(data: src)
        #expect(f.wasReconstructed); #expect(f.headerOffset == 71)
        var u = IncrementalUpdate(file: f)
        let r = u.allocate()
        u.set(r, .dict(PDFDict([("Marker", .int(42))])))
        let (out, offsets) = u.write()
        #expect(out.prefix(src.count) == src)
        #expect(offsets[r] != nil)

        let text = String(decoding: out, as: UTF8.self)
        let xrefAbsolute = try #require(out.range(of: Data("\nxref\n".utf8), options: .backwards)).lowerBound + 1
        let startxref = try #require(Int(text.components(separatedBy: "startxref\n").last!.split(separator: "\n").first!))
        #expect(startxref == xrefAbsolute - 71)
        // Entry for object 3 is header-relative.
        let entry3 = out[(xrefAbsolute + "xref\n0 5\n".utf8.count + 3 * 20)...].prefix(20)
        let relative = try #require(Int(String(decoding: entry3.prefix(10), as: UTF8.self)))
        #expect(out[(71 + relative)...].starts(with: Data("3 0 obj".utf8)))
        #expect(try PDFFile(data: out).object(r).dictValue?["Marker"] == .int(42))   // still readable (via rebuild)
    }

    /// Rows of the last classic xref table in `out`: (number, offset text, kind). Rows end in CR LF, one Swift Character.
    static func classicRows(_ out: Data) throws -> [(num: Int, offset: String, kind: String)] {
        let xref = try #require(out.range(of: Data("\nxref\n".utf8), options: .backwards)).upperBound
        let lines = String(decoding: out[xref...], as: UTF8.self).components(separatedBy: "trailer")[0]
            .split(whereSeparator: { $0.isNewline }).map(String.init)
        var rows: [(num: Int, offset: String, kind: String)] = [], index = 0
        while index < lines.count {
            let header = lines[index].split(separator: " ").compactMap { Int($0) }
            guard header.count == 2, index + header[1] < lines.count else { break }
            for k in 0..<header[1] {
                let parts = lines[index + 1 + k].split(separator: " ").map(String.init)
                guard parts.count == 3 else { Issue.record("bad row \(lines[index + 1 + k])"); continue }
                rows.append((header[0] + k, parts[0], parts[2]))
            }
            index += 1 + header[1]
        }
        return rows
    }

    /// The rebuilt table of a signed copy keeps listing an object the loader could not parse (here the /Info marker
    /// `/Universal PDF(...)`), at its original offset: freeing it would drop the document information for every reader.
    @Test func rebuiltTableKeepsObjectsTheParserCannotRead() throws {
        let src = PDFFileTests.unreadableInfoPDF
        let f = try PDFFile(data: src)
        var u = IncrementalUpdate(file: f)
        let r = u.allocate()
        u.set(r, .dict(PDFDict([("Marker", .int(42))])))
        let out = u.write().data
        let rows = try Self.classicRows(out)
        let info = try #require(rows.first { $0.num == 4 })
        #expect(info.kind == "n")
        #expect(Int(info.offset) == src.range(of: Data("4 0 obj".utf8))?.lowerBound)
        #expect(String(decoding: out.suffix(200), as: UTF8.self).contains("/Info 4 0 R"))
    }

    /// An independent reader agrees: qpdf finds the /Info object of the rebuilt copy (its quirky key is qpdf's to fix up),
    /// where before it read the trailer's /Info as a free object.
    @Test(.enabled(if: TestEnv.integration)) func qpdfSeesTheUnparseableObjectInTheRebuiltCopy() async throws {
        let f = try PDFFile(data: PDFFileTests.unreadableInfoPDF)
        var u = IncrementalUpdate(file: f)
        u.set(u.allocate(), .dict(PDFDict([("Marker", .int(42))])))
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("eidsign-qpdf-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let out = dir.appendingPathComponent("out.pdf")
        try u.write().data.write(to: out)
        let shown = try await ExternalTools.run("qpdf", ["--show-object=4", out.path])
        #expect(shown.stdout.contains("/Title"), Comment(rawValue: shown.stdout + shown.stderr))
        #expect(!shown.stderr.contains("xref not found") && !shown.stderr.contains("reconstruct"), Comment(rawValue: shown.stderr))
    }

    /// An object found only before `%PDF-` (inside the bytes a container put in front) would get a negative
    /// header-relative offset in the rebuilt table; it is left out (listed as free) instead.
    @Test func objectFoundOnlyBeforeTheHeaderIsNotListed() throws {
        let junk = Data("envelope\n9 0 obj<</Junk 1>>endobj\n".utf8)
        let body = Data(("%PDF-1.4\n1 0 obj<</Type/Catalog/Pages 2 0 R>>endobj\n"
            + "2 0 obj<</Type/Pages/Kids[3 0 R]/Count 1>>endobj\n"
            + "3 0 obj<</Type/Page/Parent 2 0 R/MediaBox[0 0 100 100]>>endobj\n"
            + "trailer<</Size 4/Root 1 0 R>>\n").utf8)       // no startxref: forces reconstruction
        let src = junk + body
        let f = try PDFFile(data: src)
        #expect(f.wasReconstructed); #expect(f.headerOffset == junk.count)
        #expect(f.objectRefs.contains(ObjRef(num: 9, gen: 0)))   // the scan from byte 0 does find it
        var u = IncrementalUpdate(file: f)
        let r = u.allocate()
        u.set(r, .dict(PDFDict([("Marker", .int(42))])))
        let out = u.write().data
        #expect(out.prefix(src.count) == src)

        let rows = try Self.classicRows(out)
        #expect(!rows.isEmpty)
        for row in rows where row.kind == "n" {
            let digitsOnly = row.offset.allSatisfy { $0.isNumber }
            #expect(digitsOnly, Comment(rawValue: "row \(row.num): \(row.offset)"))
            if let offset = Int(row.offset) {
                #expect(out[(junk.count + offset)...].starts(with: Data("\(row.num) 0 obj".utf8)), "row \(row.num)")
            }
        }
        #expect(rows.first { $0.num == 9 }?.kind != "n")
        #expect(try PDFFile(data: out).object(r).dictValue?["Marker"] == .int(42))
    }

    @Test func allocationStartsAtFileSize() throws {
        let f = try PDFFile(data: TestEnv.pdf("classic"))
        var u = IncrementalUpdate(file: f)
        #expect(u.allocate() == ObjRef(num: f.size, gen: 0))
        #expect(u.allocate() == ObjRef(num: f.size + 1, gen: 0))
    }

    @Test func offsetsPointAtObjectHeaders() throws {
        let src = try TestEnv.pdf("classic")
        let f = try PDFFile(data: src)
        var u = IncrementalUpdate(file: f)
        let a = u.allocate(), b = u.allocate()
        u.set(a, .int(1)); u.set(b, .int(2))
        let (out, offsets) = u.write()
        #expect(offsets.count == 2)
        for (ref, off) in offsets {
            let header = Data("\(ref.num) 0 obj".utf8)
            #expect(out[off..<(off + header.count)] == header)
        }
    }

    @Test func replacedObjectInObjectStreamFile() throws {
        let src = try TestEnv.pdf("objstm")
        let f = try PDFFile(data: src)
        let rootRef = try #require(f.trailer["Root"]?.refValue)
        var catalog = try #require(try f.object(rootRef).dictValue)
        catalog["Marker"] = .text("Ș")
        var u = IncrementalUpdate(file: f)
        u.set(rootRef, .dict(catalog))
        let out = u.write().data
        let g = try PDFFile(data: out)
        #expect(try g.object(rootRef).dictValue?["Marker"] == .text("Ș"))
        #expect(try g.object(rootRef).dictValue?["Type"] == .name("Catalog"))
        #expect(g.lastXRefIsStream)
        #expect(Set(g.objectRefs) == Set(f.objectRefs + [ObjRef(num: g.size - 1, gen: 0)]))
    }

    @Test(arguments: ["classic", "objstm"])
    func updateCanBeUpdatedAgain(name: String) throws {
        let (_, _, r, first) = try marked(name)
        let g = try PDFFile(data: first)
        var u = IncrementalUpdate(file: g)
        let r2 = u.allocate()
        u.set(r2, .dict(PDFDict([("Second", .int(7))])))
        u.set(r, .dict(PDFDict([("Marker", .int(43))])))
        let second = u.write().data
        #expect(second.prefix(first.count) == first)
        let h = try PDFFile(data: second)
        #expect(try h.object(r2).dictValue?["Second"] == .int(7))
        #expect(try h.object(r).dictValue?["Marker"] == .int(43))
        #expect(h.trailer["Prev"]?.intValue == g.startXRef)
        #expect(!h.wasReconstructed)
    }

    @Test(arguments: ["classic", "objstm", "broken-xref"])
    func emptyUpdateIsAValidNoOp(name: String) throws {
        let src = try TestEnv.pdf(name)
        let f = try PDFFile(data: src)
        let out = IncrementalUpdate(file: f).write().data
        #expect(out.prefix(src.count) == src)
        let g = try PDFFile(data: out)
        #expect(!g.wasReconstructed)
        #expect(Set(g.objectRefs).isSuperset(of: f.objectRefs))
        #expect(try g.object(f.trailer["Root"]!.refValue!) == f.object(f.trailer["Root"]!.refValue!))
    }

    @Test func newSectionStartsOnItsOwnLine() throws {
        let src = try TestEnv.pdf("classic")
        let f = try PDFFile(data: src + Data("%trailing".utf8))   // no final EOL
        var u = IncrementalUpdate(file: f)
        u.set(u.allocate(), .int(1))
        let out = u.write().data
        #expect(out[src.count + "%trailing".utf8.count] == 0x0A)
    }

    @Test(.enabled(if: TestEnv.integration), arguments: ["classic", "objstm", "linearized", "already-signed"])
    func qpdfAcceptsUpdate(name: String) async throws {
        let (_, _, _, out) = try marked(name)
        let result = try await ExternalTools.qpdfCheck(out)
        #expect(result.status == 0, "\(result.stderr)")
        #expect(result.stdout.contains("No syntax or stream encoding errors found"))
    }

    @Test(.enabled(if: TestEnv.integration)) func pyhankoRunsThroughHelper() async throws {
        let r = try await ExternalTools.run("pyhanko", ["--version"])
        #expect(r.status == 0, "\(r.stderr)")
    }

    @Test(.enabled(if: TestEnv.integration)) func pyhankoValidateReportsSignature() async throws {
        let trust = try Data(contentsOf: TestEnv.fixtures.appendingPathComponent("pki/root-ca.pem"))
        let r = try await ExternalTools.pyhankoValidate(TestEnv.pdf("already-signed"), trust: trust)
        let text = (r.stdout + r.stderr).lowercased()
        #expect(r.status != 127, "\(r.stderr)")
        #expect(text.contains("signature"), "\(text)")
    }
}
