import CoreGraphics
import Foundation

public struct StampAppearance: @unchecked Sendable {
    public let image: CGImage
    public let opaque: Bool

    public init(image: CGImage, opaque: Bool = false) {
        self.image = image
        self.opaque = opaque
    }
}

public struct SignatureFieldSpec: Sendable {
    public var pageIndex: Int
    /// In the user space of the page (ignoring /Rotate); nil = an invisible signature.
    public var rect: CGRect?
    /// Required when rect != nil; the image in the orientation in which the page is visible on screen.
    public var appearance: StampAppearance?
    public var signerName: String
    public var reason: String?
    public var location: String?
    public var signingDate: Date
    public var fieldName: String?

    public init(pageIndex: Int, rect: CGRect? = nil, appearance: StampAppearance? = nil, signerName: String,
                reason: String? = nil, location: String? = nil, signingDate: Date = Date(), fieldName: String? = nil) {
        self.pageIndex = pageIndex
        self.rect = rect
        self.appearance = appearance
        self.signerName = signerName
        self.reason = reason
        self.location = location
        self.signingDate = signingDate
        self.fieldName = fieldName
    }
}
