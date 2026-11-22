import CoreGraphics
import Foundation
import Testing
@testable import EIDSignCore

/// Signs every PDF below `EIDSIGN_SWEEP_DIR` (recursively) with the software test key and a visible stamp on the last
/// page, and checks the result with pdfsig and qpdf. Default B-B (no network); `EIDSIGN_SWEEP_LTV=1` signs B-LT against
/// the local servers (`scripts/test-env.sh up`: TSA, OCSP, CRL/AIA on 127.0.0.1) and also requires pyHanko's AdES
/// validation to judge our signature VALID. Input files are only read in place, never copied; files are reported by
/// 1-based index in the sorted list, never by name.
@Suite struct SweepTests {
    enum Mode: String { case bb = "B-B", blt = "B-LT" }
    static var mode: Mode { ProcessInfo.processInfo.environment["EIDSIGN_SWEEP_LTV"] == "1" ? .blt : .bb }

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

    /// qpdf warning/error lines (`WARNING: ...`, fatal `qpdf: ...`) with the temporary file path and numbers stripped.
    private static func qpdfLines(_ r: ExternalTools.Result) -> Set<String> {
        Set((r.stderr + "\n" + r.stdout).split(separator: "\n").map(String.init)
            .filter { $0.hasPrefix("WARNING") || ($0.hasPrefix("qpdf:") && !$0.contains("operation succeeded")) || $0.contains("rror") }
            .map { line in
                var l = line
                if let range = l.range(of: "in.pdf") { l = String(l[range.upperBound...]) }
                l = l.replacingOccurrences(of: "[0-9]+", with: "#", options: .regularExpression)
                // qpdf words one dictionary-key problem differently when it meets the object while reconstructing a
                // damaged input and when it reads it through an xref (our rebuilt table): the same warning.
                l = l.replacingOccurrences(of: "expected dictionary keys? but found non-name objects?;.*",
                                           with: "expected dictionary key but found non-name object", options: .regularExpression)
                // qpdf words the recovery of an unparsable token differently depending on the surrounding state.
                return l.replacingOccurrences(of: "treating as [a-z]+", with: "treating as X", options: .regularExpression)
            })
    }

    /// `qpdf --check` on the input where it lies (never a copy of it); its path is replaced by the placeholder the
    /// temporary-file checks use, so input and output messages compare equal and no file name is printed.
    private static func qpdfCheckInPlace(_ url: URL) async throws -> ExternalTools.Result {
        var r = try await ExternalTools.run("qpdf", ["--check", url.path])
        r.stdout = r.stdout.replacingOccurrences(of: url.path, with: "/tmp/in.pdf")
        r.stderr = r.stderr.replacingOccurrences(of: url.path, with: "/tmp/in.pdf")
        return r
    }

    /// Exit statuses ranked by severity: 0 (clean) < 3 (warnings) < 2 (errors).
    private static func qpdfRank(_ status: Int32) -> Int { status == 0 ? 0 : status == 3 ? 1 : 2 }

    /// The output fails when it has a line the input lacks or exits worse than the input. The single exception is
    /// qpdf's "widget annotation is not reachable from /AcroForm", tolerated only when the input catalog has no
    /// /AcroForm: qpdf reports it only once /AcroForm exists, and the input's own signature widgets are then orphans
    /// because our signature created the /AcroForm. With an input /AcroForm it would mean we dropped real fields.
    static func qpdfSummary(input: ExternalTools.Result, output: ExternalTools.Result, inputHasAcroForm: Bool) -> (text: String, failure: Bool) {
        if output.status == 0 { return ("qpdf ok", false) }
        let isOrphan: (String) -> Bool = { $0.contains("widget annotation is not reachable from /AcroForm") }
        let fresh = qpdfLines(output).subtracting(qpdfLines(input))
        let real = inputHasAcroForm ? fresh : fresh.filter { !isOrphan($0) }
        if !real.isEmpty {
            return ("qpdf NEW \(output.status == 2 ? "ERRORS" : "WARNINGS"): " + real.sorted().prefix(2).joined(separator: " | "), true)
        }
        let onlyTolerated = !fresh.isEmpty && output.status == 3
        if qpdfRank(output.status) > qpdfRank(input.status), !onlyTolerated {
            return ("qpdf WORSE STATUS (input \(input.status), output \(output.status))", true)
        }
        if onlyTolerated { return ("qpdf warnings (orphan widgets of input)", false) }
        return ("qpdf status \(output.status) (input \(input.status))", false)
    }

    /// pyHanko's verdict for one field of `adesverify --pretty-print` output, which prints one block per signature:
    /// a `Field N: <name>` header framed by `=` lines, ending in "The signature is judged VALID." (or "INVALID.").
    static func adesVerdict(_ output: String, field: String) -> String? {
        let lines = output.components(separatedBy: "\n")
        guard let start = lines.firstIndex(where: { $0.hasPrefix("Field ") && $0.hasSuffix(": \(field)") }) else { return nil }
        var end = lines.count
        for index in (start + 1)..<lines.count where lines[index].hasPrefix("Field ") {
            let frame = lines[index - 1]
            if !frame.isEmpty, frame.allSatisfy({ $0 == "=" }) { end = index - 1; break }
        }
        let block = lines[start..<end]
        if block.contains("The signature is judged VALID.") { return "VALID" }
        if block.contains("The signature is judged INVALID.") { return "INVALID" }
        return "no verdict"
    }

