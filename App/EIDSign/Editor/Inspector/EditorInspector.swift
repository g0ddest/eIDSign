import AppKit
import EIDSignAppModel
import EIDSignStamp
import SwiftUI

/// The editor's right column (spec UI §5): the selected element's properties, or the template's when nothing is
/// selected. How each control saves (brief, Task 5): toggles, menus, segments, colours and steppers are one
/// `commit(.editProperty)` each; text fields and text views preview every edit and end it as one `.editText` step on
/// Return or when they lose focus; the opacity slider previews while it moves and ends as `.editProperty` on release.
struct EditorInspector: View {
    let model: TemplateEditorModel
    /// The library's default template (for «Сделать шаблоном по умолчанию»).
    let defaultID: UUID?
    /// «Заменить…» of an image element: the window asks for the file.
    let replaceImage: (UUID) -> Void
    /// A template-list operation from here failed (shown like a failed save).
    let failed: (TemplateStoreError) -> Void

    var body: some View {
        ScrollView {
            content
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder private var content: some View {
        if let id = model.selection, let element = model.draft?.elements.first(where: { $0.id == id }) {
            // Keyed by the element: every field starts afresh for another element.
            Group {
                switch element.content {
                case .text: TextInspector(model: model, id: id)
                case .image: ImageInspector(model: model, id: id, replace: { replaceImage(id) })
                case .shape: ShapeInspector(model: model, id: id)
                case .qr: QRInspector(model: model, id: id)
                }
            }
            .id(id)
        } else if model.draft != nil {
            TemplateInspector(model: model, defaultID: defaultID, failed: failed)
                .id(model.selectedTemplateID)
        }
    }
}

// MARK: - Editing one element

/// The selected element's edits, as the inspector makes them.
@MainActor struct ElementEditor {
    let model: TemplateEditorModel
    let id: UUID
    let undoManager: UndoManager?

    var element: StampElement? { model.draft?.elements.first { $0.id == id } }

    /// Toggles, menus, segments, colours, steppers: one step.
    func commit(_ change: (inout StampElement) -> Void) {
        model.commit(.editProperty, undoManager: undoManager) { $0.update(id, change) }
    }

    /// A text field's edit or a slider's movement in progress.
    func preview(_ change: (inout StampElement) -> Void) {
        model.preview { $0.update(id, change) }
    }

    /// A preview that needs the whole template (the frame goes through canvas points).
    func previewTemplate(_ change: (inout StampTemplate) -> Void) {
        model.preview(change)
    }

    /// Return or focus loss in a text field: the edit becomes one step.
    func endTyping() {
        model.endPreview(.editText, undoManager: undoManager)
    }

    /// A text field's text is not a value: the element goes back to where the typing began.
    func discardTyping() {
        model.discardPreview()
    }

    /// The slider was released.
    func endSliding() {
        model.endPreview(.editProperty, undoManager: undoManager)
    }

    /// The element's lines in the editor's warnings: S5, S8 (its font is not installed), a QR code too long.
    var warnings: [String] {
        var lines: [String] = []
        if case .text(let text) = element?.content, let family = text.fontFamily,
            model.loaded?.problems.contains(.missingFont(family)) == true {
            lines.append(String(localized: Messages.missingFont(family)))
        }
        for warning in model.warnings {
            switch warning {
            case .textDoesNotFit(let elementID) where elementID == id: lines.append(Messages.textDoesNotFit)
            case .qrTooLong(let elementID) where elementID == id: lines.append(Messages.qrTooLong)
            default: break
            }
        }
        return lines
    }
}

extension StampTemplate {
    mutating func update(_ id: UUID, _ change: (inout StampElement) -> Void) {
        guard let index = elements.firstIndex(where: { $0.id == id }) else { return }
        change(&elements[index])
    }
}

extension StampElement {
    mutating func updateText(_ change: (inout TextContent) -> Void) {
        guard case .text(var value) = content else { return }
        change(&value)
        content = .text(value)
    }

    mutating func updateImage(_ change: (inout ImageContent) -> Void) {
        guard case .image(var value) = content else { return }
        change(&value)
        content = .image(value)
    }

    mutating func updateShape(_ change: (inout ShapeContent) -> Void) {
        guard case .shape(var value) = content else { return }
        change(&value)
        content = .shape(value)
    }

    mutating func updateQR(_ change: (inout QRContent) -> Void) {
        guard case .qr(var value) = content else { return }
        change(&value)
        content = .qr(value)
    }
}

// MARK: - Layout

/// A titled group of the inspector.
struct InspectorSection<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: title)
                .font(.headline)
                .fixedSize(horizontal: false, vertical: true)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A label and its control on one line; the label wraps rather than being cut (Romanian labels are long).
struct InspectorRow<Control: View>: View {
    let label: String
    @ViewBuilder let control: Control

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(verbatim: label)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            control
        }
    }
}

