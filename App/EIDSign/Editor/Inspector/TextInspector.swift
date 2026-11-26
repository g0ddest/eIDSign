import AppKit
import EIDSignAppModel
import EIDSignStamp
import SwiftUI

/// A text element: the text with placeholder chips, font, size (0.1 pt; stepper by 0.5), "Fit to Frame", line
/// spacing (empty: automatic), kerning, B / I, alignment, colour, opacity, the frame, and the warnings (text that does not fit, a font that is not installed).
struct TextInspector: View {
    let model: TemplateEditorModel
    let id: UUID
    @Environment(\.undoManager) private var undoManager

    private var editor: ElementEditor { ElementEditor(model: model, id: id, undoManager: undoManager) }

    var body: some View {
        if case .text(let content) = editor.element?.content {
            VStack(alignment: .leading, spacing: 14) {
                InspectorSection(title: String(localized: "Text")) {
                    PlaceholderTextEditor(model: model, text: content.text, label: String(localized: "Text"),
                                          identifier: AXID.Editor.text) { template, text in
                        template.update(id) { $0.updateText { $0.text = text } }
                    }
                    InspectorWarnings(lines: editor.warnings)
                }
                InspectorSection(title: String(localized: "Font")) {
                    FontFamilyPopUp(family: content.fontFamily) { family in
                        editor.commit { $0.updateText { $0.fontFamily = family } }
                    }
                    InspectorRow(label: String(localized: "Size, pt")) {
                        HStack(spacing: 2) {
                            PreviewField(title: String(localized: "Size, pt"),
                                         value: { Self.text(of: editor)?.fontSize.formattedSize ?? "" },
                                         accept: acceptSize, end: editor.endTyping, discard: editor.discardTyping,
                                         identifier: AXID.Editor.fontSize)
                            Stepper("", onIncrement: { step(0.5) }, onDecrement: { step(-0.5) })
                                .labelsHidden()
                                .accessibilityLabel(Text("Size, pt"))
                        }
                    }
                    InspectorRow(label: String(localized: "Line Spacing, pt")) {
                        PreviewField(title: String(localized: "Line Spacing, pt"), prompt: String(localized: "auto"),
                                     value: { Self.text(of: editor)?.lineHeight?.formattedSize ?? "" },
                                     accept: acceptLineSpacing, end: editor.endTyping, discard: editor.discardTyping,
                                     identifier: AXID.Editor.lineSpacing)
                    }
                    Toggle(String(localized: "Fit to Frame"), isOn: Binding(get: { content.fitToFrame }, set: { on in
                        editor.commit { $0.updateText { $0.fitToFrame = on } }
                    }))
                    .accessibilityIdentifier(AXID.Editor.fit)
                    Toggle(String(localized: "Kerning"), isOn: Binding(get: { content.kerning != false }, set: { on in
                        editor.commit { $0.updateText { $0.kerning = on ? nil : false } }
                    }))
                    .accessibilityIdentifier(AXID.Editor.kerning)
                    HStack(spacing: 8) {
                        styleToggle(String(localized: "Bold"), symbol: "bold", isOn: content.bold,
                                    identifier: AXID.Editor.bold) { content, on in content.bold = on }
                        styleToggle(String(localized: "Italic"), symbol: "italic", isOn: content.italic,
                                    identifier: AXID.Editor.italic) { content, on in content.italic = on }
                        Spacer(minLength: 4)
                        InspectorSegments(segments: [
                            .init(value: StampTextAlignment.left, title: String(localized: "Align Left"), symbol: "text.alignleft"),
                            .init(value: .center, title: String(localized: "Center"), symbol: "text.aligncenter"),
                            .init(value: .right, title: String(localized: "Align Right"), symbol: "text.alignright"),
                        ], selection: content.alignment, label: String(localized: "Alignment"),
                           identifier: AXID.Editor.alignment) { alignment in
                            editor.commit { $0.updateText { $0.alignment = alignment } }
                        }
                        .fixedSize()
                    }
                    InspectorRow(label: String(localized: "Color")) {
                        StampColorWell(title: String(localized: "Color"), color: content.color,
                                       identifier: AXID.Editor.color, editor: editor) { element, color in
                            element.updateText { $0.color = color }
                        }
                    }
                    OpacitySlider(editor: editor)
                }
                FramePercentFields(editor: editor)
            }
        }
    }

