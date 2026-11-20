import CoreGraphics
import CryptoKit
import Foundation

public struct PreparedSignature: Sendable {
    public let data: Data
    /// `[0, a, b, c]`: everything except the `<…>` of /Contents.
    public let byteRange: [Int]
    /// Hex digits of /Contents (without the angle brackets).
    public let contentsHexRange: Range<Int>

    public var reservedBytes: Int { contentsHexRange.count / 2 }

    init(data: Data, byteRange: [Int], contentsHexRange: Range<Int>) {
        self.data = data
        self.byteRange = byteRange
        self.contentsHexRange = contentsHexRange
    }

    /// SHA-256 over the bytes covered by `byteRange`.
    public func signedBytesDigest() -> Data {
        var hasher = SHA256()
        let base = data.startIndex
        hasher.update(data: data[(base + byteRange[0])..<(base + byteRange[0] + byteRange[1])])
        hasher.update(data: data[(base + byteRange[2])..<(base + byteRange[2] + byteRange[3])])
        return Data(hasher.finalize())
    }

    /// Writes the CMS as hex into the reserved /Contents (the rest stays zero); the length does not change.
    public func embedding(cms: Data) throws -> Data {
        guard cms.count <= reservedBytes else {
            throw PDFError.contentsOverflow(needed: cms.count, available: reservedBytes)
        }
        var out = data
        let digits = Array("0123456789ABCDEF".utf8)
        var i = out.startIndex + contentsHexRange.lowerBound
        for b in cms {
            out[i] = digits[Int(b >> 4)]
            out[i + 1] = digits[Int(b & 15)]
            i += 2
        }
        return out
    }
}

public enum SignaturePreparer {
    public static let defaultReservedBytes = 32_768

    private static let byteRangePlaceholder = 9_999_999_999   // 10 digits: fixed width

    public static func prepare(document: PDFDocumentModel, spec: SignatureFieldSpec,
                               reservedBytes: Int = defaultReservedBytes) throws -> PreparedSignature {
        if document.docMDPPermission == 1 { throw PDFError.certifiedNoChangesAllowed }
        guard document.pages.indices.contains(spec.pageIndex) else { throw PDFError.pageOutOfRange(spec.pageIndex) }
        if spec.rect != nil, spec.appearance == nil { throw PDFError.malformed("visible signature without appearance") }

        let file = document.file
        let page = document.pages[spec.pageIndex]
        var update = IncrementalUpdate(file: file)

        let sigRef = update.allocate()
        let widgetRef = update.allocate()

        // Signature value dictionary; /ByteRange and /Contents come first so the first textual hit is the real one.
        var sig = PDFDict()
        sig["Type"] = .name("Sig")
        sig["Filter"] = .name("Adobe.PPKLite")
        sig["SubFilter"] = .name("ETSI.CAdES.detached")
        sig["ByteRange"] = .array([.int(0)] + Array(repeating: .int(byteRangePlaceholder), count: 3))
        sig["Contents"] = .hexString(Data(count: reservedBytes))
        sig["M"] = .string(Data(PDFDate.string(spec.signingDate).utf8))
        sig["Name"] = .text(spec.signerName)
        if let reason = spec.reason { sig["Reason"] = .text(reason) }
        if let location = spec.location { sig["Location"] = .text(location) }
        update.set(sigRef, .dict(sig))

        // Widget / field.
        var widget = PDFDict()
        widget["Type"] = .name("Annot")
        widget["Subtype"] = .name("Widget")
        widget["FT"] = .name("Sig")
        widget["T"] = .text(spec.fieldName ?? document.uniqueSignatureFieldName())
        widget["V"] = .ref(sigRef)
        widget["F"] = .int(132)
        widget["P"] = .ref(page.ref)
        if let rect = spec.rect, let appearance = spec.appearance {
            widget["Rect"] = .array([rect.minX, rect.minY, rect.maxX, rect.maxY].map(PDFObject.real))
            let opaque = appearance.opaque || document.isPDFA1
            let apRef = addAppearance(&update, image: appearance.image, opaque: opaque, rect: rect, rotate: page.rotate,
                                       iccColorSpace: document.isPDFA1)
            widget["AP"] = .dict(PDFDict([("N", .ref(apRef))]))
        } else {
            widget["Rect"] = .array([.int(0), .int(0), .int(0), .int(0)])
        }
        update.set(widgetRef, .dict(widget))

        // Page /Annots.
        guard var pageDict = try file.object(page.ref).dictValue else { throw PDFError.malformed("page is not a dictionary") }
        pageDict["Annots"] = try appended(&update, file: file, entry: pageDict["Annots"], item: .ref(widgetRef))
        update.set(page.ref, .dict(pageDict))

        // Catalog: AcroForm, Extensions.
        guard var catalog = try file.object(document.catalogRef).dictValue else { throw PDFError.malformed("catalog") }
        catalog["AcroForm"] = try updatedDict(&update, file: file, entry: catalog["AcroForm"]) { update, acro in
            var acro = acro
            acro["Fields"] = try appended(&update, file: file, entry: acro["Fields"], item: .ref(widgetRef))
            acro["SigFlags"] = .int(3)
            return acro
        }
        catalog["Extensions"] = try updatedDict(&update, file: file, entry: catalog["Extensions"]) { _, ext in
            var ext = ext
            let existing = try file.resolve(ext["ESIC"] ?? .null).dictValue
            let level = try file.resolve(existing?["ExtensionLevel"] ?? .null).intValue ?? 0
            var esic = existing ?? PDFDict()
            esic["BaseVersion"] = .name("1.7")
            esic["ExtensionLevel"] = .int(max(level, 2))
            ext["ESIC"] = .dict(esic)
            return ext
        }
        update.set(document.catalogRef, .dict(catalog))

        return try finish(update: update, sigRef: sigRef, reservedBytes: reservedBytes)
    }

