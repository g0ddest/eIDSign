import CoreGraphics
import Foundation
import Testing
@testable import EIDSignCore

struct PDFParserTests {
    private func parse(_ s: String) throws -> PDFObject {
        var p = PDFParser(data: Data(s.utf8), offset: 0)
        return try p.parseObject()
    }

    @Test func parsesDictionary() throws {
        var p = PDFParser(data: Data("<< /Type /Page /Kids [1 0 R 2 0 R] /N 3.5 /S (a\\(b\\)\\101\\\nc) /H <4865 6> /A#20B true /Z null >>".utf8), offset: 0)
        let d = try #require(try p.parseObject().dictValue)
        #expect(d["Kids"] == .array([.ref(ObjRef(num: 1, gen: 0)), .ref(ObjRef(num: 2, gen: 0))]))
        #expect(d["N"] == .real(3.5)); #expect(d["S"] == .string(Data("a(b)Ac".utf8)))
        #expect(d["H"] == .hexString(Data([0x48, 0x65, 0x60]))); #expect(d["A B"] == .bool(true)); #expect(d["Z"] == .null)
        #expect(d.keys == ["Type", "Kids", "N", "S", "H", "A B", "Z"])
    }

    @Test func parsesExponentNotationReals() throws {
        // Seen in real-world files: /MediaBox [0 -2e-05 526.75 668.52]
        #expect(try parse("[0 -2e-05 1E+2 3e2 4]") == .array([.int(0), .real(-2e-05), .real(100), .real(300), .int(4)]))
        // An `e` that does not start an exponent is still a separate (invalid) token, not swallowed by the number.
        #expect(throws: PDFError.self) { try parse("[5 e]") }
    }

    @Test func reconstructsWhenStartxrefIsStaleAndPageHasExponentReal() throws {
        let body = "%PDF-1.6\n"
            + "1 0 obj<</Type/Catalog/Pages 2 0 R>>endobj\n"
            + "2 0 obj<</Type/Pages/Kids[3 0 R]/Count 1>>endobj\n"
            + "3 0 obj<</Type/Page/Parent 2 0 R/MediaBox[0 -2e-05 200 100]/CropBox[10 1e1 190 90]>>endobj\n"
        let xrefAt = body.utf8.count
        // startxref points 7 bytes before the real table, into the middle of an object.
        let pdf = body + "xref\n0 4\n0000000000 65535 f \n0000000009 00000 n \n0000000054 00000 n \n0000000112 00000 n \n"
            + "trailer\n<</Size 4/Root 1 0 R>>\nstartxref\n\(xrefAt - 7)\n%%EOF\n"
        let model = try PDFDocumentModel(data: Data(pdf.utf8))
        #expect(model.pages.count == 1)
        #expect(model.pages[0].cropBox == CGRect(x: 10, y: 10, width: 180, height: 80))
        #expect(model.file.wasReconstructed)
    }

    @Test func skipsCommentsAndNestedParens() throws {
        #expect(try parse("% c\n(x(y)z)") == .string(Data("x(y)z".utf8)))
    }

    @Test func parsesStreamWithIndirectLength() throws {
        var p = PDFParser(data: Data("5 0 obj << /Length 6 0 R >> stream\r\nABC\nendstream endobj".utf8), offset: 0)
        let (ref, obj) = try p.parseIndirectObject(length: { r in
            #expect(r == ObjRef(num: 6, gen: 0)); return 4
        })
        #expect(ref == ObjRef(num: 5, gen: 0))
        guard case .stream(let s) = obj else { Issue.record("not a stream"); return }
        #expect(s.rawData == Data("ABC\n".utf8))
    }

    @Test func parsesStreamWithWrongLengthBySearchingEndstream() throws {
        var p = PDFParser(data: Data("5 0 obj << /Length 999 >> stream\nABC\nendstream endobj".utf8), offset: 0)
        let (_, obj) = try p.parseIndirectObject(length: { _ in nil })
        guard case .stream(let s) = obj else { Issue.record("not a stream"); return }
        #expect(s.rawData == Data("ABC".utf8))
    }

    @Test func parsesStreamWithDirectLengthAndMissingLength() throws {
        var p = PDFParser(data: Data("1 0 obj << /Length 3 >> stream\nABC\nendstream endobj".utf8), offset: 0)
        guard case .stream(let s) = try p.parseIndirectObject(length: { _ in nil }).1 else { Issue.record("x"); return }
        #expect(s.rawData == Data("ABC".utf8))
        var q = PDFParser(data: Data("1 0 obj << >> stream\r\nAB\r\nendstream endobj".utf8), offset: 0)
        guard case .stream(let t) = try q.parseIndirectObject(length: { _ in nil }).1 else { Issue.record("x"); return }
        #expect(t.rawData == Data("AB".utf8))
    }

    @Test func parsesStringEscapes() throws {
        #expect(try parse("(\\n\\r\\t\\b\\f\\\\\\7\\53\\0053x)") == .string(Data([10, 13, 9, 8, 12, 0x5C, 7, 0x2B, 5, 0x33, 0x78])))
        #expect(try parse("(a\\\r\nb\\\rc)") == .string(Data("abc".utf8)))
    }

    @Test func distinguishesRefsFromIntegersInArrays() throws {
        #expect(try parse("[1 0 R 2 3 4 0 R 5]") == .array([
            .ref(ObjRef(num: 1, gen: 0)), .int(2), .int(3), .ref(ObjRef(num: 4, gen: 0)), .int(5)]))
    }

    @Test func parsesNumbers() throws {
        #expect(try parse("[.5 -.002 4. -7 +3 0]") == .array([
            .real(0.5), .real(-0.002), .real(4), .int(-7), .int(3), .int(0)]))
    }

    @Test func parsesNamesAndWhitespace() throws {
        #expect(try parse("\u{0}\t\u{C}/Na#6De#2f") == .name("Name/"))
        #expect(try parse("/") == .name(""))
    }

    @Test func hugeLengthDoesNotTrap() throws {
        var p = PDFParser(data: Data("1 0 obj << /Length 9223372036854775807 >> stream\nABC\nendstream endobj".utf8), offset: 0)
        guard case .stream(let s) = try p.parseIndirectObject(length: { _ in nil }).1 else { Issue.record("x"); return }
        #expect(s.rawData == Data("ABC".utf8))
        var q = PDFParser(data: Data("1 0 obj << /Length 2 0 R >> stream\nABC\nendstream endobj".utf8), offset: 0)
        guard case .stream(let t) = try q.parseIndirectObject(length: { _ in Int.max }).1 else { Issue.record("x"); return }
        #expect(t.rawData == Data("ABC".utf8))
    }

    @Test func namesKeepBytesAsLatin1Scalars() throws {
        let d = try #require(try parse("<< /A#E9 1 /A#E8 2 >>").dictValue)
        #expect(d.keys.count == 2)
        #expect(d["A\u{E9}"] == .int(1)); #expect(d["A\u{E8}"] == .int(2))
        #expect(try parse("/#FF#80z") == .name("\u{FF}\u{80}z"))
    }

    @Test func deepNestingThrowsInsteadOfCrashing() async {
        let dicts = String(repeating: "<< /A ", count: 1000)
        let arrays = String(repeating: "[", count: 1000)
        for input in [dicts, arrays] {
            let result: PDFError? = await Task {
                var p = PDFParser(data: Data(input.utf8), offset: 0)
                do { _ = try p.parseObject(); return nil } catch let e as PDFError { return e } catch { return nil }
            }.value
            guard case .malformed? = result else { Issue.record("expected malformed, got \(String(describing: result))"); continue }
        }
    }
}
