import CryptoKit
import Foundation
import SwiftASN1

public enum RevocationError: Error, Equatable {
    case noURL
    case http(Int)
    case network(String)
    case badResponse
    case certificateRevoked
}

/// OCSP client (RFC 6960): SHA-1 CertID, no nonce, no request signature. The responder's signature is not
/// verified here — the full response is kept as evidence for validators.
public struct OCSPClient: Sendable {
    private static let sha1: ASN1ObjectIdentifier = [1, 3, 14, 3, 2, 26]
    private static let ocspBasic: ASN1ObjectIdentifier = [1, 3, 6, 1, 5, 5, 7, 48, 1, 1]

    private let http: HTTPClient

    public init(http: HTTPClient) {
        self.http = http
    }

    /// The first OCSP URL of `certDER`; on failure the next one is tried and the last error is thrown.
    public func fetch(certDER: Data, issuerDER: Data) async throws -> Data {
        guard let facts = try? CertificateFacts(der: certDER) else { throw RevocationError.badResponse }
        guard !facts.ocspURLs.isEmpty else { throw RevocationError.noURL }
        var lastError: RevocationError = .noURL
        for url in facts.ocspURLs {
            do { return try await fetch(certDER: certDER, issuerDER: issuerDER, url: url) } catch let error as RevocationError {
                lastError = error
            }
        }
        throw lastError
    }

    func fetch(certDER: Data, issuerDER: Data, url: URL) async throws -> Data {
        let result = try await query(certDER: certDER, issuerDER: issuerDER, url: url)
        if result.isRevoked { throw RevocationError.certificateRevoked }
        return result.response
    }

    /// The full OCSPResponse and whether it reports our certificate as revoked (kept as evidence either way).
    func query(certDER: Data, issuerDER: Data, url: URL) async throws -> (response: Data, isRevoked: Bool) {
        guard let cert = try? CertificateFacts(der: certDER), let issuer = try? CertificateFacts(der: issuerDER),
              let body = try? Self.encodeRequest(cert: cert, issuer: issuer) else { throw RevocationError.badResponse }
        let response: HTTPResponse
        do {
            response = try await http.send(HTTPRequest(url: url, method: "POST", body: body, contentType: "application/ocsp-request"))
        } catch {
            throw RevocationError.network(error.localizedDescription)
        }
        guard response.status == 200 else { throw RevocationError.http(response.status) }
        return (response.body, try Self.isRevoked(response.body, cert: cert, issuer: issuer))
    }
}

// MARK: - Request

extension OCSPClient {
    private static func digest(_ oid: ASN1ObjectIdentifier, _ data: Data) -> [UInt8]? {
        switch oid {
        case sha1: return Array(Insecure.SHA1.hash(data: data))
        case OIDs.sha256: return Array(SHA256.hash(data: data))
        default: return nil
        }
    }

    /// OCSPRequest ::= SEQUENCE { tbsRequest SEQUENCE { requestList SEQUENCE OF Request { reqCert CertID } } }
    static func encodeRequest(cert: CertificateFacts, issuer: CertificateFacts) throws -> Data {
        var serializer = DER.Serializer()
        try serializer.appendConstructedNode(identifier: .sequence) { s in
            try s.appendConstructedNode(identifier: .sequence) { s in
                try s.appendConstructedNode(identifier: .sequence) { s in
                    try s.appendConstructedNode(identifier: .sequence) { s in
                        try s.appendConstructedNode(identifier: .sequence) { s in            // CertID
                            try s.appendConstructedNode(identifier: .sequence) { s in
                                try s.serialize(sha1)
                                try s.serialize(ASN1Null())
                            }
                            try s.serialize(ASN1OctetString(contentBytes: ArraySlice(digest(sha1, issuer.subjectDER) ?? [])))
                            try s.serialize(ASN1OctetString(contentBytes: ArraySlice(digest(sha1, issuer.publicKeyBits) ?? [])))
                            s.appendPrimitiveNode(identifier: .integer) { $0.append(contentsOf: cert.serialBytes) }
                        }
                    }
                }
            }
        }
        return Data(serializer.serializedBytes)
    }
}

// MARK: - Response

extension OCSPClient {
    private static let context0 = ASN1Identifier(tagWithNumber: 0, tagClass: .contextSpecific)

    private static func children(_ node: ASN1Node) -> [ASN1Node]? {
        guard case .constructed(let nodes) = node.content else { return nil }
        return Array(nodes)
    }

    /// Strips leading zero octets so INTEGER encodings compare by value.
    private static func magnitude(_ bytes: some Collection<UInt8>) -> [UInt8] {
        Array(bytes.drop(while: { $0 == 0 }))
    }

    /// false for a successful OCSPResponse saying `good` for our certificate, true for `revoked`; anything else throws.
    static func isRevoked(_ body: Data, cert: CertificateFacts, issuer: CertificateFacts) throws -> Bool {
        guard let singles = try? singleResponses(body) else { throw RevocationError.badResponse }
        for single in singles {
            guard let parts = children(single), parts.count >= 2, let certID = children(parts[0]), certID.count == 4,
                  let algorithmParts = children(certID[0]), let algorithmNode = algorithmParts.first,
                  let algorithm = try? ASN1ObjectIdentifier(derEncoded: algorithmNode),
                  case .primitive(let nameHash) = certID[1].content, case .primitive(let keyHash) = certID[2].content,
                  case .primitive(let serial) = certID[3].content,
                  let expectedName = digest(algorithm, issuer.subjectDER), let expectedKey = digest(algorithm, issuer.publicKeyBits),
                  Array(nameHash) == expectedName, Array(keyHash) == expectedKey,
                  magnitude(serial) == magnitude(cert.serialBytes) else { continue }
            switch parts[1].identifier {
            case context0: return false                                                  // good
            case ASN1Identifier(tagWithNumber: 1, tagClass: .contextSpecific): return true
            default: throw RevocationError.badResponse                                   // unknown
            }
        }
        throw RevocationError.badResponse
    }

    /// OCSPResponse ::= SEQUENCE { responseStatus ENUMERATED, [0] responseBytes { responseType OID, response OCTET STRING } }
    /// BasicOCSPResponse ::= SEQUENCE { tbsResponseData { [0] version?, responderID, producedAt, responses SEQUENCE OF SingleResponse, ... }, ... }
    private static func singleResponses(_ body: Data) throws -> [ASN1Node] {
        let bad = RevocationError.badResponse
        let root = try DER.parse([UInt8](body))
        guard let top = children(root), top.count == 2, top[0].identifier == .enumerated,
              case .primitive(let statusBytes) = top[0].content, Array(statusBytes) == [0],
              top[1].identifier == context0, let wrapper = children(top[1]), let responseBytes = wrapper.first,
              let typeAndValue = children(responseBytes), typeAndValue.count == 2,
              try ASN1ObjectIdentifier(derEncoded: typeAndValue[0]) == ocspBasic else { throw bad }
        let basicBytes = try ASN1OctetString(derEncoded: typeAndValue[1]).bytes
        guard let basic = children(try DER.parse(Array(basicBytes))), let tbs = basic.first,
              var fields = children(tbs) else { throw bad }
        if fields.first?.identifier == context0 { fields.removeFirst() }                 // version
        // responderID, producedAt, responses
        guard fields.count >= 3, fields[2].identifier == .sequence, let singles = children(fields[2]) else { throw bad }
        return singles
    }
}