    /// pyHanko's reason when it gives no VALID verdict, for the failure row: the error line of our field, else the
    /// file-level error; certificate names blanked, at most 140 characters.
    static func adesReason(_ result: ExternalTools.Result) -> String {
        let lines = (result.stdout + "\n" + result.stderr).split(separator: "\n").map(String.init)
        let line = lines.first { $0.hasPrefix("An error occurred while validating this signature:") }
            ?? lines.first { $0.hasPrefix("Error message: ") } ?? lines.last { $0.hasPrefix("Error: ") } ?? ""
        let blanked = line.replacingOccurrences(of: "(CN=|Common Name: )[^,\\]]*", with: "$1…", options: .regularExpression)
        return String(blanked.prefix(140))
    }

    private static func sweepOne(_ url: URL, mode: Mode, signer: PAdESSigner, identity: SigningIdentity,
                                 image: CGImage) async -> (result: String, failed: Bool) {
        do {
            let data = try Data(contentsOf: url, options: .mappedIfSafe)
            let model: PDFDocumentModel
            do { model = try PDFDocumentModel(data: data) } catch PDFError.encrypted { return ("skipped(encrypted)", false) }
            guard let last = model.pages.last else { return ("FAILED(no pages)", true) }
            let fieldName = model.uniqueSignatureFieldName()   // the name the signer gives our field
            let field = SignatureFieldSpec(
                pageIndex: last.index, rect: stampRect(for: last), appearance: StampAppearance(image: image),
                signerName: "Ion Popescu", reason: "Sweep", location: "Chisinau")
            var options = SigningOptions.test                     // local TSA; LTV on
            if mode == .bb { options.tsaURL = nil }
            let signed: SigningResult
            do {
                signed = try await signer.sign(pdf: data, field: field, identity: identity, options: options, pin: TestEnv.pin)
            } catch PDFError.encrypted { return ("skipped(encrypted)", false)
            } catch PDFError.certifiedNoChangesAllowed { return ("skipped(certified, no changes allowed)", false) }
            guard signed.level.rawValue == mode.rawValue, signed.warnings.isEmpty else {
                return ("FAILED(level \(signed.level.rawValue), warnings \(signed.warnings))", true)
            }

            let catalog = try model.file.resolve(.ref(model.catalogRef)).dictValue
            let hasAcroForm = catalog?["AcroForm"] != nil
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
            var pyhankoFailure: String?
            if mode == .blt {
                // Only our field's verdict counts: earlier signatures chain to roots other than the test root.
                let root = try Data(contentsOf: TestEnv.fixtures.appendingPathComponent("pki/root-ca.pem"))
                let ades = try await ExternalTools.pyhankoAdESVerify(signed.pdf, trust: root)
                let verdict = adesVerdict(ades.stdout, field: fieldName) ?? "field not found (status \(ades.status))"
                // Recorded below, after qpdf has looked at the output too: a pyHanko failure must not skip qpdf.
                if verdict != "VALID" { pyhankoFailure = "pyHanko adesverify: \(verdict); \(adesReason(ades))" }
            }
            let qIn = try await qpdfCheckInPlace(url), qOut = try await ExternalTools.qpdfCheck(signed.pdf)
            let q = qpdfSummary(input: qIn, output: qOut, inputHasAcroForm: hasAcroForm)
            if let pyhankoFailure {
                return ("FAILED(\(pyhankoFailure)" + (q.failure ? "; \(q.text)" : "") + ")", true)
            }
            if q.failure { return ("FAILED(\(q.text))", true) }
            return ("signed+valid (\(signed.level.rawValue), \(valid) sig, \(q.text))", false)
        } catch {
            return ("FAILED(\(error))", true)
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["EIDSIGN_SWEEP_DIR"] != nil)) func sweep() async throws {
        let dir = try #require(ProcessInfo.processInfo.environment["EIDSIGN_SWEEP_DIR"])
        let files = Self.pdfFiles(in: URL(fileURLWithPath: dir))
        let mode = Self.mode
        let signer = try TestEnv.signer(http: mode == .blt ? URLSessionHTTPClient() : FakeHTTPClient.pki())
        let identity = try TestEnv.identity("signer-rsa")
        let image = Self.stampImage()

        var rows: [String] = [], failures: [String] = []
        for (offset, url) in files.enumerated() {
            let (result, failed) = await Self.sweepOne(url, mode: mode, signer: signer, identity: identity, image: image)
            rows.append("#\(offset + 1)\t\(result)")
            if failed { failures.append("#\(offset + 1): \(result)") }
        }
        print("=== SWEEP \(mode.rawValue) (\(files.count) files, by 1-based index in the sorted list) ===")
        rows.forEach { print($0) }
        let signedCount = rows.filter { $0.contains("\tsigned+valid") }.count
        let skipped = rows.filter { $0.contains("\tskipped") }.count
        print("=== \(mode.rawValue): signed \(signedCount), skipped \(skipped), failed \(failures.count) ===")
        #expect(!files.isEmpty)
        #expect(failures.isEmpty, Comment(rawValue: failures.joined(separator: "\n")))
    }

