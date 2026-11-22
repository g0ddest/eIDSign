import Foundation

enum PDFSerializer {
    static func serialize(_ obj: PDFObject) -> Data {
        var out = Data()
        write(obj, to: &out)
        return out
    }

    static func write(_ obj: PDFObject, to out: inout Data) {
        switch obj {
        case .null: out.append(contentsOf: Array("null".utf8))
        case .bool(let b): out.append(contentsOf: Array((b ? "true" : "false").utf8))
        case .int(let i): out.append(contentsOf: Array(String(i).utf8))
        case .real(let d): out.append(contentsOf: Array(formatReal(d).utf8))
        case .name(let n): writeName(n, to: &out)
        case .string(let d): writeLiteral(d, to: &out)
        case .hexString(let d):
            out.append(UInt8(ascii: "<"))
            let digits = Array("0123456789ABCDEF".utf8)
            for b in d { out.append(digits[Int(b >> 4)]); out.append(digits[Int(b & 15)]) }
            out.append(UInt8(ascii: ">"))
        case .array(let items):
            out.append(UInt8(ascii: "["))
            for (i, item) in items.enumerated() {
                if i > 0 { out.append(UInt8(ascii: " ")) }
                write(item, to: &out)
            }
            out.append(UInt8(ascii: "]"))
        case .dict(let d): writeDict(d, to: &out)
        case .ref(let r): out.append(contentsOf: Array("\(r.num) \(r.gen) R".utf8))
        case .stream(let s):
            var dict = s.dict
            dict["Length"] = .int(s.rawData.count)
            writeDict(dict, to: &out)
            out.append(contentsOf: Array("\nstream\n".utf8))
            out.append(s.rawData)
            out.append(contentsOf: Array("\nendstream".utf8))
        }
    }

    private static func writeDict(_ d: PDFDict, to out: inout Data) {
        out.append(contentsOf: Array("<<".utf8))
        for key in d.keys {
            writeName(key, to: &out)
            out.append(UInt8(ascii: " "))
            write(d[key] ?? .null, to: &out)
            out.append(UInt8(ascii: " "))
        }
        out.append(contentsOf: Array(">>".utf8))
    }

    private static func writeName(_ name: String, to out: inout Data) {
        out.append(UInt8(ascii: "/"))
        var bytes: [UInt8] = []
        for scalar in name.unicodeScalars {
            if scalar.value <= 0xFF {
                bytes.append(UInt8(scalar.value))
            } else {
                bytes.append(contentsOf: Array(String(scalar).utf8))
            }
        }
        let digits = Array("0123456789ABCDEF".utf8)
        let special = Set("()<>[]{}/%#".utf8)
        for b in bytes {
            if b < 0x21 || b > 0x7E || special.contains(b) {
                out.append(UInt8(ascii: "#"))
                out.append(digits[Int(b >> 4)])
                out.append(digits[Int(b & 15)])
            } else {
                out.append(b)
            }
        }
    }

    private static func writeLiteral(_ d: Data, to out: inout Data) {
        out.append(UInt8(ascii: "("))
        for b in d {
            switch b {
            case UInt8(ascii: "("), UInt8(ascii: ")"), UInt8(ascii: "\\"):
                out.append(UInt8(ascii: "\\")); out.append(b)
            case 0x0D: out.append(contentsOf: Array("\\r".utf8))
            case 0x0A: out.append(contentsOf: Array("\\n".utf8))
            case 0x20...0x7E: out.append(b)
            default:
                out.append(UInt8(ascii: "\\"))
                out.append(UInt8(ascii: "0") + (b >> 6))
                out.append(UInt8(ascii: "0") + ((b >> 3) & 7))
                out.append(UInt8(ascii: "0") + (b & 7))
            }
        }
        out.append(UInt8(ascii: ")"))
    }

    static func formatReal(_ d: Double) -> String {
        guard d.isFinite else { return "0" }
        var s = String(format: "%.10f", d)
        while s.hasSuffix("0") { s.removeLast() }
        if s.hasSuffix(".") { s.removeLast() }
        return (s == "-0" || s.isEmpty) ? "0" : s
    }
}

extension PDFObject {
    /// PDF text string: printable ASCII stays as is, anything else becomes UTF-16BE with a BOM.
    public static func text(_ s: String) -> PDFObject {
        let ascii = s.utf8.allSatisfy { $0 >= 0x20 && $0 <= 0x7E }
        if ascii { return .string(Data(s.utf8)) }
        var bytes: [UInt8] = [0xFE, 0xFF]
        for unit in s.utf16 { bytes.append(UInt8(unit >> 8)); bytes.append(UInt8(unit & 0xFF)) }
        return .string(Data(bytes))
    }
}
