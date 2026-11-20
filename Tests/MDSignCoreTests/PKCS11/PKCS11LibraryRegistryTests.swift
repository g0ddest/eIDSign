import CPKCS11
import Foundation
import Testing
@testable import MDSignCore

@Suite struct PKCS11LibraryRegistryTests {
    final class Recorder: @unchecked Sendable {
        private let lock = NSLock()
        private var events: [String] = []
        func add(_ event: String) { lock.lock(); events.append(event); lock.unlock() }
        var all: [String] { lock.lock(); defer { lock.unlock() }; return events }
    }

    @Test func finalizesOnlyWhenLastReferenceIsReleased() throws {
        let recorder = Recorder()
        let fake = UnsafeMutablePointer<CK_FUNCTION_LIST>.allocate(capacity: 1)
        defer { fake.deallocate() }
        let registry = PKCS11LibraryRegistry(
            load: { path in recorder.add("load \(path)"); return fake },
            finalize: { _ in recorder.add("finalize") }
        )

        let first = try registry.acquire(path: "/lib/a")
        let second = try registry.acquire(path: "/lib/a")
        #expect(first == second)
        #expect(recorder.all == ["load /lib/a"])

        registry.release(path: "/lib/a")
        #expect(recorder.all == ["load /lib/a"])

        registry.release(path: "/lib/a")
        #expect(recorder.all == ["load /lib/a", "finalize"])

        _ = try registry.acquire(path: "/lib/a")
        #expect(recorder.all == ["load /lib/a", "finalize", "load /lib/a"])
    }

    @Test func differentPathsAreIndependent() throws {
        let recorder = Recorder()
        let fake = UnsafeMutablePointer<CK_FUNCTION_LIST>.allocate(capacity: 1)
        defer { fake.deallocate() }
        let registry = PKCS11LibraryRegistry(
            load: { path in recorder.add("load \(path)"); return fake },
            finalize: { _ in recorder.add("finalize") }
        )
        _ = try registry.acquire(path: "/lib/a")
        _ = try registry.acquire(path: "/lib/b")
        registry.release(path: "/lib/a")
        #expect(recorder.all == ["load /lib/a", "load /lib/b", "finalize"])
    }

    @Test func failedLoadLeavesNoEntry() {
        let registry = PKCS11LibraryRegistry(
            load: { path in throw SigningProviderError.driverLoadFailed(path) },
            finalize: { _ in }
        )
        #expect(throws: SigningProviderError.driverLoadFailed("/lib/x")) {
            _ = try registry.acquire(path: "/lib/x")
        }
    }
}
