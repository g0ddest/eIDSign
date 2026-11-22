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

/// Snapping to the canvas edges and centre lines while dragging or resizing on the editor canvas.
public enum SnapGuides {
    /// Edges and centre of the frame (when resizing: only the edges, each on its own, so the size changes) stick to the
    /// edges and centre of the canvas when closer than `threshold` (pt). When resizing, the caller keeps the edges its
    /// handle does not move from its own frame.
    public static func snap(_ frame: CGRect, canvas: CGSize, threshold: CGFloat, resizing: Bool) -> SnapResult {
        let f = frame.standardized
        let x = snapAxis(min: f.minX, max: f.maxX, length: canvas.width, threshold: threshold, resizing: resizing)
        let y = snapAxis(min: f.minY, max: f.maxY, length: canvas.height, threshold: threshold, resizing: resizing)
        return SnapResult(
            frame: CGRect(x: x.min, y: y.min, width: x.max - x.min, height: y.max - y.min),
            verticalGuides: x.guides, horizontalGuides: y.guides)
    }

    private static func snapAxis(min lo: CGFloat, max hi: CGFloat, length: CGFloat, threshold: CGFloat, resizing: Bool)
        -> (min: CGFloat, max: CGFloat, guides: [CGFloat])
    {
        let lines: [CGFloat] = [0, length / 2, length]
        /// The nearest line closer than the threshold, as an offset.
        func offset(_ value: CGFloat) -> CGFloat? {
            lines.map { $0 - value }.filter { abs($0) < threshold }.min { abs($0) < abs($1) }
        }
        var lo = lo, hi = hi
        if resizing {
            if let d = offset(lo) { lo += d }
            if let d = offset(hi) { hi += d }
        } else {
            let candidates = [lo, (lo + hi) / 2, hi].compactMap(offset)
            if let d = candidates.min(by: { abs($0) < abs($1) }) {
                lo += d
                hi += d
            }
        }
        let features = resizing ? [lo, hi] : [lo, (lo + hi) / 2, hi]
        let guides = lines.filter { line in features.contains { abs($0 - line) < 1e-6 } }
        return (lo, hi, guides)
    }
}
