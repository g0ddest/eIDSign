import AppKit
import EIDSignAppModel
import Observation
import PDFKit
import SwiftUI

/// Holds the page view with the stamp overlay on top of it; reports layout changes to the stage.
final class StageContainerView: NSView, NSMenuItemValidation {
    var onLayout: (() -> Void)?
    var onAttach: (() -> Void)?
    /// ⌘Z / ⇧⌘Z undo and redo the stamp moves here, in the window's own undo manager (the document's would mark
    /// the read-only document as edited). This view is the page view's superview, so it is in the responder chain
    /// whenever the page view has focus, and PDFView's own menu validation stays untouched.
    var stampUndoManager: UndoManager?

    @objc func undo(_ sender: Any?) { stampUndoManager?.undo() }
    @objc func redo(_ sender: Any?) { stampUndoManager?.redo() }

    override init(frame: NSRect) {
        super.init(frame: frame)
        clipsToBounds = true
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityIdentifier(AXID.Doc.stage)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(undo(_:)):
            if let manager = stampUndoManager { item.title = manager.undoMenuItemTitle }
            return stampUndoManager?.canUndo ?? false
        case #selector(redo(_:)):
            if let manager = stampUndoManager { item.title = manager.redoMenuItemTitle }
            return stampUndoManager?.canRedo ?? false
        default:
            return true
        }
    }

    /// The stage takes whatever space it is given. Without this SwiftUI sized it by the page view's content (many
    /// thousand points for a long document), which pushed the banners above the window.
    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric) }

    override func layout() {
        super.layout()
        onLayout?()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { onAttach?() }
    }
}

/// Owns the page view and the stamp overlay of one document window, and runs the stamp gestures (the thumbnail strip
/// is SwiftUI, `ThumbnailSidebar`). All geometry goes through PDFKit's `convert` and `PageGeometry`, so rotated pages
/// and CropBoxes land where they are drawn: the overlay shows `session.effectivePlacement`, the same value the
/// signature uses.
@MainActor
final class PDFStageController: NSObject {
    private struct Gesture {
        let start: StampPlacement
        let startFrame: CGRect      // the stamp (without the marker margin) in container coordinates
        let startMouse: CGPoint
        let corner: Corner?
    }

    let pdfView = StampPDFView()
    let containerView = StageContainerView()
    private(set) var overlay: StampOverlayView!

    var onPageChange: ((Int) -> Void)?
    var onScaleChange: ((Int) -> Void)?
    /// The date shown in the stamp; read inside the overlay refresh, so a change redraws it.
    var previewDate: () -> Date = { Date() }
    var undoManager: UndoManager? {
        get { containerView.stampUndoManager }
        set { containerView.stampUndoManager = newValue }
    }

    /// PDF files dropped on the page.
    var onDropFiles: (([URL]) -> Void)? {
        get { pdfView.onDropFiles }
        set { pdfView.onDropFiles = newValue }
    }

    /// PDFKit's inner scroll view: it scrolls and zooms (the PDFView itself does not handle those events).
    var pageScrollView: NSScrollView? { pdfView.documentView?.enclosingScrollView }

    private(set) var session: DocumentSession?
    private var gesture: Gesture?
    private var observedClipView: NSClipView?
    private var wantsReveal = false
    /// The stamp is not shown until the first reveal has put the page and zoom in their final place.
    private var awaitingReveal = false
    /// Grows with every `track()`: a change reported to an older registration (a replaced session's) is ignored.
    private var trackingGeneration = 0
    /// Result mode (spec UI §4): no stamp overlay and no stamp gestures; the reveal shows the signed stamp instead.
    private var resultMode = false
    private var resultPage: Int?
    private var resultRect: CGRect?

    private static let zoomStep = 1.25

