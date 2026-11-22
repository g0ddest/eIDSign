import CPKCS11
import Foundation
import Testing
@testable import EIDSignCore

@Suite struct PKCS11CallHelpersTests {
    private let bufferTooSmall = CK_RV(CKR_BUFFER_TOO_SMALL)

    @Test func slotListRetriesWhenSecondCallReportsBufferTooSmall() throws {
        var calls = 0
        let ids = try PKCS11Calls.slotIDs { buffer, count in
            calls += 1
            guard let buffer else {                       // size query
                count.pointee = calls == 1 ? 1 : 3        // a token appeared in between
                return CK_RV(CKR_OK)
            }
            if count.pointee < 3 { count.pointee = 3; return self.bufferTooSmall }
            for i in 0..<3 { buffer[i] = CK_SLOT_ID(10 + i) }
            count.pointee = 3
            return CK_RV(CKR_OK)
        }
        #expect(ids == [10, 11, 12])
        #expect(calls == 4)
    }

    @Test func slotListGivesUpAfterRepeatedBufferTooSmall() {
        #expect(throws: SigningProviderError.pkcs11(function: "C_GetSlotList", rv: UInt(CKR_BUFFER_TOO_SMALL))) {
            _ = try PKCS11Calls.slotIDs { buffer, count in
                if buffer == nil { count.pointee = 1; return CK_RV(CKR_OK) }
                return self.bufferTooSmall
            }
        }
    }

    @Test func slotListReturnsOnlyReportedCount() throws {
        let ids = try PKCS11Calls.slotIDs { buffer, count in
            if let buffer { buffer[0] = 7; count.pointee = 1 } else { count.pointee = 4 }
            return CK_RV(CKR_OK)
        }
        #expect(ids == [7])
    }

    /// A second reader with an unrecognized card, a slot that went away, or a device error must not hide the card in
    /// the other reader: every per-slot failure is skipped.
    @Test func oneUnreadableSlotDoesNotHideTheOthers() throws {
        var read: [CK_SLOT_ID] = []
        let slots = try PKCS11Calls.readSlots([1, 2, 3, 4, 5, 6]) { id -> CK_SLOT_ID in
            read.append(id)
            switch id {
            case 2: throw SigningProviderError.pkcs11(function: "C_GetTokenInfo", rv: 0xE1)   // CKR_TOKEN_NOT_RECOGNIZED
            case 3: throw SigningProviderError.pkcs11(function: "C_GetSlotInfo", rv: 0x03)    // CKR_SLOT_ID_INVALID
            case 4: throw SigningProviderError.tokenRemoved
            case 5: throw SigningProviderError.pkcs11(function: "C_GetSlotInfo", rv: 0x30)    // CKR_DEVICE_ERROR
            default: return id
            }
        }
        #expect(slots == [1, 6])
        #expect(read == [1, 2, 3, 4, 5, 6])
    }

    /// Only the slot list itself is fatal: without it nothing can be enumerated.
    @Test func slotListFailureStaysFatal() {
        #expect(throws: SigningProviderError.pkcs11(function: "C_GetSlotList", rv: 0x30)) {
            _ = try PKCS11Calls.slotIDs { _, _ in CK_RV(CKR_DEVICE_ERROR) }
        }
    }

    @Test func findLoopContinuesPastShortBatchesUntilZero() throws {
        // Batches of 2, 1 (short, but more follow), 0.
        var script: [[CK_OBJECT_HANDLE]] = [[1, 2], [3], []]
        let found = try PKCS11Calls.drainFind(batchSize: 2) { buffer, _, returned in
            let next = script.removeFirst()
            for (i, handle) in next.enumerated() { buffer[i] = handle }
            returned.pointee = CK_ULONG(next.count)
            return CK_RV(CKR_OK)
        }
        #expect(found == [1, 2, 3])
        #expect(script.isEmpty)
    }

    @Test func attributeLengthRejectsUnavailableAndHugeValues() throws {
        #expect(try PKCS11Calls.attributeLength(5) == 5)
        #expect(throws: SigningProviderError.self) {
            _ = try PKCS11Calls.attributeLength(CK_ULONG.max)
        }
        #expect(throws: SigningProviderError.self) {
            _ = try PKCS11Calls.attributeLength(CK_ULONG.max - 1)
        }
    }

    @Test func pinLengthFieldsAreReadAsReported() {
        #expect(PKCS11Calls.pinLength(4) == 4)
        #expect(PKCS11Calls.pinLength(0) == 0)
        #expect(PKCS11Calls.pinLength(CK_ULONG.max) == nil)                  // CK_UNAVAILABLE_INFORMATION
        #expect(PKCS11Calls.pinLength(CK_ULONG(Int.max) + 1) == nil)
    }

    @Test func signNeedsOneCallWhen1024BytesSuffice() throws {
        var capacities: [CK_ULONG] = []
        let signature = try PKCS11Calls.sign { buffer, length in
            capacities.append(length.pointee)
            for i in 0..<256 { buffer[i] = UInt8(truncatingIfNeeded: i) }
            length.pointee = 256
            return CK_RV(CKR_OK)
        }
        #expect(capacities == [1024])
        #expect(signature.count == 256)
        #expect(signature[255] == 255)
    }

    @Test func signRetriesOnceWithReportedSizeOnBufferTooSmall() throws {
        var capacities: [CK_ULONG] = []
        let signature = try PKCS11Calls.sign { buffer, length in
            capacities.append(length.pointee)
            if capacities.count == 1 { length.pointee = 2048; return self.bufferTooSmall }
            for i in 0..<2048 { buffer[i] = 7 }
            length.pointee = 2048
            return CK_RV(CKR_OK)
        }
        #expect(capacities == [1024, 2048])
        #expect(signature == [UInt8](repeating: 7, count: 2048))
    }

    @Test func signDoesNotRetryTwiceOrOnImplausibleSizes() {
        var calls = 0
        #expect(throws: SigningProviderError.pkcs11(function: "C_Sign", rv: UInt(CKR_BUFFER_TOO_SMALL))) {
            _ = try PKCS11Calls.sign { _, length in calls += 1; length.pointee = 2048; return self.bufferTooSmall }
        }
        #expect(calls == 2)

        var hugeCalls = 0
        #expect(throws: SigningProviderError.self) {
            _ = try PKCS11Calls.sign { _, length in hugeCalls += 1; length.pointee = CK_ULONG.max; return self.bufferTooSmall }
        }
        #expect(hugeCalls == 1)
    }

    @Test func signRejectsWrittenLengthBeyondBuffer() {
        #expect(throws: SigningProviderError.self) {
            _ = try PKCS11Calls.sign { _, length in length.pointee = 5000; return CK_RV(CKR_OK) }
        }
    }

    @Test func nullFunctionListEntryThrowsNotSupported() throws {
        let list = PKCS11LibraryRegistry.Functions.allocate(capacity: 1)
        defer { list.deallocate() }
        list.initialize(to: CK_FUNCTION_LIST())
        #expect(throws: SigningProviderError.pkcs11(function: "C_Login", rv: UInt(CKR_FUNCTION_NOT_SUPPORTED))) {
            _ = try PKCS11LibraryRegistry.function(list, "C_Login", \.C_Login)
        }
    }
}
