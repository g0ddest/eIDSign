import Foundation
import Testing
@testable import MDSignCore

/// Drives the real `mdsign` executable (built alongside the tests by `swift test`).
private enum CLI {
    static var binary: String { TestEnv.repoRoot.appendingPathComponent(".build/debug/mdsign").path }
    static var softHSMConf: String { TestEnv.repoRoot.appendingPathComponent(".build/softhsm/softhsm2.conf").path }

    static func run(_ args: [String], stdin: String? = nil) async throws -> ExternalTools.Result {
        try await ExternalTools.run(binary, args, stdin: stdin.map { Data($0.utf8) }, env: ["SOFTHSM2_CONF": softHSMConf])
    }

    static func temporaryDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("mdsign-cli-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func makeStamp(in dir: URL) async throws -> URL {
        let png = dir.appendingPathComponent("stamp.png")
        let r = try await ExternalTools.run("swift", [TestEnv.repoRoot.appendingPathComponent("scripts/make-sample-stamp.swift").path, png.path])
        #expect(r.status == 0, Comment(rawValue: r.stderr))
        return png
    }
}

@Suite struct EndToEndTests {
    @Test(.enabled(if: TestEnv.integration), arguments: ["01", "02"]) func endToEndSoftHSM(certID: String) async throws {
        let dir = try CLI.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let stamp = try await CLI.makeStamp(in: dir)
        let out = dir.appendingPathComponent("out.pdf")
        let input = TestEnv.fixtures.appendingPathComponent("pdf/multipage.pdf")

        let r = try await CLI.run(["sign", input.path, "--lib", TestEnv.softHSMLibrary, "--cert-id", certID, "--page", "2",
                             "--rect", "300,60,200,70", "--image", stamp.path, "--tsa", TestEnv.tsaURL.absoluteString,
                             "--pin-stdin", "-o", out.path], stdin: "1234\n")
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
        let out = dir.appendingPathComponent("out.pdf")
        let input = TestEnv.fixtures.appendingPathComponent("pdf/classic.pdf")

        let r = try await CLI.run(["sign", input.path, "--lib", TestEnv.softHSMLibrary, "--cert-id", "01", "--invisible", "--no-tsa",
                             "--pin-stdin", "-o", out.path], stdin: "0000\n")
        #expect(r.status != 0)
        #expect(r.stderr.contains("incorrect PIN"), Comment(rawValue: r.stderr))
        #expect(!FileManager.default.fileExists(atPath: out.path))
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).isEmpty)   // no temporary leftovers
    }

    @Test func cliRefusesOutputEqualToInput() async throws {
        let dir = try CLI.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let original = try TestEnv.pdf("classic")
        let file = dir.appendingPathComponent("a.pdf")
        try original.write(to: file)
        // The same file through a different spelling.
        let alias = dir.appendingPathComponent("../\(dir.lastPathComponent)/./a.pdf")

        for target in [file.path, alias.path] {
            let r = try await CLI.run(["sign", file.path, "--invisible", "--no-tsa", "--pin-stdin", "-o", target], stdin: "1234\n")
            #expect(r.status != 0)
            #expect(r.stderr.contains("same as the input"), Comment(rawValue: r.stderr))
            #expect(try Data(contentsOf: file) == original)
        }
    }

    @Test func cliRejectsInconsistentVisibilityArguments() async throws {
        let input = TestEnv.fixtures.appendingPathComponent("pdf/classic.pdf").path
        for args in [["--invisible", "--rect", "1,2,3,4"], ["--invisible", "--image", "x.png"], ["--rect", "1,2,3,4"], []] {
            let r = try await CLI.run(["sign", input, "-o", "/nonexistent-dir/out.pdf"] + args)
            #expect(r.status != 0)
            #expect(r.stderr.contains("error:"), Comment(rawValue: r.stderr))
        }
    }
}
