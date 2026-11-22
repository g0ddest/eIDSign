import CoreGraphics
import Foundation

public struct PDFPageInfo: Sendable, Equatable {
    public let index: Int
    public let ref: ObjRef
    public let mediaBox: CGRect
    public let cropBox: CGRect
    /// One of 0, 90, 180, 270.
    public let rotate: Int
}

public final class PDFDocumentModel: @unchecked Sendable {   // immutable after init
    public let file: PDFFile
    public let catalogRef: ObjRef
    public let pages: [PDFPageInfo]
    public let isPDFA1: Bool
    /// `/Perms /DocMDP` → `/Reference` → `/TransformParams /P`; nil when the document has no DocMDP signature.
    public let docMDPPermission: Int?
    /// Fully qualified names of terminal `/FT /Sig` fields.
    public let signatureFieldNames: [String]
    /// Signature fields whose `/V` resolves to a dictionary.
    public let signedFieldCount: Int
    /// Parallel to `signatureFieldNames`: the resolved `/V` dictionary of each field, nil when unsigned.
    let signatureValues: [PDFDict?]
    /// Parallel to `signatureFieldNames`: the field's widget (the field itself when merged, else its first widget kid)
    /// and the object holding it when indirect; nil when the field has no widget.
    let signatureWidgets: [(ref: ObjRef?, widget: PDFDict)?]

    private let allFieldNames: Set<String>
    /// Per page (same order as `pages`): the object holding the page's /Annots array when it is indirect.
    let annotsArrayRefs: [ObjRef?]

    static let maxDepth = 64
    static let defaultMediaBox = CGRect(x: 0, y: 0, width: 612, height: 792)

    public convenience init(data: Data) throws {
        try self.init(file: PDFFile(data: data))
    }

    public init(file: PDFFile) throws {
        guard let rootRef = file.trailer["Root"]?.refValue else { throw PDFError.malformed("/Root is not a reference") }
        let reader = Reader(file: file)
        guard let catalog = reader.dict(.ref(rootRef)) else { throw PDFError.malformed("/Root is not a dictionary") }
        guard let pagesRef = catalog["Pages"]?.refValue else { throw PDFError.malformed("missing /Pages") }

        var tree = PageTreeWalker(reader: reader, pageLimit: file.objectRefs.count)
        tree.visit(pagesRef, inherited: .init(), depth: 0)
        guard !tree.pages.isEmpty else { throw PDFError.malformed("no pages") }

        var fields = FieldWalker(reader: reader, limit: file.objectRefs.count)
        if let fieldArray = reader.dict(catalog["AcroForm"])?["Fields"] {
            for (ref, node) in fields.claim(reader.array(fieldArray) ?? []) {
                fields.visit(node, ref: ref, parentName: nil, inheritedType: nil, depth: 0)
            }
        }

        self.file = file
        self.catalogRef = rootRef
        self.pages = tree.pages
        self.annotsArrayRefs = tree.annotsArrayRefs
        self.isPDFA1 = Self.detectPDFA1(catalog: catalog, reader: reader)
        self.docMDPPermission = Self.docMDP(catalog: catalog, reader: reader)
        self.signatureFieldNames = fields.signatureNames
        self.signedFieldCount = fields.signedCount
        self.signatureValues = fields.signatureValues
        self.signatureWidgets = fields.signatureWidgets
        self.allFieldNames = fields.allNames
    }

    /// First "SignatureN" (N = 1, 2, …) that is not the fully qualified name of any existing field.
    public func uniqueSignatureFieldName() -> String {
        var n = 1
        while allFieldNames.contains("Signature\(n)") { n += 1 }
        return "Signature\(n)"
    }

    /// The indirect /Annots arrays of all pages except `pageIndex`. Signing that page must not modify them: every page
    /// listing such an array would show the new widget (a shared /Annots array, or one reused as /AcroForm /Fields).
    func annotsArrays(otherThan pageIndex: Int) -> Set<ObjRef> {
        var refs = Set<ObjRef>()
        for (index, ref) in annotsArrayRefs.enumerated() where index != pageIndex {
            if let ref { refs.insert(ref) }
        }
        return refs
    }

