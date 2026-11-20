import Foundation

enum TestEnv {
    static let integration = ProcessInfo.processInfo.environment["MDSIGN_INTEGRATION"] == "1"

    static let softHSMLibrary = "/opt/homebrew/lib/softhsm/libsofthsm2.so"
    static let userPIN = Array("1234".utf8)
    static let tsaURL = URL(string: "http://127.0.0.1:18083")!

    /// Repository root, derived from this file's location (Tests/MDSignCoreTests/Support/).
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

    static func net(_ name: String) throws -> Data {
        try Data(contentsOf: fixtures.appendingPathComponent("net/\(name)"))
    }
}
