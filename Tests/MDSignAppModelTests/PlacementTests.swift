import AppKit
import CoreGraphics
import Foundation
import ImageIO
import PDFKit
import Testing
@testable import MDSignAppModel
@testable import MDSignCore

private typealias RGB = (r: Int, g: Int, b: Int)

@Suite struct PlacementTests {
    // MARK: Geometry

    @Test func cropBoxOffset() {
        #expect(PageGeometry(cropBox: CGRect(x: 36, y: 36, width: 540, height: 720), rotation: 0)
            .pageRect(fromVisible: CGRect(x: 0, y: 0, width: 200, height: 70)) == CGRect(x: 36, y: 36, width: 200, height: 70))
    }

    @Test(arguments: [(90, CGRect(x: 542, y: 0, width: 70, height: 200)), (180, CGRect(x: 412, y: 722, width: 200, height: 70)),
                      (270, CGRect(x: 0, y: 592, width: 70, height: 200))])
    func rotatedMapping(rotation: Int, expected: CGRect) {
        let g = PageGeometry(cropBox: CGRect(x: 0, y: 0, width: 612, height: 792), rotation: rotation)
        let v = CGRect(x: 0, y: 0, width: 200, height: 70)
        #expect(g.pageRect(fromVisible: v) == expected)
        #expect(g.visibleRect(fromPage: expected) == v)
        #expect(g.visibleSize == (rotation % 180 == 0 ? CGSize(width: 612, height: 792) : CGSize(width: 792, height: 612)))
    }

    @Test(arguments: ["rotated", "cropbox"]) func agreesWithPDFKit(name: String) throws {
        let data = try AppTestEnv.pdf(name)
        let model = try PDFDocumentModel(data: data)
        let doc = try #require(PDFDocument(data: data))
        for info in model.pages {
            let page = try #require(doc.page(at: info.index))
            let g = PageGeometry(info)
            let t = page.transform(for: .cropBox)
            let c = info.cropBox
            for r in [CGRect(x: c.minX, y: c.minY, width: 200, height: 70),
                      CGRect(x: c.maxX - 150, y: c.minY + 30, width: 100, height: 60),
                      CGRect(x: c.midX - 40, y: c.maxY - 120, width: 80, height: 90)] {
                let expected = r.applying(t)
                let actual = g.visibleRect(fromPage: r)
                #expect(abs(actual.minX - expected.minX) < 0.01 && abs(actual.minY - expected.minY) < 0.01
                        && abs(actual.width - expected.width) < 0.01 && abs(actual.height - expected.height) < 0.01,
                        "\(name) page \(info.index): \(actual) vs PDFKit \(expected)")
            }
        }
    }

    // MARK: Stamp lands where shown

    @Test(arguments: [0, 1, 2]) func stampLandsWhereShown(page: Int) throws {
        let (out, g, visible) = try stampedRotated(page: page)
        let doc = try #require(PDFDocument(data: out))
        let pdfPage = try #require(doc.page(at: page))
        let raster = try Self.raster(of: pdfPage.thumbnail(of: g.visibleSize, for: .cropBox))
        let probes = Self.probes(visible, visibleHeight: g.visibleSize.height)
        let scale = CGFloat(raster.width) / g.visibleSize.width
        func color(_ p: CGPoint) -> RGB { raster.color(x: Int(p.x * scale), y: Int(p.y * scale)) }
        let top = color(probes.top), bottom = color(probes.bottom)
        if page == 0 {   // rotation 0
            Self.expectRedOverBlue(top: top, bottom: bottom)
        } else {
            // Known PDFKit defect (see SignaturePreparerTests): widget annotations are not painted on pages with
            // /Rotate != 0. The poppler test below is the binding check for those pages.
            withKnownIssue("PDFKit does not paint widget annotations on rotated pages") {
                Self.expectRedOverBlue(top: top, bottom: bottom)
            }
        }
    }

    @Test(.enabled(if: AppTestEnv.integration), arguments: [0, 1, 2])
    func stampLandsWhereShownInPoppler(page: Int) async throws {
        let (out, g, visible) = try stampedRotated(page: page)
        let dir = try AppTestEnv.tmpDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let pdf = dir.appendingPathComponent("in.pdf")
        try out.write(to: pdf)
        let run = try await AppTestEnv.run(tool: "pdftoppm", args: ["-png", "-r", "72", "-f", "\(page + 1)", "-l", "\(page + 1)",
                                                                     pdf.path, dir.appendingPathComponent("out").path])
        #expect(run.status == 0, "\(run.stderr)")
        let png = try #require(try FileManager.default.contentsOfDirectory(atPath: dir.path)
            .first { $0.hasPrefix("out") && $0.hasSuffix(".png") })
        let source = try #require(CGImageSourceCreateWithURL(dir.appendingPathComponent(png) as CFURL, nil))
        let raster = try Self.raster(of: try #require(CGImageSourceCreateImageAtIndex(source, 0, nil)))
        #expect(abs(CGFloat(raster.width) - g.visibleSize.width) <= 1)
        let probes = Self.probes(visible, visibleHeight: g.visibleSize.height)
        func color(_ p: CGPoint) -> RGB { raster.color(x: Int(p.x), y: Int(p.y)) }
        Self.expectRedOverBlue(top: color(probes.top), bottom: color(probes.bottom))
    }

    @Test func cropBoxStampLandsWhereShown() throws {
        let data = try AppTestEnv.pdf("cropbox")
        let model = try PDFDocumentModel(data: data)
        let g = PageGeometry(model.pages[0])
        let visible = Self.bottomRightStamp(in: g)
        let out = try Self.stamp(model, page: 0, pageRect: g.pageRect(fromVisible: visible))
        let doc = try #require(PDFDocument(data: out))
        let raster = try Self.raster(of: try #require(doc.page(at: 0)).thumbnail(of: g.visibleSize, for: .cropBox))
        let scale = CGFloat(raster.width) / g.visibleSize.width
        let probes = Self.probes(visible, visibleHeight: g.visibleSize.height)
        func color(_ p: CGPoint) -> RGB { raster.color(x: Int(p.x * scale), y: Int(p.y * scale)) }
        Self.expectRedOverBlue(top: color(probes.top), bottom: color(probes.bottom))
    }

    // MARK: Clamp, resize, centre, template switch

    @Test func clampShrinksAndMovesInside() {
        #expect(PlacementMath.clamp(CGRect(x: 300, y: 700, width: 700, height: 245), into: CGSize(width: 400, height: 600))
                == CGRect(x: 0, y: 460, width: 400, height: 140))
    }

    @Test func resizeKeepsAspectAndOppositeCorner() {
        #expect(PlacementMath.resized(CGRect(x: 100, y: 100, width: 200, height: 70), dragging: .topRight,
                                      to: CGPoint(x: 400, y: 160), aspect: 200.0 / 70,
                                      in: CGSize(width: 1000, height: 1000)) == CGRect(x: 100, y: 100, width: 300, height: 105))
    }

    @Test(arguments: Corner.allCases) func resizeKeepsOppositeCornerForEveryCorner(corner: Corner) {
        let r = CGRect(x: 300, y: 300, width: 200, height: 100)
        let p: CGPoint
        switch corner {
        case .topRight: p = CGPoint(x: 600, y: 450)
        case .topLeft: p = CGPoint(x: 200, y: 450)
        case .bottomRight: p = CGPoint(x: 600, y: 250)
        case .bottomLeft: p = CGPoint(x: 200, y: 250)
        }
        let out = PlacementMath.resized(r, dragging: corner, to: p, aspect: 2, in: CGSize(width: 1000, height: 1000))
        #expect(out.width == 300 && out.height == 150)
        switch corner {   // the opposite corner stays put
        case .topRight: #expect(out.minX == r.minX && out.minY == r.minY)
        case .topLeft: #expect(out.maxX == r.maxX && out.minY == r.minY)
        case .bottomRight: #expect(out.minX == r.minX && out.maxY == r.maxY)
        case .bottomLeft: #expect(out.maxX == r.maxX && out.maxY == r.maxY)
        }
    }

    @Test func resizeRespectsMinimumWidth() {
        let r = CGRect(x: 100, y: 100, width: 200, height: 70)
        let out = PlacementMath.resized(r, dragging: .topRight, to: CGPoint(x: 100, y: 100), aspect: 200.0 / 70,
                                        in: CGSize(width: 1000, height: 1000))
        #expect(out.width == PlacementMath.minimumWidth)
        #expect(out.origin == r.origin)
    }

    @Test func resizePastOppositeCornerStaysMinimum() {
        let aspect: CGFloat = 200.0 / 70, size = CGSize(width: 1000, height: 1000)
        let r = CGRect(x: 100, y: 100, width: 200, height: 70)
        let out = PlacementMath.resized(r, dragging: .topRight, to: CGPoint(x: 50, y: 60), aspect: aspect, in: size)
        #expect(out == CGRect(x: 100, y: 100, width: 40, height: 40 / aspect))
        // left/bottom side: dragging bottomLeft past the fixed top-right corner
        let past = PlacementMath.resized(r, dragging: .bottomLeft, to: CGPoint(x: 400, y: 300), aspect: aspect, in: size)
        #expect(past == CGRect(x: 260, y: 170 - 40 / aspect, width: 40, height: 40 / aspect))
        // and a normal bottomLeft growth follows the pointer
        let grown = PlacementMath.resized(r, dragging: .bottomLeft, to: CGPoint(x: 100, y: 120), aspect: aspect, in: size)
        #expect(grown.maxX == r.maxX && grown.maxY == r.maxY && grown.width == 200)
    }

    @Test func centeredClamps() {
        let r = PlacementMath.centered(at: CGPoint(x: 5, y: 590), size: CGSize(width: 200, height: 70), in: CGSize(width: 400, height: 600))
        #expect(r == CGRect(x: 0, y: 530, width: 200, height: 70))
    }

    @Test func switchingTemplateKeepsCenterAndWidth() {
        #expect(PlacementMath.switchingTemplate(CGRect(x: 100, y: 100, width: 200, height: 70), newAspect: 1,
                                                in: CGSize(width: 612, height: 792)) == CGRect(x: 100, y: 35, width: 200, height: 200))
    }

    // MARK: Avoiding existing stamps

    private static let letter = CGSize(width: 612, height: 792)
    private static let stamp = CGRect(x: 376, y: 36, width: 200, height: 70)

    @Test func freeRectStaysWhereItIs() {
        let other = CGRect(x: 36, y: 36, width: 200, height: 70)
        #expect(PlacementMath.avoiding([other], Self.stamp, in: Self.letter) == Self.stamp)
    }

    @Test func coveredStampGoesAboveTheExistingOne() {
        let existing = CGRect(x: 360, y: 30, width: 200, height: 70)
        #expect(PlacementMath.avoiding([existing], Self.stamp, in: Self.letter)
                == CGRect(x: 376, y: 108, width: 200, height: 70))   // existing.maxY + 8, the stamp's own x
    }

    @Test func aboveBlockedGoesBelow() {
        let existing = CGRect(x: 376, y: 400, width: 200, height: 70)
        let start = CGRect(x: 376, y: 420, width: 200, height: 70)
        let aboveIt = CGRect(x: 300, y: 478, width: 300, height: 100)
        #expect(PlacementMath.avoiding([existing, aboveIt], start, in: Self.letter)
                == CGRect(x: 376, y: 322, width: 200, height: 70))   // existing.minY − 8 − height
    }

    @Test func aboveAndBelowBlockedGoesLeftThenRight() {
        let existing = CGRect(x: 220, y: 400, width: 150, height: 70)
        let start = CGRect(x: 230, y: 405, width: 200, height: 70)
        let band = [CGRect(x: 150, y: 478, width: 300, height: 100), CGRect(x: 150, y: 300, width: 300, height: 92)]
        #expect(PlacementMath.avoiding([existing] + band, start, in: Self.letter)
                == CGRect(x: 12, y: 405, width: 200, height: 70))    // existing.minX − 8 − width, the stamp's own y
        let leftBlocked = band + [CGRect(x: 0, y: 380, width: 100, height: 120)]
        #expect(PlacementMath.avoiding([existing] + leftBlocked, start, in: Self.letter)
                == CGRect(x: 378, y: 405, width: 200, height: 70))   // existing.maxX + 8
    }

    @Test func touchingEdgesDoNotCount() {
        let existing = CGRect(x: 376, y: 106, width: 200, height: 70)   // its bottom edge is the stamp's top edge
        #expect(PlacementMath.avoiding([existing], Self.stamp, in: Self.letter) == Self.stamp)
    }

    @Test func candidatesAreClampedIntoThePage() {
        // Above the existing stamp at the top of the page there is no room: clamping pushes the candidate back onto
        // it, so it is refused; below is free.
        let existing = CGRect(x: 376, y: 700, width: 200, height: 70)
        #expect(PlacementMath.avoiding([existing], CGRect(x: 376, y: 710, width: 200, height: 70), in: Self.letter)
                == CGRect(x: 376, y: 622, width: 200, height: 70))
    }

    @Test func allBlockedKeepsTheRect() {
        let existing = CGRect(x: 300, y: 400, width: 200, height: 70)
        let start = CGRect(x: 310, y: 405, width: 200, height: 70)
        // Other stamps fill the page around it without touching the start rect: every candidate overlaps one.
        let others = [CGRect(x: 0, y: 478, width: 612, height: 314), CGRect(x: 0, y: 0, width: 612, height: 392),
                      CGRect(x: 0, y: 392, width: 290, height: 86), CGRect(x: 520, y: 392, width: 92, height: 86)]
        #expect(PlacementMath.avoiding([existing] + others, start, in: Self.letter) == start)
    }

    @Test func secondOverlappedStampIsTriedWhenTheFirstHasNoRoom() {
        // Two stamps stacked over the start rect: around the first there is no room, above the second there is.
        let first = CGRect(x: 300, y: 400, width: 200, height: 70)
        let second = CGRect(x: 300, y: 380, width: 200, height: 160)
        let start = CGRect(x: 310, y: 405, width: 200, height: 70)
        let walls = [CGRect(x: 0, y: 380, width: 290, height: 160), CGRect(x: 520, y: 380, width: 92, height: 160),
                     CGRect(x: 0, y: 0, width: 612, height: 372)]
        #expect(PlacementMath.avoiding([first, second] + walls, start, in: Self.letter)
                == CGRect(x: 310, y: 548, width: 200, height: 70))
    }

    // MARK: Placement memory

    @Test func memoryNearestCorner() {
        let m = PlacementMemory(remembering: StampPlacement(pageIndex: 0, rect: CGRect(x: 368, y: 36, width: 200, height: 70)),
                                pageCount: 1, visibleSize: CGSize(width: 604, height: 800))
        #expect(m.corner == .bottomRight)
        #expect(m.offset == CGSize(width: 36, height: 36))
        #expect(m.width == 200)
    }

    @Test func memoryPageRule() {
        let rect = CGRect(x: 0, y: 0, width: 200, height: 70), size = CGSize(width: 604, height: 800)
        #expect(PlacementMemory(remembering: StampPlacement(pageIndex: 4, rect: rect), pageCount: 5, visibleSize: size).pageRule == .last)
        #expect(PlacementMemory(remembering: StampPlacement(pageIndex: 1, rect: rect), pageCount: 5, visibleSize: size).pageRule == .index(1))
    }

    @Test func memoryAppliesToSmallerDocument() {
        let m = PlacementMemory(corner: .bottomRight, offset: CGSize(width: 36, height: 36), width: 300, pageRule: .index(3))
        let g = PageGeometry(cropBox: CGRect(x: 0, y: 0, width: 200, height: 300), rotation: 0)
        let p = m.placement(pageCount: 2, geometry: { _ in g }, aspect: 200.0 / 70)
        #expect(p.pageIndex == 1)
        Self.expectApprox(p.rect, CGRect(x: 0, y: 36, width: 200, height: 70))
    }

    @Test func memoryOnRotatedPageUsesVisibleCorner() throws {
        let model = try PDFDocumentModel(data: AppTestEnv.pdf("rotated"))
        // page 1 of rotated.pdf is shown 792 x 612
        let onPage1 = PlacementMemory(corner: .bottomRight, offset: CGSize(width: 36, height: 36), width: 200, pageRule: .index(1))
            .placement(pageCount: model.pages.count, geometry: { PageGeometry(model.pages[$0]) }, aspect: 200.0 / 70)
        #expect(onPage1.pageIndex == 1)
        Self.expectApprox(onPage1.rect, CGRect(x: 556, y: 36, width: 200, height: 70))
    }

    @Test func memoryUsesTemplateAspect() {
        let g = PageGeometry(cropBox: CGRect(x: 0, y: 0, width: 612, height: 792), rotation: 0)
        let p = PlacementMemory.initial.placement(pageCount: 1, geometry: { _ in g }, aspect: 2)
        #expect(p.rect.width == 200 && p.rect.height == 100)
    }

    @Test func memoryRoundTripsThroughJSON() throws {
        let m = PlacementMemory(corner: .topLeft, offset: CGSize(width: 12, height: 20), width: 150, pageRule: .index(2))
        #expect(try JSONDecoder().decode(PlacementMemory.self, from: JSONEncoder().encode(m)) == m)
        #expect(PlacementMemory.initial == PlacementMemory(corner: .bottomRight, offset: CGSize(width: 36, height: 36),
                                                           width: 200, pageRule: .last))
    }

    // MARK: Helpers

    private static func expectApprox(_ a: CGRect, _ b: CGRect, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(abs(a.minX - b.minX) < 1e-9 && abs(a.minY - b.minY) < 1e-9
                && abs(a.width - b.width) < 1e-9 && abs(a.height - b.height) < 1e-9, "\(a) != \(b)",
                sourceLocation: sourceLocation)
    }

    /// An image redrawn into an sRGB bitmap, so a colour managed render compares against plain 0-255 values.
    private struct Raster {
        let width: Int, height: Int, pixels: [UInt8]
        func color(x: Int, y: Int) -> RGB {   // rows are top-first
            let i = (min(max(y, 0), height - 1) * width + min(max(x, 0), width - 1)) * 4
            return (Int(pixels[i]), Int(pixels[i + 1]), Int(pixels[i + 2]))
        }
    }

    private static func raster(of image: NSImage) throws -> Raster {
        try raster(of: try #require(image.cgImage(forProposedRect: nil, context: nil, hints: nil)))
    }

    private static func raster(of image: CGImage) throws -> Raster {
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let ctx = CGContext(data: buffer.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                                      bytesPerRow: image.width * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return true
        }
        try #require(drawn)
        return Raster(width: image.width, height: image.height, pixels: pixels)
    }

    private static func bottomRightStamp(in g: PageGeometry) -> CGRect {
        CGRect(x: g.visibleSize.width - 36 - 200, y: 36, width: 200, height: 70)
    }

    /// Centres of the top and bottom halves of a visible rect, in image coordinates (y down).
    private static func probes(_ visible: CGRect, visibleHeight: CGFloat) -> (top: CGPoint, bottom: CGPoint) {
        (CGPoint(x: visible.midX, y: visibleHeight - (visible.minY + visible.height * 0.75)),
         CGPoint(x: visible.midX, y: visibleHeight - (visible.minY + visible.height * 0.25)))
    }

    private static func expectRedOverBlue(top: RGB, bottom: RGB, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(top.r >= 245 && top.g <= 10 && top.b <= 10, "top should be red, got \(top)", sourceLocation: sourceLocation)
        #expect(bottom.b >= 245 && bottom.r <= 10 && bottom.g <= 10, "bottom should be blue, got \(bottom)", sourceLocation: sourceLocation)
    }

    /// A stamp image that is red in its upper half and blue in its lower half.
    private static func redOverBlue() throws -> StampAppearance {
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let ctx = try #require(CGContext(data: nil, width: 20, height: 20, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: 20, height: 10))
        ctx.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)); ctx.fill(CGRect(x: 0, y: 10, width: 20, height: 10))
        return StampAppearance(image: try #require(ctx.makeImage()), opaque: true)
    }

    private static func stamp(_ model: PDFDocumentModel, page: Int, pageRect: CGRect) throws -> Data {
        let spec = SignatureFieldSpec(pageIndex: page, rect: pageRect, appearance: try redOverBlue(), signerName: "Test")
        return try SignaturePreparer.prepare(document: model, spec: spec).embedding(cms: Data(count: 64))
    }

    private func stampedRotated(page: Int) throws -> (out: Data, geometry: PageGeometry, visible: CGRect) {
        let model = try PDFDocumentModel(data: AppTestEnv.pdf("rotated"))
        let g = PageGeometry(model.pages[page])
        let visible = Self.bottomRightStamp(in: g)
        return (try Self.stamp(model, page: page, pageRect: g.pageRect(fromVisible: visible)), g, visible)
    }
}
