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
    public static let moldSignSeedID = "default-moldsign"
    public static let moldSignImageName = "moldsign-emblem.png"

    /// The coat of arms MoldSign draws behind its stamp (588 x 168 px, RGBA).
    public static var moldSignEmblemPNG: Data {
        let url = Bundle.module.url(forResource: "moldsign-emblem", withExtension: "png")!
        return try! Data(contentsOf: url)
    }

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

extension DefaultTemplates {
    /// The visible stamp MoldSign 2.4.12 puts on state documents: 196 x 56 pt, the emblem as background,
    /// four Times New Roman 7.8 pt lines and the grey «MOLDOVA EUROPEANĂ» box. Needs `moldSignEmblemPNG`
    /// saved next to it under `moldSignImageName`.
    public static func makeMoldSign() -> StampTemplate {
        func line(_ string: String, y: Double) -> StampElement {
            StampElement(
                frame: StampRect(x: 0.010204, y: y, width: 0.979592, height: 0.169643),
                content: .text(
                    TextContent(
                        text: string, fontFamily: "Times New Roman", fontSize: 7.8, color: .black, kerning: false)))
        }
        let grey = StampColor(red: 128.0 / 255, green: 128.0 / 255, blue: 128.0 / 255)
        return StampTemplate(
            name: "MoldSign", seedID: moldSignSeedID, canvas: StampSize(width: 196, height: 56),
            elements: [
                StampElement(
                    frame: StampRect(x: 0, y: 0, width: 1, height: 1),
                    content: .image(ImageContent(fileName: moldSignImageName, mode: .fill))),
                line("Digitally signed by {name}", y: 0.0425),
                line("Date: {date} {time}:{seconds} {zone}", y: 0.212143),
                line("Reason: {reason}", y: 0.381786),
                line("Location: {location}", y: 0.551429),
                StampElement(
                    frame: StampRect(x: 0.010204, y: 0.731964, width: 0.503061, height: 0.218929),
                    content: .shape(ShapeContent(kind: .rectangle, strokeColor: grey, strokeWidth: 0.3))),
                StampElement(
                    frame: StampRect(x: 0.032143, y: 0.763393, width: 0.479592, height: 0.182143),
                    content: .text(
                        TextContent(
                            text: "MOLDOVA EUROPEANĂ", fontFamily: "Times New Roman", fontSize: 7.8, fitToFrame: false,
                            color: .black, kerning: false))),
            ],
            reason: "MoldSign Signature", location: "Moldova")
    }
}