/// The element's warning lines (yellow: worth a look, nothing is blocked); nothing when there are none.
struct InspectorWarnings: View {
    let lines: [String]

    var body: some View {
        if !lines.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(lines, id: \.self) { line in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.yellow)
                        Text(verbatim: line)
                            .font(.callout)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: lines.joined(separator: "\n")))
            .accessibilityIdentifier(AXID.Editor.warnings)
        }
    }
}

// MARK: - Fields

/// A one-line field that previews every edit the person makes and ends it as one step on Return or when it loses
/// focus (R15: only when the person edited it since the model last changed the value). A change from outside — undo,
/// redo, the canvas — replaces the text at once, even while the field has focus.
///
/// Text that is not a value (an empty name, X cleared) drops the preview, so the draft shows the value from before the
/// typing; if the field is left like that, it shows that value again and there is no step — never a half-typed value
/// the person did not choose («M» of a name being retyped, X 42 → 4 %).
struct PreviewField: View {
    let title: String
    var prompt: String? = nil
    /// The model's value as the field shows it, read live.
    let value: () -> String
    /// Previews the typed text; false when it is not a value (nothing previewed, the text stays as typed).
    let accept: (String) -> Bool
    let end: () -> Void
    /// Drops the preview in progress (the model's `discardPreview`).
    let discard: () -> Void
    let identifier: String
    var width: CGFloat? = 64
    var alignment: TextAlignment = .trailing

    @State private var text = ""
    /// The person typed since the value last came from the model.
    @State private var edited = false
    /// The model's value right after this field's own last preview: a change to it is ours, any other is from outside.
    @State private var ours: String?
    @FocusState private var focused: Bool

    var body: some View {
        TextField(title, text: Binding(get: { text }, set: typed), prompt: prompt.map { Text(verbatim: $0) })
            .labelsHidden()
            .multilineTextAlignment(alignment)
            .monospacedDigit()
            .frame(width: width)
            .focused($focused)
            .onSubmit(finish)
            .onChange(of: focused) { _, isFocused in
                if !isFocused { finish() }
            }
            .onChange(of: value(), initial: true) { _, new in
                guard new != ours else { return }
                text = new
                edited = false
                ours = nil
            }
            .accessibilityIdentifier(identifier)
    }

    private func typed(_ new: String) {
        guard new != text else { return }
        text = new
        edited = true
        if !accept(new) { discard() }
        ours = value()
    }

    private func finish() {
        if edited {
            edited = false
            end()
        }
        ours = nil
        text = value()
    }
}

/// Numbers in the inspector: «.» as the decimal separator whatever the region (a «,» is taken too), at most `digits`
/// decimals, no trailing zeros.
enum InspectorNumber {
    static func format(_ value: Double, digits: Int) -> String {
        guard value.isFinite else { return "" }
        var text = String(format: "%.\(digits)f", value)
        if text.contains(".") {
            while text.hasSuffix("0") { text.removeLast() }
            if text.hasSuffix(".") { text.removeLast() }
        }
        return text == "-0" ? "0" : text
    }

    /// The typed number rounded to `digits` decimals, if it is one within `range`.
    static func parse(_ text: String, digits: Int, in range: ClosedRange<Double>) -> Double? {
        let cleaned = text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        guard !cleaned.isEmpty, let number = Double(cleaned), number.isFinite else { return nil }
        let scale = pow(10, Double(digits))
        let rounded = (number * scale).rounded() / scale
        return range.contains(rounded) ? rounded : nil
    }
}

/// «Непрозрачность»: 0–100 %, previewed while the knob moves and saved as one step on release; a change by keyboard is
/// one step at once.
struct OpacitySlider: View {
    let editor: ElementEditor
    @State private var sliding = false

    var body: some View {
        let opacity = editor.element?.opacity ?? 1
        InspectorRow(label: String(localized: "Opacity")) {
            HStack(spacing: 6) {
                // No `step`: it draws a tick for every value, a dotted line under the track; `set` rounds instead.
                Slider(value: Binding(get: { opacity * 100 }, set: set), in: 0...100) { editing in
                    // Typing still pending in a field is saved as its own registration first, not merged into the
                    // drag's preview. (NSSlider runs the whole drag inside its mouse-down event, so both land in that
                    // event's undo group, as for any control used while typing is pending.)
                    if editing { editor.endTyping() }
                    sliding = editing
                    if !editing { editor.endSliding() }
                }
                .labelsHidden()
                .frame(width: 96)
                .accessibilityLabel(Text("Opacity"))
                .accessibilityIdentifier(AXID.Editor.opacity)
                Text(verbatim: "\(Int((opacity * 100).rounded())) %")
                    .monospacedDigit()
                    .frame(width: 44, alignment: .trailing)
            }
        }
    }

    private func set(_ percent: Double) {
        let value = min(max(percent.rounded() / 100, 0), 1)
        if sliding {
            editor.preview { $0.opacity = value }
        } else {
            editor.commit { $0.opacity = value }
        }
    }
}

