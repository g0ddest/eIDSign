import CoreGraphics
import Foundation
import EIDSignCore
import EIDSignStamp
import PDFKit
import Testing
@testable import EIDSignAppModel

@MainActor @Suite struct EndToEndTests {
    @Test(.enabled(if: AppTestEnv.integration)) func endToEndWithSoftHSM() async throws {
        try await run(leavingOut: false)
    }

    /// MoldSign with «Leave Out» on the reason: the signed file has /Location but no /Reason.
    @Test(.enabled(if: AppTestEnv.integration)) func omittedReasonIsNotInTheSignedFile() async throws {
        try await run(leavingOut: true)
    }

    private func run(leavingOut: Bool) async throws {
        AppTestEnv.configureSoftHSM()
        let path = AppTestEnv.softHSMLibrary
        precondition(!path.contains("bit4xpki"))
        let dir = try AppTestEnv.tmpDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let suite = TestPreferences.newSuite()
        defer {
            TestPreferences.remove(suite: suite)
            TestPreferences.remove(suite: suite + ".lang")
        }
        let settings = AppSettings(defaults: UserDefaults(suiteName: suite)!, languageDefaults: UserDefaults(suiteName: suite + ".lang")!)
        settings.tsaURL = AppTestEnv.tsaURL.absoluteString

        let backend = try PKCS11CardBackend(libraryPath: path)
        let monitor = CardMonitor(makeBackend: { _ in backend })
        await monitor.setDriver(.override(path))
        let status = CardStatus()
        status.apply(await monitor.refreshNow())
        guard case .card(let info) = status.state else {
            Issue.record("expected .card, got \(status.state)")
            return
        }

        let store = TemplateStore(directory: dir.appendingPathComponent("templates"))
        try store.seedIfNeeded()
        let library = TemplateLibrary(store: store)

        let data = try AppTestEnv.pdf("multipage")
        let source = dir.appendingPathComponent("multipage.pdf")
        try data.write(to: source)
        let doc = try #require(PDFDocument(data: data))
        let pages = (0..<doc.pageCount).compactMap { doc.page(at: $0) }.map(PageGeometry.init(pdfKitPage:))
        let analysis = DocumentAnalysis.analyze(data: data, pdfKitPages: pages)
        let session = DocumentSession(sourceURL: source, data: data, analysis: analysis, library: library,
                                      settings: settings, card: status)
        if leavingOut {
            let moldSign = try #require(library.templates.first { $0.template.seedID == "default-moldsign" })
            session.selectedTemplateID = moldSign.template.id
            session.reasonChoice = .omitted
        }
        session.selectedIdentityID = try #require(info.identities.first { $0.subjectCommonName == "Ion Popescu Ș" }).id

        let model = SigningSheetModel(session: session, monitor: monitor,
                                      service: PAdESSigningService(provider: backend.signingProvider), settings: settings)
        await model.prepare()
        model.pin = "1234"
        await model.sign()

        let target = dir.appendingPathComponent("multipage-signed.pdf")
        #expect(model.phase == .finished(SigningOutcome(savedURL: target, level: .blt, notes: [])))
        let signedData = try Data(contentsOf: target)

        let sig = try await AppTestEnv.pdfsig(signedData)
        #expect(sig.stdout.contains("Signature is Valid."), "\(sig.stdout) \(sig.stderr)")
        // This pdfsig prints neither entry, so the signature dictionary's keys are looked up in the bytes.
        let raw = String(decoding: signedData, as: UTF8.self)
        if leavingOut {
            #expect(!raw.contains("/Reason"))
            #expect(raw.contains("/Location"))
            #expect(raw.contains("Moldova"))
        } else {
            // The negative control: the same lookup finds the template's reason when it is not left out.
            #expect(raw.contains("/Reason"))
        }

        let signedModel = try PDFDocumentModel(data: signedData)
        #expect(signedModel.existingSignatures().last?.signerName == "Ion Popescu Ș")

        let signedDoc = try #require(PDFDocument(data: signedData))
        let page = try #require(signedDoc.page(at: 4))
        let widget = try #require(page.annotations.first { $0.type == "Widget" })
        let expected = analysis.pages[4].pageRect(fromVisible: session.effectivePlacement.rect)
        #expect(abs(widget.bounds.minX - expected.minX) < 0.01)
        #expect(abs(widget.bounds.minY - expected.minY) < 0.01)
        #expect(abs(widget.bounds.width - expected.width) < 0.01)
        #expect(abs(widget.bounds.height - expected.height) < 0.01)
        #expect(try Data(contentsOf: source) == data)
    }
}
