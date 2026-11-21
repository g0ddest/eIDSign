import CoreGraphics
import CoreText
import Foundation

/// CoreText layout and drawing for text elements.
enum TextDrawing {
    static let minimumFontSize: CGFloat = 4
    static let fontSizeStep: CGFloat = 0.25
    /// Keeps absurd template values from producing absurd layouts.
    static let maximumFontSize: CGFloat = 1000

    static func font(for content: TextContent, size: CGFloat) -> CTFont {
        var base = CTFontCreateUIFontForLanguage(.system, size, nil) ?? CTFontCreateWithName("Helvetica" as CFString, size, nil)
        if let family = content.fontFamily, !family.isEmpty {
            let named = CTFontCreateWithName(family as CFString, size, nil)
            let matchedFamily = CTFontCopyFamilyName(named) as String
            let matchedFull = CTFontCopyFullName(named) as String
            // CTFontCreateWithName silently substitutes Helvetica for unknown names; only keep real matches.
            if matchedFamily.caseInsensitiveCompare(family) == .orderedSame
                || matchedFull.caseInsensitiveCompare(family) == .orderedSame
            {
                base = named
            }
        }
        var traits: CTFontSymbolicTraits = []
        if content.bold { traits.insert(.traitBold) }
        if content.italic { traits.insert(.traitItalic) }
        guard !traits.isEmpty else { return base }
        return CTFontCreateCopyWithSymbolicTraits(base, size, nil, traits, traits) ?? base
    }

    private static func framesetter(for content: TextContent, text: String, size: CGFloat) -> CTFramesetter {
        var alignment: CTTextAlignment
        switch content.alignment {
        case .left: alignment = .left
        case .center: alignment = .center
        case .right: alignment = .right
        }
        var lineBreak = CTLineBreakMode.byWordWrapping
        let style = withUnsafeMutablePointer(to: &alignment) { alignmentPointer in
            withUnsafeMutablePointer(to: &lineBreak) { breakPointer in
                let settings = [
                    CTParagraphStyleSetting(
                        spec: .alignment, valueSize: MemoryLayout<CTTextAlignment>.size, value: alignmentPointer),
                    CTParagraphStyleSetting(
                        spec: .lineBreakMode, valueSize: MemoryLayout<CTLineBreakMode>.size, value: breakPointer),
                ]
                return CTParagraphStyleCreate(settings, settings.count)
            }
        }
        var attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font(for: content, size: size),
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): content.color.cgColor,
            NSAttributedString.Key(kCTParagraphStyleAttributeName as String): style,
        ]
        if content.kerning == false { attributes[NSAttributedString.Key(kCTKernAttributeName as String)] = 0 }
        return CTFramesetterCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
    }

    /// `content.fontSize` itself when the wrapped text fits the frame at that size; otherwise the largest size on the
    /// 0.25 pt grid, from there down to 4 pt, that fits.
    /// Text height only grows with the size, so a binary search over the grid finds it.
    static func fittedFontSize(for content: TextContent, text: String, frameSize: CGSize) -> CGFloat {
        let maximum = CGFloat(content.fontSize).isFinite ? min(max(CGFloat(content.fontSize), 0), maximumFontSize) : 0
        guard content.fitToFrame else { return maximum }
        guard maximum > minimumFontSize else { return maximum }
        guard !text.isEmpty, frameSize.width > 0, frameSize.height > 0, frameSize.width.isFinite,
            frameSize.height.isFinite
        else { return minimumFontSize }

        func fits(_ size: CGFloat) -> Bool {
            let setter = framesetter(for: content, text: text, size: size)
            let measured = CTFramesetterSuggestFrameSizeWithConstraints(
                setter, CFRange(location: 0, length: 0), nil,
                CGSize(width: frameSize.width, height: .greatestFiniteMagnitude), nil)
            return measured.height <= frameSize.height + 0.01
        }
        if fits(maximum) { return maximum }
        let steps = Int(((maximum - minimumFontSize) / fontSizeStep).rounded(.down))
        if fits(minimumFontSize + CGFloat(steps) * fontSizeStep) { return minimumFontSize + CGFloat(steps) * fontSizeStep }
        var low = 0  // always assumed to fit (or the floor)
        var high = steps  // known not to fit
        while high - low > 1 {
            let middle = (low + high) / 2
            if fits(minimumFontSize + CGFloat(middle) * fontSizeStep) { low = middle } else { high = middle }
        }
        return minimumFontSize + CGFloat(low) * fontSizeStep
    }

    /// Draws `text` into `rect` (canvas units, y down, in an already flipped context), top aligned and clipped.
    static func draw(_ content: TextContent, text: String, in rect: CGRect, context: CGContext) {
        guard !text.isEmpty, rect.width > 0, rect.height > 0 else { return }
        let size = fittedFontSize(for: content, text: text, frameSize: rect.size)
        guard size > 0 else { return }
        context.saveGState()
        defer { context.restoreGState() }
        context.clip(to: rect)
        // CoreText expects y up: flip back locally, with the origin at the bottom left of the frame.
        context.translateBy(x: rect.minX, y: rect.maxY)
        context.scaleBy(x: 1, y: -1)
        let localRect = CGRect(x: 0, y: 0, width: rect.width, height: rect.height)
        let frame = CTFramesetterCreateFrame(
            framesetter(for: content, text: text, size: size), CFRange(location: 0, length: 0),
            CGPath(rect: localRect, transform: nil), nil)
        context.textMatrix = .identity
        CTFrameDraw(frame, context)
    }
}
