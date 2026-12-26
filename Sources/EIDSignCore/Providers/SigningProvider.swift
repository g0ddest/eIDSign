import Foundation

public enum KeyAlgorithm: Sendable, Hashable {
    case rsa(bits: Int)
    case ecP256
    case ecP384
}

public enum SignatureAlgorithm: Sendable, Hashable {
    case rsaPKCS1v15SHA256
    case ecdsaSHA256
}

public enum PinAttemptsHint: Sendable, Equatable {
    case normal
    case countLow
    case finalTry
}

public struct PinRequest: Sendable {
    public let tokenLabel: String
    public let hint: PinAttemptsHint

    public init(tokenLabel: String, hint: PinAttemptsHint) {
        self.tokenLabel = tokenLabel
        self.hint = hint
    }
}

/// Supplies the PIN as bytes the caller is expected to zero after use.
/// Throwing `CancellationError` means the user cancelled.
public typealias PinSource = @Sendable (PinRequest) async throws -> [UInt8]

public enum SigningProviderError: Error, Equatable {
    case driverLoadFailed(String)   // library path
    case pinIncorrect(PinAttemptsHint)
    /// CKR_PIN_INVALID: the PIN contains characters the token does not accept. The hint is read after the failure.
    case pinInvalid(PinAttemptsHint)
    /// CKR_PIN_LEN_RANGE: the PIN is shorter or longer than the token accepts. The hint is read after the failure.
    case pinLengthOutOfRange(PinAttemptsHint)
    /// The PIN is blocked, including a wrong PIN that used up the last attempt (unblocking needs the PUK).
    case pinLocked
    case tokenRemoved
    case keyNotFound
    case userCancelled
    case unsupportedKey
    case pkcs11(function: String, rv: UInt)
    /// A Keychain / Security framework call failed with this OSStatus (cancellations map to `userCancelled`).
    case keychain(status: Int32)
}

public struct SigningIdentity: Sendable, Hashable, Identifiable {
    public let providerID: String
    public let tokenLabel: String
    public let slotID: UInt
    public let keyID: Data
    public let certificateDER: Data
    public let chainDER: [Data]
    public let keyAlgorithm: KeyAlgorithm
    public let subjectCommonName: String
    public let isNonRepudiation: Bool
    public let notAfter: Date

    public init(
        providerID: String, tokenLabel: String, slotID: UInt, keyID: Data,
        certificateDER: Data, chainDER: [Data], keyAlgorithm: KeyAlgorithm,
        subjectCommonName: String, isNonRepudiation: Bool, notAfter: Date
    ) {
        self.providerID = providerID
        self.tokenLabel = tokenLabel
        self.slotID = slotID
        self.keyID = keyID
        self.certificateDER = certificateDER
        self.chainDER = chainDER
        self.keyAlgorithm = keyAlgorithm
        self.subjectCommonName = subjectCommonName
        self.isNonRepudiation = isNonRepudiation
        self.notAfter = notAfter
    }

    public var id: String {
        let hex = keyID.map { String(format: "%02x", $0) }.joined()
        return "\(providerID)/\(slotID)/\(hex)"
    }
}

public protocol SigningProvider: Sendable {
    var id: String { get }
    func identities() async throws -> [SigningIdentity]
    /// RSA: PKCS#1 v1.5 signature; EC: DER ECDSA-Sig-Value.
    func sign(
        digest: Data, algorithm: SignatureAlgorithm,
        identity: SigningIdentity, pin: PinSource
    ) async throws -> Data
}
