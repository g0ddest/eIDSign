import Foundation
import SwiftASN1
import X509

/// A signature already present in a document, as listed in the inspector. Nothing here is validated.
public struct ExistingSignature: Sendable, Equatable {
    public let fieldName: String
    public let signerName: String?
    public let signingDate: Date?

    public init(fieldName: String, signerName: String?, signingDate: Date?) {
        self.fieldName = fieldName
        self.signerName = signerName
        self.signingDate = signingDate
    }
}

extension PDFDocumentModel {
    /// Signature fields with a `/V` dictionary, in `signatureFieldNames` order. signerName: `/Name`, else the CN of the
    /// signer's certificate in the CMS under `/Contents` (the one named by SignerInfo.sid, else the first non-CA).
    /// signingDate: `/M`, else nil. Never throws: anything unreadable gives nil.
    public func existingSignatures() -> [ExistingSignature] {
        let reader = Reader(file: file)
        var result: [ExistingSignature] = []
        for (name, value) in zip(signatureFieldNames, signatureValues) {
            guard let value else { continue }
            result.append(ExistingSignature(
                fieldName: name,
                signerName: Self.text(value["Name"], reader) ?? Self.signerCommonName(value["Contents"], reader),
                signingDate: Self.text(value["M"], reader).flatMap(PDFDate.parse)))
        }
        return result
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
