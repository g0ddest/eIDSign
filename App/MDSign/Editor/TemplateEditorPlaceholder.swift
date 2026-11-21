import SwiftUI

struct TemplateEditorPlaceholder: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Text("The template editor will arrive in the next version.")
            .foregroundStyle(.secondary)
            .padding(40)
            .frame(minWidth: 420, minHeight: 200)
            .background(WindowIdentifier(AXID.Editor.window))
            .onAppear { model.presence.appeared(.editor) }
            .onDisappear { model.presence.disappeared(.editor) }
    }
}
