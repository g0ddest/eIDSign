import Foundation

/// Rewrites catalog containers (arrays, dictionaries) in an incremental update, in the object where they live.
/// A dangling / free / wrong-generation reference is never adopted: a direct value is written instead.
enum PDFContainerUpdate {
    /// Follows references from `entry` to the object that actually holds the value; returns its ref (if any) and value.
    static func locate(_ file: PDFFile, _ entry: PDFObject?) throws -> (ref: ObjRef?, value: PDFObject) {
        var ref: ObjRef?
        var current = entry ?? .null
        var hops = 0
        while case .ref(let r) = current {
            hops += 1
            guard hops <= 32 else { throw PDFError.malformed("reference chain too long") }
            ref = r
            current = try file.object(r)
        }
        // A dangling / free / wrong-generation reference reads as null: never write over that object number.
        if case .null = current { return (nil, .null) }
        return (ref, current)
    }

    /// An array with `items` appended, replaced where it lives (indirect arrays stay indirect). An array living in one of
    /// the `protected` objects is never rewritten: a direct copy with the items appended is returned instead.
    static func appended(_ update: inout IncrementalUpdate, file: PDFFile, entry: PDFObject?,
                         items: [PDFObject], protected: Set<ObjRef> = []) throws -> PDFObject {
        let (ref, value) = try locate(file, entry)
        let array = (value.arrayValue ?? []) + items
        if let ref, !protected.contains(ref) { update.set(ref, .array(array)); return entry ?? .ref(ref) }
        return .array(array)
    }

    static func updatedDict(_ update: inout IncrementalUpdate, file: PDFFile, entry: PDFObject?,
                            _ transform: (inout IncrementalUpdate, PDFDict) throws -> PDFDict) throws -> PDFObject {
        let (ref, value) = try locate(file, entry)
        let dict = try transform(&update, value.dictValue ?? PDFDict())
        if let ref { update.set(ref, .dict(dict)); return entry ?? .ref(ref) }
        return .dict(dict)
    }

    /// The catalog's /Extensions with `/ESIC << /BaseVersion /1.7 /ExtensionLevel n >>`, never lowering an existing
    /// level and keeping other developer extensions.
    static func extensions(_ update: inout IncrementalUpdate, file: PDFFile, entry: PDFObject?,
                           minimumESICLevel: Int) throws -> PDFObject {
        try updatedDict(&update, file: file, entry: entry) { _, ext in
            var ext = ext
            let existing = try file.resolve(ext["ESIC"] ?? .null).dictValue
            let level = try file.resolve(existing?["ExtensionLevel"] ?? .null).intValue ?? 0
            var esic = existing ?? PDFDict()
            esic["BaseVersion"] = .name("1.7")
            esic["ExtensionLevel"] = .int(max(level, minimumESICLevel))
            ext["ESIC"] = .dict(esic)
            return ext
        }
    }
}
