import CoreGraphics
import Foundation

enum StampImageXObject {
    /// RGB 8 bpc + Flate; the alpha channel goes to a separate /SMask unless `opaque` (then composited over white).
    static func objects(for image: CGImage, opaque: Bool) -> (image: PDFStream, smask: PDFStream?) {
        let width = max(image.width, 1), height = max(image.height, 1)
        var pixels = [UInt8](repeating: 0, count: width * height * 4)   // premultiplied RGBA, top row first
        if let space = CGColorSpace(name: CGColorSpace.sRGB) {
            pixels.withUnsafeMutableBytes { buffer in
                guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                              bytesPerRow: width * 4, space: space,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
                context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            }
        }

        var rgb = [UInt8](), alpha = [UInt8]()
        rgb.reserveCapacity(width * height * 3)
        if !opaque { alpha.reserveCapacity(width * height) }
        for i in 0..<(width * height) {
            let r = Int(pixels[i * 4]), g = Int(pixels[i * 4 + 1]), b = Int(pixels[i * 4 + 2]), a = Int(pixels[i * 4 + 3])
            if opaque {
                for c in [r, g, b] { rgb.append(UInt8(min(255, c + 255 - a))) }
            } else {
                for c in [r, g, b] { rgb.append(a == 0 ? 0 : UInt8(min(255, (c * 255 + a / 2) / a))) }
                alpha.append(UInt8(a))
            }
        }

        func stream(_ bytes: [UInt8], colorSpace: String) -> PDFStream {
            PDFStream(dict: PDFDict([
                ("Type", .name("XObject")), ("Subtype", .name("Image")),
                ("Width", .int(width)), ("Height", .int(height)),
                ("ColorSpace", .name(colorSpace)), ("BitsPerComponent", .int(8)),
                ("Filter", .name("FlateDecode")),
            ]), rawData: Flate.encode(Data(bytes)))
        }
        return (stream(rgb, colorSpace: "DeviceRGB"), opaque ? nil : stream(alpha, colorSpace: "DeviceGray"))
    }
}
