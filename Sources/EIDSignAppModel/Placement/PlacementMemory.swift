import CoreGraphics
import Foundation

/// Запомненное положение штампа: угол, отступы от него, ширина и правило выбора страницы.
public struct PlacementMemory: Codable, Sendable, Equatable {
    public enum PageRule: Codable, Sendable, Equatable { case last, index(Int) }

    public var corner: Corner
    public var offset: CGSize
    public var width: CGFloat
    public var pageRule: PageRule

    public static let initial = PlacementMemory(corner: .bottomRight, offset: CGSize(width: 36, height: 36),
                                                width: 200, pageRule: .last)

    public init(corner: Corner, offset: CGSize, width: CGFloat, pageRule: PageRule) {
        self.corner = corner
        self.offset = offset
        self.width = width
        self.pageRule = pageRule
    }

    /// Ближайший угол — по центру рамки; последняя страница → `.last`.
    public init(remembering p: StampPlacement, pageCount: Int, visibleSize: CGSize) {
        let r = p.rect
        let isLeft = r.midX < visibleSize.width / 2, isBottom = r.midY < visibleSize.height / 2
        switch (isBottom, isLeft) {
        case (true, true): corner = .bottomLeft
        case (true, false): corner = .bottomRight
        case (false, true): corner = .topLeft
        case (false, false): corner = .topRight
        }
        offset = CGSize(width: isLeft ? r.minX : visibleSize.width - r.maxX,
                        height: isBottom ? r.minY : visibleSize.height - r.maxY)
        width = r.width
        pageRule = p.pageIndex >= pageCount - 1 ? .last : .index(p.pageIndex)
    }

    /// Страница: `.last` → последняя, `.index(i)` → min(i, последняя); размер: width × width/aspect, затем clamp.
    public func placement(pageCount: Int, geometry: (Int) -> PageGeometry, aspect: CGFloat) -> StampPlacement {
        let lastPage = max(pageCount - 1, 0)
        let page: Int
        switch pageRule {
        case .last: page = lastPage
        case .index(let i): page = min(max(i, 0), lastPage)
        }
        let size = geometry(page).visibleSize
        let height = width / aspect
        let x = corner == .bottomLeft || corner == .topLeft ? offset.width : size.width - offset.width - width
        let y = corner == .bottomLeft || corner == .bottomRight ? offset.height : size.height - offset.height - height
        return StampPlacement(pageIndex: page, rect: PlacementMath.clamp(CGRect(x: x, y: y, width: width, height: height), into: size))
    }
}
