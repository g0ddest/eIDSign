import EIDSignAppModel
import EIDSignStamp
import SwiftUI

/// An image element: its file name (with a missing or damaged file said so), «Заменить…», «Вписать / Заполнить»,
/// opacity and the frame.
struct ImageInspector: View {
    let model: TemplateEditorModel
    let id: UUID
    let replace: () -> Void
    @Environment(\.undoManager) private var undoManager

    private var editor: ElementEditor { ElementEditor(model: model, id: id, undoManager: undoManager) }

    var body: some View {
        if case .image(let content) = editor.element?.content {
            VStack(alignment: .leading, spacing: 14) {
                InspectorSection(title: String(localized: "Image")) {
                    InspectorRow(label: String(localized: "File")) {
                        Text(verbatim: content.fileName)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                    }
                    InspectorWarnings(lines: problems(content.fileName))
                    Button(String(localized: "Replace…"), action: replace)
                        .accessibilityIdentifier(AXID.Editor.replaceImage)
                    InspectorSegments(segments: [
                        .init(value: ImageFitMode.fit, title: String(localized: "Fit")),
                        .init(value: .fill, title: String(localized: "Fill")),
                    ], selection: content.mode, label: String(localized: "Image"), identifier: AXID.Editor.imageMode) { mode in
                        editor.commit { $0.updateImage { $0.mode = mode } }
                    }
                    .fixedSize()
                    OpacitySlider(editor: editor)
                }
                FramePercentFields(editor: editor)
            }
        }
    }

    private func problems(_ fileName: String) -> [String] {
        (model.loaded?.problems ?? []).compactMap { problem in
            switch problem {
            case .missingImage(let name) where name == fileName, .unreadableImage(let name) where name == fileName:
                Messages.imageProblem(problem)
            default:
                nil
            }
        }
    }
}
