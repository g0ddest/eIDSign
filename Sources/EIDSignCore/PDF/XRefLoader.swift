import Foundation

enum XRefEntry: Equatable, Sendable {
    case free
    case inUse(offset: Int, gen: Int)
    case compressed(stream: Int, index: Int)
}

struct XRefTable {
    var entries: [Int: XRefEntry]
    var trailer: PDFDict
    var startXRef: Int
    /// Classic file: the newest section is an xref stream. Reconstructed file: any object stream exists.
    var lastIsStream: Bool
    var reconstructed: Bool
}

/// Distinguishes "the cross-reference data is unusable" (recoverable by scanning) from fatal conditions.
enum XRefLoader {
    static let maxObjects = 1 << 24
    static let maxChain = 256
    private static let tailWindow = 2048

    // MARK: - Normal loading

    static func load(data: Data) throws -> XRefTable {
        let start = try findStartXRef(data)
        var entries: [Int: XRefEntry] = [:]
        var visited = Set<Int>()
        var newestTrailer: PDFDict?
        var newestIsStream = false
        var next: Int? = start

        while let offset = next {
            guard offset >= 0, offset < data.count, visited.insert(offset).inserted,
                  visited.count <= maxChain else {
                throw PDFError.malformed("bad /Prev chain")
            }
            let section = try readSection(data: data, offset: offset)
            if section.trailer["Encrypt"] != nil { throw PDFError.encrypted }
            merge(section.entries, into: &entries)
            guard entries.count <= data.count else { throw PDFError.malformed("too many xref entries") }
            if let hybrid = section.xrefStm {
                guard hybrid >= 0, hybrid < data.count, visited.insert(hybrid).inserted else {
                    throw PDFError.malformed("bad /XRefStm")
                }
                merge(try readSection(data: data, offset: hybrid).entries, into: &entries)
            }
            if newestTrailer == nil {
                newestTrailer = section.trailer
                newestIsStream = section.isStream
            }
            next = section.prev
        }
        guard let trailer = newestTrailer else { throw PDFError.malformed("no xref section") }
        try validateOffsets(data: data, entries: entries)
        return XRefTable(entries: entries, trailer: trailer, startXRef: start,
                         lastIsStream: newestIsStream, reconstructed: false)
    }

    private static func merge(_ new: [Int: XRefEntry], into entries: inout [Int: XRefEntry]) {
        for (num, entry) in new where entries[num] == nil { entries[num] = entry }
    }

    static func findStartXRef(_ data: Data) throws -> Int {
        let base = data.startIndex
        let from = max(base, data.endIndex - tailWindow)
        guard let r = data.range(of: Data("startxref".utf8), options: .backwards, in: from..<data.endIndex) else {
            throw PDFError.malformed("startxref not found")
        }
        var cursor = ByteCursor(data: data, pos: r.upperBound - base)
        guard let value = cursor.readInt(), value >= 0, value < data.count else {
            throw PDFError.malformed("bad startxref value")
        }
        return value
    }

    /// Every in-use entry must point at "N G obj"; otherwise the table is stale and we rebuild it.
    private static func validateOffsets(data: Data, entries: [Int: XRefEntry]) throws {
        for (num, entry) in entries {
            if case .inUse(let offset, _) = entry {
                guard offset >= 0, offset < data.count, headerMatches(data: data, offset: offset, num: num) else {
                    throw PDFError.malformed("xref offset does not point at object \(num)")
                }
            }
        }
    }

    static func headerMatches(data: Data, offset: Int, num: Int) -> Bool {
        var c = ByteCursor(data: data, pos: offset)
        guard c.readInt() == num, c.readInt() != nil else { return false }
        c.skipWhitespace()
        return c.matches("obj")
    }

    private struct Section {
        var entries: [Int: XRefEntry]
        var trailer: PDFDict
        var prev: Int?
        var xrefStm: Int?
        var isStream: Bool
    }

