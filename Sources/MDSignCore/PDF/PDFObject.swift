import Foundation

public struct ObjRef: Hashable, Sendable, Comparable {
    public let num: Int
    public let gen: Int

    public init(num: Int, gen: Int) {
        self.num = num
        self.gen = gen
    }

    public static func < (a: ObjRef, b: ObjRef) -> Bool {
        (a.num, a.gen) < (b.num, b.gen)
    }
}

public indirect enum PDFObject: Equatable, Sendable {
    /// `name`: по одному Unicode-скаляру на байт (U+0000–U+00FF, Latin-1) после декодирования #xx.
    case null, bool(Bool), int(Int), real(Double), name(String), string(Data), hexString(Data),
         array([PDFObject]), dict(PDFDict), ref(ObjRef), stream(PDFStream)

    public var dictValue: PDFDict? {
        switch self {
        case .dict(let d): d
        case .stream(let s): s.dict
        default: nil
        }
    }
    public var arrayValue: [PDFObject]? { if case .array(let a) = self { a } else { nil } }
    public var intValue: Int? { if case .int(let i) = self { i } else { nil } }
    public var refValue: ObjRef? { if case .ref(let r) = self { r } else { nil } }
    public var nameValue: String? { if case .name(let n) = self { n } else { nil } }
    public var stringBytes: Data? {
        switch self {
        case .string(let d), .hexString(let d): d
        default: nil
        }
    }
}

/// Словарь PDF; порядок ключей сохраняется.
public struct PDFDict: Equatable, Sendable {
    private var entries: [(key: String, value: PDFObject)]

    public init(_ entries: [(String, PDFObject)] = []) {
        self.entries = []
        for (k, v) in entries { self[k] = v }
    }

    public subscript(key: String) -> PDFObject? {
        get { entries.first { $0.key == key }?.value }
        set {
            if let i = entries.firstIndex(where: { $0.key == key }) {
                if let newValue { entries[i].value = newValue } else { entries.remove(at: i) }
            } else if let newValue {
                entries.append((key, newValue))
            }
        }
    }

    public var keys: [String] { entries.map(\.key) }

    public static func == (a: PDFDict, b: PDFDict) -> Bool {
        a.entries.count == b.entries.count
            && zip(a.entries, b.entries).allSatisfy { $0.key == $1.key && $0.value == $1.value }
    }
}

public struct PDFStream: Equatable, Sendable {
    public var dict: PDFDict
    public var rawData: Data

    public init(dict: PDFDict, rawData: Data) {
        self.dict = dict
        self.rawData = rawData
    }

    /// FlateDecode (+ /DecodeParms Predictor 10–15) или без фильтра; иначе `.unsupportedFilter`.
    public func decodedData() throws -> Data {
        try decodedData(stageLimit: Flate.maxOutput)
    }

    func decodedData(stageLimit: Int) throws -> Data {
        let filters: [PDFObject]
        switch dict["Filter"] {
        case nil, .null?: filters = []
        case .array(let a)?: filters = a
        case let f?: filters = [f]
        }
        let parms: [PDFObject?]
        switch dict["DecodeParms"] {
        case .array(let a)?: parms = a
        case let p?: parms = [p]
        case nil: parms = []
        }
        var data = rawData
        for (i, filter) in filters.enumerated() {
            guard let name = filter.nameValue else { throw PDFError.malformed("Filter") }
            guard name == "FlateDecode" else { throw PDFError.unsupportedFilter(name) }
            data = try Flate.decode(data, limit: stageLimit)
            if i < parms.count, let p = parms[i]?.dictValue {
                data = try Flate.applyPredictor(data, parms: p)
            }
        }
        return data
    }
}

public enum PDFError: Error, Equatable {
    case notAPDF, malformed(String), encrypted, unsupportedFilter(String),
         objectNotFound(ObjRef), certifiedNoChangesAllowed, pageOutOfRange(Int),
         contentsOverflow(needed: Int, available: Int)
}
