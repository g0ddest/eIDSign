import Foundation
import Testing
@testable import EIDSignCore

@Suite struct PDFSerializerTests {
    private func s(_ o: PDFObject) -> String { String(decoding: PDFSerializer.serialize(o), as: UTF8.self) }

    @Test func serializesPrimitives() {
        #expect(PDFSerializer.serialize(.name("A B#")) == Data("/A#20B#23".utf8))
        #expect(PDFSerializer.serialize(.string(Data("a(b)\\".utf8))) == Data("(a\\(b\\)\\\\)".utf8))
        #expect(PDFSerializer.serialize(.real(0.5)) == Data("0.5".utf8))
        #expect(PDFSerializer.serialize(.real(1e-7)) == Data("0.0000001".utf8))
    }

    @Test func namesEscapeDelimitersAndHighBytes() {
        #expect(s(.name("a/b(c)%")) == "/a#2Fb#28c#29#25")
        #expect(s(.name("\u{00E9}")) == "/#E9")
        #expect(s(.name("\u{0218}")) == "/#C8#98")   // outside Latin-1: UTF-8 bytes, each escaped
    }

    @Test func literalStringsArePureASCII() {
        #expect(s(.string(Data([0x41, 0x0D, 0x0A, 0x00, 0xFF, 0x7F]))) == "(A\\r\\n\\000\\377\\177)")
        #expect(s(.hexString(Data([0x0A, 0xFF]))) == "<0AFF>")
    }

    @Test func realsAndIntegers() {
        #expect(s(.real(-0.0)) == "0")
        #expect(s(.real(.infinity)) == "0")
        #expect(s(.real(.nan)) == "0")
        #expect(s(.real(3)) == "3")
        #expect(s(.real(-2.5)) == "-2.5")
        #expect(s(.real(1e15)) == "1000000000000000")
        #expect(s(.real(1e-12)) == "0")
        #expect(s(.int(-7)) == "-7")
    }

    @Test func containersAndReferences() {
        let d = PDFDict([("A", .int(1)), ("B", .array([.ref(ObjRef(num: 3, gen: 1)), .null, .bool(true)]))])
        #expect(s(.dict(d)) == "<</A 1 /B [3 1 R null true] >>")
    }

    @Test func streamLengthIsReplacedByRawCount() throws {
        let stream = PDFStream(dict: PDFDict([("Length", .ref(ObjRef(num: 9, gen: 0))), ("Foo", .int(1))]),
                               rawData: Data("hello".utf8))
        let out = PDFSerializer.serialize(.stream(stream))
        #expect(String(decoding: out, as: UTF8.self) == "<</Length 5 /Foo 1 >>\nstream\nhello\nendstream")
        var parser = PDFParser(data: Data("1 0 obj\n".utf8) + out + Data("\nendobj".utf8), offset: 0)
        let parsed = try parser.parseIndirectObjectForTest()
        #expect(parsed.dictValue?["Length"] == .int(5))
    }

    @Test func nonASCIITextIsUTF16BE() {
        #expect(PDFObject.text("Ș") == .string(Data([0xFE, 0xFF, 0x02, 0x18])))
        #expect(PDFObject.text("plain") == .string(Data("plain".utf8)))
        #expect(PDFObject.text("\u{1F600}") == .string(Data([0xFE, 0xFF, 0xD8, 0x3D, 0xDE, 0x00])))
        #expect(PDFObject.text("a\nb") == .string(Data([0xFE, 0xFF, 0x00, 0x61, 0x00, 0x0A, 0x00, 0x62])))
    }

    @Test func pdfDate() {
        #expect(PDFDate.string(Date(timeIntervalSince1970: 1_795_168_800), timeZone: TimeZone(identifier: "Europe/Chisinau")!) == "D:20261120120000+02'00'")
        #expect(PDFDate.string(Date(timeIntervalSince1970: 1_795_168_800), timeZone: TimeZone(secondsFromGMT: -(5 * 3600 + 1800))!) == "D:20261120043000-05'30'")
    }
}

extension PDFParser {
    /// Test helper: parses one indirect object and returns its value.
    mutating func parseIndirectObjectForTest() throws -> PDFObject {
        try parseIndirectObject(length: { _ in nil }).1
    }
}
