import CoreGraphics
import Foundation
import EIDSignCore
import EIDSignStamp
import PDFKit
import Testing
@testable import EIDSignAppModel

@MainActor private final class Env {
    let dir: URL
    let store: TemplateStore
    let library: TemplateLibrary
    let settings: AppSettings
    let card = CardStatus()
    let keychain = KeychainCertificates()
    private let suite = TestPreferences.newSuite()

    /// `moldSign: false` makes the 200 x 70 `default-ro` template the default, as most tests here assume that size.
    init(moldSign: Bool = false) throws {
        dir = try AppTestEnv.tmpDir()
        store = TemplateStore(directory: dir)
        try store.seedIfNeeded()
        if !moldSign {
            let loaded = store.load()
            let ro = try #require(loaded.templates.first { $0.template.seedID == "default-ro" })
            try store.saveIndex(TemplateLibraryIndex(defaultID: ro.template.id, order: loaded.index.order))
        }
        library = TemplateLibrary(store: store)
        settings = AppSettings(defaults: UserDefaults(suiteName: suite)!, languageDefaults: UserDefaults(suiteName: suite + ".lang")!)
    }

    func cardWith(_ identities: [SigningIdentity], pinLocked: Bool = false) {
        card.apply(.card(CardInfo(slotID: 1, readerName: "R", tokenLabel: "Card", tokenModel: "M",
                                  identities: identities, pinHint: .normal, pinLocked: pinLocked)))
    }

    func cleanup() {
        try? FileManager.default.removeItem(at: dir)
        TestPreferences.remove(suite: suite)
        TestPreferences.remove(suite: suite + ".lang")
    }

    func card(_ identity: SigningIdentity = .fake(cn: "Ion Popescu")) {
        card.apply(.card(CardInfo(slotID: 1, readerName: "R", tokenLabel: "Card", tokenModel: "M",
                                  identities: [identity], pinHint: .normal, pinLocked: false)))
    }

    func session(_ pdf: String = "multipage", now: Date = Date(timeIntervalSince1970: 1_800_000_000)) throws -> DocumentSession {
        let data = try AppTestEnv.pdf(pdf)
        let doc = try #require(PDFDocument(data: data))
        let pages = (0..<doc.pageCount).compactMap { doc.page(at: $0) }.map(PageGeometry.init(pdfKitPage:))
        let analysis = DocumentAnalysis.analyze(data: data, pdfKitPages: pages)
        return DocumentSession(sourceURL: URL(fileURLWithPath: "/tmp/\(pdf).pdf"), data: data, analysis: analysis,
                               library: library, settings: settings, card: card, keychain: keychain, now: { now })
    }

    /// A session over `pages` with the given signatures already in the document (no file behind it).
    func session(pages: [PageGeometry], existing: [ExistingSignature]) -> DocumentSession {
        let analysis = DocumentAnalysis(model: nil, issue: nil, pages: pages, existingSignatures: existing, isPDFA1: false)
        return DocumentSession(sourceURL: URL(fileURLWithPath: "/tmp/signed.pdf"), data: Data(), analysis: analysis,
                               library: library, settings: settings, card: card)
    }

    /// Replaces the default template by one with the given reason, location and elements.
    func customTemplate(name: String = "T", reason: String? = nil, location: String? = nil,
                        elements: [StampElement] = []) throws -> UUID {
        let t = StampTemplate(name: name, canvas: StampSize(width: 200, height: 70), elements: elements,
                              reason: reason, location: location)
        try library.save(t)
        try library.setDefault(t.id)
        return t.id
    }
}

@MainActor @Suite struct DocumentSessionTests {
    @Test func noCardNoChoiceMeansNoSigner() throws {
        let env = try Env(); defer { env.cleanup() }
        env.keychain.set([.fakeKeychain(cn: "K1")])
        let s = try env.session()
        #expect(s.signingIdentity == nil)
        #expect(s.keychainIdentities.count == 1)
        #expect(s.blockers == [.noCard])
    }

