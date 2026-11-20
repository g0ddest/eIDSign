import CryptoKit
import Foundation
import SwiftASN1
import Testing
@testable import MDSignCore

/// URLProtocol serving a zero-filled body whose size is the URL's last path component.
final class SizedBodyProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let size = Int(request.url!.lastPathComponent) ?? 0
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": "application/octet-stream"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(count: size))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

struct TSAClientTests {
    static func granted() throws -> FakeHTTPClient {
        FakeHTTPClient([TestEnv.tsaURL: (200, try TestEnv.net("tsa-response.tsr"))])
    }

    @Test func parsesGrantedResponse() async throws {
        let http = try Self.granted()
        let t = try await TSAClient(url: TestEnv.tsaURL, http: http, nonce: { nil }).timestamp(TestEnv.net("tsa-data.bin"))
        #expect(t.der == (try TestEnv.net("tsa-token.der")))
        #expect(try t.certificatesDER.contains(TestEnv.der("tsa")))
        #expect(http.requests[0].contentType == "application/timestamp-query")
        #expect(http.requests[0].method == "POST")
        #expect(abs(t.genTime.timeIntervalSinceNow) < 3600 * 24 * 365 * 5)
    }

    @Test func requestStructure() throws {
        let digest = Data(SHA256.hash(data: Data("abc".utf8)))
        for nonce in [nil, UInt64.max] as [UInt64?] {
            let der = try TSAClient.encodeRequest(digest: digest, nonce: nonce)
            let root = try DER.parse([UInt8](der))
            guard case .constructed(let fields) = root.content else { Issue.record("not a sequence"); return }
            let nodes = Array(fields)
            #expect(try Int(derEncoded: nodes[0]) == 1)
            guard case .constructed(let imprint) = nodes[1].content else { Issue.record("no imprint"); return }
            let imprintNodes = Array(imprint)
            guard case .constructed(let alg) = imprintNodes[0].content else { Issue.record("no alg"); return }
            #expect(Array(alg).count == 1)                       // parameters absent
            #expect(try ASN1ObjectIdentifier(derEncoded: Array(alg)[0]) == [2, 16, 840, 1, 101, 3, 4, 2, 1])
            #expect(try ASN1OctetString(derEncoded: imprintNodes[1]).bytes == [UInt8](digest)[...])
            if let nonce {
                #expect(nodes.count == 4)
                #expect(try UInt64(derEncoded: nodes[2]) == nonce)
            } else {
                #expect(nodes.count == 3)
            }
            #expect(try Bool(derEncoded: nodes[nodes.count - 1]) == true)   // certReq
        }
    }

    @Test func imprintMismatch() async throws {
        let client = try TSAClient(url: TestEnv.tsaURL, http: Self.granted(), nonce: { nil })
        await #expect(throws: TSAError.imprintMismatch) { try await client.timestamp(Data("other data".utf8)) }
    }

    @Test func nonceMismatch() async throws {
        // The fixture token carries no nonce, but one was sent.
        let client = try TSAClient(url: TestEnv.tsaURL, http: Self.granted(), nonce: { 42 })
        await #expect(throws: TSAError.nonceMismatch) { try await client.timestamp(TestEnv.net("tsa-data.bin")) }
    }

    @Test func rejected() async throws {
        var serializer = DER.Serializer()
        try serializer.appendConstructedNode(identifier: .sequence) { s in
            try s.appendConstructedNode(identifier: .sequence) { s in try s.serialize(2) }
        }
        let http = FakeHTTPClient([TestEnv.tsaURL: (200, Data(serializer.serializedBytes))])
        let client = TSAClient(url: TestEnv.tsaURL, http: http, nonce: { nil })
        await #expect(throws: TSAError.rejected(status: 2)) { try await client.timestamp(Data([1])) }
    }