    @Test func adesVerdictReadsOnlyTheNamedField() {
        let output = """
            ===================
            Field 1: Signature1
            ===================


            Bottom line
            -----------
            The signature is judged INVALID.

            ===================
            Field 2: Signature2
            ===================


            Bottom line
            -----------
            The signature is judged VALID.
            """
        #expect(Self.adesVerdict(output, field: "Signature2") == "VALID")
        #expect(Self.adesVerdict(output, field: "Signature1") == "INVALID")
        #expect(Self.adesVerdict(output, field: "Signature3") == nil)

        let fieldError = ExternalTools.Result(status: 1, stdout: "An error occurred while validating this signature: hybrid", stderr: "Error: Validation failed")
        #expect(Self.adesReason(fieldError) == "An error occurred while validating this signature: hybrid")
        let fileError = ExternalTools.Result(status: 1, stdout: "", stderr: "Error message: bad [cert context: Common Name: Someone, x]\nError: Failed")
        #expect(Self.adesReason(fileError) == "Error message: bad [cert context: Common Name: …, x]")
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

    // MARK: qpdf comparison rules

    private static func qpdf(_ status: Int32, _ lines: [String]) -> ExternalTools.Result {
        ExternalTools.Result(status: status, stdout: "", stderr: lines.joined(separator: "\n"))
    }

    private static let damaged = "WARNING: /tmp/x/in.pdf: file is damaged"
    private static let orphan = "WARNING: /tmp/x/in.pdf, object 46 0 at offset 100: this widget annotation is not reachable from /AcroForm in the document catalog"

    @Test func newFatalErrorFailsEvenWhenInputHadTheSameWarnings() {
        let input = Self.qpdf(3, [Self.damaged])
        let output = Self.qpdf(2, [Self.damaged, "qpdf: /tmp/y/in.pdf: unable to find trailer dictionary while recovering damaged file"])
        #expect(Self.qpdfSummary(input: input, output: output, inputHasAcroForm: false).failure)
        // same exit status 2 without any visible line must fail too when the input exited better
        #expect(Self.qpdfSummary(input: input, output: Self.qpdf(2, [Self.damaged]), inputHasAcroForm: false).failure)
        #expect(Self.qpdfSummary(input: Self.qpdf(0, []), output: Self.qpdf(3, [Self.damaged]), inputHasAcroForm: false).failure)
    }

    @Test func sameOrBetterStatusPasses() {
        let w = Self.qpdf(3, [Self.damaged])
        #expect(!Self.qpdfSummary(input: w, output: w, inputHasAcroForm: false).failure)
        #expect(!Self.qpdfSummary(input: Self.qpdf(2, [Self.damaged]), output: w, inputHasAcroForm: false).failure)
        #expect(!Self.qpdfSummary(input: w, output: Self.qpdf(0, []), inputHasAcroForm: false).failure)
        let both = Self.qpdf(2, ["qpdf: in.pdf: broken beyond repair"])
        #expect(!Self.qpdfSummary(input: both, output: both, inputHasAcroForm: false).failure)
    }

    /// qpdf words one dictionary-key quirk of the input differently when it reads the object while reconstructing the
    /// damaged original and when it reads it through our rebuilt table: the same warning, not a new one.
    @Test func qpdfWordingsOfOneDictionaryKeyQuirkAreTheSameWarning() {
        let input = Self.qpdf(3, ["WARNING: /tmp/x/in.pdf (object 291 0, offset 52024): expected dictionary keys but found non-name objects; ignoring"])
        let output = Self.qpdf(3, ["WARNING: /tmp/y/in.pdf (object 291 0, offset 52013): expected dictionary key but found non-name object; inserting key /QPDFFake1"])
        #expect(!Self.qpdfSummary(input: input, output: output, inputHasAcroForm: false).failure)
        // A non-name key in an output whose input had no such quirk is still new.
        #expect(Self.qpdfSummary(input: Self.qpdf(3, [Self.damaged]), output: output, inputHasAcroForm: false).failure)
    }

    @Test func orphanWidgetWarningIsToleratedOnlyWithoutInputAcroForm() {
        let output = Self.qpdf(3, [Self.orphan])
        #expect(!Self.qpdfSummary(input: Self.qpdf(0, []), output: output, inputHasAcroForm: false).failure)
        #expect(Self.qpdfSummary(input: Self.qpdf(0, []), output: output, inputHasAcroForm: true).failure)
    }
}
