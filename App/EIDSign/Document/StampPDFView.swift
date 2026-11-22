import AppKit
import PDFKit
import UniformTypeIdentifiers

/// PDF files carried by a drag.
@MainActor enum PDFDrag {
    static func urls(in info: any NSDraggingInfo) -> [URL] {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [
            .urlReadingFileURLsOnly: true, .urlReadingContentsConformToTypes: [UTType.pdf.identifier]]
        return info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL] ?? []
    }
}

/// The page view. Differences from `PDFView`: a double click on a page reports the page and the point instead of
/// selecting a word, and PDF files dropped on it are handed on (PDFView itself refuses them, and as the deepest
/// registered view it would also keep them from the window's drop destination).
final class StampPDFView: PDFView {
    /// The page under the pointer and the point in PDFKit's page space (`convert(_:to:)`).
    var onDoubleClick: ((_ page: PDFPage, _ pointInPage: CGPoint) -> Void)?
    var onDropFiles: (([URL]) -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([.fileURL, NSPasteboard.PasteboardType("NSFilenamesPboardType")])
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func mouseDown(with event: NSEvent) {
        guard event.clickCount >= 2 else {
            super.mouseDown(with: event)
            return
        }
        let point = convert(event.locationInWindow, from: nil)
        guard let page = page(for: point, nearest: false) else { return }
        onDoubleClick?(page, convert(point, to: page))
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        PDFDrag.urls(in: sender).isEmpty ? [] : .copy
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        PDFDrag.urls(in: sender).isEmpty ? [] : .copy
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        let urls = PDFDrag.urls(in: sender)
        guard !urls.isEmpty else { return false }
        onDropFiles?(urls)
        return true
    }
}
