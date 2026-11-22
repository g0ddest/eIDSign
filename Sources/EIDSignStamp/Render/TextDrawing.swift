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
        if let family = content.fontFamily, let named = installedFont(family, size: size) { base = named }
        var traits: CTFontSymbolicTraits = []
        if content.bold { traits.insert(.traitBold) }
        if content.italic { traits.insert(.traitItalic) }
        guard !traits.isEmpty else { return base }
        return CTFontCreateCopyWithSymbolicTraits(base, size, nil, traits, traits) ?? base
    }

    /// Whether `family` names an installed font by family name or full name (S8).
    static func isInstalled(_ family: String) -> Bool { installedFont(family, size: 12) != nil }

    /// CTFontCreateWithName silently substitutes Helvetica for unknown names; only real matches count.
    private static func installedFont(_ family: String, size: CGFloat) -> CTFont? {
        guard !family.isEmpty else { return nil }
        let named = CTFontCreateWithName(family as CFString, size, nil)
        let matchedFamily = CTFontCopyFamilyName(named) as String
        let matchedFull = CTFontCopyFullName(named) as String
        guard matchedFamily.caseInsensitiveCompare(family) == .orderedSame
            || matchedFull.caseInsensitiveCompare(family) == .orderedSame
        else { return nil }
        return named
    }

    private static func attributedString(_ content: TextContent, text: String, size: CGFloat) -> NSAttributedString {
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
        return NSAttributedString(string: text, attributes: attributes)
    }

    private static func framesetter(for content: TextContent, text: String, size: CGFloat) -> CTFramesetter {
        CTFramesetterCreateWithAttributedString(attributedString(content, text: text, size: size))
    }

    /// `content.fontSize` clamped to 0...1000; 0 when it is not finite.
    private static func baseSize(_ content: TextContent) -> CGFloat {
        CGFloat(content.fontSize).isFinite ? min(max(CGFloat(content.fontSize), 0), maximumFontSize) : 0
    }

    /// The fixed line pitch, or nil when CoreText sets it.
    private static func fixedLineHeight(_ content: TextContent) -> CGFloat? {
        guard let value = content.lineHeight, value.isFinite, value > 0 else { return nil }
        return CGFloat(min(value, Double(maximumFontSize) * 4))
    }

    /// The largest size on the 0.25 pt grid not above `maximum` (or `maximum` itself), not below 4 pt, for which
    /// `fits` holds; 4 pt when none does. `fits` must only get harder as the size grows.
    private static func largestFittingSize(maximum: CGFloat, _ fits: (CGFloat) -> Bool) -> CGFloat {
        guard maximum > minimumFontSize else { return maximum }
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

    /// `content.fontSize` itself when the wrapped text fits the frame at that size; otherwise the largest size on the
    /// 0.25 pt grid, from there down to 4 pt, that fits. This is the whole-block fit used when `lineHeight` is nil.
    /// Text height only grows with the size, so a binary search over the grid finds it.
    static func fittedFontSize(for content: TextContent, text: String, frameSize: CGSize) -> CGFloat {
        let maximum = baseSize(content)
        guard content.fitToFrame else { return maximum }
        guard maximum > minimumFontSize else { return maximum }
        guard !text.isEmpty, frameSize.width > 0, frameSize.height > 0, frameSize.width.isFinite,
            frameSize.height.isFinite
        else { return minimumFontSize }

        return largestFittingSize(maximum: maximum) { size in
            let setter = framesetter(for: content, text: text, size: size)
            let measured = CTFramesetterSuggestFrameSizeWithConstraints(
                setter, CFRange(location: 0, length: 0), nil,
                CGSize(width: frameSize.width, height: .greatestFiniteMagnitude), nil)
            return measured.height <= frameSize.height + 0.01
        }
    }

    // MARK: Layout

    /// A line placed in frame coordinates: origin at the bottom left of the frame, y up (CoreText's).
    struct PlacedLine {
        let line: CTLine
        let origin: CGPoint
    }

    enum Layout {
        /// CoreText's own frame (no `lineHeight`): drawn with CTFrameDraw, as before text blocks.
        case frame(CTFrame, complete: Bool)
        /// Fixed-pitch lines (`lineHeight` set).
        case lines([PlacedLine], complete: Bool)

        /// False when some line did not fit the frame and is not drawn: CoreText never draws a line taller than
        /// what is left of its frame, and the fixed-pitch layout follows the same rule.
        var isComplete: Bool {
            switch self {
            case .frame(_, let complete), .lines(_, let complete): complete
            }
        }
    }

    /// Lays out `text` (already substituted, lines already collapsed) for a frame of `frameSize` canvas points.
    static func layout(_ content: TextContent, text: String, frameSize: CGSize) -> Layout? {
        guard !text.isEmpty, frameSize.width > 0, frameSize.height > 0, frameSize.width.isFinite,
            frameSize.height.isFinite
        else { return nil }
        if let lineHeight = fixedLineHeight(content) {
            return fixedPitchLayout(content, text: text, frameSize: frameSize, lineHeight: lineHeight)
        }
        let size = fittedFontSize(for: content, text: text, frameSize: frameSize)
        guard size > 0 else { return nil }
        let setter = framesetter(for: content, text: text, size: size)
        let frame = CTFramesetterCreateFrame(
            setter, CFRange(location: 0, length: 0),
            CGPath(rect: CGRect(origin: .zero, size: frameSize), transform: nil), nil)
        let visible = CTFrameGetVisibleStringRange(frame)
        return .frame(frame, complete: visible.location + visible.length >= (text as NSString).length)
    }

    /// S4: baselines `lineHeight` apart. The first one sits where CoreText puts it for the base font, and every line
    /// stays on that grid whatever its own size; with `fitToFrame` each paragraph is fitted to the frame width alone.
    private static func fixedPitchLayout(_ content: TextContent, text: String, frameSize: CGSize, lineHeight: CGFloat)
        -> Layout?
    {
        let base = baseSize(content)
        guard base > 0 else { return nil }
        let firstBaseline = coreTextFirstBaseline(content, size: base)
        let flush: CGFloat =
            switch content.alignment {
            case .left: 0
            case .center: 0.5
            case .right: 1
            }
        var placed: [PlacedLine] = []
        var row = 0
        for paragraph in text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) {
            guard !paragraph.isEmpty else {
                row += 1
                continue
            }
            let size =
                content.fitToFrame
                ? largestFittingSize(maximum: base) { singleLineWidth(content, text: paragraph, size: $0) <= frameSize.width + 0.01 }
                : base
            let string = attributedString(content, text: paragraph, size: size)
            let typesetter = CTTypesetterCreateWithAttributedString(string)
            let length = string.length
            var start = 0
            while start < length {
                let count = max(CTTypesetterSuggestLineBreak(typesetter, start, Double(frameSize.width)), 1)
                let line = CTTypesetterCreateLine(typesetter, CFRange(location: start, length: count))
                start += count
                var descent: CGFloat = 0
                _ = CTLineGetTypographicBounds(line, nil, &descent, nil)
                let baseline = firstBaseline + CGFloat(row) * lineHeight
                guard baseline + descent <= frameSize.height + 0.01 else { return .lines(placed, complete: false) }
                let x = CGFloat(CTLineGetPenOffsetForFlush(line, flush, Double(frameSize.width)))
                placed.append(PlacedLine(line: line, origin: CGPoint(x: x, y: frameSize.height - baseline)))
                row += 1
            }
        }
        return .lines(placed, complete: true)
    }

    /// The width of `text` set on one line, trailing spaces excluded.
    private static func singleLineWidth(_ content: TextContent, text: String, size: CGFloat) -> CGFloat {
        let line = CTLineCreateWithAttributedString(attributedString(content, text: text, size: size))
        return CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil) - CTLineGetTrailingWhitespaceWidth(line))
    }

    /// Distance from the top of a frame to the first baseline as CoreText lays it out for this font (it rounds:
    /// 7.0 pt for Times New Roman 7.8), so a block with `lineHeight` starts where the same text without it would.
    private static func coreTextFirstBaseline(_ content: TextContent, size: CGFloat) -> CGFloat {
        let height = size * 4 + 10
        let frame = CTFramesetterCreateFrame(
            framesetter(for: content, text: "H", size: size), CFRange(location: 0, length: 0),
            CGPath(rect: CGRect(x: 0, y: 0, width: size * 10 + 10, height: height), transform: nil), nil)
        guard CFArrayGetCount(CTFrameGetLines(frame)) > 0 else { return CTFontGetAscent(font(for: content, size: size)) }
        var origin = CGPoint.zero
        CTFrameGetLineOrigins(frame, CFRange(location: 0, length: 1), &origin)
        return height - origin.y
    }

    /// The baselines of the drawn lines, in points from the top of the frame.
    static func baselines(for content: TextContent, text: String, frameSize: CGSize) -> [CGFloat] {
        switch layout(content, text: text, frameSize: frameSize) {
        case nil: return []
        case .frame(let frame, _):
            let count = CFArrayGetCount(CTFrameGetLines(frame))
            var origins = [CGPoint](repeating: .zero, count: count)
            CTFrameGetLineOrigins(frame, CFRange(location: 0, length: 0), &origins)
            return origins.map { frameSize.height - $0.y }
        case .lines(let lines, _):
            return lines.map { frameSize.height - $0.origin.y }
        }
    }

    // MARK: Drawing

    /// Draws `text` into `rect` (canvas units, y down, in an already flipped context), top aligned and clipped.
    static func draw(_ content: TextContent, text: String, in rect: CGRect, context: CGContext) {
        guard let layout = layout(content, text: text, frameSize: rect.size) else { return }
        context.saveGState()
        defer { context.restoreGState() }
        context.clip(to: rect)
        // CoreText expects y up: flip back locally, with the origin at the bottom left of the frame.
        context.translateBy(x: rect.minX, y: rect.maxY)
        context.scaleBy(x: 1, y: -1)
        context.textMatrix = .identity
        switch layout {
        case .frame(let frame, _):
            CTFrameDraw(frame, context)
        case .lines(let lines, _):
            for placed in lines {
                context.textPosition = placed.origin
                CTLineDraw(placed.line, context)
            }
        }
    }
}