    private static func readSection(data: Data, offset: Int) throws -> Section {
        var c = ByteCursor(data: data, pos: offset)
        c.skipWhitespace()
        if c.matches("xref") {
            c.pos += 4
            return try readTable(data: data, cursor: &c)
        }
        return try readStream(data: data, offset: offset)
    }

    private static func readTable(data: Data, cursor c: inout ByteCursor) throws -> Section {
        var entries: [Int: XRefEntry] = [:]
        while true {
            c.skipWhitespace()
            if c.matches("trailer") { c.pos += 7; break }
            guard let first = c.readInt(), let count = c.readInt(), first >= 0, count >= 0,
                  first < maxObjects, count <= maxObjects,
                  count <= (data.count - c.pos) / 5 + 1 else {
                throw PDFError.malformed("bad xref subsection")
            }
            for i in 0..<count {
                guard let off = c.readInt(), let gen = c.readInt() else {
                    throw PDFError.malformed("bad xref entry")
                }
                c.skipWhitespace()
                let kind = c.byte()
                c.pos += 1
                let num = first + i
                guard num < maxObjects else { throw PDFError.malformed("object number too large") }
                switch kind {
                case UInt8(ascii: "n"):
                    if entries[num] == nil { entries[num] = .inUse(offset: off, gen: gen) }
                case UInt8(ascii: "f"):
                    if entries[num] == nil { entries[num] = .free }
                default:
                    throw PDFError.malformed("bad xref entry type")
                }
            }
        }
        var parser = PDFParser(data: data, offset: c.pos)
        guard case .dict(let trailer) = try parser.parseObject() else {
            throw PDFError.malformed("trailer is not a dictionary")
        }
        return Section(entries: entries, trailer: trailer, prev: trailer["Prev"]?.intValue,
                       xrefStm: trailer["XRefStm"]?.intValue, isStream: false)
    }

    private static func readStream(data: Data, offset: Int) throws -> Section {
        var parser = PDFParser(data: data, offset: offset)
        let (_, obj) = try parser.parseIndirectObject(length: { _ in nil })
        guard case .stream(let stream) = obj, stream.dict["Type"] == .name("XRef") else {
            throw PDFError.malformed("xref section is neither a table nor an XRef stream")
        }
        let dict = stream.dict
        guard case .array(let wArray)? = dict["W"], wArray.count == 3 else {
            throw PDFError.malformed("bad /W")
        }
        var widths: [Int] = []
        for w in wArray {
            guard let n = w.intValue, n >= 0, n <= 8 else { throw PDFError.malformed("bad /W width") }
            widths.append(n)
        }
        let rowWidth = widths.reduce(0, +)
        guard rowWidth > 0 else { throw PDFError.malformed("empty /W") }
        guard let size = dict["Size"]?.intValue, size >= 0, size <= maxObjects else {
            throw PDFError.malformed("bad /Size")
        }
        var ranges: [(start: Int, count: Int)] = []
        if case .array(let idx)? = dict["Index"] {
            guard idx.count % 2 == 0 else { throw PDFError.malformed("bad /Index") }
            for i in stride(from: 0, to: idx.count, by: 2) {
                guard let s = idx[i].intValue, let n = idx[i + 1].intValue,
                      s >= 0, n >= 0, s < maxObjects, n <= maxObjects else {
                    throw PDFError.malformed("bad /Index range")
                }
                ranges.append((s, n))
            }
        } else if dict["Index"] == nil {
            ranges = [(0, size)]
        } else {
            throw PDFError.malformed("bad /Index")
        }

        var total = 0
        for r in ranges {
            total += r.count  // each <= maxObjects, so no overflow for any realistic number of ranges
            guard total <= data.count else { throw PDFError.malformed("xref stream declares more entries than the file has bytes") }
        }
        let body = try stream.decodedData()
        var available = body.count / rowWidth
        var pos = body.startIndex
        var entries: [Int: XRefEntry] = [:]
        for (start, count) in ranges {
            guard count <= available else { throw PDFError.malformed("xref stream too short") }
            available -= count
            for i in 0..<count {
                func field(_ w: Int) throws -> Int {
                    var v: UInt64 = 0
                    for _ in 0..<w { v = v << 8 | UInt64(body[pos]); pos += 1 }
                    guard let value = Int(exactly: v) else { throw PDFError.malformed("xref field overflow") }
                    return value
                }
                let f0 = try field(widths[0]), f1 = try field(widths[1]), f2 = try field(widths[2])
                let num = start + i
                guard num < maxObjects else { throw PDFError.malformed("object number too large") }
                let type = widths[0] == 0 ? 1 : f0
                guard entries[num] == nil else { continue }
                switch type {
                case 0: entries[num] = .free
                case 1: entries[num] = .inUse(offset: f1, gen: f2)
                case 2: entries[num] = .compressed(stream: f1, index: f2)
                default: break  // unknown types are treated as references to the null object
                }
            }
        }
        return Section(entries: entries, trailer: dict, prev: dict["Prev"]?.intValue, xrefStm: nil, isStream: true)
    }

