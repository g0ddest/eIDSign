import EIDSignStamp
import SwiftUI

/// Where the stamp canvas sits in the editor's canvas area: as large as fits with `margin` on every side, centred on
/// whole points. Converts between canvas points (y down) and the area's coordinates.
struct CanvasGeometry: Equatable {
    static let margin: CGFloat = 24

    /// The template's canvas in points.
    let canvas: CGSize
    /// Area points per canvas point.
    let scale: CGFloat
    /// The canvas's top left corner in the area.
    let origin: CGPoint

    init?(area: CGSize, canvas size: StampSize) {
        guard size.width > 0, size.height > 0, size.width.isFinite, size.height.isFinite else { return nil }
        canvas = CGSize(width: size.width, height: size.height)
        scale = max(0.01, min((area.width - 2 * Self.margin) / canvas.width,
                              (area.height - 2 * Self.margin) / canvas.height))
        origin = CGPoint(x: ((area.width - canvas.width * scale) / 2).rounded(),
                         y: ((area.height - canvas.height * scale) / 2).rounded())
    }

    /// The canvas's size in the area.
    var size: CGSize { CGSize(width: canvas.width * scale, height: canvas.height * scale) }

    /// A rectangle in canvas points, in the area's coordinates.
    func area(_ rect: CGRect) -> CGRect {
        CGRect(x: origin.x + rect.minX * scale, y: origin.y + rect.minY * scale,
               width: rect.width * scale, height: rect.height * scale)
    }

    /// A point of the area, in canvas points.
    func canvasPoint(_ point: CGPoint) -> CGPoint {
        CGPoint(x: (point.x - origin.x) / scale, y: (point.y - origin.y) / scale)
    }
}

/// A corner marker of the selected element; dragging it moves the two edges that meet there.
enum CanvasHandle: CaseIterable {
    case topLeft, topRight, bottomLeft, bottomRight

    /// The frame edges this marker moves (y down: top is `minY`).
    var edges: SnapEdges {
        switch self {
        case .topLeft: [.minX, .minY]
        case .topRight: [.maxX, .minY]
        case .bottomLeft: [.minX, .maxY]
        case .bottomRight: [.maxX, .maxY]
        }
    }

    var pointerPosition: FrameResizePosition {
        switch self {
        case .topLeft: .topLeading
        case .topRight: .topTrailing
        case .bottomLeft: .bottomLeading
        case .bottomRight: .bottomTrailing
        }
    }

    func point(of rect: CGRect) -> CGPoint {
        switch self {
        case .topLeft: CGPoint(x: rect.minX, y: rect.minY)
        case .topRight: CGPoint(x: rect.maxX, y: rect.minY)
        case .bottomLeft: CGPoint(x: rect.minX, y: rect.maxY)
        case .bottomRight: CGPoint(x: rect.maxX, y: rect.maxY)
        }
    }
}

/// The canvas lines a dragged frame sticks to, in canvas points; shown while it does.
struct SnapLines: Equatable {
    var vertical: [CGFloat] = []
    var horizontal: [CGFloat] = []

    init() {}

    init(_ result: SnapResult) {
        vertical = result.verticalGuides
        horizontal = result.horizontalGuides
    }

    var isEmpty: Bool { vertical.isEmpty && horizontal.isEmpty }
}

/// What the canvas draws over the stamp, always visible (nothing on hover): a red dashed outline around elements that
/// reach outside the canvas, the selected element's frame with its four corner markers, and the snapping lines.
/// Drawn in the canvas area's coordinates, outside the canvas too; it takes no clicks.
struct CanvasChrome: View {
    static let markerSize: CGFloat = 9
    /// The square around a marker's centre that grabs it.
    static let markerHit: CGFloat = 14

    let geometry: CanvasGeometry
    /// Canvas points.
    let selection: CGRect?
    /// Canvas points.
    let overflowing: [CGRect]
    let guides: SnapLines

    /// The marker of `frame` (canvas points) under `point` (area coordinates), if any.
    static func handle(at point: CGPoint, of frame: CGRect, in geometry: CanvasGeometry) -> CanvasHandle? {
        let rect = geometry.area(frame)
        return CanvasHandle.allCases.first { handle in
            let centre = handle.point(of: rect)
            return abs(point.x - centre.x) <= markerHit / 2 && abs(point.y - centre.y) <= markerHit / 2
        }
    }

    var body: some View {
        Canvas { context, _ in
            for frame in overflowing {
                let rect = geometry.area(frame)
                context.stroke(Path(rect), with: .color(Color(nsColor: .systemRed)),
                               style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
            }
            drawGuides(in: context)
            if let selection {
                let rect = geometry.area(selection)
                context.stroke(Path(rect), with: .color(.accentColor), lineWidth: 1.5)
                for handle in CanvasHandle.allCases {
                    let centre = handle.point(of: rect)
                    let marker = Path(roundedRect: CGRect(x: centre.x - Self.markerSize / 2,
                                                          y: centre.y - Self.markerSize / 2,
                                                          width: Self.markerSize, height: Self.markerSize),
                                      cornerRadius: 2)
                    context.fill(marker, with: .color(.white))
                    context.stroke(marker, with: .color(.accentColor), lineWidth: 1.5)
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// Across the whole canvas and a little beyond, so a line on the canvas edge still shows.
    private func drawGuides(in context: GraphicsContext) {
        let canvas = geometry.area(CGRect(origin: .zero, size: geometry.canvas))
        let overhang: CGFloat = 8
        let colour = Color(nsColor: .systemPink)
        for x in guides.vertical {
            let position = geometry.origin.x + x * geometry.scale
            var path = Path()
            path.move(to: CGPoint(x: position, y: canvas.minY - overhang))
            path.addLine(to: CGPoint(x: position, y: canvas.maxY + overhang))
            context.stroke(path, with: .color(colour), lineWidth: 1)
        }
        for y in guides.horizontal {
            let position = geometry.origin.y + y * geometry.scale
            var path = Path()
            path.move(to: CGPoint(x: canvas.minX - overhang, y: position))
            path.addLine(to: CGPoint(x: canvas.maxX + overhang, y: position))
            context.stroke(path, with: .color(colour), lineWidth: 1)
        }
    }
}

/// Light squares whatever the appearance: the stamp is printed on paper, so its ink is read against white.
struct Checkerboard: View {
    private static let square: CGFloat = 8

    var body: some View {
        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.white))
            let shade = Color(white: 0.9)
            var row = 0
            var y: CGFloat = 0
            while y < size.height {
                var x: CGFloat = row.isMultiple(of: 2) ? 0 : Self.square
                while x < size.width {
                    context.fill(Path(CGRect(x: x, y: y, width: Self.square, height: Self.square)), with: .color(shade))
                    x += 2 * Self.square
                }
                y += Self.square
                row += 1
            }
        }
    }
}
