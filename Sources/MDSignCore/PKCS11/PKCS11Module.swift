import CPKCS11
import Foundation

/// One module's share of the process-wide library state; releases it on deinit.
private final class PKCS11Lease: @unchecked Sendable {
    let functions: UnsafeMutablePointer<CK_FUNCTION_LIST>
    private let path: String

    init(path: String) throws {
        let resolved = PKCS11LibraryRegistry.resolvedPath(path)
        do {
            functions = try PKCS11LibraryRegistry.shared.acquire(path: resolved)
        } catch SigningProviderError.driverLoadFailed {
            throw SigningProviderError.driverLoadFailed(path)
        }
        self.path = resolved
    }

    deinit { PKCS11LibraryRegistry.shared.release(path: path) }
}

public actor PKCS11Module {
    private let library: PKCS11Lease
    private var functions: UnsafeMutablePointer<CK_FUNCTION_LIST> { library.functions }

    /// Acquires the shared, initialized library (dlopen + C_GetFunctionList + C_Initialize).
    public init(libraryPath: String) throws {
        library = try PKCS11Lease(path: libraryPath)
    }

    public func slotsWithTokens() throws -> [PKCS11Slot] {
        var count: CK_ULONG = 0
        try check("C_GetSlotList", functions.pointee.C_GetSlotList!(CK_BBOOL(CK_TRUE), nil, &count))
        guard count > 0 else { return [] }
        var ids = [CK_SLOT_ID](repeating: 0, count: Int(count))
        try check("C_GetSlotList", functions.pointee.C_GetSlotList!(CK_BBOOL(CK_TRUE), &ids, &count))

        return try ids.prefix(Int(count)).map { slotID in
            var info = CK_SLOT_INFO()
            try check("C_GetSlotInfo", functions.pointee.C_GetSlotInfo!(slotID, &info))
            return PKCS11Slot(
                slotID: UInt(slotID),
                slotDescription: Self.string(from: &info.slotDescription),
                token: try tokenInfo(slot: UInt(slotID))
            )
        }
    }

    public func tokenInfo(slot: UInt) throws -> PKCS11TokenInfo {
        var info = CK_TOKEN_INFO()
        try check("C_GetTokenInfo", functions.pointee.C_GetTokenInfo!(CK_SLOT_ID(slot), &info))
        return PKCS11TokenInfo(
            label: Self.string(from: &info.label),
            manufacturer: Self.string(from: &info.manufacturerID),
            model: Self.string(from: &info.model),
            serial: Self.string(from: &info.serialNumber),
            flags: UInt(info.flags)
        )
    }

    public func certificates(slot: UInt) throws -> [PKCS11Certificate] {
        var session: CK_SESSION_HANDLE = 0
        try check("C_OpenSession", functions.pointee.C_OpenSession!(
            CK_SLOT_ID(slot), CK_FLAGS(CKF_SERIAL_SESSION), nil, nil, &session))
        defer { _ = functions.pointee.C_CloseSession!(session) }

        var objectClass = CK_OBJECT_CLASS(CKO_CERTIFICATE)
        var certType = CK_CERTIFICATE_TYPE(CKC_X_509)
        let objects: [CK_OBJECT_HANDLE] = try withUnsafeMutablePointer(to: &objectClass) { classPtr in
            try withUnsafeMutablePointer(to: &certType) { typePtr in
                var template = [
                    CK_ATTRIBUTE(type: CK_ATTRIBUTE_TYPE(CKA_CLASS), pValue: classPtr,
                                 ulValueLen: CK_ULONG(MemoryLayout<CK_OBJECT_CLASS>.size)),
                    CK_ATTRIBUTE(type: CK_ATTRIBUTE_TYPE(CKA_CERTIFICATE_TYPE), pValue: typePtr,
                                 ulValueLen: CK_ULONG(MemoryLayout<CK_CERTIFICATE_TYPE>.size)),
                ]
                try check("C_FindObjectsInit", functions.pointee.C_FindObjectsInit!(
                    session, &template, CK_ULONG(template.count)))
                defer { _ = functions.pointee.C_FindObjectsFinal!(session) }

                var found: [CK_OBJECT_HANDLE] = []
                let batchSize = 16
                while true {
                    var batch = [CK_OBJECT_HANDLE](repeating: 0, count: batchSize)
                    var returned: CK_ULONG = 0
                    try check("C_FindObjects", functions.pointee.C_FindObjects!(
                        session, &batch, CK_ULONG(batchSize), &returned))
                    found.append(contentsOf: batch.prefix(Int(returned)))
                    if Int(returned) < batchSize { break }
                }
                return found
            }
        }

        return try objects.map { object in
            PKCS11Certificate(
                id: try attribute(session, object, CK_ATTRIBUTE_TYPE(CKA_ID)),
                label: String(decoding: try attribute(session, object, CK_ATTRIBUTE_TYPE(CKA_LABEL)), as: UTF8.self),
                der: try attribute(session, object, CK_ATTRIBUTE_TYPE(CKA_VALUE))
            )
        }
    }

    // MARK: - Helpers

    private func attribute(
        _ session: CK_SESSION_HANDLE, _ object: CK_OBJECT_HANDLE, _ type: CK_ATTRIBUTE_TYPE
    ) throws -> Data {
        var probe = CK_ATTRIBUTE(type: type, pValue: nil, ulValueLen: 0)
        try check("C_GetAttributeValue", functions.pointee.C_GetAttributeValue!(session, object, &probe, 1))
        let length = Int(probe.ulValueLen)
        guard length > 0 else { return Data() }
        var buffer = [UInt8](repeating: 0, count: length)
        try buffer.withUnsafeMutableBytes { raw in
            var attr = CK_ATTRIBUTE(type: type, pValue: raw.baseAddress, ulValueLen: CK_ULONG(length))
            try check("C_GetAttributeValue", functions.pointee.C_GetAttributeValue!(session, object, &attr, 1))
        }
        return Data(buffer)
    }

    private func check(_ function: String, _ rv: CK_RV) throws {
        guard rv != CKR_OK else { return }
        switch rv {
        case CKR_TOKEN_NOT_PRESENT, CKR_DEVICE_REMOVED:
            throw SigningProviderError.tokenRemoved
        default:
            throw SigningProviderError.pkcs11(function: function, rv: UInt(rv))
        }
    }

    /// Converts a fixed-size, space-padded CK_UTF8CHAR array to a trimmed String.
    private static func string<T>(from field: inout T) -> String {
        withUnsafeBytes(of: &field) { raw in
            var bytes = Array(raw)
            while let last = bytes.last, last == 0x20 || last == 0 { bytes.removeLast() }
            return String(decoding: bytes, as: UTF8.self)
        }
    }
}