    override init() {
        super.init()
        overlay = StampOverlayView(stage: self)
        overlay.isHidden = true

        pdfView.displayMode = .singlePageContinuous
        pdfView.displayDirection = .vertical
        pdfView.autoScales = true
        pdfView.displaysPageBreaks = true
        pdfView.backgroundColor = .underPageBackgroundColor
        pdfView.acceptsDraggedFiles = false
        pdfView.onDoubleClick = { [weak self] page, point in self?.doubleClick(on: page, at: point) }

        containerView.addSubview(pdfView)
        containerView.addSubview(overlay)
        containerView.onLayout = { [weak self] in self?.layoutChanged() }
        containerView.onAttach = { [weak self] in
            guard let self else { return }
            DispatchQueue.main.async { self.containerView.window?.makeFirstResponder(self.pdfView) }
        }

        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(scaleChanged), name: .PDFViewScaleChanged, object: pdfView)
        center.addObserver(self, selector: #selector(pageChanged), name: .PDFViewPageChanged, object: pdfView)
        center.addObserver(self, selector: #selector(viewportChanged), name: .PDFViewVisiblePagesChanged, object: pdfView)
        center.addObserver(self, selector: #selector(viewportChanged), name: .PDFViewDocumentChanged, object: pdfView)
    }

    // MARK: Document and session

    /// A locked document is not shown at all (its pages cannot be read).
    func setDocument(_ document: PDFDocument?) {
        pdfView.document = (document?.isLocked ?? true) ? nil : document
        pdfView.autoScales = true
        observeClipView()
        reportScale()
    }

    func attach(session: DocumentSession) {
        self.session = session
        wantsReveal = session.analysis.issue == nil
        awaitingReveal = wantsReveal
        refreshOverlay()
        track()
        layoutChanged()
    }

    /// Re-runs `refreshOverlay` whenever anything the overlay shows changes (placement, template, card, date,
    /// visibility). The inputs are read first, in every state: `refreshOverlay` returns before reading them in result
    /// mode and before the first reveal, and a registration that read nothing would never fire again.
    private func track() {
        trackingGeneration += 1
        let generation = trackingGeneration
        withObservationTracking {
            readOverlayInputs()
            refreshOverlay()
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.trackingGeneration == generation else { return }
                self.track()
            }
        }
    }

    private func readOverlayInputs() {
        guard let session else { return }
        _ = session.isVisible
        _ = session.effectivePlacement
        _ = session.template
        _ = session.stampData(at: previewDate())
    }

    // MARK: Commands

    func zoomIn() { setScale(pdfView.scaleFactor * Self.zoomStep) }
    func zoomOut() { setScale(pdfView.scaleFactor / Self.zoomStep) }
    func actualSize() { setScale(1) }

    private func setScale(_ scale: CGFloat) {
        pdfView.autoScales = false
        pdfView.minScaleFactor = 0.1
        pdfView.maxScaleFactor = 8
        pdfView.scaleFactor = min(max(scale, 0.1), 8)
        reportScale()
        refreshOverlay()
    }

    func goToPage(_ index: Int) {
        guard let document = pdfView.document, let page = document.page(at: index) else { return }
        pdfView.go(to: page)
        onPageChange?(index)
        refreshOverlay()
    }

    /// Result mode: the overlay goes away for good and the new signature's stamp (`rect` in the page's own space on
    /// `page`; nil for an invisible signature) is scrolled into view, now if the view is laid out, else at the first reveal.
    func enterResultMode(showing page: Int?, around rect: CGRect?) {
        resultMode = true
        resultPage = page
        resultRect = rect
        refreshOverlay()
        if !wantsReveal, containerView.bounds.width > 1, pdfView.document != nil { revealStamp() }
    }

    /// «Добавить подпись»: the overlay and its gestures come back, and the page scrolls to the new stamp (or, before
    /// the session is attached, at the first reveal).
    func leaveResultMode() {
        guard resultMode else { return }
        resultMode = false
        resultPage = nil
        resultRect = nil
        guard session != nil, containerView.bounds.width > 1, pdfView.document != nil else {
            refreshOverlay()
            return
        }
        if wantsReveal {
            // A session attached since the last layout (the document was replaced): PDFKit lays the new pages out
            // first, and no layout pass may come by itself.
            wantsReveal = false
            DispatchQueue.main.async { [weak self] in self?.revealStamp() }
        } else {
            revealStamp()
        }
    }

    /// Scrolls so that the stamp and a little of the page around it are visible (result mode: the signed stamp).
    func revealStamp() {
        awaitingReveal = false
        if resultMode {
            guard let resultPage, let page = pdfView.document?.page(at: resultPage) else { return }
            if let resultRect {
                pdfView.go(to: resultRect.insetBy(dx: -24, dy: -24), on: page)
                pageChanged()
            } else {
                goToPage(resultPage)
            }
            return
        }
        guard let session, session.analysis.issue == nil, let document = pdfView.document else { return }
        let placement = session.effectivePlacement
        guard let page = document.page(at: placement.pageIndex), let geometry = geometry(placement.pageIndex) else { return }
        let pageRect = geometry.pageRect(fromVisible: placement.rect).insetBy(dx: -24, dy: -24)
        pdfView.go(to: pageRect, on: page)
        pageChanged()
        refreshOverlay()
    }

    // MARK: Notifications

    @objc private func scaleChanged() {
        reportScale()
        refreshOverlay()
    }

    @objc private func pageChanged() {
        if let page = pdfView.currentPage, let document = pdfView.document {
            let index = document.index(for: page)
            if index != NSNotFound { onPageChange?(index) }
        }
        refreshOverlay()
    }

    @objc private func viewportChanged() {
        observeClipView()
        refreshOverlay()
    }

    private func reportScale() {
        onScaleChange?(Int((pdfView.scaleFactor * 100).rounded()))
    }

    private func layoutChanged() {
        pdfView.frame = containerView.bounds
        observeClipView()
        reportScale()
        refreshOverlay()
        if wantsReveal, containerView.bounds.width > 1, containerView.bounds.height > 1, pdfView.document != nil {
            wantsReveal = false
            // PDFKit lays the pages out after the first pass; reveal once it has.
            DispatchQueue.main.async { [weak self] in self?.revealStamp() }
        }
    }

    /// Scrolling moves the page under the overlay; the clip view says when.
    private func observeClipView() {
        guard let clip = pageScrollView?.contentView, clip !== observedClipView else { return }
        if let old = observedClipView { NotificationCenter.default.removeObserver(self, name: NSView.boundsDidChangeNotification, object: old) }
        observedClipView = clip
        clip.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(viewportChanged),
                                               name: NSView.boundsDidChangeNotification, object: clip)
    }

