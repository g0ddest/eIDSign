import CoreGraphics
import CoreImage
import Foundation

/// One `CIContext` for the module: creating one per render is expensive. `CIContext` is thread safe and `Sendable`,
/// so a plain global constant compiles cleanly under Swift 6.
let sharedCIContext = CIContext(options: [.useSoftwareRenderer: false])

enum QRDrawing {
    /// Quiet zone around the code, in modules, as ISO/IEC 18004 asks.
    static let quietZoneModules = 4

    /// The bare symbol from CIQRCodeGenerator (error correction M) at one unit per module, without the one-module
    /// margin the generator adds; nil when the text exceeds the capacity.
    static func symbol(text: String) -> CIImage? {
        guard let generator = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        generator.setValue(Data(text.utf8), forKey: "inputMessage")
        generator.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = generator.outputImage, output.extent.width > 2, output.extent.width.isFinite else { return nil }
        return output.cropped(to: output.extent.insetBy(dx: 1, dy: 1))
    }

    /// The symbol at one pixel per module, in `color` on white, or nil when the text is empty or exceeds the capacity.
    static func codeImage(text: String, color: StampColor) -> CGImage? {
        guard !text.isEmpty, let symbol = symbol(text: text), let tint = CIFilter(name: "CIFalseColor") else { return nil }
        tint.setValue(symbol, forKey: kCIInputImageKey)
        tint.setValue(CIColor(cgColor: color.cgColor), forKey: "inputColor0")
        tint.setValue(CIColor(red: 1, green: 1, blue: 1), forKey: "inputColor1")
        guard let tinted = tint.outputImage else { return nil }
        return sharedCIContext.createCGImage(
            tinted, from: symbol.extent, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
    }

    /// Draws a square code centred in `rect` on a white square, modules without smoothing. The module size is a whole
    /// number of output pixels and the code sits on the pixel grid; the quiet zone is at least four modules and
    /// takes the leftover, split evenly. Expects an already flipped context (y down) scaled without rotation.
    static func draw(_ content: QRContent, text: String, in rect: CGRect, context: CGContext) {
        let side = min(rect.width, rect.height)
        guard side > 0, let code = codeImage(text: text, color: content.color) else { return }
        let square = CGRect(x: rect.midX - side / 2, y: rect.midY - side / 2, width: side, height: side)
        context.saveGState()
        defer { context.restoreGState() }
        context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        context.fill(square)
        context.interpolationQuality = .none

        let total = CGFloat(code.width + 2 * quietZoneModules)
        let device = context.convertToDeviceSpace(square).standardized
        let modulePixels = (min(device.width, device.height) / total).rounded(.down)
        let codeRect: CGRect
        if modulePixels >= 1 {
            // Snap in device pixels, then map back to the canvas.
            let codePixels = modulePixels * CGFloat(code.width)
            let origin = CGPoint(
                x: (device.minX + (device.width - codePixels) / 2).rounded(),
                y: (device.minY + (device.height - codePixels) / 2).rounded())
            codeRect = context.convertToUserSpace(
                CGRect(origin: origin, size: CGSize(width: codePixels, height: codePixels))).standardized
        } else {
            // Less than a pixel per module: nothing to snap to, keep the proportions.
            let margin = side * CGFloat(quietZoneModules) / total
            codeRect = square.insetBy(dx: margin, dy: margin)
        }
        // CGContext.draw puts the image upright in a y-up space: flip back locally around the code.
        context.translateBy(x: codeRect.minX, y: codeRect.maxY)
        context.scaleBy(x: 1, y: -1)
        context.draw(code, in: CGRect(origin: .zero, size: codeRect.size))
    }
}
