import SwiftUI

enum SceneID {
    static let start = "start"
    /// Also the window's frame autosave name: renamed with the real editor so that the placeholder's small saved
    /// frame does not carry over (the editor opens at its default 1100 × 640).
    static let templateEditor = "stamp-templates"
}

extension AppModel {
    static let shared = AppModel.fromProcess()
}

@main
struct EIDSignApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    private let model = AppModel.shared
    private let appName = "eIDSign"

    var body: some Scene {
        DocumentGroup(viewing: PDFFileDocument.self) { file in
            DocumentWindow(document: file.document, fileURL: file.fileURL)
                .environment(model)
        }
        .defaultSize(width: 1180, height: 820)
        .commands { EIDSignCommands(editorRoute: model.editorRoute) }

        Window(appName, id: SceneID.start) {
            StartWindow().environment(model)
        }
        .defaultLaunchBehavior(.presented)
        .restorationBehavior(.disabled)
        .windowResizability(.contentSize)

        Window("Stamp Templates", id: SceneID.templateEditor) {
            TemplateEditorWindow(app: model).environment(model)
        }
        .defaultSize(width: 1100, height: 640)

        Settings {
            SettingsView().environment(model)
        }
    }
}