    // MARK: - Reconstruction

    static func reconstruct(data: Data) throws -> XRefTable {
        let base = data.startIndex
        var entries: [Int: (entry: XRefEntry, pos: Int)] = [:]
        // Real object headers whose objects our parser cannot read (a quirk lenient readers tolerate, such as a bare
        // keyword in a dictionary). They still exist for every other reader, so they fill the gaps readable
        // definitions leave: a rebuilt table must never free an object the file defines.
        var unreadable: [Int: (start: Int, gen: Int)] = [:]
        var objectStreams: [(pos: Int, num: Int, stream: PDFStream)] = []
        var rootCandidates: [(pos: Int, dict: PDFDict)] = []
        var catalogs: [(pos: Int, ref: ObjRef)] = []
        // Total bytes the scan may hand to the parser across all candidates: keeps recovery linear.
        var budget = 8 * data.count + 65536

        func isSecurityHandler(_ d: PDFDict) -> Bool {
            d["Filter"] != nil && d["O"] != nil && d["U"] != nil
        }

        // Forward-only index of `endobj` positions; each candidate is parsed only up to the next one.
        var endObjs: [Int] = []
        do {
            let endMarker = Data("endobj".utf8)
            var p = 0
            while p < data.count, let r = data.range(of: endMarker, options: [], in: (base + p)..<data.endIndex) {
                endObjs.append(r.lowerBound - base)
                p = r.upperBound - base
            }
        }
        var endCursor = 0

        /// Parses an indirect object starting at `start`, never reading past `limit`.
        func parseCandidate(start: Int, limit: Int) -> (ref: ObjRef, obj: PDFObject, end: Int)? {
            budget -= limit - start
            let slice = data[(base + start)..<(base + limit)]
            var parser = PDFParser(data: slice, offset: 0)
            guard let (ref, obj) = try? parser.parseIndirectObject(length: { _ in nil }) else { return nil }
            return (ref, obj, start + parser.offset)
        }

        let marker = Data("obj".utf8)
        var pos = 0
        while pos < data.count, budget > 0,
              let r = data.range(of: marker, options: [], in: (base + pos)..<data.endIndex) {
            let keyword = r.lowerBound - base
            pos = keyword + 3
            guard let header = objectHeader(before: keyword, in: data),
                  !(pos < data.count && isRegular(data[base + pos])) else { continue }
            while endCursor < endObjs.count, endObjs[endCursor] < keyword { endCursor += 1 }
            let near = endCursor < endObjs.count ? min(endObjs[endCursor] + 6, data.count) : data.count
            var parsed = parseCandidate(start: header.start, limit: near)
            if parsed == nil, near < data.count, budget > data.count - header.start {
                parsed = parseCandidate(start: header.start, limit: data.count)  // e.g. "endobj" inside stream data
            }
            guard let (ref, obj, end) = parsed, ref.num == header.num else {
                if parsed == nil, let gen = header.gen { unreadable[header.num] = (header.start, gen) }
                continue
            }
            pos = max(pos, end)
            entries[ref.num] = (.inUse(offset: header.start, gen: ref.gen), header.start)
            switch obj {
            case .stream(let s):
                if s.dict["Encrypt"] != nil { throw PDFError.encrypted }
                switch s.dict["Type"] {
                case .name("ObjStm"): objectStreams.append((header.start, ref.num, s))
                case .name("XRef"): if s.dict["Root"] != nil { rootCandidates.append((header.start, s.dict)) }
                default: break
                }
            case .dict(let d):
                if isSecurityHandler(d) { throw PDFError.encrypted }
                if d["Type"] == .name("Catalog") { catalogs.append((header.start, ref)) }
            default: break
            }
        }

        for stm in objectStreams {
            guard budget > 0, let parsed = try? ObjectStream(stream: stm.stream) else { continue }
            budget -= parsed.data.count
            for (i, item) in parsed.items.enumerated() {
                if let existing = entries[item.num], existing.pos > stm.pos { continue }
                entries[item.num] = (.compressed(stream: stm.num, index: i), stm.pos)
            }
        }
        for (num, fallback) in unreadable where entries[num] == nil {
            entries[num] = (.inUse(offset: fallback.start, gen: fallback.gen), fallback.start)
        }

        let trailerMarker = Data("trailer".utf8)
        var tpos = 0
        while tpos < data.count, budget > 0,
              let r = data.range(of: trailerMarker, options: [], in: (base + tpos)..<data.endIndex) {
            tpos = r.upperBound - base
            let limit = min(data.count, tpos + 65536)
            budget -= limit - tpos
            var parser = PDFParser(data: data[(base + tpos)..<(base + limit)], offset: 0)
            if case .dict(let d)? = try? parser.parseObject() {
                if d["Encrypt"] != nil { throw PDFError.encrypted }
                if d["Root"] != nil { rootCandidates.append((r.lowerBound - base, d)) }
            }
        }

        var trailer: PDFDict
        if let best = rootCandidates.max(by: { $0.pos < $1.pos }) {
            trailer = best.dict
            for key in ["Type", "W", "Index", "Filter", "DecodeParms", "Length", "Prev", "XRefStm"] {
                trailer[key] = nil
            }
        } else if let catalog = catalogs.max(by: { $0.pos < $1.pos }) {
            trailer = PDFDict([("Root", .ref(catalog.ref))])
        } else {
            throw PDFError.malformed("no document catalog found")
        }
        if let root = trailer["Root"]?.refValue, entries[root.num] == nil,
           let catalog = catalogs.max(by: { $0.pos < $1.pos }) {
            trailer["Root"] = .ref(catalog.ref)
        }
        trailer["Size"] = .int((entries.keys.max() ?? 0) + 1)

        let startXRef = (try? findStartXRef(data)) ?? 0
        return XRefTable(entries: entries.mapValues(\.entry), trailer: trailer, startXRef: startXRef,
                         lastIsStream: !objectStreams.isEmpty, reconstructed: true)
    }

