import Foundation
import Testing
@testable import EIDSignCore

/// CLI runs against SoftHSM use a private token each (`PrivateSoftHSMToken`): PIN state never leaks between tests.
@Suite struct EndToEndTests {
    @Test(.enabled(if: TestEnv.integration), arguments: ["01", "02"]) func endToEndSoftHSM(certID: String) async throws {
        let dir = try CLI.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let token = try await PrivateSoftHSMToken.make()
        defer { token.remove() }
        let stamp = try await CLI.makeStamp(in: dir)
        let out = dir.appendingPathComponent("out.pdf")
        let input = TestEnv.fixtures.appendingPathComponent("pdf/multipage.pdf")

        let r = try await CLI.run(["sign", input.path, "--lib", TestEnv.softHSMLibrary, "--cert-id", certID, "--page", "2",
                             "--rect", "300,60,200,70", "--image", stamp.path, "--tsa", TestEnv.tsaURL.absoluteString,
                             "--pin-stdin", "-o", out.path], stdin: "1234\n", token: token)
        #expect(r.status == 0, Comment(rawValue: r.stdout + r.stderr))
        #expect(r.stdout.contains("B-LT"))

        let signed = try Data(contentsOf: out)
        #expect(signed.prefix(try Data(contentsOf: input).count) == (try Data(contentsOf: input)))
        let sig = try await ExternalTools.pdfsig(signed)
        // The /DSS update follows the signature, so pdfsig reports the signed ranges as not covering the whole file.
        #expect(sig.stdout.contains("Signature is Valid."), Comment(rawValue: sig.stdout))

        let root = try Data(contentsOf: TestEnv.fixtures.appendingPathComponent("pki/root-ca.pem"))
        let hanko = try await ExternalTools.pyhankoValidate(signed, trust: root)
        #expect(hanko.status == 0, Comment(rawValue: hanko.stdout + hanko.stderr))
        #expect(hanko.stdout.contains("The signature is cryptographically sound."))
        #expect(hanko.stdout.contains("The timestamp token is cryptographically sound."))
        #expect(hanko.stdout.contains("All modifications relate to signature maintenance"))
        let ades = try await ExternalTools.pyhankoAdESVerify(signed, trust: root)
        #expect(ades.status == 0, Comment(rawValue: ades.stdout + ades.stderr)); #expect(ades.stdout.contains("judged VALID"))
    }

