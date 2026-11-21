import SwiftUI

/// The Signature and View menus; File, Edit, Window and Help are the standard ones.
struct MDSignCommands: Commands {
    @Environment(\.openWindow) private var openWindow
    @FocusedValue(\.documentWindow) private var documentWindow

    var body: some Commands {
        CommandGroup(after: .sidebar) {
            Button("Zoom In") { documentWindow?.stage.zoomIn() }
                .keyboardShortcut("+", modifiers: .command)
                .disabled(documentWindow == nil)
            Button("Zoom Out") { documentWindow?.stage.zoomOut() }
                .keyboardShortcut("-", modifiers: .command)
                .disabled(documentWindow == nil)
            Button("Actual Size") { documentWindow?.stage.actualSize() }
                .keyboardShortcut("0", modifiers: .command)
                .disabled(documentWindow == nil)
        }
        CommandMenu("Signature") {
            Button("Sign…") {}
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(true)   // enabled by the signing task
            Button("Template Editor…") { openWindow(id: SceneID.templateEditor) }
        }
    }
}
