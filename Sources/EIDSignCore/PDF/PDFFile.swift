import Foundation

public final class PDFFile: @unchecked Sendable {   // immutable after init; the object-stream cache is lock-guarded
    public let data: Data
    /// The newest trailer (/Root, /Info, /ID, /Size).
    public let trailer: PDFDict
    /// Value of the last `startxref`.
    public let startXRef: Int
    /// Reconstructed files: true when the file contains object streams (not "the last xref is a stream").
    public let lastXRefIsStream: Bool
    public let size: Int
    public let wasReconstructed: Bool
    /// Every used object; for reconstructed files, every object found (newest occurrence wins).
    public let objectRefs: [ObjRef]

    /// Number of bytes before the `%PDF-` header (0 for a normal file).
    var headerOffset: Int {
        data.range(of: Data("%PDF-".utf8), options: [], in: data.startIndex..<min(data.endIndex, data.startIndex + 1024))
            .map { $0.lowerBound - data.startIndex } ?? 0
    }

    private let entries: [Int: XRefEntry]
    private let lock = NSLock()
    private var objectStreams: [Int: ObjectStream] = [:]

    public convenience init(data: Data) throws {
        let header = Data("%PDF-".utf8)
        guard data.range(of: header, options: [], in: data.startIndex..<min(data.endIndex, data.startIndex + 1024)) != nil else {
            throw PDFError.notAPDF
        }
        try self.init(data: data, table: PDFFile.loadTable(data: data))
        guard let root = trailer["Root"], (try? resolve(root).dictValue) != nil else {
            throw PDFError.malformed("missing or invalid /Root")
        }
    }

    private init(data: Data, table: XRefTable) throws {
        if table.trailer["Encrypt"] != nil { throw PDFError.encrypted }
        self.data = data
        self.trailer = table.trailer
        self.startXRef = table.startXRef
        self.lastXRefIsStream = table.lastIsStream
        self.wasReconstructed = table.reconstructed
        self.entries = table.entries
        var maxNum = 0
        var refs: [ObjRef] = []
        for (num, entry) in table.entries {
            switch entry {
            case .free: continue
            case .inUse(_, let gen): refs.append(ObjRef(num: num, gen: gen))
            case .compressed: refs.append(ObjRef(num: num, gen: 0))
            }
            maxNum = max(maxNum, num)
        }
        self.objectRefs = refs.sorted()
        if let declared = table.trailer["Size"]?.intValue, declared >= 0, declared <= XRefLoader.maxObjects {
            self.size = max(declared, maxNum + 1)
        } else {
            self.size = maxNum + 1
        }
    }

    /// Loads the xref chain; if it is missing, damaged, stale or its /Root is unusable, rebuilds it by scanning.
    private static func loadTable(data: Data) throws -> XRefTable {
        var loaded: XRefTable?
        do { loaded = try XRefLoader.load(data: data) } catch PDFError.encrypted { throw PDFError.encrypted } catch { loaded = nil }
        if let table = loaded {
            if table.trailer["Encrypt"] != nil { return table }
            let probe = try PDFFile(data: data, table: table)
            if let root = table.trailer["Root"], (try? probe.resolve(root).dictValue) != nil {
                return table
            }
        }
        return try XRefLoader.reconstruct(data: data)
    }

    public func object(_ ref: ObjRef) throws -> PDFObject {
        // ISO 32000: a reference to an undefined object (absent, free, or wrong generation) is the null object.
        switch entries[ref.num] {
        case nil, .free?: return .null
        case .inUse(_, let gen)? where gen != ref.gen: return .null
        case .compressed? where ref.gen != 0: return .null
        case .inUse(let offset, _)?:
            var parser = PDFParser(data: data, offset: offset)
            let (parsed, obj) = try parser.parseIndirectObject(length: { [self] lengthRef in
                // Only a plain integer object may supply /Length; avoids recursion through streams.
                guard case .inUse(let lo, _)? = entries[lengthRef.num] else { return nil }
                var p = PDFParser(data: data, offset: lo)
                guard case .int(let n)? = try? p.parseIndirectObject(length: { _ in nil }).1 else { return nil }
                return n
            })
            guard parsed.num == ref.num else { throw PDFError.malformed("object \(ref.num) not at its xref offset") }
            return obj
        case .compressed(let streamNum, let index)?:
            let stream = try objectStream(streamNum)
            return try stream.object(num: ref.num, hintIndex: index)
        }
    }

    public func resolve(_ obj: PDFObject) throws -> PDFObject {
        var current = obj
        var hops = 0
        while case .ref(let r) = current {
            hops += 1
            guard hops <= 32 else { throw PDFError.malformed("reference chain too long") }
            current = try object(r)
        }
        return current
    }

    /// The raw xref entry (in-use offset/gen, compressed stream number/index, or free) for an object number.
    func xrefEntry(_ objectNumber: Int) -> XRefEntry? { entries[objectNumber] }

    public func objectOffset(_ ref: ObjRef) -> Int? {
        if case .inUse(let offset, _)? = entries[ref.num] { return offset }
        return nil
    }

    private func objectStream(_ num: Int) throws -> ObjectStream {
        if let cached = lock.withLock({ objectStreams[num] }) { return cached }
        guard case .inUse? = entries[num] else { throw PDFError.malformed("object stream \(num) is not a plain object") }
        guard case .stream(let s) = try object(ObjRef(num: num, gen: 0)) else {
            throw PDFError.malformed("object stream \(num) is not a stream")
        }
        let parsed = try ObjectStream(stream: s)
        lock.withLock { objectStreams[num] = parsed }
        return parsed
    }
}
