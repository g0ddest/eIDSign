import Foundation

/// Thin wrappers over external CLI tools; used only by integration tests (`EIDSIGN_INTEGRATION=1`).
enum ExternalTools {
    struct Result {
        var status: Int32
        var stdout: String
        var stderr: String
    }

    struct ToolError: Error, CustomStringConvertible {
        let description: String
    }

    /// Collected output of one child; written by reader threads, read once after all of them finished.
    private final class Output: @unchecked Sendable {
        private let lock = NSLock()
        private var out = Data(), err = Data(), timedOut = false
        func set(out data: Data) { lock.withLock { out = data } }
        func set(err data: Data) { lock.withLock { err = data } }
        func markTimedOut() { lock.withLock { timedOut = true } }
        var snapshot: (out: Data, err: Data, timedOut: Bool) { lock.withLock { (out, err, timedOut) } }
    }

    /// Runs a tool without ever blocking a Swift-concurrency thread: the child's streams are drained concurrently on
    /// dedicated threads (a chatty child can't fill a pipe), stdin is fed from its own thread (a child that exits
    /// early can't kill us with SIGPIPE or stall us), and a child still running after `timeout` is killed and fails the run.
    static func run(_ tool: String, _ args: [String], stdin: Data? = nil, env: [String: String] = [:],
                    timeout: TimeInterval = 120) async throws -> Result {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = [tool] + args
        var environment = ProcessInfo.processInfo.environment
        let venvBin = TestEnv.repoRoot.appendingPathComponent(".venv/bin").path
        environment["PATH"] = [venvBin, "/opt/homebrew/bin", environment["PATH"] ?? "/usr/local/bin:/usr/bin:/bin"]
            .joined(separator: ":")
        for (k, v) in env { environment[k] = v }
        process.environment = environment

        let outPipe = Pipe(), errPipe = Pipe(), inPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
        process.standardInput = inPipe
        _ = fcntl(inPipe.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)

        let output = Output()
        let group = DispatchGroup()
        group.enter()                                   // termination
        process.terminationHandler = { _ in group.leave() }
        try process.run()
        // The child owns its ends now; closing ours lets the readers see EOF.
        try? outPipe.fileHandleForWriting.close()
        try? errPipe.fileHandleForWriting.close()
        try? inPipe.fileHandleForReading.close()

        func spawn(_ body: @escaping @Sendable () -> Void) {
            let thread = Thread(block: body)
            thread.start()
        }
        group.enter()
        spawn { output.set(out: outPipe.fileHandleForReading.readDataToEndOfFile()); group.leave() }
        group.enter()
        spawn { output.set(err: errPipe.fileHandleForReading.readDataToEndOfFile()); group.leave() }
        spawn {
            if let stdin { try? inPipe.fileHandleForWriting.write(contentsOf: stdin) }   // EPIPE: child is gone, fine
            try? inPipe.fileHandleForWriting.close()
        }
        let pid = process.processIdentifier
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
            guard process.isRunning else { return }
            output.markTimedOut()
            process.terminate()
            DispatchQueue.global().asyncAfter(deadline: .now() + 3) { if process.isRunning { kill(pid, SIGKILL) } }
        }

        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            group.notify(queue: .global()) { continuation.resume() }
        }
        let collected = output.snapshot
        if collected.timedOut {
            throw ToolError(description: "\(tool) did not finish within \(Int(timeout)) s and was killed")
        }
        return Result(status: process.terminationStatus,
                      stdout: String(decoding: collected.out, as: UTF8.self),
                      stderr: String(decoding: collected.err, as: UTF8.self))
    }

    private static func withTempFile<T>(_ data: Data, _ body: (String) async throws -> T) async throws -> T {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("eidsign-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("in.pdf")
        try data.write(to: url)
        return try await body(url.path)
    }

    static func qpdfCheck(_ pdf: Data) async throws -> Result {
        try await withTempFile(pdf) { try await run("qpdf", ["--check", $0]) }
    }

    static func pdfsig(_ pdf: Data) async throws -> Result {
        try await withTempFile(pdf) { try await run("pdfsig", [$0]) }
    }

    /// `trust`: PEM or DER certificate (or nil for no explicit trust anchor).
    static func pyhankoValidate(_ pdf: Data, trust: Data? = nil, extraArgs: [String] = []) async throws -> Result {
        try await withTempFile(pdf) { path in
            guard let trust else { return try await run("pyhanko", ["sign", "validate", "--pretty-print"] + extraArgs + [path]) }
            return try await withTempFile(trust) { trustPath in
                try await run("pyhanko", ["sign", "validate", "--pretty-print", "--trust", trustPath] + extraArgs + [path])
            }
        }
    }

    /// AdES-style validation (`pyhanko sign adesverify`) as of now. An explicit `--validation-time` makes it a
    /// point-in-time validation: nothing is fetched online, so revocation evidence can only come from the file's own /DSS.
    static func pyhankoAdESVerify(_ pdf: Data, trust: Data) async throws -> Result {
        try await withTempFile(pdf) { path in
            try await withTempFile(trust) { trustPath in
                let now = ISO8601DateFormatter().string(from: Date())
                return try await run("pyhanko", ["sign", "adesverify", "--pretty-print", "--validation-time", now,
                                           "--trust", trustPath, path])
            }
        }
    }
}
