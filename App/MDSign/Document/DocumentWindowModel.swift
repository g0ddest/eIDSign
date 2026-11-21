import MDSignAppModel
import MDSignCore
import Observation
import PDFKit
import SwiftUI

/// One document window: the bytes (read once, shared by PDFKit and the core), the analysis, the session and the stage.
@MainActor @Observable
final class DocumentWindowModel {
    let url: URL
    /// From the same bytes that go to the core.
    let pdfDocument: PDFDocument?
    /// nil while the document is being analysed.
    private(set) var session: DocumentSession?
    @ObservationIgnored let stage = PDFStageController()
    /// The pictures of the thumbnail strip, rendered from the same bytes.
    @ObservationIgnored let thumbnails = PageThumbnails()
    var currentPageIndex = 0
    var zoomPercent = 100
    /// The date shown in the stamp; moves to the next value at every minute boundary.
    var previewDate = Date()
    /// Result mode (signing task).
    var result: SigningOutcome?
    /// The window's own undo manager: the document's would mark this read-only document as edited.
    @ObservationIgnored let undoManager = UndoManager()

    @ObservationIgnored private let data: Data
    @ObservationIgnored private let app: AppModel
    @ObservationIgnored private var loadStarted = false
    @ObservationIgnored private var clock: Task<Void, Never>?

    var pageCount: Int { pdfDocument.map { $0.isLocked ? 0 : $0.pageCount } ?? 0 }

    init(document: PDFFileDocument, url: URL, app: AppModel) {
        self.url = url
        self.app = app
        data = document.data
        pdfDocument = PDFDocument(data: document.data)
        stage.undoManager = undoManager
        stage.onPageChange = { [weak self] index in
            guard let self, self.currentPageIndex != index else { return }
            self.currentPageIndex = index
        }
        stage.onScaleChange = { [weak self] percent in
            guard let self, self.zoomPercent != percent else { return }
            self.zoomPercent = percent
        }
        stage.previewDate = { [weak self] in self?.previewDate ?? Date() }
        stage.setDocument(pdfDocument)
        thumbnails.setDocument(pdfDocument, data: document.data)
        trackLibrary()
        startClock()
    }

    func load() async {
        guard !loadStarted else { return }
        loadStarted = true
        let data = data
        // A password-protected document is not readable by PDFKit: no page geometry (the core says "encrypted").
        let pages: [PageGeometry]? = pdfDocument.flatMap { document in
            document.isLocked ? nil : (0..<document.pageCount).compactMap { document.page(at: $0).map(PageGeometry.init(pdfKitPage:)) }
        }
        let analysis = await Task.detached(priority: .userInitiated) {
            DocumentAnalysis.analyze(data: data, pdfKitPages: pages)
        }.value
        let session = DocumentSession(sourceURL: url, data: data, analysis: analysis, library: app.library,
                                      settings: app.settings, card: app.card)
        self.session = session
        stage.attach(session: session)
    }

    /// A template changed behind the stamp: its rectangle takes the new proportions.
    private func trackLibrary() {
        withObservationTracking {
            _ = app.library.revision
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.session?.normalizeAspect()
                self?.trackLibrary()
            }
        }
    }

    private func startClock() {
        clock = Task { [weak self] in
            while !Task.isCancelled {
                let now = Date.now.timeIntervalSinceReferenceDate
                let untilNextMinute = 60 - now.truncatingRemainder(dividingBy: 60)
                try? await Task.sleep(for: .seconds(untilNextMinute + 0.05))
                guard let self else { return }
                self.previewDate = Date()
            }
        }
    }

    // MARK: Page navigation

    var canGoToPreviousPage: Bool { currentPageIndex > 0 }
    var canGoToNextPage: Bool { currentPageIndex < pageCount - 1 }
    func goToPreviousPage() { goToPage(currentPageIndex - 1) }
    func goToNextPage() { goToPage(currentPageIndex + 1) }

    /// Shows the page in the stage; an index outside the document does nothing.
    func goToPage(_ index: Int) {
        guard (0..<pageCount).contains(index) else { return }
        stage.goToPage(index)
    }
}

extension FocusedValues {
    @Entry var documentWindow: DocumentWindowModel?
}
