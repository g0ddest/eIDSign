import Foundation

/// A lexer/parser of PDF objects over `Data` with integer offsets (offsets are counted from `startIndex`).
struct PDFParser {
    private let data: Data
    private let base: Int
    private let count: Int
    private(set) var offset: Int

    private static let maxDepth = 100
    private static let endstream = Data("endstream".utf8)

    init(data: Data, offset: Int) {
        self.data = data
        self.base = data.startIndex
        self.count = data.count
        self.offset = offset
    }

    // MARK: - Character classes

    private static func isWhite(_ b: UInt8) -> Bool {
        b == 0 || b == 9 || b == 10 || b == 12 || b == 13 || b == 32
    }
    private static func isDelimiter(_ b: UInt8) -> Bool {
        switch b {
        case UInt8(ascii: "("), UInt8(ascii: ")"), UInt8(ascii: "<"), UInt8(ascii: ">"),
             UInt8(ascii: "["), UInt8(ascii: "]"), UInt8(ascii: "{"), UInt8(ascii: "}"),
             UInt8(ascii: "/"), UInt8(ascii: "%"): true
        default: false
        }
    }
    private static func isRegular(_ b: UInt8) -> Bool { !isWhite(b) && !isDelimiter(b) }
    private static func isDigit(_ b: UInt8) -> Bool { b >= 0x30 && b <= 0x39 }
    private static func hexValue(_ b: UInt8) -> UInt8? {
        switch b {
        case 0x30...0x39: b - 0x30
        case 0x41...0x46: b - 0x41 + 10
        case 0x61...0x66: b - 0x61 + 10
        default: nil
        }
    }

    private func peek(_ i: Int) -> UInt8? { i >= 0 && i < count ? data[base + i] : nil }

    private mutating func skipWhitespaceAndComments() {
        while let b = peek(offset) {
            if Self.isWhite(b) {
                offset += 1
            } else if b == UInt8(ascii: "%") {
                while let c = peek(offset), c != 10, c != 13 { offset += 1 }
            } else {
                return
            }
        }
    }

    /// Whether the keyword matches at the position and ends at a token boundary.
    private func matches(_ word: String, at i: Int) -> Bool {
        let w = Array(word.utf8)
        for (k, ch) in w.enumerated() where peek(i + k) != ch { return false }
        if let next = peek(i + w.count) { return !Self.isRegular(next) }
        return true
    }

    // MARK: - Objects

    mutating func parseObject() throws -> PDFObject {
        try parseObject(depth: 0)
    }

    private mutating func parseObject(depth: Int) throws -> PDFObject {
        guard depth < Self.maxDepth else { throw PDFError.malformed("nesting too deep") }
        skipWhitespaceAndComments()
        guard let b = peek(offset) else { throw PDFError.malformed("unexpected end of data") }
        switch b {
        case UInt8(ascii: "<"):
            if peek(offset + 1) == UInt8(ascii: "<") { return try parseDict(depth: depth) }
            return try parseHexString()
        case UInt8(ascii: "["):
            offset += 1
            var items: [PDFObject] = []
            while true {
                skipWhitespaceAndComments()
                guard let c = peek(offset) else { throw PDFError.malformed("unterminated array") }
                if c == UInt8(ascii: "]") { offset += 1; break }
                items.append(try parseObject(depth: depth + 1))
            }
            return .array(items)
        case UInt8(ascii: "("): return try parseLiteralString()
        case UInt8(ascii: "/"): return .name(try parseName())
        case UInt8(ascii: "+"), UInt8(ascii: "-"), UInt8(ascii: "."), 0x30...0x39:
            return try parseNumberOrRef()
        default:
            guard Self.isRegular(b) else {
                throw PDFError.malformed("unexpected character at \(offset)")
            }
            let start = offset
            while let c = peek(offset), Self.isRegular(c) { offset += 1 }
            switch String(decoding: data[(base + start)..<(base + offset)], as: UTF8.self) {
            case "true": return .bool(true)
            case "false": return .bool(false)
            case "null": return .null
            default: throw PDFError.malformed("unknown keyword at \(start)")
            }
        }
    }

