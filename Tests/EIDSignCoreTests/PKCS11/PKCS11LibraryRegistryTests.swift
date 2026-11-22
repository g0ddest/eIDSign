import CPKCS11
import Foundation
import Testing
@testable import EIDSignCore

@Suite struct PKCS11LibraryRegistryTests {
    typealias Functions = PKCS11LibraryRegistry.Functions

    final class Recorder: @unchecked Sendable {
        private let lock = NSLock()
        private var events: [String] = []
        private var pointers: [String: Functions] = [:]
        private var failing: Set<String> = []

        func add(_ event: String) { lock.lock(); events.append(event); lock.unlock() }
        var all: [String] { lock.lock(); defer { lock.unlock() }; return events }
        func setFailing(_ path: String, _ value: Bool) {
            lock.lock(); defer { lock.unlock() }
            if value { failing.insert(path) } else { failing.remove(path) }
        }
        func isFailing(_ path: String) -> Bool { lock.lock(); defer { lock.unlock() }; return failing.contains(path) }

        /// A distinct fake CK_FUNCTION_LIST pointer per path.
        func pointer(for path: String) -> Functions {
            lock.lock(); defer { lock.unlock() }
            if let existing = pointers[path] { return existing }
            let fresh = Functions.allocate(capacity: 1)
            pointers[path] = fresh
            return fresh
        }
        func path(of pointer: Functions) -> String {
            lock.lock(); defer { lock.unlock() }
            return pointers.first { $0.value == pointer }?.key ?? "?"
        }
        deinit { pointers.values.forEach { $0.deallocate() } }
    }

    private func makeRegistry(_ recorder: Recorder) -> PKCS11LibraryRegistry {
        PKCS11LibraryRegistry(
            load: { path in
                recorder.add("load \(path)")
                if recorder.isFailing(path) { throw SigningProviderError.driverLoadFailed(path) }
                return recorder.pointer(for: path)
            },
            finalize: { functions in recorder.add("finalize \(recorder.path(of: functions))") }
        )
    }

    @Test func finalizesOnlyWhenLastReferenceIsReleased() throws {
        let recorder = Recorder()
        let registry = makeRegistry(recorder)

        let first = try registry.acquire(path: "/lib/a")
        let second = try registry.acquire(path: "/lib/a")
        #expect(first == second)
        #expect(recorder.all == ["load /lib/a"])

        registry.release(path: "/lib/a")
        #expect(recorder.all == ["load /lib/a"])

        registry.release(path: "/lib/a")
        #expect(recorder.all == ["load /lib/a", "finalize /lib/a"])

        _ = try registry.acquire(path: "/lib/a")
        #expect(recorder.all == ["load /lib/a", "finalize /lib/a", "load /lib/a"])
    }

    @Test func differentPathsAreIndependent() throws {
        let recorder = Recorder()
        let registry = makeRegistry(recorder)
        let a = try registry.acquire(path: "/lib/a")
        let b = try registry.acquire(path: "/lib/b")
        #expect(a != b)
        registry.release(path: "/lib/a")
        #expect(recorder.all == ["load /lib/a", "load /lib/b", "finalize /lib/a"])
        registry.release(path: "/lib/b")
        #expect(recorder.all.last == "finalize /lib/b")
    }

    @Test func failedLoadLeavesNoEntry() throws {
        let recorder = Recorder()
        let registry = makeRegistry(recorder)
        recorder.setFailing("/lib/x", true)
        #expect(throws: SigningProviderError.driverLoadFailed("/lib/x")) {
            _ = try registry.acquire(path: "/lib/x")
        }
        #expect(recorder.all == ["load /lib/x"])

        // a later acquire loads again instead of reusing a phantom entry ...
        recorder.setFailing("/lib/x", false)
        _ = try registry.acquire(path: "/lib/x")
        #expect(recorder.all == ["load /lib/x", "load /lib/x"])

        // ... and the failed attempt left no extra reference: one release finalizes
        // (releasing after a failed acquire is a programming error and asserts).
        registry.release(path: "/lib/x")
        #expect(recorder.all == ["load /lib/x", "load /lib/x", "finalize /lib/x"])
    }

    @Test func twoSpellingsOfOnePathShareAnEntry() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("eidsign-reg-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let target = dir.appendingPathComponent("lib.dylib")
        let link = dir.appendingPathComponent("link.dylib")
        try Data().write(to: target)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)

        let recorder = Recorder()
        let registry = makeRegistry(recorder)
        let viaLink = try registry.acquire(path: link.path)
        let viaTarget = try registry.acquire(path: target.path)
        #expect(viaLink == viaTarget)
        #expect(recorder.all == ["load \(link.path)"])   // loaded once, via the caller's spelling

        registry.release(path: target.path)
        #expect(recorder.all.count == 1)
        registry.release(path: link.path)
        #expect(recorder.all.count == 2)
        #expect(recorder.all[1].hasPrefix("finalize"))
    }
}
