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
            ok = readpassphrase(prompt, &buffer, buffer.count, RPP_ECHO_OFF) != nil
        }
        guard ok else { throw CLIFailure(message: "could not read the PIN") }

        var pin = buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        while let last = pin.last, last == 0x0A || last == 0x0D { pin.removeLast() }
        guard !pin.isEmpty else { throw CLIFailure(message: "the PIN is empty") }
        return pin
    }
}
