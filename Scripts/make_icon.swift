import AppKit
import CoreGraphics
import Foundation

let outputPath = CommandLine.arguments.dropFirst().first ?? "Scripts/AppIcon-1024-master.png"
let size = 1024

func color(_ hex: UInt32, _ alpha: CGFloat = 1.0) -> CGColor {
    CGColor(
        srgbRed: CGFloat((hex >> 16) & 0xFF) / 255.0,
        green: CGFloat((hex >> 8) & 0xFF) / 255.0,
        blue: CGFloat(hex & 0xFF) / 255.0,
        alpha: alpha
    )
}

let space = CGColorSpaceCreateDeviceRGB()
guard let ctx = CGContext(
    data: nil,
    width: size,
    height: size,
    bitsPerComponent: 8,
    bytesPerRow: 0,
    space: space,
    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
) else {
    fatalError("Could not create bitmap context")
}

ctx.interpolationQuality = .high
ctx.setAllowsAntialiasing(true)

let baseRect = CGRect(x: 100, y: 100, width: 824, height: 824)
let basePath = CGPath(roundedRect: baseRect, cornerWidth: 186, cornerHeight: 186, transform: nil)

// Soft drop shadow under the app tile.
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -20), blur: 42, color: color(0x000000, 0.5))
ctx.addPath(basePath)
ctx.setFillColor(color(0x171613))
ctx.fillPath()
ctx.restoreGState()

// Base gradient clipped to the rounded tile.
ctx.saveGState()
ctx.addPath(basePath)
ctx.clip()

let baseGradient = CGGradient(
    colorsSpace: space,
    colors: [color(0x322C25), color(0x201D18), color(0x12110F)] as CFArray,
    locations: [0.0, 0.48, 1.0]
)!
ctx.drawLinearGradient(
    baseGradient,
    start: CGPoint(x: 120, y: 930),
    end: CGPoint(x: 910, y: 90),
    options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
)

// Warm studio light in the top-right corner.
let glowGradient = CGGradient(
    colorsSpace: space,
    colors: [color(0xFF7A45, 0.34), color(0xFF5D3B, 0.10), color(0xFF5D3B, 0.0)] as CFArray,
    locations: [0.0, 0.5, 1.0]
)!
ctx.drawRadialGradient(
    glowGradient,
    startCenter: CGPoint(x: 842, y: 902),
    startRadius: 10,
    endCenter: CGPoint(x: 842, y: 902),
    endRadius: 620,
    options: []
)

// Subtle coral glow from the lower-left edge.
let lowGlow = CGGradient(
    colorsSpace: space,
    colors: [color(0xFF5D3B, 0.14), color(0xFF5D3B, 0.0)] as CFArray,
    locations: [0.0, 1.0]
)!
ctx.drawRadialGradient(
    lowGlow,
    startCenter: CGPoint(x: 170, y: 150),
    startRadius: 5,
    endCenter: CGPoint(x: 170, y: 150),
    endRadius: 360,
    options: []
)
ctx.restoreGState()

// Tile rim.
ctx.saveGState()
let rimPath = CGPath(roundedRect: baseRect.insetBy(dx: 2.5, dy: 2.5), cornerWidth: 183, cornerHeight: 183, transform: nil)
ctx.addPath(rimPath)
ctx.setStrokeColor(color(0xFFFFFF, 0.13))
ctx.setLineWidth(4)
ctx.strokePath()
ctx.restoreGState()

// Lens ring.
let center = CGPoint(x: 512, y: 512)
let ringRadius: CGFloat = 238
let ringWidth: CGFloat = 58

ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 30, color: color(0xFF5D3B, 0.32))
let ringPath = CGPath(ellipseIn: CGRect(x: center.x - ringRadius, y: center.y - ringRadius, width: ringRadius * 2, height: ringRadius * 2), transform: nil)
ctx.addPath(ringPath)
ctx.setStrokeColor(color(0xFF5D3B))
ctx.setLineWidth(ringWidth)
ctx.strokePath()
ctx.restoreGState()

