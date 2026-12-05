// Draws the DMG window background: a light field with a chevron between the app (left) and Applications (right).
// Usage: swift scripts/make-dmg-background.swift <out-dir>  →  background.png (660x400) and background@2x.png
import AppKit

let size = CGSize(width: 660, height: 400)
let outDir = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : ".")

func render(scale: CGFloat) -> Data {
    let w = Int(size.width * scale), h = Int(size.height * scale)
    let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.scaleBy(x: scale, y: scale)
    ctx.setFillColor(CGColor(srgbRed: 240 / 255, green: 240 / 255, blue: 245 / 255, alpha: 1))
    ctx.fill(CGRect(origin: .zero, size: size))
    // The chevron sits between the icons (centres at x 180 and 480, y 170 from the top), a little below their centre.
    let cx: CGFloat = 330, cy = size.height - 180
    ctx.setStrokeColor(CGColor(srgbRed: 47 / 255, green: 47 / 255, blue: 48 / 255, alpha: 1))
    ctx.setLineWidth(5)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    ctx.move(to: CGPoint(x: cx - 8, y: cy + 18))
    ctx.addLine(to: CGPoint(x: cx + 10, y: cy))
    ctx.addLine(to: CGPoint(x: cx - 8, y: cy - 18))
    ctx.strokePath()
    let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
    rep.size = size   // 72 dpi at 1x, 144 dpi at 2x: Finder picks the sharp one
    return rep.representation(using: .png, properties: [:])!
}

try render(scale: 1).write(to: outDir.appendingPathComponent("background.png"))
try render(scale: 2).write(to: outDir.appendingPathComponent("background@2x.png"))
