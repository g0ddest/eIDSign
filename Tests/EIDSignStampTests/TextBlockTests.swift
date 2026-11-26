import CoreGraphics
import Foundation
import Testing

@testable import EIDSignStamp

@Suite struct TextBlockTests {
    private let data = StampData.sample(date: StampTestEnv.d, timeZone: StampTestEnv.chisinau)
    /// 6 px per pt for MoldSign's 196 x 56 pt canvas.
    private let moldSignPixels = CGSize(width: 1176, height: 336)

    private func data(name: String = "Ion Popescu", reason: String, location: String) -> StampData {
        var d = data
        d.name = name
        d.reason = reason
        d.location = location
        return d
    }

    private func textTemplate(_ content: TextContent, frame: StampRect, canvas: StampSize = StampSize(width: 196, height: 56))
        -> StampTemplate
    {
        var t = StampTestEnv.template(name: "t", elements: [StampElement(frame: frame, content: .text(content))])
        t.canvas = canvas
        return t
    }

    private func render(_ template: StampTemplate, data: StampData, images: [String: CGImage] = [:]) -> CGImage {
        let height = (moldSignPixels.width * template.canvas.height / template.canvas.width).rounded()
        return StampRenderer.render(
            template, images: images, data: data, pixelSize: CGSize(width: moldSignPixels.width, height: height),
            opaque: false)
    }

    /// The four-line MoldSign stamp as it was seeded before text blocks.
    private func fourLineMoldSign() throws -> StampTemplate {
        let url = try #require(Bundle.module.url(forResource: "moldsign-four-lines", withExtension: "json", subdirectory: "Fixtures"))
        return try JSONDecoder.stamp.decode(StampTemplate.self, from: Data(contentsOf: url))
    }

    /// Only the text elements of `template` (no emblem, box or slogan), excluding the slogan.
    private func linesOnly(_ template: StampTemplate) -> StampTemplate {
        var t = template
        t.elements = t.elements.filter {
            guard case .text(let content) = $0.content else { return false }
            return content.text != "MOLDOVA EUROPEANĂ"
        }
        return t
    }

    // MARK: Line height

