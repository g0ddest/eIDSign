import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

@testable import EIDSignStamp

enum StampTestEnv {
    /// 2026-11-20 10:00:00 UTC, which is 12:00 in Europe/Chisinau.
    static let d = Date(timeIntervalSince1970: 1_795_168_800)
    static let chisinau = TimeZone(identifier: "Europe/Chisinau")!

    static func tmpDir() -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("eidsign-stamp-tests-\(UUID().uuidString)", isDirectory: true)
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

    /// A small PNG (about 17 KB for 12000) that declares `side` x `side` pixels: a valid 1-bit grayscale image of
    /// zeros, so ImageIO reports its size, but the tests never decode it to a bitmap.
    static func hugeDeclaredPNG(side: UInt32) -> Data {
        func be(_ v: UInt32) -> [UInt8] { [UInt8(v >> 24), UInt8((v >> 16) & 255), UInt8((v >> 8) & 255), UInt8(v & 255)] }
        func crc(_ bytes: [UInt8]) -> UInt32 {
            var c: UInt32 = 0xFFFF_FFFF
            for b in bytes {
                c ^= UInt32(b)
                for _ in 0..<8 { c = (c & 1) != 0 ? (c >> 1) ^ 0xEDB8_8320 : c >> 1 }
            }
            return ~c
        }
        func chunk(_ type: String, _ body: [UInt8]) -> [UInt8] {
            let typed = Array(type.utf8) + body
            return be(UInt32(body.count)) + typed + be(crc(typed))
        }
        let ihdr = be(side) + be(side) + [1, 0, 0, 0, 0]  // 1-bit grayscale
        let raw = Data(count: (Int(side + 7) / 8 + 1) * Int(side))  // filter byte + zero row, per row
        // zlib stream: header, deflate, Adler-32. For all-zero data Adler-32 is a = 1, b = length mod 65521.
        let adler = (UInt32(raw.count % 65521) << 16) | 1
        let deflated = try! (raw as NSData).compressed(using: .zlib) as Data
        let idat = [0x78, 0x9C] + [UInt8](deflated) + be(adler)
        let signature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        return Data(signature + chunk("IHDR", ihdr) + chunk("IDAT", idat) + chunk("IEND", []))
    }

    /// A sparse regular file larger than the image and template caps.
    static func oversizedFile(at url: URL) throws {
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: UInt64(TemplateStore.maxImageBytes + 1024))
        try handle.close()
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

    /// One left-aligned text element `{name}` per frame, in layer order (the first frame is the bottom one).
    static func template(canvas: StampSize, frames: [StampRect], fontSize: Double = 12) -> StampTemplate {
        var t = template(name: "t", elements: frames.map { frame in
            StampElement(frame: frame, content: .text(TextContent(text: "{name}", fontSize: fontSize)))
        })
        t.canvas = canvas
        return t
    }

    /// The MoldSign emblem shipped with the module, decoded.
    static var moldSignEmblem: CGImage {
        let source = CGImageSourceCreateWithData(DefaultTemplates.moldSignEmblemPNG as CFData, nil)!
        return CGImageSourceCreateImageAtIndex(source, 0, nil)!
    }

    /// Ink bands: runs of rows that hold at least one pixel with alpha above zero, each with its leftmost inked column.
    /// Image coordinates, rows top to bottom.
    static func inkBands(_ image: CGImage) -> [(top: Int, bottom: Int, left: Int, right: Int)] {
        let bitmap = bitmap(image)
        var bands: [(top: Int, bottom: Int, left: Int, right: Int)] = []
        var current: (top: Int, bottom: Int, left: Int, right: Int)?
        for y in 0..<bitmap.height {
            var minX = Int.max, maxX = -1
            for x in 0..<bitmap.width where bitmap.bytes[(y * bitmap.width + x) * 4 + 3] > 0 {
                minX = min(minX, x); maxX = max(maxX, x)
            }
            if maxX >= 0 {
                if var band = current {
                    band.bottom = y; band.left = min(band.left, minX); band.right = max(band.right, maxX)
                    current = band
                } else {
                    current = (y, y, minX, maxX)
                }
            } else if let band = current {
                bands.append(band)
                current = nil
            }
        }
        if let band = current { bands.append(band) }
        return bands
    }

    // MARK: Pixel access. Image coordinates: (0, 0) is the top left pixel.

    /// The image redrawn as RGBA8, premultiplied, rows top to bottom.
    static func bitmap(_ image: CGImage) -> (bytes: [UInt8], width: Int, height: Int) {
        let width = image.width
        let height = image.height
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        bytes.withUnsafeMutableBytes { buffer in
            let context = CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        return (bytes, width, height)
    }

    static func pixel(_ image: CGImage, x: Int, y: Int) -> (r: UInt8, g: UInt8, b: UInt8, a: UInt8) {
        let bitmap = bitmap(image)
        let i = (y * bitmap.width + x) * 4
        return (bitmap.bytes[i], bitmap.bytes[i + 1], bitmap.bytes[i + 2], bitmap.bytes[i + 3])
    }

    static func alpha(_ image: CGImage, x: Int, y: Int) -> UInt8 { pixel(image, x: x, y: y).a }

    /// The bounding box of all pixels with alpha above zero, or nil for a fully transparent image.
    static func inkRect(_ image: CGImage) -> CGRect? {
        let bitmap = bitmap(image)
        var minX = Int.max, minY = Int.max, maxX = -1, maxY = -1
        for y in 0..<bitmap.height {
            for x in 0..<bitmap.width where bitmap.bytes[(y * bitmap.width + x) * 4 + 3] > 0 {
                minX = min(minX, x); maxX = max(maxX, x)
                minY = min(minY, y); maxY = max(maxY, y)
            }
        }
        guard maxX >= 0 else { return nil }
        return CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
    }
}

extension StampTemplate {
    /// The text content of the element at `index`, or nil when it is not text.
    func textContent(_ index: Int) -> TextContent? {
        guard elements.indices.contains(index), case .text(let content) = elements[index].content else { return nil }
        return content
    }
}
