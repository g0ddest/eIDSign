import CryptoKit
import Foundation
import Testing
@testable import EIDSignCore

@Suite struct DSSWriterTests {
    private func dssDict(_ data: Data) throws -> PDFDict {
        let value = try #require(try TestPDF.catalog(data)["DSS"])
        return try #require(try TestPDF.resolve(data, value).dictValue)
    }

    private func decoded(_ data: Data, _ dict: PDFDict, _ key: String) throws -> [Data] {
        try TestPDF.streams(data, dict, key).map { try $0.decodedData() }
    }

    /// Applies `edit` to the catalog of `data` in an incremental update (`update.allocate()` for extra objects).
    private func editingCatalog(_ data: Data, _ edit: (inout PDFDict, inout IncrementalUpdate, PDFFile) throws -> Void) throws -> Data {
        let model = try PDFDocumentModel(data: data)
        var update = IncrementalUpdate(file: model.file)
        var catalog = try #require(try model.file.object(model.catalogRef).dictValue)
        try edit(&catalog, &update, model.file)
        update.set(model.catalogRef, .dict(catalog))
        return update.write().data
    }

    private func flate(_ bytes: Data, filtered: Bool = true) -> PDFObject {
        filtered ? .stream(PDFStream(dict: PDFDict([("Filter", .name("FlateDecode"))]), rawData: Flate.encode(bytes)))
                 : .stream(PDFStream(dict: PDFDict(), rawData: bytes))
    }

