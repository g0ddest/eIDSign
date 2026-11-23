import EIDSignAppModel
import EIDSignStamp
import SwiftUI

/// A shape: its kind, the stroke (on / off, colour, width in pt to 0.1), for a rectangle the fill and the corner
/// radius, opacity and the frame.
struct ShapeInspector: View {
    let model: TemplateEditorModel
    let id: UUID
    @Environment(\.undoManager) private var undoManager

    private var editor: ElementEditor { ElementEditor(model: model, id: id, undoManager: undoManager) }

    /// A fill or stroke turned on starts in these.
    private static let defaultStroke = StampColor.navy
    private static let defaultFill = StampColor(red: 0.91, green: 0.94, blue: 0.98)

    var body: some View {
        if case .shape(let content) = editor.element?.content {
            VStack(alignment: .leading, spacing: 14) {
                InspectorSection(title: String(localized: "Shape")) {
                    InspectorSegments(segments: [
                        .init(value: ShapeKind.rectangle, title: String(localized: "Rectangle")),
                        .init(value: .line, title: String(localized: "Line")),
                    ], selection: content.kind, label: String(localized: "Shape"), identifier: AXID.Editor.shapeKind) { kind in
                        editor.commit { $0.updateShape { $0.kind = kind } }
                    }
                    .fixedSize()
                    HStack(spacing: 8) {
                        Toggle(String(localized: "Stroke"), isOn: Binding(get: { content.strokeColor != nil }, set: { on in
                            editor.commit { $0.updateShape { $0.strokeColor = on ? Self.defaultStroke : nil } }
                        }))
                        .accessibilityIdentifier(AXID.Editor.stroke)
                        Spacer(minLength: 4)
                        StampColorWell(title: String(localized: "Stroke"), color: content.strokeColor ?? Self.defaultStroke,
                                       identifier: AXID.Editor.color, enabled: content.strokeColor != nil, editor: editor) { element, color in
                            element.updateShape { $0.strokeColor = color }
                        }
                    }
                    InspectorRow(label: String(localized: "Stroke Width, pt")) {
                        PreviewField(title: String(localized: "Stroke Width, pt"),
                                     value: { Self.shape(of: editor).map { InspectorNumber.format($0.strokeWidth, digits: 1) } ?? "" },
                                     accept: { accept($0, range: 0.1...100) { $0.strokeWidth = $1 } },
                                     end: editor.endTyping, discard: editor.discardTyping,
                                     identifier: AXID.Editor.strokeWidth)
                    }
                    if content.kind == .rectangle {
                        HStack(spacing: 8) {
                            Toggle(String(localized: "Fill Color"), isOn: Binding(get: { content.fillColor != nil }, set: { on in
                                editor.commit { $0.updateShape { $0.fillColor = on ? Self.defaultFill : nil } }
                            }))
                            .accessibilityIdentifier(AXID.Editor.fill)
                            Spacer(minLength: 4)
                            StampColorWell(title: String(localized: "Fill Color"), color: content.fillColor ?? Self.defaultFill,
                                           identifier: AXID.Editor.fillColor, enabled: content.fillColor != nil, editor: editor) { element, color in
                                element.updateShape { $0.fillColor = color }
                            }
                        }
                        InspectorRow(label: String(localized: "Corner Radius, pt")) {
                            PreviewField(title: String(localized: "Corner Radius, pt"),
                                         value: { Self.shape(of: editor).map { InspectorNumber.format($0.cornerRadius, digits: 1) } ?? "" },
                                         accept: { accept($0, range: 0...1000) { $0.cornerRadius = $1 } },
                                         end: editor.endTyping, discard: editor.discardTyping,
                                         identifier: AXID.Editor.cornerRadius)
                        }
                    }
                    OpacitySlider(editor: editor)
                }
                FramePercentFields(editor: editor)
            }
        }
    }

    private static func shape(of editor: ElementEditor) -> ShapeContent? {
        guard case .shape(let content) = editor.element?.content else { return nil }
        return content
    }

    private func accept(_ text: String, range: ClosedRange<Double>, _ set: @escaping (inout ShapeContent, Double) -> Void)
        -> Bool
    {
        guard let value = InspectorNumber.parse(text, digits: 1, in: range) else { return false }
        editor.preview { $0.updateShape { set(&$0, value) } }
        return true
    }
}