    /// A granted TimeStampResp around a TSTInfo for `digest` whose nonce INTEGER has the raw content `nonceContent`
    /// (not necessarily minimal DER). The TSA signature is not checked by the client, so SignedData stays minimal.
    private static func response(digest: Data, nonceContent: [UInt8]) throws -> Data {
        let context0 = ASN1Identifier(tagWithNumber: 0, tagClass: .contextSpecific)
        let policy: ASN1ObjectIdentifier = [1, 2, 3, 4, 1]
        var tst = DER.Serializer()
        try tst.appendConstructedNode(identifier: .sequence) { s in
            try s.serialize(1)
            try s.serialize(policy)
            try s.appendConstructedNode(identifier: .sequence) { s in
                try s.appendConstructedNode(identifier: .sequence) { s in try s.serialize(OIDs.sha256) }
                try s.serialize(ASN1OctetString(contentBytes: ArraySlice(digest)))
            }
            try s.serialize(42)
            s.appendPrimitiveNode(identifier: .generalizedTime) { $0.append(contentsOf: Array("20261120120000Z".utf8)) }
            s.appendPrimitiveNode(identifier: .integer) { $0.append(contentsOf: nonceContent) }
        }
        var out = DER.Serializer()
        try out.appendConstructedNode(identifier: .sequence) { s in
            try s.appendConstructedNode(identifier: .sequence) { s in try s.serialize(0) }
            try s.appendConstructedNode(identifier: .sequence) { s in
                try s.serialize(OIDs.signedData)
                try s.appendConstructedNode(identifier: context0) { s in
                    try s.appendConstructedNode(identifier: .sequence) { s in
                        try s.serialize(3)
                        try s.appendConstructedNode(identifier: .set) { _ in }
                        try s.appendConstructedNode(identifier: .sequence) { s in
                            try s.serialize(OIDs.tstInfo)
                            try s.appendConstructedNode(identifier: context0) { s in
                                try s.serialize(ASN1OctetString(contentBytes: ArraySlice(tst.serializedBytes)))
                            }
                        }
                    }
                }
            }
        }
        return Data(out.serializedBytes)
    }