    @Test func explicitKeychainWithoutCardHasNoBlockers() throws {
        let env = try Env(); defer { env.cleanup() }
        let k1 = SigningIdentity.fakeKeychain(cn: "K1")
        env.keychain.set([k1])
        let s = try env.session()
        s.selectedIdentityID = k1.id
        #expect(s.signingIdentity == k1)
        #expect(s.blockers.isEmpty)
    }

    @Test func cardPreferredWhenNothingRemembered() throws {
        let env = try Env(); defer { env.cleanup() }
        let c1 = SigningIdentity.fake(cn: "C1")
        env.cardWith([c1])
        env.keychain.set([.fakeKeychain(cn: "K1")])
        #expect(try env.session().signingIdentity == c1)
    }

    @Test func rememberedKeychainWinsOverCard() throws {
        let env = try Env(); defer { env.cleanup() }
        let k1 = SigningIdentity.fakeKeychain(cn: "K1")
        env.cardWith([.fake(cn: "C1")])
        env.keychain.set([k1])
        env.settings.rememberedIdentityID = k1.id
        #expect(try env.session().signingIdentity == k1)
    }

    @Test func cardBecomesSignerWithoutChoice() throws {
        let env = try Env(); defer { env.cleanup() }
        let c1 = SigningIdentity.fake(cn: "C1")
        env.keychain.set([.fakeKeychain(cn: "K1")])
        let s = try env.session()
        #expect(s.signingIdentity == nil)
        env.cardWith([c1])
        #expect(s.signingIdentity == c1)
    }

    @Test func explicitKeychainStaysWhenCardArrives() throws {
        let env = try Env(); defer { env.cleanup() }
        let k1 = SigningIdentity.fakeKeychain(cn: "K1")
        env.keychain.set([k1])
        let s = try env.session()
        s.selectedIdentityID = k1.id
        env.cardWith([.fake(cn: "C1")])
        #expect(s.signingIdentity == k1)
    }

    @Test func explicitChoiceIsRemembered() throws {
        let env = try Env(); defer { env.cleanup() }
        let k1 = SigningIdentity.fakeKeychain(cn: "K1")
        env.cardWith([.fake(cn: "C1")])
        env.keychain.set([k1])
        let s = try env.session()
        s.selectedIdentityID = k1.id
        #expect(env.settings.rememberedIdentityID == k1.id)
        #expect(s.signingIdentity == k1)
    }

    @Test func otherWindowKeepsItsSigner() throws {
        let env = try Env(); defer { env.cleanup() }
        let c1 = SigningIdentity.fake(cn: "C1")
        let k1 = SigningIdentity.fakeKeychain(cn: "K1")
        env.cardWith([c1])
        env.keychain.set([k1])
        let a = try env.session()
        let b = try env.session()
        b.selectedIdentityID = k1.id
        #expect(b.signingIdentity == k1)
        #expect(a.signingIdentity == c1)
    }

    @Test func keychainIgnoresCardBlockers() throws {
        let env = try Env(); defer { env.cleanup() }
        let k1 = SigningIdentity.fakeKeychain(cn: "K1")
        env.keychain.set([k1])
        env.card.apply(.readError(.keyNotFound))
        let s = try env.session()
        s.selectedIdentityID = k1.id
        #expect(s.blockers.isEmpty)
        env.cardWith([.fake(cn: "C1")], pinLocked: true)
        #expect(s.blockers.isEmpty)
    }

    @Test func expiredKeychainBlocks() throws {
        let env = try Env(); defer { env.cleanup() }
        let past = Date(timeIntervalSince1970: 1_700_000_000)
        let k1 = SigningIdentity.fakeKeychain(cn: "K1", notAfter: past)
        env.keychain.set([k1])
        let s = try env.session()
        s.selectedIdentityID = k1.id
        #expect(s.blockers == [.certificateExpired(past)])
    }

    @Test func cardPathBlockersUnchanged() throws {
        let env = try Env(); defer { env.cleanup() }
        #expect(try env.session().blockers == [.noCard])
    }

