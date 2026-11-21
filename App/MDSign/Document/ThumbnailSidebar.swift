import AppKit
import PDFKit
import SwiftUI

/// A transparent view above the strip that takes PDF file drops. The thumbnails are image views registered for file
/// drags that refuse PDFs, and PDFKit creates them lazily, so they cannot be cleaned up in advance. AppKit offers a drag
/// to the topmost registered view under the pointer, which is this one; `hitTest` returns nil, so mouse events still
/// reach the thumbnails.
final class ThumbnailDropView: NSView {
    var onDropFiles: (([URL]) -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([.fileURL])
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        MainActor.assumeIsolated { PDFDrag.urls(in: sender).isEmpty ? [] : .copy }
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        MainActor.assumeIsolated { PDFDrag.urls(in: sender).isEmpty ? [] : .copy }
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        let urls = PDFDrag.urls(in: sender)
        guard !urls.isEmpty else { return false }
        onDropFiles?(urls)
        return true
    }
}

/// Holds the thumbnail strip with the drop view above it. The thumbnails' own registrations are cleared as well, on every
/// layout pass, when a view is added and whenever the strip scrolls (the moments PDFKit creates thumbnails), so no
/// thumbnail can refuse a PDF; this view is registered too, so a drop on the strip reaches it either way.
final class ThumbnailContainerView: NSView {
    let dropView = ThumbnailDropView(frame: .zero)
    private let thumbnails: PDFThumbnailView
    private var observedClip: NSClipView?

    init(thumbnails: PDFThumbnailView) {
        self.thumbnails = thumbnails
        super.init(frame: .zero)
        registerForDraggedTypes([.fileURL])
        for view in [thumbnails, dropView] {
            view.frame = bounds
            view.autoresizingMask = [.width, .height]
            addSubview(view)
        }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        refreshRegistrations()
    }

    override func didAddSubview(_ subview: NSView) {
        super.didAddSubview(subview)
        DispatchQueue.main.async { [weak self] in self?.refreshRegistrations() }
    }

    @objc private func stripScrolled(_ note: Notification) { refreshRegistrations() }

    private func refreshRegistrations() {
        clearRegistrations(in: thumbnails)
        thumbnails.unregisterDraggedTypes()
        if let clip = findClipView(in: thumbnails), clip !== observedClip {
            observedClip = clip
            clip.postsBoundsChangedNotifications = true
            NotificationCenter.default.addObserver(self, selector: #selector(stripScrolled(_:)),
                                                   name: NSView.boundsDidChangeNotification, object: clip)
        }
    }

    private func clearRegistrations(in view: NSView) {
        for child in view.subviews {
            child.unregisterDraggedTypes()
            clearRegistrations(in: child)
        }
    }

    private func findClipView(in view: NSView) -> NSClipView? {
        if let clip = view as? NSClipView { return clip }
        for child in view.subviews { if let found = findClipView(in: child) { return found } }
        return nil
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        MainActor.assumeIsolated { PDFDrag.urls(in: sender).isEmpty ? [] : .copy }
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        MainActor.assumeIsolated { PDFDrag.urls(in: sender).isEmpty ? [] : .copy }
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        let urls = PDFDrag.urls(in: sender)
        guard !urls.isEmpty else { return false }
        dropView.onDropFiles?(urls)
        return true
    }

    /// Takes the space the sidebar gives; the strip's own size must not size the window.
    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric) }
}

/// The thumbnail strip of the sidebar; it follows the stage's page view.
struct ThumbnailSidebar: NSViewRepresentable {
    let stage: PDFStageController

    func makeNSView(context: Context) -> ThumbnailContainerView {
        let container = ThumbnailContainerView(thumbnails: stage.thumbnailView)
        container.dropView.onDropFiles = { stage.onDropFiles?($0) }
        return container
    }

    func updateNSView(_ view: ThumbnailContainerView, context: Context) {}

    /// An unspecified or infinite proposal means "as you wish": a modest size, not infinity.
    private static func finite(_ value: CGFloat?, _ fallback: CGFloat) -> CGFloat {
        guard let value, value.isFinite else { return fallback }
        return value
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: ThumbnailContainerView, context: Context) -> CGSize? {
        CGSize(width: Self.finite(proposal.width, 140), height: Self.finite(proposal.height, 300))
    }
}
