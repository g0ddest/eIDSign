import Foundation
import Testing
@testable import MDSignCore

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