    // MARK: - Placeholder patching

    private static func finish(update: IncrementalUpdate, sigRef: ObjRef, reservedBytes: Int) throws -> PreparedSignature {
        let written = update.write()
        var data = Data()
        data.append(written.data)            // rebase to startIndex 0
        guard let start = written.offsets[sigRef] else { throw PDFError.malformed("signature object missing") }

        func find(_ needle: String, from: Int, to: Int) -> Int? {
            data.range(of: Data(needle.utf8), options: [], in: from..<to)?.lowerBound
        }
        // Both placeholders are looked up only inside the signature object itself (up to its first `endobj`).
        guard let sigEnd = find("endobj", from: start, to: data.count),
              let rangeKey = find("/ByteRange [", from: start, to: sigEnd),
              let contentsKey = find("/Contents <", from: rangeKey, to: sigEnd) else {
            throw PDFError.malformed("signature placeholders not found")
        }
        let hexStart = contentsKey + "/Contents <".utf8.count
        let hexEnd = hexStart + reservedBytes * 2
        guard hexEnd < sigEnd, data[hexEnd] == UInt8(ascii: ">") else {
            throw PDFError.malformed("signature placeholder layout")
        }

        let byteRange = [0, hexStart - 1, hexEnd + 1, data.count - (hexEnd + 1)]
        let arrayStart = rangeKey + "/ByteRange [".utf8.count
        guard let arrayEnd = find("]", from: arrayStart, to: contentsKey) else { throw PDFError.malformed("ByteRange") }
        var text = byteRange.map(String.init).joined(separator: " ")
        let width = arrayEnd - arrayStart
        guard text.utf8.count <= width else { throw PDFError.malformed("ByteRange does not fit") }
        text += String(repeating: " ", count: width - text.utf8.count)
        data.replaceSubrange(arrayStart..<arrayEnd, with: Data(text.utf8))
        return PreparedSignature(data: data, byteRange: byteRange, contentsHexRange: hexStart..<hexEnd)
    }