    // MARK: Overlay

    private func geometry(_ pageIndex: Int) -> PageGeometry? {
        guard let session, session.analysis.pages.indices.contains(pageIndex) else { return nil }
        return session.analysis.pages[pageIndex]
    }

    /// Places the overlay over the stamp and renders its picture. Everything it reads from the session is tracked.
    private func refreshOverlay() {
        guard let session, !resultMode, !awaitingReveal, session.analysis.issue == nil, session.isVisible,
              let document = pdfView.document else {
            overlay.isHidden = true
            return
        }
        let placement = session.effectivePlacement
        guard let page = document.page(at: placement.pageIndex), let geometry = geometry(placement.pageIndex) else {
            overlay.isHidden = true
            return
        }
        let inPDFView = pdfView.convert(geometry.pageRect(fromVisible: placement.rect), from: page)
        let frame = containerView.convert(inPDFView, from: pdfView).standardized
        guard frame.width > 1, frame.height > 1, frame.origin.x.isFinite, frame.origin.y.isFinite else {
            overlay.isHidden = true
            return
        }
        let margin = StampOverlayView.margin
        overlay.frame = frame.insetBy(dx: -margin, dy: -margin)
        overlay.isHidden = false

        let backing = containerView.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        let pixels = CGSize(width: max(1, (frame.width * backing).rounded()), height: max(1, (frame.height * backing).rounded()))
        let date = previewDate()
        let image = session.stampImage(pixelSize: pixels, date: date)
        let label = session.template.map { $0.template.plainText(data: session.stampData(at: date)) }?
            .replacingOccurrences(of: "\n", with: " / ") ?? ""
        let r = placement.rect
        let value = "page=\(placement.pageIndex + 1) x=\(Int(r.minX.rounded())) y=\(Int(r.minY.rounded())) "
            + "w=\(Int(r.width.rounded())) h=\(Int(r.height.rounded()))"
        overlay.show(image: image, size: frame.size, label: label, value: value)
    }