    // MARK: - Flags

    private static func detectPDFA1(catalog: PDFDict, reader: Reader) -> Bool {
        guard case .stream(let s) = reader.resolve(catalog["Metadata"]), let xmp = try? s.decodedData() else { return false }
        return hasPDFA1Part(xmp.prefix(maxXMPBytes))
    }

    private static let maxXMPBytes = 1 << 20
    private static let xmpWindow = 256

    /// Linear scan for `pdfaid:part` with value 1: attribute form (either quote) or element form
    /// (optional attributes such as xmlns:pdfaid). Each hit inspects at most `xmpWindow` bytes.
    static func hasPDFA1Part(_ xmp: some Collection<UInt8>) -> Bool {
        let bytes = [UInt8](xmp)
        let needle = Array("pdfaid:part".utf8)
        guard bytes.count >= needle.count else { return false }
        func isSpace(_ b: UInt8) -> Bool { b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0D }
        var i = 0
        while i <= bytes.count - needle.count {
            guard bytes[i] == needle[0], bytes[i..<(i + needle.count)].elementsEqual(needle) else { i += 1; continue }
            defer { i += needle.count }
            let end = min(bytes.count, i + needle.count + xmpWindow)
            var j = i + needle.count
            func skipSpaces() { while j < end, isSpace(bytes[j]) { j += 1 } }
            func take(_ b: UInt8) -> Bool { if j < end, bytes[j] == b { j += 1; return true }; return false }
            if j < end, bytes[j] == UInt8(ascii: "=") || isSpace(bytes[j]) {
                // Attribute form.
                skipSpaces()
                if take(UInt8(ascii: "=")) {
                    skipSpaces()
                    if j < end, bytes[j] == 0x22 || bytes[j] == 0x27 {
                        let quote = bytes[j]
                        j += 1
                        if take(UInt8(ascii: "1")), take(quote) { return true }
                    }
                }
            }
            // Element form: `<pdfaid:part` + (ws attrs)? + `>` 1 `</pdfaid:part`.
            guard i > 0, bytes[i - 1] == UInt8(ascii: "<") else { continue }
            j = i + needle.count
            if j < end, isSpace(bytes[j]) {
                while j < end, bytes[j] != UInt8(ascii: ">") { j += 1 }
            }
            guard take(UInt8(ascii: ">")) else { continue }
            skipSpaces()
            guard take(UInt8(ascii: "1")) else { continue }
            skipSpaces()
            if take(UInt8(ascii: "<")), take(UInt8(ascii: "/")) {
                let close = Array("pdfaid:part".utf8)
                if j + close.count <= bytes.count, bytes[j..<(j + close.count)].elementsEqual(close) { return true }
            }
        }
        return false
    }

    private static func docMDP(catalog: PDFDict, reader: Reader) -> Int? {
        guard let sig = reader.dict(reader.dict(catalog["Perms"])?["DocMDP"]) else { return nil }
        let references = (reader.array(sig["Reference"]) ?? []).compactMap { reader.dict($0) }
        let docMDP = references.first { reader.resolve($0["TransformMethod"]).nameValue == "DocMDP" } ?? references.first
        guard let p = reader.dict(docMDP?["TransformParams"])?["P"].flatMap({ reader.wholeNumber($0) }),
              (1...3).contains(p) else { return 2 }
        return p
    }
}

// MARK: - Object access

/// Total, non-throwing views over a `PDFFile`: unresolvable objects read as `.null`.
struct Reader {
    let file: PDFFile

    func resolve(_ obj: PDFObject?) -> PDFObject {
        guard let obj else { return .null }
        return (try? file.resolve(obj)) ?? .null
    }
    func dict(_ obj: PDFObject?) -> PDFDict? { resolve(obj).dictValue }
    func array(_ obj: PDFObject?) -> [PDFObject]? { resolve(obj).arrayValue }

    /// The object holding the value `obj` refers to (last reference of a chain); nil for direct and dangling values.
    func holder(_ obj: PDFObject?) -> ObjRef? {
        (try? PDFContainerUpdate.locate(file, obj))?.ref
    }

