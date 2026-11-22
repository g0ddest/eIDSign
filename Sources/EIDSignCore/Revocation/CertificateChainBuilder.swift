import Foundation
import SwiftASN1
import X509

/// Builds a certificate chain leaf-first up to a self-signed certificate: from `available` certificates first,
/// then via AIA caIssuers. Never throws; returns whatever could be built.
public struct CertificateChainBuilder: Sendable {
    /// Maximum number of certificates in a chain (leaf included).
    static let maxChainLength = 5

    private let http: HTTPClient

    public init(http: HTTPClient) {
        self.http = http
    }

    public func buildChain(leafDER: Data, available: [Data]) async -> [Data] {
        var chain = [leafDER]
        guard var current = try? CertificateFacts(der: leafDER) else { return chain }
        let pool = available.compactMap { try? CertificateFacts(der: $0) }

        while chain.count < Self.maxChainLength, !current.isSelfSigned {
            var candidates = pool.filter { $0.subjectDER == current.issuerDER && !chain.contains($0.der) }
            if candidates.isEmpty {
                candidates = await fetchIssuers(of: current).filter { !chain.contains($0.der) }
            }
            guard let issuer = candidates.first(where: { current.isSigned(by: $0) }) ?? candidates.first else { break }
            chain.append(issuer.der)
            current = issuer
        }
        return chain
    }

    /// First AIA caIssuers URL that yields a certificate with the child's issuer name.
    private func fetchIssuers(of child: CertificateFacts) async -> [CertificateFacts] {
        for url in child.caIssuerURLs {
            guard let response = try? await http.send(HTTPRequest(url: url)), response.status == 200 else { continue }
            let matching = PKIContainer.certificates(in: response.body)
                .compactMap { try? CertificateFacts(der: $0) }
                .filter { $0.subjectDER == child.issuerDER }
            if !matching.isEmpty { return matching }
        }
        return []
    }
}

/// Content-based detection of the formats served for certificates and CRLs. The Content-Type header is never
/// trusted: real CAs serve plain DER CRLs as `application/x-pkcs7-crl`.
enum PKIContainer {
    /// Certificates from a DER certificate, PEM certificate(s) or a PKCS#7 (certs-only) body; anything that is
    /// not an X.509 certificate is skipped.
    static func certificates(in body: Data) -> [Data] {
        extract(from: body).certificates
    }

    /// CRLs from a DER CRL, PEM CRL(s) or a PKCS#7 body.
    static func crls(in body: Data) -> [Data] {
        extract(from: body).crls
    }

    private static func extract(from body: Data) -> (certificates: [Data], crls: [Data]) {
        var certificates: [Data] = [], crls: [Data] = []
        for block in pemBlocks(body) ?? [body] {
            if (try? Certificate(derEncoded: [UInt8](block))) != nil {
                certificates.append(block)
            } else if isCertificateList(block) {
                crls.append(block)
            } else {
                let inner = pkcs7(block)
                certificates += inner.certificates
                crls += inner.crls
            }
        }
        return (certificates, crls)
    }

    /// DER bodies of every PEM block, or nil when the input holds no PEM armor.
    private static func pemBlocks(_ body: Data) -> [Data]? {
        guard let text = String(data: body, encoding: .utf8), text.contains("-----BEGIN ") else { return nil }
        var blocks: [Data] = []
        var current: [Substring]?
        for line in text.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("-----BEGIN ") {
                current = []
            } else if trimmed.hasPrefix("-----END ") {
                if let lines = current, let der = Data(base64Encoded: lines.joined(), options: .ignoreUnknownCharacters) {
                    blocks.append(der)
                }
                current = nil
            } else if current != nil {
                current?.append(Substring(trimmed))
            }
        }
        return blocks
    }

    /// CertificateList ::= SEQUENCE { tbsCertList SEQUENCE, signatureAlgorithm SEQUENCE, signatureValue BIT STRING }
    static func isCertificateList(_ der: Data) -> Bool {
        guard let root = try? DER.parse([UInt8](der)), root.identifier == .sequence,
              case .constructed(let parts) = root.content else { return false }
        let nodes = Array(parts)
        guard nodes.count == 3, nodes[0].identifier == .sequence, nodes[1].identifier == .sequence,
              nodes[2].identifier == .bitString, case .constructed(let tbs) = nodes[0].content else { return false }
        // [version], signature AlgorithmIdentifier, issuer Name, thisUpdate, ...
        return Array(tbs).count >= 3
    }

    /// ContentInfo { signedData, [0] SignedData { version, digestAlgorithms, encapContentInfo, [0] certificates,
    /// [1] crls, signerInfos } }
    private static func pkcs7(_ der: Data) -> (certificates: [Data], crls: [Data]) {
        guard let root = try? DER.parse([UInt8](der)), case .constructed(let infoParts) = root.content else { return ([], []) }
        let info = Array(infoParts)
        let explicit0 = ASN1Identifier(tagWithNumber: 0, tagClass: .contextSpecific)
        guard info.count == 2, (try? ASN1ObjectIdentifier(derEncoded: info[0])) == OIDs.signedData,
              info[1].identifier == explicit0, case .constructed(let wrapped) = info[1].content,
              let signedData = Array(wrapped).first, case .constructed(let fieldNodes) = signedData.content else { return ([], []) }

        var certificates: [Data] = [], crls: [Data] = []
        for field in fieldNodes.dropFirst(3) {
            guard case .constructed(let items) = field.content else { continue }
            if field.identifier == explicit0 {
                for item in items {
                    let bytes = Data(item.encodedBytes)
                    if (try? Certificate(derEncoded: [UInt8](bytes))) != nil { certificates.append(bytes) }
                }
            } else if field.identifier == ASN1Identifier(tagWithNumber: 1, tagClass: .contextSpecific) {
                for item in items where isCertificateList(Data(item.encodedBytes)) { crls.append(Data(item.encodedBytes)) }
            }
        }
        return (certificates, crls)
    }
}
