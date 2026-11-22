import SwiftUI

enum SceneID {
    static let start = "start"
    static let templateEditor = "template-editor"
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
        .commands { EIDSignCommands() }

        Window(appName, id: SceneID.start) {
            StartWindow().environment(model)
        }
        .defaultLaunchBehavior(.presented)
        .restorationBehavior(.disabled)
        .windowResizability(.contentSize)

        Window("Template Editor", id: SceneID.templateEditor) {
            TemplateEditorPlaceholder().environment(model)
        }

        Settings {
            SettingsView().environment(model)
        }
    }
}
