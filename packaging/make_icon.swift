// Renders the PocketPad app icon (1024x1024 PNG) used for both the macOS .icns
// and the iOS AppIcon asset. Run: swift packaging/make_icon.swift <output.png>
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let outputPath = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon_1024.png"
let size = 1024

let colorSpace = CGColorSpaceCreateDeviceRGB()
guard let ctx = CGContext(
    data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
    space: colorSpace, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
) else { fatalError("cannot create context") }

let full = CGRect(x: 0, y: 0, width: size, height: size)

// Background rounded square with a diagonal blue -> teal gradient.
let inset: CGFloat = 72
let bgRect = full.insetBy(dx: inset, dy: inset)
let bgPath = CGPath(roundedRect: bgRect, cornerWidth: 224, cornerHeight: 224, transform: nil)
ctx.saveGState()
ctx.addPath(bgPath)
ctx.clip()
let gradient = CGGradient(
    colorsSpace: colorSpace,
    colors: [
        CGColor(red: 0.13, green: 0.35, blue: 0.96, alpha: 1),
        CGColor(red: 0.00, green: 0.72, blue: 0.67, alpha: 1),
    ] as CFArray,
    locations: [0, 1]
)!
ctx.drawLinearGradient(
    gradient,
    start: CGPoint(x: 120, y: CGFloat(size) - 100),
    end: CGPoint(x: CGFloat(size) - 120, y: 100),
    options: []
)
// Soft highlight in the top-left corner.
let glow = CGGradient(
    colorsSpace: colorSpace,
    colors: [
        CGColor(red: 1, green: 1, blue: 1, alpha: 0.22),
        CGColor(red: 1, green: 1, blue: 1, alpha: 0),
    ] as CFArray,
    locations: [0, 1]
)!
ctx.drawRadialGradient(
    glow,
    startCenter: CGPoint(x: 300, y: 800), startRadius: 0,
    endCenter: CGPoint(x: 300, y: 800), endRadius: 520,
    options: []
)
ctx.restoreGState()

// Trackpad body (white rounded rectangle, CG coordinates are bottom-left origin).
let padWidth: CGFloat = 470
let padHeight: CGFloat = 600
let padRect = CGRect(
    x: (CGFloat(size) - padWidth) / 2,
    y: (CGFloat(size) - padHeight) / 2 - 26,
    width: padWidth,
    height: padHeight
)
let padPath = CGPath(roundedRect: padRect, cornerWidth: 74, cornerHeight: 74, transform: nil)

// Drop shadow.
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -18), blur: 44, color: CGColor(red: 0, green: 0.1, blue: 0.25, alpha: 0.35))
ctx.addPath(padPath)
ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.97))
ctx.fillPath()
ctx.restoreGState()

// Tap ripple: two concentric rings near the upper centre of the trackpad.
let tapCenter = CGPoint(x: CGFloat(size) / 2, y: padRect.minY + padRect.height * 0.62)
for (radius, alpha, lineWidth) in [(118.0, 0.30, 18.0), (76.0, 0.55, 20.0)] {
    let ring = CGRect(x: tapCenter.x - radius, y: tapCenter.y - radius, width: radius * 2, height: radius * 2)
    ctx.setStrokeColor(CGColor(red: 0.06, green: 0.42, blue: 0.86, alpha: alpha))
    ctx.setLineWidth(lineWidth)
    ctx.strokeEllipse(in: ring)
}
ctx.setFillColor(CGColor(red: 0.08, green: 0.45, blue: 0.92, alpha: 0.95))
ctx.fillEllipse(in: CGRect(x: tapCenter.x - 40, y: tapCenter.y - 40, width: 80, height: 80))

// Bottom click bar line on the trackpad.
let lineY = padRect.minY + 96
ctx.setStrokeColor(CGColor(red: 0.08, green: 0.45, blue: 0.92, alpha: 0.22))
ctx.setLineWidth(14)
ctx.move(to: CGPoint(x: padRect.minX + 92, y: lineY))
ctx.addLine(to: CGPoint(x: padRect.maxX - 92, y: lineY))
ctx.setLineCap(.round)
ctx.strokePath()

guard let image = ctx.makeImage() else { fatalError("cannot make image") }
let url = URL(fileURLWithPath: outputPath) as CFURL
guard let dest = CGImageDestinationCreateWithURL(url, UTType.png.identifier as CFString, 1, nil) else {
    fatalError("cannot create destination")
}
CGImageDestinationAddImage(dest, image, nil)
guard CGImageDestinationFinalize(dest) else { fatalError("cannot write png") }
print("wrote \(outputPath)")
