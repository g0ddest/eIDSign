import CoreGraphics
import Foundation
import ImageIO
import EIDSignCore
import EIDSignStamp
import Observation

/// The state of the template editor window. Every committed change is saved to the library at once (there is no
/// "Save"), so document windows see it immediately; each one is a step on the editor's own `UndoManager`.
/// Operations on the template list (new, duplicate, delete, default, restore, export, import) are not undoable.
@MainActor @Observable
public final class TemplateEditorModel {
    private struct Preview {
        /// The template as saved when the preview began: what undo returns to.
        let start: StampTemplate
        var current: StampTemplate
    }

    /// At start the library's default; changed by `selectTemplate` and the template-list operations, which end an
    /// unfinished preview first. A change clears the element selection; a `saveError` from ending the preview stays,
    /// so the alert still shows it.
    public private(set) var selectedTemplateID: UUID? {
        didSet {
            guard selectedTemplateID != oldValue else { return }
            selection = nil
            pending = nil
        }
    }
    /// The selected element of `draft`.
    public var selection: UUID?
    /// "Preview data": what the person chose, or `.card` until they choose; always `.sample` while the
    /// card offers no identity ("From Card" is inactive then), and a choice of `.card` comes back with the card.
    public var previewSource: PreviewSource {
        get { canPreviewCard ? (chosenSource ?? .card) : .sample }
        set { chosenSource = newValue }
    }
    /// The last committed change that could not be saved (it was dropped); cleared by the next successful save or
    /// `dismissSaveError`.
    public private(set) var saveError: TemplateStoreError?

    @ObservationIgnored private let library: TemplateLibrary
    @ObservationIgnored private let card: CardStatus
    @ObservationIgnored private let actionName: (EditorAction) -> String
    /// `suggestedExportName` for a template whose name leaves nothing usable.
    @ObservationIgnored private let untitledName: String
    /// A gesture or typing in progress: shown in `draft`, saved and made undoable by `endPreview`.
    private var pending: Preview?
    /// How many previews have started (`pendingPreviewID`).
    private var previewCount = 0
    /// The person's choice in "Preview data"; nil until they make one.
    private var chosenSource: PreviewSource?
    /// `canEncodeQR` by substituted text; CIQRCodeGenerator is too slow to run for every read of `layers`/`warnings`.
    @ObservationIgnored private var qrEncodable: [String: Bool] = [:]
    /// The identity's values for `previewData` (parsed from its certificate), for the identity they came from.
    @ObservationIgnored private var identityData: (identity: SigningIdentity, data: StampData)?

    /// `actionName` names the undo steps and `untitledName` is the export file name of a template without a usable
    /// name (the app's localized strings).
    public init(library: TemplateLibrary, card: CardStatus, actionName: @escaping (EditorAction) -> String = { "\($0)" },
                untitledName: String = "Template") {
        self.library = library
        self.card = card
        self.actionName = actionName
        self.untitledName = untitledName
        selectedTemplateID = library.defaultID
    }

    // MARK: Derived state

    /// The working copy of the selected template: the library's version, or the preview in progress.
    public var draft: StampTemplate? { pending?.current ?? loaded?.template }

    /// A gesture or typing has changed the draft but is not saved yet (`endPreview` saves it).
    public var hasPendingPreview: Bool { pending != nil }

    /// Identifies the preview in progress (nil when there is none); each preview that starts gets a new one. A control
    /// that ends its preview later (the colour well, after a pause) ends it only while it is still the one it began.
    public var pendingPreviewID: Int? { pending == nil ? nil : previewCount }

    /// The card offers an identity, so "From Card" can be chosen.
    public var canPreviewCard: Bool { Self.identity(of: card) != nil }

    /// The save panel's file name for exporting the selected template (nil without one): its name without `/`, `:`
    /// and control characters, leading dots and surrounding spaces, at most 200 UTF-8 bytes; `untitledName` when
    /// nothing is left. No extension: the panel adds `.eidstamp`.
    public var suggestedExportName: String? {
        guard let name = draft?.name else { return nil }
        var cleaned = String(String.UnicodeScalarView(name.unicodeScalars.compactMap { scalar in
            if scalar == "/" || scalar == ":" { return "-" }
            return CharacterSet.controlCharacters.contains(scalar) ? nil : scalar
        }))
        cleaned = cleaned.trimmingCharacters(in: .whitespaces)
        while cleaned.hasPrefix(".") { cleaned.removeFirst() }
        while cleaned.utf8.count > 200 { cleaned.removeLast() }
        cleaned = cleaned.trimmingCharacters(in: .whitespaces)
        return cleaned.isEmpty ? untitledName : cleaned
    }

