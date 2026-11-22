import Foundation
import SwiftASN1
import X509

/// Human-readable facts about a certificate, for diagnostics (`eidsign tokens`).
public struct CertificateSummary: Sendable {
    public let subjectCommonName: String?
    public let issuerCommonName: String?
    public let notBefore: Date
    public let notAfter: Date
    public let keyUsage: [String]
    /// nil when the key type is not RSA / P-256 / P-384.
    public let keyAlgorithm: KeyAlgorithm?
    public let isCA: Bool
    /// The subject's serialNumber attribute (2.5.4.5), as is; on the eID card this is the IDNP.
    public let subjectSerialNumber: String?
    /// The certificate's serial number: upper-case hex without leading zero bytes.
    public let serialNumberHex: String

    public init?(der: Data) {
        guard let certificate = try? Certificate(derEncoded: [UInt8](der)) else { return nil }
        subjectCommonName = CertificateInfo.commonName(certificate.subject)
        issuerCommonName = CertificateInfo.commonName(certificate.issuer)
        notBefore = certificate.notValidBefore
        notAfter = certificate.notValidAfter
        keyUsage = CertificateInfo.keyUsageNames(certificate)
        keyAlgorithm = try? CertificateInfo.keyAlgorithm(certificate)
        isCA = CertificateInfo.isCA(certificate)
        subjectSerialNumber = CertificateInfo.subjectSerialNumber(certificate.subject)
        serialNumberHex = CertificateInfo.serialNumberHex(certificate)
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

    private static let subjectSerialNumberOID: ASN1ObjectIdentifier = [2, 5, 4, 5]

    static func subjectSerialNumber(_ name: DistinguishedName) -> String? {
        for rdn in name {
            for attribute in rdn where attribute.type == subjectSerialNumberOID {
                return String(attribute.value)
            }
        }
        return nil
    }

    static func serialNumberHex(_ certificate: Certificate) -> String {
        let significant = certificate.serialNumber.bytes.drop(while: { $0 == 0 })
        guard !significant.isEmpty else { return "00" }
        return significant.map { String(format: "%02X", $0) }.joined()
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

/// Raw structural facts about a certificate, read from the original DER (not re-encoded), for chain building
/// and revocation lookups. Parsing throws on malformed input; nothing here traps.
struct CertificateFacts {
    let der: Data
    let certificate: Certificate
    /// DER of the subject / issuer `Name`, byte for byte as encoded in the certificate.
    let subjectDER: Data
    let issuerDER: Data
    /// Content octets of the serial number INTEGER (as encoded, including a leading zero if present).
    let serialBytes: Data
    /// Contents of the subjectPublicKey BIT STRING without the unused-bits octet (OCSP issuerKeyHash input).
    let publicKeyBits: Data
    let caIssuerURLs: [URL]
    let ocspURLs: [URL]
    let crlURLs: [URL]

    private static let crlDistributionPoints: ASN1ObjectIdentifier = [2, 5, 29, 31]

    init(der: Data) throws {
        let bytes = [UInt8](der)
        let certificate = try Certificate(derEncoded: bytes)
        let root = try DER.parse(bytes)
        guard case .constructed(let top) = root.content, let tbs = Array(top).first,
              case .constructed(let tbsNodes) = tbs.content else { throw CertificateFactsError.malformed }
        var fields = Array(tbsNodes)
        if fields.first?.identifier == ASN1Identifier(tagWithNumber: 0, tagClass: .contextSpecific) { fields.removeFirst() }
        // serial, signature, issuer, validity, subject, subjectPublicKeyInfo
        guard fields.count >= 6, case .primitive(let serial) = fields[0].content,
              case .constructed(let spkiNodes) = fields[5].content else { throw CertificateFactsError.malformed }
        let spki = Array(spkiNodes)
        guard spki.count == 2, case .primitive(let bits) = spki[1].content, spki[1].identifier == .bitString,
              bits.count >= 1 else { throw CertificateFactsError.malformed }

        self.der = der
        self.certificate = certificate
        self.issuerDER = Data(fields[2].encodedBytes)
        self.subjectDER = Data(fields[4].encodedBytes)
        self.serialBytes = Data(serial)
        self.publicKeyBits = Data(bits.dropFirst())

        var caIssuers: [URL] = [], ocsp: [URL] = []
        if let aia = (try? certificate.extensions.authorityInformationAccess) ?? nil {
            for description in aia {
                guard case .uniformResourceIdentifier(let text) = description.location,
                      let url = Self.webURL(text) else { continue }
                if description.method == .issuingCA { caIssuers.append(url) }
                if description.method == .ocspServer { ocsp.append(url) }
            }
        }
        self.caIssuerURLs = caIssuers
        self.ocspURLs = ocsp
        self.crlURLs = Self.crlURLs(certificate)
    }

    /// Only http(s) URLs are ever fetched (ldap and others are skipped).
    private static func webURL(_ text: String) -> URL? {
        guard let url = URL(string: text.trimmingCharacters(in: .whitespaces)),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https", url.host != nil else { return nil }
        return url
    }

    /// CRLDistributionPoints ::= SEQUENCE OF DistributionPoint { [0] DistributionPointName { [0] fullName GeneralNames } ... }
    private static func crlURLs(_ certificate: Certificate) -> [URL] {
        guard let ext = certificate.extensions[oid: crlDistributionPoints],
              let root = try? DER.parse(Array(ext.value)), case .constructed(let points) = root.content else { return [] }
        let context0 = ASN1Identifier(tagWithNumber: 0, tagClass: .contextSpecific)
        let uriTag = ASN1Identifier(tagWithNumber: 6, tagClass: .contextSpecific)
        var urls: [URL] = []
        for point in points {
            guard case .constructed(let parts) = point.content,
                  let name = parts.first(where: { $0.identifier == context0 }), case .constructed(let choices) = name.content,
                  let full = choices.first(where: { $0.identifier == context0 }), case .constructed(let generalNames) = full.content
            else { continue }
            for general in generalNames where general.identifier == uriTag {
                guard case .primitive(let text) = general.content,
                      let url = webURL(String(decoding: text, as: UTF8.self)) else { continue }
                urls.append(url)
            }
        }
        return urls
    }

    /// issuer == subject and the certificate verifies under its own key; when the signature cannot be verified
    /// (unsupported algorithm), AKI/SKI consistency decides.
    var isSelfSigned: Bool {
        guard issuerDER == subjectDER else { return false }
        if certificate.publicKey.isValidSignature(certificate.signature, for: certificate) { return true }
        let aki = (try? certificate.extensions.authorityKeyIdentifier) ?? nil
        let ski = (try? certificate.extensions.subjectKeyIdentifier) ?? nil
        guard let akiID = aki?.keyIdentifier, let skiID = ski?.keyIdentifier else { return aki?.keyIdentifier == nil }
        return akiID == skiID
    }

    /// True when `issuer`'s key verifies this certificate's signature.
    func isSigned(by issuer: CertificateFacts) -> Bool {
        issuer.certificate.publicKey.isValidSignature(certificate.signature, for: certificate)
    }
}

enum CertificateFactsError: Error { case malformed }
