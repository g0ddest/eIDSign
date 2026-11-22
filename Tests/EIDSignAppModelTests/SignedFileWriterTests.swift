import Darwin
import Foundation
import Testing
@testable import EIDSignAppModel

@Suite struct SignedFileWriterTests {
    private let writer = SignedFileWriter()
    private let payload = Data("%PDF-signed".utf8)

    private func listing(_ dir: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted()
    }

    @Test func writerWritesNewFile() throws {
        let dir = try AppTestEnv.tmpDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let source = dir.appendingPathComponent("a.pdf")
        try Data("original".utf8).write(to: source)
        let target = dir.appendingPathComponent("a-signed.pdf")
        try writer.write(payload, to: target, source: source, replacingExisting: false)
        #expect(try Data(contentsOf: target) == payload)
        #expect(try listing(dir) == ["a-signed.pdf", "a.pdf"])
    }

    @Test func writerNeverOverwrites() throws {
        let dir = try AppTestEnv.tmpDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let source = dir.appendingPathComponent("a.pdf")
        let original = Data("original".utf8)
        try original.write(to: source)
        let existing = dir.appendingPathComponent("b.pdf")
        try Data("existing".utf8).write(to: existing)

        #expect(throws: SignedFileWriterError.destinationExists) {
            try writer.write(payload, to: existing, source: source, replacingExisting: false)
        }
        #expect(try Data(contentsOf: existing) == Data("existing".utf8))

