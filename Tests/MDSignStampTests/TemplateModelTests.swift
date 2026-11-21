import Foundation
import Testing

@testable import MDSignStamp

@Suite struct TemplateModelTests {
    let d = StampTestEnv.d
    let chisinau = StampTestEnv.chisinau

    @Test func defaultTemplatesMatchSpec() {
        let data = StampData.sample(date: d, timeZone: chisinau)
        #expect(DefaultTemplates.make(.ro).plainText(data: data) == "Semnat electronic de\nIon Popescu\nData: 2026.11.20 12:00")
        #expect(DefaultTemplates.make(.ru).plainText(data: data) == "Подписано электронной подписью\nIon Popescu\nДата: 2026.11.20 12:00")
        #expect(DefaultTemplates.make(.en).plainText(data: data) == "Digitally signed by\nIon Popescu\nDate: 2026.11.20 12:00")
        let ro = DefaultTemplates.make(.ro)
        #expect(ro.canvas == StampSize(width: 200, height: 70))
        #expect(ro.seedID == "default-ro")
        #expect(
            ro.elements.allSatisfy {
                if case .image = $0.content { false } else if case .qr = $0.content { false } else { true }
            })
    }

    @Test func defaultTemplateNamesAndGeometry() {
        #expect(DefaultTemplates.make(.ro).name == "Semnat electronic (ro)")
        #expect(DefaultTemplates.make(.ru).name == "Подписано ЭП (ru)")
        #expect(DefaultTemplates.make(.en).name == "Digitally signed (en)")
        let t = DefaultTemplates.make(.ro)
        #expect(t.elements.count == 4)
        #expect(t.elements[1].frame == StampRect(x: 0.06, y: 0.10, width: 0.88, height: 0.24))
        #expect(t.elements[2].frame == StampRect(x: 0.06, y: 0.36, width: 0.88, height: 0.30))
        #expect(t.elements[3].frame == StampRect(x: 0.06, y: 0.70, width: 0.88, height: 0.20))
        guard case .text(let name) = t.elements[2].content else { Issue.record("not text"); return }
        #expect(name.fontSize == 13 && name.bold && name.fitToFrame && name.fontFamily == nil)
        #expect(name.color == .navy && name.alignment == .left)
        #expect(DefaultTemplates.make(.ro).id != DefaultTemplates.make(.ro).id)
        #expect(DefaultTemplates.seedID(.ru) == "default-ru")
    }

    @Test func jsonShape() throws {
        let json = try #require(
            try JSONSerialization.jsonObject(with: JSONEncoder.stamp.encode(DefaultTemplates.make(.ro))) as? [String: Any])
        #expect(json["version"] as? Int == 1)
        #expect(json["canvas"] as? [String: Double] == ["width": 200, "height": 70])
        let frame = try #require((json["elements"] as? [[String: Any]])?.first)
        #expect(frame["type"] as? String == "shape")
        #expect(frame["kind"] as? String == "rectangle")
        #expect(frame["strokeColor"] as? String == "#1A3D7C")
        #expect(frame["frame"] as? [String: Double] == ["x": 0, "y": 0, "width": 1, "height": 1])
    }

    @Test func roundTripsAllElementKinds() throws {
        func el(_ y: Double, _ content: StampContent) -> StampElement {
            StampElement(id: UUID(), frame: StampRect(x: 0.1, y: y, width: 0.5, height: 0.2), opacity: 0.8, content: content)
        }
        var t = StampTemplate(
            version: 1, id: UUID(), name: "All", seedID: "default-ro", canvas: StampSize(width: 120, height: 50),
            elements: [
                el(0, .text(TextContent(text: "Șț {name}", fontFamily: "Helvetica", fontSize: 11, fitToFrame: false, bold: true, italic: true, color: StampColor(red: 0.2, green: 0.4, blue: 0.6), alignment: .center))),
                el(0.2, .image(ImageContent(fileName: "sig.png", mode: .fill))),
                el(0.4, .shape(ShapeContent(kind: .line, strokeColor: .black, strokeWidth: 2, fillColor: nil, cornerRadius: 0))),
                el(0.6, .qr(QRContent(text: "{serial}", color: .navy))),
            ], reason: "Sunt de acord", location: "Chișinău")
        t.seedID = nil
        let decoded = try JSONDecoder.stamp.decode(StampTemplate.self, from: JSONEncoder.stamp.encode(t))
        #expect(decoded == t)
    }

    @Test func colorHexParsing() throws {
        #expect(StampColor.navy.hex == "#1A3D7C")
        #expect(StampColor(hex: "#1a3d7c") == StampColor.navy)
        #expect(StampColor(hex: "1A3D7C") == nil)
        #expect(StampColor(hex: "#12345") == nil)
        #expect(StampColor(hex: "#GGGGGG") == nil)
    }

    @Test func languageFromLocalization() {
        #expect(StampLanguage(preferredLocalization: "ro") == .ro)
        #expect(StampLanguage(preferredLocalization: "ru") == .ru)
        #expect(StampLanguage(preferredLocalization: "de") == .en)
        #expect(StampLanguage(preferredLocalization: nil) == .en)
    }

    @Test func plainTextReadsTopToBottomThenLeftToRight() {
        func text(_ s: String, x: Double, y: Double) -> StampElement {
            StampElement(
                id: UUID(), frame: StampRect(x: x, y: y, width: 0.2, height: 0.2), opacity: 1,
                content: .text(TextContent(text: s, fontFamily: nil, fontSize: 9, fitToFrame: true, bold: false, italic: false, color: .black, alignment: .left)))
        }
        var t = StampTemplate(version: 1, id: UUID(), name: "n", seedID: nil, canvas: StampSize(width: 100, height: 100), elements: [text("c", x: 0.1, y: 0.5), text("b", x: 0.6, y: 0.1), text("a", x: 0.1, y: 0.1)], reason: nil, location: nil)
        #expect(t.plainText(data: .sample(date: d, timeZone: chisinau)) == "a\nb\nc")
        t.elements = []
        #expect(t.plainText(data: .sample(date: d, timeZone: chisinau)) == "")
    }
}
