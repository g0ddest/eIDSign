import Foundation
import Testing
@testable import EIDSignCore

struct FlateTests {
    private func stream(_ rows: [UInt8], columns: Int, predictor: Int) -> PDFStream {
        PDFStream(dict: PDFDict([
            ("Filter", .name("FlateDecode")),
            ("DecodeParms", .dict(PDFDict([("Predictor", .int(predictor)), ("Columns", .int(columns))]))),
        ]), rawData: Flate.encode(Data(rows)))
    }

    @Test func flateRoundTrip() throws {
        let d = Data((0..<10_000).map { UInt8($0 % 251) })
        #expect(try Flate.decode(Flate.encode(d)) == d)
    }

    @Test func roundTripLargeAndEmpty() throws {
        let big = Data((0..<3_000_000).map { UInt8(truncatingIfNeeded: $0 &* 31 >> 3) })
        #expect(try Flate.decode(Flate.encode(big)) == big)
        #expect(try Flate.decode(Flate.encode(Data())) == Data())
    }

    @Test func truncatedTrailerReturnsInflatedData() throws {
        let d = Data((0..<5_000).map { UInt8($0 % 200) })
        let enc = Flate.encode(d)
        #expect(try Flate.decode(enc.dropLast(4)) == d)
    }

    @Test func garbageThrowsMalformed() {
        #expect(throws: PDFError.self) { try Flate.decode(Data([1, 2, 3, 4, 5])) }
    }

    @Test func pngUpPredictor() throws {
        let s = stream([2, 1, 2, 3, 2, 1, 1, 1], columns: 3, predictor: 12)
        #expect(try s.decodedData() == Data([1, 2, 3, 2, 3, 4]))
    }

    @Test func pngPaethPredictor() throws {
        let s = stream([4, 5, 6, 7, 4, 1, 1, 1], columns: 3, predictor: 15)
        #expect(try s.decodedData() == Data([5, 11, 18, 6, 12, 19]))
    }

    /// The predictor's row buffer is bounded by the input: /Colors 64 · /BitsPerComponent 16 · /Columns 2^24 asks for a
    /// 2 GiB row, which must not be allocated for a few bytes of data. The partial row still decodes as before.
    @Test func predictorRowBufferIsBoundedByTheInput() throws {
        let parms = PDFDict([("Predictor", .int(12)), ("Colors", .int(64)), ("BitsPerComponent", .int(16)),
                             ("Columns", .int(1 << 24))])
        let start = ContinuousClock.now
        for _ in 0..<8 {
            #expect(try Flate.applyPredictor(Data([2, 1, 2, 3]), parms: parms) == Data([1, 2, 3]))
        }
        #expect(ContinuousClock.now - start < .seconds(1))
    }

    @Test func noFilterAndUnsupportedFilter() throws {
        #expect(try PDFStream(dict: PDFDict(), rawData: Data([1, 2])).decodedData() == Data([1, 2]))
        let lzw = PDFStream(dict: PDFDict([("Filter", .array([.name("LZWDecode")]))]), rawData: Data())
        #expect(throws: PDFError.unsupportedFilter("LZWDecode")) { try lzw.decodedData() }
    }

    @Test func inflateBombIsCapped() throws {
        let twice = Flate.encode(Flate.encode(Data(count: 4_000_000)))
        #expect(twice.count < 10_000)
        #expect(throws: PDFError.self) { try Flate.decode(Flate.encode(Data(count: 4_000_000)), limit: 1_000_000) }
        let s = PDFStream(dict: PDFDict([("Filter", .array([.name("FlateDecode"), .name("FlateDecode")]))]), rawData: twice)
        #expect(throws: PDFError.self) { try s.decodedData(stageLimit: 1_000_000) }
        #expect(try s.decodedData(stageLimit: 5_000_000).count == 4_000_000)
    }
}
