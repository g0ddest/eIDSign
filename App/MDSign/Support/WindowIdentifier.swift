import AppKit
import SwiftUI

/// Gives the hosting NSWindow an accessibility identifier. SwiftUI puts the scene id there itself, shortly after
/// the window appears, so the identifier is set again a moment later.
struct WindowIdentifier: NSViewRepresentable {
    let identifier: String

    init(_ identifier: String) { self.identifier = identifier }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        apply(to: view)
        return view
    }

    func updateNSView(_ view: NSView, context: Context) { apply(to: view) }

    private func apply(to view: NSView) {
        let id = NSUserInterfaceItemIdentifier(identifier)
        for delay in [0.0, 0.3, 1.0] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak view] in view?.window?.identifier = id }
        }
    }
}
