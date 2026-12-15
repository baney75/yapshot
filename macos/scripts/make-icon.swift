// Render the Yapshot mark from a 100-unit grid. The compact drawing keeps its
// crop corners and three voice bars legible on the smallest system surfaces.
import AppKit

func drawIcon(_ ctx: CGContext, size s: CGFloat) {
    let small = s <= 32
    let scale = s * 0.0082
    ctx.translateBy(x: s * 0.09, y: s * 0.91)
    ctx.scaleBy(x: scale, y: -scale)
    let tile = CGPath(roundedRect: CGRect(x: 0, y: 0, width: 100, height: 100),
                      cornerWidth: 23, cornerHeight: 23, transform: nil)
    ctx.addPath(tile)
    ctx.clip()
    let coral = CGColor(srgbRed: 1, green: 0.40, blue: 0.38, alpha: 1)
    let red = CGColor(srgbRed: 0.90, green: 0.15, blue: 0.24, alpha: 1)
    let ink = CGColor(srgbRed: 0.068, green: 0.076, blue: 0.145, alpha: 1)
    ctx.drawLinearGradient(CGGradient(colorsSpace: nil, colors: [coral, red] as CFArray, locations: [0, 1])!,
                           start: CGPoint(x: 25, y: 0), end: CGPoint(x: 70, y: 100), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    ctx.setStrokeColor(CGColor(gray: 1, alpha: 1))
    ctx.setLineWidth(small ? 7 : 5)
    for (x, y, dx, dy) in [(14, 15, 1, 1), (86, 15, -1, 1), (14, 85, 1, -1), (86, 85, -1, -1)] {
        ctx.move(to: CGPoint(x: x + dx * 13, y: y))
        ctx.addQuadCurve(to: CGPoint(x: x, y: y + dy * 13), control: CGPoint(x: x, y: y))
    }
    ctx.strokePath()
    // A speech balloon with a cut-in tail at the lower left.
    ctx.setFillColor(ink)
    let body = CGRect(x: 22, y: 25, width: 56, height: 44)
    ctx.addPath(CGPath(roundedRect: body, cornerWidth: 15, cornerHeight: 15, transform: nil))
    ctx.fillPath()
    ctx.move(to: CGPoint(x: 37, y: 63))
    ctx.addLine(to: CGPoint(x: 34, y: 78))
    ctx.addQuadCurve(to: CGPoint(x: 37, y: 80), control: CGPoint(x: 33, y: 83))
    ctx.addLine(to: CGPoint(x: 55, y: 66))
    ctx.fillPath()
    ctx.setLineWidth(small ? 7 : 5.5)
    let bars = small ? [8, 23, 12] : [6, 15, 25, 11, 5]
    for (i, height) in bars.enumerated() {
        let x = 50 + (i - bars.count / 2) * (small ? 12 : 9)
        ctx.move(to: CGPoint(x: CGFloat(x), y: 47 - CGFloat(height) / 2))
        ctx.addLine(to: CGPoint(x: CGFloat(x), y: 47 + CGFloat(height) / 2))
    }
    ctx.strokePath()
}

let out = CommandLine.arguments[1]
try? FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
for (name, px) in [("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64), ("128x128", 128),
                   ("128x128@2x", 256), ("256x256", 256), ("256x256@2x", 512), ("512x512", 512), ("512x512@2x", 1024)] {
    let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    drawIcon(ctx, size: CGFloat(px))
    let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(out)/icon_\(name).png"))
}