    @Test func lineHeightSetsPitch() throws {
        var content = TextContent(text: "Digitally signed by Ion\nDate: 2026", fontFamily: "Times New Roman", fontSize: 7.8)
        content.lineHeight = 9.5
        for fit in [false, true] {
            content.fitToFrame = fit
            let baselines = TextDrawing.baselines(for: content, text: content.text, frameSize: CGSize(width: 192, height: 38))
            #expect(baselines.count == 2)
            #expect(abs(baselines[1] - baselines[0] - 9.5) <= 0.01, "fit \(fit): \(baselines)")
        }
        // Without lineHeight CoreText's own pitch applies (about 9 pt for Times New Roman 7.8).
        content.lineHeight = nil
        let natural = TextDrawing.baselines(for: content, text: content.text, frameSize: CGSize(width: 192, height: 38))
        #expect(natural.count == 2 && abs(natural[1] - natural[0] - 9.5) > 0.2)

        let json = Data(
            ##"{"text":"x","fontSize":9,"fitToFrame":true,"bold":false,"italic":false,"color":"#000000","alignment":"left"}"##.utf8)
        #expect(try JSONDecoder.stamp.decode(TextContent.self, from: json).lineHeight == nil)
        var withHeight = try JSONDecoder.stamp.decode(TextContent.self, from: json)
        withHeight.lineHeight = 9.5
        let roundTrip = try JSONDecoder.stamp.decode(TextContent.self, from: JSONEncoder.stamp.encode(withHeight))
        #expect(roundTrip.lineHeight == 9.5)
        #expect(!String(decoding: try JSONEncoder.stamp.encode(roundTrip.with(lineHeight: nil)), as: UTF8.self).contains("lineHeight"))
    }

    // MARK: Collapsing lines

    @Test func emptyPlaceholderLineCollapses() {
        let block = TextContent(
            text: "Signed by {name}\nReason: {reason}\nLocation: {location}\nMOLDOVA", fontFamily: "Times New Roman",
            fontSize: 7.8, fitToFrame: false, color: .black)
        let frame = StampRect(x: 0.05, y: 0.05, width: 0.9, height: 0.9)
        let t = textTemplate(block, frame: frame)
        let noReason = data(reason: "", location: "Moldova")
        #expect(t.plainText(data: noReason) == "Signed by Ion Popescu\nLocation: Moldova\nMOLDOVA")

        // Drawn as if the Reason line was never there: "Location" takes the second row.
        let collapsed = render(t, data: noReason)
        let without = render(
            textTemplate(block.with(text: "Signed by {name}\nLocation: {location}\nMOLDOVA"), frame: frame), data: noReason)
        #expect(StampTestEnv.bitmap(collapsed).bytes == StampTestEnv.bitmap(without).bytes)
        let full = StampTestEnv.inkBands(render(t, data: data(reason: "Test", location: "Moldova")))
        let bands = StampTestEnv.inkBands(collapsed)
        #expect(full.count == 4 && bands.count == 3)
        if full.count == 4, bands.count == 3 {
            // "Reason: Test" and "Location: Moldova" sit on the baseline (no descenders): their bottoms give the pitch.
            let pitch = full[2].bottom - full[1].bottom
            #expect(bands[1].top == full[2].top - pitch && bands[1].bottom == full[1].bottom)
            #expect(bands[1].left == full[2].left && bands[1].right == full[2].right)
        }

        // Both empty: only the line without placeholders and the name line stay.
        #expect(t.plainText(data: data(reason: "", location: "")) == "Signed by Ion Popescu\nMOLDOVA")
        // One non-empty placeholder keeps the whole line.
        let date = textTemplate(block.with(text: "Date: {date} {reason}"), frame: frame)
        #expect(date.plainText(data: data(reason: "", location: "")) == "Date: 2026.11.20 ")
        // Unknown braces are not placeholders: alone they never collapse, and they do not keep a line whose known
        // placeholders are all empty.
        let literal = textTemplate(block.with(text: "{nope}\n{nope}{reason}"), frame: frame)
        #expect(literal.plainText(data: data(reason: "", location: "")) == "{nope}")
    }

    @Test func singleLineElementCollapses() {
        let reason = TextContent(text: "Reason: {reason}", fontFamily: "Times New Roman", fontSize: 7.8, color: .black)
        let t = textTemplate(reason, frame: StampRect(x: 0, y: 0, width: 1, height: 0.5))
        #expect(StampTestEnv.inkRect(render(t, data: data(reason: "", location: ""))) == nil)
        #expect(t.plainText(data: data(reason: "", location: "")) == "")
        #expect(StampTestEnv.inkRect(render(t, data: data(reason: "Test", location: ""))) != nil)
        // A text with no placeholders never collapses, even an empty one.
        let plain = textTemplate(reason.with(text: ""), frame: StampRect(x: 0, y: 0, width: 1, height: 0.5))
        #expect(plain.plainText(data: data) == "")
    }

    @Test func perLineFitWithLineHeight() {
        let block = DefaultTemplates.makeMoldSign().elements[1]
        guard case .text(let content) = block.content else { Issue.record("not text"); return }
        #expect(content.lineHeight == 9.5 && content.fitToFrame)
        let t = textTemplate(content, frame: block.frame)
        let longName = String(repeating: "Popescu-Ștefănescu ", count: 3) + "Ion"
        #expect(longName.count == 60)
        let normal = StampTestEnv.inkBands(render(t, data: data(reason: "Test", location: "Moldova")))
        let long = StampTestEnv.inkBands(render(t, data: data(name: longName, reason: "Test", location: "Moldova")))
        #expect(normal.count == 4 && long.count == 4)
        guard normal.count == 4, long.count == 4 else { return }
        // The first line shrinks to fit the 192 pt frame; it keeps its baseline, so only its top comes down.
        #expect(long[0].bottom - long[0].top < normal[0].bottom - normal[0].top)
        #expect(long[0].left >= 2 * 6 - 1 && long[0].right <= 194 * 6 + 1)
        #expect(long[0].right - long[0].left > normal[0].right - normal[0].left)
        // The other lines stay at 7.8 pt, in place.
        for index in 1...3 {
            #expect(long[index].top == normal[index].top && long[index].bottom == normal[index].bottom)
            #expect(long[index].left == normal[index].left && long[index].right == normal[index].right)
        }
    }

    // MARK: MoldSign as one block

    @Test func moldSignLookUnchanged() throws {
        let old = try fourLineMoldSign()
        let new = DefaultTemplates.makeMoldSign()
        #expect(old.elements.count == 7 && new.elements.count == 4)
        let values = data(reason: new.reason ?? "", location: new.location ?? "")

        // Text lines: the top and bottom inked rows and the left edge of each line agree within a pixel.
        let oldLines = StampTestEnv.inkBands(render(linesOnly(old), data: values))
        let newLines = StampTestEnv.inkBands(render(linesOnly(new), data: values))
        #expect(oldLines.count == 4 && newLines.count == 4)
        for (o, n) in zip(oldLines, newLines) {
            #expect(abs(o.top - n.top) <= 1 && abs(o.bottom - n.bottom) <= 1 && abs(o.left - n.left) <= 1, "\(o) vs \(n)")
        }

        // Emblem, box and slogan: the same pixels away from the four lines (right of 130 pt or below 40 pt).
        let images = [DefaultTemplates.moldSignImageName: StampTestEnv.moldSignEmblem]
        let oldFull = StampTestEnv.bitmap(render(old, data: values, images: images))
        let newFull = StampTestEnv.bitmap(render(new, data: values, images: images))
        var differing = 0
        for y in 0..<oldFull.height {
            for x in 0..<oldFull.width where x >= 130 * 6 || y >= 40 * 6 {
                let i = (y * oldFull.width + x) * 4
                if oldFull.bytes[i..<i + 4] != newFull.bytes[i..<i + 4] { differing += 1 }
            }
        }
        #expect(differing == 0)
        #expect(new.plainText(data: values) == old.plainText(data: values))
    }

    @Test func moldSignReasonOmittedClosesUp() {
        let t = DefaultTemplates.makeMoldSign()
        let withReason = data(reason: "eIDSign Signature", location: "Moldova")
        let noReason = data(reason: "", location: "Moldova")
        let full = StampTestEnv.inkBands(render(linesOnly(t), data: withReason))
        let closed = StampTestEnv.inkBands(render(linesOnly(t), data: noReason))
        #expect(full.count == 4 && closed.count == 3)
        guard full.count == 4, closed.count == 3 else { return }
        // "Location: Moldova" sits one 9.5 pt row (57 px) higher: where "Reason: …" was.
        #expect(abs(closed[2].top - (full[3].top - 57)) <= 1 && abs(closed[2].bottom - (full[3].bottom - 57)) <= 1)
        #expect(closed[2].left == full[3].left && closed[2].right == full[3].right)
        #expect(closed[0] == full[0] && closed[1] == full[1])

        // The box and the slogan stay where they were.
        let images = [DefaultTemplates.moldSignImageName: StampTestEnv.moldSignEmblem]
        let a = StampTestEnv.bitmap(render(t, data: withReason, images: images))
        let b = StampTestEnv.bitmap(render(t, data: noReason, images: images))
        let from = 40 * 6 * a.width * 4
        #expect(a.bytes[from...] == b.bytes[from...])
        #expect(t.plainText(data: noReason) == "Digitally signed by Ion Popescu\nDate: 2026.11.20 12:00:00 EET\nLocation: Moldova\nMOLDOVA EUROPEANĂ")
    }

    // MARK: Overflow and fonts

    @Test func textOverflowDetected() {
        var content = TextContent(text: "Reason: {reason}", fontFamily: "Times New Roman", fontSize: 7.8, fitToFrame: false)
        let short = StampRect(x: 0, y: 0, width: 1, height: 5.0 / 56)
        var t = textTemplate(content, frame: short)
        let id = t.elements[0].id
        let values = data(reason: "Test", location: "")
        #expect(t.textOverflowIDs(data: values) == [id])
        // A collapsed line has nothing to overflow.
        #expect(t.textOverflowIDs(data: data(reason: "", location: "")).isEmpty)
        // Fit on shrinks instead (to 4 pt, which fits 5 pt)...
        content.fitToFrame = true
        t.elements[0].content = .text(content)
        #expect(t.textOverflowIDs(data: values).isEmpty)
        // ...but not below 4 pt: text that does not fit even then is flagged too.
        t.elements[0].content = .text(content.with(text: String(repeating: "word ", count: 300)))
        #expect(t.textOverflowIDs(data: values) == [id])
        t.elements[0].content = .text(content)
        // A frame that holds the line, and a block with lineHeight whose last line falls below the frame.
        content.fitToFrame = false
        t.elements[0].content = .text(content)
        t.elements[0].frame = StampRect(x: 0, y: 0, width: 1, height: 12.0 / 56)
        #expect(t.textOverflowIDs(data: values).isEmpty)
        content.text = "one\ntwo"
        content.lineHeight = 9.5
        t.elements[0].content = .text(content)
        #expect(t.textOverflowIDs(data: values) == [id])
        // The built-in MoldSign fits with ordinary data. Its block is fit on with a fixed pitch: shortened to 30 pt,
        // "Location" falls below the frame and is not drawn, so the block is flagged.
        var moldSign = DefaultTemplates.makeMoldSign()
        let full = data(reason: "eIDSign Signature", location: "Moldova")
        #expect(moldSign.textOverflowIDs(data: full).isEmpty)
        moldSign.elements[1].frame.height = 30.0 / 56
        #expect(moldSign.textOverflowIDs(data: full) == [moldSign.elements[1].id])
        let lines = StampTestEnv.inkBands(render(linesOnly(moldSign), data: full))
        #expect(lines.count == 3)
        // Without a reason only three lines remain, and they fit.
        #expect(moldSign.textOverflowIDs(data: data(reason: "", location: "Moldova")).isEmpty)
    }

    @Test func missingFontIsAProblem() throws {
        let store = TemplateStore(directory: StampTestEnv.tmpDir())
        func text(_ family: String?) -> StampElement {
            StampElement(
                frame: StampRect(x: 0, y: 0, width: 1, height: 1),
                content: .text(TextContent(text: "x", fontFamily: family, fontSize: 9)))
        }
        let t = StampTestEnv.template(
            name: "t",
            elements: [text("NoSuchFont"), text("Times New Roman"), text("Times New Roman Bold"), text(nil), text("NoSuchFont")])
        try store.save(t)
        let loaded = try #require(store.load().templates.first)
        #expect(loaded.problems == [.missingFont("NoSuchFont")])
    }

    // MARK: QR

    @Test func qrQuietZoneAndWholeModules() throws {
        let text = "{name} · {date} {time}"
        let qr = StampElement(frame: StampRect(x: 0, y: 0, width: 1, height: 1), content: .qr(QRContent(text: text)))
        var t = StampTestEnv.template(name: "t", elements: [qr])
        t.canvas = StampSize(width: 70, height: 70)
        let image = StampRenderer.render(t, images: [:], data: data, pixelSize: CGSize(width: 101, height: 101), opaque: false)
        let code = try #require(QRDrawing.codeImage(text: Placeholders.substitute(text, data: data), color: .black))
        let codeBitmap = StampTestEnv.bitmap(code)
        let bitmap = StampTestEnv.bitmap(image)
        func dark(_ x: Int, _ y: Int) -> Bool { bitmap.bytes[(y * bitmap.width + x) * 4] < 128 }

        let ink = try #require(darkRect(bitmap))
        // The code image is the bare symbol, one pixel per module: 17 + 4 x version modules a side.
        let modules = code.width
        #expect(code.height == modules && (modules - 17) % 4 == 0)
        #expect(Int(ink.width) % modules == 0 && Int(ink.height) == Int(ink.width))
        let m = Int(ink.width) / modules
        #expect(m >= 1)
        // Quiet zone of at least four modules, white, on every side; the leftover split evenly (within a pixel).
        let (left, top) = (Int(ink.minX), Int(ink.minY))
        let right = bitmap.width - Int(ink.maxX)
        let bottom = bitmap.height - Int(ink.maxY)
        #expect(min(left, top, right, bottom) >= 4 * m)
        #expect(abs(left - right) <= 1 && abs(top - bottom) <= 1)
        // Every pixel is pure white or pure black, and each module is m x m pixels matching the code.
        for y in 0..<bitmap.height {
            for x in 0..<bitmap.width {
                let i = (y * bitmap.width + x) * 4
                let (r, g, b, a) = (bitmap.bytes[i], bitmap.bytes[i + 1], bitmap.bytes[i + 2], bitmap.bytes[i + 3])
                #expect(a == 255 && r == g && g == b && (r == 0 || r == 255), "pixel \(x), \(y)")
                let inCode = ink.contains(CGPoint(x: Double(x) + 0.5, y: Double(y) + 0.5))
                if !inCode {
                    #expect(!dark(x, y))
                    continue
                }
                let (mx, my) = ((x - left) / m, (y - top) / m)
                let expected = codeBitmap.bytes[(my * codeBitmap.width + mx) * 4] < 128
                #expect(dark(x, y) == expected, "pixel \(x), \(y)")
            }
        }
    }

    /// The bounding box of the dark pixels.
    private func darkRect(_ bitmap: (bytes: [UInt8], width: Int, height: Int)) -> CGRect? {
        var minX = Int.max, minY = Int.max, maxX = -1, maxY = -1
        for y in 0..<bitmap.height {
            for x in 0..<bitmap.width where bitmap.bytes[(y * bitmap.width + x) * 4] < 128 {
                minX = min(minX, x); maxX = max(maxX, x)
                minY = min(minY, y); maxY = max(maxY, y)
            }
        }
        guard maxX >= 0 else { return nil }
        return CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
    }
}

private extension TextContent {
    func with(text: String) -> TextContent {
        var copy = self
        copy.text = text
        return copy
    }

    func with(lineHeight: Double?) -> TextContent {
        var copy = self
        copy.lineHeight = lineHeight
        return copy
    }
}