    /// The selected template as loaded from disk, with its images and problems; nil when it is not in the library.
    public var loaded: LoadedTemplate? {
        guard let selectedTemplateID else { return nil }
        return library.templates.first { $0.template.id == selectedTemplateID }
    }

    /// The card's certificate (with `.card` and an identity) or the sample, the draft's reason and location, now.
    public var previewData: StampData {
        let reason = draft?.reason ?? "", location = draft?.location ?? ""
        guard previewSource == .card, let identity = Self.identity(of: card) else {
            return StampData(identity: nil, reason: reason, location: location, date: .now)
        }
        var data: StampData
        if let cached = identityData, cached.identity == identity {
            data = cached.data
        } else {
            data = StampData(identity: identity, reason: "", location: "", date: .now)
            identityData = (identity, data)
        }
        data.reason = reason
        data.location = location
        data.date = .now
        data.timeZone = .current
        return data
    }

    /// Top to bottom (the reverse of `elements`).
    public var layers: [LayerInfo] {
        guard let draft else { return [] }
        let problems = Set(loaded?.problems ?? [])
        let data = previewData
        return draft.elements.reversed().map { element in
            switch element.content {
            case .text(let content):
                LayerInfo(id: element.id, kind: .text, title: String(content.text.prefix { !$0.isNewline }),
                          hasProblem: false)
            case .image(let content):
                LayerInfo(id: element.id, kind: .image, title: content.fileName,
                          hasProblem: problems.contains(.missingImage(content.fileName))
                              || problems.contains(.unreadableImage(content.fileName)))
            case .shape(let content):
                LayerInfo(id: element.id, kind: content.kind == .rectangle ? .rectangle : .line, title: "",
                          hasProblem: false)
            case .qr(let content):
                LayerInfo(id: element.id, kind: .qr, title: "", hasProblem: isTooLong(content, data: data))
            }
        }
    }

    /// Elements reaching outside the canvas.
    public var overflowing: Set<UUID> { draft?.overflowingElementIDs() ?? [] }

    /// Library-wide first (skipped folders, an unreadable index), then the selected template's: its problems on
    /// disk, how many elements overflow, then per element, top to bottom, QR codes too long and text that does not fit.
    public var warnings: [EditorWarning] {
        var result: [EditorWarning] = library.skipped.map { .skippedTemplate(directoryName: $0.directoryName, $0.reason) }
        if library.indexUnreadable { result.append(.indexUnreadable) }
        result += (loaded?.problems ?? []).map(EditorWarning.templateProblem)
        guard let draft else { return result }
        let overflowCount = draft.overflowingElementIDs().count
        if overflowCount > 0 { result.append(.overflowingElements(overflowCount)) }
        let data = previewData
        let notFitting = draft.textOverflowIDs(data: data)
        for element in draft.elements.reversed() {
            switch element.content {
            case .qr(let content) where isTooLong(content, data: data):
                result.append(.qrTooLong(elementID: element.id))
            case .text where notFitting.contains(element.id):
                result.append(.textDoesNotFit(elementID: element.id))
            default:
                break
            }
        }
        return result
    }

    /// The topmost element at `point` (canvas points, y down).
    public func element(at point: CGPoint) -> UUID? {
        draft?.topmostElement(at: point)
    }

    // MARK: Selecting

    /// Ends an unfinished preview first (one `.editText` step, saved), then selects `id`; the element selection is
    /// cleared. The same id changes nothing.
    public func selectTemplate(_ id: UUID?, undoManager: UndoManager?) {
        guard id != selectedTemplateID else { return }
        endPreview(.editText, undoManager: undoManager)
        selectedTemplateID = id
    }

    // MARK: Editing

    /// One step: applies `change` to the saved template, saves it and registers its undo. An unfinished preview is
    /// ended first (saved, registered as `.editText`); in the same event both registrations share the event's undo
    /// group, so one undo reverts both. No change, no step. A failed save drops the change and sets `saveError`.
    public func commit(_ action: EditorAction, undoManager: UndoManager?, _ change: (inout StampTemplate) -> Void) {
        _ = try? apply(action, undoManager: undoManager, change)
    }

    /// A gesture or typing in progress: changes the draft only; nothing is saved or undoable until `endPreview`.
    public func preview(_ change: (inout StampTemplate) -> Void) {
        guard let saved = loaded?.template else { return }
        if pending == nil { previewCount &+= 1 }
        var state = pending ?? Preview(start: saved, current: saved)
        change(&state.current)
        pending = state
    }

