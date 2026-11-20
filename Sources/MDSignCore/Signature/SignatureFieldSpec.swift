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
    /// В пользовательском пространстве страницы (без учёта /Rotate); nil = невидимая подпись.
    public var rect: CGRect?
    /// Обязателен при rect != nil; изображение в той ориентации, в какой страница видна на экране.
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