    private static func text(of editor: ElementEditor) -> TextContent? {
        guard case .text(let content) = editor.element?.content else { return nil }
        return content
    }

    private func styleToggle(_ title: String, symbol: String, isOn: Bool, identifier: String,
                             change: @escaping (inout TextContent, Bool) -> Void) -> some View {
        Toggle(isOn: Binding(get: { isOn }, set: { on in editor.commit { $0.updateText { change(&$0, on) } } })) {
            Image(systemName: symbol)
                .frame(width: 16)
        }
        .toggleStyle(.button)
        .help(title)
        .accessibilityLabel(Text(verbatim: title))
        .accessibilityIdentifier(identifier)
    }

    private func acceptSize(_ text: String) -> Bool {
        guard let size = InspectorNumber.parse(text, digits: 1, in: Self.sizeRange) else { return false }
        editor.preview { $0.updateText { $0.fontSize = size } }
        return true
    }

    private func acceptLineSpacing(_ text: String) -> Bool {
        if text.trimmingCharacters(in: .whitespaces).isEmpty {
            editor.preview { $0.updateText { $0.lineHeight = nil } }
            return true
        }
        guard let spacing = InspectorNumber.parse(text, digits: 1, in: Self.sizeRange) else { return false }
        editor.preview { $0.updateText { $0.lineHeight = spacing } }
        return true
    }

    private func step(_ delta: Double) {
        editor.commit { element in
            element.updateText { content in
                let stepped = ((content.fontSize + delta) * 10).rounded() / 10
                content.fontSize = min(max(stepped, Self.sizeRange.lowerBound), Self.sizeRange.upperBound)
            }
        }
    }

    private static let sizeRange: ClosedRange<Double> = 1...500
}

private extension Double {
    /// A size in pt as the inspector shows it: at most one decimal.
    var formattedSize: String { InspectorNumber.format(self, digits: 1) }
}

/// "Font": "System", then the installed families (`NSFontManager.availableFontFamilies`); a family the template
/// names that is not installed is listed first so it stays visible (a warning says so below the text). The menu is built
/// once; only the choice follows the element.
struct FontFamilyPopUp: NSViewRepresentable {
    let family: String?
    let choose: (String?) -> Void

    private static let families = NSFontManager.shared.availableFontFamilies

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSPopUpButton {
        let button = NSPopUpButton(frame: .zero, pullsDown: false)
        button.target = context.coordinator
        button.action = #selector(Coordinator.changed(_:))
        button.setAccessibilityLabel(String(localized: "Font"))
        button.setAccessibilityIdentifier(AXID.Editor.fontFamily)
        button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let system = NSMenuItem(title: String(localized: "System"), action: nil, keyEquivalent: "")
        button.menu?.addItem(system)
        button.menu?.addItem(.separator())
        for name in Self.families {
            let item = NSMenuItem(title: name, action: nil, keyEquivalent: "")
            item.representedObject = name
            button.menu?.addItem(item)
        }
        return button
    }

    func updateNSView(_ button: NSPopUpButton, context: Context) {
        context.coordinator.choose = choose
        guard let menu = button.menu else { return }
        // A family that is not installed: one extra item at the top, replaced when the element names another.
        if let extra = menu.items.first, extra.tag == Coordinator.missingTag {
            menu.removeItem(extra)
        }
        guard let family else {
            button.selectItem(at: 0)
            return
        }
        if let index = menu.items.firstIndex(where: { $0.representedObject as? String == family }) {
            button.selectItem(at: index)
        } else {
            let item = NSMenuItem(title: family, action: nil, keyEquivalent: "")
            item.representedObject = family
            item.tag = Coordinator.missingTag
            menu.insertItem(item, at: 0)
            button.selectItem(at: 0)
        }
    }

    final class Coordinator: NSObject {
        static let missingTag = 1
        var choose: (String?) -> Void = { _ in }

        @objc func changed(_ button: NSPopUpButton) {
            choose(button.selectedItem?.representedObject as? String)
        }
    }
}
