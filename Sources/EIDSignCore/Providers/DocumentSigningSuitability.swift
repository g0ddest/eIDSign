import Foundation
import SwiftASN1
import X509

/// Decides whether a certificate is worth offering for signing documents: it hides code-signing,
/// TLS-server and Apple-issued (iCloud included) certificates but keeps organisation-internal and self-signed ones.
public enum DocumentSigningSuitability {
    /// anyExtendedKeyUsage, emailProtection, clientAuth, documentSigning, Microsoft and Adobe document signing.
    private static let documentFriendlyUsages: Set<ExtendedKeyUsage.Usage> = {
        let oids: [ASN1ObjectIdentifier] = [
            [2, 5, 29, 37, 0],
            [1, 3, 6, 1, 5, 5, 7, 3, 4],
            [1, 3, 6, 1, 5, 5, 7, 3, 2],
            [1, 3, 6, 1, 5, 5, 7, 3, 36],
            [1, 3, 6, 1, 4, 1, 311, 10, 3, 12],
            [1, 2, 840, 113583, 1, 1, 5],
        ]
        return Set(oids.map { ExtendedKeyUsage.Usage(oid: $0) })
    }()

    private static let organizationName: ASN1ObjectIdentifier = [2, 5, 4, 10]

    /// False for unreadable DER. CA:TRUE and the validity period do not affect the decision.
    public static func isSuitable(certificateDER: Data) -> Bool {
        guard let certificate = try? Certificate(derEncoded: [UInt8](certificateDER)) else { return false }

        if let usage = (try? certificate.extensions.keyUsage) ?? nil,
           !usage.digitalSignature, !usage.nonRepudiation {
            return false
        }
        if let eku = (try? certificate.extensions.extendedKeyUsage) ?? nil,
           !eku.contains(where: { documentFriendlyUsages.contains($0) }) {
            return false
        }
        return !isIssuedByApple(certificate.issuer)
    }

    private static func isIssuedByApple(_ issuer: DistinguishedName) -> Bool {
        for rdn in issuer {
            for attribute in rdn {
                let value = String(attribute.value) ?? ""
                if attribute.type == organizationName, value == "Apple Inc." { return true }
                // "Apple …" CAs, and the reverse-DNS issuers of iCloud / idms identities ("com.apple.idms.…").
                if attribute.type == ASN1ObjectIdentifier.RDNAttributeType.commonName,
                   value.hasPrefix("Apple ") || value.hasPrefix("com.apple.") { return true }
            }
        }
        return false
    }
}