ctx.saveGState()
ctx.addPath(ringPath)
ctx.setLineWidth(ringWidth)
ctx.replacePathWithStrokedPath()
ctx.clip()
let ringGradient = CGGradient(
    colorsSpace: space,
    colors: [color(0xFF8A64), color(0xFF5D3B), color(0xCF3B22)] as CFArray,
    locations: [0.0, 0.5, 1.0]
)!
ctx.drawLinearGradient(
    ringGradient,
    start: CGPoint(x: 280, y: 800),
    end: CGPoint(x: 750, y: 220),
    options: []
)
ctx.restoreGState()

// Inner glass disc.
let discRadius: CGFloat = 196
let discRect = CGRect(x: center.x - discRadius, y: center.y - discRadius, width: discRadius * 2, height: discRadius * 2)
ctx.saveGState()
ctx.addEllipse(in: discRect)
ctx.setFillColor(color(0x161512))
ctx.fillPath()
ctx.restoreGState()

ctx.saveGState()
ctx.addEllipse(in: discRect.insetBy(dx: 2, dy: 2))
ctx.setStrokeColor(color(0xFFFFFF, 0.08))
ctx.setLineWidth(4)
ctx.strokePath()
ctx.restoreGState()

// Glass highlight near the top of the disc.
ctx.saveGState()
ctx.addEllipse(in: discRect)
ctx.clip()
let glassGradient = CGGradient(
    colorsSpace: space,
    colors: [color(0xFFFFFF, 0.10), color(0xFFFFFF, 0.0)] as CFArray,
    locations: [0.0, 1.0]
)!
ctx.drawLinearGradient(
    glassGradient,
    start: CGPoint(x: 512, y: 712),
    end: CGPoint(x: 512, y: 530),
    options: []
)
ctx.restoreGState()

// Audio waveform inside the lens.
struct Bar {
    let offset: CGFloat
    let height: CGFloat
    let hex: UInt32
}

let bars: [Bar] = [
    Bar(offset: -122, height: 84, hex: 0xEFB24A),
    Bar(offset: -61, height: 146, hex: 0xF6C466),
    Bar(offset: 0, height: 224, hex: 0xF4F0E7),
    Bar(offset: 61, height: 146, hex: 0xF6C466),
    Bar(offset: 122, height: 84, hex: 0xEFB24A)
]

let barWidth: CGFloat = 38
for bar in bars {
    let rect = CGRect(
        x: center.x + bar.offset - barWidth / 2,
        y: center.y - bar.height / 2,
        width: barWidth,
        height: bar.height
    )
    let path = CGPath(roundedRect: rect, cornerWidth: barWidth / 2, cornerHeight: barWidth / 2, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -4), blur: 14, color: color(bar.hex, 0.22))
    ctx.addPath(path)
    ctx.setFillColor(color(bar.hex))
    ctx.fillPath()
    ctx.restoreGState()
}

// Tiny amber glint on the ring.
ctx.saveGState()
ctx.setFillColor(color(0xFFE3B0, 0.9))
let glintRect = CGRect(x: 663, y: 692, width: 34, height: 14)
let glint = CGPath(roundedRect: glintRect, cornerWidth: 7, cornerHeight: 7, transform: nil)
ctx.addPath(glint)
ctx.fillPath()
ctx.restoreGState()

guard let master = ctx.makeImage() else { fatalError("Could not make icon image") }
let rep = NSBitmapImageRep(cgImage: master)
guard let png = rep.representation(using: .png, properties: [:]) else { fatalError("Could not encode PNG") }

let masterURL = URL(fileURLWithPath: outputPath)
try FileManager.default.createDirectory(at: masterURL.deletingLastPathComponent(), withIntermediateDirectories: true)
try png.write(to: masterURL)
print("Wrote \(masterURL.path)")
