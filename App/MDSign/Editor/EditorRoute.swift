import Foundation
import Observation

/// "Edit template…" puts the template's id here; the template editor (plan 3) reads it.
@MainActor @Observable
final class EditorRoute {
    var templateID: UUID?
}
