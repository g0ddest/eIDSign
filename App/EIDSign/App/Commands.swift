import SwiftUI

/// The Signature and View menus, the editor's Edit → Duplicate and File → Export Template… / Import Template…; File,
/// Edit, Window and Help are otherwise the standard ones.
struct EIDSignCommands: Commands {
    /// Receives the menu bar's `openWindow` for the editor (`EditorRoute.openEditor`): it opens a window at any time,
    /// with or without other windows, for requests that come from AppKit (`AppDelegate.application(_:open:)`).
    let editorRoute: EditorRoute
    @Environment(\.openWindow) private var openWindow
    @FocusedValue(\.documentWindow) private var documentWindow
    /// Published by the focused window's view, so the item follows the model (a Commands body alone did not refresh).
    @FocusedValue(\.signingAvailable) private var signingAvailable
    /// The template editor, when it is the key window.
    @FocusedValue(\.templateEditor) private var templateEditor

    var body: some Commands {
        let _ = editorRoute.openEditor = { [openWindow] in openWindow(id: SceneID.templateEditor) }
        CommandGroup(replacing: .appInfo) {
            Button("About eIDSign") { AboutPanel.show() }
        }
        CommandGroup(after: .pasteboard) {
            // A menu key equivalent works in any keyboard layout, unlike a key press handler.
            Button("Duplicate") { templateEditor?.duplicate() }
                .keyboardShortcut("d", modifiers: .command)
                .disabled(templateEditor?.canDuplicate != true)
        }
        CommandGroup(after: .importExport) {
            Divider()
            Button("Export Template…") { templateEditor?.exportTemplate() }
                .disabled(templateEditor?.canExport != true)
            Button("Import Template…") { templateEditor?.importTemplates() }
                .disabled(templateEditor == nil)
        }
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
