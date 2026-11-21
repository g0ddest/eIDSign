import SwiftUI

/// Placeholder content of a document window; the stage and the inspector arrive with the document tasks.
struct DocumentWindow: View {
    @Environment(AppModel.self) private var model
    let document: PDFFileDocument
    let fileURL: URL?

    var body: some View {
        Text(verbatim: fileURL?.lastPathComponent ?? "")
            .frame(minWidth: 480, minHeight: 320)
            .onAppear { model.presence.appeared(.document) }
            .onDisappear { model.presence.disappeared(.document) }
    }
}
