import CPKCS11
import Foundation
import os

/// One module's share of the process-wide library state; releases it on deinit.
private final class PKCS11Lease: @unchecked Sendable {
    let functions: UnsafeMutablePointer<CK_FUNCTION_LIST>
    private let path: String

    init(path: String) throws {
        // The registry loads the caller's spelling of the path (so bare names still go
        // through dyld's search) and keys its entries by the resolved path.
        functions = try PKCS11LibraryRegistry.shared.acquire(path: path)
        self.path = path
    }

    deinit { PKCS11LibraryRegistry.shared.release(path: path) }
}

public enum PKCS11Mechanism: Sendable {
    case rsaPKCS
    case ecdsa

    var ckm: CK_MECHANISM_TYPE {
        switch self {
        case .rsaPKCS: CK_MECHANISM_TYPE(CKM_RSA_PKCS)
        case .ecdsa: CK_MECHANISM_TYPE(CKM_ECDSA)
        }
    }

    var logName: String {
        switch self {
        case .rsaPKCS: "CKM_RSA_PKCS"
        case .ecdsa: "CKM_ECDSA"
        }
    }
}

/// Test seam; `PKCS11Module` conforms.
protocol PKCS11Backend: Sendable {
    func slotsWithTokens() async throws -> [PKCS11Slot]
    func tokenInfo(slot: UInt) async throws -> PKCS11TokenInfo
    func certificates(slot: UInt) async throws -> [PKCS11Certificate]
    func sign(slot: UInt, keyID: Data, mechanism: PKCS11Mechanism, data: Data, pin: [UInt8]) async throws -> Data
}

private let log = Logger(subsystem: "md.mdsign", category: "pkcs11")

