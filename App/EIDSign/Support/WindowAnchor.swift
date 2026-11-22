import AppKit
import SwiftUI

/// Put in the background of a window's root view. From the AppKit side it gives the window its accessibility
/// identifier (SwiftUI's own modifier does not do that for windows, and SwiftUI relabels windows with the scene id,
/// so the value is re-asserted whenever it changes) and reports the window to `WindowPresence`: once when it is
/// attached or comes back, once when it closes or the view leaves it. SwiftUI's onAppear/onDisappear promise neither.
struct WindowAnchor: NSViewRepresentable {
    let kind: WindowPresence.Kind
    let presence: WindowPresence
    var identifier: String?

    func makeNSView(context: Context) -> AnchorView {
        AnchorView(kind: kind, presence: presence, identifier: identifier)
    }

    func updateNSView(_ view: AnchorView, context: Context) {}

    final class AnchorView: NSView {
        private let kind: WindowPresence.Kind
        private let presence: WindowPresence
        private let windowIdentifier: String?
        private var identifierObservation: NSKeyValueObservation?
        private var reported = false

        init(kind: WindowPresence.Kind, presence: WindowPresence, identifier: String?) {
            self.kind = kind
            self.presence = presence
            self.windowIdentifier = identifier
            super.init(frame: .zero)
        }

        @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            detach()
            guard let window else { return }
            assertIdentifier(on: window)
            if windowIdentifier != nil {
                identifierObservation = window.observe(\.identifier, options: [.new]) { [weak self] window, _ in
                    MainActor.assumeIsolated { self?.assertIdentifier(on: window) }
                }
            }
            // Selector-based observers are removed automatically when this view is deallocated.
            NotificationCenter.default.addObserver(self, selector: #selector(windowWillClose(_:)),
                                                   name: NSWindow.willCloseNotification, object: window)
            NotificationCenter.default.addObserver(self, selector: #selector(windowBecameKey(_:)),
                                                   name: NSWindow.didBecomeKeyNotification, object: window)
            report(appeared: true)
        }

        private func detach() {
            identifierObservation = nil
            NotificationCenter.default.removeObserver(self)
            report(appeared: false)
        }

        private func assertIdentifier(on window: NSWindow) {
            guard let windowIdentifier else { return }
            let wanted = NSUserInterfaceItemIdentifier(windowIdentifier)
            if window.identifier != wanted { window.identifier = wanted }   // only when different: no feedback loop
        }

        /// Each transition is counted once, so the counts cannot drift.
        private func report(appeared: Bool) {
            guard appeared != reported else { return }
            reported = appeared
            if appeared { presence.appeared(kind) } else { presence.disappeared(kind) }
        }

        @objc private func windowWillClose(_ note: Notification) { report(appeared: false) }

        /// A closed window that is shown again keeps its view, so `viewDidMoveToWindow` does not run for it.
        @objc private func windowBecameKey(_ note: Notification) { report(appeared: true) }
    }
}
