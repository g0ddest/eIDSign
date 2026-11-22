import CoreGraphics
import Foundation
import Testing
@testable import EIDSignCore

@Suite struct StampImageXObjectTests {
    /// 2x1 image, straight alpha: (255,0,0,128), (0,0,255,255).
    private func twoPixelImage() throws -> CGImage {
        var bytes: [UInt8] = [255, 0, 0, 128, 0, 0, 255, 255]
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let provider = try #require(CGDataProvider(data: Data(bytes) as CFData))
        bytes = []
        return try #require(CGImage(width: 2, height: 1, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 8, space: space,
                                    bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue), provider: provider,
                                    decode: nil, shouldInterpolate: false, intent: .defaultIntent))
    }

    private func close(_ a: [UInt8], _ b: [UInt8]) -> Bool {
        a.count == b.count && zip(a, b).allSatisfy { abs(Int($0) - Int($1)) <= 1 }
    }

    @Test func imageUnpremultiplied() throws {
        let (image, smask) = StampImageXObject.objects(for: try twoPixelImage(), opaque: false)
        #expect(image.dict["BitsPerComponent"] == .int(8))
        #expect(image.dict["ColorSpace"] == .name("DeviceRGB"))
        #expect(image.dict["Width"] == .int(2)); #expect(image.dict["Height"] == .int(1))
        #expect(close([UInt8](try image.decodedData()), [255, 0, 0, 0, 0, 255]))
        let mask = try #require(smask)
        #expect(mask.dict["BitsPerComponent"] == .int(8))
        #expect(mask.dict["ColorSpace"] == .name("DeviceGray"))
        #expect(close([UInt8](try mask.decodedData()), [128, 255]))
    }

    @Test func opaqueCompositesOnWhite() throws {
        let (image, smask) = StampImageXObject.objects(for: try twoPixelImage(), opaque: true)
        #expect(smask == nil)
        #expect(close([UInt8](try image.decodedData()), [255, 127, 127, 0, 0, 255]))
    }
}