public actor PKCS11Module: PKCS11Backend {
    private let library: PKCS11Lease
    private var functions: UnsafeMutablePointer<CK_FUNCTION_LIST> { library.functions }

    /// Acquires the shared, initialized library (dlopen + C_GetFunctionList + C_Initialize).
    public init(libraryPath: String) throws {
        library = try PKCS11Lease(path: libraryPath)
    }

    public func slotsWithTokens() throws -> [PKCS11Slot] {
        let getSlotList = try fn("C_GetSlotList", \.C_GetSlotList)
        let getSlotInfo = try fn("C_GetSlotInfo", \.C_GetSlotInfo)
        let ids = try PKCS11Calls.slotIDs { buffer, count in getSlotList(CK_BBOOL(CK_TRUE), buffer, count) }

        var slots: [PKCS11Slot] = []
        for slotID in ids {
            do {
                var info = CK_SLOT_INFO()
                try PKCS11Calls.check("C_GetSlotInfo", getSlotInfo(slotID, &info))
                slots.append(PKCS11Slot(
                    slotID: UInt(slotID),
                    slotDescription: Self.string(from: &info.slotDescription),
                    token: try tokenInfo(slot: UInt(slotID))
                ))
            } catch SigningProviderError.tokenRemoved {
                // The token vanished between listing and reading it; it is simply not there.
                log.info("slot \(UInt(slotID), privacy: .public) skipped: token removed during enumeration")
            }
        }
        return slots
    }

    public func tokenInfo(slot: UInt) throws -> PKCS11TokenInfo {
        let getTokenInfo = try fn("C_GetTokenInfo", \.C_GetTokenInfo)
        var info = CK_TOKEN_INFO()
        try PKCS11Calls.check("C_GetTokenInfo", getTokenInfo(CK_SLOT_ID(slot), &info))
        return PKCS11TokenInfo(
            label: Self.string(from: &info.label),
            manufacturer: Self.string(from: &info.manufacturerID),
            model: Self.string(from: &info.model),
            serial: Self.string(from: &info.serialNumber),
            flags: UInt(info.flags)
        )
    }

    public func certificates(slot: UInt) throws -> [PKCS11Certificate] {
        let openSession = try fn("C_OpenSession", \.C_OpenSession)
        let closeSession = try fn("C_CloseSession", \.C_CloseSession)
        var session: CK_SESSION_HANDLE = 0
        try PKCS11Calls.check("C_OpenSession", openSession(
            CK_SLOT_ID(slot), CK_FLAGS(CKF_SERIAL_SESSION), nil, nil, &session))
        defer { _ = closeSession(session) }

        let objects = try findObjects(session, [
            (CK_ATTRIBUTE_TYPE(CKA_CLASS), Self.bytes(CK_OBJECT_CLASS(CKO_CERTIFICATE))),
            (CK_ATTRIBUTE_TYPE(CKA_CERTIFICATE_TYPE), Self.bytes(CK_CERTIFICATE_TYPE(CKC_X_509))),
        ])
        return try objects.map { object in
            PKCS11Certificate(
                // id and label are optional on some cards; only the value is required
                id: (try? attribute(session, object, CK_ATTRIBUTE_TYPE(CKA_ID))) ?? Data(),
                label: String(decoding: (try? attribute(session, object, CK_ATTRIBUTE_TYPE(CKA_LABEL))) ?? Data(),
                              as: UTF8.self),
                der: try attribute(session, object, CK_ATTRIBUTE_TYPE(CKA_VALUE))
            )
        }
    }

    /// Signs `data` with the private key `keyID`. Nothing about the PIN, the data or the
    /// signature is ever logged; the caller owns (and zeroes) its PIN buffer.
    public func sign(slot: UInt, keyID: Data, mechanism: PKCS11Mechanism, data: Data, pin: [UInt8]) throws -> Data {
        let openSession = try fn("C_OpenSession", \.C_OpenSession)
        let closeSession = try fn("C_CloseSession", \.C_CloseSession)
        let signInit = try fn("C_SignInit", \.C_SignInit)
        let signCall = try fn("C_Sign", \.C_Sign)
        let logout = functions.pointee.C_Logout

        var session: CK_SESSION_HANDLE = 0
        let openRV = openSession(CK_SLOT_ID(slot), CK_FLAGS(CKF_SERIAL_SESSION), nil, nil, &session)
        // Read-only on purpose: login, key search and signing are all valid in an R/O
        // session, while R/W sessions can be refused by write-protected eID tokens.
        log.info("C_OpenSession flags=CKF_SERIAL_SESSION (read-only) rv=\(Self.hex(openRV), privacy: .public)")
        try Self.fail("C_OpenSession", openRV)

        var weLoggedIn = false
        defer {
            if weLoggedIn, let logout {
                let rv = logout(session)
                log.info("C_Logout rv=\(Self.hex(rv), privacy: .public)")
            }
            let rv = closeSession(session)
            log.info("C_CloseSession rv=\(Self.hex(rv), privacy: .public)")
        }

        let userRV = try login(session, slot: slot, userType: CK_USER_TYPE(CKU_USER), name: "CKU_USER", pin: pin)
        weLoggedIn = userRV == CKR_OK

        let key = try findPrivateKey(session, keyID: keyID)

        let alwaysAuthenticate = (try? attribute(session, key, CK_ATTRIBUTE_TYPE(CKA_ALWAYS_AUTHENTICATE)))
            .map { $0.contains { $0 != 0 } }
        log.info("CKA_ALWAYS_AUTHENTICATE=\(alwaysAuthenticate.map { $0 ? "true" : "false" } ?? "unreadable", privacy: .public)")

        var cMechanism = CK_MECHANISM(mechanism: mechanism.ckm, pParameter: nil, ulParameterLen: 0)
        log.info("C_SignInit mechanism=\(mechanism.logName, privacy: .public)")
        let initRV = signInit(session, &cMechanism, key)
        log.info("C_SignInit rv=\(Self.hex(initRV), privacy: .public)")
        try Self.fail("C_SignInit", initRV)

        if alwaysAuthenticate == true {
            _ = try login(session, slot: slot, userType: CK_USER_TYPE(CKU_CONTEXT_SPECIFIC),
                          name: "CKU_CONTEXT_SPECIFIC", pin: pin)
        }

        var input = [UInt8](data)
        var length: CK_ULONG = 0
        let sizeRV = input.withUnsafeMutableBufferPointer {
            signCall(session, $0.baseAddress, CK_ULONG($0.count), nil, &length)
        }
        log.info("C_Sign(size query) rv=\(Self.hex(sizeRV), privacy: .public)")
        try Self.fail("C_Sign", sizeRV)
        guard let capacity = Int(exactly: length), capacity > 0, capacity <= 1 << 16 else {
            log.info("C_Sign reported an implausible signature length")
            throw SigningProviderError.pkcs11(function: "C_Sign", rv: PKCS11ErrorMapping.signatureLenRange)
        }
        var output = [UInt8](repeating: 0, count: capacity)
        let signRV = input.withUnsafeMutableBufferPointer { inBuf in
            output.withUnsafeMutableBufferPointer { outBuf in
                signCall(session, inBuf.baseAddress, CK_ULONG(inBuf.count), outBuf.baseAddress, &length)
            }
        }
        log.info("C_Sign rv=\(Self.hex(signRV), privacy: .public)")
        try Self.fail("C_Sign", signRV)
        guard let written = Int(exactly: length), written <= capacity else {
            throw SigningProviderError.pkcs11(function: "C_Sign", rv: PKCS11ErrorMapping.signatureLenRange)
        }
        return Data(output.prefix(written))
    }

    // MARK: - Helpers

    private func fn<T>(_ name: String, _ entry: KeyPath<CK_FUNCTION_LIST, T?>) throws -> T {
        try PKCS11LibraryRegistry.function(functions, name, entry)
    }

    /// C_Login; CKR_USER_ALREADY_LOGGED_IN counts as success. On failure the token flags
    /// are re-read so the error says how many PIN attempts remain.
    @discardableResult
    private func login(
        _ session: CK_SESSION_HANDLE, slot: UInt, userType: CK_USER_TYPE, name: String, pin: [UInt8]
    ) throws -> CK_RV {
        let loginCall = try fn("C_Login", \.C_Login)
        let rv = pin.withUnsafeBufferPointer { buffer in
            loginCall(session, userType, UnsafeMutablePointer(mutating: buffer.baseAddress), CK_ULONG(buffer.count))
        }
        log.info("C_Login(\(name, privacy: .public)) rv=\(Self.hex(rv), privacy: .public)")
        if rv == CKR_OK || rv == CKR_USER_ALREADY_LOGGED_IN { return rv }
        let flags = try? tokenInfo(slot: slot).flags
        throw PKCS11ErrorMapping.error(rv: UInt(rv), function: "C_Login", tokenFlags: flags)
    }

    /// CKA_ID match first; if the driver stores no usable id and the token holds exactly
    /// one private key, that key.
    private func findPrivateKey(_ session: CK_SESSION_HANDLE, keyID: Data) throws -> CK_OBJECT_HANDLE {
        let classAttribute = (CK_ATTRIBUTE_TYPE(CKA_CLASS), Self.bytes(CK_OBJECT_CLASS(CKO_PRIVATE_KEY)))
        let byID = try findObjects(session, [classAttribute, (CK_ATTRIBUTE_TYPE(CKA_ID), [UInt8](keyID))])
        if let first = byID.first {
            log.info("key lookup: by CKA_ID, matches=\(byID.count)")
            return first
        }
        let all = try findObjects(session, [classAttribute])
        guard all.count == 1, let only = all.first else {
            log.info("key lookup: CKA_ID not found, private keys on token=\(all.count); giving up")
            throw SigningProviderError.keyNotFound
        }
        log.info("key lookup: CKA_ID not found, using the single private key on the token")
        return only
    }

    private func findObjects(
        _ session: CK_SESSION_HANDLE, _ template: [(CK_ATTRIBUTE_TYPE, [UInt8])]
    ) throws -> [CK_OBJECT_HANDLE] {
        let findInit = try fn("C_FindObjectsInit", \.C_FindObjectsInit)
        let find = try fn("C_FindObjects", \.C_FindObjects)
        let findFinal = try fn("C_FindObjectsFinal", \.C_FindObjectsFinal)

        // Attribute values must stay at stable addresses for the duration of the search.
        let storage = template.map { _, bytes -> UnsafeMutableRawPointer in
            let pointer = UnsafeMutableRawPointer.allocate(byteCount: max(bytes.count, 1), alignment: 8)
            bytes.withUnsafeBytes { raw in
                if let base = raw.baseAddress { pointer.copyMemory(from: base, byteCount: bytes.count) }
            }
            return pointer
        }
        defer { storage.forEach { $0.deallocate() } }
        var attributes = zip(template, storage).map { entry, pointer in
            CK_ATTRIBUTE(type: entry.0, pValue: pointer, ulValueLen: CK_ULONG(entry.1.count))
        }

        try PKCS11Calls.check("C_FindObjectsInit", findInit(session, &attributes, CK_ULONG(attributes.count)))
        defer { _ = findFinal(session) }
        return try PKCS11Calls.drainFind { buffer, count, returned in find(session, buffer, count, returned) }
    }

    private func attribute(
        _ session: CK_SESSION_HANDLE, _ object: CK_OBJECT_HANDLE, _ type: CK_ATTRIBUTE_TYPE
    ) throws -> Data {
        let getAttribute = try fn("C_GetAttributeValue", \.C_GetAttributeValue)
        var probe = CK_ATTRIBUTE(type: type, pValue: nil, ulValueLen: 0)
        try PKCS11Calls.check("C_GetAttributeValue", getAttribute(session, object, &probe, 1))
        let length = try PKCS11Calls.attributeLength(probe.ulValueLen)
        guard length > 0 else { return Data() }
        var buffer = [UInt8](repeating: 0, count: length)
        var reported = CK_ULONG(length)
        try buffer.withUnsafeMutableBytes { raw in
            var attr = CK_ATTRIBUTE(type: type, pValue: raw.baseAddress, ulValueLen: CK_ULONG(length))
            try PKCS11Calls.check("C_GetAttributeValue", getAttribute(session, object, &attr, 1))
            reported = attr.ulValueLen
        }
        // Only the length the second call reports is valid.
        let valid = try PKCS11Calls.attributeLength(reported)
        guard valid <= length else {
            throw SigningProviderError.pkcs11(function: "C_GetAttributeValue", rv: UInt(CKR_BUFFER_TOO_SMALL))
        }
        return Data(buffer.prefix(valid))
    }

    /// Logs and throws for a failed call (no token flags available here).
    private static func fail(_ function: String, _ rv: CK_RV) throws {
        guard rv != CKR_OK else { return }
        log.info("\(function, privacy: .public) failed rv=\(hex(rv), privacy: .public)")
        throw PKCS11ErrorMapping.error(rv: UInt(rv), function: function, tokenFlags: nil)
    }

    private static func hex(_ rv: CK_RV) -> String { "0x" + String(UInt(rv), radix: 16, uppercase: true) }

    private static func bytes<T: FixedWidthInteger>(_ value: T) -> [UInt8] {
        withUnsafeBytes(of: value) { Array($0) }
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
