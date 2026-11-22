import CryptoKit
import Foundation
import SwiftASN1
import Testing
import X509
@testable import EIDSignCore

// MARK: - Helpers

private let context0 = ASN1Identifier(tagWithNumber: 0, tagClass: .contextSpecific)

private func pem(_ label: String, _ der: Data) -> Data {
    let body = der.base64EncodedString(options: [.lineLength64Characters, .endLineWithLineFeed])
    return Data("-----BEGIN \(label)-----\n\(body)\n-----END \(label)-----\n".utf8)
}

private func chainOfFixtures() throws -> [Data] {
    [try TestEnv.der("signer-rsa"), try TestEnv.der("sub-ca"), try TestEnv.der("root-ca")]
}

/// Builds OCSPResponse DER by hand (the signature is a dummy: the client never verifies it).
enum OCSPFake {
    enum Status { case good, revoked, unknown }
    enum Hash { case sha1, sha256 }

    static func response(
        responseStatus: UInt8 = 0, certStatus: Status = .good, hash: Hash = .sha1,
        cert: Data, issuer: Data, serialOverride: [UInt8]? = nil
    ) throws -> Data {
        if responseStatus != 0 { return try envelope(responseStatus: responseStatus, basic: nil) }
        let certFacts = try CertificateFacts(der: cert), issuerFacts = try CertificateFacts(der: issuer)
        let oid: ASN1ObjectIdentifier = hash == .sha1 ? [1, 3, 14, 3, 2, 26] : OIDs.sha256
        func digest(_ data: Data) -> [UInt8] {
            hash == .sha1 ? Array(Insecure.SHA1.hash(data: data)) : Array(SHA256.hash(data: data))
        }
        var tbs = DER.Serializer()
        try tbs.appendConstructedNode(identifier: .sequence) { s in
            try s.appendConstructedNode(identifier: ASN1Identifier(tagWithNumber: 2, tagClass: .contextSpecific)) { s in
                try s.serialize(ASN1OctetString(contentBytes: [1, 2, 3]))
            }
            s.appendPrimitiveNode(identifier: .generalizedTime) { $0.append(contentsOf: Array("20260101000000Z".utf8)) }
            try s.appendConstructedNode(identifier: .sequence) { s in
                try s.appendConstructedNode(identifier: .sequence) { s in                   // SingleResponse
                    try s.appendConstructedNode(identifier: .sequence) { s in               // CertID
                        try s.appendConstructedNode(identifier: .sequence) { s in
                            try s.serialize(oid)
                            try s.serialize(ASN1Null())
                        }
                        try s.serialize(ASN1OctetString(contentBytes: ArraySlice(digest(issuerFacts.subjectDER))))
                        try s.serialize(ASN1OctetString(contentBytes: ArraySlice(digest(issuerFacts.publicKeyBits))))
                        s.appendPrimitiveNode(identifier: .integer) {
                            $0.append(contentsOf: serialOverride ?? Array(certFacts.serialBytes))
                        }
                    }
                    switch certStatus {
                    case .good: s.appendPrimitiveNode(identifier: context0) { _ in }
                    case .revoked:
                        s.appendConstructedNode(identifier: ASN1Identifier(tagWithNumber: 1, tagClass: .contextSpecific)) { s in
                            s.appendPrimitiveNode(identifier: .generalizedTime) { $0.append(contentsOf: Array("20260102000000Z".utf8)) }
                        }
                    case .unknown:
                        s.appendPrimitiveNode(identifier: ASN1Identifier(tagWithNumber: 2, tagClass: .contextSpecific)) { _ in }
                    }
                    s.appendPrimitiveNode(identifier: .generalizedTime) { $0.append(contentsOf: Array("20260101000000Z".utf8)) }
                }
            }
        }
        var basic = DER.Serializer()
        try basic.appendConstructedNode(identifier: .sequence) { s in
            try s.serializeRawNode(tbs.serializedBytes)
            try s.appendConstructedNode(identifier: .sequence) { s in try s.serialize(OIDs.sha256WithRSAEncryption) }
            try s.serialize(ASN1BitString(bytes: [0, 1, 2, 3]))
        }
        return try envelope(responseStatus: 0, basic: basic.serializedBytes)
    }