    @Test func initialPlacementOnLastPage() throws {
        let env = try Env(); defer { env.cleanup() }
        let s = try env.session()
        #expect(s.placement == StampPlacement(pageIndex: 4, rect: CGRect(x: 368, y: 36, width: 200, height: 70)))
    }

    @Test func initialPlacementUsesTheTemplateCanvasSize() throws {
        let env = try Env(moldSign: true); defer { env.cleanup() }
        let s = try env.session()
        #expect(s.template?.template.seedID == "default-moldsign")
        #expect(s.placement.rect.size == CGSize(width: 196, height: 56))
        #expect(s.placement.rect.minY == 36)   // the usual default place: 36 pt from the bottom
    }

    // MARK: Existing stamps (a second signature)

    private static let letter = CGRect(x: 0, y: 0, width: 612, height: 792)

    private static func signature(page: Int?, rect: CGRect?) -> ExistingSignature {
        ExistingSignature(fieldName: "Signature1", signerName: "Ion Popescu", signingDate: nil, pageIndex: page, rect: rect)
    }

    @Test func initialPlacementAvoidsAnExistingStamp() throws {
        let env = try Env(); defer { env.cleanup() }
        let pages = Array(repeating: PageGeometry(cropBox: Self.letter, rotation: 0), count: 3)
        let base = env.session(pages: pages, existing: []).placement
        #expect(base == StampPlacement(pageIndex: 2, rect: CGRect(x: 376, y: 36, width: 200, height: 70)))
        // The first signature where the default stamp would go: the new one goes right above it, 8 pt apart.
        let s = env.session(pages: pages, existing: [Self.signature(page: 2, rect: base.rect)])
        #expect(s.placement == StampPlacement(pageIndex: 2, rect: CGRect(x: 376, y: 114, width: 200, height: 70)))
        #expect(env.settings.placementMemory == nil, "the avoidance is not a move of the person's own")
    }

    @Test func existingStampOnAnotherPageChangesNothing() throws {
        let env = try Env(); defer { env.cleanup() }
        let pages = Array(repeating: PageGeometry(cropBox: Self.letter, rotation: 0), count: 3)
        let base = env.session(pages: pages, existing: []).placement
        let s = env.session(pages: pages, existing: [Self.signature(page: 1, rect: base.rect),
                                                     Self.signature(page: nil, rect: nil)])
        #expect(s.placement == base)
    }

    @Test func existingStampIsComparedInTheVisibleSpaceOfARotatedPage() throws {
        let env = try Env(); defer { env.cleanup() }
        // /Rotate 90 with a CropBox off the origin: the visible page is 720 x 540.
        let page = PageGeometry(cropBox: CGRect(x: 36, y: 36, width: 540, height: 720), rotation: 90)
        let base = env.session(pages: [page], existing: []).placement
        #expect(base.rect == CGRect(x: 484, y: 36, width: 200, height: 70))
        // The first stamp as the file stores it: in the unrotated page space, where it looks nothing like `base.rect`.
        let stored = page.pageRect(fromVisible: base.rect)
        #expect(!stored.intersects(base.rect))
        let s = env.session(pages: [page], existing: [Self.signature(page: 0, rect: stored)])
        #expect(s.placement == StampPlacement(pageIndex: 0, rect: CGRect(x: 484, y: 114, width: 200, height: 70)))
    }

    @Test func templateSwitchDoesNotAvoidAgain() throws {
        let env = try Env(); defer { env.cleanup() }
        let pages = [PageGeometry(cropBox: Self.letter, rotation: 0)]
        let existing = CGRect(x: 100, y: 300, width: 200, height: 70)
        let s = env.session(pages: pages, existing: [Self.signature(page: 0, rect: existing)])
        s.setPlacement(StampPlacement(pageIndex: 0, rect: existing))
        let square = StampTemplate(name: "Square", canvas: StampSize(width: 100, height: 100), elements: [])
        try env.library.save(square)
        s.selectedTemplateID = square.id
        #expect(s.placement.rect.intersects(existing))
        #expect(s.placement.rect.midX == existing.midX && s.placement.rect.midY == existing.midY)
    }

