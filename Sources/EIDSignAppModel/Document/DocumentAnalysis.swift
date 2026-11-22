import CoreGraphics
import Foundation
import EIDSignCore
import PDFKit

public enum DocumentIssue: Sendable, Equatable {
    case notPDF, encrypted, protectedFromChanges, damaged, certifiedNoChanges, pageMismatch
}

public struct DocumentAnalysis: Sendable {
    public let model: PDFDocumentModel?
    public let issue: DocumentIssue?
    public let pages: [PageGeometry]
    public let existingSignatures: [ExistingSignature]
    public let isPDFA1: Bool

    /// Maximum difference of a CropBox edge between the core and PDFKit, in pt.
    private static let cropBoxTolerance: CGFloat = 0.5

    /// pdfKitPages: page geometry as PDFKit sees it (nil: PDFKit did not open the file as an unlocked document).
    /// Checks, in order: core error (`.notAPDF` → `.notPDF`; `.encrypted` → `.protectedFromChanges` when PDFKit
    /// opened the file without a password, else `.encrypted`; anything else → `.damaged`), PDFKit failure
    /// (`.damaged`), DocMDP P=1 (`.certifiedNoChanges`), page count, CropBox (±0.5 pt) or rotation differing
    /// from PDFKit (`.pageMismatch`).
    public static func analyze(data: Data, pdfKitPages: [PageGeometry]?) -> DocumentAnalysis {
        let model: PDFDocumentModel
        do {
            model = try PDFDocumentModel(data: data)
        } catch let error as PDFError {
            switch error {
            case .notAPDF: return refused(.notPDF)
            case .encrypted: return refused(pdfKitPages != nil ? .protectedFromChanges : .encrypted)
            default: return refused(.damaged)
            }
        } catch {
            return refused(.damaged)
        }

        let pages = model.pages.map(PageGeometry.init)
        let issue: DocumentIssue?
        if model.docMDPPermission == 1 {
            issue = .certifiedNoChanges
        } else if let pdfKitPages {
            issue = matches(pages, pdfKitPages) ? nil : .pageMismatch
        } else {
            issue = .damaged
        }
        return DocumentAnalysis(model: model, issue: issue, pages: pages,
                                existingSignatures: model.existingSignatures(), isPDFA1: model.isPDFA1)
    }

    private static func refused(_ issue: DocumentIssue) -> DocumentAnalysis {
        DocumentAnalysis(model: nil, issue: issue, pages: [], existingSignatures: [], isPDFA1: false)
    }

    private static func matches(_ core: [PageGeometry], _ pdfKit: [PageGeometry]) -> Bool {
        guard core.count == pdfKit.count else { return false }
        return zip(core, pdfKit).allSatisfy { a, b in
            a.rotation == b.rotation
                && abs(a.cropBox.minX - b.cropBox.minX) <= cropBoxTolerance
                && abs(a.cropBox.minY - b.cropBox.minY) <= cropBoxTolerance
                && abs(a.cropBox.width - b.cropBox.width) <= cropBoxTolerance
                && abs(a.cropBox.height - b.cropBox.height) <= cropBoxTolerance
        }
    }
}

extension PageGeometry {
    public init(pdfKitPage page: PDFPage) {
        self.init(cropBox: page.bounds(for: .cropBox), rotation: page.rotation)
    }
}
