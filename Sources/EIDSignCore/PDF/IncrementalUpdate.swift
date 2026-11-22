import Foundation

/// Appends new/replaced objects plus a fresh xref section to the original bytes (the original stays a prefix).
public struct IncrementalUpdate {
    private let file: PDFFile
    private var objects: [Int: (ref: ObjRef, obj: PDFObject)] = [:]
    private var nextNumber: Int

    public init(file: PDFFile) {
        self.file = file
        self.nextNumber = file.size
    }

    public mutating func allocate() -> ObjRef {
        let ref = ObjRef(num: nextNumber, gen: 0)
        nextNumber += 1
        return ref
    }

    /// New or replacing object. A replacement must carry the object's existing generation number.
    public mutating func set(_ ref: ObjRef, _ obj: PDFObject) {
        objects[ref.num] = (ref, obj)
        nextNumber = max(nextNumber, ref.num + 1)
    }

    private enum Entry {
        case free(next: Int)
        case inUse(offset: Int, gen: Int)
        case compressed(stream: Int, index: Int)
    }

    public func write() -> (data: Data, offsets: [ObjRef: Int]) {
        var out = file.data
        if let last = out.last, last != 0x0A, last != 0x0D { out.append(0x0A) }

        var offsets: [ObjRef: Int] = [:]
        var entries: [Int: Entry] = [:]
        let full = file.wasReconstructed
        // Offsets in a PDF count from the `%PDF-` header. Reconstructed files get a complete new table whose offsets
        // we choose, so write them header-relative (what qpdf and other readers expect when bytes precede the
        // header, e.g. a PDF inside a CMS envelope). An incremental section continues the convention of the table it
        // extends, which the loader only accepted when its offsets were absolute.
        let shift = full ? file.headerOffset : 0
        func wire(_ rows: [(num: Int, entry: Entry)]) -> [(num: Int, entry: Entry)] {
            rows.map { row in
                if case .inUse(let offset, let gen) = row.entry { return (row.num, .inUse(offset: offset - shift, gen: gen)) }
                return row
            }
        }

        if full {
            for ref in file.objectRefs {
                switch file.xrefEntry(ref.num) {
                // An object found only before the header has no header-relative offset: it is left out (free).
                case .inUse(let offset, let gen)? where offset >= shift: entries[ref.num] = .inUse(offset: offset, gen: gen)
                case .compressed(let stream, let index)?: entries[ref.num] = .compressed(stream: stream, index: index)
                default: break
                }
            }
        }
        for num in objects.keys.sorted() {
            guard let (ref, obj) = objects[num] else { continue }
            let offset = out.count
            offsets[ref] = offset
            entries[num] = .inUse(offset: offset, gen: ref.gen)
            out.append(contentsOf: Array("\(ref.num) \(ref.gen) obj\n".utf8))
            PDFSerializer.write(obj, to: &out)
            out.append(contentsOf: Array("\nendobj\n".utf8))
        }

        let useStream = full ? file.objectRefs.contains { if case .compressed? = file.xrefEntry($0.num) { true } else { false } }
                             : file.lastXRefIsStream
        var highest = entries.keys.max() ?? 0
        if !full { highest = max(highest, file.size - 1) }
        let xrefOffset = out.count

        var trailer = PDFDict()
        func copyIdentity(into dict: inout PDFDict) {
            for key in ["Root", "Info", "ID"] {
                if let v = file.trailer[key] { dict[key] = v }
            }
        }

        if useStream {
            let xrefNum = max(highest + 1, nextNumber)
            entries[xrefNum] = .inUse(offset: xrefOffset, gen: 0)
            highest = xrefNum
            let rows = wire(Self.rows(entries, highest: highest, full: full))
            var maxField = 0
            for (_, e) in rows {
                switch e {
                case .free(let next): maxField = max(maxField, next)
                case .inUse(let offset, _): maxField = max(maxField, offset)
                case .compressed(let stream, _): maxField = max(maxField, stream)
                }
            }
            var width = 1
            while width < 8, maxField >> (8 * width) != 0 { width += 1 }
            var body = Data()
            func put(_ value: Int, _ n: Int) { for i in (0..<n).reversed() { body.append(UInt8((value >> (8 * i)) & 0xFF)) } }
            for (num, e) in rows {
                switch e {
                case .free(let next): put(0, 1); put(next, width); put(num == 0 ? 0xFFFF : 0, 2)
                case .inUse(let offset, let gen): put(1, 1); put(offset, width); put(gen, 2)
                case .compressed(let stream, let index): put(2, 1); put(stream, width); put(index, 2)
                }
            }
            var index: [PDFObject] = []
            for (start, count) in Self.ranges(rows.map(\.num)) { index += [.int(start), .int(count)] }
            trailer["Type"] = .name("XRef")
            trailer["Size"] = .int(highest + 1)
            trailer["W"] = .array([.int(1), .int(width), .int(2)])
            trailer["Index"] = .array(index)
            copyIdentity(into: &trailer)
            if !full { trailer["Prev"] = .int(file.startXRef) }
            out.append(contentsOf: Array("\(xrefNum) 0 obj\n".utf8))
            PDFSerializer.write(.stream(PDFStream(dict: trailer, rawData: body)), to: &out)
            out.append(contentsOf: Array("\nendobj\n".utf8))
        } else {
            var rows = wire(Self.rows(entries, highest: highest, full: full))
            if rows.isEmpty { rows = [(0, .free(next: 0))] }   // an update that writes nothing still needs a valid section
            out.append(contentsOf: Array("xref\n".utf8))
            var cursor = 0
            for (start, count) in Self.ranges(rows.map(\.num)) {
                out.append(contentsOf: Array("\(start) \(count)\n".utf8))
                for (num, e) in rows[cursor..<(cursor + count)] {
                    let line: String
                    switch e {
                    case .free(let next): line = String(format: "%010d %05d f\r\n", next, num == 0 ? 65535 : 0)
                    case .inUse(let offset, let gen): line = String(format: "%010d %05d n\r\n", offset, gen)
                    case .compressed: line = "0000000000 00000 f\r\n"   // unreachable: compressed implies the stream form
                    }
                    out.append(contentsOf: Array(line.utf8))
                }
                cursor += count
            }
            trailer["Size"] = .int(highest + 1)
            copyIdentity(into: &trailer)
            if !full { trailer["Prev"] = .int(file.startXRef) }
            out.append(contentsOf: Array("trailer\n".utf8))
            PDFSerializer.write(.dict(trailer), to: &out)
            out.append(0x0A)
        }
        out.append(contentsOf: Array("startxref\n\(xrefOffset - shift)\n%%EOF\n".utf8))
        return (out, offsets)
    }

    /// Sorted rows; a full listing fills gaps with a linked free list starting at object 0.
    private static func rows(_ entries: [Int: Entry], highest: Int, full: Bool) -> [(num: Int, entry: Entry)] {
        guard full else { return entries.keys.sorted().map { ($0, entries[$0]!) } }
        var result: [(num: Int, entry: Entry)] = []
        var nextFree = 0
        for num in stride(from: highest, through: 0, by: -1) {
            if let e = entries[num] {
                result.append((num, e))
            } else {
                result.append((num, .free(next: nextFree)))
                nextFree = num
            }
        }
        return result.reversed()
    }

    private static func ranges(_ nums: [Int]) -> [(start: Int, count: Int)] {
        var result: [(start: Int, count: Int)] = []
        for n in nums {
            if let last = result.last, last.start + last.count == n {
                result[result.count - 1].count += 1
            } else {
                result.append((n, 1))
            }
        }
        return result
    }
}
