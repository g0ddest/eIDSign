import Foundation
import Testing

/// Drives the real `mdsign` executable (built alongside the tests by `swift test`).
enum CLI {
    /// The executable built next to the test bundle (the same products directory), never a guessed path.
    static var binary: String {
        var directory = Bundle.module.bundleURL
        while directory.path != "/" {
            directory = directory.deletingLastPathComponent()
            let candidate = directory.appendingPathComponent("mdsign")
            if FileManager.default.isExecutableFile(atPath: candidate.path) { return candidate.path }
        }
        return "/nonexistent/mdsign"
    }
    static var softHSMConf: String { TestEnv.repoRoot.appendingPathComponent(".build/softhsm/softhsm2.conf").path }
    static let nowhere = "/nonexistent/mdsign-test/libnone.dylib"

    /// Card safety: every launch names its PKCS#11 library explicitly (SoftHSM, or a path that cannot load), and a real
    /// card driver is never accepted, so a validation regression can never reach an inserted eID card. `token` selects a
    /// private SoftHSM token (its own configuration); without it the shared test token's configuration is used.
    static func run(_ args: [String], stdin: String? = nil, token: PrivateSoftHSMToken? = nil) async throws -> ExternalTools.Result {
        guard let index = args.firstIndex(of: "--lib"), args.indices.contains(index + 1) else {
            throw ExternalTools.ToolError(description: "refusing to launch mdsign without an explicit --lib")
        }
        guard !args[index + 1].lowercased().contains("bit4xpki") else {
            throw ExternalTools.ToolError(description: "refusing to launch mdsign against the real card driver")
        }
        guard FileManager.default.isExecutableFile(atPath: binary) else {
            throw ExternalTools.ToolError(description: "mdsign is not built at \(binary)")
        }
        let conf = token?.configPath ?? softHSMConf
        return try await ExternalTools.run(binary, args, stdin: stdin.map { Data($0.utf8) }, env: ["SOFTHSM2_CONF": conf])
    }

    static func temporaryDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("mdsign-cli-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func makeStamp(in dir: URL) async throws -> URL {
        let png = dir.appendingPathComponent("stamp.png")
        let r = try await ExternalTools.run("swift", [TestEnv.repoRoot.appendingPathComponent("scripts/make-sample-stamp.swift").path, png.path])
        #expect(r.status == 0, Comment(rawValue: r.stderr))
        return png
    }
}
