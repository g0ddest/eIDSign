import Foundation
import Testing
@testable import EIDSignCore

@Suite struct OutputNamingTests {
    @Test func outputNaming() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("eidsign-naming-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let source = tmp.appendingPathComponent("a.pdf")
        #expect(OutputNaming.signedURL(for: source).lastPathComponent == "a-signed.pdf")
        #expect(OutputNaming.signedURL(for: source).deletingLastPathComponent().path == tmp.path)

        try Data().write(to: tmp.appendingPathComponent("a-signed.pdf"))
        #expect(OutputNaming.signedURL(for: source).lastPathComponent == "a-signed-2.pdf")
        try Data().write(to: tmp.appendingPathComponent("a-signed-2.pdf"))
        #expect(OutputNaming.signedURL(for: source).lastPathComponent == "a-signed-3.pdf")

        #expect(OutputNaming.signedURL(for: tmp.appendingPathComponent("b.PDF")).lastPathComponent == "b-signed.PDF")
        #expect(OutputNaming.signedURL(for: tmp.appendingPathComponent("noext")).lastPathComponent == "noext-signed")
    }

    @Test func customSuffix() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("eidsign-naming-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let source = tmp.appendingPathComponent("a.pdf")
        #expect(OutputNaming.signedURL(for: source, suffix: "-semnat").lastPathComponent == "a-semnat.pdf")
        try Data().write(to: tmp.appendingPathComponent("a-semnat.pdf"))
        #expect(OutputNaming.signedURL(for: source, suffix: "-semnat").lastPathComponent == "a-semnat-2.pdf")
        #expect(OutputNaming.signedURL(for: tmp.appendingPathComponent("Договор.pdf")).lastPathComponent == "Договор-signed.pdf")
    }
}
