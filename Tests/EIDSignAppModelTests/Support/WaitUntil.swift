import Testing

/// Yields until `condition` holds; after `timeout` records an Issue and returns false instead of spinning forever.
/// Runs the condition in the caller's isolation, so it may read main-actor state.
@discardableResult
func waitUntil(timeout: Duration = .seconds(10), _ description: String,
               isolation: isolated (any Actor)? = #isolation, sourceLocation: SourceLocation = #_sourceLocation,
               _ condition: () async -> Bool) async -> Bool {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: timeout)
    while !(await condition()) {
        guard clock.now < deadline else {
            Issue.record("timed out waiting until \(description)", sourceLocation: sourceLocation)
            return false
        }
        await Task.yield()
    }
    return true
}
