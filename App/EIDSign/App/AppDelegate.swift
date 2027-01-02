import AppKit
import UniformTypeIdentifiers

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        // Without this, launching may show an Open panel instead of the start window.
        UserDefaults.standard.register(defaults: ["NSShowAppCentricOpenPanelInsteadOfUntitledFile": false])
        MainActor.assumeIsolated {
            if AppModel.shared.environment.testDarkAppearance { NSApp.appearance = NSAppearance(named: .darkAqua) }
            #if DEBUG
            if let url = AppModel.shared.environment.testLaunchFile { application(NSApp, open: [url]) }
            #endif
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        MainActor.assumeIsolated { AppModel.shared.start() }
    }

    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool { false }

    /// Files opened with eIDSign — a double-click in Finder, a drop on the Dock icon, "Open With" — that SwiftUI does
    /// not open itself: it takes PDFs to the DocumentGroup and hands the rest here. Stamp templates go to the template
    /// editor, which imports them (at launch too: they wait until it is on screen). Anything else goes to the
    /// document controller, which opens it or says why not.
    func application(_ application: NSApplication, open urls: [URL]) {
        MainActor.assumeIsolated {
            let templates = urls.filter(UTType.isStampTemplate)
            AppModel.shared.editorRoute.importFiles(templates)
            for url in urls where !UTType.isStampTemplate(url) {
                NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { _, _, error in
                    if let error { NSApp.presentError(error) }
                }
            }
        }
    }

    /// Defence in depth: AppKit itself refuses to terminate while a sheet is attached ("App termination
    /// blocked by modal sheet"), before this method is asked, and the signing sheet is attached whenever a signing runs
    /// or a signed PDF is held only in memory. So these alerts cover only states without an attached sheet.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        MainActor.assumeIsolated {
            let activity = AppModel.shared.signingActivity
            if activity.activeSignings > 0 {
                let alert = NSAlert()
                alert.messageText = Messages.signingInProgressTitle
                alert.informativeText = Messages.signingInProgressBody
                alert.addButton(withTitle: Messages.ok)
                alert.runModal()
                return .terminateCancel
            }
            if activity.unsavedResults > 0 {
                let alert = NSAlert()
                alert.messageText = Messages.unsavedResultTitle
                alert.informativeText = Messages.unsavedResultBody
                alert.addButton(withTitle: Messages.dontQuit)
                alert.addButton(withTitle: Messages.quit)
                return alert.runModal() == .alertSecondButtonReturn ? .terminateNow : .terminateCancel
            }
            return .terminateNow
        }
    }
}
