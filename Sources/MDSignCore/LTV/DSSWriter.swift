import Foundation

/// Writes the PAdES Document Security Store (`/DSS` with /Certs, /OCSPs, /CRLs; no /VRI) as an incremental update.
public enum DSSWriter {
    /// `/Extensions /ESIC /ExtensionLevel` required for the DSS (ETSI EN 319 142-1).
    private static let esicLevel = 5

    public static func addDSS(to pdf: Data, revocation: RevocationData) throws -> Data {
        let model = try PDFDocumentModel(data: pdf)
        let file = model.file
        var update = IncrementalUpdate(file: file)
        guard var catalog = try file.object(model.catalogRef).dictValue else { throw PDFError.malformed("catalog") }

        let lists: [(key: String, items: [Data])] = [
            ("Certs", revocation.certificates), ("OCSPs", revocation.ocsps), ("CRLs", revocation.crls),
        ]
        let existingDSS = catalog["DSS"]
        var dss = try PDFContainerUpdate.updatedDict(&update, file: file, entry: existingDSS) { update, dict in
            var dict = dict
            for (key, items) in lists {
                if let entry = try merged(&update, file: file, entry: dict[key], items: items) { dict[key] = entry }
            }
            return dict
        }
        if existingDSS == nil, case .dict = dss {   // new /DSS is created indirect
            let ref = update.allocate()
            update.set(ref, dss)
            dss = .ref(ref)
        }
        catalog["DSS"] = dss
        catalog["Extensions"] = try PDFContainerUpdate.extensions(&update, file: file, entry: catalog["Extensions"],
                                                                  minimumESICLevel: esicLevel)
        update.set(model.catalogRef, .dict(catalog))
        return update.write().data
    }

    /// The array entry for `items` appended to what `entry` already holds (skipping items whose decoded bytes are present);
    /// nil when there is nothing to write and nothing existing to keep.
    private static func merged(_ update: inout IncrementalUpdate, file: PDFFile, entry: PDFObject?,
                               items: [Data]) throws -> PDFObject? {
        let existing = try PDFContainerUpdate.locate(file, entry).value.arrayValue ?? []
        var known = Set<Data>()
        for item in existing {
            if case .stream(let stream) = try file.resolve(item) {
                known.insert((try? stream.decodedData()) ?? stream.rawData)   // unsupported filter: raw bytes
            }
        }
        var added: [PDFObject] = []
        for bytes in items where known.insert(bytes).inserted {
            let ref = update.allocate()
            update.set(ref, .stream(PDFStream(dict: PDFDict([("Filter", .name("FlateDecode"))]), rawData: Flate.encode(bytes))))
            added.append(.ref(ref))
        }
        if added.isEmpty { return entry }
        return try PDFContainerUpdate.appended(&update, file: file, entry: entry, items: added)
    }
}
