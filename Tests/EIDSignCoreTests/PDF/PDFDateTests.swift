import Foundation
import Testing
@testable import EIDSignCore

@Suite struct PDFDateTests {
    @Test func parsesPDFDates() {
        #expect(PDFDate.parse("D:20261120150549+02'00'") == Date(timeIntervalSince1970: 1_795_179_949))
        #expect(PDFDate.parse("D:20261120130549Z") == Date(timeIntervalSince1970: 1_795_179_949))
        #expect(PDFDate.parse("D:2026") == Date(timeIntervalSince1970: 1_767_225_600))   // 2026-01-01T00:00:00Z
        #expect(PDFDate.parse("garbage") == nil)
        let d = Date(timeIntervalSince1970: 1_795_168_800)
        #expect(PDFDate.parse(PDFDate.string(d)) == d)
    }

    @Test func rejectsOutOfRangeAndTruncatedValues() {
        for bad in ["", "D:", "D:20", "D:202613", "D:20261301", "D:20261132", "D:2026112025", "D:20261120150549+25'00'",
                    "D:20261120150549+02'99'", "D:20261120150549Q", "D:2026-11-20"] {
            #expect(PDFDate.parse(bad) == nil, Comment(rawValue: bad))
        }
    }

    @Test func acceptsOffsetWithoutQuotesAndNegative() {
        #expect(PDFDate.parse("D:20261120150549+0200") == Date(timeIntervalSince1970: 1_795_179_949))
        #expect(PDFDate.parse("D:20261120110549-02'00") == Date(timeIntervalSince1970: 1_795_179_949))
    }
}