/// A colour well without transparency. The value is kept at the 8 bits per channel that the template file stores.
///
/// R18 (one gesture, one step): the colour panel sends a stream of colours while the person drags in the wheel or on a
/// slider, so each colour is only previewed; the preview is saved as one `.editProperty` step when the mouse goes up in
/// the colour panel, after `settle` without a new colour (typed values), or when a click or a key outside the panel
/// starts something else; ⌘Z and closing the window end previews too. The well ends only the preview it began
/// (`pendingPreviewID`), never someone else's.
struct StampColorWell: View {
    let title: String
    let color: StampColor
    let identifier: String
    var enabled = true
    let editor: ElementEditor
    /// Puts the colour into the element.
    let apply: (inout StampElement, StampColor) -> Void

    private static let settle: Duration = .milliseconds(500)

    /// The model's preview this well began and has not ended yet.
    @State private var previewID: Int?
    @State private var generation = 0
    @State private var eventMonitor: Any?

    var body: some View {
        ColorPicker(selection: Binding(get: { Color(cgColor: color.cgColor) }, set: picked), supportsOpacity: false) {
            Text(verbatim: title)
        }
        .labelsHidden()
        .disabled(!enabled)
        .accessibilityLabel(Text(verbatim: title))
        .accessibilityIdentifier(identifier)
        .onAppear(perform: watchColourPanel)
        .onDisappear {
            if let eventMonitor { NSEvent.removeMonitor(eventMonitor) }
            eventMonitor = nil
            end()
        }
    }

    private func picked(_ new: Color) {
        guard let rgb = NSColor(new).usingColorSpace(.sRGB) else { return }
        let picked = StampColor(red: Double(rgb.redComponent), green: Double(rgb.greenComponent),
                                blue: Double(rgb.blueComponent))
        guard let quantized = StampColor(hex: picked.hex), quantized != color else { return }
        if previewID == nil || previewID != editor.model.pendingPreviewID {
            // Something else's preview (typing) is saved as its own step before the colour starts.
            editor.endTyping()
        }
        editor.preview { apply(&$0, quantized) }
        previewID = editor.model.pendingPreviewID
        generation &+= 1
        let current = generation
        Task { @MainActor in
            try? await Task.sleep(for: Self.settle)
            if generation == current { end() }
        }
    }

    /// Saves this well's preview as one step, if it is still the one in progress.
    private func end() {
        guard let id = previewID else { return }
        previewID = nil
        guard editor.model.pendingPreviewID == id else { return }
        editor.endSliding()
    }

    /// The colour step ends in an event of its own, never in the next action's (which would put both in one undo
    /// group, or let typing continue the colour's preview): on the mouse-up that ends a drag in the colour panel, and
    /// before a click or a key anywhere else is handled.
    private func watchColourPanel() {
        guard eventMonitor == nil else { return }
        eventMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseUp, .leftMouseDown, .rightMouseDown, .keyDown]
        ) { event in
            let inPanel = event.window is NSColorPanel
            if event.type == .leftMouseUp ? inPanel : !inPanel { end() }
            return event
        }
    }
}

/// An AppKit segmented control (as `PreviewSourcePicker`): its segments carry accessible titles even when they show
/// only a symbol.
struct InspectorSegments<Value: Hashable>: NSViewRepresentable {
    struct Segment {
        let value: Value
        let title: String
        /// An SF Symbol shown instead of the title; the title stays its accessible name and tooltip.
        var symbol: String? = nil
    }

    let segments: [Segment]
    let selection: Value?
    let label: String
    let identifier: String
    let choose: (Value) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSSegmentedControl {
        let control = NSSegmentedControl()
        control.segmentCount = segments.count
        control.trackingMode = .selectOne
        control.target = context.coordinator
        control.action = #selector(Coordinator.changed(_:))
        for (index, segment) in segments.enumerated() {
            if let symbol = segment.symbol,
                let image = NSImage(systemSymbolName: symbol, accessibilityDescription: segment.title) {
                control.setImage(image, forSegment: index)
                control.setToolTip(segment.title, forSegment: index)
            } else {
                control.setLabel(segment.title, forSegment: index)
            }
        }
        control.setAccessibilityLabel(label)
        control.setAccessibilityIdentifier(identifier)
        control.setContentHuggingPriority(.required, for: .horizontal)
        return control
    }

    func updateNSView(_ control: NSSegmentedControl, context: Context) {
        context.coordinator.segments = segments.map(\.value)
        context.coordinator.choose = choose
        control.selectedSegment = segments.firstIndex { $0.value == selection } ?? -1
    }

    final class Coordinator: NSObject {
        var segments: [Value] = []
        var choose: (Value) -> Void = { _ in }

        @objc func changed(_ control: NSSegmentedControl) {
            guard segments.indices.contains(control.selectedSegment) else { return }
            choose(segments[control.selectedSegment])
        }
    }
}
