// Draws Headroom's app icon with CoreGraphics and writes every macOS size into the AppIcon set.
// Usage: swift scripts/make-icon.swift [output-dir]   (default: App/Resources/Assets.xcassets/AppIcon.appiconset)
// Design: full storage bars at the bottom, dashed free space with an up arrow on top ("headroom").
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let outputDir = CommandLine.arguments.count > 1
    ? CommandLine.arguments[1]
    : "App/Resources/Assets.xcassets/AppIcon.appiconset"

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

/// Draws on a 1024-point canvas with a top-left origin (Apple's macOS icon grid: 824-point body at 100).
func draw(_ ctx: CGContext) {
    let body = CGRect(x: 100, y: 100, width: 824, height: 824)
    let bodyPath = CGPath(roundedRect: body, cornerWidth: 185, cornerHeight: 185, transform: nil)

    // Shadow under the body, as on Apple's own icons.
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 24, color: color(0x000000, 0.30))
    ctx.addPath(bodyPath); ctx.setFillColor(color(0x0F766E)); ctx.fillPath()
    ctx.restoreGState()

    // Body: teal, lighter at the top.
    ctx.saveGState()
    ctx.addPath(bodyPath); ctx.clip()
    let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                              colors: [color(0x2DD4BF), color(0x0F766E)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(gradient, start: CGPoint(x: 512, y: 100), end: CGPoint(x: 512, y: 924), options: [])
    ctx.restoreGState()

    // Free space: dashed outline with an up arrow.
    let free = CGRect(x: 222, y: 210, width: 580, height: 236)
    ctx.saveGState()
    ctx.addPath(CGPath(roundedRect: free, cornerWidth: 40, cornerHeight: 40, transform: nil))
    ctx.setStrokeColor(color(0xF0FDFA, 0.95)); ctx.setLineWidth(18)
    // 22 dashes fit the outline's length exactly, so no dash is cut short at a corner.
    let perimeter = 2 * (free.width + free.height - 160) + 2 * .pi * 40
    let period = perimeter / 22
    ctx.setLineDash(phase: 0, lengths: [period * 0.55, period * 0.45]); ctx.setLineCap(.round)
    ctx.strokePath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.setStrokeColor(color(0xF0FDFA)); ctx.setLineWidth(30)
    ctx.setLineCap(.round); ctx.setLineJoin(.round)
    ctx.move(to: CGPoint(x: 512, y: 392)); ctx.addLine(to: CGPoint(x: 512, y: 268))
    ctx.move(to: CGPoint(x: 452, y: 326)); ctx.addLine(to: CGPoint(x: 512, y: 264)); ctx.addLine(to: CGPoint(x: 572, y: 326))
    ctx.strokePath()
    ctx.restoreGState()

    // Used space: three full bars, darkest at the top.
    let bars: [(CGFloat, UInt32)] = [(494, 0x99F6E4), (614, 0xCCFBF1), (734, 0xF0FDFA)]
    for (y, hex) in bars {
        ctx.addPath(CGPath(roundedRect: CGRect(x: 222, y: y, width: 580, height: 92),
                           cornerWidth: 30, cornerHeight: 30, transform: nil))
        ctx.setFillColor(color(hex)); ctx.fillPath()
    }
}

func writePNG(pixels: Int, to path: String) throws {
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    guard let ctx = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                              space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
        throw NSError(domain: "make-icon", code: 1)
    }
    let scale = CGFloat(pixels) / 1024
    ctx.translateBy(x: 0, y: CGFloat(pixels)); ctx.scaleBy(x: scale, y: -scale)
    draw(ctx)
    let url = URL(filePath: path) as CFURL
    guard let image = ctx.makeImage(),
          let dest = CGImageDestinationCreateWithURL(url, UTType.png.identifier as CFString, 1, nil) else {
        throw NSError(domain: "make-icon", code: 2)
    }
    CGImageDestinationAddImage(dest, image, nil)
    guard CGImageDestinationFinalize(dest) else { throw NSError(domain: "make-icon", code: 3) }
}

var images: [[String: String]] = []
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
        try writePNG(pixels: points * scale, to: "\(outputDir)/\(name)")
        images.append(["idiom": "mac", "size": "\(points)x\(points)", "scale": "\(scale)x", "filename": name])
    }
}
let contents: [String: Any] = ["images": images, "info": ["author": "xcode", "version": 1]]
let json = try JSONSerialization.data(withJSONObject: contents, options: [.prettyPrinted, .sortedKeys])
try json.write(to: URL(filePath: "\(outputDir)/Contents.json"))
print("Wrote \(images.count) icons to \(outputDir)")