    /// Saves everything since the first `preview` as one step (with a nil `undoManager`: saved, no step). False when
    /// the save failed: the preview is dropped and `saveError` says why; nothing pending is true.
    @discardableResult
    public func endPreview(_ action: EditorAction, undoManager: UndoManager?) -> Bool {
        guard let state = pending else { return true }
        pending = nil
        return (try? record(action, from: state.start, to: state.current, undoManager: undoManager)) != nil
    }

    /// Drops the preview in progress: the draft goes back to the saved template, nothing is saved, no step.
    public func discardPreview() {
        pending = nil
    }

    /// ↶ and Edit → Undo: an unfinished preview is saved first as its own step, so this undoes it — undoing
    /// with the preview still pending would discard it and undo the step before.
    public func undo(undoManager: UndoManager?) {
        guard let undoManager else { return }
        endPreviewBeforeUndoOrRedo(undoManager)
        if undoManager.canUndo { undoManager.undo() }
    }

    /// ↷ and Edit → Redo: an unfinished preview is saved first; as a new step it ends the redo history, so the
    /// typing stays and nothing is redone.
    public func redo(undoManager: UndoManager?) {
        guard let undoManager else { return }
        endPreviewBeforeUndoOrRedo(undoManager)
        if undoManager.canRedo { undoManager.redo() }
    }

    /// The alert showing `saveError` was dismissed.
    public func dismissSaveError() {
        saveError = nil
    }

    /// New elements go on top and become the selection.
    public func addText(undoManager: UndoManager?) {
        guard let canvas = draft?.canvas else { return }
        try? add(ElementDefaults.text(in: canvas), .addText, undoManager: undoManager)
    }

    public func addShape(_ kind: ShapeKind, undoManager: UndoManager?) {
        guard let canvas = draft?.canvas else { return }
        try? add(ElementDefaults.shape(kind, in: canvas), .addShape, undoManager: undoManager)
    }

    public func addQR(undoManager: UndoManager?) {
        guard let canvas = draft?.canvas else { return }
        try? add(ElementDefaults.qr(in: canvas), .addQR, undoManager: undoManager)
    }

    /// Stores the PNG or JPEG next to the template and adds it on top, centred at `point` (canvas points, y down)
    /// or on the canvas. Throws `TemplateStoreError`; an image that is refused changes nothing.
    public func addImage(data: Data, fileName: String, at point: CGPoint?, undoManager: UndoManager?) throws {
        try addStoredImage(data, preferredName: fileName, at: point, action: .addImage, undoManager: undoManager)
    }

    /// MoldSign's coat of arms as a new image element on top.
    public func addEmblem(undoManager: UndoManager?) throws {
        try addStoredImage(DefaultTemplates.moldSignEmblemPNG, preferredName: DefaultTemplates.moldSignImageName,
                           at: nil, action: .addEmblem, undoManager: undoManager)
    }

    /// "Replace…": stores the PNG or JPEG next to the template and points the image element `id` at it; the frame,
    /// fit mode and opacity stay. One step. Throws `TemplateStoreError`; an image that is refused changes nothing.
    public func replaceImage(_ id: UUID, data: Data, fileName: String, undoManager: UndoManager?) throws {
        guard let templateID = selectedTemplateID,
            case .image = draft?.elements.first(where: { $0.id == id })?.content else { return }
        let stored = try library.saveImage(data, preferredName: fileName, templateID: templateID)
        try apply(.replaceImage, undoManager: undoManager) { template in
            guard let index = template.elements.firstIndex(where: { $0.id == id }),
                case .image(var content) = template.elements[index].content else { return }
            content.fileName = stored
            template.elements[index].content = .image(content)
        }
    }

    public func bringSelectionToFront(undoManager: UndoManager?) {
        guard let id = selection else { return }
        commit(.arrange, undoManager: undoManager) { $0.bringToFront(id) }
    }

    public func sendSelectionToBack(undoManager: UndoManager?) {
        guard let id = selection else { return }
        commit(.arrange, undoManager: undoManager) { $0.sendToBack(id) }
    }

    public func deleteSelection(undoManager: UndoManager?) {
        guard let id = selection else { return }
        commit(.delete, undoManager: undoManager) { $0.remove(id) }
        dropStaleSelection()
    }

    /// The copy (4 pt right and down, just above) becomes the selection.
    public func duplicateSelection(undoManager: UndoManager?) {
        guard let id = selection else { return }
        var copy: UUID?
        commit(.duplicate, undoManager: undoManager) { copy = $0.duplicate(id) }
        select(copy)
    }

