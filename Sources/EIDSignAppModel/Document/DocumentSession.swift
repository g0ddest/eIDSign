import CoreGraphics
import Foundation
import EIDSignCore
import EIDSignStamp
import Observation

/// The state of one document window: what is signed, with which template and identity, and where the stamp sits.
@MainActor @Observable
public final class DocumentSession {
    private static let imageCacheLimit = 8
    private static let defaultAspect: CGFloat = 200.0 / 70.0
    private static let fallbackPage = PageGeometry(cropBox: CGRect(x: 0, y: 0, width: 612, height: 792), rotation: 0)

    private struct ImageKey: Hashable {
        let revision: Int
        let templateID: UUID
        let pixelSize: CGSize
        let data: StampData
    }

    public let sourceURL: URL
    public let data: Data
    public let analysis: DocumentAnalysis

    /// At opening: the remembered placement, else `PlacementMemory.initial` at the template's canvas width; moved off
    /// the stamps of signatures already on that page (`PlacementMath.avoiding`).
    public private(set) var placement: StampPlacement
    public var isVisible = true

    /// nil = the default template. A change keeps the stamp's centre and width (`PlacementMath.switchingTemplate`).
    public var selectedTemplateID: UUID? {
        didSet { templateChanged(from: oldValue) }
    }
    /// nil = resolved by `signingIdentity`. An explicit choice is also remembered in the settings.
    public var selectedIdentityID: String? {
        didSet { if let id = selectedIdentityID { settings.rememberedIdentityID = id } }
    }
    /// Where the signature's reason and location come from; `.custom("")` is stored as `.fromTemplate`.
    public var reasonChoice: FieldChoice = .fromTemplate {
        didSet { if reasonChoice == .custom("") { reasonChoice = .fromTemplate } }
    }
    public var locationChoice: FieldChoice = .fromTemplate {
        didSet { if locationChoice == .custom("") { locationChoice = .fromTemplate } }
    }

    @ObservationIgnored private let library: TemplateLibrary
    @ObservationIgnored private let settings: AppSettings
    @ObservationIgnored private let card: CardStatus
    @ObservationIgnored private let keychain: KeychainCertificates
    /// The identity remembered from an earlier choice, read once at opening: a choice made in another window later
    /// must not change this window's signer.
    @ObservationIgnored private let remembered: String?
    /// The keychain identity taken because nothing else was available; a card inserted later does not replace it.
    /// Written from the `signingIdentity` getter, so it is not observed: reading must never invalidate views.
    @ObservationIgnored private var autoPinned: String?
    @ObservationIgnored private let now: @MainActor () -> Date
    @ObservationIgnored private var imageCache: [(key: ImageKey, image: CGImage)] = []

    public init(sourceURL: URL, data: Data, analysis: DocumentAnalysis, library: TemplateLibrary, settings: AppSettings,
                card: CardStatus, keychain: KeychainCertificates = KeychainCertificates(),
                now: @escaping @MainActor () -> Date = { Date() }) {
        self.sourceURL = sourceURL
        self.data = data
        self.analysis = analysis
        self.library = library
        self.settings = settings
        self.card = card
        self.keychain = keychain
        remembered = settings.rememberedIdentityID
        self.now = now
        let defaultTemplate = library.template(nil)?.template
        let aspect = defaultTemplate?.aspectRatio ?? Self.defaultAspect
        var memory = settings.placementMemory ?? .initial
        // Nothing remembered yet: the template's own size, not the initial 200 pt width.
        if settings.placementMemory == nil, let canvas = defaultTemplate?.canvas { memory.width = CGFloat(canvas.width) }
        let pages = analysis.pages
        let initial = memory.placement(
            pageCount: pages.count, geometry: { pages.indices.contains($0) ? pages[$0] : Self.fallbackPage },
            aspect: aspect)
        placement = Self.avoidingExistingStamps(initial, analysis: analysis)
    }

    /// Only at opening, and never remembered: the person's own moves are what `PlacementMemory` keeps.
    private static func avoidingExistingStamps(_ p: StampPlacement, analysis: DocumentAnalysis) -> StampPlacement {
        guard analysis.pages.indices.contains(p.pageIndex) else { return p }
        let geometry = analysis.pages[p.pageIndex]
        let stamps = analysis.existingSignatures.compactMap { signature -> CGRect? in
            guard signature.pageIndex == p.pageIndex, let rect = signature.rect else { return nil }
            return geometry.visibleRect(fromPage: rect)
        }
        guard !stamps.isEmpty else { return p }
        return StampPlacement(pageIndex: p.pageIndex,
                              rect: PlacementMath.avoiding(stamps, p.rect, in: geometry.visibleSize))
    }

