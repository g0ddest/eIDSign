import Testing
@testable import EIDSignCore

@Suite struct PKCS11ErrorMappingTests {
    @Test func mapsRemovalCodesToTokenRemoved() {
        for rv: UInt in [0x32, 0xE0, 0xB3] {
            #expect(PKCS11ErrorMapping.error(rv: rv, function: "C_Sign", tokenFlags: nil) == .tokenRemoved)
        }
        #expect(PKCS11ErrorMapping.error(rv: 0xA0, function: "C_Login", tokenFlags: 0x20000) == .pinIncorrect(.finalTry))
        #expect(PKCS11ErrorMapping.error(rv: 0xA0, function: "C_Login", tokenFlags: nil) == .pinIncorrect(.normal))
        #expect(PKCS11ErrorMapping.error(rv: 0xA4, function: "C_Login", tokenFlags: nil) == .pinLocked)
    }

    /// Many drivers answer the attempt that uses up the last try with CKR_PIN_INCORRECT and set CKF_USER_PIN_LOCKED:
    /// the user must hear "blocked", not "incorrect PIN, try again".
    @Test func wrongPINThatLocksTheCardIsReportedAsLocked() {
        #expect(PKCS11ErrorMapping.error(rv: 0xA0, function: "C_Login", tokenFlags: 0x40000) == .pinLocked)
        #expect(PKCS11ErrorMapping.error(rv: 0xA0, function: "C_Login", tokenFlags: 0x40000 | 0x20000 | 0x10000) == .pinLocked)
        #expect(PKCS11ErrorMapping.error(rv: 0xA0, function: "C_Login", tokenFlags: 0x10000) == .pinIncorrect(.countLow))
    }

    /// CKR_PIN_INVALID (0xA1) and CKR_PIN_LEN_RANGE (0xA2) are typed, with the attempt hint read after the failure.
    @Test func pinFormatErrorsAreTyped() {
        #expect(PKCS11ErrorMapping.error(rv: 0xA1, function: "C_Login", tokenFlags: nil) == .pinInvalid(.normal))
        #expect(PKCS11ErrorMapping.error(rv: 0xA1, function: "C_Login", tokenFlags: 0x10000) == .pinInvalid(.countLow))
        #expect(PKCS11ErrorMapping.error(rv: 0xA2, function: "C_Login", tokenFlags: 0) == .pinLengthOutOfRange(.normal))
        #expect(PKCS11ErrorMapping.error(rv: 0xA2, function: "C_Login", tokenFlags: 0x20000) == .pinLengthOutOfRange(.finalTry))
        // A blocked PIN wins whatever the reason the attempt was rejected.
        #expect(PKCS11ErrorMapping.error(rv: 0xA1, function: "C_Login", tokenFlags: 0x40000) == .pinLocked)
        #expect(PKCS11ErrorMapping.error(rv: 0xA2, function: "C_Login", tokenFlags: 0x40000) == .pinLocked)
    }

    @Test func otherCodesKeepFunctionAndRV() {
        #expect(PKCS11ErrorMapping.error(rv: 0x05, function: "C_Sign", tokenFlags: nil)
            == .pkcs11(function: "C_Sign", rv: 0x05))
    }

    /// The session ends when the card leaves the reader; CKR_DEVICE_ERROR stays raw (it has other causes too).
    @Test func sessionClosedMeansTheTokenWasRemoved() {
        #expect(PKCS11ErrorMapping.error(rv: 0xB0, function: "C_Sign", tokenFlags: nil) == .tokenRemoved)
        #expect(PKCS11ErrorMapping.error(rv: 0x30, function: "C_Sign", tokenFlags: nil) == .pkcs11(function: "C_Sign", rv: 0x30))
    }

    @Test func pinHintFromTokenFlags() {
        #expect(PinAttemptsHint(tokenFlags: 0) == .normal)
        #expect(PinAttemptsHint(tokenFlags: 0x10000) == .countLow)
        #expect(PinAttemptsHint(tokenFlags: 0x20000 | 0x10000) == .finalTry)
    }

    @Test func lockedFlag() {
        func info(_ flags: UInt) -> PKCS11TokenInfo {
            PKCS11TokenInfo(label: "t", manufacturer: "", model: "", serial: "", flags: flags)
        }
        #expect(info(0x40000).isPINLocked)
        #expect(!info(0x30000).isPINLocked)
    }
}
