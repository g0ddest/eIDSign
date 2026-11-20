// Draws a sample 800x280 signature stamp PNG.
// Usage: swift scripts/make-sample-stamp.swift /tmp/stamp.png
import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

guard CommandLine.arguments.count == 2 else {
    FileHandle.standardError.write(Data("usage: make-sample-stamp.swift <out.png>\n".utf8))
    exit(2)
}

let width = 800, height = 280
let space = CGColorSpace(name: CGColorSpace.sRGB)!
guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { exit(1) }

context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
context.fill(CGRect(x: 0, y: 0, width: width, height: height))
context.setStrokeColor(CGColor(red: 0.1, green: 0.2, blue: 0.5, alpha: 1))
context.setLineWidth(8)
context.stroke(CGRect(x: 4, y: 4, width: width - 8, height: height - 8))

func draw(_ text: String, size: CGFloat, bold: Bool, baseline: CGFloat) {
    let font = CTFontCreateWithName((bold ? "Helvetica-Bold" : "Helvetica") as CFString, size, nil)
    let attributes = [
        kCTFontAttributeName: font, kCTForegroundColorAttributeName: CGColor(red: 0.1, green: 0.2, blue: 0.5, alpha: 1),
    ] as CFDictionary
    let line = CTLineCreateWithAttributedString(CFAttributedStringCreate(nil, text as CFString, attributes))
    context.textPosition = CGPoint(x: 40, y: baseline)
    CTLineDraw(line, context)
}

draw("Semnat electronic", size: 76, bold: true, baseline: 150)
draw("Document semnat digital (PAdES)", size: 40, bold: false, baseline: 80)

guard let image = context.makeImage(),
      let destination = CGImageDestinationCreateWithURL(
          URL(fileURLWithPath: CommandLine.arguments[1]) as CFURL, UTType.png.identifier as CFString, 1, nil) else { exit(1) }
CGImageDestinationAddImage(destination, image, nil)
guard CGImageDestinationFinalize(destination) else { exit(1) }