    private mutating func parseDict(depth: Int) throws -> PDFObject {
        offset += 2
        var dict = PDFDict()
        while true {
            skipWhitespaceAndComments()
            guard let c = peek(offset) else { throw PDFError.malformed("unterminated dictionary") }
            if c == UInt8(ascii: ">") {
                guard peek(offset + 1) == UInt8(ascii: ">") else { throw PDFError.malformed("bad dictionary end") }
                offset += 2
                return .dict(dict)
            }
            guard c == UInt8(ascii: "/") else { throw PDFError.malformed("dictionary key is not a name") }
            let key = try parseName()
            dict[key] = try parseObject(depth: depth + 1)
        }
    }

    private mutating func parseName() throws -> String {
        offset += 1  // "/"
        var bytes: [UInt8] = []
        while let c = peek(offset), Self.isRegular(c) {
            if c == UInt8(ascii: "#"), let h = peek(offset + 1).flatMap(Self.hexValue),
               let l = peek(offset + 2).flatMap(Self.hexValue) {
                bytes.append(h << 4 | l)
                offset += 3
            } else {
                bytes.append(c)
                offset += 1
            }
        }
        return String(String.UnicodeScalarView(bytes.map { Unicode.Scalar($0) }))
    }

    private mutating func parseHexString() throws -> PDFObject {
        offset += 1
        var out = Data()
        var high: UInt8?
        while true {
            guard let c = peek(offset) else { throw PDFError.malformed("unterminated hex string") }
            offset += 1
            if c == UInt8(ascii: ">") { break }
            if Self.isWhite(c) { continue }
            guard let v = Self.hexValue(c) else { throw PDFError.malformed("bad hex digit") }
            if let h = high { out.append(h << 4 | v); high = nil } else { high = v }
        }
        if let h = high { out.append(h << 4) }
        return .hexString(out)
    }

    private mutating func parseLiteralString() throws -> PDFObject {
        offset += 1
        var out = Data()
        var depth = 1
        while true {
            guard let c = peek(offset) else { throw PDFError.malformed("unterminated string") }
            offset += 1
            switch c {
            case UInt8(ascii: "("):
                depth += 1
                out.append(c)
            case UInt8(ascii: ")"):
                depth -= 1
                if depth == 0 { return .string(out) }
                out.append(c)
            case 13:  // CR and CRLF inside a string → LF
                if peek(offset) == 10 { offset += 1 }
                out.append(10)
            case UInt8(ascii: "\\"):
                guard let e = peek(offset) else { throw PDFError.malformed("unterminated string") }
                offset += 1
                switch e {
                case UInt8(ascii: "n"): out.append(10)
                case UInt8(ascii: "r"): out.append(13)
                case UInt8(ascii: "t"): out.append(9)
                case UInt8(ascii: "b"): out.append(8)
                case UInt8(ascii: "f"): out.append(12)
                case 10: break
                case 13: if peek(offset) == 10 { offset += 1 }
                case 0x30...0x37:
                    var v = Int(e - 0x30)
                    var n = 1
                    while n < 3, let d = peek(offset), d >= 0x30, d <= 0x37 {
                        v = v * 8 + Int(d - 0x30)
                        offset += 1
                        n += 1
                    }
                    out.append(UInt8(truncatingIfNeeded: v))
                default: out.append(e)  // \( \) \\ and unknown ones: the backslash is dropped
                }
            default:
                out.append(c)
            }
        }
    }

