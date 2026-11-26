import CoreGraphics
import Foundation

/// The stamp's position in the page's visible space (see `PageGeometry`).
public struct StampPlacement: Sendable, Equatable, Codable {
    public var pageIndex: Int
    public var rect: CGRect

    public init(pageIndex: Int, rect: CGRect) {
        self.pageIndex = pageIndex
        self.rect = rect
    }
}

public enum Corner: String, Codable, Sendable, CaseIterable {
    case bottomLeft, bottomRight, topLeft, topRight
}

public enum PlacementMath {
    public static let minimumWidth: CGFloat = 40

    /// Does not fit: shrink it keeping the aspect ratio and the bottom-left corner; then shift it inside.
    public static func clamp(_ r: CGRect, into size: CGSize) -> CGRect {
        var out = r
        if out.width > size.width || out.height > size.height {
            let scale = min(size.width / out.width, size.height / out.height)
            out.size = CGSize(width: out.width * scale, height: out.height * scale)
        }
        out.origin.x = min(max(out.minX, 0), size.width - out.width)
        out.origin.y = min(max(out.minY, 0), size.height - out.height)
        return out
    }

    /// The opposite corner stays fixed; width = max(sdx, sdy × aspect), at least minimumWidth; then clamp.
    /// sdx/sdy are signed distances from the fixed corner towards the dragged one: the stamp does not grow past the fixed corner.
    public static func resized(_ r: CGRect, dragging corner: Corner, to p: CGPoint, aspect: CGFloat, in size: CGSize) -> CGRect {
        let anchor: CGPoint
        switch corner {
        case .topRight: anchor = CGPoint(x: r.minX, y: r.minY)
        case .topLeft: anchor = CGPoint(x: r.maxX, y: r.minY)
        case .bottomRight: anchor = CGPoint(x: r.minX, y: r.maxY)
        case .bottomLeft: anchor = CGPoint(x: r.maxX, y: r.maxY)
        }
        let growsRight = corner == .topRight || corner == .bottomRight
        let growsUp = corner == .topRight || corner == .topLeft
        let sdx = growsRight ? p.x - anchor.x : anchor.x - p.x
        let sdy = growsUp ? p.y - anchor.y : anchor.y - p.y
        let width = max(sdx, sdy * aspect, minimumWidth)
        let height = width / aspect
        let moved = CGRect(x: growsRight ? anchor.x : anchor.x - width, y: growsUp ? anchor.y : anchor.y - height,
                           width: width, height: height)
        return clamp(moved, into: size)
    }

    public static func centered(at p: CGPoint, size: CGSize, in bounds: CGSize) -> CGRect {
        clamp(CGRect(x: p.x - size.width / 2, y: p.y - size.height / 2, width: size.width, height: size.height), into: bounds)
    }

    /// The centre and the width are kept, the height follows the new aspect ratio; then clamp.
    public static func switchingTemplate(_ r: CGRect, newAspect: CGFloat, in size: CGSize) -> CGRect {
        let height = r.width / newAspect
        return clamp(CGRect(x: r.minX, y: r.midY - height / 2, width: r.width, height: height), into: size)
    }

    /// The space kept between a new stamp and an existing one it is moved off.
    public static let avoidanceGap: CGFloat = 8

    /// `r` moved off the existing stamps `obstacles` (all in the visible space of `r`'s page). Unchanged when it
    /// overlaps none. Otherwise, around each overlapped stamp in turn: directly above it (`r`'s x), below it, to its
    /// left (`r`'s y), to its right, `gap` apart; each candidate clamped into the page and taken only when it overlaps
    /// no obstacle. Unchanged when no candidate is free. Touching edges are not an overlap.
    public static func avoiding(_ obstacles: [CGRect], _ r: CGRect, in size: CGSize, gap: CGFloat = avoidanceGap) -> CGRect {
        func isFree(_ c: CGRect) -> Bool { !obstacles.contains { overlaps($0, c) } }
        for existing in obstacles where overlaps(existing, r) {
            let candidates = [
                CGRect(x: r.minX, y: existing.maxY + gap, width: r.width, height: r.height),
                CGRect(x: r.minX, y: existing.minY - gap - r.height, width: r.width, height: r.height),
                CGRect(x: existing.minX - gap - r.width, y: r.minY, width: r.width, height: r.height),
                CGRect(x: existing.maxX + gap, y: r.minY, width: r.width, height: r.height),
            ]
            if let free = candidates.lazy.map({ clamp($0, into: size) }).first(where: isFree) { return free }
        }
        return r
    }

    /// The interiors meet: rectangles that only share an edge do not overlap.
    static func overlaps(_ a: CGRect, _ b: CGRect) -> Bool {
        a.minX < b.maxX && b.minX < a.maxX && a.minY < b.maxY && b.minY < a.maxY
    }
}
