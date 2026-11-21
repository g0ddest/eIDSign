import AppKit
import PDFKit
import SwiftUI

/// Holds the thumbnail strip. Every thumbnail is an image view registered for file drags that refuses PDFs, and a drag
/// goes to the deepest registered view without falling back to a parent, so the strip's views are unregistered and
/// this view takes PDF drops for the window (they open in a new window). Thumbnails are created lazily; the
/// registration is cleared on every layout pass and when the page view reports a change.
final class ThumbnailContainerView: NSView {
    var onDropFiles: (([URL]) -> Void)?

    init(thumbnails: PDFThumbnailView) {
        super.init(frame: .zero)
        thumbnails.frame = bounds
        thumbnails.autoresizingMask = [.width, .height]
        addSubview(thumbnails)
        registerForDraggedTypes([.fileURL])
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        clearRegistrations(in: self)
    }

    override func didAddSubview(_ subview: NSView) {
        super.didAddSubview(subview)
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.clearRegistrations(in: self)
        }
    }

    private func clearRegistrations(in view: NSView) {
        for child in view.subviews {
            child.unregisterDraggedTypes()
            clearRegistrations(in: child)
        }
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        MainActor.assumeIsolated { PDFDrag.urls(in: sender).isEmpty ? [] : .copy }
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        let urls = PDFDrag.urls(in: sender)
        guard !urls.isEmpty else { return false }
        onDropFiles?(urls)
        return true
    }
}

/// The thumbnail strip of the sidebar; it follows the stage's page view.
struct ThumbnailSidebar: NSViewRepresentable {
    let stage: PDFStageController

    func makeNSView(context: Context) -> ThumbnailContainerView {
        let container = ThumbnailContainerView(thumbnails: stage.thumbnailView)
        container.onDropFiles = { stage.onDropFiles?($0) }
        return container
    }

    func updateNSView(_ view: ThumbnailContainerView, context: Context) {}
}
