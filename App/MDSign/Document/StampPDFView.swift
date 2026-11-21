import AppKit
import PDFKit

/// The page view. Differences from `PDFView`: a double click on a page reports the page and the point instead of
/// selecting a word, and ⌘Z / ⇧⌘Z undo and redo the stamp moves in the window's own undo manager (the document's
/// undo manager would mark the read-only document as edited).
final class StampPDFView: PDFView, NSMenuItemValidation {
    /// The page under the pointer and the point in PDFKit's page space (`convert(_:to:)`).
    var onDoubleClick: ((_ page: PDFPage, _ pointInPage: CGPoint) -> Void)?
    var stampUndoManager: UndoManager?

    override func mouseDown(with event: NSEvent) {
        guard event.clickCount >= 2 else {
            super.mouseDown(with: event)
            return
        }
        let point = convert(event.locationInWindow, from: nil)
        guard let page = page(for: point, nearest: false) else { return }
        onDoubleClick?(page, convert(point, to: page))
    }

    @objc func undo(_ sender: Any?) { stampUndoManager?.undo() }
    @objc func redo(_ sender: Any?) { stampUndoManager?.redo() }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(undo(_:)):
            if let manager = stampUndoManager { item.title = manager.undoMenuItemTitle }
            return stampUndoManager?.canUndo ?? false
        case #selector(redo(_:)):
            if let manager = stampUndoManager { item.title = manager.redoMenuItemTitle }
            return stampUndoManager?.canRedo ?? false
        default:
            return item.action.map { responds(to: $0) } ?? false
        }
    }
}
