import CoreGraphics
import Foundation
import Testing
@testable import EIDSignCore

/// Helpers that re-read produced PDF bytes through the engine.
enum TestPDF {
    static func file(_ data: Data) throws -> PDFFile { try PDFFile(data: data) }

    static func catalog(_ data: Data) throws -> PDFDict {
        let f = try file(data)
        return try #require(try f.resolve(f.trailer["Root"] ?? .null).dictValue)
    }

    static func resolve(_ data: Data, _ obj: PDFObject) throws -> PDFObject {
        try file(data).resolve(obj)
    }

    /// First signature widget in the /Annots of the page (the last one that is a /Sig field).
    static func widget(_ data: Data, page: Int) throws -> PDFDict {
        let f = try file(data)
        let model = try PDFDocumentModel(file: f)
        let pageDict = try #require(try f.object(model.pages[page].ref).dictValue)
        let annots = try #require(try f.resolve(pageDict["Annots"] ?? .null).arrayValue)
        let widgets = try annots.compactMap { try f.resolve($0).dictValue }
            .filter { try f.resolve($0["FT"] ?? .null).nameValue == "Sig" && $0["V"] != nil }
        return try #require(widgets.last)
    }

    static func sigDict(_ data: Data) throws -> PDFDict {
        let f = try file(data)
        let model = try PDFDocumentModel(file: f)
        var found: PDFDict?
        for page in model.pages {
            guard let d = try f.object(page.ref).dictValue,
                  let annots = try f.resolve(d["Annots"] ?? .null).arrayValue else { continue }
            for a in annots {
                if let w = try f.resolve(a).dictValue, let v = try f.resolve(w["V"] ?? .null).dictValue,
                   try f.resolve(v["Type"] ?? .null).nameValue == "Sig" { found = v }
            }
        }
        return try #require(found)
    }

    /// Streams under `dict[key]`: the stream itself, an array of streams, or a dictionary whose values are streams.
    static func streams(_ data: Data, _ dict: PDFDict, _ key: String) throws -> [PDFStream] {
        let f = try file(data)
        func stream(_ o: PDFObject) throws -> PDFStream? {
            if case .stream(let s) = try f.resolve(o) { return s }
            return nil
        }
        let value = try f.resolve(dict[key] ?? .null)
        switch value {
        case .stream(let s): return [s]
        case .array(let a): return try a.compactMap(stream)
        case .dict(let d): return try d.keys.compactMap { try stream(d[$0] ?? .null) }
        default: return []
        }
    }

    static func esicLevel(_ data: Data) throws -> Int? {
        let f = try file(data)
        let catalog = try catalog(data)
        let ext = try f.resolve(catalog["Extensions"] ?? .null).dictValue
        let esic = try f.resolve(ext?["ESIC"] ?? .null).dictValue
        return try f.resolve(esic?["ExtensionLevel"] ?? .null).intValue
    }

    /// Image with a red top half and a blue bottom half (opaque).
    static func redBlueImage(width: Int = 40, height: Int = 40) -> CGImage {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(red: 0, green: 0, blue: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height / 2))      // bottom (y up)
        ctx.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        ctx.fill(CGRect(x: 0, y: height / 2, width: width, height: height / 2))
        return ctx.makeImage()!
    }
}

extension SignatureFieldSpec {
    static func fixture(page: Int = 0, rect: CGRect? = nil, image: CGImage? = nil) -> SignatureFieldSpec {
        let appearance = rect == nil ? nil : StampAppearance(image: image ?? TestPDF.redBlueImage())
        return SignatureFieldSpec(pageIndex: page, rect: rect, appearance: appearance, signerName: "Ion Popescu",
                                  reason: "Sunt de acord", location: "Chisinau",
                                  signingDate: Date(timeIntervalSince1970: 1_800_000_000))
    }
}
