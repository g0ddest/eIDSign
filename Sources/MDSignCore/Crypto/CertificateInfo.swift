import Foundation
import SwiftASN1
import X509

/// Human-readable facts about a certificate, for diagnostics (`mdsign tokens`).
public struct CertificateSummary: Sendable {
    public let subjectCommonName: String?
    public let issuerCommonName: String?
    public let notAfter: Date
    public let keyUsage: [String]
    /// nil when the key type is not RSA / P-256 / P-384.
    public let keyAlgorithm: KeyAlgorithm?
    public let isCA: Bool

    public init?(der: Data) {
        guard let certificate = try? Certificate(derEncoded: [UInt8](der)) else { return nil }
        subjectCommonName = CertificateInfo.commonName(certificate.subject)
        issuerCommonName = CertificateInfo.commonName(certificate.issuer)
        notAfter = certificate.notValidAfter
        keyUsage = CertificateInfo.keyUsageNames(certificate)
        keyAlgorithm = try? CertificateInfo.keyAlgorithm(certificate)
        isCA = CertificateInfo.isCA(certificate)
    }
}

enum CertificateInfo {
    static func identityFields(der: Data) throws -> (
        cn: String, keyAlgorithm: KeyAlgorithm, nonRepudiation: Bool, isCA: Bool, notAfter: Date
    ) {
        let certificate = try Certificate(derEncoded: [UInt8](der))
        return (
            cn: commonName(certificate.subject) ?? "",
            keyAlgorithm: try keyAlgorithm(certificate),
            nonRepudiation: (try? certificate.extensions.keyUsage)??.nonRepudiation ?? false,
            isCA: isCA(certificate),
            notAfter: certificate.notValidAfter
        )
    }

    static func commonName(_ name: DistinguishedName) -> String? {
        for rdn in name {
            for attribute in rdn where attribute.type == ASN1ObjectIdentifier.RDNAttributeType.commonName {
                return String(attribute.value)
            }
        }
        return nil
    }

    static func isCA(_ certificate: Certificate) -> Bool {
        if case .isCertificateAuthority? = try? certificate.extensions.basicConstraints { return true }
        return false
    }

    static func keyUsageNames(_ certificate: Certificate) -> [String] {
        guard let usage = (try? certificate.extensions.keyUsage) ?? nil else { return [] }
        let all: [(String, Bool)] = [
            ("digitalSignature", usage.digitalSignature), ("nonRepudiation", usage.nonRepudiation),
            ("keyEncipherment", usage.keyEncipherment), ("dataEncipherment", usage.dataEncipherment),
            ("keyAgreement", usage.keyAgreement), ("keyCertSign", usage.keyCertSign),
            ("cRLSign", usage.cRLSign),
        ]
        return all.filter(\.1).map(\.0)
    }

    /// Classifies the SPKI key: RSA keys are a PKCS#1 SEQUENCE (0x30), EC keys an
    /// uncompressed X9.63 point (0x04) of 65 (P-256) or 97 (P-384) bytes.
    static func keyAlgorithm(_ certificate: Certificate) throws -> KeyAlgorithm {
        let key = Array(certificate.publicKey.subjectPublicKeyInfoBytes)
        switch (key.first, key.count) {
        case (0x04, 65): return .ecP256
        case (0x04, 97): return .ecP384
        case (0x30, _):
            let modulus = try DER.sequence(DER.parse(key), identifier: .sequence) { nodes -> ArraySlice<UInt8> in
                let n = try ArraySlice<UInt8>(derEncoded: &nodes)
                _ = try ArraySlice<UInt8>(derEncoded: &nodes)
                return n
            }
            let magnitude = modulus.drop(while: { $0 == 0 })
            guard let top = magnitude.first else { throw SigningProviderError.unsupportedKey }
            return .rsa(bits: (magnitude.count - 1) * 8 + (8 - top.leadingZeroBitCount))
        default:
            throw SigningProviderError.unsupportedKey
        }
    }
}
