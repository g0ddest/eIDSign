import CPKCS11
import Foundation
import os

let pkcs11Log = Logger(subsystem: "md.eidsign", category: "pkcs11")

func pkcs11Hex(_ rv: CK_RV) -> String { "0x" + String(UInt(rv), radix: 16, uppercase: true) }

extension SigningProviderError {
    /// Function and return code (or the error kind) for public logs: no PIN, path or certificate content.
    var logDescription: String {
        switch self {
        case .pkcs11(let function, let rv): "\(function) rv=0x\(String(rv, radix: 16, uppercase: true))"
        case .driverLoadFailed: "driverLoadFailed"
        case .pinIncorrect: "pinIncorrect"
        case .pinInvalid: "pinInvalid"
        case .pinLengthOutOfRange: "pinLengthOutOfRange"
        case .pinLocked: "pinLocked"
        case .tokenRemoved: "tokenRemoved"
        case .keyNotFound: "keyNotFound"
        case .userCancelled: "userCancelled"
        case .unsupportedKey: "unsupportedKey"
        case .keychain(let status): "keychain status=\(status)"
        }
    }
}

/// The parts of C-call handling that vendor drivers get wrong most often, kept free of
/// module state so they can be tested with scripted fakes.
enum PKCS11Calls {
    typealias SlotListCall = (UnsafeMutablePointer<CK_SLOT_ID>?, UnsafeMutablePointer<CK_ULONG>) -> CK_RV
    typealias FindCall = (UnsafeMutablePointer<CK_OBJECT_HANDLE>, CK_ULONG, UnsafeMutablePointer<CK_ULONG>) -> CK_RV

    /// Largest attribute value we accept; anything bigger is a driver bug.
    static let maxAttributeLength = 1 << 24

    static func check(_ function: String, _ rv: CK_RV) throws {
        guard rv != CKR_OK else { return }
        pkcs11Log.info("\(function, privacy: .public) failed rv=\(pkcs11Hex(rv), privacy: .public)")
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

    /// Reads every listed slot with `read`. A slot that cannot be read (token removed meanwhile, unrecognized card,
    /// invalid slot id, device error, ...) is logged and skipped, so one bad reader never hides the others; only the
    /// slot list itself (`slotIDs`) is fatal.
    static func readSlots<Slot>(_ ids: [CK_SLOT_ID], _ read: (CK_SLOT_ID) throws -> Slot) throws -> [Slot] {
        var slots: [Slot] = []
        for id in ids {
            do {
                slots.append(try read(id))
            } catch let error as SigningProviderError {
                pkcs11Log.info("slot \(UInt(id), privacy: .public) skipped: \(error.logDescription, privacy: .public)")
            }
        }
        return slots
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
            pkcs11Log.info("C_GetAttributeValue reported an unusable length")
            throw SigningProviderError.pkcs11(function: "C_GetAttributeValue", rv: UInt(CKR_ATTRIBUTE_TYPE_INVALID))
        }
        return length
    }

    /// A CK_TOKEN_INFO PIN length field as reported; CK_UNAVAILABLE_INFORMATION (all ones) and values that do not fit
    /// an Int read as nil.
    static func pinLength(_ value: CK_ULONG) -> Int? {
        guard value != CK_ULONG.max else { return nil }
        return Int(exactly: value)
    }

    static let initialSignatureCapacity = 1024
    static let maxSignatureCapacity = 1 << 16

    typealias SignCall = (UnsafeMutablePointer<UInt8>, UnsafeMutablePointer<CK_ULONG>) -> CK_RV

    /// One C_Sign call into a 1024-byte buffer. Only if the driver answers
    /// CKR_BUFFER_TOO_SMALL (the operation stays active) is it called once more, with the
    /// size the driver reported. No NULL size query: it is the least-exercised driver path
    /// and may consume the authorization of a CKA_ALWAYS_AUTHENTICATE key.
    static func sign(_ call: SignCall) throws -> [UInt8] {
        var capacity = initialSignatureCapacity
        var buffer = [UInt8](repeating: 0, count: capacity)
        var length = CK_ULONG(capacity)
        var rv = buffer.withUnsafeMutableBufferPointer { call($0.baseAddress!, &length) }
        pkcs11Log.info("C_Sign rv=\(pkcs11Hex(rv), privacy: .public)")
        if rv == CKR_BUFFER_TOO_SMALL {
            guard let needed = Int(exactly: length), needed > 0, needed <= maxSignatureCapacity else {
                pkcs11Log.info("C_Sign reported an implausible signature length")
                throw SigningProviderError.pkcs11(function: "C_Sign", rv: PKCS11ErrorMapping.signatureLenRange)
            }
            capacity = needed
            buffer = [UInt8](repeating: 0, count: capacity)
            length = CK_ULONG(capacity)
            rv = buffer.withUnsafeMutableBufferPointer { call($0.baseAddress!, &length) }
            pkcs11Log.info("C_Sign (retry, capacity \(capacity)) rv=\(pkcs11Hex(rv), privacy: .public)")
        }
        try check("C_Sign", rv)
        guard let written = Int(exactly: length), written <= capacity else {
            throw SigningProviderError.pkcs11(function: "C_Sign", rv: PKCS11ErrorMapping.signatureLenRange)
        }
        return Array(buffer.prefix(written))
    }
}
