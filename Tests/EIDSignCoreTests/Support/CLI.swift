import Foundation
import Testing

/// Drives the real `eidsign` executable (built alongside the tests by `swift test`).
enum CLI {
    /// The executable built next to the test bundle (the same products directory), never a guessed path.
    static var binary: String {
        var directory = Bundle.module.bundleURL
        while directory.path != "/" {
            directory = directory.deletingLastPathComponent()
            let candidate = directory.appendingPathComponent("eidsign")
            if FileManager.default.isExecutableFile(atPath: candidate.path) { return candidate.path }
        }
        return "/nonexistent/eidsign"
    }
    static var softHSMConf: String { TestEnv.repoRoot.appendingPathComponent(".build/softhsm/softhsm2.conf").path }
    static let nowhere = "/nonexistent/eidsign-test/libnone.dylib"

    /// Card safety: every launch names its PKCS#11 library explicitly (SoftHSM, or a path that cannot load), and a real
    /// card driver is never accepted, so a validation regression can never reach an inserted eID card. `token` selects a
    /// private SoftHSM token (its own configuration); without it the shared test token's configuration is used.
    static func run(_ args: [String], stdin: String? = nil, token: PrivateSoftHSMToken? = nil) async throws -> ExternalTools.Result {
        guard let index = args.firstIndex(of: "--lib"), args.indices.contains(index + 1) else {
            throw ExternalTools.ToolError(description: "refusing to launch eidsign without an explicit --lib")
        }
        guard !args[index + 1].lowercased().contains("bit4xpki") else {
            throw ExternalTools.ToolError(description: "refusing to launch eidsign against the real card driver")
        }
        guard FileManager.default.isExecutableFile(atPath: binary) else {
            throw ExternalTools.ToolError(description: "eidsign is not built at \(binary)")
        }
        let conf = token?.configPath ?? softHSMConf
        return try await ExternalTools.run(binary, args, stdin: stdin.map { Data($0.utf8) }, env: ["SOFTHSM2_CONF": conf])
    }

    /// Like `run`, but the child starts in a new session (`POSIX_SPAWN_SETSID`) and therefore has no controlling terminal,
    /// whatever way `swift test` was launched. stdin/stdout/stderr are files, so nothing depends on a pipe reader.
    /// `shellPrologue` is an optional shell prologue (e.g. `umask 022`); eidsign is then started with `exec`.
    static func runWithoutTerminal(_ args: [String], stdin: String, token: PrivateSoftHSMToken, shellPrologue: String? = nil)
        async throws -> ExternalTools.Result {
        guard let index = args.firstIndex(of: "--lib"), args.indices.contains(index + 1),
              !args[index + 1].lowercased().contains("bit4xpki") else {
            throw ExternalTools.ToolError(description: "refusing to launch eidsign without a safe explicit --lib")
        }
        let dir = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let inFile = dir.appendingPathComponent("stdin"), outFile = dir.appendingPathComponent("stdout"),
            errFile = dir.appendingPathComponent("stderr")
        try Data(stdin.utf8).write(to: inFile)

        var actions: posix_spawn_file_actions_t? = nil
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, 0, inFile.path, O_RDONLY, 0)
        posix_spawn_file_actions_addopen(&actions, 1, outFile.path, O_WRONLY | O_CREAT, 0o600)
        posix_spawn_file_actions_addopen(&actions, 2, errFile.path, O_WRONLY | O_CREAT, 0o600)
        var attributes: posix_spawnattr_t? = nil
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSID))

        let argv: [String]
        if let shellPrologue {
            argv = ["/bin/sh", "-c", shellPrologue + "; exec \"$0\" \"$@\"", binary] + args
        } else {
            argv = [binary] + args
        }
        var environment = ProcessInfo.processInfo.environment
        environment["SOFTHSM2_CONF"] = token.configPath
        let envp = environment.map { "\($0.key)=\($0.value)" }

        func cStrings(_ strings: [String]) -> [UnsafeMutablePointer<CChar>?] { strings.map { strdup($0) } + [nil] }
        let cArgv = cStrings(argv), cEnv = cStrings(envp)
        defer { (cArgv + cEnv).forEach { free($0) } }
        var pid: pid_t = 0
        let rc = posix_spawn(&pid, argv[0], &actions, &attributes, cArgv, cEnv)
        guard rc == 0 else { throw ExternalTools.ToolError(description: "posix_spawn failed: \(String(cString: strerror(rc)))") }
        let child = pid
        let status: Int32 = await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                var raw: Int32 = 0
                while waitpid(child, &raw, 0) < 0 && errno == EINTR {}
                // WIFEXITED / WEXITSTATUS; a signal death maps to 128 + signal.
                continuation.resume(returning: (raw & 0x7f) == 0 ? (raw >> 8) & 0xff : 128 + (raw & 0x7f))
            }
        }
        func text(_ url: URL) -> String { (try? Data(contentsOf: url)).map { String(decoding: $0, as: UTF8.self) } ?? "" }
        return ExternalTools.Result(status: status, stdout: text(outFile), stderr: text(errFile))
    }

    static func temporaryDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("eidsign-cli-\(UUID().uuidString)")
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
