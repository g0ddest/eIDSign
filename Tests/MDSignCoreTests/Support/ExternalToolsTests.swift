import Foundation
import Testing

/// The runner behind every integration test must never deadlock, whatever the child does.
@Suite struct ExternalToolsTests {
    @Test func childWritingMoreThanThePipeBufferOnBothStreamsCompletes() async throws {
        let r = try await ExternalTools.run("sh", ["-c", "head -c 3000000 /dev/zero >&2; head -c 3000000 /dev/zero"])
        #expect(r.status == 0)
        #expect(r.stdout.utf8.count == 3_000_000)
        #expect(r.stderr.utf8.count == 3_000_000)
    }

    @Test func childExitingBeforeReadingStdinDoesNotKillTheTestProcess() async throws {
        let r = try await ExternalTools.run("true", [], stdin: Data(repeating: 0x41, count: 1 << 20))
        #expect(r.status == 0)
    }

    @Test func manyConcurrentRunsComplete() async throws {
        let payload = Data((0..<200_000).map { UInt8($0 % 251) })
        try await withThrowingTaskGroup(of: Bool.self) { group in
            for i in 0..<32 {
                group.addTask {
                    // `cat` echoes stdin while we are still writing it: needs concurrent drain and feed.
                    let r = try await ExternalTools.run("sh", ["-c", i % 2 == 0 ? "cat" : "cat; head -c 100000 /dev/zero >&2"],
                                                        stdin: payload)
                    return r.status == 0 && Data(r.stdout.utf8).count >= payload.count / 2   // stdout is lossy-decoded text
                }
            }
            for try await ok in group { #expect(ok) }
        }
    }

    @Test func runawayChildIsKilledAndReported() async throws {
        let started = Date()
        await #expect(throws: ExternalTools.ToolError.self) {
            _ = try await ExternalTools.run("sleep", ["60"], timeout: 1)
        }
        #expect(Date().timeIntervalSince(started) < 20)
    }
}
