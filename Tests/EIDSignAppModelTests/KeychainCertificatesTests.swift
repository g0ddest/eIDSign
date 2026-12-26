import Foundation
import Testing
import EIDSignCore
@testable import EIDSignAppModel

@MainActor @Suite struct KeychainCertificatesTests {
    private struct Boom: Error {}

    @Test func refreshLoadsIdentities() async {
        let k1 = SigningIdentity.fakeKeychain(cn: "K1")
        let certs = KeychainCertificates(load: { [k1] })
        #expect(!certs.checked)
        await certs.refresh()
        #expect(certs.identities == [k1])
        #expect(certs.checked)
    }

    @Test func refreshFailureIsEmptyAndChecked() async {
        let certs = KeychainCertificates(load: { throw Boom() })
        certs.set([.fakeKeychain(cn: "K1")])
        await certs.refresh()
        #expect(certs.identities.isEmpty)
        #expect(certs.checked)
    }
}
