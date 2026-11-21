import CoreGraphics
import Foundation

/// Положение штампа в видимом пространстве страницы (см. `PageGeometry`).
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

    /// Не влезает — уменьшить с сохранением пропорций и левого нижнего угла; затем сдвинуть внутрь.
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

    /// Противоположный угол неподвижен; ширина = max(sdx, sdy × aspect), не меньше minimumWidth; затем clamp.
    /// sdx/sdy — знаковые расстояния от неподвижного угла в сторону тянущегося: за неподвижный угол штамп не растёт.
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

    /// Центр и ширина сохраняются, высота — по новой пропорции; затем clamp.
    public static func switchingTemplate(_ r: CGRect, newAspect: CGFloat, in size: CGSize) -> CGRect {
        let height = r.width / newAspect
        return clamp(CGRect(x: r.minX, y: r.midY - height / 2, width: r.width, height: height), into: size)
    }
}
