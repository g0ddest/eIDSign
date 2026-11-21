import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

@testable import MDSignStamp

enum StampTestEnv {
    /// 2026-11-20 10:00:00 UTC, which is 12:00 in Europe/Chisinau.
    static let d = Date(timeIntervalSince1970: 1_795_168_800)
    static let chisinau = TimeZone(identifier: "Europe/Chisinau")!

    static func tmpDir() -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("mdsign-stamp-tests-\(UUID().uuidString)", isDirectory: true)
        try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// A small solid-colour image encoded as PNG or JPEG through CoreGraphics and ImageIO.
    static func imageData(png: Bool, side: Int = 8) -> Data {
        let space = CGColorSpaceCreateDeviceRGB()
        let context = CGContext(
            data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(red: 0.1, green: 0.3, blue: 0.7, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: side, height: side))
        let image = context.makeImage()!
        let out = NSMutableData()
        let type = png ? UTType.png : UTType.jpeg
        let destination = CGImageDestinationCreateWithData(out, type.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, image, nil)
        precondition(CGImageDestinationFinalize(destination))
        return out as Data
    }

    static func imageElement(_ fileName: String) -> StampElement {
        StampElement(
            id: UUID(), frame: StampRect(x: 0, y: 0, width: 0.5, height: 0.5), opacity: 1,
            content: .image(ImageContent(fileName: fileName, mode: .fit)))
    }

    static func template(name: String, elements: [StampElement] = []) -> StampTemplate {
        var t = DefaultTemplates.make(.en)
        t.name = name
        t.seedID = nil
        t.elements = elements
        return t
    }
}