    private mutating func parseNumberOrRef() throws -> PDFObject {
        let start = offset
        var sawDot = false
        if let c = peek(offset), c == UInt8(ascii: "+") || c == UInt8(ascii: "-") { offset += 1 }
        while let c = peek(offset) {
            if Self.isDigit(c) { offset += 1 }
            else if c == UInt8(ascii: ".") { sawDot = true; offset += 1 }
            else { break }
        }
        // Non-conforming writers emit exponent notation (`-2e-05`); read it as a real instead of failing the object.
        if let e = peek(offset), e == UInt8(ascii: "e") || e == UInt8(ascii: "E") {
            var i = offset + 1
            if let sign = peek(i), sign == UInt8(ascii: "+") || sign == UInt8(ascii: "-") { i += 1 }
            if let d = peek(i), Self.isDigit(d) {
                while let d = peek(i), Self.isDigit(d) { i += 1 }
                offset = i
                sawDot = true
            }
        }
        let text = String(decoding: data[(base + start)..<(base + offset)], as: UTF8.self)
        if !sawDot, let n = Int(text) {
            if n >= 0, Self.isDigit(data[base + start]), let ref = tryReference(num: n) { return ref }
            return .int(n)
        }
        guard let d = Double(text) else { throw PDFError.malformed("bad number '\(text)'") }
        return .real(d)
    }

    /// After a non-negative integer: `G R` → a reference; otherwise the position does not change.
    private mutating func tryReference(num: Int) -> PDFObject? {
        let saved = offset
        skipWhitespaceAndComments()
        let genStart = offset
        while let c = peek(offset), Self.isDigit(c) { offset += 1 }
        if offset > genStart,
           let gen = Int(String(decoding: data[(base + genStart)..<(base + offset)], as: UTF8.self)) {
            skipWhitespaceAndComments()
            if matches("R", at: offset) {
                offset += 1
                return .ref(ObjRef(num: num, gen: gen))
            }
        }
        offset = saved
        return nil
    }

    // MARK: - Indirect objects

    mutating func parseIndirectObject(length: (ObjRef) throws -> Int?) throws -> (ObjRef, PDFObject) {
        skipWhitespaceAndComments()
        guard case .int(let num) = try parseObject(), case .int(let gen) = try parseObject(),
              num >= 0, gen >= 0 else {
            throw PDFError.malformed("bad indirect object header")
        }
        skipWhitespaceAndComments()
        guard matches("obj", at: offset) else { throw PDFError.malformed("missing obj keyword") }
        offset += 3
        let ref = ObjRef(num: num, gen: gen)
        let obj = try parseObject()
        skipWhitespaceAndComments()
        var result = obj
        if case .dict(let dict) = obj, matches("stream", at: offset) {
            result = .stream(try readStream(dict: dict, length: length))
            skipWhitespaceAndComments()
        }
        if matches("endobj", at: offset) { offset += 6 }
        return (ref, result)
    }

    private mutating func readStream(dict: PDFDict, length: (ObjRef) throws -> Int?) throws -> PDFStream {
        offset += 6
        if peek(offset) == 13 {
            offset += peek(offset + 1) == 10 ? 2 : 1
        } else if peek(offset) == 10 {
            offset += 1
        }
        let start = offset
        var declared: Int?
        switch dict["Length"] {
        case .int(let n)?: declared = n
        case .ref(let r)?: declared = (try? length(r)) ?? nil
        default: break
        }
        if let n = declared, n >= 0, n <= count - start {
            var p = start + n
            if peek(p) == 13 { p += peek(p + 1) == 10 ? 2 : 1 } else if peek(p) == 10 { p += 1 }
            if matches("endstream", at: p) {
                offset = p + 9
                return PDFStream(dict: dict, rawData: Data(data[(base + start)..<(base + start + n)]))
            }
        }
        // Fallback: look for endstream and drop one trailing EOL.
        guard let r = data.range(of: Self.endstream, options: [], in: (base + start)..<(base + count)) else {
            throw PDFError.malformed("missing endstream")
        }
        var end = r.lowerBound - base
        if end > start, peek(end - 1) == 10 {
            end -= 1
            if end > start, peek(end - 1) == 13 { end -= 1 }
        } else if end > start, peek(end - 1) == 13 {
            end -= 1
        }
        offset = r.upperBound - base
        return PDFStream(dict: dict, rawData: Data(data[(base + start)..<(base + end)]))
    }
}
