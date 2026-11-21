import SwiftUI
import UniformTypeIdentifiers

/// Creates the window model once per window: the document's bytes are parsed one time, whatever SwiftUI re-evaluates.
@MainActor private final class ModelHolder {
    private var model: DocumentWindowModel?

    func model(document: PDFFileDocument, url: URL, app: AppModel) -> DocumentWindowModel {
        if let model { return model }
        let created = DocumentWindowModel(document: document, url: url, app: app)
        model = created
        return created
    }
}

/// A document window laid out like Preview: thumbnails on the left, the page with the stamp in the centre and
/// the inspector (the signing task fills it) on the right.
struct DocumentWindow: View {
    @Environment(AppModel.self) private var app
    let document: PDFFileDocument
    let fileURL: URL?

    @State private var holder = ModelHolder()

    var body: some View {
        DocumentContent(model: holder.model(document: document, url: fileURL ?? URL(fileURLWithPath: "/Untitled.pdf"), app: app))
            .background(WindowAnchor(kind: .document, presence: app.presence))
    }
}

private struct DocumentContent: View {
    let model: DocumentWindowModel

    @Environment(\.openDocument) private var openDocument
    @State private var showingImporter = false
    @State private var inspectorShown = true

    var body: some View {
        NavigationSplitView {
            ThumbnailSidebar(model: model, onDropFiles: openPDFs)
                .navigationSplitViewColumnWidth(min: 120, ideal: 140, max: 220)
        } detail: {
            VStack(spacing: 0) {
                DocumentBanners(model: model) { showingImporter = true }
                PDFStage(stage: model.stage)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .inspector(isPresented: $inspectorShown) {
                Color.clear   // the signer, template and output sections arrive with the inspector task
                    .inspectorColumnWidth(min: 240, ideal: 280, max: 360)
            }
        }
        .frame(minWidth: 640, minHeight: 420)
        .toolbar { DocumentToolbar(model: model) }
        .focusedSceneValue(\.documentWindow, model)
        .task { await model.load() }
        .onAppear { model.stage.onDropFiles = { $0.forEach(open) } }
        .fileImporter(isPresented: $showingImporter, allowedContentTypes: [.pdf]) { result in
            if case .success(let url) = result { open(url) }
        }
        // A PDF dropped on a document window opens in a window of its own (G15).
        .dropDestination(for: URL.self) { urls, _ in openPDFs(urls) }
    }

    /// Opens the PDFs among dropped files, each in a window of its own; false if there were none. The window and the
    /// thumbnail strip drop here; the page view filters its drops itself and calls `open`.
    private func openPDFs(_ urls: [URL]) -> Bool {
        let pdfs = urls.filter { UTType(filenameExtension: $0.pathExtension)?.conforms(to: .pdf) == true }
        pdfs.forEach(open)
        return !pdfs.isEmpty
    }

    private func open(_ url: URL) {
        Task { try? await openDocument(at: url) }
    }
}
