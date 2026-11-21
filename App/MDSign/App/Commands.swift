import SwiftUI

/// The Signature and View menus; File, Edit, Window and Help are the standard ones.
struct MDSignCommands: Commands {
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(after: .sidebar) {
            // The actions arrive with the document window.
            Button("Zoom In") {}.disabled(true)
            Button("Zoom Out") {}.disabled(true)
            Button("Actual Size") {}.disabled(true)
        }
        CommandMenu("Signature") {
            Button("Sign…") {}
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(true)   // enabled by the signing task
            Button("Template Editor…") { openWindow(id: SceneID.templateEditor) }
        }
    }
}
