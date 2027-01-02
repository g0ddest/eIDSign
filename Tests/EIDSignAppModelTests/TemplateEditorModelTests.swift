import CoreGraphics
import Foundation
import ImageIO
import EIDSignCore
import EIDSignStamp
import Testing
import UniformTypeIdentifiers
@testable import EIDSignAppModel

@MainActor private final class EditorEnv {
    let dir: URL
    let store: TemplateStore
    let library: TemplateLibrary
    let card = CardStatus()
    let undo = UndoManager()
    private let suite = TestPreferences.newSuite()

    /// `prepare` runs on the seeded directory before the library first loads it.
    init(prepare: (URL) throws -> Void = { _ in }) throws {
        dir = try AppTestEnv.tmpDir()
        store = TemplateStore(directory: dir)
        try store.seedIfNeeded()
        try prepare(dir)
        library = TemplateLibrary(store: store)
        undo.groupsByEvent = false
    }

    func cleanup() {
        try? FileManager.default.removeItem(at: dir)
        TestPreferences.remove(suite: suite)
        TestPreferences.remove(suite: suite + ".lang")
    }

    func model(actionName: @escaping (EditorAction) -> String = { "\($0)" }) -> TemplateEditorModel {
        TemplateEditorModel(library: library, card: card, actionName: actionName)
    }

    /// One undo group around `body`, as one event does in the app. An empty group still counts for `canUndo`
    /// (the app's event groups open only when something registers), so calls expected to register nothing run
    /// without one: a registration outside a group would raise.
    func step(_ body: () throws -> Void) rethrows {
        undo.beginUndoGrouping()
        defer { undo.endUndoGrouping() }
        try body()
    }

    func id(seed: String) throws -> UUID {
        try #require(library.templates.first { $0.template.seedID == seed }).template.id
    }

    /// The template as it is on disk now.
    func onDisk(_ id: UUID) throws -> StampTemplate {
        try #require(TemplateStore(directory: dir).load().templates.first { $0.template.id == id }).template
    }

    func session() -> DocumentSession {
        let page = PageGeometry(cropBox: CGRect(x: 0, y: 0, width: 612, height: 792), rotation: 0)
        let analysis = DocumentAnalysis(model: nil, issue: nil, pages: [page], existingSignatures: [], isPDFA1: false)
        let settings = AppSettings(defaults: UserDefaults(suiteName: suite)!,
                                   languageDefaults: UserDefaults(suiteName: suite + ".lang")!)
        return DocumentSession(sourceURL: URL(fileURLWithPath: "/tmp/doc.pdf"), data: Data(), analysis: analysis,
                               library: library, settings: settings, card: card)
    }
}

private func textOf(_ element: StampElement?) -> String? {
    guard case .text(let content)? = element?.content else { return nil }
    return content.text
}

/// A PNG of `width` x `height` whose left half is fully transparent and right half opaque red.
private func halfTransparentPNG(width: Int, height: Int) throws -> Data {
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    let context = try #require(CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.clear(CGRect(x: 0, y: 0, width: width, height: height))
    context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
    context.fill(CGRect(x: width / 2, y: 0, width: width - width / 2, height: height))
    let image = try #require(context.makeImage())
    let data = NSMutableData()
    let destination = try #require(CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(destination, image, nil)
    #expect(CGImageDestinationFinalize(destination))
    return data as Data
}

/// Alpha of every pixel, rows top to bottom.
private func alphaPlane(_ image: CGImage) throws -> (width: Int, height: Int, alpha: [UInt8]) {
    let width = image.width, height = image.height
    var bytes = [UInt8](repeating: 0, count: width * height * 4)
    try bytes.withUnsafeMutableBytes { buffer in
        let context = try #require(CGContext(
            data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    }
    return (width, height, stride(from: 3, to: bytes.count, by: 4).map { bytes[$0] })
}

@MainActor @Suite struct TemplateEditorModelTests {
    @Test func opensOnDefaultTemplate() throws {
        let env = try EditorEnv(); defer { env.cleanup() }
        let model = env.model()
        #expect(model.selectedTemplateID == env.library.defaultID)
        #expect(model.draft?.name == "eIDSign")
        #expect(model.draft == env.library.template(nil)?.template)
        #expect(model.selection == nil)
        #expect(model.loaded?.template.id == env.library.defaultID)
    }

    @Test func commitSavesAndRegistersUndo() throws {
        let env = try EditorEnv(); defer { env.cleanup() }
        let model = env.model(actionName: { "name:\($0)" })
        let id = try #require(model.selectedTemplateID)
        let element = try #require(model.draft?.elements.last)
        let before = try #require(model.draft?.frameInPoints(element.id))
        let moved = before.offsetBy(dx: 10, dy: 5)
        env.step { model.commit(.move, undoManager: env.undo) { $0.setFrame(element.id, points: moved) } }

        #expect(model.draft?.frameInPoints(element.id) == moved)
        #expect(try env.onDisk(id).frameInPoints(element.id) == moved)
        #expect(env.undo.canUndo)
        #expect(env.undo.undoActionName == "name:move")

        env.undo.undo()
        #expect(model.draft?.frameInPoints(element.id) == before)
        #expect(try env.onDisk(id).frameInPoints(element.id) == before)
        #expect(env.undo.canRedo)

        env.undo.redo()
        #expect(model.draft?.frameInPoints(element.id) == moved)
        #expect(try env.onDisk(id).frameInPoints(element.id) == moved)
    }

    @Test func previewThenEndIsOneUndoStep() throws {
        let env = try EditorEnv(); defer { env.cleanup() }
        let model = env.model()
        model.selectTemplate(try env.id(seed: "default-ro"), undoManager: env.undo)
        let id = try #require(model.selectedTemplateID)
        let index = try #require(model.draft?.elements.firstIndex { textOf($0) != nil })
        let original = try #require(textOf(model.draft?.elements[index]))
        let typed = "Sunt de acord"
        for count in [1, 4, 8, 11, typed.count] {
            model.preview { template in
                guard case .text(var content) = template.elements[index].content else { return }
                content.text = String(typed.prefix(count))
                template.elements[index].content = .text(content)
            }
        }
        #expect(textOf(model.draft?.elements[index]) == typed)
        #expect(textOf(try env.onDisk(id).elements[index]) == original)   // a preview saves nothing
        #expect(!env.undo.canUndo)

        env.step { model.endPreview(.editText, undoManager: env.undo) }
        #expect(textOf(try env.onDisk(id).elements[index]) == typed)

        env.undo.undo()
        #expect(textOf(model.draft?.elements[index]) == original)
        #expect(textOf(try env.onDisk(id).elements[index]) == original)
        #expect(!env.undo.canUndo)
    }