    private static func envelope(responseStatus: UInt8, basic: [UInt8]?) throws -> Data {
        var s = DER.Serializer()
        try s.appendConstructedNode(identifier: .sequence) { s in
            s.appendPrimitiveNode(identifier: .enumerated) { $0.append(responseStatus) }
            guard let basic else { return }
            try s.appendConstructedNode(identifier: context0) { s in
                try s.appendConstructedNode(identifier: .sequence) { s in
                    try s.serialize(ASN1ObjectIdentifier(elements: [1, 3, 6, 1, 5, 5, 7, 48, 1, 1]))
                    try s.serialize(ASN1OctetString(contentBytes: ArraySlice(basic)))
                }
            }
        }
        return Data(s.serializedBytes)
    }
}

/// A CertificateList with one revoked entry, issuer Name given as raw DER (the signature is a dummy).
private func crl(issuerNameDER: Data, revokedSerial: Data) throws -> Data {
    var s = DER.Serializer()
    try s.appendConstructedNode(identifier: .sequence) { s in
        try s.appendConstructedNode(identifier: .sequence) { s in                              // tbsCertList
            try s.appendConstructedNode(identifier: .sequence) { s in try s.serialize(OIDs.sha256WithRSAEncryption) }
            try s.serializeRawNode([UInt8](issuerNameDER))
            s.appendPrimitiveNode(identifier: .utcTime) { $0.append(contentsOf: Array("260101000000Z".utf8)) }
            s.appendConstructedNode(identifier: .sequence) { s in
                s.appendConstructedNode(identifier: .sequence) { s in
                    s.appendPrimitiveNode(identifier: .integer) { $0.append(contentsOf: revokedSerial) }
                    s.appendPrimitiveNode(identifier: .utcTime) { $0.append(contentsOf: Array("260102000000Z".utf8)) }
                }
            }
        }
        try s.appendConstructedNode(identifier: .sequence) { s in try s.serialize(OIDs.sha256WithRSAEncryption) }
        try s.serialize(ASN1BitString(bytes: [0, 1, 2, 3]))
    }
    return Data(s.serializedBytes)
}

extension DER.Serializer {
    fileprivate mutating func serializeRawNode(_ bytes: [UInt8]) throws {
        try self.serialize(ASN1Any(derEncoded: bytes))
    }
}

/// Serves a fixed body with an explicit Content-Type.
private struct TypedHTTPClient: HTTPClient {
    let body: Data
    let contentType: String
    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        HTTPResponse(status: 200, body: body, contentType: contentType)
    }
}

/// Synthetic EC certificates linked by AIA caIssuers URLs on host `pki.test`.
private enum Synthetic {
    struct Node { let der: Data; let url: URL }

    /// A cert named `name` signed by the key of `issuerName` (not a real chain unless the names line up).
    static func certificate(name: String, issuer issuerName: String, key: P256.Signing.PrivateKey,
                            issuerKey: P256.Signing.PrivateKey, aia: String?) throws -> Data {
        var extensions = Certificate.Extensions()
        if let aia {
            try extensions.append(Certificate.Extension(
                AuthorityInformationAccess([.init(method: .issuingCA, location: .uniformResourceIdentifier(aia))]), critical: false))
        }
        let certificate = try Certificate(
            version: .v3, serialNumber: Certificate.SerialNumber(),
            publicKey: Certificate.PrivateKey(key).publicKey,
            notValidBefore: Date(timeIntervalSince1970: 1_700_000_000), notValidAfter: Date(timeIntervalSince1970: 2_000_000_000),
            issuer: try DistinguishedName { CommonName(issuerName) }, subject: try DistinguishedName { CommonName(name) },
            signatureAlgorithm: .ecdsaWithSHA256, extensions: extensions,
            issuerPrivateKey: Certificate.PrivateKey(issuerKey))
        var serializer = DER.Serializer()
        try serializer.serialize(certificate)
        return Data(serializer.serializedBytes)
    }
}