    // MARK: Resolved values

    public var template: LoadedTemplate? { library.template(selectedTemplateID) }
    /// nil = not in the signature: left out, or the template's value is empty.
    public var reason: String? { reasonChoice.resolved(template?.template.reason) }
    public var location: String? { locationChoice.resolved(template?.template.location) }

    public var cardIdentities: [SigningIdentity] {
        if case .card(let info) = card.state { info.identities } else { [] }
    }

    public var keychainIdentities: [SigningIdentity] { keychain.identities }

    /// In order: the explicit choice, the remembered one, the one taken automatically, the card's preferred
    /// identity, the first keychain identity (which is then kept).
    public var signingIdentity: SigningIdentity? {
        let cardList = cardIdentities
        let all = cardList + keychainIdentities
        func available(_ id: String?) -> SigningIdentity? { id.flatMap { id in all.first { $0.id == id } } }
        if let found = available(selectedIdentityID) ?? available(remembered) ?? available(autoPinned) { return found }
        if let preferred = SigningIdentity.preferred(cardList) { return preferred }
        guard let first = keychainIdentities.first else { return nil }
        autoPinned = first.id
        return first
    }

    /// Empty: "Sign…" is enabled. Order: document, card (expiry, then a locked PIN), template (the template only for a visible signature).
    public var blockers: [SignBlocker] {
        var result: [SignBlocker] = []
        if let issue = analysis.issue { result.append(.document(issue)) }
        if let identity = signingIdentity, identity.isKeychain {
            // A keychain signature needs no card: the card's state and PIN lock do not matter.
            if identity.notAfter < now() { result.append(.certificateExpired(identity.notAfter)) }
        } else {
            switch card.state {
            case .noDriver: result.append(.noDriver)
            case .driverFailed: result.append(.driverFailed)
            case .noCard: result.append(.noCard)
            case .reading: result.append(.cardReading)
            case .noCertificate: result.append(.noCertificate)
            case .readError: result.append(.cardError)
            case .card(let info):
                if let identity = signingIdentity {
                    if identity.notAfter < now() { result.append(.certificateExpired(identity.notAfter)) }
                } else {
                    result.append(.noCertificate)
                }
                if info.pinLocked { result.append(.pinLocked) }
            }
        }
        if isVisible {
            if let loaded = template {
                // A missing font is only a warning (the system font is drawn): it never blocks signing.
                for problem in loaded.problems {
                    if case .missingFont = problem { continue }
                    result.append(.templateProblem(templateName: loaded.template.name, problem))
                }
            } else {
                result.append(.noTemplate)
            }
        }
        return result
    }

    public var outputPreview: OutputPreview {
        switch settings.saveLocation {
        case .nextToOriginal:
            .nextToOriginal(fileName: OutputNaming.signedURL(for: sourceURL, suffix: settings.fileSuffix).lastPathComponent)
        case .ask:
            .askOnSigning
        }
    }

    // MARK: Stamp

    public func stampData(at date: Date) -> StampData {
        StampData(identity: signingIdentity, reason: reason ?? "", location: location ?? "", date: date)
    }

    /// Renders the stamp; keeps the last 8 renders. PDF/A-1 documents get an opaque image.
    public func stampImage(pixelSize: CGSize, date: Date) -> CGImage? {
        guard let loaded = template else { return nil }
        let values = stampData(at: date)
        let key = ImageKey(revision: library.revision, templateID: loaded.template.id, pixelSize: pixelSize, data: values)
        if let index = imageCache.firstIndex(where: { $0.key == key }) {
            let hit = imageCache.remove(at: index)
            imageCache.append(hit)
            return hit.image
        }
        let image = StampRenderer.render(loaded.template, images: loaded.images, data: values, pixelSize: pixelSize,
                                         opaque: analysis.isPDFA1)
        imageCache.append((key, image))
        if imageCache.count > Self.imageCacheLimit { imageCache.removeFirst() }
        return image
    }

    // MARK: Placement

    /// The placement as drawn and signed: `placement` with the rectangle's aspect matching the resolved template.
    /// It differs from `placement` only after the template changed behind it (undo, a deleted selection, an edited
    /// canvas); the overlay and `makeFieldSpec` both use it, so screen and file agree.
    public var effectivePlacement: StampPlacement { normalized(placement) }

    /// Stores `effectivePlacement` into `placement`.
    public func normalizeAspect() {
        let fixed = normalized(placement)
        if fixed != placement { placement = fixed }
    }

