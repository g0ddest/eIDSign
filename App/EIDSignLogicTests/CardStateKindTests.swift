import Foundation
@testable import EIDSignAppModel
import EIDSignCore
import XCTest

/// `CardStateKind.classify`: every card kind keeps its `CardInfo`, so the Settings card tab can show reader, token,
/// signer and PIN next to a certificate or PIN problem.
final class CardStateKindTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func identity(notAfter: Date) -> SigningIdentity {
        SigningIdentity(providerID: "p", tokenLabel: "T", slotID: 1, keyID: Data([1]), certificateDER: Data(), chainDER: [],
                        keyAlgorithm: .rsa(bits: 2048), subjectCommonName: "Ion Popescu", isNonRepudiation: true, notAfter: notAfter)
    }

    private func info(_ identities: [SigningIdentity], locked: Bool = false) -> CardInfo {
        CardInfo(slotID: 1, readerName: "Reader", tokenLabel: "T", tokenModel: "M", identities: identities,
                 pinHint: .normal, pinLocked: locked)
    }

    private func classify(_ info: CardInfo) -> CardStateKind {
        CardStateKind.classify(.card(info), driver: .auto("/x"), checked: true, now: now)
    }

    func testExpiredCertificateKeepsTheCard() {
        let card = info([identity(notAfter: now.addingTimeInterval(-86_400))])
        guard case .certificateExpired = classify(card) else { return XCTFail("\(classify(card))") }
        XCTAssertEqual(classify(card).cardInfo, card)
    }

    func testExpiryComesBeforeALockedPIN() {
        let card = info([identity(notAfter: now.addingTimeInterval(-1))], locked: true)
        guard case .certificateExpired = classify(card) else { return XCTFail("\(classify(card))") }
        XCTAssertEqual(classify(card).cardInfo, card)
    }

    func testLockedPINKeepsTheCard() {
        let card = info([identity(notAfter: now.addingTimeInterval(86_400))], locked: true)
        guard case .pinLocked = classify(card) else { return XCTFail("\(classify(card))") }
        XCTAssertEqual(classify(card).cardInfo, card)
    }

    func testReadyKeepsTheCard() {
        let card = info([identity(notAfter: now.addingTimeInterval(86_400))])
        guard case .ready = classify(card) else { return XCTFail("\(classify(card))") }
        XCTAssertEqual(classify(card).cardInfo, card)
    }

    func testCardWithoutIdentityKeepsTheCard() {
        let card = info([])
        guard case .cardWithoutIdentity = classify(card) else { return XCTFail("\(classify(card))") }
        XCTAssertEqual(classify(card).cardInfo, card)
    }

    func testStatesWithoutACardHaveNoInfo() {
        for state in [CardState.noCard, .noDriver, .driverFailed(path: "/x"), .noCertificate(tokenLabel: "T")] {
            XCTAssertNil(CardStateKind.classify(state, driver: .auto("/x"), checked: true, now: now).cardInfo)
        }
        XCTAssertNil(CardStateKind.classify(.noCard, driver: .auto("/x"), checked: false, now: now).cardInfo)
    }
}
