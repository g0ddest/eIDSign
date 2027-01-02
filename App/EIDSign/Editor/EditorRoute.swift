import Foundation
import Observation

/// "Edit template…" puts the template's id here; the template editor reads it. `.eidstamp` files opened with eIDSign
/// (a double-click in Finder, a drop on the Dock icon) wait here until the editor imports them.
@MainActor @Observable
final class EditorRoute {
    var templateID: UUID?
    /// Files for the editor to import, oldest first; the editor takes them (`takePendingImports`) once it is on screen.
    private(set) var pendingImports: [URL] = []
    /// Opens the editor window, or brings it to the front: SwiftUI's `openWindow`, handed over by the menu bar's
    /// commands (`EIDSignCommands`), which exist as long as the app runs — a request from AppKit has no view of its own.
    /// SwiftUI builds the menu bar before the app finishes launching, so before any file arrives; were it missing,
    /// the files would wait for the editor's next opening.
    @ObservationIgnored var openEditor: (@MainActor () -> Void)?

    /// Queues `urls` for the editor and shows the editor, opening its window if it is closed. The window opens on the
    /// next turn of the run loop: a file that launches the app comes before launching has finished.
    func importFiles(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        pendingImports += urls
        Task { @MainActor [weak self] in self?.openEditor?() }
    }

    func takePendingImports() -> [URL] {
        defer { pendingImports = [] }
        return pendingImports
    }
}