    @Test func rememberedPlacementIsUsed() throws {
        let env = try Env(); defer { env.cleanup() }
        env.settings.placementMemory = PlacementMemory(corner: .topLeft, offset: CGSize(width: 10, height: 20),
                                                       width: 100, pageRule: .index(1))
        let s = try env.session()
        #expect(s.placement.pageIndex == 1)
        #expect(s.placement.rect.size == CGSize(width: 100, height: 100 / (200.0 / 70.0)))
        #expect(s.placement.rect.minX == 10)
    }

    @Test func commitRemembersAndUndoRestores() throws {
        let env = try Env(); defer { env.cleanup() }
        let s = try env.session()
        let um = UndoManager()
        um.groupsByEvent = false
        let start = s.placement
        let moved = StampPlacement(pageIndex: 0, rect: CGRect(x: 100, y: 100, width: 200, height: 70))

        s.setPlacement(moved)
        #expect(env.settings.placementMemory == nil)   // gestures remember nothing
        #expect(!um.canUndo)

        um.beginUndoGrouping()
        s.commitPlacement(from: start, undoManager: um, actionName: "Move")
        um.endUndoGrouping()
        #expect(env.settings.placementMemory?.pageRule == .index(0))
        #expect(um.undoActionName == "Move")

        um.undo()
        #expect(s.placement == start)
        // Undo leaves the memory mirroring the restored placement: the last page again.
        #expect(env.settings.placementMemory?.pageRule == .last)
        #expect(um.canRedo)

        um.redo()
        #expect(s.placement == moved)
        #expect(env.settings.placementMemory?.pageRule == .index(0))
    }

    @Test func undoRegistrationDoesNotKeepTheUndoManagerAlive() throws {
        let env = try Env(); defer { env.cleanup() }
        let s = try env.session()
        weak var weakManager: UndoManager?
        do {
            let um = UndoManager()
            um.groupsByEvent = false
            weakManager = um
            let start = s.placement
            s.setPlacement(StampPlacement(pageIndex: 0, rect: CGRect(x: 100, y: 100, width: 200, height: 70)))
            um.beginUndoGrouping()
            s.commitPlacement(from: start, undoManager: um, actionName: "Move")
            um.endUndoGrouping()
            um.undo()   // the redo registered by restore() captures the manager too
            #expect(um.canRedo)
        }
        #expect(weakManager == nil, "the undo closure keeps its UndoManager alive (a cycle)")
    }

    @Test func commitWithoutChangeRegistersNothing() throws {
        let env = try Env(); defer { env.cleanup() }
        let s = try env.session()
        let um = UndoManager()
        um.groupsByEvent = false
        // No open group: registering anything would raise, so reaching the end proves nothing was registered.
        s.commitPlacement(from: s.placement, undoManager: um, actionName: "Move")
        #expect(!um.canUndo)
        #expect(env.settings.placementMemory == nil)
    }

    @Test func setPlacementClampsIntoPage() throws {
        let env = try Env(); defer { env.cleanup() }
        let s = try env.session()
        s.setPlacement(StampPlacement(pageIndex: 99, rect: CGRect(x: -50, y: 5000, width: 200, height: 70)))
        #expect(s.placement.pageIndex == 4)
        let size = s.analysis.pages[4].visibleSize
        #expect(s.placement.rect.minX == 0 && s.placement.rect.maxY == size.height)
    }

    @Test func doubleClickPlacesCentered() throws {
        let env = try Env(); defer { env.cleanup() }
        let s = try env.session()
        s.placeStamp(centeredAt: CGPoint(x: 300, y: 400), page: 2, undoManager: nil, actionName: "Place")
        #expect(s.placement.pageIndex == 2)
        #expect(s.placement.rect.midX == 300 && s.placement.rect.midY == 400)
        #expect(env.settings.placementMemory?.pageRule == .index(2))
    }

