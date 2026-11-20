import Foundation

/// CKF_* token flags used for PIN state (PKCS#11 v2.40 section 4.3).
enum PKCS11TokenFlag {
    static let userPINCountLow: UInt = 0x0001_0000
    static let userPINFinalTry: UInt = 0x0002_0000
    static let userPINLocked: UInt = 0x0004_0000
}

enum PKCS11ErrorMapping {
    // CK_RV values (PKCS#11 v2.40 section 5.1.3)
    static let deviceRemoved: UInt = 0x32
    static let pinIncorrect: UInt = 0xA0
    static let pinLocked: UInt = 0xA4
    static let sessionHandleInvalid: UInt = 0xB3
    static let signatureLenRange: UInt = 0xC1
    static let tokenNotPresent: UInt = 0xE0
    static let tokenNotRecognized: UInt = 0xE1

    /// Maps a failed call to a typed error. `tokenFlags` are the token flags read
    /// after the failure; they decide how many PIN attempts are left.
    static func error(rv: UInt, function: String, tokenFlags: UInt?) -> SigningProviderError {
        switch rv {
        case deviceRemoved, tokenNotPresent, sessionHandleInvalid:
            return .tokenRemoved
        case pinIncorrect:
            return .pinIncorrect(tokenFlags.map { PinAttemptsHint(tokenFlags: $0) } ?? .normal)
        case pinLocked:
            return .pinLocked
        default:
            return .pkcs11(function: function, rv: rv)
        }
    }
}

extension PinAttemptsHint {
    /// The final-try flag wins over the count-low flag.
    init(tokenFlags: UInt) {
        if tokenFlags & PKCS11TokenFlag.userPINFinalTry != 0 {
            self = .finalTry
        } else if tokenFlags & PKCS11TokenFlag.userPINCountLow != 0 {
            self = .countLow
        } else {
            self = .normal
        }
    }
}

extension PKCS11TokenInfo {
    public var isPINLocked: Bool { flags & PKCS11TokenFlag.userPINLocked != 0 }
    public var pinHint: PinAttemptsHint { PinAttemptsHint(tokenFlags: flags) }
}
