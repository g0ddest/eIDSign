import CoreGraphics
import Foundation
import EIDSignCore

/// The visible space of a page: the origin is the bottom-left corner of the visible page (CropBox after /Rotate),
/// x to the right, y up, in pt.
public struct PageGeometry: Sendable, Equatable {
    public let cropBox: CGRect
    public let rotation: Int   // 0/90/180/270

    public init(cropBox: CGRect, rotation: Int) {
        self.cropBox = cropBox
        self.rotation = ((rotation % 360) + 360) % 360
    }

    public init(_ page: PDFPageInfo) {
        self.init(cropBox: page.cropBox, rotation: page.rotate)
    }

    public var visibleSize: CGSize {
        rotation % 180 == 0 ? cropBox.size : CGSize(width: cropBox.height, height: cropBox.width)
    }

    /// A rectangle in the visible space → in the unrotated page space (`SignatureFieldSpec.rect`).
    public func pageRect(fromVisible r: CGRect) -> CGRect {
        Self.rect(through: pagePoint, r.origin, CGPoint(x: r.maxX, y: r.maxY))
    }

    public func visibleRect(fromPage r: CGRect) -> CGRect {
        Self.rect(through: visiblePoint, r.origin, CGPoint(x: r.maxX, y: r.maxY))
    }

    /// /Rotate turns the page clockwise when shown.
    private func pagePoint(_ p: CGPoint) -> CGPoint {
        let c = cropBox
        switch rotation {
        case 90: return CGPoint(x: c.minX + c.width - p.y, y: c.minY + p.x)
        case 180: return CGPoint(x: c.minX + c.width - p.x, y: c.minY + c.height - p.y)
        case 270: return CGPoint(x: c.minX + p.y, y: c.minY + c.height - p.x)
        default: return CGPoint(x: c.minX + p.x, y: c.minY + p.y)
        }
    }

    private func visiblePoint(_ p: CGPoint) -> CGPoint {
        let c = cropBox
        switch rotation {
        case 90: return CGPoint(x: p.y - c.minY, y: c.minX + c.width - p.x)
        case 180: return CGPoint(x: c.minX + c.width - p.x, y: c.minY + c.height - p.y)
        case 270: return CGPoint(x: c.minY + c.height - p.y, y: p.x - c.minX)
        default: return CGPoint(x: p.x - c.minX, y: p.y - c.minY)
        }
    }

    /// The rectangle spanned by the images of two opposite corners.
    private static func rect(through map: (CGPoint) -> CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGRect {
        let p = map(a), q = map(b)
        return CGRect(x: min(p.x, q.x), y: min(p.y, q.y), width: abs(p.x - q.x), height: abs(p.y - q.y))
    }
}