    @Test func reasonAndLocationOverrides() throws {
        let env = try Env(); defer { env.cleanup() }
        env.card()
        _ = try env.customTemplate(reason: "R")
        let s = try env.session()
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(s.reason == "R")
        s.reasonChoice = .custom("Sunt de acord")
        #expect(s.reason == "Sunt de acord")
        #expect(s.stampData(at: date).reason == "Sunt de acord")
        #expect(s.makeFieldSpec(date: date)?.reason == "Sunt de acord")
        s.reasonChoice = .custom("")
        #expect(s.reasonChoice == .fromTemplate)
        #expect(s.reason == "R")
        s.locationChoice = .custom("")
        #expect(s.locationChoice == .fromTemplate)

        _ = try env.customTemplate(name: "Plain")
        let plain = try env.session()
        #expect(plain.makeFieldSpec(date: date)?.reason == nil)
        #expect(plain.makeFieldSpec(date: date)?.location == nil)
    }

    @Test func omittedReasonLeavesNoTrace() throws {
        let env = try Env(moldSign: true); defer { env.cleanup() }
        env.card()
        let s = try env.session()
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(s.reason == "eIDSign Signature")
        s.reasonChoice = .omitted
        #expect(s.reason == nil)
        #expect(s.location == "Moldova")
        let spec = try #require(s.makeFieldSpec(date: date))
        #expect(spec.reason == nil)
        #expect(spec.location == "Moldova")
        let text = try #require(s.template).template.plainText(data: s.stampData(at: date))
        #expect(!text.contains("Reason:"), "\(text)")
        #expect(text.contains("Location: Moldova"), "\(text)")
        s.locationChoice = .omitted
        #expect(s.makeFieldSpec(date: date)?.location == nil)
        s.reasonChoice = .fromTemplate
        #expect(s.reason == "eIDSign Signature")
    }

    @Test func emptyCustomFallsBackToTemplate() throws {
        let env = try Env(moldSign: true); defer { env.cleanup() }
        let s = try env.session()
        s.reasonChoice = .custom("")
        #expect(s.reasonChoice == .fromTemplate)
        #expect(s.reason == "eIDSign Signature")
    }

    @Test func emptyTemplateReasonIsOmitted() throws {
        let env = try Env(); defer { env.cleanup() }
        _ = try env.customTemplate(reason: "", location: "")
        let s = try env.session()
        #expect(s.reasonChoice == .fromTemplate)
        #expect(s.reason == nil)
        #expect(s.location == nil)
    }

    @Test func blockersFromCardState() throws {
        let env = try Env(); defer { env.cleanup() }
        let s = try env.session()
        env.card.apply(.noCard)
        #expect(s.blockers == [.noCard])
        env.card.apply(.reading(tokenLabel: "Card"))
        #expect(s.blockers == [.cardReading])
        #expect(s.signingIdentity == nil)
        env.card.apply(.noDriver)
        #expect(s.blockers == [.noDriver])
        env.card.apply(.driverFailed(path: "/x"))
        #expect(s.blockers == [.driverFailed])
        env.card.apply(.noCertificate(tokenLabel: "Card"))
        #expect(s.blockers == [.noCertificate])
        env.card.apply(.readError(.tokenRemoved))
        #expect(s.blockers == [.cardError])
        env.card(.fake(cn: "Old", notAfter: .distantPast))
        #expect(s.blockers == [.certificateExpired(.distantPast)])
        env.card()
        #expect(s.blockers.isEmpty)
    }

    @Test func lockedPinIsABlockerAfterTheExpiryCheck() throws {
        let env = try Env(); defer { env.cleanup() }
        let s = try env.session()
        func card(_ identity: SigningIdentity, locked: Bool) {
            env.card.apply(.card(CardInfo(slotID: 1, readerName: "R", tokenLabel: "Card", tokenModel: "M",
                                          identities: [identity], pinHint: .normal, pinLocked: locked)))
        }
        card(.fake(cn: "Ion"), locked: true)
        #expect(s.blockers == [.pinLocked])
        card(.fake(cn: "Old", notAfter: .distantPast), locked: true)
        #expect(s.blockers == [.certificateExpired(.distantPast), .pinLocked])
        card(.fake(cn: "Ion"), locked: false)
        #expect(s.blockers.isEmpty)
    }