// MARK: - Chain building

struct RevocationTests {
    @Test func buildsChainViaAIA() async throws {
        let chain = await CertificateChainBuilder(http: try FakeHTTPClient.pki())
            .buildChain(leafDER: try TestEnv.der("signer-rsa"), available: [])
        #expect(chain == (try chainOfFixtures()))
    }

    @Test func usesAvailableBeforeNetwork() async throws {
        let http = try FakeHTTPClient.pki()
        let chain = await CertificateChainBuilder(http: http)
            .buildChain(leafDER: try TestEnv.der("signer-rsa"), available: [try TestEnv.der("sub-ca")])
        #expect(chain == (try chainOfFixtures()))
        let paths = http.requests.map(\.url.path)
        #expect(!paths.contains("/sub-ca.der"))
        #expect(paths.contains("/root-ca.der"))
    }

    @Test func availableWinsOverUnrelatedCertificates() async throws {
        let http = FakeHTTPClient()
        let chain = await CertificateChainBuilder(http: http).buildChain(
            leafDER: try TestEnv.der("signer-rsa"),
            available: [try TestEnv.der("tsa"), try TestEnv.der("root-ca"), try TestEnv.der("sub-ca")])
        #expect(chain == (try chainOfFixtures()))
        #expect(http.requests.isEmpty)
    }

    @Test func acceptsPKCS7CertsOnly() async throws {
        let http = try FakeHTTPClient.pki()
        http.setRoute("http://127.0.0.1:18081/sub-ca.der", (200, try Data(contentsOf: TestEnv.fixtures.appendingPathComponent("pki/sub-ca.p7c"))))
        let chain = await CertificateChainBuilder(http: http).buildChain(leafDER: try TestEnv.der("signer-rsa"), available: [])
        #expect(chain == (try chainOfFixtures()))
    }

    @Test func acceptsPEMCertificateFromAIA() async throws {
        let http = try FakeHTTPClient.pki()
        http.setRoute("http://127.0.0.1:18081/sub-ca.der", (200, pem("CERTIFICATE", try TestEnv.der("sub-ca"))))
        let chain = await CertificateChainBuilder(http: http).buildChain(leafDER: try TestEnv.der("signer-rsa"), available: [])
        #expect(chain == (try chainOfFixtures()))
    }

    @Test func networkFailureReturnsWhatWasBuilt() async throws {
        let chain = await CertificateChainBuilder(http: FakeHTTPClient(failures: ["127.0.0.1:18081": 10]))
            .buildChain(leafDER: try TestEnv.der("signer-rsa"), available: [])
        #expect(chain == [try TestEnv.der("signer-rsa")])
    }

    @Test func garbageLeafYieldsLeafOnly() async {
        let garbage = Data([0x30, 0x03, 0x01, 0x02])
        let chain = await CertificateChainBuilder(http: FakeHTTPClient()).buildChain(leafDER: garbage, available: [garbage])
        #expect(chain == [garbage])
    }

    @Test func detectsLoopInAIA() async throws {
        let keyA = P256.Signing.PrivateKey(), keyB = P256.Signing.PrivateKey()
        // A is issued by B, B is issued by A; their AIA URLs point at each other.
        let a = try Synthetic.certificate(name: "A", issuer: "B", key: keyA, issuerKey: keyB, aia: "http://pki.test/b.der")
        let b = try Synthetic.certificate(name: "B", issuer: "A", key: keyB, issuerKey: keyA, aia: "http://pki.test/a.der")
        let http = FakeHTTPClient(["http://pki.test/a.der": (200, a), "http://pki.test/b.der": (200, b)])
        let chain = await CertificateChainBuilder(http: http).buildChain(leafDER: a, available: [])
        #expect(chain == [a, b])
        #expect(http.requests.count == 2)
    }

