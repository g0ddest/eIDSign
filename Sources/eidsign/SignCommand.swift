import ArgumentParser
import Darwin
import CoreGraphics
import Foundation
import ImageIO
import EIDSignCore

struct SignCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "sign", abstract: "Sign a PDF (PAdES) with a card key; the original file is never modified.")

    @Argument(help: "The PDF to sign.")
    var input: String

    @Option(name: .long, help: "Path to the PKCS#11 library (default: the first known Bit4id driver path).")
    var lib: String?

    @Option(name: .customLong("cert-id"), help: "Hex CKA_ID of the certificate to use (default: the preferred signing identity).")
    var certID: String?

    @Option(name: .long, help: "1-based page of the visible signature.")
    var page: Int?

    @Option(name: .long, help: "Visible signature rectangle x,y,w,h in PDF points, in the page's unrotated user space.")
    var rect: String?

    @Option(name: .long, help: "PNG image of the visible signature (required with --rect).")
    var image: String?

    @Flag(name: .long, help: "Sign without a visible signature.")
    var invisible = false

    @Option(name: .long, help: "Reason of signing.")
    var reason: String?

    @Option(name: .long, help: "Location of signing.")
    var location: String?

    @Option(name: .long, help: "Timestamp server URL (default: http://tsp.pki.gov.md/moldsign2/).")
    var tsa: String?

    @Flag(name: .customLong("no-tsa"), help: "Do not request a timestamp (PAdES B-B).")
    var noTSA = false

    @Flag(name: .customLong("no-ltv"), help: "Do not add revocation data (PAdES B-T at best).")
    var noLTV = false

    @Flag(name: .customLong("pin-stdin"), help: """
        For test tokens only: read the PIN as one line from stdin instead of prompting. Refused (no PIN is sent) \
        when the token reports few PIN attempts left.
        """)
    var pinStdin = false

    @Option(name: [.short, .customLong("output")], help: "Output file (default: <input>-signed.pdf).")
    var output: String?

    func run() async throws {
        try await reportingFailures {
            // Everything that can be checked without the card is checked first.
            let inputURL = URL(fileURLWithPath: input)
            let outputURL = output.map { URL(fileURLWithPath: $0) } ?? OutputNaming.signedURL(for: inputURL)
            let permissions = try Self.validateOutput(outputURL, input: inputURL)
            let layout = try parseLayout()
            let options = try makeOptions()
            guard let original = try? Data(contentsOf: inputURL) else {
                throw CLIFailure(message: "cannot read \(input)")
            }
            let stamp = try layout.map { try Self.loadStamp($0.imagePath) }

            let path = try resolveLibraryPath(lib)
            // One module for the whole run: the driver is initialized once and finalized at the end.
            let module = try PKCS11Module(libraryPath: path)
            defer { withExtendedLifetime(module) {} }
            guard !(try await module.slotsWithTokens()).isEmpty else {
                throw CLIFailure(message: "no token present; insert the card and check the reader")
            }
            let provider = try PKCS11Provider.load(libraryPath: path)
            let identity = try selectIdentity(from: try await provider.identities(), certID: certID)
            try requireValidCertificate(identity)   // before the PIN prompt

            let spec = SignatureFieldSpec(
                pageIndex: layout.map { $0.page - 1 } ?? 0, rect: layout?.rect, appearance: stamp,
                signerName: identity.subjectCommonName, reason: reason, location: location)
            let signer = PAdESSigner(provider: provider)
            let result: SigningResult
            do {
                result = try await signer.sign(pdf: original, field: spec, identity: identity, options: options,
                                               pin: makePinSource(fromStdin: pinStdin))
            } catch PAdESError.timestampFailed(let recovery) {
                result = try await resolveTimestampFailure(recovery)
            }

            guard result.pdf.prefix(original.count) == original else {
                throw CLIFailure(message: "internal error: the signed file does not preserve the original bytes")
            }
            try Self.writeAtomically(result.pdf, to: outputURL, permissions: permissions)
            print("Signed: \(outputURL.path)")
            print("Level: \(result.level.rawValue)")
            for warning in result.warnings { Self.report(warning) }
        }
    }

    // MARK: Arguments

    private struct Layout {
        let page: Int
        let rect: CGRect
        let imagePath: String
    }

    /// nil for an invisible signature.
    private func parseLayout() throws -> Layout? {
        if invisible {
            guard rect == nil, image == nil, page == nil else {
                throw CLIFailure(message: "--invisible cannot be combined with --page, --rect or --image")
            }
            return nil
        }
        guard let rect else {
            throw CLIFailure(message: "specify either --invisible or a visible signature (--page N --rect x,y,w,h --image PNG)")
        }
        guard let image else { throw CLIFailure(message: "--rect requires --image") }
        let page = page ?? 1
        guard page >= 1 else { throw CLIFailure(message: "--page is 1-based") }
        let numbers = rect.split(separator: ",", omittingEmptySubsequences: false).map { Double($0.trimmingCharacters(in: .whitespaces)) }
        guard numbers.count == 4, let x = numbers[0], let y = numbers[1], let w = numbers[2], let h = numbers[3],
              [x, y, w, h].allSatisfy(\.isFinite), w > 0, h > 0 else {
            throw CLIFailure(message: "--rect must be x,y,w,h with positive width and height, e.g. 300,60,200,70")
        }
        return Layout(page: page, rect: CGRect(x: x, y: y, width: w, height: h), imagePath: image)
    }

    private func makeOptions() throws -> SigningOptions {
        var options = SigningOptions()
        if noTSA {
            guard tsa == nil else { throw CLIFailure(message: "--tsa and --no-tsa cannot be combined") }
            options.tsaURL = nil
        } else if let tsa {
            guard let url = URL(string: tsa), let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
                  url.host != nil else {
                throw CLIFailure(message: "--tsa must be an http(s) URL")
            }
            options.tsaURL = url
        }
        options.addLTV = !noLTV
        return options
    }

    private static func loadStamp(_ path: String) throws -> StampAppearance {
        guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
              CGImageSourceGetCount(source) > 0, let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw CLIFailure(message: "cannot read the PNG image \(path)")
        }
        let opaque = [CGImageAlphaInfo.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo)
        return StampAppearance(image: image, opaque: opaque)
    }

    // MARK: Timestamp failure

    private func resolveTimestampFailure(_ first: TimestampRecovery) async throws -> SigningResult {
        var recovery = first
        while true {
            printWarning(describe(recovery.underlying))
            guard !pinStdin else {
                throw CLIFailure(message: "the timestamp could not be obtained and the PIN came from stdin, so there is no one to ask; "
                    + "nothing was written (use --no-tsa to sign without a timestamp)")
            }
            switch Self.askTimestampChoice() {
            case .retry:
                do { return try await recovery.retry() } catch PAdESError.timestampFailed(let next) { recovery = next }
            case .skip:
                return try await recovery.continueWithoutTimestamp()
            case .abort:
                throw CLIFailure(message: "aborted; nothing was written")
            }
        }
    }

    private enum TimestampChoice { case retry, skip, abort }

    private static func askTimestampChoice() -> TimestampChoice {
        while true {
            FileHandle.standardError.write(Data("Timestamp failed: [r]etry / [c]ontinue without timestamp / [a]bort? ".utf8))
            guard let line = readLine() else { return .abort }
            switch line.trimmingCharacters(in: .whitespaces).lowercased() {
            case "r", "retry": return .retry
            case "c", "continue": return .skip
            case "a", "abort": return .abort
            default: continue
            }
        }
    }

    // MARK: Output

    private static func report(_ warning: SigningWarning) {
        switch warning {
        case .timestampSkipped:
            printWarning("no timestamp was added; the signature is PAdES B-B only")
        case .ltvIncomplete(let problems):
            printWarning("revocation data is incomplete; the signature is PAdES B-T, not B-LT")
            for problem in problems { printWarning("  \(problem)") }
        case .revocationSourceFailed(let failures):
            for failure in failures { printNote(failure) }
        }
    }

    /// Output checks that must pass before the driver is loaded or a PIN is read: the output may be a new file in a
    /// writable directory, or an existing regular file other than the input (compared by device and inode, so case
    /// variants, symlinks and hard links of the input are all caught). Nothing else is ever replaced.
    /// Returns the mode the signed copy gets (see `outputMode`).
    private static func validateOutput(_ output: URL, input: URL) throws -> mode_t {
        var inputInfo = stat()
        guard stat(input.path, &inputInfo) == 0, (inputInfo.st_mode & S_IFMT) == S_IFREG else {
            throw CLIFailure(message: "cannot read \(input.path)")
        }
        var linkInfo = stat()
        if lstat(output.path, &linkInfo) == 0 {
            guard (linkInfo.st_mode & S_IFMT) != S_IFLNK else {
                throw CLIFailure(message: "the output path is a symbolic link; refusing to replace it")
            }
            guard (linkInfo.st_mode & S_IFMT) == S_IFREG else {
                throw CLIFailure(message: "the output path exists and is not a regular file; refusing to replace it")
            }
            guard linkInfo.st_dev != inputInfo.st_dev || linkInfo.st_ino != inputInfo.st_ino else {
                throw CLIFailure(message: "the output file is the same file as the input; the original is never overwritten")
            }
            guard access(output.path, W_OK) == 0 else {
                throw CLIFailure(message: "the output file is not writable")
            }
        }
        let directory = output.deletingLastPathComponent()
        var directoryInfo = stat()
        guard stat(directory.path, &directoryInfo) == 0, (directoryInfo.st_mode & S_IFMT) == S_IFDIR else {
            throw CLIFailure(message: "the output directory does not exist")
        }
        guard access(directory.path, W_OK | X_OK) == 0 else {
            throw CLIFailure(message: "the output directory is not writable")
        }
        let currentUmask = umask(0)   // the CLI is a short-lived process; restored at once
        umask(currentUmask)
        return outputMode(inputMode: inputInfo.st_mode, umask: currentUmask)
    }

    /// The signed copy's mode: the input's read/write bits minus the umask. Volumes such as exFAT report 0666/0777 for
    /// every file, and a PDF is never executable, so execute bits are dropped.
    static func outputMode(inputMode: mode_t, umask: mode_t) -> mode_t { (inputMode & 0o666) & ~umask }

    /// Writes next to the target and replaces it only when the whole file is on disk (`rename(2)`). The file is created
    /// private (0600) and gets `permissions` (see `outputMode`) just before it is moved into place, so the signed copy is
    /// never more readable than the original, also when it replaces a more open existing file.
    static func writeAtomically(_ data: Data, to url: URL, permissions: mode_t) throws {
        let directory = url.deletingLastPathComponent()
        let temporary = directory.appendingPathComponent(".\(url.lastPathComponent).eidsign-\(UUID().uuidString).tmp")
        func failure(_ detail: String) -> CLIFailure { CLIFailure(message: "cannot write \(url.path): \(detail)") }
        func posixFailure() -> CLIFailure { failure(String(cString: strerror(errno))) }

        let fd = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw posixFailure() }
        var moved = false
        defer { if !moved { unlink(temporary.path) } }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do {
            try handle.write(contentsOf: data)
        } catch {
            throw failure(error.localizedDescription)
        }
        guard fchmod(fd, permissions & 0o777) == 0 else { throw posixFailure() }
        do { try handle.close() } catch { throw failure(error.localizedDescription) }
        guard rename(temporary.path, url.path) == 0 else { throw posixFailure() }
        moved = true
    }
}