    @Test func expiryUsesInjectedClock() throws {
        let env = try Env(); defer { env.cleanup() }
        env.card(.fake(cn: "Ion", notAfter: Date(timeIntervalSince1970: 1000)))
        #expect(try env.session(now: Date(timeIntervalSince1970: 999)).blockers.isEmpty)
        #expect(try env.session(now: Date(timeIntervalSince1970: 1001)).blockers == [.certificateExpired(Date(timeIntervalSince1970: 1000))])
    }

    @Test func blockerOrderIsDocumentCardTemplate() throws {
        let env = try Env(); defer { env.cleanup() }
        let image = StampElement(frame: StampRect(x: 0, y: 0, width: 10, height: 10), content: .image(ImageContent(fileName: "sig.png", mode: .fit)))
        _ = try env.customTemplate(elements: [image])
        env.card.apply(.noCard)
        let data = try AppTestEnv.pdf("docmdp-p1")
        let doc = try #require(PDFDocument(data: data))
        let pages = (0..<doc.pageCount).compactMap { doc.page(at: $0) }.map(PageGeometry.init(pdfKitPage:))
        let s = DocumentSession(sourceURL: URL(fileURLWithPath: "/tmp/a.pdf"), data: data,
                                analysis: .analyze(data: data, pdfKitPages: pages), library: env.library,
                                settings: env.settings, card: env.card)
        #expect(s.blockers == [.document(.certifiedNoChanges), .noCard, .templateProblem(templateName: "T", .missingImage("sig.png"))])
    }

    @Test func protectedDocumentBlocks() throws {
        let env = try Env(); defer { env.cleanup() }
        env.card()
        let data = try AppTestEnv.pdf("encrypted-owner")
        let doc = try #require(PDFDocument(data: data))
        let pages = (0..<doc.pageCount).compactMap { doc.page(at: $0) }.map(PageGeometry.init(pdfKitPage:))
        let s = DocumentSession(sourceURL: URL(fileURLWithPath: "/tmp/a.pdf"), data: data,
                                analysis: .analyze(data: data, pdfKitPages: pages), library: env.library,
                                settings: env.settings, card: env.card)
        #expect(s.blockers == [.document(.protectedFromChanges)])
        #expect(s.makeFieldSpec(date: Date()) == nil)
    }

    @Test func templateProblemBlocksOnlyVisible() throws {
        let env = try Env(); defer { env.cleanup() }
        env.card()
        let image = StampElement(frame: StampRect(x: 0, y: 0, width: 10, height: 10), content: .image(ImageContent(fileName: "sig.png", mode: .fit)))
        _ = try env.customTemplate(elements: [image])
        let s = try env.session()
        #expect(s.blockers == [.templateProblem(templateName: "T", .missingImage("sig.png"))])
        s.isVisible = false
        #expect(s.blockers.isEmpty)
    }

    /// A missing font is a warning on the template (the system font is drawn), never a blocker.
    @Test func missingFontDoesNotBlockSigning() throws {
        let env = try Env(); defer { env.cleanup() }
        env.card()
        let text = StampElement(frame: StampRect(x: 0, y: 0, width: 1, height: 1),
                                content: .text(TextContent(text: "{name}", fontFamily: "NoSuchFont", fontSize: 12)))
        let image = StampElement(frame: StampRect(x: 0, y: 0, width: 1, height: 1),
                                 content: .image(ImageContent(fileName: "sig.png", mode: .fit)))
        _ = try env.customTemplate(elements: [text])
        let s = try env.session()
        #expect(s.template?.problems == [.missingFont("NoSuchFont")])
        #expect(s.blockers.isEmpty)
        // Alongside a real problem only the real one blocks.
        _ = try env.customTemplate(name: "U", elements: [text, image])
        let t = try env.session()
        #expect(t.template?.problems == [.missingImage("sig.png"), .missingFont("NoSuchFont")])
        #expect(t.blockers == [.templateProblem(templateName: "U", .missingImage("sig.png"))])
    }