    @Test func writesDSS() throws {
        let src = try TestEnv.pdf("already-signed")
        let revocation = try RevocationData.fixture
        let out = try DSSWriter.addDSS(to: src, revocation: revocation)
        let dss = try dssDict(out)
        #expect(try decoded(out, dss, "Certs") == revocation.certificates)
        #expect(try decoded(out, dss, "OCSPs") == revocation.ocsps)
        #expect(try decoded(out, dss, "CRLs") == revocation.crls)
        #expect(dss["VRI"] == nil)
        for stream in try TestPDF.streams(out, dss, "CRLs") { #expect(stream.dict["Filter"] == .name("FlateDecode")) }
        #expect(try TestPDF.esicLevel(out) == 5)
        #expect(out.prefix(src.count) == src)
        // The DSS dictionary is indirect when created.
        #expect(try TestPDF.catalog(out)["DSS"]?.refValue != nil)
    }

    @Test func mergesExistingDSS() throws {
        let src = try TestEnv.pdf("already-signed")
        let revocation = try RevocationData.fixture
        let once = try DSSWriter.addDSS(to: src, revocation: revocation)
        let twice = try DSSWriter.addDSS(to: once, revocation: revocation)
        let dss = try dssDict(twice)
        #expect(try TestPDF.streams(twice, dss, "Certs").count == 3)
        #expect(try TestPDF.streams(twice, dss, "OCSPs").count == 1)
        #expect(try TestPDF.streams(twice, dss, "CRLs").count == 2)
        #expect(twice.prefix(once.count) == once)

        var more = revocation
        more.crls.append(Data(repeating: 0x30, count: 40))
        let third = try DSSWriter.addDSS(to: twice, revocation: more)
        let dss3 = try dssDict(third)
        #expect(try TestPDF.streams(third, dss3, "CRLs").count == 3)
        #expect(try TestPDF.streams(third, dss3, "Certs").count == 3)
    }

    @Test func duplicatesWithinOneCallAreWrittenOnce() throws {
        var revocation = try RevocationData.fixture
        revocation.certificates += revocation.certificates
        let out = try DSSWriter.addDSS(to: TestEnv.pdf("classic"), revocation: revocation)
        #expect(try TestPDF.streams(out, dssDict(out), "Certs").count == 3)
    }

    @Test func emptyListsOmitTheirKeys() throws {
        let revocation = try RevocationData(certificates: [TestEnv.der("sub-ca")])
        let out = try DSSWriter.addDSS(to: TestEnv.pdf("classic"), revocation: revocation)
        let dss = try dssDict(out)
        #expect(dss["Certs"] != nil); #expect(dss["OCSPs"] == nil); #expect(dss["CRLs"] == nil)
    }

    @Test func existingIndirectDSSIsReplacedInPlace() throws {
        let revocation = try RevocationData.fixture
        let existingCert = revocation.certificates[0]
        let foreign = Data(repeating: 0x42, count: 30)
        var dssRef: ObjRef?, certsRef: ObjRef?
        let src = try editingCatalog(TestEnv.pdf("classic")) { catalog, update, _ in
            let c1 = update.allocate(), c2 = update.allocate()
            update.set(c1, flate(existingCert, filtered: false))   // no filter: compared by decoded (= raw) bytes
            update.set(c2, flate(foreign))
            let certs = update.allocate(), dss = update.allocate()
            update.set(certs, .array([.ref(c1), .ref(c2)]))
            update.set(dss, .dict(PDFDict([("Certs", .ref(certs)), ("Other", .int(7))])))
            catalog["DSS"] = .ref(dss)
            dssRef = dss; certsRef = certs
        }
        let out = try DSSWriter.addDSS(to: src, revocation: revocation)
        let catalog = try TestPDF.catalog(out)
        #expect(catalog["DSS"] == .ref(try #require(dssRef)))
        let dss = try dssDict(out)
        #expect(dss["Certs"] == .ref(try #require(certsRef)))
        #expect(dss["Other"] == .int(7))
        // existing 2 + 2 new (the first certificate is already there)
        #expect(try decoded(out, dss, "Certs") == [existingCert, foreign] + revocation.certificates.dropFirst())
        #expect(try TestPDF.streams(out, dss, "CRLs").count == 2)
    }

    @Test func unsupportedFilterIsComparedByRawBytes() throws {
        let revocation = try RevocationData.fixture
        let raw = Data(repeating: 0x55, count: 20)
        let src = try editingCatalog(TestEnv.pdf("classic")) { catalog, update, _ in
            let s = update.allocate()
            update.set(s, .stream(PDFStream(dict: PDFDict([("Filter", .name("LZWDecode"))]), rawData: raw)))
            catalog["DSS"] = .dict(PDFDict([("Certs", .array([.ref(s)]))]))
        }
        var withRaw = revocation
        withRaw.certificates = [raw] + revocation.certificates
        let out = try DSSWriter.addDSS(to: src, revocation: withRaw)
        #expect(try TestPDF.streams(out, dssDict(out), "Certs").count == 4)   // raw twin not duplicated: 1 + 3
    }

    @Test func danglingDSSReferenceIsNotAdopted() throws {
        let model = try PDFDocumentModel(data: TestEnv.pdf("classic"))
        // Right object number of the catalog, wrong generation: reads as null, but writing it would clobber the catalog.
        let dangling = PDFObject.ref(ObjRef(num: model.catalogRef.num, gen: 7))
        let src = try editingCatalog(TestEnv.pdf("classic")) { catalog, _, _ in catalog["DSS"] = dangling }
        let out = try DSSWriter.addDSS(to: src, revocation: .fixture)
        let catalog = try TestPDF.catalog(out)
        #expect(catalog["Pages"] != nil)
        #expect(catalog["DSS"]?.dictValue != nil)   // direct, not the dangling reference
        #expect(try TestPDF.streams(out, dssDict(out), "Certs").count == 3)
        _ = try PDFDocumentModel(data: out)
    }

    @Test func xrefStreamDocument() throws {
        let src = try TestEnv.pdf("objstm")
        let revocation = try RevocationData.fixture
        let out = try DSSWriter.addDSS(to: src, revocation: revocation)
        #expect(out.prefix(src.count) == src)
        #expect(try decoded(out, dssDict(out), "CRLs") == revocation.crls)
        #expect(try TestPDF.esicLevel(out) == 5)
        let model = try PDFDocumentModel(data: out)
        #expect(model.pages.count == (try PDFDocumentModel(data: src)).pages.count)
    }

    @Test func existingHigherESICLevelAndOtherExtensionsAreKept() throws {
        let src = try editingCatalog(TestEnv.pdf("classic")) { catalog, _, _ in
            catalog["Extensions"] = .dict(PDFDict([
                ("ESIC", .dict(PDFDict([("BaseVersion", .name("1.7")), ("ExtensionLevel", .int(8))]))),
                ("ADBE", .dict(PDFDict([("BaseVersion", .name("1.7")), ("ExtensionLevel", .int(3))])))]))
        }
        let out = try DSSWriter.addDSS(to: src, revocation: .fixture)
        #expect(try TestPDF.esicLevel(out) == 8)
        let f = try TestPDF.file(out)
        let ext = try #require(try f.resolve(TestPDF.catalog(out)["Extensions"] ?? .null).dictValue)
        #expect(ext["ADBE"] != nil)
    }

    @Test func encryptedAndGarbageInputThrow() throws {
        #expect(throws: PDFError.encrypted) { try DSSWriter.addDSS(to: TestEnv.pdf("encrypted-user"), revocation: .fixture) }
        #expect(throws: PDFError.self) { try DSSWriter.addDSS(to: Data("not a pdf".utf8), revocation: .fixture) }
    }

    @Test(.enabled(if: TestEnv.integration)) func signatureStillValid() async throws {
        let src = try TestEnv.pdf("already-signed")
        let out = try DSSWriter.addDSS(to: src, revocation: .fixture)
        let q = try await ExternalTools.qpdfCheck(out)
        #expect(q.status == 0, "\(q.stdout)\(q.stderr)")
        let result = try await ExternalTools.pdfsig(out)
        let text = result.stdout + result.stderr
        let first = try #require(text.range(of: "Signature #1"))
        let second = text.range(of: "Signature #2")
        let section = text[first.lowerBound..<(second?.lowerBound ?? text.endIndex)]
        #expect(section.contains("Signature is Valid."), "\(text)")
    }

    @Test(.enabled(if: TestEnv.integration)) func freshSignatureThenDSSIsValidAndLTV() async throws {
        let model = try PDFDocumentModel(data: TestEnv.pdf("classic"))
        var spec = SignatureFieldSpec.fixture()
        spec.signingDate = Date()   // revocation data is dated today; a future signing time would predate it
        let prepared = try SignaturePreparer.prepare(document: model, spec: spec)
        let chain = try [TestEnv.der("sub-ca"), TestEnv.der("root-ca")]
        let draft = try await CAdESSigner.sign(
            contentDigest: prepared.signedBytesDigest(), identity: TestEnv.identity("signer-rsa"), chainDER: chain,
            provider: SoftwareSigningProvider(name: "signer-rsa"), pin: TestEnv.pin)
        let signed = try prepared.embedding(cms: draft.encodedContentInfo(timestampToken: nil))
        let out = try DSSWriter.addDSS(to: signed, revocation: .fixture)
        #expect(out.prefix(signed.count) == signed)

        let q = try await ExternalTools.qpdfCheck(out)
        #expect(q.status == 0, "\(q.stdout)\(q.stderr)")
        let sig = try await ExternalTools.pdfsig(out)
        let text = sig.stdout + sig.stderr
        #expect(text.contains("Signature is Valid."), "\(text)")

        let trust = try Data(contentsOf: TestEnv.fixtures.appendingPathComponent("pki/root-ca.pem"))
        // pyHanko's AdES validation takes the revocation evidence from /DSS: it needs the DSS to succeed.
        let withDSS = try await ExternalTools.pyhankoAdESVerify(out, trust: trust)
        let withDSSText = withDSS.stdout + withDSS.stderr
        #expect(withDSS.status == 0, "\(withDSSText)")
        #expect(withDSSText.contains("Signature1") && withDSSText.contains("judged VALID"), "\(withDSSText)")
        let withoutDSS = try await ExternalTools.pyhankoAdESVerify(signed, trust: trust)
        #expect(withoutDSS.status != 0, "\(withoutDSS.stdout)\(withoutDSS.stderr)")
    }
}
