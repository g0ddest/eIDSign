import CoreGraphics
import Foundation
import SwiftASN1
import Testing
@testable import EIDSignCore

private let signatureTimeStampOID = "1.2.840.113549.1.9.16.2.14"
private let field = SignatureFieldSpec.fixture(rect: CGRect(x: 50, y: 50, width: 200, height: 70))

private func liveHTTP(failures: [String: Int] = [:], routes: [String: FakeHTTPClient.Route] = [:]) -> FakeHTTPClient {
    FakeHTTPClient(routes, passthrough: URLSessionHTTPClient(), failures: failures)
}

private func hasDSS(_ pdf: Data) throws -> Bool { try TestPDF.catalog(pdf)["DSS"] != nil }

private func timestampAttributes(_ pdf: Data) throws -> Int {
    try TestCMS.unsignedAttributes(contentInfo: TestCMS.contentsCMS(pdf)).filter { $0.oid == signatureTimeStampOID }.count
}

/// Runs `sign` and returns the recovery carried by `.timestampFailed`.
private func recovery(_ body: () async throws -> SigningResult) async throws -> TimestampRecovery {
    do {
        _ = try await body()
    } catch PAdESError.timestampFailed(let recovery) {
        return recovery
    }
    throw SigningProviderError.keyNotFound   // unreachable in a passing test: signing unexpectedly succeeded
}

@Suite struct PAdESSignerTests {
    // MARK: Without external servers

    @Test func noTSAConfiguredIsBB() async throws {
        var o = SigningOptions(); o.tsaURL = nil
        let r = try await TestEnv.signer(http: FakeHTTPClient.pki()).sign(
            pdf: TestEnv.pdf("classic"), field: field, identity: TestEnv.identity("signer-rsa"), options: o, pin: TestEnv.pin)
        #expect(r.level == .bb); #expect(r.warnings.isEmpty); #expect(try TestPDF.catalog(r.pdf)["DSS"] == nil)
    }

    @Test func originalBytesStayAPrefix() async throws {
        var o = SigningOptions(); o.tsaURL = nil
        let original = try TestEnv.pdf("classic")
        let r = try await TestEnv.signer(http: FakeHTTPClient.pki()).sign(
            pdf: original, field: field, identity: TestEnv.identity("signer-rsa"), options: o, pin: TestEnv.pin)
        #expect(r.pdf.prefix(original.count) == original)
    }

