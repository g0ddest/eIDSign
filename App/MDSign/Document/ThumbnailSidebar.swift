import PDFKit
import SwiftUI

/// The thumbnail strip of the sidebar; it follows the stage's page view.
struct ThumbnailSidebar: NSViewRepresentable {
    let stage: PDFStageController

    func makeNSView(context: Context) -> PDFThumbnailView { stage.thumbnailView }
    func updateNSView(_ view: PDFThumbnailView, context: Context) {}
}
