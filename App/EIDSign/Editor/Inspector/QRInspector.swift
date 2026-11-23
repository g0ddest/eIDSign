import EIDSignAppModel
import EIDSignStamp
import SwiftUI

/// A QR code: its content with the placeholder chips, colour, opacity, the frame, and the warning when the content is
/// too long for a QR code (an empty one draws nothing and is no problem).
struct QRInspector: View {
    let model: TemplateEditorModel
    let id: UUID
    @Environment(\.undoManager) private var undoManager

    private var editor: ElementEditor { ElementEditor(model: model, id: id, undoManager: undoManager) }

    var body: some View {
        if case .qr(let content) = editor.element?.content {
            VStack(alignment: .leading, spacing: 14) {
                InspectorSection(title: String(localized: "QR Code")) {
                    Text("Content")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    PlaceholderTextEditor(model: model, text: content.text, label: String(localized: "Content"),
                                          identifier: AXID.Editor.qrText) { template, text in
                        template.update(id) { $0.updateQR { $0.text = text } }
                    }
                    InspectorWarnings(lines: editor.warnings)
                    InspectorRow(label: String(localized: "Color")) {
                        StampColorWell(title: String(localized: "Color"), color: content.color,
                                       identifier: AXID.Editor.color, editor: editor) { element, color in
                            element.updateQR { $0.color = color }
                        }
                    }
                    OpacitySlider(editor: editor)
                }
                FramePercentFields(editor: editor)
            }
        }
    }
}
