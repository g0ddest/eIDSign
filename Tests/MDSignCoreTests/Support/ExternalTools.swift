import Foundation

/// Thin wrappers over external CLI tools; used only by integration tests (`MDSIGN_INTEGRATION=1`).
enum ExternalTools {
    struct Result {
        var status: Int32
        var stdout: String
        var stderr: String
    }

    static func run(_ tool: String, _ args: [String], stdin: Data? = nil, env: [String: String] = [:]) throws -> Result {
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
        try process.run()

        // Drain both pipes concurrently so a chatty tool cannot block on a full pipe buffer.
        final class Box: @unchecked Sendable { var out = Data(); var err = Data() }
        let box = Box()
        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global().async { box.out = outPipe.fileHandleForReading.readDataToEndOfFile(); group.leave() }
        group.enter()
        DispatchQueue.global().async { box.err = errPipe.fileHandleForReading.readDataToEndOfFile(); group.leave() }
        if let stdin { try? inPipe.fileHandleForWriting.write(contentsOf: stdin) }
        try? inPipe.fileHandleForWriting.close()
        process.waitUntilExit()
        group.wait()
        return Result(status: process.terminationStatus,
                      stdout: String(decoding: box.out, as: UTF8.self),
                      stderr: String(decoding: box.err, as: UTF8.self))
    }

    private static func withTempFile<T>(_ data: Data, _ body: (String) throws -> T) throws -> T {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("mdsign-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("in.pdf")
        try data.write(to: url)
        return try body(url.path)
    }

    static func qpdfCheck(_ pdf: Data) throws -> Result {
        try withTempFile(pdf) { try run("qpdf", ["--check", $0]) }
    }

    static func pdfsig(_ pdf: Data) throws -> Result {
        try withTempFile(pdf) { try run("pdfsig", [$0]) }
    }

    /// `trust`: PEM or DER certificate (or nil for no explicit trust anchor).
    static func pyhankoValidate(_ pdf: Data, trust: Data? = nil, extraArgs: [String] = []) throws -> Result {
        try withTempFile(pdf) { path in
            guard let trust else { return try run("pyhanko", ["sign", "validate", "--pretty-print"] + extraArgs + [path]) }
            return try withTempFile(trust) { trustPath in
                try run("pyhanko", ["sign", "validate", "--pretty-print", "--trust", trustPath] + extraArgs + [path])
            }
        }
    }

    /// AdES-style validation (`pyhanko sign adesverify`) as of now. An explicit `--validation-time` makes it a
    /// point-in-time validation: nothing is fetched online, so revocation evidence can only come from the file's own /DSS.
    static func pyhankoAdESVerify(_ pdf: Data, trust: Data) throws -> Result {
        try withTempFile(pdf) { path in
            try withTempFile(trust) { trustPath in
                let now = ISO8601DateFormatter().string(from: Date())
                return try run("pyhanko", ["sign", "adesverify", "--pretty-print", "--validation-time", now,
                                           "--trust", trustPath, path])
            }
        }
    }
}