    // MARK: - Container updates

    /// Follows references from `entry` to the object that actually holds the value; returns its ref (if any) and value.
    private static func locate(_ file: PDFFile, _ entry: PDFObject?) throws -> (ref: ObjRef?, value: PDFObject) {
        var ref: ObjRef?
        var current = entry ?? .null
        var hops = 0
        while case .ref(let r) = current {
            hops += 1
            guard hops <= 32 else { throw PDFError.malformed("reference chain too long") }
            ref = r
            current = try file.object(r)
        }
        // A dangling / free / wrong-generation reference reads as null: never write over that object number.
        if case .null = current { return (nil, .null) }
        return (ref, current)
    }

    /// An array with `item` appended, replaced where it lives (indirect arrays stay indirect).
    private static func appended(_ update: inout IncrementalUpdate, file: PDFFile, entry: PDFObject?, item: PDFObject) throws -> PDFObject {
        let (ref, value) = try locate(file, entry)
        let array = (value.arrayValue ?? []) + [item]
        if let ref { update.set(ref, .array(array)); return entry ?? .ref(ref) }
        return .array(array)
    }

    private static func updatedDict(_ update: inout IncrementalUpdate, file: PDFFile, entry: PDFObject?,
                                    _ transform: (inout IncrementalUpdate, PDFDict) throws -> PDFDict) throws -> PDFObject {
        let (ref, value) = try locate(file, entry)
        let dict = try transform(&update, value.dictValue ?? PDFDict())
        if let ref { update.set(ref, .dict(dict)); return entry ?? .ref(ref) }
        return .dict(dict)
    }

    // MARK: - Appearance

    /// Form XObject whose /Matrix keeps the stamp upright on a page displayed with /Rotate.
    private static func addAppearance(_ update: inout IncrementalUpdate, image: CGImage, opaque: Bool,
                                      rect: CGRect, rotate: Int, iccColorSpace: Bool) -> ObjRef {
        var (imageStream, smask) = StampImageXObject.objects(for: image, opaque: opaque)
        if iccColorSpace, let profile = CGColorSpace(name: CGColorSpace.sRGB)?.copyICCData() as Data? {
            let iccRef = update.allocate()
            update.set(iccRef, .stream(PDFStream(dict: PDFDict([("N", .int(3)), ("Filter", .name("FlateDecode"))]),
                                                 rawData: Flate.encode(profile))))
            imageStream.dict["ColorSpace"] = .array([.name("ICCBased"), .ref(iccRef)])
        }
        if let smask {
            let maskRef = update.allocate()
            update.set(maskRef, .stream(smask))
            imageStream.dict["SMask"] = .ref(maskRef)
        }
        let imageRef = update.allocate()
        update.set(imageRef, .stream(imageStream))

        let w = rect.width, h = rect.height
        let (dw, dh) = rotate % 180 == 0 ? (w, h) : (h, w)   // displayed size
        var dict = PDFDict()
        dict["Type"] = .name("XObject")
        dict["Subtype"] = .name("Form")
        dict["BBox"] = .array([.int(0), .int(0), .real(dw), .real(dh)])
        let matrix: [Double]?
        switch rotate {
        case 90: matrix = [0, 1, -1, 0, w, 0]
        case 180: matrix = [-1, 0, 0, -1, w, h]
        case 270: matrix = [0, -1, 1, 0, 0, h]
        default: matrix = nil
        }
        if let matrix { dict["Matrix"] = .array(matrix.map(PDFObject.real)) }
        dict["Resources"] = .dict(PDFDict([("XObject", .dict(PDFDict([("Im1", .ref(imageRef))])))]))
        let content = "q \(PDFSerializer.formatReal(dw)) 0 0 \(PDFSerializer.formatReal(dh)) 0 0 cm /Im1 Do Q"
        let ref = update.allocate()
        update.set(ref, .stream(PDFStream(dict: dict, rawData: Data(content.utf8))))
        return ref
    }
}
