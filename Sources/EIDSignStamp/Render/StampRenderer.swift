import CoreGraphics
import Foundation

/// Draws a template into a bitmap. The one renderer behind the page overlay, the gallery thumbnails and the image
/// embedded into the signed PDF, so what you see is what goes into the file.
public enum StampRenderer {
    /// Largest side in pixels the renderer will allocate, whatever the caller asks for.
    private static let hardSideLimit: CGFloat = 16384

    /// Template -> image of `pixelSize` (whole pixels). `opaque`: white background and no alpha channel (PDF/A-1);
    /// otherwise a transparent background, sRGB, premultiplied. Elements are drawn in layer order, each clipped to its
    /// own frame and to the canvas; an element that cannot be drawn is skipped.
    public static func render(
        _ template: StampTemplate, images: [String: CGImage], data: StampData, pixelSize: CGSize, opaque: Bool
    ) -> CGImage {
        let width = pixels(pixelSize.width)
        let height = pixels(pixelSize.height)
        let info =
            opaque ? CGImageAlphaInfo.noneSkipLast.rawValue : CGImageAlphaInfo.premultipliedLast.rawValue
        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let context =
            CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                bitmapInfo: info)
            ?? CGContext(
                data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: info)!
        let actualWidth = CGFloat(context.width)
        let actualHeight = CGFloat(context.height)
        if opaque {
            context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: actualWidth, height: actualHeight))
        }

        let canvas = template.canvas
        if canvas.width > 0, canvas.height > 0, canvas.width.isFinite, canvas.height.isFinite {
            let scale = actualWidth / CGFloat(canvas.width)
            // Work in canvas points with the origin at the top left and y down, like the template.
            context.translateBy(x: 0, y: actualHeight)
            context.scaleBy(x: scale, y: -scale)
            context.interpolationQuality = .high
            context.setAllowsAntialiasing(true)
            let canvasRect = CGRect(x: 0, y: 0, width: canvas.width, height: canvas.height)
            for element in template.elements {
                draw(element, canvas: canvasRect, images: images, data: data, context: context)
            }
        }
        return context.makeImage()!
    }

    /// ceil(size / 72 * dpi); a longer side above `maxSide` scales both sides down proportionally.
    public static func pixelSize(forPoints size: CGSize, dpi: CGFloat = 300, maxSide: CGFloat = 8192) -> CGSize {
        func safe(_ value: CGFloat) -> CGFloat { value.isFinite ? max(value, 0) : 0 }
        var width = (safe(size.width) / 72 * dpi).rounded(.up)
        var height = (safe(size.height) / 72 * dpi).rounded(.up)
        let longest = max(width, height)
        if maxSide >= 1, longest > maxSide {
            let factor = maxSide / longest
            width = (width * factor).rounded(.up)
            height = (height * factor).rounded(.up)
        }
        return CGSize(width: max(width, 1), height: max(height, 1))
    }

    /// For `fitToFrame` text: the largest size not above `content.fontSize` (0.25 pt steps, not below 4 pt) at which
    /// the whole text fits the frame. This is the size drawn for text without `lineHeight` only; with `lineHeight`
    /// each line is fitted to the frame width on its own and this value says nothing about what is drawn.
    public static func fittedFontSize(for content: TextContent, text: String, frameSize: CGSize) -> CGFloat {
        TextDrawing.fittedFontSize(for: content, text: text, frameSize: frameSize)
    }

    /// Whether `text` fits a QR code: CIQRCodeGenerator (error correction M) returns an image for it.
    /// Empty text gives true (the generator encodes it), yet the renderer draws nothing for an empty QR; the editor
    /// treats «empty» on its own.
    public static func canEncodeQR(_ text: String) -> Bool {
        QRDrawing.symbol(text: text) != nil
    }

    // MARK: - Elements

    private static func pixels(_ value: CGFloat) -> Int {
        guard value.isFinite else { return 1 }
        return Int(min(max(value.rounded(), 1), hardSideLimit))
    }

    private static func draw(
        _ element: StampElement, canvas: CGRect, images: [String: CGImage], data: StampData, context: CGContext
    ) {
        let f = element.frame
        // Check the raw values: CGRect.width/height are absolute, so a negative size would otherwise be drawn mirrored.
        guard f.x.isFinite, f.y.isFinite, f.width.isFinite, f.height.isFinite, f.width >= 0, f.height >= 0 else { return }
        let rect = CGRect(
            x: f.x * canvas.width, y: f.y * canvas.height, width: f.width * canvas.width,
            height: f.height * canvas.height)
        let opacity = element.opacity.isFinite ? min(max(element.opacity, 0), 1) : 1
        guard opacity > 0 else { return }

        // A zero-thickness frame is legitimate for a line only.
        var clip = rect
        switch element.content {
        case .shape(let shape) where shape.kind == .line:
            guard rect.width > 0 || rect.height > 0 else { return }
            let thickness = CGFloat(max(shape.strokeWidth.isFinite ? shape.strokeWidth : 0, 0))
            if rect.width >= rect.height {
                clip = rect.insetBy(dx: 0, dy: min(0, (rect.height - thickness) / 2))
            } else {
                clip = rect.insetBy(dx: min(0, (rect.width - thickness) / 2), dy: 0)
            }
        default:
            guard rect.width > 0, rect.height > 0 else { return }
        }
        clip = clip.intersection(canvas)
        guard !clip.isNull, clip.width > 0, clip.height > 0 else { return }

        context.saveGState()
        defer { context.restoreGState() }
        context.clip(to: clip)
        let layered = opacity < 1
        if layered {
            context.setAlpha(opacity)
            context.beginTransparencyLayer(auxiliaryInfo: nil)
            context.setAlpha(1)
        }
        switch element.content {
        case .text(let content):
            let lines = Placeholders.visibleLines(content.text, data: data)
            if !lines.isEmpty {
                TextDrawing.draw(content, text: lines.joined(separator: "\n"), in: rect, context: context)
            }
        case .image(let content):
            if let image = images[content.fileName] { drawImage(image, mode: content.mode, in: rect, context: context) }
        case .shape(let content):
            drawShape(content, in: rect, context: context)
        case .qr(let content):
            QRDrawing.draw(content, text: Placeholders.substitute(content.text, data: data), in: rect, context: context)
        }
        if layered { context.endTransparencyLayer() }
    }

    private static func drawImage(_ image: CGImage, mode: ImageFitMode, in rect: CGRect, context: CGContext) {
        guard image.width > 0, image.height > 0 else { return }
        let imageSize = CGSize(width: image.width, height: image.height)
        let factor =
            mode == .fit
            ? min(rect.width / imageSize.width, rect.height / imageSize.height)
            : max(rect.width / imageSize.width, rect.height / imageSize.height)
        let target = CGSize(width: imageSize.width * factor, height: imageSize.height * factor)
        context.interpolationQuality = .high
        // CGContext.draw puts the image upright in a y-up space: flip back locally around the frame.
        context.translateBy(x: rect.midX, y: rect.midY)
        context.scaleBy(x: 1, y: -1)
        context.draw(image, in: CGRect(x: -target.width / 2, y: -target.height / 2, width: target.width, height: target.height))
    }

    private static func drawShape(_ shape: ShapeContent, in rect: CGRect, context: CGContext) {
        let strokeWidth = CGFloat(shape.strokeWidth.isFinite ? max(shape.strokeWidth, 0) : 0)
        switch shape.kind {
        case .rectangle:
            let radius = CGFloat(shape.cornerRadius.isFinite ? max(shape.cornerRadius, 0) : 0)
            if let fill = shape.fillColor {
                context.setFillColor(fill.cgColor)
                context.addPath(roundedPath(rect, radius: radius))
                context.fillPath()
            }
            if let stroke = shape.strokeColor, strokeWidth > 0 {
                // The stroke sits inside the frame: the path runs along the middle of the stroke band.
                let inset = rect.insetBy(dx: strokeWidth / 2, dy: strokeWidth / 2)
                guard inset.width > 0, inset.height > 0 else {
                    context.setFillColor(stroke.cgColor)
                    context.fill(rect)
                    return
                }
                context.setStrokeColor(stroke.cgColor)
                context.setLineWidth(strokeWidth)
                context.addPath(roundedPath(inset, radius: max(radius - strokeWidth / 2, 0)))
                context.strokePath()
            }
        case .line:
            guard let stroke = shape.strokeColor, strokeWidth > 0 else { return }
            context.setStrokeColor(stroke.cgColor)
            context.setLineWidth(strokeWidth)
            context.setLineCap(.butt)
            if rect.width >= rect.height {
                context.move(to: CGPoint(x: rect.minX, y: rect.midY))
                context.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
            } else {
                context.move(to: CGPoint(x: rect.midX, y: rect.minY))
                context.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
            }
            context.strokePath()
        }
    }

    /// A rounded rectangle whose radius never exceeds half of the shorter side.
    private static func roundedPath(_ rect: CGRect, radius: CGFloat) -> CGPath {
        let limited = min(radius, rect.width / 2, rect.height / 2)
        guard limited > 0 else { return CGPath(rect: rect, transform: nil) }
        return CGPath(roundedRect: rect, cornerWidth: limited, cornerHeight: limited, transform: nil)
    }
}
