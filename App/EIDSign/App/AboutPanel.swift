import AppKit

/// The standard About panel with the bundled Acknowledgements.txt (eIDSign's license, the open-source packages and
/// their notices) as its scrollable credits. Built here rather than from a Credits.rtf, so the text follows the
/// appearance (label colour) in dark mode.
enum AboutPanel {
    @MainActor static func show() {
        var options: [NSApplication.AboutPanelOptionKey: Any] = [:]
        if let url = Bundle.main.url(forResource: "Acknowledgements", withExtension: "txt"),
           let text = try? String(contentsOf: url, encoding: .utf8) {
            options[.credits] = NSAttributedString(string: reflow(text), attributes: [
                .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize),
                .foregroundColor: NSColor.labelColor,
            ])
        }
        NSApp.orderFrontStandardAboutPanel(options: options)
        NSApp.activate()
        // The panel shows the credits scrolled to their end; start at the top, where eIDSign's own notice is.
        DispatchQueue.main.async {
            for window in NSApp.windows where window.isVisible {
                if let textView = firstTextView(in: window.contentView) { textView.scrollToBeginningOfDocument(nil) }
            }
        }
    }

    /// The license texts are wrapped at 80 columns; in the narrow panel that leaves ragged half lines. Lines of one
    /// paragraph are joined, while blank lines, list items, rules and headings keep their breaks.
    static func reflow(_ text: String) -> String {
        var paragraphs: [String] = []
        var current = ""
        func flush() { if !current.isEmpty { paragraphs.append(current); current = "" } }
        for raw in text.components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            let startsItem = line.hasPrefix("*") || line.hasPrefix("-") || line.hasPrefix("(") || line.hasPrefix("=")
                || line.first?.isNumber == true && line.dropFirst().prefix(2).contains(".")
            if line.isEmpty {
                flush()
                paragraphs.append("")
            } else if current.isEmpty || startsItem || current.hasSuffix(":") {
                flush()
                current = line
            } else {
                current += " " + line
            }
        }
        flush()
        return paragraphs.joined(separator: "\n").replacingOccurrences(of: "\n\n\n", with: "\n\n")
    }

    private static func firstTextView(in view: NSView?) -> NSTextView? {
        guard let view else { return nil }
        if let textView = view as? NSTextView { return textView }
        for subview in view.subviews { if let found = firstTextView(in: subview) { return found } }
        return nil
    }
}
