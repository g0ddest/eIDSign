import CPKCS11
import Foundation

/// The parts of C-call handling that vendor drivers get wrong most often, kept free of
/// module state so they can be tested with scripted fakes.
enum PKCS11Calls {
    typealias SlotListCall = (UnsafeMutablePointer<CK_SLOT_ID>?, UnsafeMutablePointer<CK_ULONG>) -> CK_RV
    typealias FindCall = (UnsafeMutablePointer<CK_OBJECT_HANDLE>, CK_ULONG, UnsafeMutablePointer<CK_ULONG>) -> CK_RV

    /// Largest attribute value we accept; anything bigger is a driver bug.
    static let maxAttributeLength = 1 << 24

    static func check(_ function: String, _ rv: CK_RV) throws {
        guard rv != CKR_OK else { return }
        throw PKCS11ErrorMapping.error(rv: UInt(rv), function: function, tokenFlags: nil)
    }

    /// Two-call slot enumeration. The list can grow between the calls, in which case the
    /// second call reports CKR_BUFFER_TOO_SMALL and the whole sequence is repeated.
    static func slotIDs(attempts: Int = 3, _ call: SlotListCall) throws -> [CK_SLOT_ID] {
        var lastRV = CK_RV(CKR_BUFFER_TOO_SMALL)
        for _ in 0..<attempts {
            var count: CK_ULONG = 0
            try check("C_GetSlotList", call(nil, &count))
            guard count > 0 else { return [] }
            var capacity = count
            var ids = [CK_SLOT_ID](repeating: 0, count: Int(capacity))
            lastRV = ids.withUnsafeMutableBufferPointer { call($0.baseAddress, &capacity) }
            if lastRV == CKR_BUFFER_TOO_SMALL { continue }
            try check("C_GetSlotList", lastRV)
            return Array(ids.prefix(Int(min(capacity, count))))
        }
        throw PKCS11ErrorMapping.error(rv: UInt(lastRV), function: "C_GetSlotList", tokenFlags: nil)
    }

    /// Reads a find operation to its end. Only a batch of zero objects ends it; a short
    /// batch does not (drivers may return fewer objects than asked for while more remain).
    static func drainFind(batchSize: Int = 16, _ call: FindCall) throws -> [CK_OBJECT_HANDLE] {
        var found: [CK_OBJECT_HANDLE] = []
        while true {
            var batch = [CK_OBJECT_HANDLE](repeating: 0, count: batchSize)
            var returned: CK_ULONG = 0
            let rv = batch.withUnsafeMutableBufferPointer { call($0.baseAddress!, CK_ULONG(batchSize), &returned) }
            try check("C_FindObjects", rv)
            guard returned > 0 else { return found }
            guard let count = Int(exactly: returned), count <= batchSize else {
                throw SigningProviderError.pkcs11(function: "C_FindObjects", rv: UInt(CKR_GENERAL_ERROR))
            }
            found.append(contentsOf: batch.prefix(count))
        }
    }

    /// Validates a length reported by C_GetAttributeValue. CK_UNAVAILABLE_INFORMATION
    /// (all ones) and lengths that do not fit an Int are rejected without trapping.
    static func attributeLength(_ reported: CK_ULONG) throws -> Int {
        guard reported != CK_ULONG.max, let length = Int(exactly: reported), length <= maxAttributeLength else {
            throw SigningProviderError.pkcs11(function: "C_GetAttributeValue", rv: UInt(CKR_ATTRIBUTE_TYPE_INVALID))
        }
        return length
    }
}
