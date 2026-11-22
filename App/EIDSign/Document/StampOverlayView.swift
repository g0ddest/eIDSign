import AppKit
import EIDSignAppModel

/// The stamp on the page: its picture, a frame and four corner markers that are always visible. It is a sibling of the
/// `PDFView`, above it, and only as large as the stamp plus `margin` for the markers, so everything outside it
/// reaches the page view. The stage tells it where to be and what to show, and runs the gestures.
@MainActor
final class StampOverlayView: NSView {
    static let margin: CGFloat = 6
    private static let markerSize: CGFloat = 9
    private static let markerHit: CGFloat = 14

    unowned let stage: PDFStageController
    private var image: NSImage?
    private var label = ""
    private var value = ""

    init(stage: PDFStageController) {
        self.stage = stage
        super.init(frame: .zero)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func show(image: CGImage?, size: CGSize, label: String, value: String) {
        self.image = image.map { NSImage(cgImage: $0, size: size) }
        self.label = label
        self.value = value
        needsDisplay = true
        window?.invalidateCursorRects(for: self)
    }

    private var stampRect: CGRect { bounds.insetBy(dx: Self.margin, dy: Self.margin) }

    private func markerCenters() -> [(Corner, CGPoint)] {
        let r = stampRect
        return [(.bottomLeft, CGPoint(x: r.minX, y: r.minY)), (.bottomRight, CGPoint(x: r.maxX, y: r.minY)),
                (.topLeft, CGPoint(x: r.minX, y: r.maxY)), (.topRight, CGPoint(x: r.maxX, y: r.maxY))]
    }

    private func corner(at point: CGPoint) -> Corner? {
        markerCenters().first { _, center in
            abs(point.x - center.x) <= Self.markerHit / 2 && abs(point.y - center.y) <= Self.markerHit / 2
        }?.0
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        let rect = stampRect
        image?.draw(in: rect)
        NSColor.controlAccentColor.setStroke()
        let outline = NSBezierPath(rect: rect)
        outline.lineWidth = 1.5
        outline.stroke()
        for (_, center) in markerCenters() {
            let marker = CGRect(x: center.x - Self.markerSize / 2, y: center.y - Self.markerSize / 2,
                                width: Self.markerSize, height: Self.markerSize)
            let path = NSBezierPath(roundedRect: marker, xRadius: 2, yRadius: 2)
            NSColor.white.setFill()
            path.fill()
            path.lineWidth = 1.5
            path.stroke()
        }
    }

    // MARK: Mouse

    override var acceptsFirstResponder: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override func resetCursorRects() {
        addCursorRect(stampRect, cursor: .openHand)
        for (corner, center) in markerCenters() {
            let hit = CGRect(x: center.x - Self.markerHit / 2, y: center.y - Self.markerHit / 2,
                             width: Self.markerHit, height: Self.markerHit)
            addCursorRect(hit, cursor: NSCursor.frameResize(position: corner.cursorPosition, directions: .all))
        }
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(stage.pdfView)   // ⌘Z reaches the page view
        guard event.clickCount < 2 else { return }   // a double click on the stamp does not move it
        let local = convert(event.locationInWindow, from: nil)
        stage.beginGesture(corner: corner(at: local), mouse: stage.containerView.convert(event.locationInWindow, from: nil))
    }

    override func mouseDragged(with event: NSEvent) {
        stage.dragGesture(to: stage.containerView.convert(event.locationInWindow, from: nil))
    }

    override func mouseUp(with event: NSEvent) {
        stage.endGesture()
    }

    // The page view itself neither scrolls nor zooms for these; its inner scroll view does.
    override func scrollWheel(with event: NSEvent) { stage.pageScrollView?.scrollWheel(with: event) }
    override func magnify(with event: NSEvent) { stage.pageScrollView?.magnify(with: event) }

    // MARK: Accessibility

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .image }
    override func accessibilityIdentifier() -> String { AXID.Doc.stamp }
    override func accessibilityLabel() -> String? { label }
    override func accessibilityValue() -> Any? { value }
}

extension Corner {
    var cursorPosition: NSCursor.FrameResizePosition {
        switch self {
        case .bottomLeft: .bottomLeft
        case .bottomRight: .bottomRight
        case .topLeft: .topLeft
        case .topRight: .topRight
        }
    }
}