    /// During a gesture: the rectangle is clamped into the page; no undo, nothing remembered.
    public func setPlacement(_ p: StampPlacement) {
        let page = clampedPage(p.pageIndex)
        placement = normalized(StampPlacement(pageIndex: page, rect: PlacementMath.clamp(p.rect, into: geometry(page).visibleSize)))
    }

    /// End of a gesture: registers undo back to `start` and remembers the placement for the next documents.
    /// Undo and redo remember the placement they restore, so the memory always mirrors what the window shows.
    public func commitPlacement(from start: StampPlacement, undoManager: UndoManager?, actionName: String) {
        let end = placement
        guard end != start else { return }
        remember(end)
        // Weak: the manager owns this closure, so a strong capture would be a cycle.
        undoManager?.registerUndo(withTarget: self) { [weak undoManager] target in
            MainActor.assumeIsolated { target.restore(start, undoManager: undoManager) }
        }
        undoManager?.setActionName(actionName)
    }

    /// Double click: the stamp keeps its size and is centred at `p` on `page`.
    public func placeStamp(centeredAt p: CGPoint, page: Int, undoManager: UndoManager?, actionName: String) {
        let start = placement
        let index = clampedPage(page)
        let rect = PlacementMath.centered(at: p, size: start.rect.size, in: geometry(index).visibleSize)
        setPlacement(StampPlacement(pageIndex: index, rect: rect))
        commitPlacement(from: start, undoManager: undoManager, actionName: actionName)
    }

    /// nil while there are blockers. Invisible: page 0, no rectangle, no image. Visible: the page rectangle and
    /// the stamp rendered at 300 dpi.
    public func makeFieldSpec(date: Date) -> SignatureFieldSpec? {
        guard blockers.isEmpty, let identity = signingIdentity else { return nil }
        var spec = SignatureFieldSpec(
            pageIndex: 0, signerName: identity.subjectCommonName, reason: reason, location: location, signingDate: date)
        guard isVisible else { return spec }
        let placed = effectivePlacement
        let pixels = StampRenderer.pixelSize(forPoints: placed.rect.size)
        guard let image = stampImage(pixelSize: pixels, date: date) else { return nil }
        spec.pageIndex = placed.pageIndex
        spec.rect = geometry(placed.pageIndex).pageRect(fromVisible: placed.rect)
        spec.appearance = StampAppearance(image: image, opaque: analysis.isPDFA1)
        return spec
    }

    // MARK: Private

    private func geometry(_ page: Int) -> PageGeometry {
        analysis.pages.indices.contains(page) ? analysis.pages[page] : Self.fallbackPage
    }

    private func clampedPage(_ page: Int) -> Int {
        min(max(page, 0), max(analysis.pages.count - 1, 0))
    }

    private func remember(_ p: StampPlacement) {
        settings.placementMemory = PlacementMemory(remembering: p, pageCount: analysis.pages.count,
                                                   visibleSize: geometry(p.pageIndex).visibleSize)
    }

    private func restore(_ target: StampPlacement, undoManager: UndoManager?) {
        let current = placement
        placement = target
        normalizeAspect()
        remember(placement)
        undoManager?.registerUndo(withTarget: self) { [weak undoManager] session in
            MainActor.assumeIsolated { session.restore(current, undoManager: undoManager) }
        }
    }

    private func normalized(_ p: StampPlacement) -> StampPlacement {
        guard let aspect = template?.template.aspectRatio, p.rect.width > 0, p.rect.height > 0 else { return p }
        guard abs(p.rect.width / p.rect.height - aspect) > 1e-6 * aspect else { return p }
        var fixed = p
        fixed.rect = PlacementMath.switchingTemplate(p.rect, newAspect: aspect, in: geometry(p.pageIndex).visibleSize)
        return fixed
    }

    private func templateChanged(from old: UUID?) {
        let oldAspect = library.template(old)?.template.aspectRatio
        guard template?.template.aspectRatio != oldAspect else { return }
        normalizeAspect()
    }
}

/// How a signature's Reason or Location is decided in the document window.
public enum FieldChoice: Sendable, Equatable {
    case fromTemplate
    case custom(String)
    /// Not in the signature at all: no /Reason (/Location), and the stamp's line collapses.
    case omitted

    func resolved(_ templateValue: String?) -> String? {
        let value: String?
        switch self {
        case .omitted: value = nil
        case .custom(let text): value = text
        case .fromTemplate: value = templateValue
        }
        return value.flatMap { $0.isEmpty ? nil : $0 }
    }
}
