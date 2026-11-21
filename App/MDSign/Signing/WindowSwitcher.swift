import AppKit
import MDSignAppModel
import SwiftUI

/// What the signed document's window shows besides the outcome (spec UI §4). Taken from the original's session when
/// the PIN is sent.
struct ResultDetails: Equatable {
    /// The page of a visible stamp (0-based); nil for an invisible signature.
    var stampPage: Int?
    /// The stamp's rectangle in that page's own (unrotated) space: result mode scrolls it into view.
    var stampRect: CGRect?
    /// That page has /Rotate ≠ 0: PDFKit's offscreen drawing (thumbnails, Quick Look) leaves the stamp out there (A10).
    var stampPageRotated = false
    /// The signer certificate's end of validity, named by the yellow banners (L2, L3).
    var certificateExpiry: Date?
    /// The timestamp was skipped by the «sign without a timestamp» setting rather than chosen in the sheet (TS2).
    var timestampSkippedBySettings = false
}

/// Hands a signing outcome from the original's window to the signed file's window, which opens a moment later.
/// One for the whole app.
@MainActor final class WindowSwitchRegistry {
    static let shared = WindowSwitchRegistry()

    struct Entry {
        let outcome: SigningOutcome
        let frame: NSRect
        let details: ResultDetails
        fileprivate let registered: Date
    }

    /// An entry nobody took in this time is stale (the signed file was already open in another window, say).
    private static let lifetime: TimeInterval = 30
    private var entries: [String: Entry] = [:]

    func register(_ outcome: SigningOutcome, frame: NSRect, details: ResultDetails = ResultDetails(), for url: URL) {
        entries[Self.key(url)] = Entry(outcome: outcome, frame: frame, details: details, registered: Date())
    }

    /// The entry for `url`, once: a second call returns nil.
    func take(for url: URL) -> Entry? {
        guard let entry = entries.removeValue(forKey: Self.key(url)) else { return nil }
        return Date().timeIntervalSince(entry.registered) <= Self.lifetime ? entry : nil
    }

    func isPending(_ url: URL) -> Bool { entries[Self.key(url)] != nil }

    func discard(for url: URL) { entries.removeValue(forKey: Self.key(url)) }

    private static func key(_ url: URL) -> String { url.resolvingSymlinksInPath().standardizedFileURL.path }
}

enum WindowSwitcher {
    /// Opens the signed file in a window that takes `window`'s frame and result mode, then closes `window`.
    /// False when no new window took the result (the file was already open, or opening failed); the caller then shows
    /// the result itself.
    @discardableResult
    @MainActor static func switchToSigned(_ outcome: SigningOutcome, details: ResultDetails, from window: NSWindow,
                                         openDocument: OpenDocumentAction) async -> Bool {
        let registry = WindowSwitchRegistry.shared
        let url = outcome.savedURL
        registry.register(outcome, frame: window.frame, details: details, for: url)
        do {
            try await openDocument(at: url)
        } catch {
            registry.discard(for: url)
            return false
        }
        // The new window takes the entry when it builds its model; give it a moment.
        var waits = 0
        while registry.isPending(url), waits < 50 {
            try? await Task.sleep(for: .milliseconds(100))
            waits += 1
        }
        guard !registry.isPending(url) else {
            registry.discard(for: url)
            return false
        }
        window.close()
        return true
    }
}

/// Put in the background of a window's root view: reports the NSWindow once it holds the view, and its closing.
struct WindowAccessor: NSViewRepresentable {
    let attached: @MainActor (NSWindow) -> Void
    let closing: @MainActor () -> Void

    func makeNSView(context: Context) -> AccessorView { AccessorView(attached: attached, closing: closing) }

    func updateNSView(_ view: AccessorView, context: Context) {}

    final class AccessorView: NSView {
        private let attached: @MainActor (NSWindow) -> Void
        private let closing: @MainActor () -> Void

        init(attached: @escaping @MainActor (NSWindow) -> Void, closing: @escaping @MainActor () -> Void) {
            self.attached = attached
            self.closing = closing
            super.init(frame: .zero)
        }

        @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            // Selector-based observers are removed automatically when this view is deallocated.
            NotificationCenter.default.removeObserver(self)
            guard let window else { return }
            NotificationCenter.default.addObserver(self, selector: #selector(windowWillClose(_:)),
                                                   name: NSWindow.willCloseNotification, object: window)
            attached(window)
        }

        @objc private func windowWillClose(_ note: Notification) { closing() }
    }
}
