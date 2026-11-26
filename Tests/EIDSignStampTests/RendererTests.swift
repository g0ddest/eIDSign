import CoreGraphics
import CoreImage
import Foundation
import Testing

@testable import EIDSignStamp

@Suite struct RendererTests {
    private let data = StampData.sample(date: StampTestEnv.d, timeZone: StampTestEnv.chisinau)

    private func render(
        _ template: StampTemplate, width: Int, images: [String: CGImage] = [:], opaque: Bool = false
    ) -> CGImage {
        let height = Int((Double(width) * template.canvas.height / template.canvas.width).rounded())
        return StampRenderer.render(
            template, images: images, data: data, pixelSize: CGSize(width: width, height: height), opaque: opaque)
    }

    private func element(
        _ content: StampContent, x: Double = 0, y: Double = 0, w: Double = 1, h: Double = 1, opacity: Double = 1
    ) -> StampElement {
        StampElement(frame: StampRect(x: x, y: y, width: w, height: h), opacity: opacity, content: content)
    }

    private func canvasTemplate(side: Double = 70, _ elements: [StampElement]) -> StampTemplate {
        var t = StampTestEnv.template(name: "t", elements: elements)
        t.canvas = StampSize(width: side, height: side)
        return t
    }

    private func solid(red: Double, width: Int, height: Int) -> CGImage {
        let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(srgbRed: red, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()!
    }

    @Test func pixelSizeFor300dpi() {
        #expect(StampRenderer.pixelSize(forPoints: CGSize(width: 200, height: 70)) == CGSize(width: 834, height: 292))
        let big = StampRenderer.pixelSize(forPoints: CGSize(width: 3000, height: 1000))
        #expect(big.width == 8192)
        #expect(abs(big.height - 2731) <= 1)
    }

    @Test func pixelSizeCopesWithDegenerateInput() {
        let zero = StampRenderer.pixelSize(forPoints: CGSize(width: 0, height: 0))
        #expect(zero.width >= 1 && zero.height >= 1)
        let negative = StampRenderer.pixelSize(forPoints: CGSize(width: -5, height: 10))
        #expect(negative.width >= 1 && negative.height >= 1)
    }

    @Test func transparentCornersByDefault() {
        let image = render(DefaultTemplates.make(.ro), width: 600)
        #expect(image.width == 600 && image.height == 210)
        #expect(StampTestEnv.alpha(image, x: 0, y: 0) == 0)
        let edge = StampTestEnv.pixel(image, x: 300, y: 2)
        #expect(edge.a > 200)
        #expect(abs(Int(edge.r) - 0x1A) <= 8 && abs(Int(edge.g) - 0x3D) <= 8 && abs(Int(edge.b) - 0x7C) <= 8)
    }

    @Test func opaqueHasNoAlpha() {
        let image = render(DefaultTemplates.make(.ro), width: 600, opaque: true)
        #expect([.none, .noneSkipLast, .noneSkipFirst].contains(image.alphaInfo))
        let corner = StampTestEnv.pixel(image, x: 0, y: 0)
        #expect(corner.r == 255 && corner.g == 255 && corner.b == 255)
    }

    @Test func textInkStaysInsideElements() {
        let template = DefaultTemplates.make(.ro)
        let image = render(template, width: 600)
        let bitmap = StampTestEnv.bitmap(image)
        let scale = 600.0 / template.canvas.width
        let textFrames: [CGRect] = template.elements.compactMap { element in
            guard case .text = element.content else { return nil }
            let f = element.frame
            return CGRect(
                x: f.x * template.canvas.width * scale, y: f.y * template.canvas.height * scale,
                width: f.width * template.canvas.width * scale, height: f.height * template.canvas.height * scale
            ).insetBy(dx: -1, dy: -1)
        }
        var stray = 0
        var textInk = 0
        for y in 0..<bitmap.height {
            for x in 0..<bitmap.width where bitmap.bytes[(y * bitmap.width + x) * 4 + 3] > 0 {
                let inBand = x < 8 || y < 8 || x >= bitmap.width - 8 || y >= bitmap.height - 8
                let point = CGPoint(x: Double(x) + 0.5, y: Double(y) + 0.5)
                if textFrames.contains(where: { $0.contains(point) }) { textInk += 1 }
                if !inBand && !textFrames.contains(where: { $0.contains(point) }) { stray += 1 }
            }
        }
        #expect(stray == 0)
        #expect(textInk > 100)
    }

    @Test func scalesUniformly() {
        func leftStroke(_ width: Int) -> Int {
            let image = render(DefaultTemplates.make(.ro), width: width)
            let y = image.height / 2
            // Count opaque pixels from the left edge along the middle row (the text frame starts at 6 % so the
            // stroke is the only ink in the first pixels).
            var count = 0
            for x in 0..<(width / 10) where StampTestEnv.alpha(image, x: x, y: y) > 127 { count += 1 }
            return count
        }
        let small = leftStroke(200)
        let large = leftStroke(600)
        #expect(abs(large - 3 * small) <= 1)
        #expect(small >= 1)
    }

    @Test func fitToFrameShrinksLongNames() {
        let name = TextContent(
            text: "{name}", fontFamily: nil, fontSize: 13, fitToFrame: true, bold: true, italic: false, color: .navy,
            alignment: .left)
        #expect(
            StampRenderer.fittedFontSize(
                for: name, text: "Ion Popescu-Ștefănescu-Țurcanu Cristina-Ecaterina",
                frameSize: CGSize(width: 176, height: 21)) < 13)
        #expect(
            StampRenderer.fittedFontSize(for: name, text: "Ion Popescu", frameSize: CGSize(width: 176, height: 21))
                == 13)
    }

    @Test func fittedFontSizeIsBounded() {
        let content = TextContent(text: "x", fontSize: 13, fitToFrame: true)
        let tiny = StampRenderer.fittedFontSize(
            for: content, text: String(repeating: "word ", count: 500), frameSize: CGSize(width: 20, height: 5))
        #expect(tiny == 4)
        let degenerate = StampRenderer.fittedFontSize(for: content, text: "x", frameSize: CGSize(width: 0, height: -3))
        #expect(degenerate == 4)
        let step = StampRenderer.fittedFontSize(
            for: content, text: "Ion Popescu-Ștefănescu-Țurcanu", frameSize: CGSize(width: 120, height: 21))
        #expect((step * 4).rounded() == step * 4)
    }

    @Test func qrDecodesToSubstitutedText() throws {
        let qr = element(.qr(QRContent(text: "{name} · {date} {time}")))
        let image = render(canvasTemplate([qr]), width: 420)
        #expect(image.width == 420)
        let detector = try #require(
            CIDetector(ofType: CIDetectorTypeQRCode, context: nil, options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]))
        let features = detector.features(in: CIImage(cgImage: image))
        let message = (features.first as? CIQRCodeFeature)?.messageString
        #expect(message == "Ion Popescu · 2026.11.20 12:00")
    }

    @Test func qrTooLongDrawsNothing() {
        let qr = element(.qr(QRContent(text: String(repeating: "A", count: 5000))))
        let image = render(canvasTemplate([qr]), width: 420)
        #expect(StampTestEnv.inkRect(image) == nil)
    }

    @Test func imageFitAndFill() {
        let red = solid(red: 1, width: 2, height: 1)
        func template(_ mode: ImageFitMode) -> StampTemplate {
            canvasTemplate([element(.image(ImageContent(fileName: "a.png", mode: mode)))])
        }
        let fit = render(template(.fit), width: 400, images: ["a.png": red])
        #expect(StampTestEnv.alpha(fit, x: 200, y: 20) == 0)  // top quarter is empty
        #expect(StampTestEnv.alpha(fit, x: 200, y: 380) == 0)
        let center = StampTestEnv.pixel(fit, x: 200, y: 200)
        #expect(center.a == 255 && center.r > 240 && center.g < 15)
        let fill = render(template(.fill), width: 400, images: ["a.png": red])
        for (x, y) in [(2, 2), (397, 2), (2, 397), (397, 397), (200, 20)] {
            let p = StampTestEnv.pixel(fill, x: x, y: y)
            #expect(p.a == 255 && p.r > 240)
        }
    }

    @Test func imageIsNotUpsideDown() {
        // Top half blue, bottom half red, drawn into a square frame: the top of the output must stay blue.
        let context = CGContext(
            data: nil, width: 2, height: 2, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 2, height: 1))  // CG origin is bottom left: red is the bottom row
        context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 1, width: 2, height: 1))
        let image = context.makeImage()!
        let t = canvasTemplate([element(.image(ImageContent(fileName: "a", mode: .fit)))])
        let out = render(t, width: 100, images: ["a": image])
        #expect(StampTestEnv.pixel(out, x: 50, y: 10).b > 240)
        #expect(StampTestEnv.pixel(out, x: 50, y: 90).r > 240)
    }

    @Test func elementOpacity() {
        let fill = ShapeContent(kind: .rectangle, fillColor: .navy)
        let image = render(canvasTemplate([element(.shape(fill), opacity: 0.5)]), width: 100)
        let a = Int(StampTestEnv.alpha(image, x: 50, y: 50))
        #expect(abs(a - 128) <= 3)
    }

    @Test func missingImageIsSkipped() {
        let image = render(canvasTemplate([element(.image(ImageContent(fileName: "gone.png", mode: .fit)))]), width: 100)
        #expect(StampTestEnv.inkRect(image) == nil)
    }

    @Test func nonLatinTextRenders() {
        let text = TextContent(text: "Ș ț î Ж", fontSize: 20, fitToFrame: false)
        let image = render(canvasTemplate([element(.text(text))]), width: 280)
        #expect(StampTestEnv.inkRect(image) != nil)
    }

    @Test func textIsTopAlignedAndUpright() {
        let text = TextContent(text: "Hg", fontSize: 20, fitToFrame: false)
        let image = render(canvasTemplate([element(.text(text), h: 1)]), width: 70)
        let ink = StampTestEnv.inkRect(image)
        #expect(ink != nil)
        #expect((ink?.minY ?? 99) < 10)
        #expect((ink?.maxY ?? 99) < 35)
    }

    @Test func lineRunsAlongLongSide() {
        let line = ShapeContent(kind: .line, strokeColor: .black, strokeWidth: 2)
        let image = render(canvasTemplate([element(.shape(line), x: 0, y: 0.4, w: 1, h: 0.2)]), width: 140)
        #expect(StampTestEnv.alpha(image, x: 70, y: 70) == 255)
        #expect(StampTestEnv.alpha(image, x: 2, y: 70) == 255)
        #expect(StampTestEnv.alpha(image, x: 70, y: 50) == 0)
    }

    @Test func negativeOrNonFiniteFramesDrawNothing() {
        let fill = StampContent.shape(ShapeContent(kind: .rectangle, fillColor: .navy))
        let line = StampContent.shape(ShapeContent(kind: .line, strokeColor: .black, strokeWidth: 4))
        let text = StampContent.text(TextContent(text: "Hg", fontSize: 20, fitToFrame: false))
        let qr = StampContent.qr(QRContent(text: "x"))
        let img = StampContent.image(ImageContent(fileName: "a", mode: .fill))
        let red = solid(red: 1, width: 2, height: 2)
        let frames: [(Double, Double, Double, Double)] = [
            (0.5, 0, -0.2, 1), (0.5, 0.5, 0.4, -0.4), (0.5, 0.5, -0.4, -0.4), (0, 0, .nan, 1), (0, 0, 1, .infinity),
        ]
        for content in [fill, text, qr, img, line] {
            for (x, y, w, h) in frames {
                let image = render(
                    canvasTemplate([element(content, x: x, y: y, w: w, h: h)]), width: 100, images: ["a": red])
                #expect(StampTestEnv.inkRect(image) == nil, "\(content) frame \((x, y, w, h))")
            }
        }
        // A line with a negative width draws nothing, while a zero-height line is still a line.
        let negativeLine = render(canvasTemplate([element(line, x: 0.5, y: 0.5, w: -0.4, h: 0)]), width: 100)
        #expect(StampTestEnv.inkRect(negativeLine) == nil)
        let flatLine = render(canvasTemplate([element(line, x: 0, y: 0.5, w: 1, h: 0)]), width: 100)
        #expect(StampTestEnv.inkRect(flatLine) != nil)
    }

    @Test func oddTemplatesNeverCrash() {
        let weird: [StampElement] = [
            element(.text(TextContent(text: "x", fontSize: 12)), w: 0, h: 0),
            element(.text(TextContent(text: "x", fontSize: 12)), w: -1, h: -1),
            element(.text(TextContent(text: "", fontSize: 12))),
            element(.text(TextContent(text: "x", fontFamily: "No Such Font Family", fontSize: 12, bold: true, italic: true))),
            element(.text(TextContent(text: "x", fontSize: -5, fitToFrame: false))),
            element(.text(TextContent(text: "x", fontSize: 1e9, fitToFrame: true))),
            element(.shape(ShapeContent(kind: .rectangle, strokeColor: .navy, strokeWidth: 500, cornerRadius: 900))),
            element(.shape(ShapeContent(kind: .line, strokeColor: .navy, strokeWidth: -3)), w: 0, h: 0),
            element(.shape(ShapeContent(kind: .rectangle, fillColor: .navy)), opacity: 5),
            element(.shape(ShapeContent(kind: .rectangle, fillColor: .navy)), opacity: -2),
            element(.shape(ShapeContent(kind: .rectangle, fillColor: .navy)), x: .nan, y: .infinity),
            element(.qr(QRContent(text: "")), w: 0),
            element(.qr(QRContent(text: String(repeating: "Ж", count: 3000)))),
            element(.image(ImageContent(fileName: "missing", mode: .fill)), w: -1),
        ]
        var t = canvasTemplate(weird)
        _ = render(t, width: 100)
        t.canvas = StampSize(width: 0, height: 0)
        _ = StampRenderer.render(t, images: [:], data: data, pixelSize: CGSize(width: 0, height: 0), opaque: true)
        _ = StampRenderer.render(t, images: [:], data: data, pixelSize: CGSize(width: 50, height: 50), opaque: false)
        t.canvas = StampSize(width: -10, height: 20)
        _ = StampRenderer.render(t, images: [:], data: data, pixelSize: CGSize(width: 50, height: 50), opaque: false)
    }

    // MARK: MoldSign look

    @Test func exactMaximumSizeIsKeptWhenItFits() {
        let content = TextContent(text: "Ab", fontSize: 7.8, fitToFrame: true)
        #expect(StampRenderer.fittedFontSize(for: content, text: "Ab", frameSize: CGSize(width: 100, height: 20)) == 7.8)
        let shrunk = StampRenderer.fittedFontSize(
            for: content, text: String(repeating: "Ab ", count: 40), frameSize: CGSize(width: 100, height: 20))
        #expect(shrunk < 7.8 && (shrunk * 4).rounded() == shrunk * 4)
    }

    private func inkWidth(_ content: TextContent) -> Int {
        let element = element(.text(content))
        let image = render(canvasTemplate(side: 100, [element]), width: 400)
        return Int(StampTestEnv.inkRect(image)?.width ?? 0)
    }

    @Test func kerningCanBeSwitchedOff() throws {
        let on = TextContent(text: "AVAVAV", fontFamily: "Times New Roman", fontSize: 20, fitToFrame: false)
        var off = on
        off.kerning = false
        #expect(inkWidth(off) > inkWidth(on))

        let json = Data(
            ##"{"text":"x","fontSize":9,"fitToFrame":true,"bold":false,"italic":false,"color":"#000000","alignment":"left"}"##.utf8)
        #expect(try JSONDecoder.stamp.decode(TextContent.self, from: json).kerning == nil)
    }

    /// `onlyLine1`: just the text block, cut down to its first line ("Digitally signed by {name}"), with the block's
    /// frame, font, fit and line height.
    private func moldSignTemplate(onlyLine1: Bool = false) -> StampTemplate {
        var template = DefaultTemplates.makeMoldSign()
        if onlyLine1 {
            var block = template.elements[1]
            if case .text(var content) = block.content {
                content.text = String(content.text.prefix { $0 != "\n" })
                block.content = .text(content)
            }
            template.elements = [block]
        }
        return template
    }

    @Test func moldSignIsOneTextBlock() {
        let template = DefaultTemplates.makeMoldSign()
        #expect(template.elements.count == 4)
        guard case .text(let block) = template.elements[1].content else { Issue.record("not text"); return }
        #expect(block.text == "Digitally signed by {name}\nDate: {date} {time}:{seconds} {zone}\nReason: {reason}\nLocation: {location}")
        #expect(block.fontFamily == "Times New Roman" && block.fontSize == 7.8 && block.lineHeight == 9.5)
        #expect(block.fitToFrame && block.kerning == false && block.color == .black)
    }

    @Test func moldSignPlainText() {
        let data = StampData(
            name: "Ion Popescu", issuer: "", serial: "", idnp: "", reason: "MoldSign Signature", location: "Moldova",
            date: Date(timeIntervalSince1970: 1_795_262_709), timeZone: StampTestEnv.chisinau)
        #expect(
            moldSignTemplate().plainText(data: data)
                == """
                Digitally signed by Ion Popescu
                Date: 2026.11.21 14:05:09 EET
                Reason: MoldSign Signature
                Location: Moldova
                MOLDOVA EUROPEANĂ
                """)
    }

    @Test func moldSignFirstLineStartsAtTheITextOffset() {
        // iText puts the ink 3.83 pt below the top edge.
        let template = moldSignTemplate(onlyLine1: true)
        let image = render(template, width: 1176)   // 6 px per pt
        let top = (StampTestEnv.inkRect(image)?.minY ?? 0) / 6
        #expect(top >= 3.8 && top <= 4.1, "ink starts \(top) pt from the top")
    }

    @Test func aVeryLongNameShrinksInsteadOfVanishing() {
        let long = StampData(
            name: String(repeating: "Popescu-Ștefănescu ", count: 4), issuer: "", serial: "", idnp: "", reason: "",
            location: "", date: StampTestEnv.d, timeZone: StampTestEnv.chisinau)
        let template = moldSignTemplate(onlyLine1: true)
        let image = StampRenderer.render(
            template, images: [:], data: long, pixelSize: CGSize(width: 1176, height: 336), opaque: false)
        let ink = StampTestEnv.inkRect(image)
        #expect(ink != nil)
        // Line 1's row of the block: x 2...194 pt, y 2.38...11.88 pt.
        #expect((ink?.minX ?? 0) >= 2 * 6 - 1 && (ink?.maxX ?? 9999) <= 194 * 6 + 1)
        #expect((ink?.minY ?? 0) >= 2.38 * 6 - 1 && (ink?.maxY ?? 9999) <= 11.88 * 6 + 1)
    }
}
