import Foundation

/// A throwaway SoftHSM token with its own token directory and configuration, for subprocess tests (the `eidsign` CLI,
/// `pkcs11-tool`). SoftHSM sets CKF_USER_PIN_COUNT_LOW after a wrong PIN and clears it after the next correct login,
/// and `eidsign --pin-stdin` refuses to send a PIN while that flag is set, so CLI tests must not share a token with
/// tests that send wrong PINs. The shared token (`scripts/setup-softhsm.sh`) stays with the in-process tests.
struct PrivateSoftHSMToken {
    static let label = "MDSignPrivate"
    static let pin = "1234"
    static let module = TestEnv.softHSMLibrary

    let directory: URL
    var configPath: String { directory.appendingPathComponent("softhsm2.conf").path }
    var env: [String: String] { ["SOFTHSM2_CONF": configPath] }

    /// A key from Fixtures/pki (`<name>.key.pem`) stored under a hex CKA_ID.
    struct Key { let name: String; let id: String }
    /// A DER certificate stored under a hex CKA_ID.
    struct Certificate { let der: URL; let id: String; let label: String }

    static let defaultKeys = [Key(name: "signer-rsa", id: "01"), Key(name: "signer-ec", id: "02")]
    static var defaultCertificates: [Certificate] {
        [Certificate(der: pki("signer-rsa.der"), id: "01", label: "signer-rsa"),
         Certificate(der: pki("signer-ec.der"), id: "02", label: "signer-ec"),
         Certificate(der: pki("sub-ca.der"), id: "10", label: "sub-ca")]
    }

    static func pki(_ file: String) -> URL { TestEnv.fixtures.appendingPathComponent("pki/\(file)") }

    /// Initializes the token (user PIN 1234) and stores the keys and certificates.
    static func make(keys: [Key] = defaultKeys, certificates: [Certificate]? = nil) async throws -> PrivateSoftHSMToken {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("eidsign-hsm-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory.appendingPathComponent("tokens"), withIntermediateDirectories: true)
        let token = PrivateSoftHSMToken(directory: directory)
        let conf = "directories.tokendir = \(directory.appendingPathComponent("tokens").path)\nobjectstore.backend = file\nlog.level = ERROR\n"
        try Data(conf.utf8).write(to: URL(fileURLWithPath: token.configPath))

        try await token.require("softhsm2-util", ["--init-token", "--free", "--label", label, "--so-pin", "0000", "--pin", pin])
        for key in keys {
            try await token.require("softhsm2-util", ["--import", pki("\(key.name).key.pem").path, "--token", label,
                                                      "--pin", pin, "--id", key.id, "--label", key.name])
        }
        for certificate in certificates ?? defaultCertificates {
            try await token.require("pkcs11-tool", ["--module", module, "--login", "--pin", pin, "--token-label", label,
                                                    "--write-object", certificate.der.path, "--type", "cert",
                                                    "--id", certificate.id, "--label", certificate.label])
        }
        return token
    }

    func run(_ tool: String, _ args: [String]) async throws -> ExternalTools.Result {
        try await ExternalTools.run(tool, args, env: env)
    }

    private func require(_ tool: String, _ args: [String]) async throws {
        let r = try await run(tool, args)
        guard r.status == 0 else {
            throw ExternalTools.ToolError(description: "\(tool) failed (\(r.status)): \(r.stdout)\(r.stderr)")
        }
    }

    /// One login with a wrong PIN: SoftHSM then reports "user PIN count low" until the next correct login.
    func failLogin() async throws {
        let r = try await run("pkcs11-tool", ["--module", Self.module, "--token-label", Self.label, "--login", "--pin", "0000", "-O"])
        guard r.stderr.contains("CKR_PIN_INCORRECT") else {
            throw ExternalTools.ToolError(description: "expected CKR_PIN_INCORRECT: \(r.stdout)\(r.stderr)")
        }
    }

    /// The `token flags` line of `pkcs11-tool -T` (no login).
    func tokenFlags() async throws -> String {
        let r = try await run("pkcs11-tool", ["--module", Self.module, "-T"])
        return r.stdout.split(separator: "\n").first { $0.contains("token flags") }.map(String.init) ?? ""
    }

    var pinCountLow: Bool {
        get async throws { try await tokenFlags().contains("user PIN count low") }
    }

    func remove() {
        try? FileManager.default.removeItem(at: directory)
    }
}
