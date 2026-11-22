import Foundation
@testable import EIDSignAppModel
import EIDSignCore
import XCTest

/// A card that was just inserted and is still being read: a grey «Reading the card…», never «insert the card».
final class CardReadingTests: XCTestCase {
    private let reading = CardState.reading(tokenLabel: "MDSignTest")

    func testClassifiedAsReading() {
        let kind = CardStateKind.classify(reading, driver: .auto("/x"), checked: true)
        XCTAssertEqual(kind, .reading)
        XCTAssertEqual(kind.tone, .pending)
        XCTAssertFalse(kind.offersSettings)
        XCTAssertNil(kind.cardInfo)
        XCTAssertEqual(CardStateKind.classify(reading, driver: .auto("/x"), checked: false), .checking)
    }

    func testStartWindowLine() {
        let line = Messages.cardLine(reading, driver: .auto("/x"), checked: true)
        XCTAssertEqual(line, Messages.CardLine(text: "Reading the card…", tone: .pending, offersSettings: false))
    }

    func testSignerSection() {
        let status = Messages.signerStatus(reading, driver: .auto("/x"), checked: true, identity: nil)
        XCTAssertEqual(status, Messages.SignerStatus("Reading the card…", tone: .pending))
    }

    func testBlocker() {
        XCTAssertEqual(Messages.text(for: .cardReading).key, "Wait — the card is still being read.")
    }

    func testNeverAsksToInsertTheCard() {
        let texts = [
            Messages.cardLine(reading, driver: .auto("/x"), checked: true).text,
            Messages.signerStatus(reading, driver: .auto("/x"), checked: true, identity: nil).title,
            Messages.text(for: .cardReading).key,
        ]
        for text in texts { XCTAssertFalse(text.lowercased().contains("insert"), text) }
    }
}