    @Test func undoSwitchesBackToEditedTemplate() throws {
        let env = try EditorEnv(); defer { env.cleanup() }
        let model = env.model()
        let a = try env.id(seed: "default-ro"), b = try env.id(seed: "default-en")
        model.selectTemplate(a, undoManager: env.undo)
        env.step { model.commit(.editProperty, undoManager: env.undo) { $0.name = "Edited" } }
        model.selectTemplate(b, undoManager: env.undo)
        model.selection = model.draft?.elements.first?.id

        env.undo.undo()
        #expect(model.selectedTemplateID == a)
        #expect(model.selection == nil)
        #expect(model.draft?.name == "Semnat electronic (ro)")
        #expect(env.library.template(a)?.template.name == "Semnat electronic (ro)")
    }

    @Test func undoOfDeletedTemplateDoesNothing() throws {
        let env = try EditorEnv(); defer { env.cleanup() }
        let model = env.model()
        let a = try env.id(seed: "default-ro")
        model.selectTemplate(a, undoManager: env.undo)
        env.step { model.commit(.editProperty, undoManager: env.undo) { $0.name = "Edited" } }
        try env.library.delete(a)   // behind the editor's back: its undo stack still holds the step
        let revision = env.library.revision

        env.undo.undo()
        #expect(env.library.template(a)?.template.id != a)
        #expect(env.library.revision == revision)
        #expect(!env.undo.canRedo)
    }

    @Test func deleteTemplateClearsUndoAndPromotesDefault() throws {
        let env = try EditorEnv(); defer { env.cleanup() }
        let model = env.model()
        let moldSign = try #require(model.selectedTemplateID)
        env.step { model.commit(.editProperty, undoManager: env.undo) { $0.reason = "x" } }
        #expect(env.undo.canUndo)

        try model.deleteSelectedTemplate(undoManager: env.undo)
        #expect(!env.library.templates.contains { $0.template.id == moldSign })
        #expect(env.library.defaultID == env.library.templates.first?.template.id)
        #expect(env.library.defaultID == (try env.id(seed: "default-ro")))
        #expect(model.selectedTemplateID == env.library.defaultID)
        #expect(!env.undo.canUndo)
    }

    @Test func deletingLastTemplateBlocksVisibleSigning() throws {
        let env = try EditorEnv(); defer { env.cleanup() }
        let model = env.model()
        for _ in 0..<4 { try model.deleteSelectedTemplate(undoManager: env.undo) }
        #expect(env.library.templates.isEmpty)
        #expect(model.selectedTemplateID == nil && model.draft == nil && model.layers.isEmpty)
        let session = env.session()
        #expect(session.blockers.contains(.noTemplate))
        session.isVisible = false
        #expect(!session.blockers.contains(.noTemplate))
    }

    @Test func documentFallsBackWhenTemplateDeleted() throws {
        let env = try EditorEnv(); defer { env.cleanup() }
        let model = env.model()
        let x = try env.id(seed: "default-ru")
        let session = env.session()
        session.selectedTemplateID = x
        #expect(session.template?.template.id == x)
        model.selectTemplate(x, undoManager: env.undo)
        try model.deleteSelectedTemplate(undoManager: env.undo)
        #expect(session.template?.template.id == env.library.defaultID)
    }

    @Test func documentSessionSeesEditsLive() throws {
        let env = try EditorEnv(); defer { env.cleanup() }
        let model = env.model()
        let session = env.session()
        let index = try #require(model.draft?.elements.firstIndex { textOf($0) != nil })
        let revision = env.library.revision
        env.step {
            model.commit(.editText, undoManager: env.undo) { template in
                guard case .text(var content) = template.elements[index].content else { return }
                content.text = "Semnat de {name}"
                template.elements[index].content = .text(content)
            }
        }
        #expect(env.library.revision == revision + 1)
        #expect(textOf(session.template?.template.elements[index]) == "Semnat de {name}")
    }

    @Test func restoreDefaultsAddsMissingOnly() throws {
        let env = try EditorEnv(); defer { env.cleanup() }
        let model = env.model()
        let ro = try env.id(seed: "default-ro"), en = try env.id(seed: "default-en")
        try model.deleteSelectedTemplate(undoManager: env.undo)   // MoldSign
        model.selectTemplate(try env.id(seed: "default-ru"), undoManager: env.undo)
        try model.deleteSelectedTemplate(undoManager: env.undo)
        #expect(env.library.templates.count == 2)

        try model.restoreDefaults()
        #expect(env.library.templates.count == 4)
        #expect(env.library.templates.first?.template.seedID == "default-moldsign")
        #expect(env.library.templates.contains { $0.template.id == ro })
        #expect(env.library.templates.contains { $0.template.id == en })
        #expect(model.selectedTemplateID == ro)   // the selection stays where it was
    }

    @Test func previewDataFromCardOrSample() throws {
        let env = try EditorEnv(); defer { env.cleanup() }
        let noCard = env.model()
        #expect(noCard.previewSource == .sample)
        #expect(noCard.previewData.name == "Ion Popescu")

        let identity = SigningIdentity(providerID: "fake", tokenLabel: "Card", slotID: 1, keyID: Data([1]),
                                       certificateDER: try AppTestEnv.der("signer-rsa"), chainDER: [],
                                       keyAlgorithm: .rsa(bits: 2048), subjectCommonName: "Ion Popescu Ș",
                                       isNonRepudiation: true, notAfter: .distantFuture)
        env.card.apply(.card(CardInfo(slotID: 1, readerName: "R", tokenLabel: "Card", tokenModel: "M",
                                      identities: [identity], pinHint: .normal, pinLocked: false)))
        let model = env.model()
        #expect(model.previewSource == .card)
        #expect(model.previewData.name == "Ion Popescu Ș")
        #expect(model.previewData.issuer == "MDSign Test Sub CA")
        #expect(model.previewData.reason == "eIDSign Signature")   // the selected template's (MoldSign's) reason
        model.previewSource = .sample
        #expect(model.previewData.name == "Ion Popescu")
    }

