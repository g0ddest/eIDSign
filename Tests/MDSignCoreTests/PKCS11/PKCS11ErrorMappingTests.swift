import Testing
@testable import MDSignCore

@Suite struct PKCS11ErrorMappingTests {
    @Test func mapsRemovalCodesToTokenRemoved() {
        for rv: UInt in [0x32, 0xE0, 0xB3] {
            #expect(PKCS11ErrorMapping.error(rv: rv, function: "C_Sign", tokenFlags: nil) == .tokenRemoved)
        }
        #expect(PKCS11ErrorMapping.error(rv: 0xA0, function: "C_Login", tokenFlags: 0x20000) == .pinIncorrect(.finalTry))
        #expect(PKCS11ErrorMapping.error(rv: 0xA0, function: "C_Login", tokenFlags: nil) == .pinIncorrect(.normal))
        #expect(PKCS11ErrorMapping.error(rv: 0xA4, function: "C_Login", tokenFlags: nil) == .pinLocked)
    }

    @Test func otherCodesKeepFunctionAndRV() {
        #expect(PKCS11ErrorMapping.error(rv: 0x05, function: "C_Sign", tokenFlags: nil)
            == .pkcs11(function: "C_Sign", rv: 0x05))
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
