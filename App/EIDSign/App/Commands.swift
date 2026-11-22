import SwiftUI

/// The Signature and View menus; File, Edit, Window and Help are the standard ones.
struct EIDSignCommands: Commands {
    @Environment(\.openWindow) private var openWindow
    @FocusedValue(\.documentWindow) private var documentWindow
    /// Published by the focused window's view, so the item follows the model (a Commands body alone did not refresh).
    @FocusedValue(\.signingAvailable) private var signingAvailable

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
            Button("Sign…") {
                guard let documentWindow else { return }
                Task { await documentWindow.beginSigning() }
            }
            .keyboardShortcut(.return, modifiers: .command)
            .disabled(signingAvailable != true)
            Button("Template Editor…") { openWindow(id: SceneID.templateEditor) }
        }
    }
}