    @Test func addImageRejectsUnsupported() throws {
        let env = try EditorEnv(); defer { env.cleanup() }
        let model = env.model()
        let before = model.draft
        #expect(throws: TemplateStoreError.unsupportedImage) {
            try model.addImage(data: Data("hello".utf8), fileName: "hello.png", at: nil, undoManager: env.undo)
        }
        #expect(model.draft == before)
        #expect(!env.undo.canUndo)
    }

    @Test func importedPNGKeepsAlpha() throws {
        let env = try EditorEnv(); defer { env.cleanup() }
        let model = env.model()
        try model.newTemplate(named: "Image")
        model.selection = model.draft?.elements.first?.id
        env.step { model.deleteSelection(undoManager: env.undo) }
        #expect(model.draft?.elements.isEmpty == true)

        try env.step {
            try model.addImage(data: try halfTransparentPNG(width: 40, height: 20), fileName: "sig.png", at: nil,
                               undoManager: env.undo)
        }
        let draft = try #require(model.draft)
        let element = try #require(draft.elements.last)
        #expect(model.selection == element.id)
        #expect(model.layers.first?.kind == .image && model.layers.first?.title == "sig.png")
        let loaded = try #require(model.loaded)
        #expect(loaded.problems.isEmpty)
        let image = StampRenderer.render(draft, images: loaded.images, data: model.previewData,
                                         pixelSize: draft.canvas.cgSize, opaque: false)
        let plane = try alphaPlane(image)
        let frame = try #require(draft.frameInPoints(element.id))   // 1 px per pt
        #expect(frame.width > 10 && frame.height > 10)
        let rows = Int(frame.minY.rounded(.up)) + 1..<Int(frame.maxY.rounded(.down)) - 1
        let left = Int(frame.minX.rounded(.up)) + 1..<Int(frame.midX.rounded(.down)) - 1
        let right = Int(frame.midX.rounded(.up)) + 1..<Int(frame.maxX.rounded(.down)) - 1
        let leftAlpha = rows.flatMap { y in left.map { x in plane.alpha[y * plane.width + x] } }
        let rightAlpha = rows.flatMap { y in right.map { x in plane.alpha[y * plane.width + x] } }
        #expect(!leftAlpha.isEmpty && leftAlpha.allSatisfy { $0 == 0 })
        #expect(!rightAlpha.isEmpty && rightAlpha.allSatisfy { $0 == 255 })
    }

    @Test func warningsListSkippedAndOverflow() throws {
        let broken = UUID().uuidString
        let env = try EditorEnv { dir in
            let folder = dir.appendingPathComponent(broken)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data("{".utf8).write(to: folder.appendingPathComponent("template.json"))
        }
        defer { env.cleanup() }
        let model = env.model()
        #expect(model.warnings.contains(.skippedTemplate(directoryName: broken, .unreadable)))
        #expect(!model.warnings.contains { if case .overflowingElements = $0 { true } else { false } })

        try model.newTemplate(named: "Overflow")
        let text = try #require(model.draft?.elements.first?.id)
        env.step {
            model.commit(.move, undoManager: env.undo) { $0.setFrame(text, points: CGRect(x: 10, y: 20, width: 60, height: 30)) }
        }
        env.step { model.addQR(undoManager: env.undo) }   // by the right edge
        let qr = try #require(model.selection)
        env.step { model.setCanvasSize(StampSize(width: 100, height: 70), undoManager: env.undo) }
        #expect(model.overflowing == [qr])
        #expect(model.warnings.contains(.overflowingElements(1)))
        #expect(model.warnings.contains(.skippedTemplate(directoryName: broken, .unreadable)))
    }

    @Test func qrCapacityWarning() throws {
        let env = try EditorEnv(); defer { env.cleanup() }
        let model = env.model()
        env.step { model.addQR(undoManager: env.undo) }
        let qr = try #require(model.selection)
        #expect(!model.warnings.contains(.qrTooLong(elementID: qr)))
        #expect(model.layers.first { $0.id == qr }?.hasProblem == false)
        env.step {
            model.commit(.editText, undoManager: env.undo) { template in
                guard let index = template.elements.firstIndex(where: { $0.id == qr }) else { return }
                template.elements[index].content = .qr(QRContent(text: String(repeating: "a", count: 5000)))
            }
        }
        #expect(model.warnings.contains(.qrTooLong(elementID: qr)))
        #expect(model.layers.first { $0.id == qr }?.hasProblem == true)
    }

    @Test func canvasResizeIsOneUndoStep() throws {
        let env = try EditorEnv(); defer { env.cleanup() }
        let model = env.model()
        let before = try #require(model.draft)
        env.step { model.setCanvasSize(StampSize(width: 300, height: 120), undoManager: env.undo) }
        #expect(model.draft?.canvas == StampSize(width: 300, height: 120))
        env.undo.undo()
        #expect(model.draft?.canvas == before.canvas)
        #expect(model.draft?.elements.map(\.frame) == before.elements.map(\.frame))
        #expect(!env.undo.canUndo)
    }

    @Test func layersTopToBottom() throws {
        let env = try EditorEnv(); defer { env.cleanup() }
        let model = env.model()
        #expect(model.layers.map(\.kind) == [.text, .rectangle, .text, .image])   // slogan, box, line block, emblem
        #expect(model.layers.map(\.title) == ["MOLDOVA EUROPEANĂ", "", "Digitally signed by {name}", "moldsign-emblem.png"])
        #expect(model.layers.allSatisfy { !$0.hasProblem })
        model.selectTemplate(try env.id(seed: "default-ro"), undoManager: env.undo)
        #expect(model.layers.map(\.kind) == [.text, .text, .text, .rectangle])
        #expect(model.layers.map(\.id) == model.draft?.elements.reversed().map(\.id))
    }

    @Test func addEmblemToNewTemplate() throws {
        let env = try EditorEnv(); defer { env.cleanup() }
        let model = env.model()
        try model.newTemplate(named: "Emblem")
        #expect(model.draft?.name == "Emblem" && model.draft?.canvas == StampSize(width: 200, height: 70))
        #expect(model.layers.map(\.kind) == [.text])
        try env.step { try model.addEmblem(undoManager: env.undo) }
        #expect(model.layers.map(\.kind) == [.image, .text])
        #expect(model.selection == model.layers.first?.id)
        let loaded = try #require(model.loaded)
        let fileName = try #require(model.layers.first?.title)
        #expect(loaded.images[fileName] != nil)
        #expect(loaded.problems.isEmpty)
        env.undo.undo()
        #expect(model.layers.map(\.kind) == [.text])
    }

    @Test func arrangeIsOneUndoStep() throws {
        let env = try EditorEnv(); defer { env.cleanup() }
        let model = env.model()
        model.selectTemplate(try env.id(seed: "default-ro"), undoManager: env.undo)
        let top = try #require(model.layers.first?.id)
        model.selection = top
        env.step { model.sendSelectionToBack(undoManager: env.undo) }
        #expect(model.layers.last?.id == top)
        env.undo.undo()
        #expect(model.layers.first?.id == top)
        #expect(!env.undo.canUndo)
        model.bringSelectionToFront(undoManager: env.undo)   // already on top: no step
        #expect(!env.undo.canUndo)
    }

    @Test func textDoesNotFitWarning() throws {
        let env = try EditorEnv(); defer { env.cleanup() }
        let model = env.model()
        try model.newTemplate(named: "Fit")
        let text = try #require(model.draft?.elements.first?.id)
        func setFit(_ fit: Bool) {
            env.step {
                model.commit(.editProperty, undoManager: env.undo) { template in
                    guard case .text(var content) = template.elements[0].content else { return }
                    content.fitToFrame = fit
                    template.elements[0].content = .text(content)
                    template.setFrame(text, points: CGRect(x: 20, y: 20, width: 160, height: 5))
                }
            }
        }
        setFit(false)
        #expect(model.warnings.contains(.textDoesNotFit(elementID: text)))
        setFit(true)   // a single line without lineHeight that fits once shrunk
        #expect(!model.warnings.contains(.textDoesNotFit(elementID: text)))
    }

    @Test func unreadableIndexWarnsAndRestoreRepairs() throws {
        let env = try EditorEnv { dir in try Data("{".utf8).write(to: dir.appendingPathComponent("library.json")) }
        defer { env.cleanup() }
        let model = env.model()
        #expect(model.warnings.contains(.indexUnreadable))
        try model.restoreDefaults()
        #expect(!model.warnings.contains(.indexUnreadable))
        #expect(env.library.templates.compactMap(\.template.seedID)
            == ["default-moldsign", "default-ro", "default-ru", "default-en"])
    }

    // MARK: Element and template operations

    @Test func addedElementsGoOnTopAndAreSelected() throws {
        let env = try EditorEnv(); defer { env.cleanup() }
        let model = env.model()
        model.selectTemplate(try env.id(seed: "default-ro"), undoManager: env.undo)
        env.step { model.addText(undoManager: env.undo) }
        #expect(model.selection == model.draft?.elements.last?.id && textOf(model.draft?.elements.last) == "{name}")
        env.step { model.addShape(.line, undoManager: env.undo) }
        #expect(model.layers.first?.kind == .line && model.selection == model.layers.first?.id)
        env.step { model.addQR(undoManager: env.undo) }
        #expect(model.layers.first?.kind == .qr && model.selection == model.layers.first?.id)
        #expect(model.layers.count == 7)
    }

    @Test func selectionOperations() throws {
        let env = try EditorEnv(); defer { env.cleanup() }
        let model = env.model()
        model.selectTemplate(try env.id(seed: "default-ro"), undoManager: env.undo)
        let id = try #require(model.layers.first?.id)
        model.selection = id
        let frame = try #require(model.draft?.frameInPoints(id))

        env.step { model.nudgeSelection(by: CGSize(width: 1, height: -10), undoManager: env.undo) }
        #expect(model.draft?.frameInPoints(id) == frame.offsetBy(dx: 1, dy: -10))

        env.step { model.duplicateSelection(undoManager: env.undo) }
        let copy = try #require(model.selection)
        #expect(copy != id && model.layers.first?.id == copy && model.layers.count == 5)

        env.step { model.deleteSelection(undoManager: env.undo) }
        #expect(model.selection == nil && model.layers.count == 4)

        env.step { model.moveLayers(fromOffsets: [0], toOffset: 2, undoManager: env.undo) }
        #expect(model.layers[1].id == id)

        for _ in 0..<4 { env.undo.undo() }
        #expect(model.draft == env.library.template(try env.id(seed: "default-ro"))?.template)
        #expect(model.draft?.frameInPoints(id) == frame)
        #expect(model.layers.first?.id == id && model.layers.count == 4)
        #expect(!env.undo.canUndo)
    }

    @Test func elementAtPointIsTopmost() throws {
        let env = try EditorEnv(); defer { env.cleanup() }
        let model = env.model()
        model.selectTemplate(try env.id(seed: "default-ro"), undoManager: env.undo)
        let names = try #require(model.draft?.elements[2].id)   // "{name}" line over the frame
        #expect(model.element(at: CGPoint(x: 100, y: 35)) == names)
        #expect(model.element(at: CGPoint(x: 2, y: 2)) == model.draft?.elements[0].id)
        #expect(model.element(at: CGPoint(x: 500, y: 500)) == nil)
    }

    /// Types "Sunt de acord" into the first text element of the selected template as a preview (not ended).
    private func typePreview(_ model: TemplateEditorModel) throws -> Int {
        let index = try #require(model.draft?.elements.firstIndex { textOf($0) != nil })
        model.preview { template in
            guard case .text(var content) = template.elements[index].content else { return }
            content.text = "Sunt de acord"
            template.elements[index].content = .text(content)
        }
        return index
    }

    @Test func switchingTemplateEndsPreviewAsOneStep() throws {
        let env = try EditorEnv(); defer { env.cleanup() }
        let model = env.model(actionName: { "name:\($0)" })
        let a = try env.id(seed: "default-ro"), b = try env.id(seed: "default-en")
        model.selectTemplate(a, undoManager: env.undo)
        let original = try #require(model.draft)
        model.selection = model.layers.first?.id
        let index = try typePreview(model)

        env.step { model.selectTemplate(b, undoManager: env.undo) }
        #expect(model.selectedTemplateID == b && model.selection == nil)
        #expect(model.draft?.name == "Digitally signed (en)")
        #expect(textOf(try env.onDisk(a).elements[index]) == "Sunt de acord")
        #expect(env.undo.undoActionName == "name:editText")

        env.undo.undo()
        #expect(model.selectedTemplateID == a)
        #expect(model.draft == original)
        #expect(try env.onDisk(a) == original)
        #expect(!env.undo.canUndo)
    }

    @Test func newTemplateEndsPreviewAsOneStep() throws {
        let env = try EditorEnv(); defer { env.cleanup() }
        let model = env.model()
        let a = try env.id(seed: "default-ro")
        model.selectTemplate(a, undoManager: env.undo)
        let original = try #require(model.draft)
        let index = try typePreview(model)

        try env.step { try model.newTemplate(named: "New", undoManager: env.undo) }
        #expect(model.draft?.name == "New")
        #expect(textOf(try env.onDisk(a).elements[index]) == "Sunt de acord")

        env.undo.undo()
        #expect(model.selectedTemplateID == a)
        #expect(try env.onDisk(a) == original)
        #expect(!env.undo.canUndo)
    }

    @Test func templateListOperationsWithoutUndoManagerStillSaveThePreview() throws {
        let env = try EditorEnv(); defer { env.cleanup() }
        let model = env.model()
        let a = try env.id(seed: "default-ro")
        model.selectTemplate(a, undoManager: env.undo)
        var index = try typePreview(model)
        try model.setDefault(a)
        #expect(env.library.defaultID == a)
        #expect(textOf(try env.onDisk(a).elements[index]) == "Sunt de acord")

        model.preview { $0.name = "Before copy" }
        try model.duplicateSelectedTemplate(named: "Copy")
        #expect(try env.onDisk(a).name == "Before copy")
        #expect(model.draft?.name == "Copy")
        #expect(textOf(model.draft?.elements[index]) == "Sunt de acord")   // the copy has the ended preview

        index = try typePreview(model)
        model.preview { $0.name = "Copy edited" }
        try model.restoreDefaults()
        #expect(model.draft?.name == "Copy edited")
        #expect(try env.onDisk(try #require(model.selectedTemplateID)).name == "Copy edited")
        #expect(!env.undo.canUndo)
    }

    @Test func deletingTemplateDiscardsPreview() throws {
        let env = try EditorEnv(); defer { env.cleanup() }
        let model = env.model()
        model.selectTemplate(try env.id(seed: "default-ro"), undoManager: env.undo)
        _ = try typePreview(model)
        try model.deleteSelectedTemplate(undoManager: env.undo)
        #expect(model.selectedTemplateID == env.library.defaultID)
        #expect(model.draft == env.library.template(nil)?.template)
        #expect(!env.undo.canUndo)
    }

    @Test func commitDuringPreviewEndsItFirst() throws {
        let env = try EditorEnv(); defer { env.cleanup() }
        let model = env.model(actionName: { "name:\($0)" })
        let a = try env.id(seed: "default-ro")
        model.selectTemplate(a, undoManager: env.undo)
        let original = try #require(model.draft)
        let index = try typePreview(model)
        let element = original.elements[0].id
        let moved = try #require(original.frameInPoints(element)).offsetBy(dx: 3, dy: 0)

        let revision = env.library.revision
        env.step { model.commit(.move, undoManager: env.undo) { $0.setFrame(element, points: moved) } }
        #expect(env.library.revision == revision + 2)   // the typing saved first, then the move
        let disk = try env.onDisk(a)
        #expect(textOf(disk.elements[index]) == "Sunt de acord" && disk.frameInPoints(element) == moved)
        #expect(env.undo.undoActionName == "name:move")

        // Both registrations fall into the event's one undo group: one undo reverts the move and the typing.
        env.undo.undo()
        #expect(try model.draft == original && env.onDisk(a) == original)
        #expect(!env.undo.canUndo)

        env.undo.redo()
        #expect(textOf(model.draft?.elements[index]) == "Sunt de acord" && model.draft?.frameInPoints(element) == moved)
    }

    @Test func redoAfterTemplateSwitchingUndo() throws {
        let env = try EditorEnv(); defer { env.cleanup() }
        let model = env.model()
        let a = try env.id(seed: "default-ro"), b = try env.id(seed: "default-en")
        model.selectTemplate(a, undoManager: env.undo)
        env.step { model.commit(.editProperty, undoManager: env.undo) { $0.name = "Edited" } }
        model.selectTemplate(b, undoManager: env.undo)
        env.undo.undo()
        #expect(model.selectedTemplateID == a && model.draft?.name == "Semnat electronic (ro)")

        model.selectTemplate(b, undoManager: env.undo)
        env.undo.redo()
        #expect(model.selectedTemplateID == a)
        #expect(try model.draft?.name == "Edited" && env.onDisk(a).name == "Edited")
        #expect(env.undo.canUndo && !env.undo.canRedo)
    }

    @Test func missingFontIsAWarning() throws {
        let env = try EditorEnv(); defer { env.cleanup() }
        let model = env.model()
        try model.newTemplate(named: "Font")
        env.step {
            model.commit(.editProperty, undoManager: env.undo) { template in
                guard case .text(var content) = template.elements[0].content else { return }
                content.fontFamily = "No Such Font Family 4711"
                template.elements[0].content = .text(content)
            }
        }
        #expect(model.warnings.contains(.templateProblem(.missingFont("No Such Font Family 4711"))))
        #expect(model.layers.allSatisfy { !$0.hasProblem })
    }

    @Test func cardPreviewFollowsTheCard() throws {
        let env = try EditorEnv(); defer { env.cleanup() }
        env.card.apply(.card(CardInfo(slotID: 1, readerName: "R", tokenLabel: "Card", tokenModel: "M",
                                      identities: [.fake(cn: "Ion Popescu A")], pinHint: .normal, pinLocked: false)))
        let model = env.model()
        #expect(model.previewData.name == "Ion Popescu A")
        env.card.apply(.card(CardInfo(slotID: 1, readerName: "R", tokenLabel: "Card", tokenModel: "M",
                                      identities: [.fake(cn: "Ion Popescu B")], pinHint: .normal, pinLocked: false)))
        #expect(model.previewData.name == "Ion Popescu B")   // the cached identity values follow the card
        env.card.apply(.noCard)
        #expect(model.previewSource == .sample && model.previewData.name == "Ion Popescu")   // Falls back
    }

    /// Until the person chooses, the source follows the card; without a card it is the sample, and a choice of
    /// "From Card" comes back with the card.
    @Test func previewSourceFollowsTheCardUntilChosen() throws {
        let env = try EditorEnv(); defer { env.cleanup() }
        let card = CardState.card(CardInfo(slotID: 1, readerName: "R", tokenLabel: "Card", tokenModel: "M",
                                           identities: [.fake(cn: "Ion Popescu A")], pinHint: .normal, pinLocked: false))
        let model = env.model()
        #expect(model.previewSource == .sample && !model.canPreviewCard)
        env.card.apply(card)
        #expect(model.previewSource == .card && model.canPreviewCard)
        #expect(model.previewData.name == "Ion Popescu A")
        env.card.apply(.noCard)
        #expect(model.previewSource == .sample && !model.canPreviewCard)

        env.card.apply(card)
        model.previewSource = .sample   // chosen: stays, whatever the card does
        env.card.apply(.noCard)
        env.card.apply(card)
        #expect(model.previewSource == .sample && model.previewData.name == "Ion Popescu")

        model.previewSource = .card
        env.card.apply(.noCard)
        #expect(model.previewSource == .sample)   // nothing to show from the card
        env.card.apply(card)
        #expect(model.previewSource == .card)     // the choice comes back with the card
    }

    /// ↶ with typing in progress undoes the typing (saved first as one step), not the step before it; ↷ brings
    /// the typing back.
    @Test func undoEndsAPendingPreviewFirst() throws {
        let env = try EditorEnv(); defer { env.cleanup() }
        let model = env.model()
        model.selectTemplate(try env.id(seed: "default-ro"), undoManager: env.undo)
        let id = try #require(model.selectedTemplateID)
        env.step { model.commit(.editProperty, undoManager: env.undo) { $0.name = "Renamed" } }
        let index = try #require(model.draft?.elements.firstIndex { textOf($0) != nil })
        let original = try #require(textOf(model.draft?.elements[index]))
        #expect(!model.hasPendingPreview)
        model.preview { template in
            guard case .text(var content) = template.elements[index].content else { return }
            content.text = "Sunt de acord"
            template.elements[index].content = .text(content)
        }
        #expect(model.hasPendingPreview)

        model.undo(undoManager: env.undo)
        #expect(!model.hasPendingPreview)
        #expect(textOf(model.draft?.elements[index]) == original)
        #expect(textOf(try env.onDisk(id).elements[index]) == original)
        #expect(try env.onDisk(id).name == "Renamed")   // the step before the typing is still there
        #expect(env.undo.canUndo && env.undo.canRedo)

        model.redo(undoManager: env.undo)
        #expect(textOf(try env.onDisk(id).elements[index]) == "Sunt de acord")
        model.undo(undoManager: env.undo)
        model.undo(undoManager: env.undo)
        #expect(try env.onDisk(id).name != "Renamed" && !env.undo.canUndo)
    }

    /// ↷ with typing in progress keeps the typing (a new step, which ends the redo history).
    @Test func redoEndsAPendingPreviewFirst() throws {
        let env = try EditorEnv(); defer { env.cleanup() }
        let model = env.model()
        let id = try #require(model.selectedTemplateID)
        env.step { model.commit(.editProperty, undoManager: env.undo) { $0.name = "Renamed" } }
        model.undo(undoManager: env.undo)
        #expect(env.undo.canRedo)
        model.preview { $0.location = "Chișinău" }
        model.redo(undoManager: env.undo)
        #expect(!model.hasPendingPreview && !env.undo.canRedo)
        #expect(try env.onDisk(id).location == "Chișinău")
        #expect(try env.onDisk(id).name != "Renamed")
        model.undo(undoManager: env.undo)
        #expect(try env.onDisk(id).location != "Chișinău")
    }

    /// A preview that changed nothing leaves no empty step behind.
    @Test func undoWithAnUnchangedPreviewUndoesTheStepBefore() throws {
        let env = try EditorEnv(); defer { env.cleanup() }
        let model = env.model()
        let id = try #require(model.selectedTemplateID)
        let name = try env.onDisk(id).name
        env.step { model.commit(.editProperty, undoManager: env.undo) { $0.name = "Renamed" } }
        model.preview { _ in }
        model.undo(undoManager: env.undo)
        #expect(try env.onDisk(id).name == name && !env.undo.canUndo)
    }

    @Test func newAndDuplicatedTemplatesAreSavedAndSelected() throws {
        let env = try EditorEnv(); defer { env.cleanup() }
        let model = env.model()
        try model.newTemplate(named: "New")
        let new = try #require(model.selectedTemplateID)
        #expect(try env.onDisk(new).name == "New")
        #expect(model.layers.map(\.kind) == [.text] && !env.undo.canUndo)

        model.selectTemplate(try env.id(seed: "default-ro"), undoManager: env.undo)
        try model.duplicateSelectedTemplate(named: "Copy")
        let copy = try #require(model.selectedTemplateID)
        #expect(model.draft?.name == "Copy" && model.draft?.seedID == nil)
        let order = env.library.templates.map(\.template.id)
        #expect(order.firstIndex(of: copy) == order.firstIndex(of: try env.id(seed: "default-ro")).map { $0 + 1 })

        try model.setDefault(copy)
        #expect(env.library.defaultID == copy)
        #expect(!env.undo.canUndo)
    }

    @Test func libraryDuplicateReturnsTheCopy() throws {
        let env = try EditorEnv(); defer { env.cleanup() }
        let ro = try env.id(seed: "default-ro")
        let revision = env.library.revision
        let copy = try env.library.duplicate(ro, named: "Copy")
        #expect(env.library.revision == revision + 1)
        #expect(env.library.template(copy)?.template.name == "Copy")
        #expect(env.library.templates.count == 5)
    }

    @Test func missingImageMarksLayer() throws {
        let env = try EditorEnv(); defer { env.cleanup() }
        let model = env.model()
        try model.newTemplate(named: "Missing")
        env.step {
            model.commit(.addImage, undoManager: env.undo) { template in
                template.insert(StampElement(frame: StampRect(x: 0, y: 0, width: 0.5, height: 0.5),
                                             content: .image(ImageContent(fileName: "missing.png", mode: .fit))),
                                above: nil)
            }
        }
        #expect(model.layers.first?.hasProblem == true && model.layers.last?.hasProblem == false)
        #expect(model.warnings.contains(.templateProblem(.missingImage("missing.png"))))
    }

    @Test func replaceImageKeepsFrameAndIsOneStep() throws {
        let env = try EditorEnv(); defer { env.cleanup() }
        let model = env.model()
        try model.newTemplate(named: "Replace")
        try env.step {
            try model.addImage(data: try halfTransparentPNG(width: 40, height: 20), fileName: "old.png", at: nil,
                               undoManager: env.undo)
        }
        let id = try #require(model.selection)
        let before = try #require(model.draft?.elements.first { $0.id == id })
        try env.step {
            try model.replaceImage(id, data: try halfTransparentPNG(width: 10, height: 30), fileName: "new.png",
                                   undoManager: env.undo)
        }
        let after = try #require(model.draft?.elements.first { $0.id == id })
        guard case .image(let content) = after.content else { Issue.record("not an image"); return }
        #expect(content.fileName == "new.png")
        #expect(after.frame == before.frame && after.opacity == before.opacity)
        #expect(model.loaded?.problems.isEmpty == true)
        #expect(env.undo.undoActionName == "replaceImage")
        // Refused data changes nothing.
        #expect(throws: TemplateStoreError.unsupportedImage) {
            try model.replaceImage(id, data: Data("hello".utf8), fileName: "x.png", undoManager: env.undo)
        }
        env.undo.undo()
        #expect(model.draft?.elements.first { $0.id == id } == before)
    }

    /// A colour dragged in the colour panel is previewed change by change and saved as one step.
    @Test func colourPreviewsEndAsOneStep() throws {
        let env = try EditorEnv(); defer { env.cleanup() }
        let model = env.model()
        let saved = try #require(model.draft)
        let id = try #require(saved.elements.first { if case .text = $0.content { true } else { false } }).id
        func colour(_ red: Double) -> StampColor { StampColor(red: red, green: 0.2, blue: 0.4) }
        func setColour(_ template: inout StampTemplate, _ color: StampColor) {
            guard let index = template.elements.firstIndex(where: { $0.id == id }),
                case .text(var text) = template.elements[index].content else { return }
            text.color = color
            template.elements[index].content = .text(text)
        }
        #expect(model.pendingPreviewID == nil)
        model.preview { setColour(&$0, colour(0.1)) }
        let first = try #require(model.pendingPreviewID)
        for red in [0.2, 0.3, 0.4] {
            model.preview { setColour(&$0, colour(red)) }
            #expect(model.pendingPreviewID == first, "one preview for the whole drag")
        }
        #expect(try env.onDisk(saved.id) == saved, "nothing saved while dragging")
        env.step { model.endPreview(.editProperty, undoManager: env.undo) }
        #expect(model.pendingPreviewID == nil)
        let after = try #require(model.draft?.elements.first { $0.id == id })
        guard case .text(let text) = after.content else { Issue.record("not a text"); return }
        #expect(text.color == colour(0.4))
        #expect(try env.onDisk(saved.id) == model.draft)
        #expect(env.undo.undoActionName == "editProperty")
        env.undo.undo()
        #expect(model.draft == saved, "one undo step returns the colour from before the drag")
        #expect(!env.undo.canUndo)
        // The next preview is another one.
        model.preview { setColour(&$0, colour(0.5)) }
        #expect(model.pendingPreviewID != nil && model.pendingPreviewID != first)
    }

    @Test func saveFailureIsReportedAndNotUndoable() throws {
        let env = try EditorEnv(); defer { env.cleanup() }
        let model = env.model()
        try Data("{".utf8).write(to: env.dir.appendingPathComponent("library.json"))
        env.library.reload()
        let before = model.draft
        model.commit(.editProperty, undoManager: env.undo) { $0.name = "Lost" }
        #expect(model.saveError == .unreadableIndex)
        #expect(model.draft == before)
        #expect(!env.undo.canUndo)
        try model.restoreDefaults()
        env.step { model.commit(.editProperty, undoManager: env.undo) { $0.name = "Kept" } }
        #expect(model.saveError == nil && model.draft?.name == "Kept")
    }

    /// The editor's alert clears the error when it is dismissed.
    @Test func saveErrorIsClearedWhenDismissed() throws {
        let env = try EditorEnv(); defer { env.cleanup() }
        let model = env.model()
        try Data("{".utf8).write(to: env.dir.appendingPathComponent("library.json"))
        env.library.reload()
        model.commit(.editProperty, undoManager: env.undo) { $0.name = "Lost" }
        #expect(model.saveError == .unreadableIndex)
        model.dismissSaveError()
        #expect(model.saveError == nil)
    }

    /// Typing that can't be saved when the person switches template is reported,
    /// not cleared by the switch.
    @Test func switchingTemplateWithFailedSaveKeepsError() throws {
        let env = try EditorEnv(); defer { env.cleanup() }
        let model = env.model()
        let a = try env.id(seed: "default-ro"), b = try env.id(seed: "default-en")
        model.selectTemplate(a, undoManager: env.undo)
        let original = try env.onDisk(a)
        model.preview { $0.name = "Typed" }
        try Data("{".utf8).write(to: env.dir.appendingPathComponent("library.json"))
        env.library.reload()

        model.selectTemplate(b, undoManager: env.undo)
        #expect(model.saveError == .unreadableIndex)
        #expect(model.selectedTemplateID == b)
        #expect(try env.onDisk(a) == original)
        #expect(!env.undo.canUndo)
    }

    /// "Done" asks whether the typing was saved: false when it could not be (`saveError` says why).
    @Test func endPreviewReportsWhetherItSaved() throws {
        let env = try EditorEnv(); defer { env.cleanup() }
        let model = env.model()
        #expect(model.endPreview(.editText, undoManager: env.undo), "nothing pending is nothing lost")
        model.preview { $0.name = "Saved" }
        env.step { #expect(model.endPreview(.editText, undoManager: env.undo)) }
        model.preview { $0.name = "Lost" }
        try Data("{".utf8).write(to: env.dir.appendingPathComponent("library.json"))
        env.library.reload()
        #expect(!model.endPreview(.editText, undoManager: env.undo))
        #expect(model.saveError == .unreadableIndex)
        #expect(!model.hasPendingPreview)
        #expect(model.draft?.name == "Saved")
    }

    /// An invalid final text in a field goes back to where the typing began: no step, nothing saved.
    @Test func discardingPreviewRestoresTheStartWithoutAStep() throws {
        let env = try EditorEnv(); defer { env.cleanup() }
        let model = env.model()
        let saved = try #require(model.draft)
        model.preview { $0.name = "M" }
        model.discardPreview()
        #expect(!model.hasPendingPreview)
        #expect(model.draft == saved)
        #expect(try env.onDisk(saved.id) == saved)
        #expect(!env.undo.canUndo)
        model.discardPreview()   // nothing pending: nothing happens
        #expect(model.draft == saved)
    }

    /// A delete that fails keeps the typing (it is discarded only once the template is gone).
    @Test func failedDeleteKeepsThePreview() throws {
        let env = try EditorEnv(); defer { env.cleanup() }
        let model = env.model()
        let a = try env.id(seed: "default-ro")
        model.selectTemplate(a, undoManager: env.undo)
        let index = try typePreview(model)
        try Data("{".utf8).write(to: env.dir.appendingPathComponent("library.json"))
        env.library.reload()
        #expect(throws: TemplateStoreError.unreadableIndex) { try model.deleteSelectedTemplate(undoManager: env.undo) }
        #expect(model.selectedTemplateID == a)
        #expect(model.hasPendingPreview)
        #expect(textOf(model.draft?.elements[index]) == "Sunt de acord")
    }

    // MARK: Export and import

    /// A file `name` in the environment's own folder (beside the library, removed with it).
    private func archiveURL(_ env: EditorEnv, _ name: String) -> URL {
        env.dir.appendingPathComponent(name).appendingPathExtension(TemplateStore.archiveExtension)
    }

    /// Typing not yet ended goes into the file: imported elsewhere, the template has the new text.
    @Test func exportIncludesUnfinishedTextEdit() throws {
        let env = try EditorEnv(); defer { env.cleanup() }
        let other = try EditorEnv(); defer { other.cleanup() }
        let model = env.model()
        model.selectTemplate(try env.id(seed: "default-ro"), undoManager: env.undo)
        let index = try typePreview(model)
        let url = archiveURL(env, "ro")

        try env.step { try model.exportSelectedTemplate(to: url, undoManager: env.undo) }
        #expect(!model.hasPendingPreview && env.undo.canUndo)   // the typing is one step, as before any list operation
        let imported = try other.store.importArchive(from: url)
        #expect(textOf(imported.elements[index]) == "Sunt de acord")
        #expect(imported.name == "Semnat electronic (ro)")
    }

    @Test func importSelectsLastImported() throws {
        let env = try EditorEnv(); defer { env.cleanup() }
        let ro = archiveURL(env, "ro"), en = archiveURL(env, "en")
        try env.store.exportArchive(id: try env.id(seed: "default-ro"), to: ro)
        try env.store.exportArchive(id: try env.id(seed: "default-en"), to: en)
        let model = env.model()

        let failures = model.importTemplates(from: [ro, en], undoManager: env.undo)
        #expect(failures.isEmpty)
        #expect(env.library.templates.count == 6)
        let names = env.library.templates.suffix(2).map(\.template.name)
        #expect(names == ["Semnat electronic (ro)", "Digitally signed (en)"])
        #expect(model.selectedTemplateID == env.library.templates.last?.template.id)
        #expect(model.draft?.name == "Digitally signed (en)" && model.draft?.seedID == nil)
        #expect(!env.undo.canUndo)
    }

    @Test func importReportsFailuresPerFileAndKeepsGoing() throws {
        let env = try EditorEnv(); defer { env.cleanup() }
        let bad = archiveURL(env, "bad"), good = archiveURL(env, "good")
        try Data("not a zip".utf8).write(to: bad)
        try env.store.exportArchive(id: try env.id(seed: "default-en"), to: good)
        let model = env.model()

        let failures = model.importTemplates(from: [bad, good], undoManager: env.undo)
        #expect(failures.count == 1)
        #expect(failures.first?.0 == bad)
        #expect(failures.first?.1 == .archiveUnreadable)
        #expect(env.library.templates.count == 5)
        #expect(model.selectedTemplateID == env.library.templates.last?.template.id)
        #expect(model.draft?.name == "Digitally signed (en)")
    }

    @Test func suggestedExportNameIsSanitized() throws {
        let env = try EditorEnv(); defer { env.cleanup() }
        let model = TemplateEditorModel(library: env.library, card: env.card, untitledName: "Șablon")
        #expect(model.suggestedExportName == "eIDSign")

        env.step { model.commit(.editProperty, undoManager: env.undo) { $0.name = "a/b:c" } }
        let name = try #require(model.suggestedExportName)
        #expect(!name.isEmpty && !name.contains("/") && !name.contains(":"))
        #expect(name.contains("a") && name.contains("b") && name.contains("c"))

        env.step { model.commit(.editProperty, undoManager: env.undo) { $0.name = " \t\u{7}  " } }
        #expect(model.suggestedExportName == "Șablon")

        model.selectTemplate(nil, undoManager: env.undo)
        #expect(model.suggestedExportName == nil)
    }
}