    /// `points` in canvas points, y down.
    public func nudgeSelection(by points: CGSize, undoManager: UndoManager?) {
        guard let id = selection else { return }
        commit(.nudge, undoManager: undoManager) { $0.nudge(id, by: points) }
    }

    /// Offsets in `layers` (top to bottom), as a list's `onMove` gives them.
    public func moveLayers(fromOffsets: IndexSet, toOffset: Int, undoManager: UndoManager?) {
        commit(.reorder, undoManager: undoManager) { $0.moveLayers(fromOffsets: fromOffsets, toOffset: toOffset) }
    }

    /// Elements keep their geometry in points; what no longer fits overflows.
    public func setCanvasSize(_ size: StampSize, undoManager: UndoManager?) {
        commit(.canvasSize, undoManager: undoManager) { $0.resizeCanvas(to: size) }
    }

    // MARK: Template list (not undoable)
    // Each first ends an unfinished preview as one `.editText` step on `undoManager` (nil: saved, no step);
    // deleting discards it instead once the template is gone, as it clears the undo stack anyway.

    /// A 200 x 70 pt template with one default text element, saved at once (images need its folder) and selected.
    public func newTemplate(named name: String, undoManager: UndoManager? = nil) throws {
        endPreview(.editText, undoManager: undoManager)
        let canvas = StampSize(width: 200, height: 70)
        let template = StampTemplate(name: name, canvas: canvas, elements: [ElementDefaults.text(in: canvas)])
        try library.save(template)
        selectedTemplateID = template.id
    }

    /// The copy comes right after the original and is selected.
    public func duplicateSelectedTemplate(named name: String, undoManager: UndoManager? = nil) throws {
        guard let id = selectedTemplateID else { return }
        endPreview(.editText, undoManager: undoManager)
        selectedTemplateID = try library.duplicate(id, named: name)
    }

    /// Clears the undo stack and selects the default template (the first one left when it was the default).
    public func deleteSelectedTemplate(undoManager: UndoManager?) throws {
        guard let id = selectedTemplateID else { return }
        defer { selectDefaultIfGone() }
        try library.delete(id)
        pending = nil
        undoManager?.removeAllActions()
    }

    public func setDefault(_ id: UUID, undoManager: UndoManager? = nil) throws {
        endPreview(.editText, undoManager: undoManager)
        try library.setDefault(id)
    }

    /// Adds the built-in templates that are missing (and repairs an unreadable index); the selection stays, or
    /// becomes the default when there was none.
    public func restoreDefaults(undoManager: UndoManager? = nil) throws {
        endPreview(.editText, undoManager: undoManager)
        defer { selectDefaultIfGone() }
        try library.restoreDefaults()
    }

    /// Writes the selected template, with an unfinished preview ended first, to `url` as one `.eidstamp` file.
    /// Throws `TemplateStoreError` (`.templateNotFound` without a selected template).
    public func exportSelectedTemplate(to url: URL, undoManager: UndoManager?) throws {
        guard let id = selectedTemplateID, loaded != nil else { throw TemplateStoreError.templateNotFound }
        endPreview(.editText, undoManager: undoManager)
        try library.exportArchive(id, to: url)
    }

    /// Adds the templates in the `.eidstamp` files at `urls`, one by one, each under a new id at the end of the list;
    /// the last one added is selected. A file that fails does not stop the rest: returns each failure with its file.
    public func importTemplates(from urls: [URL], undoManager: UndoManager?) -> [(URL, TemplateStoreError)] {
        guard !urls.isEmpty else { return [] }
        endPreview(.editText, undoManager: undoManager)
        var failures: [(URL, TemplateStoreError)] = []
        var imported: UUID?
        for url in urls {
            do {
                imported = try library.importArchive(from: url)
            } catch {
                failures.append((url, error as? TemplateStoreError ?? .io(error.localizedDescription)))
            }
        }
        if let imported { selectedTemplateID = imported }
        return failures
    }

    // MARK: Private

    /// The app's undo manager groups by event: the step lands in the event's group, which `undo()` closes first. A
    /// manager without event groups needs one around the step — only for a real change, as an empty group would
    /// still count as a step.
    private func endPreviewBeforeUndoOrRedo(_ undoManager: UndoManager) {
        guard let state = pending else { return }
        guard !undoManager.groupsByEvent, undoManager.groupingLevel == 0, state.start != state.current else {
            endPreview(.editText, undoManager: undoManager)
            return
        }
        undoManager.beginUndoGrouping()
        endPreview(.editText, undoManager: undoManager)
        undoManager.endUndoGrouping()
    }

