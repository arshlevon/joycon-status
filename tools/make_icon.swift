// Draws the app icon: a Joy-Con silhouette and a battery gauge on a dark background.
// Usage: swift tools/make_icon.swift JoyConStatus/Assets.xcassets/AppIcon.appiconset/AppIcon.png

import AppKit
import CoreGraphics

let size = 1024
let output = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "AppIcon.png"

let space = CGColorSpace(name: CGColorSpace.sRGB)!
let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                    space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!

func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: space, components: [r, g, b, a])!
}

// Background: a dark vertical gradient.
let background = CGGradient(colorsSpace: space,
                            colors: [color(0.17, 0.18, 0.21), color(0.07, 0.07, 0.09)] as CFArray,
                            locations: [0, 1])!
ctx.drawLinearGradient(background, start: CGPoint(x: 0, y: CGFloat(size)), end: .zero, options: [])

/// A Joy-Con: rounded on its outer side, nearly square on the rail side.
func joyCon(x: CGFloat, left: Bool, top: CGColor, bottom: CGColor, stickY: CGFloat) {
    let w: CGFloat = 230, h: CGFloat = 620, y = (CGFloat(size) - h) / 2
    let outer: CGFloat = 115, inner: CGFloat = 26
    let rect = CGRect(x: x, y: y, width: w, height: h)
    let path = CGMutablePath()
    let tl = left ? outer : inner, bl = left ? outer : inner
    let tr = left ? inner : outer, br = left ? inner : outer
    path.move(to: CGPoint(x: rect.minX + bl, y: rect.minY))
    path.addLine(to: CGPoint(x: rect.maxX - br, y: rect.minY))
    path.addArc(tangent1End: CGPoint(x: rect.maxX, y: rect.minY),
                tangent2End: CGPoint(x: rect.maxX, y: rect.minY + br), radius: br)
    path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - tr))
    path.addArc(tangent1End: CGPoint(x: rect.maxX, y: rect.maxY),
                tangent2End: CGPoint(x: rect.maxX - tr, y: rect.maxY), radius: tr)
    path.addLine(to: CGPoint(x: rect.minX + tl, y: rect.maxY))
    path.addArc(tangent1End: CGPoint(x: rect.minX, y: rect.maxY),
                tangent2End: CGPoint(x: rect.minX, y: rect.maxY - tl), radius: tl)
    path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + bl))
    path.addArc(tangent1End: CGPoint(x: rect.minX, y: rect.minY),
                tangent2End: CGPoint(x: rect.minX + bl, y: rect.minY), radius: bl)
    path.closeSubpath()

    ctx.saveGState()
    ctx.addPath(path)
    ctx.clip()
    let fill = CGGradient(colorsSpace: space, colors: [top, bottom] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(fill, start: CGPoint(x: 0, y: rect.maxY),
                           end: CGPoint(x: 0, y: rect.minY), options: [])
    ctx.restoreGState()

    // The stick.
    let r: CGFloat = 52
    ctx.setFillColor(color(0, 0, 0, 0.32))
    ctx.fillEllipse(in: CGRect(x: rect.midX - r, y: rect.maxY - stickY - r, width: 2 * r, height: 2 * r))
}

// One Joy-Con, and beside it a battery gauge with a charging bolt.
joyCon(x: 232, left: true, top: color(0.30, 0.82, 1.00), bottom: color(0.04, 0.58, 0.90),
       stickY: 150)

let battery = CGRect(x: 548, y: 262, width: 244, height: 500)
let shell = CGPath(roundedRect: battery, cornerWidth: 64, cornerHeight: 64, transform: nil)
ctx.setStrokeColor(color(1, 1, 1, 0.85))
ctx.setLineWidth(26)
ctx.addPath(shell)
ctx.strokePath()
ctx.setFillColor(color(1, 1, 1, 0.85))
ctx.addPath(CGPath(roundedRect: CGRect(x: battery.midX - 58, y: battery.maxY + 22, width: 116, height: 40),
                   cornerWidth: 14, cornerHeight: 14, transform: nil))
ctx.fillPath()

let level = battery.insetBy(dx: 34, dy: 34)
let filled = CGRect(x: level.minX, y: level.minY, width: level.width, height: level.height * 0.7)
ctx.setFillColor(color(0.20, 0.84, 0.36))
ctx.addPath(CGPath(roundedRect: filled, cornerWidth: 34, cornerHeight: 34, transform: nil))
ctx.fillPath()

let bolt = CGMutablePath()
let cx = battery.midX, cy = battery.midY
bolt.addLines(between: [
    CGPoint(x: cx + 26, y: cy + 150), CGPoint(x: cx - 62, y: cy - 6), CGPoint(x: cx - 4, y: cy - 6),
    CGPoint(x: cx - 26, y: cy - 150), CGPoint(x: cx + 62, y: cy + 14), CGPoint(x: cx + 4, y: cy + 14),
])
bolt.closeSubpath()
ctx.setFillColor(color(1, 1, 1))
ctx.addPath(bolt)
ctx.fillPath()

let image = ctx.makeImage()!
let rep = NSBitmapImageRep(cgImage: image)
let data = rep.representation(using: .png, properties: [:])!
try! data.write(to: URL(fileURLWithPath: output))
print("wrote \(output)")