    @Test func noTemplateBlocksVisibleOnly() throws {
        let env = try Env(); defer { env.cleanup() }
        env.card()
        for t in env.library.templates { try env.library.delete(t.template.id) }
        let s = try env.session()
        #expect(s.blockers == [.noTemplate])
        s.isVisible = false
        #expect(s.blockers.isEmpty)
    }

    @Test func visibleFieldSpec() throws {
        let env = try Env(); defer { env.cleanup() }
        env.card()
        let s = try env.session()
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let spec = try #require(s.makeFieldSpec(date: date))
        #expect(spec.pageIndex == 4)
        #expect(spec.rect == s.analysis.pages[4].pageRect(fromVisible: s.placement.rect))
        let appearance = try #require(spec.appearance)
        #expect(appearance.image.width == 834 && appearance.image.height == 292)
        #expect(spec.signerName == "Ion Popescu")
        #expect(spec.signingDate == date)
        #expect(appearance.opaque == false)
    }

    @Test func invisibleFieldSpec() throws {
        let env = try Env(); defer { env.cleanup() }
        env.card()
        let s = try env.session()
        s.isVisible = false
        let spec = try #require(s.makeFieldSpec(date: Date()))
        #expect(spec.pageIndex == 0 && spec.rect == nil && spec.appearance == nil)
    }

    @Test func pdfa1AppearanceIsOpaque() throws {
        let env = try Env(); defer { env.cleanup() }
        env.card()
        let s = try env.session("pdfa1")
        let appearance = try #require(s.makeFieldSpec(date: Date())?.appearance)
        #expect(appearance.opaque)
        #expect([.none, .noneSkipFirst, .noneSkipLast].contains(appearance.image.alphaInfo))
    }

    @Test func templateSwitchKeepsCenterAndWidth() throws {
        let env = try Env(); defer { env.cleanup() }
        let s = try env.session()
        s.setPlacement(StampPlacement(pageIndex: 4, rect: CGRect(x: 200, y: 300, width: 200, height: 70)))
        let before = s.placement.rect
        let tall = StampTemplate(name: "Tall", canvas: StampSize(width: 100, height: 100), elements: [])
        try env.library.save(tall)
        s.selectedTemplateID = tall.id
        let after = s.placement.rect
        #expect(after.width == before.width && after.height == 200)
        #expect(after.midX == before.midX && after.midY == before.midY)
    }

    private func aspect(_ r: CGRect) -> CGFloat { r.width / r.height }

    @Test func undoAfterTemplateSwitchKeepsTemplateAspect() throws {
        let env = try Env(); defer { env.cleanup() }
        env.card()
        let s = try env.session()
        let um = UndoManager()
        um.groupsByEvent = false
        let start = s.placement
        s.setPlacement(StampPlacement(pageIndex: 4, rect: CGRect(x: 100, y: 100, width: 200, height: 70)))
        um.beginUndoGrouping()
        s.commitPlacement(from: start, undoManager: um, actionName: "Move")
        um.endUndoGrouping()
        let tall = StampTemplate(name: "Tall", canvas: StampSize(width: 100, height: 100), elements: [])
        try env.library.save(tall)
        s.selectedTemplateID = tall.id
        um.undo()
        #expect(abs(aspect(s.placement.rect) - 1) < 1e-9)
        #expect(abs(aspect(try #require(s.makeFieldSpec(date: Date())?.rect)) - 1) < 1e-9)
        um.redo()
        #expect(abs(aspect(s.placement.rect) - 1) < 1e-9)
    }

    @Test func deletingSelectedTemplateFallsBackWithItsAspect() throws {
        let env = try Env(); defer { env.cleanup() }
        env.card()
        let s = try env.session()
        let tall = StampTemplate(name: "Tall", canvas: StampSize(width: 100, height: 100), elements: [])
        try env.library.save(tall)
        s.selectedTemplateID = tall.id
        #expect(abs(aspect(s.placement.rect) - 1) < 1e-9)
        try env.library.delete(tall.id)
        #expect(s.template?.template.seedID == "default-ro")
        #expect(abs(aspect(s.effectivePlacement.rect) - 200.0 / 70) < 1e-6)
        let spec = try #require(s.makeFieldSpec(date: Date()))
        let image = try #require(spec.appearance?.image)
        #expect(abs(CGFloat(image.width) / CGFloat(image.height) - 200.0 / 70) < 0.01)
        s.normalizeAspect()
        #expect(s.placement == s.effectivePlacement)
    }

