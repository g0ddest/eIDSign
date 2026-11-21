import CoreGraphics
import CoreImage
import Foundation

/// One `CIContext` for the module: creating one per render is expensive. `CIContext` is thread safe and `Sendable`,
/// so a plain global constant compiles cleanly under Swift 6.
let sharedCIContext = CIContext(options: [.useSoftwareRenderer: false])

enum QRDrawing {
    /// Quiet zone around the code, in modules (the QR specification asks for four; scanners cope with fewer).
    static let quietZoneModules: CGFloat = 2

    /// The code at one pixel per module, in `color` on white, or nil when the text is empty or exceeds the capacity.
    static func codeImage(text: String, color: StampColor) -> CGImage? {
        guard !text.isEmpty, let generator = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        generator.setValue(Data(text.utf8), forKey: "inputMessage")
        generator.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = generator.outputImage, output.extent.width >= 1, output.extent.width.isFinite,
            let tint = CIFilter(name: "CIFalseColor")
        else { return nil }
        tint.setValue(output, forKey: kCIInputImageKey)
        tint.setValue(CIColor(cgColor: color.cgColor), forKey: "inputColor0")
        tint.setValue(CIColor(red: 1, green: 1, blue: 1), forKey: "inputColor1")
        guard let tinted = tint.outputImage else { return nil }
        return sharedCIContext.createCGImage(
            tinted, from: output.extent, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
    }

    /// Draws a square code centred in `rect` on a white square, modules without smoothing.
    /// Expects an already flipped context (y down).
    static func draw(_ content: QRContent, text: String, in rect: CGRect, context: CGContext) {
        let side = min(rect.width, rect.height)
        guard side > 0, let code = codeImage(text: text, color: content.color) else { return }
        let square = CGRect(x: rect.midX - side / 2, y: rect.midY - side / 2, width: side, height: side)
        let modules = CGFloat(code.width)
        let margin = side * quietZoneModules / (modules + 2 * quietZoneModules)
        context.saveGState()
        defer { context.restoreGState() }
        context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        context.fill(square)
        context.interpolationQuality = .none
        context.translateBy(x: square.minX, y: square.maxY)
        context.scaleBy(x: 1, y: -1)
        context.draw(code, in: CGRect(x: margin, y: margin, width: side - 2 * margin, height: side - 2 * margin))
    }
}