    /// An integer, or a real with a whole-number value (writers emit `90.0` or `1.0` too); nil otherwise.
    func wholeNumber(_ obj: PDFObject?) -> Int? {
        switch resolve(obj) {
        case .int(let i): i
        case .real(let r) where r.isFinite && r == r.rounded() && abs(r) <= 1e15: Int(r)
        default: nil
        }
    }

    func number(_ obj: PDFObject) -> Double? {
        switch resolve(obj) {
        case .int(let i): Double(i)
        case .real(let r) where r.isFinite: r
        default: nil
        }
    }

    /// A rectangle from four numbers, normalized; nil if malformed or empty.
    func rect(_ obj: PDFObject?) -> CGRect? {
        guard let a = array(obj), a.count == 4 else { return nil }
        let n = a.compactMap(number)
        guard n.count == 4 else { return nil }
        let r = CGRect(x: min(n[0], n[2]), y: min(n[1], n[3]), width: abs(n[2] - n[0]), height: abs(n[3] - n[1]))
        return r.width > 0 && r.height > 0 && r.width.isFinite && r.height.isFinite ? r : nil
    }
}

// MARK: - Page tree

private struct InheritedPageAttributes {
    var mediaBox: CGRect?
    var cropBox: CGRect?
    var rotate: Int?
}

private struct PageTreeWalker {
    let reader: Reader
    let pageLimit: Int
    var pages: [PDFPageInfo] = []
    /// Parallel to `pages`: where each page's /Annots array lives, when indirect.
    var annotsArrayRefs: [ObjRef?] = []
    private var visited: Set<ObjRef> = []

    init(reader: Reader, pageLimit: Int) {
        self.reader = reader
        self.pageLimit = pageLimit
    }

    mutating func visit(_ ref: ObjRef, inherited: InheritedPageAttributes, depth: Int) {
        guard depth <= PDFDocumentModel.maxDepth, pages.count < pageLimit, visited.insert(ref).inserted,
              let node = reader.dict(.ref(ref)) else { return }
        var attrs = inherited
        if let box = reader.rect(node["MediaBox"]) { attrs.mediaBox = box }
        if let box = reader.rect(node["CropBox"]) { attrs.cropBox = box }
        if let r = reader.wholeNumber(node["Rotate"]) {
            let normalized = ((r % 360) + 360) % 360
            attrs.rotate = normalized % 90 == 0 ? normalized : 0
        }

        let kids = reader.array(node["Kids"])
        if kids != nil || reader.resolve(node["Type"]).nameValue == "Pages" {
            for kid in kids ?? [] {
                if let kidRef = kid.refValue { visit(kidRef, inherited: attrs, depth: depth + 1) }
            }
            return
        }
        let media = attrs.mediaBox ?? PDFDocumentModel.defaultMediaBox
        var crop = (attrs.cropBox ?? media).intersection(media)
        if crop.isNull || crop.width <= 0 || crop.height <= 0 { crop = media }
        pages.append(PDFPageInfo(index: pages.count, ref: ref, mediaBox: media, cropBox: crop, rotate: attrs.rotate ?? 0))
        annotsArrayRefs.append(reader.holder(node["Annots"]))
    }
}

// MARK: - AcroForm fields

private struct FieldWalker {
    let reader: Reader
    let limit: Int
    var signatureNames: [String] = []
    var signedCount = 0
    var signatureValues: [PDFDict?] = []
    var signatureWidgets: [(ref: ObjRef?, widget: PDFDict)?] = []
    var allNames: Set<String> = []
    private var visited: Set<ObjRef> = []
    private var count = 0

    init(reader: Reader, limit: Int) {
        self.reader = reader
        self.limit = limit
    }

    /// Resolves each entry once, dropping duplicates, already-visited refs and non-dictionaries
    /// before any parsing of repeated entries; claimed refs are marked visited.
    mutating func claim(_ entries: [PDFObject]) -> [(ref: ObjRef?, node: PDFDict)] {
        var result: [(ref: ObjRef?, node: PDFDict)] = []
        for entry in entries {
            if count + result.count >= limit { break }
            if let ref = entry.refValue, !visited.insert(ref).inserted { continue }
            if let node = reader.dict(entry) { result.append((entry.refValue, node)) }
        }
        return result
    }