    @Test func editedCanvasSizeRenormalisesPlacement() throws {
        let env = try Env(); defer { env.cleanup() }
        env.card()
        let s = try env.session()
        var t = try #require(s.template).template
        t.canvas = StampSize(width: 200, height: 100)
        try env.library.save(t)
        #expect(abs(aspect(s.effectivePlacement.rect) - 2) < 1e-9)
        let spec = try #require(s.makeFieldSpec(date: Date()))
        #expect(abs(aspect(try #require(spec.rect)) - 2) < 1e-9)
        let image = try #require(spec.appearance?.image)
        #expect(image.width == 834 && image.height == 417)
    }

    @Test func outputPreviewFollowsSettings() throws {
        let env = try Env(); defer { env.cleanup() }
        env.settings.fileSuffix = "-semnat"
        let s = try env.session()
        #expect(s.outputPreview == .nextToOriginal(fileName: "multipage-semnat.pdf"))
        env.settings.saveLocation = .ask
        #expect(s.outputPreview == .askOnSigning)
    }

    @Test func stampDataFromIdentity() throws {
        let der = try AppTestEnv.der("signer-rsa")
        let identity = SigningIdentity(providerID: "fake", tokenLabel: "Card", slotID: 1, keyID: Data([1]),
                                       certificateDER: der, chainDER: [], keyAlgorithm: .rsa(bits: 2048),
                                       subjectCommonName: "Ion Popescu Ș", isNonRepudiation: true,
                                       notAfter: .distantFuture)
        let date = Date(timeIntervalSince1970: 0)
        let d = StampData(identity: identity, reason: "r", location: "l", date: date)
        #expect(d.name == "Ion Popescu Ș" && d.issuer == "MDSign Test Sub CA" && d.serial == "1000" && d.idnp == "")
        #expect(d.reason == "r" && d.location == "l" && d.date == date)
        let sample = StampData(identity: nil, reason: "", location: "", date: date)
        #expect(sample.name == "Ion Popescu")
    }

    @Test func imageCacheReusesAndEvicts() throws {
        let env = try Env(); defer { env.cleanup() }
        env.card()
        let s = try env.session()
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let size = CGSize(width: 100, height: 35)
        let first = try #require(s.stampImage(pixelSize: size, date: date))
        #expect(s.stampImage(pixelSize: size, date: date) === first)
        for i in 1...8 { _ = s.stampImage(pixelSize: CGSize(width: 100 + CGFloat(i), height: 35), date: date) }
        #expect(s.stampImage(pixelSize: size, date: date) !== first)   // the oldest of 9 was evicted
    }

    @Test func libraryChangeInvalidatesImageCache() throws {
        let env = try Env(); defer { env.cleanup() }
        env.card()
        let s = try env.session()
        let size = CGSize(width: 100, height: 35)
        let date = Date(timeIntervalSince1970: 0)
        let first = try #require(s.stampImage(pixelSize: size, date: date))
        env.library.reload()
        #expect(s.stampImage(pixelSize: size, date: date) !== first)
    }

    @Test func selectedIdentityOverridesPreferred() throws {
        let env = try Env(); defer { env.cleanup() }
        let a = SigningIdentity.fake(cn: "A", slotID: 1), b = SigningIdentity.fake(cn: "B", nonRepudiation: false, slotID: 2)
        env.card.apply(.card(CardInfo(slotID: 1, readerName: "R", tokenLabel: "Card", tokenModel: "M",
                                      identities: [a, b], pinHint: .normal, pinLocked: false)))
        let s = try env.session()
        #expect(s.signingIdentity == a)
        s.selectedIdentityID = b.id
        #expect(s.signingIdentity == b)
    }
}
