import CoreGraphics
import Foundation
import SwiftASN1
import X509

/// A signature already present in a document, as listed in the inspector. Nothing here is validated.
public struct ExistingSignature: Sendable, Equatable {
    public let fieldName: String
    public let signerName: String?
    public let signingDate: Date?
    /// The page the widget is on (0-based); nil for an invisible signature or when it can't be told.
    public let pageIndex: Int?
    /// The widget's `/Rect`, normalized, in the default user space of `pageIndex` (not rotated, not cropped); nil
    /// exactly when `pageIndex` is.
    public let rect: CGRect?

    public init(fieldName: String, signerName: String?, signingDate: Date?, pageIndex: Int? = nil, rect: CGRect? = nil) {
        self.fieldName = fieldName
        self.signerName = signerName
        self.signingDate = signingDate
        self.pageIndex = pageIndex
        self.rect = rect
    }
}

extension PDFDocumentModel {
    /// Signature fields with a `/V` dictionary, in `signatureFieldNames` order. signerName: `/Name`, else the CN of the
    /// signer's certificate in the CMS under `/Contents` (the one named by SignerInfo.sid, else the first non-CA).
    /// signingDate: `/M`, else nil. pageIndex and rect: the widget's `/Rect` when it has an area, on the page its `/P`
    /// names, else on the page whose `/Annots` lists it; both nil otherwise. Never throws: anything unreadable gives nil.
    public func existingSignatures() -> [ExistingSignature] {
        let reader = Reader(file: file)
        var result: [ExistingSignature] = []
        for (index, name) in signatureFieldNames.enumerated() {
            guard let value = signatureValues[index] else { continue }
            let placed = signatureWidgets[index].flatMap { placement(of: $0, reader) }
            result.append(ExistingSignature(
                fieldName: name,
                signerName: Self.text(value["Name"], reader) ?? Self.signerCommonName(value["Contents"], reader),
                signingDate: Self.text(value["M"], reader).flatMap(PDFDate.parse),
                pageIndex: placed?.page, rect: placed?.rect))
        }
        return result
    }

    /// Page and `/Rect` of a widget; nil for a zero-area `/Rect` (an invisible signature) or an unknown page.
    private func placement(of widget: (ref: ObjRef?, widget: PDFDict), _ reader: Reader) -> (page: Int, rect: CGRect)? {
        guard let rect = reader.rect(widget.widget["Rect"]) else { return nil }
        if let pageRef = widget.widget["P"]?.refValue, let page = pages.firstIndex(where: { $0.ref == pageRef }) {
            return (page, rect)
        }
        guard let ref = widget.ref else { return nil }
        let page = pages.firstIndex { page in
            let annots = reader.array(reader.dict(.ref(page.ref))?["Annots"]) ?? []
            return annots.contains { $0.refValue == ref }
        }
        return page.map { ($0, rect) }
    }

    private static func text(_ object: PDFObject?, _ reader: Reader) -> String? {
        guard let bytes = reader.resolve(object).stringBytes else { return nil }
        let decoded = PDFTextString.decode(bytes)
        return decoded.isEmpty ? nil : decoded
    }

    private static func signerCommonName(_ contents: PDFObject?, _ reader: Reader) -> String? {
        guard let bytes = reader.resolve(contents).stringBytes, let cms = CMSSignedData.leadingDER(bytes) else { return nil }
        let certificates = CMSSignedData.certificates(in: cms).compactMap { try? CertificateFacts(der: $0) }
        let signer: CertificateFacts?
        if let sid = CMSSignedData.signerIdentifier(in: cms) {
            signer = certificates.first { $0.issuerDER == sid.issuer && $0.serialBytes == sid.serial }
        } else {
            signer = nil
        }
        let chosen = signer ?? certificates.first { !CertificateInfo.isCA($0.certificate) }
        return chosen.flatMap { CertificateInfo.commonName($0.certificate.subject) }
    }
}
