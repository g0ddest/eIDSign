import Foundation

/// Holds the PIN bytes between the moment the field is cleared and the moment the core takes them.
/// It gives the bytes out at most once and zeroes whatever it still holds on `wipe()`.
public final class PinBox: @unchecked Sendable {
    private let lock = NSLock()
    private var bytes: [UInt8]?

    public init(_ bytes: [UInt8]) {
        self.bytes = bytes
    }

    /// The bytes on the first call, nil afterwards. The caller owns them and zeroes them after use.
    public func take() -> [UInt8]? {
        lock.withLock {
            let taken = bytes
            bytes = nil
            return taken
        }
    }

    /// Overwrites the held bytes with zeros and releases them.
    public func wipe() {
        lock.withLock {
            guard var held = bytes else { return }
            bytes = nil
            held.withUnsafeMutableBytes { raw in
                if let base = raw.baseAddress { memset_s(base, raw.count, 0, raw.count) }
            }
        }
    }

    /// True once the bytes were taken or wiped.
    public var isEmpty: Bool { lock.withLock { bytes == nil } }
}
