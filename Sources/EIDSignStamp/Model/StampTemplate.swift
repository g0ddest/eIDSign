import CoreGraphics
import Foundation

public struct StampTemplate: Codable, Sendable, Hashable, Identifiable {
    public static let currentVersion = 1

    public var version: Int
    public var id: UUID
    public var name: String
    /// `default-moldsign`, `default-ro`, `default-ru` or `default-en` for the built-in templates.
    public var seedID: String?
    /// Base size in points.
    public var canvas: StampSize
    /// Layer order: the first element is the bottom one.
    public var elements: [StampElement]
    public var reason: String?
    public var location: String?

    public init(
        version: Int = StampTemplate.currentVersion, id: UUID = UUID(), name: String, seedID: String? = nil,
        canvas: StampSize, elements: [StampElement], reason: String? = nil, location: String? = nil
    ) {
        self.version = version
        self.id = id
        self.name = name
        self.seedID = seedID
        self.canvas = canvas
        self.elements = elements
        self.reason = reason
        self.location = location
    }

    public var aspectRatio: CGFloat {
        canvas.height > 0 ? CGFloat(canvas.width / canvas.height) : 1
    }

    /// Text elements after substitution, in reading order (top to bottom, then left to right), one per line.
    /// Collapsed lines (see `Placeholders.visibleLines`) are left out, and so is an element with nothing left.
    public func plainText(data: StampData) -> String {
        let texts: [(index: Int, frame: StampRect, text: String)] = elements.enumerated().compactMap { index, element in
            guard case .text(let content) = element.content else { return nil }
            let lines = Placeholders.visibleLines(content.text, data: data)
            guard !lines.isEmpty else { return nil }
            return (index, element.frame, lines.joined(separator: "\n"))
        }
        return texts.sorted {
            if $0.frame.y != $1.frame.y { return $0.frame.y < $1.frame.y }
            if $0.frame.x != $1.frame.x { return $0.frame.x < $1.frame.x }
            return $0.index < $1.index
        }
        .map(\.text)
        .joined(separator: "\n")
    }

    /// S5: text elements with `fitToFrame` off whose text, with these values, does not fit their frame: CoreText
    /// does not draw a line taller than what is left of the frame, so some of the text would be missing.
    public func textOverflowIDs(data: StampData) -> Set<UUID> {
        guard canvas.width > 0, canvas.height > 0, canvas.width.isFinite, canvas.height.isFinite else { return [] }
        var result = Set<UUID>()
        for element in elements {
            guard case .text(let content) = element.content, !content.fitToFrame else { continue }
            let lines = Placeholders.visibleLines(content.text, data: data)
            guard !lines.isEmpty else { continue }
            let size = CGSize(width: element.frame.width * canvas.width, height: element.frame.height * canvas.height)
            let text = lines.joined(separator: "\n")
            if text.isEmpty { continue }
            // No layout at all (a degenerate frame) means nothing of the text is drawn.
            if TextDrawing.layout(content, text: text, frameSize: size)?.isComplete != true { result.insert(element.id) }
        }
        return result
    }
}
