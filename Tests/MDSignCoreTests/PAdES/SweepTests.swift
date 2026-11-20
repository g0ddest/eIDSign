import CoreGraphics
import Foundation
import Testing
@testable import MDSignCore

/// Signs every PDF below `MDSIGN_SWEEP_DIR` (recursively) with the software test key, B-B, a visible stamp on the
/// last page, and checks the result with pdfsig and qpdf. The input files are only read, never copied.
@Suite struct SweepTests {
    /// 600x210 px opaque stamp: dark border, light body.
    private static func stampImage() -> CGImage {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = CGContext(data: nil, width: 600, height: 210, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(red: 0.1, green: 0.2, blue: 0.5, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: 600, height: 210))
        ctx.setFillColor(red: 0.93, green: 0.95, blue: 1, alpha: 1)
        ctx.fill(CGRect(x: 6, y: 6, width: 588, height: 198))
        return ctx.makeImage()!
    }

    /// 200x70 pt, 36 pt from the bottom-right corner of the CropBox (unrotated user space), shrunk for tiny pages.
    static func stampRect(for page: PDFPageInfo) -> CGRect {
        let box = page.cropBox
        let width = min(200, max(box.width - 2, 1)), height = min(70, max(box.height - 2, 1))
        let margin = min(36, max(0, min(box.width - width, box.height - height) / 2))
        return CGRect(x: box.maxX - margin - width, y: box.minY + margin, width: width, height: height)
    }