    @Test func capsChainDepthAtFive() async throws {
        let keys = (0..<9).map { _ in P256.Signing.PrivateKey() }
        var routes: [String: FakeHTTPClient.Route] = [:]
        var certificates: [Data] = []
        for index in 0..<8 {
            let der = try Synthetic.certificate(
                name: "C\(index)", issuer: "C\(index + 1)", key: keys[index], issuerKey: keys[index + 1],
                aia: "http://pki.test/c\(index + 1).der")
            certificates.append(der)
            routes["http://pki.test/c\(index).der"] = (200, der)
        }
        let chain = await CertificateChainBuilder(http: FakeHTTPClient(routes)).buildChain(leafDER: certificates[0], available: [])
        #expect(chain == Array(certificates.prefix(5)))
    }

    @Test func certificateFactsReadSignerFields() throws {
        let leaf = try CertificateFacts(der: try TestEnv.der("signer-rsa"))
        #expect(leaf.caIssuerURLs == [URL(string: "http://127.0.0.1:18081/sub-ca.der")!])
        #expect(leaf.ocspURLs == [URL(string: "http://127.0.0.1:18082")!])
        #expect(leaf.crlURLs == [URL(string: "http://127.0.0.1:18081/sub-ca.crl")!])
        #expect(!leaf.isSelfSigned)
        let root = try CertificateFacts(der: try TestEnv.der("root-ca"))
        #expect(root.isSelfSigned)
        let sub = try CertificateFacts(der: try TestEnv.der("sub-ca"))
        #expect(sub.issuerDER == root.subjectDER)
        #expect(leaf.isSigned(by: sub) && !leaf.isSigned(by: root))
    }

    // MARK: OCSP

    @Test func ocspGood() async throws {
        let http = try FakeHTTPClient.pki()
        let response = try await OCSPClient(http: http).fetch(certDER: try TestEnv.der("signer-rsa"), issuerDER: try TestEnv.der("sub-ca"))
        #expect(response == (try TestEnv.net("ocsp-signer-rsa.der")))
        let request = try #require(http.requests.first)
        #expect(request.method == "POST")
        #expect(request.url.absoluteString == "http://127.0.0.1:18082")
        #expect(request.contentType == "application/ocsp-request")
        #expect(request.body != nil)
    }

    @Test func ocspRequestMatchesOpenSSLRequestStructure() async throws {
        // openssl's own request (with a nonce) differs only by the nonce extension; compare the CertID bytes.
        let cert = try CertificateFacts(der: try TestEnv.der("signer-rsa")), issuer = try CertificateFacts(der: try TestEnv.der("sub-ca"))
        let ours = try OCSPClient.encodeRequest(cert: cert, issuer: issuer, hash: .sha1)
        let reference = try TestEnv.net("ocsp-request.der")
        func certID(_ der: Data) throws -> [UInt8] {
            // OCSPRequest > tbsRequest > requestList > Request > reqCert
            guard case .constructed(let top) = try DER.parse([UInt8](der)).content, let tbs = Array(top).first,
                  case .constructed(let tbsNodes) = tbs.content,
                  let list = tbsNodes.first(where: { $0.identifier == .sequence }),
                  case .constructed(let requests) = list.content, let request = Array(requests).first,
                  case .constructed(let parts) = request.content, let id = Array(parts).first else { return [] }
            return Array(id.encodedBytes)
        }
        let expected = try certID(reference)
        #expect(!expected.isEmpty)
        #expect(try certID(ours) == expected)
    }

