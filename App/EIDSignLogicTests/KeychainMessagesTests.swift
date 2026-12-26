import Foundation
import EIDSignAppModel
import EIDSignCore
import XCTest

/// The texts of a keychain signer: the inspector's status ignores the card, the sheet names the keychain failures and
/// the first step names the certificate. The tests read the English source texts.
final class KeychainMessagesTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let locale = Locale(identifier: "en")

    private func keychainIdentity(notAfter: Date) -> SigningIdentity {
        SigningIdentity(providerID: KeychainProvider.providerID, tokenLabel: "Keychain", slotID: 0, keyID: Data([7]),
                        certificateDER: Data(), chainDER: [], keyAlgorithm: .rsa(bits: 2048),
                        subjectCommonName: "Org Signer", isNonRepudiation: false, notAfter: notAfter)
    }

    func testKeychainSignerIsReadyWithoutACard() {
        let identity = keychainIdentity(notAfter: now.addingTimeInterval(86_400))
        let status = Messages.signerStatus(.noCard, driver: .notFound, checked: false, identity: identity, now: now,
                                           locale: locale)
        XCTAssertEqual(status.title, "Org Signer")
        XCTAssertEqual(status.tone, .ok)
        XCTAssertFalse(status.offersSettings)
        XCTAssertNotNil(status.detail)
    }

    func testExpiredKeychainSignerSaysWhoToAsk() {
        let identity = keychainIdentity(notAfter: now.addingTimeInterval(-86_400))
        let status = Messages.signerStatus(.noCard, driver: .auto("/x"), checked: true, identity: identity, now: now,
                                           locale: locale)
        XCTAssertTrue(status.title.hasPrefix("The certificate expired on "), status.title)
        XCTAssertEqual(status.detail, "It can't sign anymore; ask whoever issued it for a new one.")
        XCTAssertEqual(status.tone, .problem)
    }

    func testKeychainSheetMessages() {
        XCTAssertEqual(Messages.notice(for: .certificateNotFound).title, "The certificate is no longer in the keychain.")
        XCTAssertEqual(Messages.notice(for: .keychainError("-25300")).title, "The keychain couldn't sign (error -25300).")
        XCTAssertEqual(Messages.technicalDetail(for: .keychainError("-25300")), "OSStatus -25300")
        let changed = Messages.notice(for: .signerChanged)
        XCTAssertEqual([changed.title, changed.detail].compactMap { $0 }.joined(separator: " "),
                       "The signer changed while this window was open. Close it and sign again.")
        XCTAssertEqual(changed.tone, .error)
    }

    /// A keychain signer never reads about the card or the PIN when the timestamp server fails or the save panel asks.
    func testTimestampFailureAndSavePanelTextsFollowTheSigner() {
        let card = Messages.timestampUnavailable()
        let keychain = Messages.timestampUnavailable(keychain: true)
        XCTAssertEqual(keychain.title, card.title)
        XCTAssertEqual(keychain.detail, "The certificate has already signed. Try again, or save without a timestamp — the signing time then won't be confirmed.")
        XCTAssertEqual(card.detail, "The card has already signed, so no PIN is needed again. Try again, or save without a timestamp — the signing time then won't be confirmed.")

        XCTAssertEqual(Messages.timestampCancelNote(keychain: true), "Cancel creates no file.")
        XCTAssertEqual(Messages.timestampCancelNote(), "Cancel creates no file; signing again will need the PIN.")

        XCTAssertEqual(Messages.savePanelMessage(keychain: true), "The original won't change.")
        XCTAssertEqual(Messages.savePanelMessage(), "The original won't change. You'll enter the PIN after choosing the place.")

        for text in [keychain.detail ?? "", Messages.timestampCancelNote(keychain: true), Messages.savePanelMessage(keychain: true)] {
            XCTAssertFalse(text.contains("PIN") || text.contains("card"), "keychain text mentions the card or PIN: \(text)")
        }
    }

    func testFirstStepNamesTheCertificate() {
        XCTAssertEqual(Messages.stageTitle(.signingWithCard, keychain: true), "Signing with the certificate…")
        XCTAssertEqual(Messages.stageTitle(.signingWithCard), "Signing with the card…")
    }
}