    private static func isRegular(_ b: UInt8) -> Bool {
        switch b {
        case 0, 9, 10, 12, 13, 32, UInt8(ascii: "("), UInt8(ascii: ")"), UInt8(ascii: "<"), UInt8(ascii: ">"),
             UInt8(ascii: "["), UInt8(ascii: "]"), UInt8(ascii: "{"), UInt8(ascii: "}"), UInt8(ascii: "/"),
             UInt8(ascii: "%"): false
        default: true
        }
    }

    private static func isDigit(_ b: UInt8) -> Bool { b >= 0x30 && b <= 0x39 }
    private static func isSpace(_ b: UInt8) -> Bool { b == 0 || b == 9 || b == 10 || b == 12 || b == 13 || b == 32 }

    /// Walks backwards from an `obj` keyword over `N G ` and returns where the header starts; `gen` is nil when the
    /// generation number is not a plausible one (the header still counts for objects that parse).
    private static func objectHeader(before keyword: Int, in data: Data) -> (start: Int, num: Int, gen: Int?)? {
        let base = data.startIndex
        var i = keyword
        func skipSpaces() -> Int { var n = 0; while i > 0, isSpace(data[base + i - 1]) { i -= 1; n += 1 }; return n }
        func skipDigits() -> Int { var n = 0; while i > 0, isDigit(data[base + i - 1]) { i -= 1; n += 1 }; return n }
        _ = skipSpaces()
        let genEnd = i
        let genDigits = skipDigits()
        let genStart = i
        guard genDigits > 0, skipSpaces() > 0 else { return nil }
        let numEnd = i
        let digits = skipDigits()
        guard digits > 0, digits <= 10, !(i > 0 && isRegular(data[base + i - 1])) else { return nil }
        guard let num = Int(String(decoding: data[(base + i)..<(base + numEnd)], as: UTF8.self)), num < maxObjects else { return nil }
        let gen = genDigits <= 5 ? Int(String(decoding: data[(base + genStart)..<(base + genEnd)], as: UTF8.self)) : nil
        return (i, num, gen.flatMap { $0 <= 65535 ? $0 : nil })
    }
}

