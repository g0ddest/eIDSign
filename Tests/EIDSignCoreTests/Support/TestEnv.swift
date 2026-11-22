import Foundation
import Security
@testable import EIDSignCore

enum TestEnv {
    static let integration = ProcessInfo.processInfo.environment["EIDSIGN_INTEGRATION"] == "1"

    static let softHSMLibrary = "/opt/homebrew/lib/softhsm/libsofthsm2.so"
    static let userPIN = Array("1234".utf8)
    static let tsaURL = URL(string: "http://127.0.0.1:18083")!

    /// Repository root, derived from this file's location (Tests/EIDSignCoreTests/Support/).
    static let repoRoot: URL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()

    static var fixtures: URL {
        Bundle.module.resourceURL!.appendingPathComponent("Fixtures")
    }

    /// setenv runs exactly once per process: tests run in parallel, and a second setenv
    /// could race with SoftHSM's getenv inside C_Initialize.
    private static let softHSMConfigured: Void = {
        let conf = repoRoot.appendingPathComponent(".build/softhsm/softhsm2.conf").path
        setenv("SOFTHSM2_CONF", conf, 1)
    }()

    static func configureSoftHSM() {
        _ = softHSMConfigured
    }

    static func pdf(_ name: String) throws -> Data {
        try Data(contentsOf: fixtures.appendingPathComponent("pdf/\(name).pdf"))
    }

    static func der(_ name: String) throws -> Data {
        try Data(contentsOf: fixtures.appendingPathComponent("pki/\(name).der"))
    }

    /// Extra certificates under Fixtures/certs (see the generation command in `LTVOutcomeTests`).
    static func cert(_ name: String) throws -> Data {
        try Data(contentsOf: fixtures.appendingPathComponent("certs/\(name).der"))
    }

    static func net(_ name: String) throws -> Data {
        try Data(contentsOf: fixtures.appendingPathComponent("net/\(name)"))
    }

    // MARK: Signing helpers

    /// A `SigningIdentity` for a Fixtures/pki key (`signer-rsa`, `signer-ec`, ...); chain left empty.
    static func identity(_ name: String) throws -> SigningIdentity {
        let der = try der(name)
        let fields = try CertificateInfo.identityFields(der: der)
        return SigningIdentity(
            providerID: "software", tokenLabel: "test", slotID: 0, keyID: Data(name.utf8),
            certificateDER: der, chainDER: [], keyAlgorithm: fields.keyAlgorithm,
            subjectCommonName: fields.cn, isNonRepudiation: fields.nonRepudiation, notAfter: fields.notAfter)
    }

    /// A PIN source returning a fixed test PIN (a fresh buffer on every call).
    static let pin: PinSource = { _ in userPIN }

    /// SecKeyVerifySignature over the *message* (the key hashes it with SHA-256).
    static func verify(signature: Data, over message: Data, cert: Data) throws -> Bool {
        guard let certificate = SecCertificateCreateWithData(nil, cert as CFData),
              let key = SecCertificateCopyKey(certificate) else { throw SigningProviderError.unsupportedKey }
        let isRSA = (SecKeyCopyAttributes(key) as? [String: Any])?[kSecAttrKeyType as String] as? String
            == (kSecAttrKeyTypeRSA as String)
        let algorithm: SecKeyAlgorithm = isRSA ? .rsaSignatureMessagePKCS1v15SHA256 : .ecdsaSignatureMessageX962SHA256
        return SecKeyVerifySignature(key, algorithm, message as CFData, signature as CFData, nil)
    }

    /// A signer using the Fixtures/pki `signer-rsa` key over the given HTTP client.
    static func signer(http: HTTPClient, provider: SoftwareSigningProvider? = nil) throws -> PAdESSigner {
        PAdESSigner(provider: try provider ?? SoftwareSigningProvider(name: "signer-rsa"), http: http)
    }
}

extension SigningOptions {
    /// Points at the local test TSA (`scripts/test-env.sh up`).
    static var test: SigningOptions {
        var options = SigningOptions()
        options.tsaURL = TestEnv.tsaURL
        return options
    }
}
