import CoreGraphics
import Foundation

/// Editing operations for the template editor. Geometry goes through frames in canvas points (y down) and back to
/// fractions, so what the user sees in points is what changes.
extension StampTemplate {
    public static let canvasSizeRange: ClosedRange<Double> = 20...2000
    /// Points; the smallest width and height `setFrame` leaves.
    public static let minimumElementSize: Double = 4

    /// Clamps the size into `canvasSizeRange`. Element frames keep their size and position in points (their fractions
    /// are recomputed) and font sizes stay; whatever no longer fits sticks out (`overflowingElementIDs`).
    public mutating func resizeCanvas(to size: StampSize) {
        func clamp(_ value: Double) -> Double {
            guard value.isFinite else { return Self.canvasSizeRange.lowerBound }
            return min(max(value, Self.canvasSizeRange.lowerBound), Self.canvasSizeRange.upperBound)
        }
        let new = StampSize(width: clamp(size.width), height: clamp(size.height))
        if hasUsableCanvas {
            // Ratios rather than a trip through points: an unchanged side keeps its fractions exactly.
            let sx = canvas.width / new.width
            let sy = canvas.height / new.height
            for index in elements.indices {
                elements[index].frame.x *= sx
                elements[index].frame.width *= sx
                elements[index].frame.y *= sy
                elements[index].frame.height *= sy
            }
        }
        canvas = new
    }

    /// Elements whose frame reaches outside the canvas (fractions outside 0...1).
    public func overflowingElementIDs() -> Set<UUID> {
        let tolerance = 1e-9
        return Set(
            elements.filter { element in
                let f = element.frame
                return f.x < -tolerance || f.y < -tolerance || f.x + f.width > 1 + tolerance
                    || f.y + f.height > 1 + tolerance
            }.map(\.id))
    }

    /// The element's frame in canvas points, y down; nil for an unknown id. Values are rounded to a millionth of a
    /// point, so a frame set in points reads back as the same numbers despite the fractions in between.
    public func frameInPoints(_ id: UUID) -> CGRect? {
        guard let element = elements.first(where: { $0.id == id }) else { return nil }
        return points(element.frame)
    }

    /// Sets the frame from canvas points (y down); width and height are at least `minimumElementSize`. For a line
    /// shape only its length (the longer side) has that minimum: its thickness axis may stay thin.
    public mutating func setFrame(_ id: UUID, points rect: CGRect) {
        guard let index = index(of: id), hasUsableCanvas else { return }
        let r = rect.standardized
        guard r.minX.isFinite, r.minY.isFinite, r.width.isFinite, r.height.isFinite else { return }
        var width = Double(r.width)
        var height = Double(r.height)
        if case .shape(let shape) = elements[index].content, shape.kind == .line {
            if width >= height { width = max(width, Self.minimumElementSize) } else { height = max(height, Self.minimumElementSize) }
        } else {
            width = max(width, Self.minimumElementSize)
            height = max(height, Self.minimumElementSize)
        }
        elements[index].frame = StampRect(
            x: Double(r.minX) / canvas.width, y: Double(r.minY) / canvas.height,
            width: width / canvas.width, height: height / canvas.height)
    }

    /// Inserts `element` just above the element `id`, or on top when `id` is nil or unknown. An element whose id is
    /// already in the template gets a fresh one. Returns the inserted element's id.
    @discardableResult
    public mutating func insert(_ element: StampElement, above id: UUID?) -> UUID {
        var element = element
        if elements.contains(where: { $0.id == element.id }) { element.id = UUID() }
        if let id, let index = index(of: id) {
            elements.insert(element, at: index + 1)
        } else {
            elements.append(element)
        }
        return element.id
    }

    /// A copy with a new id just above the original, 4 pt to the right and down. Nil for an unknown id.
    @discardableResult
    public mutating func duplicate(_ id: UUID) -> UUID? {
        guard let index = index(of: id) else { return nil }
        var copy = elements[index]
        copy.id = UUID()
        if hasUsableCanvas {
            copy.frame.x += 4 / canvas.width
            copy.frame.y += 4 / canvas.height
        }
        elements.insert(copy, at: index + 1)
        return copy.id
    }

    public mutating func remove(_ id: UUID) {
        elements.removeAll { $0.id == id }
    }

    /// Moves layers the way a list does, where the list shows the layers top to bottom (the reverse of `elements`):
    /// `fromOffsets` and `toOffset` are positions in that list.
    public mutating func moveLayers(fromOffsets: IndexSet, toOffset: Int) {
        var list = Array(elements.reversed())
        let valid = fromOffsets.filter { list.indices.contains($0) }
        guard !valid.isEmpty else { return }
        let moving = valid.map { list[$0] }
        let destination = min(max(toOffset, 0), list.count) - valid.filter { $0 < toOffset }.count
        for offset in valid.sorted(by: >) { list.remove(at: offset) }
        list.insert(contentsOf: moving, at: min(max(destination, 0), list.count))
        elements = list.reversed()
    }

    /// Moves the element by `points` (y down).
    public mutating func nudge(_ id: UUID, by points: CGSize) {
        guard let index = index(of: id), hasUsableCanvas, points.width.isFinite, points.height.isFinite else { return }
        elements[index].frame.x += Double(points.width) / canvas.width
        elements[index].frame.y += Double(points.height) / canvas.height
    }

    /// The topmost element whose frame contains `point` (canvas points, y down), or nil.
    public func topmostElement(at point: CGPoint) -> UUID? {
        elements.last { points($0.frame).contains(point) }?.id
    }

    public mutating func bringToFront(_ id: UUID) {
        guard let index = index(of: id) else { return }
        elements.append(elements.remove(at: index))
    }

    public mutating func sendToBack(_ id: UUID) {
        guard let index = index(of: id) else { return }
        elements.insert(elements.remove(at: index), at: 0)
    }

    /// S5 (ruling R5): text elements whose visible lines, with these values, are not all laid out inside their frame,
    /// whatever `fitToFrame`: fit off and too much text; `lineHeight` with fit, where the fixed pitch runs past the
    /// frame's bottom; or fit without `lineHeight` that does not fit even at 4 pt. Such a line is not drawn (CoreText
    /// does not draw a line taller than what is left of the frame). Collapsed lines do not count. Editor only.
    public func textOverflowIDs(data: StampData) -> Set<UUID> {
        guard hasUsableCanvas else { return [] }
        var result = Set<UUID>()
        for element in elements {
            guard case .text(let content) = element.content else { continue }
            let lines = Placeholders.visibleLines(content.text, data: data)
            let text = lines.joined(separator: "\n")
            guard !text.isEmpty else { continue }
            let size = CGSize(width: element.frame.width * canvas.width, height: element.frame.height * canvas.height)
            // No layout at all (a degenerate frame) means none of the text is drawn.
            if TextDrawing.layout(content, text: text, frameSize: size)?.isComplete != true { result.insert(element.id) }
        }
        return result
    }

    // MARK: Helpers

    private var hasUsableCanvas: Bool {
        canvas.width > 0 && canvas.height > 0 && canvas.width.isFinite && canvas.height.isFinite
    }

    private func index(of id: UUID) -> Int? {
        elements.firstIndex { $0.id == id }
    }

    private func points(_ frame: StampRect) -> CGRect {
        func micro(_ value: Double) -> CGFloat { CGFloat((value * 1_000_000).rounded() / 1_000_000) }
        return CGRect(
            x: micro(frame.x * canvas.width), y: micro(frame.y * canvas.height),
            width: micro(frame.width * canvas.width), height: micro(frame.height * canvas.height))
    }
}
