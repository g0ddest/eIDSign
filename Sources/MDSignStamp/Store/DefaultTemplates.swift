import Foundation

public enum StampLanguage: String, Codable, Sendable, CaseIterable {
    case ro, ru, en

    /// `ro` and `ru` map to themselves, anything else to English.
    public init(preferredLocalization: String?) {
        let code = preferredLocalization?.split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map(String.init)
        self = code.flatMap(StampLanguage.init(rawValue:)) ?? .en
    }
}

/// The built-in templates. Their texts and names are template data, written into the user's files.
public enum DefaultTemplates {
    public static func seedID(_ language: StampLanguage) -> String { "default-\(language.rawValue)" }

    public static func make(_ language: StampLanguage) -> StampTemplate {
        let name: String
        let lines: [String]
        switch language {
        case .ro:
            name = "Semnat electronic (ro)"
            lines = ["Semnat electronic de", "{name}", "Data: {date} {time}"]
        case .ru:
            name = "Подписано ЭП (ru)"
            lines = ["Подписано электронной подписью", "{name}", "Дата: {date} {time}"]
        case .en:
            name = "Digitally signed (en)"
            lines = ["Digitally signed by", "{name}", "Date: {date} {time}"]
        }

        func text(_ string: String, y: Double, height: Double, size: Double, bold: Bool) -> StampElement {
            StampElement(
                frame: StampRect(x: 0.06, y: y, width: 0.88, height: height),
                content: .text(TextContent(text: string, fontSize: size, bold: bold)))
        }

        let frame = StampElement(
            frame: StampRect(x: 0, y: 0, width: 1, height: 1),
            content: .shape(ShapeContent(kind: .rectangle, strokeColor: .navy, strokeWidth: 1.5, cornerRadius: 4)))
        return StampTemplate(
            name: name, seedID: seedID(language), canvas: StampSize(width: 200, height: 70),
            elements: [
                frame,
                text(lines[0], y: 0.10, height: 0.24, size: 9, bold: false),
                text(lines[1], y: 0.36, height: 0.30, size: 13, bold: true),
                text(lines[2], y: 0.70, height: 0.20, size: 9, bold: false),
            ])
    }
}
