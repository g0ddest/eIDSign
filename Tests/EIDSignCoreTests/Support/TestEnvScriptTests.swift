import Foundation
import Testing

/// `scripts/test-env.sh`, run against its own state directory (`EIDSIGN_TEST_ENV_STATE`), never the real one.
@Suite struct TestEnvScriptTests {
    private static let script = TestEnv.repoRoot.appendingPathComponent("scripts/test-env.sh").path

    /// A stale pid file may name a PID the system has since given to an unrelated process: `down` must not signal it.
    @Test(.enabled(if: TestEnv.integration)) func downSparesAProcessThatReusedAStalePID() async throws {
        let state = FileManager.default.temporaryDirectory.appendingPathComponent("eidsign-env-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: state) }
        let unrelated = Process()
        unrelated.executableURL = URL(fileURLWithPath: "/bin/sleep")
        unrelated.arguments = ["60"]
        try unrelated.run()
        defer { if unrelated.isRunning { unrelated.terminate() } }
        for name in ["pki", "ocsp", "tsa"] {
            try Data("\(unrelated.processIdentifier)\n".utf8).write(to: state.appendingPathComponent("\(name).pid"))
        }
        let env = ["EIDSIGN_TEST_ENV_STATE": state.path]

        let status = try await ExternalTools.run("bash", [Self.script, "status"], env: env)
        #expect(status.stdout.contains("pki: stopped"), Comment(rawValue: status.stdout))
        let down = try await ExternalTools.run("bash", [Self.script, "down"], env: env)
        #expect(down.status == 0, Comment(rawValue: down.stdout + down.stderr))
        try await Task.sleep(for: .milliseconds(300))
        #expect(unrelated.isRunning, "test-env.sh down signalled an unrelated process")
        #expect(try FileManager.default.contentsOfDirectory(atPath: state.path).isEmpty, "stale pid files stay")
    }
}
