import SwiftUI

struct TemplateEditorPlaceholder: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Text("The template editor will arrive in the next version.")
            .foregroundStyle(.secondary)
            .padding(40)
            .frame(minWidth: 420, minHeight: 200)
            .background(WindowAnchor(kind: .editor, presence: model.presence, identifier: AXID.Editor.window))
    }
}
