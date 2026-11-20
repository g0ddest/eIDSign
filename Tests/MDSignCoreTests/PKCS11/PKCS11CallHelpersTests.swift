import CPKCS11
import Foundation
import Testing
@testable import MDSignCore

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
}
