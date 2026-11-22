import Foundation

/// App-model counterpart of the core suite's `TestEnv` / `ExternalTools`.
enum AppTestEnv {
    static let integration = ProcessInfo.processInfo.environment["EIDSIGN_INTEGRATION"] == "1"

    static let softHSMLibrary = "/opt/homebrew/lib/softhsm/libsofthsm2.so"
    static let tsaURL = URL(string: "http://127.0.0.1:18083")!

    /// Repository root, derived from this file's location (Tests/EIDSignAppModelTests/Support/).
    static let repoRoot: URL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()

    /// The core suite's fixtures, shared rather than copied.
    private static var fixtures: URL {
        repoRoot.appendingPathComponent("Tests/EIDSignCoreTests/Fixtures")
    }

    /// setenv runs exactly once per process: tests run in parallel, and a second setenv
    /// could race with SoftHSM's getenv inside C_Initialize.
    private static let softHSMConfigured: Void = {
        setenv("SOFTHSM2_CONF", repoRoot.appendingPathComponent(".build/softhsm/softhsm2.conf").path, 1)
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

    /// A fresh empty directory; the caller deletes it.
    static func tmpDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("eidsign-app-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    struct ToolResult {
        var status: Int32
        var stdout: String
        var stderr: String
    }

    /// Runs `/opt/homebrew/bin/<tool>` (pdfsig, pdftoppm, qpdf, ...). Output goes to files, so a chatty
    /// child can never fill a pipe, and no Swift-concurrency thread is blocked while it runs.
    static func run(tool: String, args: [String], timeout: TimeInterval = 120) async throws -> ToolResult {
        let dir = try tmpDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let outURL = dir.appendingPathComponent("stdout"), errURL = dir.appendingPathComponent("stderr")
        FileManager.default.createFile(atPath: outURL.path, contents: nil)
        FileManager.default.createFile(atPath: errURL.path, contents: nil)
        let outHandle = try FileHandle(forWritingTo: outURL), errHandle = try FileHandle(forWritingTo: errURL)
        defer { try? outHandle.close(); try? errHandle.close() }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/opt/homebrew/bin/\(tool)")
        process.arguments = args
        process.standardOutput = outHandle
        process.standardError = errHandle
        process.standardInput = FileHandle.nullDevice
        let timedOut = Flag(), failedToStart = Flag()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            process.terminationHandler = { _ in continuation.resume() }
            do { try process.run() } catch { failedToStart.set(); continuation.resume(); return }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                if process.isRunning { timedOut.set(); process.terminate() }
            }
        }
        if timedOut.isSet { throw ToolError(description: "\(tool) did not finish within \(Int(timeout)) s") }
        if failedToStart.isSet { throw ToolError(description: "\(tool) could not be started") }
        return ToolResult(status: process.terminationStatus,
                          stdout: String(decoding: try Data(contentsOf: outURL), as: UTF8.self),
                          stderr: String(decoding: try Data(contentsOf: errURL), as: UTF8.self))
    }

    static func pdfsig(_ pdf: Data) async throws -> ToolResult {
        let dir = try tmpDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("in.pdf")
        try pdf.write(to: url)
        return try await run(tool: "pdfsig", args: [url.path])
    }

    struct ToolError: Error, CustomStringConvertible {
        let description: String
    }

    private final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        func set() { lock.withLock { value = true } }
        var isSet: Bool { lock.withLock { value } }
    }
}