/// Decoded `/Type /ObjStm`: the member object numbers and where each one starts.
struct ObjectStream {
    let data: Data
    let first: Int
    let items: [(num: Int, offset: Int)]

    init(stream: PDFStream) throws {
        guard let n = stream.dict["N"]?.intValue, let first = stream.dict["First"]?.intValue,
              n >= 0, first >= 0 else { throw PDFError.malformed("bad ObjStm dictionary") }
        let decoded = try stream.decodedData()
        guard first <= decoded.count, n <= decoded.count / 2 else { throw PDFError.malformed("ObjStm /N or /First out of range") }
        var parser = PDFParser(data: decoded, offset: 0)
        var items: [(Int, Int)] = []
        items.reserveCapacity(n)
        for _ in 0..<n {
            guard case .int(let num) = try parser.parseObject(), case .int(let off) = try parser.parseObject(),
                  num >= 0, num < XRefLoader.maxObjects, off >= 0, off <= decoded.count - first else {
                throw PDFError.malformed("bad ObjStm header")
            }
            items.append((num, off))
        }
        self.data = decoded
        self.first = first
        self.items = items
    }

    func object(num: Int, hintIndex: Int) throws -> PDFObject {
        let index: Int
        if items.indices.contains(hintIndex), items[hintIndex].num == num {
            index = hintIndex
        } else if let found = items.firstIndex(where: { $0.num == num }) {
            index = found
        } else {
            throw PDFError.objectNotFound(ObjRef(num: num, gen: 0))
        }
        var parser = PDFParser(data: data, offset: first + items[index].offset)
        return try parser.parseObject()
    }
}

/// Minimal tolerant byte scanner for xref tables.
struct ByteCursor {
    let data: Data
    var pos: Int

    func byte() -> UInt8? {
        pos >= 0 && pos < data.count ? data[data.startIndex + pos] : nil
    }

    mutating func skipWhitespace() {
        while let b = byte(), b == 0 || b == 9 || b == 10 || b == 12 || b == 13 || b == 32 { pos += 1 }
    }

    /// Skips whitespace and reads a non-negative decimal integer; leaves `pos` after it.
    mutating func readInt() -> Int? {
        skipWhitespace()
        let start = pos
        var value = 0
        while let b = byte(), b >= 0x30, b <= 0x39 {
            let (m, o1) = value.multipliedReportingOverflow(by: 10)
            let (s, o2) = m.addingReportingOverflow(Int(b - 0x30))
            guard !o1, !o2 else { return nil }
            value = s
            pos += 1
        }
        return pos > start ? value : nil
    }

    func matches(_ word: String) -> Bool {
        for (k, ch) in word.utf8.enumerated() where byte(at: pos + k) != ch { return false }
        return true
    }

    private func byte(at p: Int) -> UInt8? {
        p >= 0 && p < data.count ? data[data.startIndex + p] : nil
    }
}