    mutating func visit(_ node: PDFDict, ref: ObjRef?, parentName: String?, inheritedType: String?, depth: Int) {
        guard depth <= PDFDocumentModel.maxDepth, count < limit else { return }
        count += 1

        let type = reader.resolve(node["FT"]).nameValue ?? inheritedType
        let kids = claim(reader.array(node["Kids"]) ?? [])
        var name = parentName
        var hasPartialName = false
        if let t = reader.resolve(node["T"]).stringBytes {
            let partial = PDFTextString.decode(t)
            name = parentName.map { "\($0).\(partial)" } ?? partial
            hasPartialName = true
        }

        if hasPartialName, let name {
            allNames.insert(name)
            if type == "Sig", !kids.contains(where: { $0.node["T"] != nil }) {
                signatureNames.append(name)
                let value = reader.dict(node["V"])
                signatureValues.append(value)
                if value != nil { signedCount += 1 }
                signatureWidgets.append(Self.isWidget(node, reader) ? (ref, node)
                                        : kids.first { Self.isWidget($0.node, reader) }.map { ($0.ref, $0.node) })
            }
        }
        for kid in kids { visit(kid.node, ref: kid.ref, parentName: name, inheritedType: type, depth: depth + 1) }
    }

    /// A widget annotation: `/Subtype /Widget`, or (writers omit it) a `/Rect` on the field.
    private static func isWidget(_ node: PDFDict, _ reader: Reader) -> Bool {
        reader.resolve(node["Subtype"]).nameValue == "Widget" || node["Rect"] != nil
    }
}

// MARK: - Text strings

enum PDFTextString {
    /// PDF text string: UTF-16BE (BOM FE FF), UTF-8 (BOM EF BB BF) or PDFDocEncoding.
    static func decode(_ bytes: Data) -> String {
        let b = [UInt8](bytes)
        if b.count >= 2, b[0] == 0xFE, b[1] == 0xFF {
            var units: [UInt16] = []
            var i = 2
            while i + 1 < b.count {
                units.append(UInt16(b[i]) << 8 | UInt16(b[i + 1]))
                i += 2
            }
            return String(decoding: units, as: UTF16.self)
        }
        if b.count >= 3, b[0] == 0xEF, b[1] == 0xBB, b[2] == 0xBF {
            return String(decoding: b[3...], as: UTF8.self)
        }
        var scalars = String.UnicodeScalarView()
        for byte in b { scalars.append(pdfDocScalar(byte)) }
        return String(scalars)
    }

    /// PDFDocEncoding differs from Latin-1 only in 0x18–0x1F and 0x80–0xA0.
    private static let highTable: [UInt32] = [
        0x2022, 0x2020, 0x2021, 0x2026, 0x2014, 0x2013, 0x0192, 0x2044, 0x2039, 0x203A, 0x2212, 0x2030, 0x201E, 0x201C, 0x201D, 0x2018,
        0x2019, 0x201A, 0x2122, 0xFB01, 0xFB02, 0x0141, 0x0152, 0x0160, 0x0178, 0x017D, 0x0131, 0x0142, 0x0153, 0x0161, 0x017E, 0xFFFD,
        0x20AC,
    ]
    private static let lowTable: [UInt32] = [0x02D8, 0x02C7, 0x02C6, 0x02D9, 0x02DD, 0x02DB, 0x02DA, 0x02DC]   // 0x18...0x1F

    private static func pdfDocScalar(_ byte: UInt8) -> Unicode.Scalar {
        let value: UInt32
        switch byte {
        case 0x18...0x1F: value = lowTable[Int(byte) - 0x18]
        case 0x80...0xA0: value = highTable[Int(byte) - 0x80]
        default: value = UInt32(byte)
        }
        return Unicode.Scalar(value) ?? "\u{FFFD}"
    }
}