    @Test func ocspNotSuccessful() async throws {
        let cert = try TestEnv.der("signer-rsa"), issuer = try TestEnv.der("sub-ca")
        let http = try FakeHTTPClient.pki()
        http.setRoute("127.0.0.1:18082", (200, try OCSPFake.response(responseStatus: 1, cert: cert, issuer: issuer)))
        await #expect(throws: RevocationError.responderStatus(1)) {
            try await OCSPClient(http: http).fetch(certDER: cert, issuerDER: issuer)
        }
    }

    @Test func ocspMatchesSHA256CertID() async throws {
        let cert = try TestEnv.der("signer-rsa"), issuer = try TestEnv.der("sub-ca")
        let crafted = try OCSPFake.response(hash: .sha256, cert: cert, issuer: issuer)
        let http = FakeHTTPClient(["127.0.0.1:18082": (200, crafted)])
        let response = try await OCSPClient(http: http).fetch(certDER: cert, issuerDER: issuer)
        #expect(response == crafted)
    }

    @Test func ocspRevoked() async throws {
        let cert = try TestEnv.der("signer-rsa"), issuer = try TestEnv.der("sub-ca")
        let http = FakeHTTPClient(["127.0.0.1:18082": (200, try OCSPFake.response(certStatus: .revoked, cert: cert, issuer: issuer))])
        await #expect(throws: RevocationError.certificateRevoked) {
            try await OCSPClient(http: http).fetch(certDER: cert, issuerDER: issuer)
        }
    }

    @Test func collectorReportsOCSPRevokedDistinctly() async throws {
        let chain = try chainOfFixtures()
        let revokedResponse = try OCSPFake.response(certStatus: .revoked, cert: chain[0], issuer: chain[1])
        let http = try FakeHTTPClient.pki()
        http.setRoute("127.0.0.1:18082", (200, revokedResponse))
        let r = await RevocationCollector(http: http).collect(chains: [chain])
        #expect(r.revoked == [chain[0]])
        #expect(r.ocsps == [revokedResponse])
        #expect(r.failures.isEmpty)
    }

    @Test func collectorReportsCRLRevoked() async throws {
        let chain = try chainOfFixtures()
        let leaf = try CertificateFacts(der: chain[0]), sub = try CertificateFacts(der: chain[1])
        let listing = try crl(issuerNameDER: sub.subjectDER, revokedSerial: leaf.serialBytes)
        let http = try FakeHTTPClient.pki()
        http.setRoute("http://127.0.0.1:18081/sub-ca.crl", (200, listing))
        let r = await RevocationCollector(http: http).collect(chains: [chain])
        #expect(r.revoked == [chain[0]])
        #expect(r.crls.contains(listing))
        #expect(r.failures.isEmpty)
    }

    @Test func crlFromAnotherIssuerDoesNotRevoke() async throws {
        let chain = try chainOfFixtures()
        let leaf = try CertificateFacts(der: chain[0]), root = try CertificateFacts(der: chain[2])
        let foreign = try crl(issuerNameDER: root.subjectDER, revokedSerial: leaf.serialBytes)
        let http = try FakeHTTPClient.pki()
        http.setRoute("http://127.0.0.1:18081/sub-ca.crl", (200, foreign))
        let r = await RevocationCollector(http: http).collect(chains: [chain])
        #expect(r.revoked.isEmpty)
        #expect(r.crls.contains(foreign))
    }

    @Test func ocspUnknownStatusIsUnknownStatus() async throws {
        let cert = try TestEnv.der("signer-rsa"), issuer = try TestEnv.der("sub-ca")
        let http = FakeHTTPClient(["127.0.0.1:18082": (200, try OCSPFake.response(certStatus: .unknown, cert: cert, issuer: issuer))])
        await #expect(throws: RevocationError.unknownStatus) {
            try await OCSPClient(http: http).fetch(certDER: cert, issuerDER: issuer)
        }
    }

    @Test func ocspResponseForAnotherSerialIsBadResponse() async throws {
        let cert = try TestEnv.der("signer-rsa"), issuer = try TestEnv.der("sub-ca")
        let other = try OCSPFake.response(cert: cert, issuer: issuer, serialOverride: [0x7F, 0x01])
        let http = FakeHTTPClient(["127.0.0.1:18082": (200, other)])
        await #expect(throws: RevocationError.badResponse) {
            try await OCSPClient(http: http).fetch(certDER: cert, issuerDER: issuer)
        }
    }

    @Test func ocspGarbageAndHTTPErrors() async throws {
        let cert = try TestEnv.der("signer-rsa"), issuer = try TestEnv.der("sub-ca")
        await #expect(throws: RevocationError.badResponse) {
            try await OCSPClient(http: FakeHTTPClient(["127.0.0.1:18082": (200, Data([1, 2, 3]))])).fetch(certDER: cert, issuerDER: issuer)
        }
        await #expect(throws: RevocationError.http(500)) {
            try await OCSPClient(http: FakeHTTPClient(["127.0.0.1:18082": (500, Data())])).fetch(certDER: cert, issuerDER: issuer)
        }
        await #expect {
            try await OCSPClient(http: FakeHTTPClient(failures: ["127.0.0.1:18082": 1])).fetch(certDER: cert, issuerDER: issuer)
        } throws: { error in
            if case RevocationError.network = error { return true } else { return false }
        }
    }

    @Test func ocspWithoutURL() async throws {
        // sub-ca has no OCSP URL.
        await #expect(throws: RevocationError.noURL) {
            try await OCSPClient(http: FakeHTTPClient()).fetch(certDER: try TestEnv.der("sub-ca"), issuerDER: try TestEnv.der("root-ca"))
        }
    }

    // MARK: CRL

    @Test func crlDER() async throws {
        let crls = try await CRLFetcher(http: try FakeHTTPClient.pki()).fetch(certDER: try TestEnv.der("signer-rsa"))
        #expect(crls == [try Data(contentsOf: TestEnv.fixtures.appendingPathComponent("pki/sub-ca.crl"))])
    }

    @Test func crlPEMConvertedToDER() async throws {
        let der = try Data(contentsOf: TestEnv.fixtures.appendingPathComponent("pki/sub-ca.crl"))
        let http = try FakeHTTPClient.pki()
        http.setRoute("http://127.0.0.1:18081/sub-ca.crl", (200, pem("X509 CRL", der)))
        let crls = try await CRLFetcher(http: http).fetch(certDER: try TestEnv.der("signer-rsa"))
        #expect(crls == [der])
    }

    @Test func crlInsidePKCS7() async throws {
        let der = try Data(contentsOf: TestEnv.fixtures.appendingPathComponent("pki/sub-ca.crl"))
        var serializer = DER.Serializer()
        try serializer.appendConstructedNode(identifier: .sequence) { s in                    // ContentInfo
            try s.serialize(OIDs.signedData)
            try s.appendConstructedNode(identifier: context0) { s in
                try s.appendConstructedNode(identifier: .sequence) { s in                      // SignedData
                    try s.serialize(1)
                    s.appendConstructedNode(identifier: .set) { _ in }
                    try s.appendConstructedNode(identifier: .sequence) { s in try s.serialize(OIDs.data) }
                    try s.appendConstructedNode(identifier: ASN1Identifier(tagWithNumber: 1, tagClass: .contextSpecific)) { s in
                        try s.serializeRawNode([UInt8](der))
                    }
                    s.appendConstructedNode(identifier: .set) { _ in }
                }
            }
        }
        let http = try FakeHTTPClient.pki()
        http.setRoute("http://127.0.0.1:18081/sub-ca.crl", (200, Data(serializer.serializedBytes)))
        let crls = try await CRLFetcher(http: http).fetch(certDER: try TestEnv.der("signer-rsa"))
        #expect(crls == [der])
    }

    @Test func crlWithPKCS7ContentTypeButPlainDERBody() async throws {
        let der = try Data(contentsOf: TestEnv.fixtures.appendingPathComponent("pki/sub-ca.crl"))
        let client = TypedHTTPClient(body: der, contentType: "application/x-pkcs7-crl")
        let crls = try await CRLFetcher(http: client).fetch(certDER: try TestEnv.der("signer-rsa"))
        #expect(crls == [der])
    }

    @Test func crlGarbageIsBadResponse() async throws {
        let http = try FakeHTTPClient.pki()
        http.setRoute("http://127.0.0.1:18081/sub-ca.crl", (200, Data("<html>nope</html>".utf8)))
        await #expect(throws: RevocationError.badResponse) {
            try await CRLFetcher(http: http).fetch(certDER: try TestEnv.der("signer-rsa"))
        }
    }

    @Test func crlWithoutDistributionPoint() async throws {
        await #expect(throws: RevocationError.noURL) {
            try await CRLFetcher(http: FakeHTTPClient()).fetch(certDER: try TestEnv.der("root-ca"))
        }
    }

    // MARK: Collector

    @Test func collectorCoversChain() async throws {
        let r = await RevocationCollector(http: try FakeHTTPClient.pki()).collect(chains: [try chainOfFixtures()])
        #expect(r.ocsps.count == 1)
        #expect(r.crls.count == 2)
        #expect(r.failures.isEmpty)
        #expect(r.certificates.count == 3)
        #expect(r.revoked.isEmpty)
    }

    @Test func collectorOCSPOnly() async throws {
        let r = await RevocationCollector(http: try FakeHTTPClient.pki()).collect(chains: [try chainOfFixtures()], sources: .ocsp)
        #expect(r.ocsps.count == 1); #expect(r.crls.isEmpty)
        #expect(r.failures.count == 1)   // sub-ca only has a CRL distribution point
        #expect(r.failures.first?.hasSuffix("crl disabled") == true)
    }

    @Test func collectorCRLOnly() async throws {
        let http = try FakeHTTPClient.pki()
        let r = await RevocationCollector(http: http).collect(chains: [try chainOfFixtures()], sources: .crl)
        #expect(r.ocsps.isEmpty); #expect(r.crls.count == 2); #expect(r.failures.isEmpty, "\(r.failures)")
        #expect(!http.requests.contains { $0.url.port == 18082 })
    }

    @Test func collectorDeduplicatesAcrossChains() async throws {
        let chain = try chainOfFixtures()
        let tsa = [try TestEnv.der("tsa"), try TestEnv.der("root-ca")]
        let r = await RevocationCollector(http: try FakeHTTPClient.pki()).collect(chains: [chain, chain, tsa])
        #expect(r.certificates.count == 4)   // signer-rsa, sub-ca, root-ca, tsa
        #expect(r.crls.count == 2)
        #expect(r.ocsps.count == 1)
    }

    @Test func collectorFindsIssuerRegardlessOfChainOrder() async throws {
        let (signer, sub, root) = (try TestEnv.der("signer-rsa"), try TestEnv.der("sub-ca"), try TestEnv.der("root-ca"))
        for chain in [[signer, root, sub], [sub, root, signer], [root, sub, signer]] {
            let r = await RevocationCollector(http: try FakeHTTPClient.pki()).collect(chains: [chain])
            #expect(r.failures.isEmpty, "\(r.failures)")
            #expect(r.ocsps.count == 1)
            #expect(r.crls.count == 2)
            #expect(r.certificates.count == 3)
        }
    }

    @Test func collectorFindsIssuerInAnotherChain() async throws {
        let (signer, sub, root) = (try TestEnv.der("signer-rsa"), try TestEnv.der("sub-ca"), try TestEnv.der("root-ca"))
        let r = await RevocationCollector(http: try FakeHTTPClient.pki()).collect(chains: [[signer], [sub, root]])
        #expect(r.failures.isEmpty, "\(r.failures)")
        #expect(r.ocsps.count == 1)
    }

    @Test func collectorRecordsMissingIssuerAndStillFetchesCRLs() async throws {
        let http = try FakeHTTPClient.pki()
        let r = await RevocationCollector(http: http).collect(chains: [[try TestEnv.der("signer-rsa")]])
        #expect(r.failures == ["ocsp http://127.0.0.1:18082: issuer not found"])
        #expect(r.ocsps.isEmpty)
        #expect(r.crls.count == 1)
        #expect(!http.requests.contains { $0.method == "POST" })
    }

    @Test func collectorRecordsFailures() async throws {
        let http = try FakeHTTPClient.pki()
        http.setRoute("127.0.0.1:18082", (500, Data()))
        let r = await RevocationCollector(http: http).collect(chains: [try chainOfFixtures()])
        #expect(r.ocsps.isEmpty)
        #expect(r.failures == ["ocsp http://127.0.0.1:18082: http(500)"])
        #expect(r.crls.count == 2)
    }

    @Test func collectorSurvivesTransportFailureAndGarbage() async throws {
        let http = FakeHTTPClient(failures: ["127.0.0.1:18081": 100, "127.0.0.1:18082": 100])
        let garbage = Data([0xFF, 0x00])
        let r = await RevocationCollector(http: http).collect(chains: [try chainOfFixtures() + [garbage]])
        #expect(r.ocsps.isEmpty && r.crls.isEmpty)
        #expect(r.failures.count == 3)       // one OCSP + two CRLs
        #expect(r.certificates.count == 3)   // the non-certificate entry is skipped
    }

    @Test func uncoveredWhenOnlySourceDisabled() async throws {
        let subCA = try TestEnv.der("sub-ca")   // only has a CRL distribution point
        let http = try FakeHTTPClient.pki()
        let ocspOnly = await RevocationCollector(http: http).collect(chains: [try chainOfFixtures()], sources: .ocsp)
        #expect(ocspOnly.uncovered == [subCA])
        let all = await RevocationCollector(http: http).collect(chains: [try chainOfFixtures()], sources: .all)
        #expect(all.uncovered.isEmpty)
        let crlOnly = await RevocationCollector(http: http).collect(chains: [try chainOfFixtures()], sources: .crl)
        #expect(crlOnly.uncovered.isEmpty)
    }

    @Test func ocspFailureCoveredByCRL() async throws {
        let http = try FakeHTTPClient.pki()
        http.setRoute("127.0.0.1:18082", (500, Data()))
        let r = await RevocationCollector(http: http).collect(chains: [try chainOfFixtures()])
        #expect(r.failures == ["ocsp http://127.0.0.1:18082: http(500)"])
        #expect(r.uncovered.isEmpty)
    }

    @Test func failureOfTheOnlySourceIsUncovered() async throws {
        let http = FakeHTTPClient(failures: ["127.0.0.1:18081": 100, "127.0.0.1:18082": 100])
        let r = await RevocationCollector(http: http).collect(chains: [try chainOfFixtures()])
        #expect(r.uncovered == [try TestEnv.der("signer-rsa"), try TestEnv.der("sub-ca")])   // root is self-signed
    }

    @Test func certificateWithoutSourcesIsUncovered() async throws {
        let bare = try TestEnv.cert("no-sources")
        let r = await RevocationCollector(http: try FakeHTTPClient.pki()).collect(chains: [[bare, try TestEnv.der("sub-ca"), try TestEnv.der("root-ca")]])
        #expect(r.uncovered == [bare])
        #expect(r.failures.isEmpty, "\(r.failures)")
    }

    @Test(.enabled(if: TestEnv.integration)) func againstLocalServers() async throws {
        let http = URLSessionHTTPClient()
        for leaf in ["signer-rsa", "signer-ec"] {
            let chain = await CertificateChainBuilder(http: http).buildChain(leafDER: try TestEnv.der(leaf), available: [])
            #expect(chain == [try TestEnv.der(leaf), try TestEnv.der("sub-ca"), try TestEnv.der("root-ca")])
            let r = await RevocationCollector(http: http).collect(chains: [chain])
            #expect(r.ocsps.count == 1)
            #expect(r.crls.count == 2)
            #expect(r.failures.isEmpty, "\(r.failures)")
            #expect(r.certificates.count == 3)
        #expect(r.revoked.isEmpty)
        }
    }
}