    // MARK: Gestures

    func beginGesture(corner: Corner?, mouse: CGPoint) {
        guard let session, !overlay.isHidden else { return }
        let margin = StampOverlayView.margin
        gesture = Gesture(start: session.effectivePlacement, startFrame: overlay.frame.insetBy(dx: margin, dy: margin),
                          startMouse: mouse, corner: corner)
    }

    func dragGesture(to mouse: CGPoint) {
        guard let session, let gesture, let document = pdfView.document else { return }
        let dx = mouse.x - gesture.startMouse.x
        let dy = mouse.y - gesture.startMouse.y
        let start = gesture.start
        if let corner = gesture.corner {
            guard let page = document.page(at: start.pageIndex), let geometry = geometry(start.pageIndex) else { return }
            let frame = gesture.startFrame
            let grabbed = CGPoint(x: corner == .topLeft || corner == .bottomLeft ? frame.minX : frame.maxX,
                                  y: corner == .bottomLeft || corner == .bottomRight ? frame.minY : frame.maxY)
            let target = pdfView.convert(CGPoint(x: grabbed.x + dx, y: grabbed.y + dy), from: containerView)
            let inPage = pdfView.convert(target, to: page)
            let visible = geometry.visibleRect(fromPage: CGRect(origin: inPage, size: .zero)).origin
            let rect = PlacementMath.resized(start.rect, dragging: corner, to: visible,
                                             aspect: start.rect.width / start.rect.height, in: geometry.visibleSize)
            session.setPlacement(StampPlacement(pageIndex: start.pageIndex, rect: rect))
        } else {
            let moved = pdfView.convert(gesture.startFrame.offsetBy(dx: dx, dy: dy), from: containerView)
            let center = CGPoint(x: moved.midX, y: moved.midY)
            guard let page = pdfView.page(for: center, nearest: true) else { return }
            let index = document.index(for: page)
            guard index != NSNotFound, let geometry = geometry(index) else { return }
            let visible = geometry.visibleRect(fromPage: pdfView.convert(moved, to: page).standardized)
            // The size comes from the start, so rounding in the conversions cannot change it.
            session.setPlacement(StampPlacement(pageIndex: index, rect: CGRect(origin: visible.origin, size: start.rect.size)))
        }
        refreshOverlay()
    }

    func endGesture() {
        defer { gesture = nil }
        guard let session, let gesture else { return }
        session.commitPlacement(from: gesture.start, undoManager: undoManager, actionName: Messages.moveStamp)
    }

    private func doubleClick(on page: PDFPage, at point: CGPoint) {
        guard let session, session.isVisible, !resultMode, session.analysis.issue == nil,
              let document = pdfView.document else { return }
        let index = document.index(for: page)
        guard index != NSNotFound, let geometry = geometry(index) else { return }
        let visible = geometry.visibleRect(fromPage: CGRect(origin: point, size: .zero)).origin
        session.placeStamp(centeredAt: visible, page: index, undoManager: undoManager, actionName: Messages.moveStamp)
        refreshOverlay()
    }
}

/// The centre of the document window.
struct PDFStage: NSViewRepresentable {
    let stage: PDFStageController

    func makeNSView(context: Context) -> StageContainerView { stage.containerView }

    /// An unspecified or infinite proposal means "as you wish": a modest size, not infinity.
    private static func finite(_ value: CGFloat?, _ fallback: CGFloat) -> CGFloat {
        guard let value, value.isFinite else { return fallback }
        return value
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: StageContainerView, context: Context) -> CGSize? {
        CGSize(width: Self.finite(proposal.width, 400), height: Self.finite(proposal.height, 300))
    }
    func updateNSView(_ view: StageContainerView, context: Context) {}
}
