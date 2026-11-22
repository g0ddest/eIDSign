import Foundation

public struct TextContent: Codable, Sendable, Hashable {
    public var text: String
    /// `nil` means the system font.
    public var fontFamily: String?
    /// Points at the template's base canvas size; the maximum size when `fitToFrame` is on.
    public var fontSize: Double
    public var fitToFrame: Bool
    public var bold: Bool
    public var italic: Bool
    public var color: StampColor
    public var alignment: StampTextAlignment
    /// `nil` means on. `false` turns pair kerning off (iText, which MoldSign uses, does not kern).
    public var kerning: Bool?
    /// Baseline-to-baseline distance in points at the base canvas size; `nil` leaves the pitch to CoreText.
    /// With `fitToFrame` the pitch stays fixed and each line is fitted to the frame width on its own.
    public var lineHeight: Double?

    public init(
        text: String, fontFamily: String? = nil, fontSize: Double, fitToFrame: Bool = true, bold: Bool = false,
        italic: Bool = false, color: StampColor = .navy, alignment: StampTextAlignment = .left, kerning: Bool? = nil,
        lineHeight: Double? = nil
    ) {
        self.text = text
        self.fontFamily = fontFamily
        self.fontSize = fontSize
        self.fitToFrame = fitToFrame
        self.bold = bold
        self.italic = italic
        self.color = color
        self.alignment = alignment
        self.kerning = kerning
        self.lineHeight = lineHeight
    }
}

public struct ImageContent: Codable, Sendable, Hashable {
    public var fileName: String
    public var mode: ImageFitMode

    public init(fileName: String, mode: ImageFitMode) {
        self.fileName = fileName
        self.mode = mode
    }
}

public struct ShapeContent: Codable, Sendable, Hashable {
    public var kind: ShapeKind
    public var strokeColor: StampColor?
    public var strokeWidth: Double
    public var fillColor: StampColor?
    public var cornerRadius: Double

    public init(
        kind: ShapeKind, strokeColor: StampColor? = nil, strokeWidth: Double = 1, fillColor: StampColor? = nil,
        cornerRadius: Double = 0
    ) {
        self.kind = kind
        self.strokeColor = strokeColor
        self.strokeWidth = strokeWidth
        self.fillColor = fillColor
        self.cornerRadius = cornerRadius
    }
}

public struct QRContent: Codable, Sendable, Hashable {
    public var text: String
    public var color: StampColor

    public init(text: String, color: StampColor = .black) {
        self.text = text
        self.color = color
    }
}

public enum StampContent: Sendable, Hashable {
    case text(TextContent)
    case image(ImageContent)
    case shape(ShapeContent)
    case qr(QRContent)
}

public struct StampElement: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID
    /// Fractions of the canvas (0...1), origin top left, y down.
    public var frame: StampRect
    /// 0...1.
    public var opacity: Double
    public var content: StampContent

    public init(id: UUID = UUID(), frame: StampRect, opacity: Double = 1, content: StampContent) {
        self.id = id
        self.frame = frame
        self.opacity = opacity
        self.content = content
    }

    // JSON is flat: `"type": "text|image|shape|qr"` and the content fields sit beside id/frame/opacity.
    private enum CodingKeys: String, CodingKey { case id, frame, opacity, type }
    private enum Kind: String, Codable { case text, image, shape, qr }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        frame = try container.decode(StampRect.self, forKey: .frame)
        opacity = try container.decode(Double.self, forKey: .opacity)
        switch try container.decode(Kind.self, forKey: .type) {
        case .text: content = .text(try TextContent(from: decoder))
        case .image: content = .image(try ImageContent(from: decoder))
        case .shape: content = .shape(try ShapeContent(from: decoder))
        case .qr: content = .qr(try QRContent(from: decoder))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(frame, forKey: .frame)
        try container.encode(opacity, forKey: .opacity)
        switch content {
        case .text(let value):
            try container.encode(Kind.text, forKey: .type)
            try value.encode(to: encoder)
        case .image(let value):
            try container.encode(Kind.image, forKey: .type)
            try value.encode(to: encoder)
        case .shape(let value):
            try container.encode(Kind.shape, forKey: .type)
            try value.encode(to: encoder)
        case .qr(let value):
            try container.encode(Kind.qr, forKey: .type)
            try value.encode(to: encoder)
        }
    }
}
