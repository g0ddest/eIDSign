import Darwin
import Foundation

enum PINInput {
    /// Reads a PIN without echo from the terminal, or one line from stdin. The PIN
    /// never touches a Swift String; the scratch buffer is zeroed before returning.
    static func read(prompt: String, fromStdin: Bool) throws -> [UInt8] {
        var buffer = [CChar](repeating: 0, count: 256)
        defer { buffer.withUnsafeMutableBytes { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) } }

        let ok: Bool
        if fromStdin {
            ok = fgets(&buffer, Int32(buffer.count), stdin) != nil
        } else {
            // RPP_REQUIRE_TTY: without a controlling terminal readpassphrase would read stdin, and a piped PIN
            // would reach the card without --pin-stdin's attempts guard. It fails instead (ENOTTY or ENXIO, EINVAL on other systems).
            ok = readpassphrase(prompt, &buffer, buffer.count, RPP_ECHO_OFF | RPP_REQUIRE_TTY) != nil
            if !ok, [ENOTTY, ENXIO, EINVAL].contains(errno) {
                throw CLIFailure(message: "a terminal is required to enter the PIN (use --pin-stdin only for test tokens)")
            }
        }
        guard ok else { throw CLIFailure(message: "could not read the PIN") }

        var pin = buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        while let last = pin.last, last == 0x0A || last == 0x0D { pin.removeLast() }
        guard !pin.isEmpty else { throw CLIFailure(message: "the PIN is empty") }
        return pin
    }
}
