import EIDSignAppModel
import EIDSignStamp
import SwiftUI

/// Nothing selected: the template's name, its default «Причина» and «Место» (what a document window uses unless the
/// person types their own or leaves them out there), and «Сделать шаблоном по умолчанию».
struct TemplateInspector: View {
    let model: TemplateEditorModel
    /// The library's default template.
    let defaultID: UUID?
    let failed: (TemplateStoreError) -> Void
    @Environment(\.undoManager) private var undoManager

    var body: some View {
        if let draft = model.draft {
            InspectorSection(title: String(localized: "Template")) {
                labelled(String(localized: "Name")) {
                    PreviewField(title: String(localized: "Name"), value: { model.draft?.name ?? "" },
                                 accept: { text in
                                     guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { return false }
                                     model.preview { $0.name = text }
                                     return true
                                 },
                                 end: endTyping, discard: model.discardPreview, identifier: AXID.Editor.templateName,
                                 width: nil, alignment: .leading)
                }
                labelled(String(localized: "Reason")) {
                    PreviewField(title: String(localized: "Reason"), prompt: Messages.optionalField,
                                 value: { model.draft?.reason ?? "" },
                                 accept: { text in
                                     model.preview { $0.reason = text.isEmpty ? nil : text }
                                     return true
                                 },
                                 end: endTyping, discard: model.discardPreview, identifier: AXID.Editor.templateReason,
                                 width: nil, alignment: .leading)
                }
                labelled(String(localized: "Location")) {
                    PreviewField(title: String(localized: "Location"), prompt: Messages.optionalField,
                                 value: { model.draft?.location ?? "" },
                                 accept: { text in
                                     model.preview { $0.location = text.isEmpty ? nil : text }
                                     return true
                                 },
                                 end: endTyping, discard: model.discardPreview, identifier: AXID.Editor.templateLocation,
                                 width: nil, alignment: .leading)
                }
                Text("The signature's reason and location unless the document window sets its own.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                let isDefault = defaultID == draft.id
                Button(String(localized: "Make Default Template")) { makeDefault(draft.id) }
                    .disabled(isDefault)
                    .accessibilityIdentifier(AXID.Editor.templateMakeDefault)
                if isDefault {
                    Text("This is the default template.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func labelled<Field: View>(_ label: String, @ViewBuilder field: () -> Field) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: label)
                .fixedSize(horizontal: false, vertical: true)
            field()
        }
    }

    private func endTyping() {
        model.endPreview(.editText, undoManager: undoManager)
    }

    private func makeDefault(_ id: UUID) {
        do {
            try model.setDefault(id, undoManager: undoManager)
        } catch {
            failed(error as? TemplateStoreError ?? .io(error.localizedDescription))
        }
    }
}