    /// Leading zero octets of the nonce are stripped in linear time (one `removeFirst` at a time was quadratic), and
    /// a different nonce with the same padding is still a mismatch.
    @Test func nonceWithManyLeadingZerosIsComparedInLinearTime() async throws {
        let data = Data("nonce".utf8)
        let nonce: UInt64 = 0x0102_0304_0506_0708
        let content = [UInt8](repeating: 0, count: 1 << 19) + withUnsafeBytes(of: nonce.bigEndian, Array.init)
        let body = try Self.response(digest: Data(SHA256.hash(data: data)), nonceContent: content)
        let http = FakeHTTPClient([TestEnv.tsaURL: (200, body)])
        let start = ContinuousClock.now
        let token = try await TSAClient(url: TestEnv.tsaURL, http: http, nonce: { nonce }).timestamp(data)
        #expect(token.genTime == Date(timeIntervalSince1970: 1_795_176_000))   // 2026-11-20 12:00:00 UTC
        await #expect(throws: TSAError.nonceMismatch) {
            _ = try await TSAClient(url: TestEnv.tsaURL, http: http, nonce: { nonce + 1 }).timestamp(data)
        }
        #expect(ContinuousClock.now - start < .seconds(1))
    }

    @Test func malformedBody() async throws {
        for body in [Data([1, 2, 3]), Data(), Data([0x30, 0x03, 0x30, 0x01, 0x00])] {
            let http = FakeHTTPClient([TestEnv.tsaURL: (200, body)])
            let client = TSAClient(url: TestEnv.tsaURL, http: http, nonce: { nil })
            await #expect(throws: TSAError.malformed) { try await client.timestamp(Data([1])) }
        }
    }

    @Test func httpErrors() async throws {
        let server = FakeHTTPClient([TestEnv.tsaURL: (500, Data())])
        let c1 = TSAClient(url: TestEnv.tsaURL, http: server, nonce: { nil })
        await #expect(throws: TSAError.http(500)) { try await c1.timestamp(Data([1])) }

        let failing = FakeHTTPClient(failures: ["127.0.0.1:18083": 1])
        let c2 = TSAClient(url: TestEnv.tsaURL, http: failing, nonce: { nil })
        do {
            _ = try await c2.timestamp(Data([1]))
            Issue.record("expected failure")
        } catch let TSAError.network(description) {
            #expect(!description.isEmpty)
        }
    }

    @Test(arguments: [
        ("20260101120000Z", 1_767_268_800.0),
        ("20260101120000.5Z", 1_767_268_800.5),
        ("20260101120000.123456Z", 1_767_268_800.123456),
    ]) func genTimeParsing(text: String, expected: Double) throws {
        let date = try TSAClient.parseGenTime(Array(text.utf8))
        #expect(abs(date.timeIntervalSince1970 - expected) < 1e-3)
    }

    @Test func genTimeRejectsGarbage() {
        for text in ["", "2026", "20261301120000Z", "20260101120000", "20260101120000.Z", "20260101120000+0100"] {
            #expect(throws: TSAError.malformed) { try TSAClient.parseGenTime(Array(text.utf8)) }
        }
    }

    // MARK: HTTP layer

    @Test func fakeFailuresThenPassThrough() async throws {
        let backend = FakeHTTPClient(["127.0.0.1:18083/x": (200, Data("ok".utf8))])
        let http = FakeHTTPClient(passthrough: backend, failures: ["127.0.0.1:18083": 2])
        let request = HTTPRequest(url: URL(string: "http://127.0.0.1:18083/x")!)
        for _ in 0..<2 { await #expect(throws: URLError.self) { try await http.send(request) } }
        #expect(try await http.send(request).body == Data("ok".utf8))
        #expect(http.requests.count == 3)
        #expect(backend.requests.count == 1)
    }

    @Test func fakeRoutesByURLAndHostPortAndNotFound() async throws {
        let http = FakeHTTPClient(["http://a.test/full": (201, Data([1])), "b.test:8080/p": (202, Data([2]))])
        #expect(try await http.send(HTTPRequest(url: URL(string: "http://a.test/full")!)).status == 201)
        #expect(try await http.send(HTTPRequest(url: URL(string: "http://b.test:8080/p")!)).status == 202)
        #expect(try await http.send(HTTPRequest(url: URL(string: "http://c.test/")!)).status == 404)
    }

    @Test func urlSessionClientCapsBodySize() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [SizedBodyProtocol.self]
        let client = URLSessionHTTPClient(configuration: configuration)
        let small = try await client.send(HTTPRequest(url: URL(string: "https://size.test/1000")!))
        #expect(small.status == 200 && small.body.count == 1000)
        let tooLarge = 10 * 1024 * 1024 + 1
        await #expect(throws: HTTPClientError.responseTooLarge) {
            try await client.send(HTTPRequest(url: URL(string: "https://size.test/\(tooLarge)")!))
        }
    }

    // MARK: Servers

    @Test(.enabled(if: TestEnv.integration)) func localTSA() async throws {
        let t = try await TSAClient(url: TestEnv.tsaURL, http: URLSessionHTTPClient())
            .timestamp(Data("local tsa test".utf8))
        #expect(abs(t.genTime.timeIntervalSinceNow) < 60)
        #expect(try t.certificatesDER.contains(TestEnv.der("tsa")))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["MDSIGN_LIVE"] == "1")) func stiscTSA() async throws {
        let url = URL(string: "http://tsp.pki.gov.md/moldsign2/")!
        let t = try await TSAClient(url: url, http: URLSessionHTTPClient()).timestamp(Data("mdsign live test".utf8))
        #expect(abs(t.genTime.timeIntervalSinceNow) < 300)
        #expect(!t.certificatesDER.isEmpty)
    }
}
