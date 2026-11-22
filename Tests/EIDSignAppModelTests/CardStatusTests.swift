import Testing
@testable import EIDSignAppModel

/// The monitor's changes reach the main actor in separate tasks, which may run out of order: an older revision never
/// overwrites a newer one.
@MainActor @Suite struct CardStatusTests {
    @Test func olderRevisionIsIgnored() {
        let status = CardStatus()
        status.apply(CardStateRevision(state: .noCertificate(tokenLabel: "B"), revision: 2))
        status.apply(CardStateRevision(state: .reading(tokenLabel: "A"), revision: 1))
        #expect(status.state == .noCertificate(tokenLabel: "B"))
    }

    @Test func sameRevisionAgainIsHarmless() {
        let status = CardStatus()
        let change = CardStateRevision(state: .noCertificate(tokenLabel: "B"), revision: 3)
        status.apply(change)
        status.apply(change)
        #expect(status.state == .noCertificate(tokenLabel: "B"))
        status.apply(CardStateRevision(state: .noCard, revision: 4))
        #expect(status.state == .noCard)
    }

    @Test func unrevisedApplyIsTheNewest() {
        let status = CardStatus()
        status.apply(CardStateRevision(state: .noDriver, revision: 5))
        status.apply(.noCard)
        #expect(status.state == .noCard)
        status.apply(CardStateRevision(state: .noDriver, revision: 5))
        #expect(status.state == .noCard)
    }
}
