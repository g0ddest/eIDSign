import Foundation
import MDSignCore   // deliberately not @testable: these calls must compile against the public API, as plan 2's app will
import Testing

/// Core API the app consumes; compiled without `@testable`, so a lost `public` fails the build.
@Suite struct PublicAPITests {
    @Test func pinHintFromTokenFlagsIsPublic() {
        #expect(PinAttemptsHint(tokenFlags: 0) == .normal)
        #expect(PinAttemptsHint(tokenFlags: 0x10000) == .countLow)
        #expect(PinAttemptsHint(tokenFlags: 0x30000) == .finalTry)
        let token = PKCS11TokenInfo(label: "T", manufacturer: "", model: "", serial: "", flags: 0x40000)
        #expect(token.isPINLocked)
    }
}