    @Test func encryptedPDFIsRefused() async throws {
        var o = SigningOptions(); o.tsaURL = nil
        await #expect(throws: PDFError.encrypted) {
            try await TestEnv.signer(http: FakeHTTPClient.pki()).sign(
                pdf: TestEnv.pdf("encrypted-owner"), field: field, identity: TestEnv.identity("signer-rsa"),
                options: o, pin: TestEnv.pin)
        }
    }

    @Test func tsaChainIsBuiltFromAnUnorderedToken() async throws {
        let certificates = try [TestEnv.der("root-ca"), TestEnv.der("sub-ca"), TestEnv.der("tsa"), Data([0x30, 0x03, 0x02, 0x01, 0x01])]
        let token = TimestampToken(der: try TestEnv.net("tsa-token.der"), genTime: Date(), certificatesDER: certificates)
        #expect(PAdESSigner.tsaSignerCertificate(in: token) == (try TestEnv.der("tsa")))   // junk entry skipped, order irrelevant
        let chain = try #require(await PAdESSigner.tsaChain(for: token, builder: CertificateChainBuilder(http: FakeHTTPClient())))
        #expect(chain == [try TestEnv.der("tsa"), try TestEnv.der("root-ca")])             // issued directly by the root
    }

    @Test func tsaCertificateFoundBySignerIdentifierWithoutKeyUsage() async throws {
        // The fixture token's SignerInfo names the TSA certificate; strip the EKU hint by using the real token
        // certificates but a certificate list in which only the sid can identify it.
        let real = try TestEnv.net("tsa-token.der")
        let token = TimestampToken(der: real, genTime: Date(), certificatesDER: [try TestEnv.der("tsa")])
        #expect(PAdESSigner.tsaSignerCertificate(in: token) == (try TestEnv.der("tsa")))
    }

    @Test func tsaCertificateAbsentGivesNil() async throws {
        let token = TimestampToken(der: try TestEnv.net("tsa-token.der"), genTime: Date(),
                                   certificatesDER: [try TestEnv.der("root-ca"), Data([1, 2, 3])])
        #expect(PAdESSigner.tsaSignerCertificate(in: token) == nil)
        #expect(await PAdESSigner.tsaChain(for: token, builder: CertificateChainBuilder(http: FakeHTTPClient())) == nil)
    }

    @Test func failedRetriesNeverAskForPINAgain() async throws {
        // 127.0.0.1:18083 has no route: every TSA request answers 404.
        let provider = try SoftwareSigningProvider(name: "signer-rsa")
        let signer = try TestEnv.signer(http: FakeHTTPClient.pki(), provider: provider)
        var rec = try await recovery {
            try await signer.sign(pdf: TestEnv.pdf("classic"), field: field, identity: TestEnv.identity("signer-rsa"),
                                  options: .test, pin: TestEnv.pin)
        }
        #expect(rec.underlying == .http(404))
        for _ in 0..<2 {
            rec = try await recovery { try await rec.retry() }
            #expect(rec.underlying == .http(404))
        }
        #expect(provider.pinCalls == 1)

        let r = try await rec.continueWithoutTimestamp()
        #expect(r.level == .bb); #expect(r.warnings == [.timestampSkipped]); #expect(try !hasDSS(r.pdf))
        #expect(provider.pinCalls == 1)
    }

    @Test func noTSAReportsOnlyCardStage() async throws {
        let stages = StageRecorder(); var o = SigningOptions(); o.tsaURL = nil
        _ = try await TestEnv.signer(http: FakeHTTPClient.pki()).sign(
            pdf: TestEnv.pdf("classic"), field: field, identity: TestEnv.identity("signer-rsa"),
            options: o, pin: TestEnv.pin, progress: stages.record)
        #expect(stages.all == [.signingWithCard])
    }

    // MARK: Against scripts/test-env.sh up

    @Test(.enabled(if: TestEnv.integration)) func fullFlowIsBLT() async throws {
        let r = try await TestEnv.signer(http: URLSessionHTTPClient()).sign(
            pdf: TestEnv.pdf("classic"), field: field, identity: TestEnv.identity("signer-rsa"), options: .test, pin: TestEnv.pin)
        #expect(r.level == .blt); #expect(r.warnings.isEmpty)
        #expect(try hasDSS(r.pdf)); #expect(try timestampAttributes(r.pdf) == 1)

        let root = try Data(contentsOf: TestEnv.fixtures.appendingPathComponent("pki/root-ca.pem"))
        let verify = try await ExternalTools.pyhankoAdESVerify(r.pdf, trust: root)
        #expect(verify.status == 0, Comment(rawValue: verify.stdout + verify.stderr))
        #expect(verify.stdout.contains("judged VALID"))
        let sig = try await ExternalTools.pdfsig(r.pdf)
        #expect(sig.stdout.contains("Signature is Valid."))   // the /DSS update follows, so not "Total document signed"
    }

    @Test(.enabled(if: TestEnv.integration)) func timestampRetryDoesNotAskPINAgain() async throws {
        let provider = try SoftwareSigningProvider(name: "signer-rsa")
        let signer = try TestEnv.signer(http: liveHTTP(failures: ["127.0.0.1:18083": 1]), provider: provider)
        let rec = try await recovery {
            try await signer.sign(pdf: TestEnv.pdf("classic"), field: field, identity: TestEnv.identity("signer-rsa"),
                                  options: .test, pin: TestEnv.pin)
        }
        let r = try await rec.retry()
        #expect(r.level == .blt); #expect(provider.pinCalls == 1)
    }

    @Test(.enabled(if: TestEnv.integration)) func retryFailingTwiceThenSucceedingNeverAsksPINAgain() async throws {
        let provider = try SoftwareSigningProvider(name: "signer-rsa")
        let signer = try TestEnv.signer(http: liveHTTP(failures: ["127.0.0.1:18083": 3]), provider: provider)
        var rec = try await recovery {
            try await signer.sign(pdf: TestEnv.pdf("classic"), field: field, identity: TestEnv.identity("signer-rsa"),
                                  options: .test, pin: TestEnv.pin)
        }
        for _ in 0..<2 { rec = try await recovery { try await rec.retry() } }
        let r = try await rec.retry()
        #expect(r.level == .blt); #expect(provider.pinCalls == 1)
    }

    @Test(.enabled(if: TestEnv.integration)) func continueWithoutTimestamp() async throws {
        let signer = try TestEnv.signer(http: liveHTTP(failures: ["127.0.0.1:18083": 1]))
        let rec = try await recovery {
            try await signer.sign(pdf: TestEnv.pdf("classic"), field: field, identity: TestEnv.identity("signer-rsa"),
                                  options: .test, pin: TestEnv.pin)
        }
        let r = try await rec.continueWithoutTimestamp()
        #expect(r.level == .bb); #expect(r.warnings == [.timestampSkipped]); #expect(try !hasDSS(r.pdf))
        #expect(try timestampAttributes(r.pdf) == 0)
        let sig = try await ExternalTools.pdfsig(r.pdf)   // no DSS update: the signature covers the whole file
        #expect(sig.stdout.contains("Signature is Valid.")); #expect(sig.stdout.contains("Total document signed"))
    }

    /// Replaces the earlier `ocspDownGivesBT` (old rule: any fetch failure gives B-T): the CRLs cover every certificate.
    @Test(.enabled(if: TestEnv.integration)) func ocspDownStillBLT() async throws {
        let signer = try TestEnv.signer(http: liveHTTP(failures: ["127.0.0.1:18082": 99]))
        let r = try await signer.sign(pdf: TestEnv.pdf("classic"), field: field, identity: TestEnv.identity("signer-rsa"),
                                      options: .test, pin: TestEnv.pin)
        #expect(r.level == .blt)
        guard case .revocationSourceFailed(let failures)? = r.warnings.first, r.warnings.count == 1 else {
            Issue.record("expected a single .revocationSourceFailed, got \(r.warnings)"); return
        }
        #expect(!failures.isEmpty)
        let dss = try #require(try TestPDF.catalog(r.pdf)["DSS"])
        let dict = try #require(try TestPDF.resolve(r.pdf, dss).dictValue)
        #expect(try !TestPDF.streams(r.pdf, dict, "CRLs").isEmpty)
        #expect(try timestampAttributes(r.pdf) == 1)
        let sig = try await ExternalTools.pdfsig(r.pdf)
        #expect(sig.stdout.contains("Signature is Valid."))
    }

    /// classic.pdf plus an update whose catalog /DSS points at an object that references itself: signing works,
    /// but `DSSWriter` cannot follow the reference.
    private static func brokenDSSInput() throws -> Data {
        let classic = try TestEnv.pdf("classic")
        let model = try PDFDocumentModel(data: classic)
        var update = IncrementalUpdate(file: model.file)
        var catalog = try #require(try model.file.object(model.catalogRef).dictValue)
        let loop = update.allocate()
        update.set(loop, .ref(loop))
        catalog["DSS"] = .ref(loop)
        update.set(model.catalogRef, .dict(catalog))
        return update.write().data
    }

    @Test(.enabled(if: TestEnv.integration)) func dssFailureKeepsSignature() async throws {
        let provider = try SoftwareSigningProvider(name: "signer-rsa")
        let signer = try TestEnv.signer(http: URLSessionHTTPClient(), provider: provider)
        let r = try await signer.sign(pdf: Self.brokenDSSInput(), field: field, identity: TestEnv.identity("signer-rsa"),
                                      options: .test, pin: TestEnv.pin)
        #expect(r.level == .bt)
        guard case .ltvIncomplete(let problems)? = r.warnings.first, r.warnings.count == 1 else {
            Issue.record("expected a single .ltvIncomplete, got \(r.warnings)"); return
        }
        #expect(problems.contains { $0.hasPrefix("dss:") }, "\(problems)")
        #expect(provider.pinCalls == 1)
        let sig = try await ExternalTools.pdfsig(r.pdf)
        #expect(sig.stdout.contains("Signature is Valid."))
    }

    @Test(.enabled(if: TestEnv.integration)) func oversizedTokenOffersRecovery() async throws {
        let provider = try SoftwareSigningProvider(name: "signer-rsa")
        let signer = try TestEnv.signer(http: URLSessionHTTPClient(), provider: provider)
        let identity = try TestEnv.identity("signer-rsa")
        // Size the reservation from a run without a timestamp: it fits that CMS but not the one with the token.
        var bare = SigningOptions.test; bare.tsaURL = nil
        let probe = try await signer.sign(pdf: TestEnv.pdf("classic"), field: field, identity: identity, options: bare, pin: TestEnv.pin)
        let needed = try TestCMS.contentsCMS(probe.pdf).count
        var o = SigningOptions.test; o.reservedBytes = needed + 16
        let stages = StageRecorder()
        let rec = try await recovery {
            try await signer.sign(pdf: TestEnv.pdf("classic"), field: field, identity: identity, options: o,
                                  pin: TestEnv.pin, progress: stages.record)
        }
        #expect(rec.underlying == .tokenTooLarge)
        let again = try await recovery { try await rec.retry() }
        #expect(again.underlying == .tokenTooLarge)
        let before = stages.all
        let r = try await again.continueWithoutTimestamp()
        #expect(r.level == .bb); #expect(r.warnings == [.timestampSkipped])
        #expect(stages.all == before)
        #expect(provider.pinCalls == 2)   // one for the probe, one for the oversized run
    }

    @Test(.enabled(if: TestEnv.integration)) func noLTVOptionGivesBTWithoutDSS() async throws {
        var o = SigningOptions.test; o.addLTV = false
        let r = try await TestEnv.signer(http: URLSessionHTTPClient()).sign(
            pdf: TestEnv.pdf("classic"), field: field, identity: TestEnv.identity("signer-rsa"), options: o, pin: TestEnv.pin)
        #expect(r.level == .bt); #expect(r.warnings.isEmpty); #expect(try !hasDSS(r.pdf))
    }

    @Test(.enabled(if: TestEnv.integration)) func revokedSignerCertificateIsRefused() async throws {
        let signerCert = try TestEnv.der("signer-rsa"), issuer = try TestEnv.der("sub-ca")
        let revoked = try OCSPFake.response(certStatus: .revoked, cert: signerCert, issuer: issuer)
        let signer = try TestEnv.signer(http: liveHTTP(routes: ["127.0.0.1:18082": (200, revoked)]))
        do {
            let r = try await signer.sign(pdf: TestEnv.pdf("classic"), field: field, identity: TestEnv.identity("signer-rsa"),
                                          options: .test, pin: TestEnv.pin)
            Issue.record("expected a refusal, got level \(r.level)")
        } catch PAdESError.signerCertificateRevoked {
            // expected: no PDF is returned
        }
    }

    @Test(.enabled(if: TestEnv.integration)) func secondSignatureKeepsFirstValid() async throws {
        let http = URLSessionHTTPClient()
        let first = try await TestEnv.signer(http: http).sign(
            pdf: TestEnv.pdf("classic"), field: field, identity: TestEnv.identity("signer-rsa"), options: .test, pin: TestEnv.pin)
        let second = try await PAdESSigner(provider: SoftwareSigningProvider(name: "signer-ec"), http: http).sign(
            pdf: first.pdf, field: .fixture(rect: CGRect(x: 300, y: 50, width: 200, height: 70)),
            identity: TestEnv.identity("signer-ec"), options: .test, pin: TestEnv.pin)
        #expect(second.level == .blt)
        #expect(second.pdf.prefix(first.pdf.count) == first.pdf)
        #expect(try PDFDocumentModel(data: second.pdf).signedFieldCount == 2)
        #expect(try hasDSS(second.pdf))

        let sig = try await ExternalTools.pdfsig(second.pdf)
        #expect(sig.stdout.components(separatedBy: "Signature is Valid.").count - 1 == 2, Comment(rawValue: sig.stdout))
    }

    @Test(.enabled(if: TestEnv.integration)) func fullFlowReportsAllStages() async throws {
        let stages = StageRecorder()
        _ = try await TestEnv.signer(http: URLSessionHTTPClient()).sign(
            pdf: TestEnv.pdf("classic"), field: field, identity: TestEnv.identity("signer-rsa"),
            options: .test, pin: TestEnv.pin, progress: stages.record)
        #expect(stages.all == [.signingWithCard, .timestamp, .revocation])
    }

    @Test(.enabled(if: TestEnv.integration)) func retryReportsTimestampAndRevocationAgain() async throws {
        let stages = StageRecorder()
        let provider = try SoftwareSigningProvider(name: "signer-rsa")
        let signer = try TestEnv.signer(http: liveHTTP(failures: ["127.0.0.1:18083": 1]), provider: provider)
        let rec = try await recovery {
            try await signer.sign(pdf: TestEnv.pdf("classic"), field: field, identity: TestEnv.identity("signer-rsa"),
                                  options: .test, pin: TestEnv.pin, progress: stages.record)
        }
        #expect(stages.all == [.signingWithCard, .timestamp])
        let r = try await rec.retry()
        #expect(r.level == .blt)
        #expect(stages.all == [.signingWithCard, .timestamp, .timestamp, .revocation])
        #expect(provider.pinCalls == 1)
    }

    @Test(.enabled(if: TestEnv.integration)) func crlsExcludedFromDSS() async throws {
        var o = SigningOptions.test; o.includeCRLs = false
        let r = try await TestEnv.signer(http: URLSessionHTTPClient()).sign(
            pdf: TestEnv.pdf("classic"), field: field, identity: TestEnv.identity("signer-rsa"), options: o, pin: TestEnv.pin)
        let dss = try #require(try TestPDF.catalog(r.pdf)["DSS"])
        let dict = try #require(try TestPDF.resolve(r.pdf, dss).dictValue)
        #expect(try TestPDF.streams(r.pdf, dict, "OCSPs").count == 1)
        #expect(try TestPDF.streams(r.pdf, dict, "CRLs").isEmpty)
        #expect(r.level == .bt)
        guard case .ltvIncomplete? = r.warnings.first, r.warnings.count == 1 else {
            Issue.record("expected a single .ltvIncomplete, got \(r.warnings)"); return
        }
    }

    @Test(.enabled(if: TestEnv.integration)) func ltvOffGivesBTWithoutWarnings() async throws {
        let stages = StageRecorder()
        var o = SigningOptions.test; o.includeOCSP = false; o.includeCRLs = false
        let r = try await TestEnv.signer(http: URLSessionHTTPClient()).sign(
            pdf: TestEnv.pdf("classic"), field: field, identity: TestEnv.identity("signer-rsa"),
            options: o, pin: TestEnv.pin, progress: stages.record)
        #expect(r.level == .bt); #expect(r.warnings.isEmpty); #expect(try !hasDSS(r.pdf))
        #expect(!stages.all.contains(.revocation))
    }
}