        let link = dir.appendingPathComponent("link.pdf")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: source)
        let hardLink = dir.appendingPathComponent("hard.pdf")
        try FileManager.default.linkItem(at: source, to: hardLink)
        for replacing in [false, true] {
            for destination in [source, link, hardLink] {
                #expect(throws: SignedFileWriterError.wouldOverwriteOriginal) {
                    try writer.write(payload, to: destination, source: source, replacingExisting: replacing)
                }
            }
        }
        #expect(try Data(contentsOf: source) == original)
        #expect(try listing(dir) == ["a.pdf", "b.pdf", "hard.pdf", "link.pdf"])
    }

    @Test func writerRefusesSourceReachedThroughSymlinkedDirectory() throws {
        let dir = try AppTestEnv.tmpDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let real = dir.appendingPathComponent("real")
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        let source = real.appendingPathComponent("a.pdf")
        try Data("original".utf8).write(to: source)
        let alias = dir.appendingPathComponent("alias")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: real)
        #expect(throws: SignedFileWriterError.wouldOverwriteOriginal) {
            try writer.write(payload, to: alias.appendingPathComponent("a.pdf"), source: source, replacingExisting: true)
        }
        #expect(try Data(contentsOf: source) == Data("original".utf8))
    }

    @Test func writerReplacesOnlyWhenAsked() throws {
        let dir = try AppTestEnv.tmpDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let source = dir.appendingPathComponent("a.pdf")
        try Data("original".utf8).write(to: source)
        let target = dir.appendingPathComponent("t.pdf")
        try Data("old".utf8).write(to: target)
        try writer.write(payload, to: target, source: source, replacingExisting: true)
        #expect(try Data(contentsOf: target) == payload)
    }

    @Test func writerLeavesNoTempFiles() throws {
        let dir = try AppTestEnv.tmpDir(); defer { chmod(dir.path, 0o755); try? FileManager.default.removeItem(at: dir) }
        let source = dir.appendingPathComponent("a.pdf")
        try Data("original".utf8).write(to: source)
        let existing = dir.appendingPathComponent("b.pdf")
        try Data("existing".utf8).write(to: existing)
        try writer.write(payload, to: dir.appendingPathComponent("ok.pdf"), source: source, replacingExisting: false)
        #expect(throws: SignedFileWriterError.destinationExists) {
            try writer.write(payload, to: existing, source: source, replacingExisting: false)
        }
        #expect(throws: SignedFileWriterError.wouldOverwriteOriginal) {
            try writer.write(payload, to: source, source: source, replacingExisting: true)
        }
        #expect(try listing(dir) == ["a.pdf", "b.pdf", "ok.pdf"])

        chmod(dir.path, 0o555)
        #expect(throws: (any Error).self) {
            try writer.write(payload, to: dir.appendingPathComponent("denied.pdf"), source: source, replacingExisting: false)
        }
        #expect(try listing(dir) == ["a.pdf", "b.pdf", "ok.pdf"])
    }

    @Test func writerReportsMissingDirectoryAsIOError() throws {
        let dir = try AppTestEnv.tmpDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let source = dir.appendingPathComponent("a.pdf")
        try Data("original".utf8).write(to: source)
        let target = dir.appendingPathComponent("missing/out.pdf")
        do {
            try writer.write(payload, to: target, source: source, replacingExisting: false)
            Issue.record("expected an error")
        } catch let error as SignedFileWriterError {
            guard case .io = error else { Issue.record("expected .io, got \(error)"); return }
        }
    }

    @Test func writerDoesNotInheritLoosePermissions() throws {
        let dir = try AppTestEnv.tmpDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let source = dir.appendingPathComponent("a.pdf")
        try Data("original".utf8).write(to: source)
        chmod(source.path, 0o777)
        let target = dir.appendingPathComponent("a-signed.pdf")
        try writer.write(payload, to: target, source: source, replacingExisting: false)
        let mode = try #require(FileManager.default.attributesOfItem(atPath: target.path)[.posixPermissions] as? Int)
        #expect(mode & 0o111 == 0)
        #expect(mode & 0o022 == 0)
        #expect(mode & 0o600 == 0o600)
    }

    // MARK: Volumes without exclusive rename

    private func noExclusiveVolume(code: Int32 = ENOTSUP, renameFails: Bool = false) -> SignedFileWriter {
        SignedFileWriter(syscalls: .init(
            renameExclusive: { _, _ in errno = code; return -1 },
            link: { _, _ in errno = code; return -1 },
            rename: { from, to in
                if renameFails { errno = EIO; return -1 }
                return Darwin.rename(from, to)
            }))
    }

    @Test(arguments: [ENOTSUP, EPERM, EXDEV])
    func writerFallsBackToPlaceholderWhenNeitherRenameNorLinkWork(code: Int32) throws {
        let dir = try AppTestEnv.tmpDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let source = dir.appendingPathComponent("a.pdf")
        try Data("original".utf8).write(to: source)
        let target = dir.appendingPathComponent("a-signed.pdf")
        try noExclusiveVolume(code: code).write(payload, to: target, source: source, replacingExisting: false)
        #expect(try Data(contentsOf: target) == payload)
        #expect(try listing(dir) == ["a-signed.pdf", "a.pdf"])
    }

    @Test func placeholderPathNeverOverwrites() throws {
        let dir = try AppTestEnv.tmpDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let source = dir.appendingPathComponent("a.pdf")
        try Data("original".utf8).write(to: source)
        let existing = dir.appendingPathComponent("b.pdf")
        try Data("existing".utf8).write(to: existing)
        #expect(throws: SignedFileWriterError.destinationExists) {
            try noExclusiveVolume().write(payload, to: existing, source: source, replacingExisting: false)
        }
        #expect(try Data(contentsOf: existing) == Data("existing".utf8))
        #expect(try listing(dir) == ["a.pdf", "b.pdf"])
    }

    @Test func placeholderPathCleansUpWhenFinalRenameFails() throws {
        let dir = try AppTestEnv.tmpDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let source = dir.appendingPathComponent("a.pdf")
        try Data("original".utf8).write(to: source)
        let target = dir.appendingPathComponent("a-signed.pdf")
        do {
            try noExclusiveVolume(renameFails: true).write(payload, to: target, source: source, replacingExisting: false)
            Issue.record("expected an error")
        } catch let error as SignedFileWriterError {
            guard case .io = error else { Issue.record("expected .io, got \(error)"); return }
        }
        #expect(try listing(dir) == ["a.pdf"])
    }

    @Test func unrelatedExclusiveRenameErrorIsNotMasked() throws {
        let dir = try AppTestEnv.tmpDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let source = dir.appendingPathComponent("a.pdf")
        try Data("original".utf8).write(to: source)
        #expect(throws: (any Error).self) {
            try noExclusiveVolume(code: EIO).write(payload, to: dir.appendingPathComponent("x.pdf"), source: source,
                                                  replacingExisting: false)
        }
        #expect(try listing(dir) == ["a.pdf"])
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["EIDSIGN_EXFAT_TEST"] == "1"))
    func writerWorksOnExFAT() throws {
        let dir = try AppTestEnv.tmpDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let image = dir.appendingPathComponent("x.dmg"), mount = dir.appendingPathComponent("mnt")
        try FileManager.default.createDirectory(at: mount, withIntermediateDirectories: true)
        try Self.hdiutil(["create", "-size", "20m", "-fs", "ExFAT", "-volname", "MDSX", "-ov", image.path])
        try Self.hdiutil(["attach", image.path, "-mountpoint", mount.path, "-nobrowse"])
        defer { _ = try? Self.hdiutil(["detach", mount.path]) }

        let source = mount.appendingPathComponent("doc.pdf")
        try Data("original".utf8).write(to: source)
        let target = mount.appendingPathComponent("doc-signed.pdf")
        try writer.write(payload, to: target, source: source, replacingExisting: false)
        #expect(try Data(contentsOf: target) == payload)
        #expect(throws: SignedFileWriterError.destinationExists) {
            try writer.write(Data("other".utf8), to: target, source: source, replacingExisting: false)
        }
        #expect(try Data(contentsOf: target) == payload)
        #expect(try Data(contentsOf: source) == Data("original".utf8))
        #expect(try listing(mount).filter { !$0.hasPrefix(".") || $0.hasPrefix(".eidsign") } == ["doc-signed.pdf", "doc.pdf"])
    }

    @discardableResult
    private static func hdiutil(_ args: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        process.arguments = args
        let out = Pipe()
        process.standardOutput = out
        process.standardError = out
        try process.run()
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw AppTestEnv.ToolError(description: "hdiutil \(args): \(text)") }
        return text
    }
}
