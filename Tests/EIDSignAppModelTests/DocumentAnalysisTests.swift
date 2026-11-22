import CoreGraphics
import Foundation
import PDFKit
import Testing
@testable import EIDSignAppModel
@testable import EIDSignCore

@Suite struct DocumentAnalysisTests {
    private func pdfKitPages(_ data: Data) throws -> [PageGeometry] {
        let doc = try #require(PDFDocument(data: data))
        return (0..<doc.pageCount).compactMap { doc.page(at: $0) }.map(PageGeometry.init(pdfKitPage:))
    }

    @Test func encryptedIsRefused() throws {
        let a = DocumentAnalysis.analyze(data: try AppTestEnv.pdf("encrypted-user"), pdfKitPages: nil)
        #expect(a.issue == .encrypted)
        #expect(a.model == nil)
    }

    @Test func ownerPasswordOnlyIsProtectedFromChanges() throws {
        let data = try AppTestEnv.pdf("encrypted-owner")
        let doc = try #require(PDFDocument(data: data))
        #expect(doc.isLocked == false)
        let a = DocumentAnalysis.analyze(data: data, pdfKitPages: try pdfKitPages(data))
        #expect(a.issue == .protectedFromChanges)
        #expect(a.model == nil)
    }

    @Test func notAPDFIsRefused() {
        #expect(DocumentAnalysis.analyze(data: Data("hello".utf8), pdfKitPages: nil).issue == .notPDF)
    }

    @Test func damagedIsRefused() throws {
        let a = DocumentAnalysis.analyze(data: Data("%PDF-1.4\nnot a document".utf8), pdfKitPages: nil)
        #expect(a.issue == .damaged)
        #expect(a.model == nil)
    }

    @Test func pdfKitFailureIsDamaged() throws {
        let a = DocumentAnalysis.analyze(data: try AppTestEnv.pdf("classic"), pdfKitPages: nil)
        #expect(a.issue == .damaged)
    }

    @Test func certifiedP1IsRefused() throws {
        let data = try AppTestEnv.pdf("docmdp-p1")
        let a = DocumentAnalysis.analyze(data: data, pdfKitPages: try pdfKitPages(data))
        #expect(a.issue == .certifiedNoChanges)
    }

    @Test func geometryMismatchRefuses() throws {
        let data = try AppTestEnv.pdf("classic")
        let real = try pdfKitPages(data)
        #expect(real.count == 1)
        let g = real[0]
        #expect(DocumentAnalysis.analyze(data: data, pdfKitPages: real).issue == nil)
        #expect(DocumentAnalysis.analyze(data: data, pdfKitPages: real + real).issue == .pageMismatch)
        let shifted = PageGeometry(cropBox: g.cropBox.offsetBy(dx: 2, dy: 0), rotation: g.rotation)
        #expect(DocumentAnalysis.analyze(data: data, pdfKitPages: [shifted]).issue == .pageMismatch)
        let turned = PageGeometry(cropBox: g.cropBox, rotation: 90)
        #expect(DocumentAnalysis.analyze(data: data, pdfKitPages: [turned]).issue == .pageMismatch)
        let nudged = PageGeometry(cropBox: g.cropBox.offsetBy(dx: 0.4, dy: 0), rotation: g.rotation)
        #expect(DocumentAnalysis.analyze(data: data, pdfKitPages: [nudged]).issue == nil)
    }

    @Test func rotatedDocumentIsNotAMismatch() throws {
        let data = try AppTestEnv.pdf("rotated")
        let real = try pdfKitPages(data)
        let a = DocumentAnalysis.analyze(data: data, pdfKitPages: real)
        #expect(a.issue == nil)
        #expect(Set(a.pages.map(\.rotation)) == [0, 90, 270])
        #expect(real.map(\.rotation) == a.pages.map(\.rotation))
    }

    @Test func cropBoxDocumentIsNotAMismatch() throws {
        let data = try AppTestEnv.pdf("cropbox")
        #expect(DocumentAnalysis.analyze(data: data, pdfKitPages: try pdfKitPages(data)).issue == nil)
    }

    @Test func signaturesAndPDFA() throws {
        let signed = try AppTestEnv.pdf("already-signed")
        #expect(DocumentAnalysis.analyze(data: signed, pdfKitPages: try pdfKitPages(signed)).existingSignatures.count == 1)
        let pdfa = try AppTestEnv.pdf("pdfa1")
        let a = DocumentAnalysis.analyze(data: pdfa, pdfKitPages: try pdfKitPages(pdfa))
        #expect(a.isPDFA1)
        #expect(a.issue == nil)
    }
}
