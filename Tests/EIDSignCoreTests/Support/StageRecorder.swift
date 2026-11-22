import Foundation
@testable import EIDSignCore

/// Collects the stages a signing run reports; the callback is synchronous and thread-safe.
final class StageRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var stages: [SigningStage] = []

    var record: SigningProgress {
        { [self] stage in
            lock.lock(); defer { lock.unlock() }
            stages.append(stage)
        }
    }

    var all: [SigningStage] {
        lock.lock(); defer { lock.unlock() }
        return stages
    }
}
