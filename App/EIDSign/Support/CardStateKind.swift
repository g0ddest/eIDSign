import Foundation
import EIDSignAppModel
import EIDSignCore

/// The one classification of "what is the state of the driver and the card", computed once from the model's values.
/// The start window's line, the inspector's signer section and the Settings card tab each map it to their own texts;
/// none of them repeats the gate, the order of the checks or the tones.
enum CardStateKind: Equatable {
    /// The first poll after (re)choosing the driver hasn't finished.
    case checking
    /// No driver was found.
    case driverNotFound
    /// The file chosen in Settings is gone.
    case driverFileMissing
    /// The driver was found but did not load.
    case driverFailed
    case noCard
    /// A card was just inserted; its certificates are being read (never "insert the card" meanwhile).
    case reading
    case noCertificate
    case readError(SigningProviderError)
    /// The expiry is reported before a locked PIN.
    case certificateExpired(CardInfo, SigningIdentity)
    /// The PIN is locked.
    case pinLocked(CardInfo, SigningIdentity?)
    /// A card with a signing identity: ready to sign.
    case ready(CardInfo, SigningIdentity)
    /// A card whose token yielded no identity to judge (the caller has none).
    case cardWithoutIdentity(CardInfo)

    /// `identity`: the identity the screen speaks about (the start window: the preferred one; the document window: the
    /// chosen one). It decides expiry; without it a card is `.cardWithoutIdentity` unless its PIN is locked.
    static func classify(_ state: CardState, driver: DriverChoice, checked: Bool, identity: SigningIdentity?,
                         now: Date = Date()) -> CardStateKind {
        guard checked else { return .checking }
        switch state {
        case .noDriver:
            if case .userPathMissing = driver { return .driverFileMissing }
            return .driverNotFound
        case .driverFailed:
            return .driverFailed
        case .noCard:
            return .noCard
        case .reading:
            return .reading
        case .noCertificate:
            return .noCertificate
        case .readError(let error):
            return .readError(error)
        case .card(let info):
            if let identity, identity.notAfter < now { return .certificateExpired(info, identity) }
            if info.pinLocked { return .pinLocked(info, identity) }
            guard let identity else { return .cardWithoutIdentity(info) }
            return .ready(info, identity)
        }
    }

    /// The start window's choice of identity: the preferred one on the card.
    static func classify(_ state: CardState, driver: DriverChoice, checked: Bool, now: Date = Date()) -> CardStateKind {
        var identity: SigningIdentity?
        if case .card(let info) = state { identity = SigningIdentity.preferred(info.identities) }
        return classify(state, driver: driver, checked: checked, identity: identity, now: now)
    }

    var tone: Messages.Tone {
        switch self {
        case .checking, .reading: .pending
        case .driverNotFound, .driverFileMissing, .driverFailed, .certificateExpired, .pinLocked: .problem
        case .noCard, .noCertificate, .readError: .attention
        case .ready, .cardWithoutIdentity: .ok
        }
    }

    /// The state is a driver problem, so the screen offers "Settings…".
    var offersSettings: Bool {
        switch self {
        case .driverNotFound, .driverFileMissing, .driverFailed: true
        default: false
        }
    }

    /// The token the state speaks about, when the card was read.
    var cardInfo: CardInfo? {
        switch self {
        case .certificateExpired(let info, _), .pinLocked(let info, _), .ready(let info, _), .cardWithoutIdentity(let info): info
        default: nil
        }
    }
}
