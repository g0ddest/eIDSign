import CoreGraphics
import Foundation

/// The elements the editor's «+ Текст», «+ Фигура», «+ QR» and «+ Картинка» add.
public enum ElementDefaults {
    /// `{name}`, the system font at 12 pt, navy, left aligned, frame (0.1, 0.35, 0.8, 0.3).
    public static func text(in canvas: StampSize) -> StampElement {
        StampElement(
            frame: StampRect(x: 0.1, y: 0.35, width: 0.8, height: 0.3),
            content: .text(TextContent(text: "{name}", fontSize: 12, color: .navy, alignment: .left)))
    }

    /// A rectangle (0.1, 0.1, 0.8, 0.8) with a 1 pt navy stroke and 4 pt corners, or a line (0.1, 0.48, 0.8, 0.04),
    /// 1 pt navy.
    public static func shape(_ kind: ShapeKind, in canvas: StampSize) -> StampElement {
        switch kind {
        case .rectangle:
            StampElement(
                frame: StampRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8),
                content: .shape(ShapeContent(kind: .rectangle, strokeColor: .navy, strokeWidth: 1, cornerRadius: 4)))
        case .line:
            StampElement(
                frame: StampRect(x: 0.1, y: 0.48, width: 0.8, height: 0.04),
                content: .shape(ShapeContent(kind: .line, strokeColor: .navy, strokeWidth: 1)))
        }
    }

    /// `{name} · {date} {time}` in black: a square of 0.8 of the canvas height (at most 0.9 of its width), 0.05 of
    /// the width from the right edge, 0.1 from the top.
    public static func qr(in canvas: StampSize) -> StampElement {
        let (width, height) = usable(canvas)
        let side = min(0.8 * height, 0.9 * width)
        return StampElement(
            frame: StampRect(x: 0.95 - side / width, y: 0.1, width: side / width, height: side / height),
            content: .qr(QRContent(text: "{name} · {date} {time}", color: .black)))
    }

    /// 0.6 of the canvas height, as wide as the picture's proportions allow but at most 0.9 of the canvas width; `fit`.
    /// Centred on `centeredAt` (canvas points, y down; the drop point) or on the canvas, then moved inside the canvas.
    public static func image(fileName: String, pixelSize: CGSize, in canvas: StampSize, centeredAt: CGPoint?)
        -> StampElement
    {
        let (width, height) = usable(canvas)
        let aspect =
            pixelSize.width > 0 && pixelSize.height > 0 && pixelSize.width.isFinite && pixelSize.height.isFinite
            ? Double(pixelSize.width / pixelSize.height) : 1
        var h = 0.6 * height
        var w = h * aspect
        if w > 0.9 * width {
            w = 0.9 * width
            h = w / aspect
        }
        let centre = centeredAt.flatMap { $0.x.isFinite && $0.y.isFinite ? $0 : nil }
            ?? CGPoint(x: width / 2, y: height / 2)
        let x = min(max(Double(centre.x) - w / 2, 0), width - w)
        let y = min(max(Double(centre.y) - h / 2, 0), height - h)
        return StampElement(
            frame: StampRect(x: x / width, y: y / height, width: w / width, height: h / height),
            content: .image(ImageContent(fileName: fileName, mode: .fit)))
    }

    /// The canvas size, or the default 200 x 70 for a degenerate one.
    private static func usable(_ canvas: StampSize) -> (Double, Double) {
        let ok = canvas.width > 0 && canvas.height > 0 && canvas.width.isFinite && canvas.height.isFinite
        return ok ? (canvas.width, canvas.height) : (200, 70)
    }
}
