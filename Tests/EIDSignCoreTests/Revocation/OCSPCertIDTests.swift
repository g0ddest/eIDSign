import Foundation
import SwiftASN1
import Testing
@testable import EIDSignCore

/// R27: SHA-256 CertID first (STISC answers `unknown` to SHA-1 CertIDs), SHA-1 fallback.
struct OCSPCertIDTests {
    static let url = URL(string: "http://mdtrustca.ocsp.pki.md")!
    static let sha1OID: ASN1ObjectIdentifier = [1, 3, 14, 3, 2, 26]

    private static func hex(_ data: Data) -> String { data.map { String(format: "%02X", $0) }.joined() }

    private struct Material {
        let cert = (try? TestEnv.net("stisc/mdqsign.crt")) ?? Data()
        let issuer = (try? TestEnv.net("stisc/mdtrustca.cer")) ?? Data()
        let unknown = (try? TestEnv.net("stisc/ocsp-mdqsign-sha1-unknown.der")) ?? Data()
        let good = (try? TestEnv.net("stisc/ocsp-mdqsign-sha256-good.der")) ?? Data()
    }

    private func facts() throws -> (CertificateFacts, CertificateFacts) {
        let m = Material()
        return (try CertificateFacts(der: m.cert), try CertificateFacts(der: m.issuer))
    }

    @Test func encodeRequestUsesSHA256CertID() throws {
        let (cert, issuer) = try facts()
        let id = try #require(OCSPRequestCertID(request: try OCSPClient.encodeRequest(cert: cert, issuer: issuer)))
        #expect(id.hashOID == OIDs.sha256)
        #expect(id.hasNullParameters)
        #expect(Self.hex(id.nameHash) == "6C6D7E3421F7B1AC04379EE150B0B670F7832B80D84B3E999723D2F7542012D0")
        #expect(Self.hex(id.keyHash) == "AE2EC35737D73500F7A83C48572BABFCD63E45940805D481741504B1C1280671")
        #expect(Self.hex(id.serial) == "40000000103001DB5ED3A4EDB02B")
    }

    @Test func encodeRequestSHA1Variant() throws {
        let (cert, issuer) = try facts()
        let id = try #require(OCSPRequestCertID(request: try OCSPClient.encodeRequest(cert: cert, issuer: issuer, hash: .sha1)))
        #expect(id.hashOID == Self.sha1OID)
        #expect(id.hasNullParameters)
        #expect(Self.hex(id.nameHash) == "FABBA66D3A161F4F2CCEE89A8BD7409D50688CCD")
        #expect(Self.hex(id.keyHash) == "6D3687BE0A5D773DE3F77195158D0368B8B06D78")
        #expect(Self.hex(id.serial) == "40000000103001DB5ED3A4EDB02B")
    }

    private func client(sha1: Data, sha256: Data) -> ScriptedOCSPClient {
        ScriptedOCSPClient { oid in
            HTTPResponse(status: 200, body: oid == OIDs.sha256 ? sha256 : sha1)
        }
    }

    @Test func stiscReplaySHA256AnswersGood() async throws {
        let m = Material()
        let http = client(sha1: m.unknown, sha256: m.good)
        let result = try await OCSPClient(http: http).query(certDER: m.cert, issuerDER: m.issuer, url: Self.url)
        #expect(!result.isRevoked)
        #expect(result.response == m.good)
        #expect(http.requests.count == 1)
    }

    @Test func fallsBackToSHA1WhenSHA256Unknown() async throws {
        let m = Material()
        let http = client(sha1: m.good, sha256: m.unknown)
        let result = try await OCSPClient(http: http).query(certDER: m.cert, issuerDER: m.issuer, url: Self.url)
        #expect(!result.isRevoked)
        #expect(result.response == m.good)
        #expect(http.requests.count == 2)
        let second = try #require(http.requests.last?.body.flatMap { OCSPRequestCertID(request: $0) })
        #expect(second.hashOID == Self.sha1OID)
    }

    @Test func unknownFromBothThrowsUnknownStatus() async throws {
        let m = Material()
        let http = client(sha1: m.unknown, sha256: m.unknown)
        await #expect(throws: RevocationError.unknownStatus) {
            try await OCSPClient(http: http).query(certDER: m.cert, issuerDER: m.issuer, url: Self.url)
        }
        #expect(http.requests.count == 2)
    }

    @Test func nonSuccessfulStatusThrowsResponderStatus() async throws {
        let m = Material()
        let http = client(sha1: Data([0x30, 0x03, 0x0A, 0x01, 0x06]), sha256: Data([0x30, 0x03, 0x0A, 0x01, 0x06]))
        await #expect(throws: RevocationError.responderStatus(6)) {
            try await OCSPClient(http: http).query(certDER: m.cert, issuerDER: m.issuer, url: Self.url)
        }
    }

    @Test func noFallbackOnHTTPError() async throws {
        let m = Material()
        let http = ScriptedOCSPClient { _ in HTTPResponse(status: 500, body: Data()) }
        await #expect(throws: RevocationError.http(500)) {
            try await OCSPClient(http: http).query(certDER: m.cert, issuerDER: m.issuer, url: Self.url)
        }
        #expect(http.requests.count == 1)
    }

    @Test func collectorReportsUnknownStatus() async throws {
        let m = Material()
        let http = client(sha1: m.unknown, sha256: m.unknown)
        let r = await RevocationCollector(http: http).collect(chains: [[m.cert, m.issuer]])
        #expect(r.failures.contains("ocsp http://mdtrustca.ocsp.pki.md: unknownStatus"), "\(r.failures)")
        #expect(r.ocsps.isEmpty)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["EIDSIGN_LIVE"] == "1")) func stiscOCSPGood() async throws {
        let m = Material()
        let result = try await OCSPClient(http: URLSessionHTTPClient()).query(certDER: m.cert, issuerDER: m.issuer, url: Self.url)
        #expect(!result.isRevoked)
    }
}
