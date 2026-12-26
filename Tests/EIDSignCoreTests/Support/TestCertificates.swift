import Crypto
import Foundation
import SwiftASN1
import X509

/// Builds small X.509 certificates for tests. The signature is made with `key` itself, so with
/// `issuerCN == nil` the certificate is genuinely self-signed; otherwise only the issuer name differs.
enum TestCertificates {
    static func make(
        cn: String,
        issuerCN: String? = nil,
        issuerOrganization: String? = nil,
        keyUsage: X509.KeyUsage? = nil,
        eku: [ASN1ObjectIdentifier]? = nil,
        isCA: Bool = false,
        key: P256.Signing.PrivateKey = .init()
    ) throws -> Data {
        let subject = try DistinguishedName { CommonName(cn) }
        let issuer = try DistinguishedName {
            if let issuerOrganization { OrganizationName(issuerOrganization) }
            CommonName(issuerCN ?? cn)
        }
        let extensions = try Certificate.Extensions {
            if isCA { Critical(BasicConstraints.isCertificateAuthority(maxPathLength: nil)) }
            if let keyUsage { Critical(keyUsage) }
            if let eku { try ExtendedKeyUsage(eku.map { ExtendedKeyUsage.Usage(oid: $0) }) }
        }
        let privateKey = Certificate.PrivateKey(key)
        let certificate = try Certificate(
            version: .v3,
            serialNumber: serialNumber(),
            publicKey: privateKey.publicKey,
            notValidBefore: Date(timeIntervalSinceNow: -3600),
            notValidAfter: Date(timeIntervalSinceNow: 86400 * 365),
            issuer: issuer,
            subject: subject,
            signatureAlgorithm: .ecdsaWithSHA256,
            extensions: extensions,
            issuerPrivateKey: privateKey
        )
        var serializer = DER.Serializer()
        try serializer.serialize(certificate)
        return Data(serializer.serializedBytes)
    }

    /// 20 random bytes with the high bit clear: `Certificate.SerialNumber()` may set it, which makes the DER INTEGER
    /// 21 octets long (over RFC 5280's limit), and NSS (pdfsig) then cannot find the signer certificate.
    private static func serialNumber() -> Certificate.SerialNumber {
        var bytes = (0..<20).map { _ in UInt8.random(in: 0...255) }
        bytes[0] = bytes[0] & 0x7F | 0x01
        return Certificate.SerialNumber(bytes: bytes)
    }
}
