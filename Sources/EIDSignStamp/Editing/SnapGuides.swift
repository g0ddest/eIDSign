import CoreGraphics
import Foundation

public struct SnapResult: Sendable, Equatable {
    public var frame: CGRect
    /// x positions (canvas points) of the canvas lines the frame now touches.
    public var verticalGuides: [CGFloat]
    /// y positions (canvas points) of the canvas lines the frame now touches.
    public var horizontalGuides: [CGFloat]

    public init(frame: CGRect, verticalGuides: [CGFloat], horizontalGuides: [CGFloat]) {
        self.frame = frame
        self.verticalGuides = verticalGuides
        self.horizontalGuides = horizontalGuides
    }
}

/// The frame edges a drag moves: all four for a move, one or two for a resize handle.
public struct SnapEdges: OptionSet, Sendable, Hashable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    public static let minX = SnapEdges(rawValue: 1 << 0)
    public static let maxX = SnapEdges(rawValue: 1 << 1)
    public static let minY = SnapEdges(rawValue: 1 << 2)
    public static let maxY = SnapEdges(rawValue: 1 << 3)
    public static let all: SnapEdges = [.minX, .maxX, .minY, .maxY]
}

/// Snapping to the canvas edges and centre lines while dragging or resizing on the editor canvas.
public enum SnapGuides {
    /// The moving edges of the frame stick to the edges and centre of the canvas when closer than `threshold` (pt);
    /// edges that do not move stay exactly where they are. When all four move (a drag), the frame keeps its size and
    /// its centre snaps too; otherwise each moving edge snaps on its own and the size changes.
    public static func snap(_ frame: CGRect, canvas: CGSize, threshold: CGFloat, moving: SnapEdges) -> SnapResult {
        let f = frame.standardized
        let translate = moving == .all
        let x = snapAxis(
            min: f.minX, max: f.maxX, length: canvas.width, threshold: threshold, translate: translate,
            moveMin: moving.contains(.minX), moveMax: moving.contains(.maxX))
        let y = snapAxis(
            min: f.minY, max: f.maxY, length: canvas.height, threshold: threshold, translate: translate,
            moveMin: moving.contains(.minY), moveMax: moving.contains(.maxY))
        return SnapResult(
            frame: CGRect(x: x.min, y: y.min, width: x.max - x.min, height: y.max - y.min),
            verticalGuides: x.guides, horizontalGuides: y.guides)
    }

    private static func snapAxis(
        min lo: CGFloat, max hi: CGFloat, length: CGFloat, threshold: CGFloat, translate: Bool, moveMin: Bool,
        moveMax: Bool
    ) -> (min: CGFloat, max: CGFloat, guides: [CGFloat]) {
        let lines: [CGFloat] = [0, length / 2, length]
        /// The nearest line closer than the threshold, as an offset.
        func offset(_ value: CGFloat) -> CGFloat? {
            lines.map { $0 - value }.filter { abs($0) < threshold }.min { abs($0) < abs($1) }
        }
        var lo = lo, hi = hi
        var features: [CGFloat] = []
        if translate {
            let candidates = [lo, (lo + hi) / 2, hi].compactMap(offset)
            if let d = candidates.min(by: { abs($0) < abs($1) }) {
                lo += d
                hi += d
            }
            features = [lo, (lo + hi) / 2, hi]
        } else {
            if moveMin {
                if let d = offset(lo) { lo += d }
                features.append(lo)
            }
            if moveMax {
                if let d = offset(hi) { hi += d }
                features.append(hi)
            }
        }
        let guides = lines.filter { line in features.contains { abs($0 - line) < 1e-6 } }
        return (lo, hi, guides)
    }
}