    private static func pdfFiles(in root: URL) -> [URL] {
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey]) else { return [] }
        var files: [URL] = []
        for case let url as URL in walker where url.pathExtension.lowercased() == "pdf" {
            if (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true { files.append(url) }
        }
        return files.sorted { $0.path < $1.path }
    }

    /// qpdf warning/error lines with the (temporary) file path stripped.
    private static func qpdfLines(_ r: ExternalTools.Result) -> Set<String> {
        Set((r.stderr + "\n" + r.stdout).split(separator: "\n").map(String.init)
            .filter { $0.hasPrefix("WARNING") || $0.contains("rror") }
            .map { line in
                var l = line
                if let range = l.range(of: "in.pdf") { l = String(l[range.upperBound...]) }
                l = l.replacingOccurrences(of: "[0-9]+", with: "#", options: .regularExpression)
                // qpdf words the recovery of an unparsable token differently depending on the surrounding state.
                return l.replacingOccurrences(of: "treating as [a-z]+", with: "treating as X", options: .regularExpression)
            })
    }

    /// A warning that only the output has is a failure, except qpdf's "widget annotation is not reachable from
    /// /AcroForm": the input already carries such orphan widgets and only gains an /AcroForm from our signature.
    private static func qpdfSummary(input: ExternalTools.Result, output: ExternalTools.Result) -> (text: String, failure: Bool) {
        if output.status == 0 { return ("qpdf ok", false) }
        let inLines = qpdfLines(input)
        let isOrphan: (String) -> Bool = { $0.contains("widget annotation is not reachable from /AcroForm") }
        let fresh = qpdfLines(output).subtracting(inLines)
        let real = fresh.filter { !isOrphan($0) }
        if !real.isEmpty { return ("qpdf NEW \(output.status == 2 ? "ERRORS" : "WARNINGS"): " + real.sorted().prefix(2).joined(separator: " | "), true) }
        if fresh.contains(where: isOrphan) { return ("qpdf warnings (orphan widgets of input)", false) }
        return (input.status == 2 ? "qpdf errors in input too" : "qpdf warnings as input", false)
    }

    private static func sweepOne(_ url: URL, signer: PAdESSigner, identity: SigningIdentity, image: CGImage) async -> (result: String, failed: Bool) {
        do {
            let data = try Data(contentsOf: url, options: .mappedIfSafe)
            let model: PDFDocumentModel
            do { model = try PDFDocumentModel(data: data) } catch PDFError.encrypted { return ("skipped(encrypted)", false) }
            guard let last = model.pages.last else { return ("FAILED(no pages)", true) }
            let field = SignatureFieldSpec(
                pageIndex: last.index, rect: stampRect(for: last), appearance: StampAppearance(image: image),
                signerName: "Ion Popescu", reason: "Sweep", location: "Chisinau")
            var options = SigningOptions(); options.tsaURL = nil
            let signed: SigningResult
            do {
                signed = try await signer.sign(pdf: data, field: field, identity: identity, options: options, pin: TestEnv.pin)
            } catch PDFError.encrypted { return ("skipped(encrypted)", false)
            } catch PDFError.certifiedNoChangesAllowed { return ("skipped(certified, no changes allowed)", false) }

            let sig = try await ExternalTools.pdfsig(signed.pdf)
            let listed = sig.stdout.components(separatedBy: "\nSignature #").count - 1
                + (sig.stdout.hasPrefix("Signature #") ? 1 : 0)
            let valid = sig.stdout.components(separatedBy: "Signature is Valid.").count - 1
            let expected = model.signedFieldCount + 1
            // Pre-existing empty signature fields are listed by pdfsig but are not signatures.
            let unsignedFields = sig.stdout.components(separatedBy: "The signature form field is not signed.").count - 1
            guard listed - unsignedFields == expected, valid == expected else {
                return ("FAILED(pdfsig: \(valid) valid of \(listed - unsignedFields) signatures, expected \(expected))", true)
            }
            let qIn = try await ExternalTools.qpdfCheck(data), qOut = try await ExternalTools.qpdfCheck(signed.pdf)
            let q = qpdfSummary(input: qIn, output: qOut)
            if q.failure, let dump = ProcessInfo.processInfo.environment["MDSIGN_SWEEP_DUMP"] {   // diagnostics only
                try? signed.pdf.write(to: URL(fileURLWithPath: dump).appendingPathComponent("\(url.lastPathComponent).out.pdf"))
            }
            if q.failure { return ("FAILED(\(q.text))", true) }
            return ("signed+valid (\(valid) sig, \(q.text))", false)
        } catch {
            return ("FAILED(\(error))", true)
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["MDSIGN_SWEEP_DIR"] != nil)) func sweep() async throws {
        let dir = try #require(ProcessInfo.processInfo.environment["MDSIGN_SWEEP_DIR"])
        let files = Self.pdfFiles(in: URL(fileURLWithPath: dir))
        let signer = try TestEnv.signer(http: FakeHTTPClient.pki())
        let identity = try TestEnv.identity("signer-rsa")
        let image = Self.stampImage()

        var rows: [String] = [], failures: [String] = []
        for url in files {
            let name = url.path.replacingOccurrences(of: dir, with: "")
            let (result, failed) = await Self.sweepOne(url, signer: signer, identity: identity, image: image)
            rows.append("\(name)\t\(result)")
            if failed { failures.append("\(name): \(result)") }
        }
        print("=== SWEEP (\(files.count) files) ===")
        rows.forEach { print($0) }
        let signedCount = rows.filter { $0.contains("\tsigned+valid") }.count
        let skipped = rows.filter { $0.contains("\tskipped") }.count
        print("=== signed \(signedCount), skipped \(skipped), failed \(failures.count) ===")
        #expect(!files.isEmpty)
        #expect(failures.isEmpty, Comment(rawValue: failures.joined(separator: "\n")))
    }

    @Test func stampRectStaysInsideCropBox() {
        func page(_ box: CGRect) -> PDFPageInfo {
            PDFPageInfo(index: 0, ref: ObjRef(num: 1, gen: 0), mediaBox: box, cropBox: box, rotate: 0)
        }
        for box in [CGRect(x: 0, y: 0, width: 595, height: 842), CGRect(x: -20, y: 10, width: 300, height: 100),
                    CGRect(x: 0, y: 0, width: 50, height: 40)] {
            let r = Self.stampRect(for: page(box))
            #expect(box.contains(r), Comment(rawValue: "\(r) not in \(box)"))
        }
    }
}
