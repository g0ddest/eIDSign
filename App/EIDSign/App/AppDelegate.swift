import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        // Without this, launching may show an Open panel instead of the start window.
        UserDefaults.standard.register(defaults: ["NSShowAppCentricOpenPanelInsteadOfUntitledFile": false])
        MainActor.assumeIsolated {
            if AppModel.shared.environment.testDarkAppearance { NSApp.appearance = NSAppearance(named: .darkAqua) }
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        MainActor.assumeIsolated { AppModel.shared.start() }
    }

    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool { false }

    /// Defence in depth (ruling A42): AppKit itself refuses to terminate while a sheet is attached ("App termination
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