    private static func identity(of card: CardStatus) -> SigningIdentity? {
        guard case .card(let info) = card.state else { return nil }
        return SigningIdentity.preferred(info.identities)
    }

    /// Non-empty text that a QR code cannot hold (an empty QR draws nothing and is not a problem).
    private func isTooLong(_ content: QRContent, data: StampData) -> Bool {
        let text = Placeholders.substitute(content.text, data: data)
        guard !text.isEmpty else { return false }
        if let encodable = qrEncodable[text] { return !encodable }
        // Typing and the clock keep producing new texts; a small cache is enough for what is on the canvas.
        if qrEncodable.count >= 64 { qrEncodable.removeAll() }
        let encodable = StampRenderer.canEncodeQR(text)
        qrEncodable[text] = encodable
        return !encodable
    }

    private static func pixelSize(of data: Data) -> CGSize {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = properties[kCGImagePropertyPixelWidth] as? Int,
            let height = properties[kCGImagePropertyPixelHeight] as? Int
        else { return .zero }
        return CGSize(width: width, height: height)
    }

    /// `commit` that throws the save error.
    @discardableResult
    private func apply(_ action: EditorAction, undoManager: UndoManager?, _ change: (inout StampTemplate) -> Void) throws
        -> Bool
    {
        endPreview(.editText, undoManager: undoManager)
        guard let saved = loaded?.template else { return false }
        var edited = saved
        change(&edited)
        return try record(action, from: saved, to: edited, undoManager: undoManager)
    }

    /// Saves `edited` and registers the undo back to `saved`. False when nothing changed.
    private func record(_ action: EditorAction, from saved: StampTemplate, to edited: StampTemplate,
                        undoManager: UndoManager?) throws -> Bool {
        guard edited != saved, edited.id == saved.id else { return false }
        try save(edited)
        registerUndo(back: saved, name: actionName(action), undoManager: undoManager)
        return true
    }

    private func save(_ template: StampTemplate) throws {
        do {
            try library.save(template)
            saveError = nil
        } catch {
            let failure = error as? TemplateStoreError ?? .io(error.localizedDescription)
            saveError = failure
            throw failure
        }
    }

    private func registerUndo(back previous: StampTemplate, name: String, undoManager: UndoManager?) {
        // Weak: the manager owns this closure, so a strong capture would be a cycle.
        undoManager?.registerUndo(withTarget: self) { [weak undoManager] model in
            MainActor.assumeIsolated { model.restore(previous, name: name, undoManager: undoManager) }
        }
        undoManager?.setActionName(name)
    }

    /// Undo and redo: puts `value` back, saves it, selects the template and registers the opposite step.
    /// A template that is no longer in the library, or a failed save, leaves the selection alone.
    /// An unfinished preview is discarded: a step registered while undoing would land on the redo stack.
    private func restore(_ value: StampTemplate, name: String, undoManager: UndoManager?) {
        guard let current = library.templates.first(where: { $0.template.id == value.id })?.template else { return }
        pending = nil
        guard (try? save(value)) != nil else { return }
        selectedTemplateID = value.id
        registerUndo(back: current, name: name, undoManager: undoManager)
        dropStaleSelection()
    }

    private func add(_ element: StampElement, _ action: EditorAction, undoManager: UndoManager?) throws {
        var inserted: UUID?
        try apply(action, undoManager: undoManager) { inserted = $0.insert(element, above: nil) }
        select(inserted)
    }

    private func addStoredImage(_ data: Data, preferredName: String, at point: CGPoint?, action: EditorAction,
                                undoManager: UndoManager?) throws {
        guard let id = selectedTemplateID, let canvas = draft?.canvas else { return }
        let fileName = try library.saveImage(data, preferredName: preferredName, templateID: id)
        let element = ElementDefaults.image(fileName: fileName, pixelSize: Self.pixelSize(of: data), in: canvas,
                                            centeredAt: point)
        try add(element, action, undoManager: undoManager)
    }

    /// Selects `id` when the draft has it.
    private func select(_ id: UUID?) {
        guard let id, draft?.elements.contains(where: { $0.id == id }) == true else { return }
        selection = id
    }

    private func dropStaleSelection() {
        guard let id = selection, draft?.elements.contains(where: { $0.id == id }) != true else { return }
        selection = nil
    }

    private func selectDefaultIfGone() {
        if loaded == nil { selectedTemplateID = library.defaultID }
    }
}