    @Test(.enabled(if: TestEnv.integration)) func cliWritesNothingOnFailure() async throws {
        let dir = try CLI.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let token = try await PrivateSoftHSMToken.make()
        defer { token.remove() }
        let out = dir.appendingPathComponent("out.pdf")
        let input = TestEnv.fixtures.appendingPathComponent("pdf/classic.pdf")

        let r = try await CLI.run(["sign", input.path, "--lib", TestEnv.softHSMLibrary, "--cert-id", "01", "--invisible", "--no-tsa",
                             "--pin-stdin", "-o", out.path], stdin: "0000\n", token: token)
        #expect(r.status != 0)
        #expect(r.stderr.contains("incorrect PIN"), Comment(rawValue: r.stderr))
        #expect(!FileManager.default.fileExists(atPath: out.path))
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).isEmpty)   // no temporary leftovers
    }

    /// The interactive prompt needs a terminal (`RPP_REQUIRE_TTY`): without one it never falls back to reading a PIN from
    /// stdin, so a piped PIN cannot reach the card without `--pin-stdin` (which has its own attempts guard).
    @Test(.enabled(if: TestEnv.integration)) func pinPromptNeedsATerminal() async throws {
        let dir = try CLI.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let token = try await PrivateSoftHSMToken.make()
        defer { token.remove() }
        let out = dir.appendingPathComponent("out.pdf")
        let input = TestEnv.fixtures.appendingPathComponent("pdf/classic.pdf")

        let r = try await CLI.runWithoutTerminal(
            ["sign", input.path, "--lib", TestEnv.softHSMLibrary, "--cert-id", "01", "--invisible", "--no-tsa", "-o", out.path],
            stdin: "1234\n", token: token)
        #expect(r.status != 0, Comment(rawValue: r.stdout + r.stderr))
        #expect(r.stderr.contains("terminal is required"), Comment(rawValue: r.stderr))
        #expect(!FileManager.default.fileExists(atPath: out.path))
    }

    /// Exotic volumes (exFAT, some network shares) report 0666/0777: the signed copy keeps only the read/write bits the
    /// umask allows, and never an execute bit.
    @Test(.enabled(if: TestEnv.integration)) func signedCopyDropsLoosePermissions() async throws {
        let dir = try CLI.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let token = try await PrivateSoftHSMToken.make()
        defer { token.remove() }
        let input = dir.appendingPathComponent("loose.pdf")
        try FileManager.default.copyItem(at: TestEnv.fixtures.appendingPathComponent("pdf/classic.pdf"), to: input)
        try FileManager.default.setAttributes([.posixPermissions: 0o777], ofItemAtPath: input.path)
        let out = dir.appendingPathComponent("out.pdf")

        // The shell sets the umask for the child only; the test runner's own umask is never touched.
        let args = ["sign", input.path, "--lib", TestEnv.softHSMLibrary, "--cert-id", "01", "--invisible", "--no-tsa",
                    "--pin-stdin", "-o", out.path]
        let r = try await CLI.runWithoutTerminal(args, stdin: "1234\n", token: token, shellPrologue: "umask 022")
        #expect(r.status == 0, Comment(rawValue: r.stdout + r.stderr))
        let mode = try #require(FileManager.default.attributesOfItem(atPath: out.path)[.posixPermissions] as? Int)
        #expect(mode == 0o644, Comment(rawValue: String(mode, radix: 8)))
    }

    // MARK: --pin-stdin is for test tokens: never sends a PIN when attempts are low (card safety)

    /// SoftHSM reports "user PIN count low" after one wrong PIN. A piped PIN must then never be sent; the flag is still
    /// set afterwards, which proves it: the correct PIN reaching the token would have cleared it.
    @Test(.enabled(if: TestEnv.integration)) func pinFromStdinIsRefusedWhenTheTokenReportsFewAttempts() async throws {
        let token = try await PrivateSoftHSMToken.make()
        defer { token.remove() }
        try await token.failLogin()
        #expect(try await token.pinCountLow)

        let testSign = try await CLI.run(["test-sign", "--lib", TestEnv.softHSMLibrary, "--cert-id", "01", "--pin-stdin"],
                                         stdin: "1234\n", token: token)
        #expect(testSign.status != 0, Comment(rawValue: testSign.stdout + testSign.stderr))
        #expect(!testSign.stdout.contains("OK "), Comment(rawValue: testSign.stdout))
        #expect(testSign.stderr.contains("--pin-stdin"), Comment(rawValue: testSign.stderr))

        let dir = try CLI.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let out = dir.appendingPathComponent("out.pdf")
        let input = TestEnv.fixtures.appendingPathComponent("pdf/classic.pdf")
        let sign = try await CLI.run(["sign", input.path, "--lib", TestEnv.softHSMLibrary, "--cert-id", "01", "--invisible",
                                      "--no-tsa", "--pin-stdin", "-o", out.path], stdin: "1234\n", token: token)
        #expect(sign.status != 0, Comment(rawValue: sign.stdout + sign.stderr))
        #expect(!FileManager.default.fileExists(atPath: out.path))
        #expect(try await token.pinCountLow, "a PIN reached the token: a login cleared the count-low flag")
    }

    // MARK: Certificate validity is checked before the PIN prompt

    /// A certificate for the signer-rsa key, issued by the test sub-CA with the given validity (never written to Fixtures).
    private func issueSignerCertificate(in dir: URL, name: String, notBefore: String, notAfter: String) async throws -> URL {
        let openssl = "/opt/homebrew/opt/openssl@3/bin/openssl"
        let csr = dir.appendingPathComponent("\(name).csr").path, ext = dir.appendingPathComponent("\(name).ext")
        let der = dir.appendingPathComponent("\(name).der")
        try Data("basicConstraints=critical,CA:FALSE\nkeyUsage=critical,digitalSignature,nonRepudiation\n".utf8).write(to: ext)
        let request = try await ExternalTools.run(openssl, ["req", "-new", "-key", PrivateSoftHSMToken.pki("signer-rsa.key.pem").path,
                                                            "-subj", "/CN=Validity Test \(name)", "-out", csr])
        guard request.status == 0 else { throw ExternalTools.ToolError(description: request.stderr) }
        let issue = try await ExternalTools.run(openssl, [
            "x509", "-req", "-in", csr, "-CA", PrivateSoftHSMToken.pki("sub-ca.pem").path,
            "-CAkey", PrivateSoftHSMToken.pki("sub-ca.key.pem").path, "-set_serial", "\(Int.random(in: 1000...999_999))",
            "-not_before", notBefore, "-not_after", notAfter, "-extfile", ext.path, "-outform", "DER", "-out", der.path,
        ])
        guard issue.status == 0 else { throw ExternalTools.ToolError(description: issue.stderr) }
        return der
    }

    /// Expired and not-yet-valid certificates are refused before the PIN prompt: stderr never shows the "Token:" line
    /// the PIN prompt starts with, so nothing reached the card.
    @Test(.enabled(if: TestEnv.integration)) func certificateOutsideItsValidityIsRefusedBeforeThePIN() async throws {
        let dir = try CLI.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let expired = try await issueSignerCertificate(in: dir, name: "expired", notBefore: "20200101000000Z", notAfter: "20210101000000Z")
        let future = try await issueSignerCertificate(in: dir, name: "future", notBefore: "20990101000000Z", notAfter: "21000101000000Z")
        let token = try await PrivateSoftHSMToken.make(
            keys: [.init(name: "signer-rsa", id: "01"), .init(name: "signer-rsa", id: "02")],
            certificates: [.init(der: expired, id: "01", label: "expired"), .init(der: future, id: "02", label: "future")])
        defer { token.remove() }
        let input = TestEnv.fixtures.appendingPathComponent("pdf/classic.pdf")

        for (id, word, period) in [("01", "expired", "valid from 2020-01-01 00:00:00 UTC to 2021-01-01 00:00:00 UTC"),
                                   ("02", "not valid yet", "valid from 2099-01-01 00:00:00 UTC to 2100-01-01 00:00:00 UTC")] {
            let out = dir.appendingPathComponent("out-\(id).pdf")
            let sign = try await CLI.run(["sign", input.path, "--lib", TestEnv.softHSMLibrary, "--cert-id", id, "--invisible",
                                          "--no-tsa", "--pin-stdin", "-o", out.path], stdin: "1234\n", token: token)
            #expect(sign.status != 0, Comment(rawValue: sign.stdout + sign.stderr))
            #expect(sign.stderr.contains(word) && sign.stderr.contains(period), Comment(rawValue: sign.stderr))
            #expect(!sign.stderr.contains("Token:"), Comment(rawValue: "the PIN was requested: \(sign.stderr)"))
            #expect(!FileManager.default.fileExists(atPath: out.path))

            let test = try await CLI.run(["test-sign", "--lib", TestEnv.softHSMLibrary, "--cert-id", id, "--pin-stdin"],
                                         stdin: "1234\n", token: token)
            #expect(test.status != 0, Comment(rawValue: test.stdout + test.stderr))
            #expect(test.stderr.contains(word), Comment(rawValue: test.stderr))
            #expect(!test.stderr.contains("Token:"), Comment(rawValue: "the PIN was requested: \(test.stderr)"))
        }
    }

    /// A private (0600) original gives a private signed copy.
    @Test(.enabled(if: TestEnv.integration)) func signedCopyKeepsTheInputPermissions() async throws {
        let dir = try CLI.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let token = try await PrivateSoftHSMToken.make()
        defer { token.remove() }
        let input = dir.appendingPathComponent("private.pdf")
        try TestEnv.pdf("classic").write(to: input)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: input.path)

        let r = try await CLI.run(["sign", input.path, "--lib", TestEnv.softHSMLibrary, "--cert-id", "01", "--invisible",
                                   "--no-tsa", "--pin-stdin"], stdin: "1234\n", token: token)
        #expect(r.status == 0, Comment(rawValue: r.stdout + r.stderr))
        let out = dir.appendingPathComponent("private-signed.pdf")
        let mode = try FileManager.default.attributesOfItem(atPath: out.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
    }

    /// `tokens` shows the PIN length range the token reports (display only, never enforced).
    @Test(.enabled(if: TestEnv.integration)) func tokensShowsThePINLengthRangeTheTokenReports() async throws {
        let token = try await PrivateSoftHSMToken.make()
        defer { token.remove() }
        let r = try await CLI.run(["tokens", "--lib", TestEnv.softHSMLibrary], token: token)
        #expect(r.status == 0, Comment(rawValue: r.stdout + r.stderr))
        #expect(r.stdout.contains("PIN length reported by the token: 4-255"), Comment(rawValue: r.stdout))
    }

    @Test func pinStdinHelpSaysTestTokensOnly() async throws {
        for command in ["sign", "test-sign"] {
            let r = try await CLI.run([command, "--help", "--lib", CLI.nowhere])
            let help = (r.stdout + r.stderr).split(whereSeparator: \.isWhitespace).joined(separator: " ")
            #expect(help.contains("--pin-stdin For test tokens only"), Comment(rawValue: help))
        }
    }

    // MARK: Validation that must happen before the driver is loaded or a PIN is read.
    // Always run (no integration flag): `--lib` points nowhere and no PIN is sent, so the card is never reachable.

    private func sandbox(_ body: (URL, URL) async throws -> Void) async throws {
        let dir = try CLI.temporaryDirectory()
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path)
            try? FileManager.default.removeItem(at: dir)
        }
        let file = dir.appendingPathComponent("a.pdf")
        try TestEnv.pdf("classic").write(to: file)
        try await body(dir, file)
    }

    private func listing(_ dir: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted()
    }

    /// Runs `sign` expecting a pre-card refusal with `message`; nothing may be created or modified in `dir`.
    private func expectRefusal(_ args: [String], message: String, in dir: URL, input: URL) async throws {
        let before = try listing(dir)
        let original = try Data(contentsOf: input)
        let r = try await CLI.run(["sign"] + args + ["--lib", CLI.nowhere])
        #expect(r.status != 0, Comment(rawValue: r.stdout + r.stderr))
        #expect(r.stderr.contains(message), Comment(rawValue: "expected \"\(message)\" in: \(r.stderr)"))
        #expect(!r.stderr.contains("PKCS#11 driver"), "the driver must not even be loaded: \(r.stderr)")
        #expect(try listing(dir) == before)
        #expect(try Data(contentsOf: input) == original)
    }

    @Test func cliRefusesOutputEqualToInput() async throws {
        try await sandbox { dir, file in
            let same = "the output file is the same file as the input"
            let common = ["--invisible", "--no-tsa"]
            try await expectRefusal([file.path] + common + ["-o", file.path], message: same, in: dir, input: file)
            let alias = dir.appendingPathComponent("../\(dir.lastPathComponent)/./a.pdf").path
            try await expectRefusal([file.path] + common + ["-o", alias], message: same, in: dir, input: file)

            // Case variant: the same file on a case-insensitive volume.
            let upper = dir.appendingPathComponent("A.pdf")
            if FileManager.default.fileExists(atPath: upper.path) {
                try await expectRefusal([file.path] + common + ["-o", upper.path], message: same, in: dir, input: file)
            }

            // Symlinked input: link.pdf -> a.pdf, output a.pdf.
            let link = dir.appendingPathComponent("link.pdf")
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
            try await expectRefusal([link.path] + common + ["-o", file.path], message: same, in: dir, input: file)
            // Symlinked output pointing at the input.
            try await expectRefusal([file.path] + common + ["-o", link.path], message: "symbolic link", in: dir, input: file)
            try FileManager.default.removeItem(at: link)

            // Hard link to the input.
            let hard = dir.appendingPathComponent("hard.pdf")
            try FileManager.default.linkItem(at: file, to: hard)
            try await expectRefusal([file.path] + common + ["-o", hard.path], message: same, in: dir, input: file)
        }
    }

    @Test func cliRefusesToReplaceADirectory() async throws {
        try await sandbox { dir, file in
            let target = dir.appendingPathComponent("out-dir")
            try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
            try Data("keep".utf8).write(to: target.appendingPathComponent("keep.txt"))
            try await expectRefusal([file.path, "--invisible", "--no-tsa", "-o", target.path],
                                    message: "exists and is not a regular file", in: dir, input: file)
            #expect(try listing(target) == ["keep.txt"])
        }
    }

    @Test func cliRefusesBadOutputDirectories() async throws {
        try await sandbox { dir, file in
            try await expectRefusal([file.path, "--invisible", "--no-tsa", "-o", dir.appendingPathComponent("missing/out.pdf").path],
                                    message: "output directory does not exist", in: dir, input: file)
            let locked = dir.appendingPathComponent("locked")
            try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
            try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: locked.path)
            try await expectRefusal([file.path, "--invisible", "--no-tsa", "-o", locked.appendingPathComponent("out.pdf").path],
                                    message: "output directory is not writable", in: dir, input: file)
            #expect(try listing(locked).isEmpty)
        }
    }

    @Test func cliRejectsInconsistentVisibilityArguments() async throws {
        try await sandbox { dir, file in
            let out = ["-o", dir.appendingPathComponent("out.pdf").path]
            let cases: [([String], String)] = [
                (["--invisible", "--rect", "1,2,3,4"], "--invisible cannot be combined"),
                (["--invisible", "--image", "x.png"], "--invisible cannot be combined"),
                (["--rect", "1,2,3,4"], "--rect requires --image"),
                ([], "specify either --invisible or a visible signature"),
                (["--rect", "1,2,0,4", "--image", "x.png"], "--rect must be x,y,w,h"),
            ]
            for (args, message) in cases {
                try await expectRefusal([file.path] + out + args, message: message, in: dir, input: file)
            }
        }
    }

    @Test func cliTestHelperRefusesUnsafeLaunches() async throws {
        await #expect(throws: ExternalTools.ToolError.self) { _ = try await CLI.run(["sign", "x.pdf"]) }
        await #expect(throws: ExternalTools.ToolError.self) {
            _ = try await CLI.run(["sign", "x.pdf", "--lib", "/Users/me/Library/EIDSign/drivers/libbit4xpki.dylib"])
        }
    }
}
