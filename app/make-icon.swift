import AppKit

// 1024 px icon master. Native Big Sur proportions: a small transparent margin,
// a soft graphite squircle, hairline edge, and one quiet mint pulse. The app
// itself stays almost monochrome; the icon is only a small warm accent in Dock.
let out = CommandLine.arguments[1]
let px = 1024
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let ctx = NSGraphicsContext.current!.cgContext
ctx.clear(CGRect(x: 0, y: 0, width: px, height: px))
let tile = CGRect(x: 96, y: 96, width: 832, height: 832)
let radius: CGFloat = 188
let shape = CGPath(roundedRect: tile, cornerWidth: radius, cornerHeight: radius, transform: nil)

// Outer shadow is part of the master so it looks settled on the Dock.
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -18), blur: 34, color: NSColor.black.withAlphaComponent(0.28).cgColor)
ctx.addPath(shape); ctx.setFillColor(NSColor(calibratedWhite: 0.12, alpha: 1).cgColor); ctx.fillPath()
ctx.restoreGState()

// Graphite surface, light from top-left, fading into deep ink at the foot.
ctx.saveGState()
ctx.addPath(shape); ctx.clip()
let colors = [NSColor(calibratedRed: 0.22, green: 0.26, blue: 0.27, alpha: 1).cgColor,
              NSColor(calibratedRed: 0.12, green: 0.145, blue: 0.15, alpha: 1).cgColor,
              NSColor(calibratedRed: 0.075, green: 0.09, blue: 0.095, alpha: 1).cgColor] as CFArray
let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 0.54, 1])!
ctx.drawLinearGradient(grad, start: CGPoint(x: 200, y: 940), end: CGPoint(x: 830, y: 110), options: [])

// Soft overhead sheen, a subtle inner edge and a faint bottom highlight.
let sheen = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [NSColor.white.withAlphaComponent(0.20).cgColor, NSColor.white.withAlphaComponent(0).cgColor] as CFArray, locations: [0, 1])!
ctx.drawRadialGradient(sheen, startCenter: CGPoint(x: 430, y: 900), startRadius: 0, endCenter: CGPoint(x: 430, y: 760), endRadius: 760, options: [])
ctx.restoreGState()

ctx.saveGState()
ctx.addPath(CGPath(roundedRect: tile.insetBy(dx: 2, dy: 2), cornerWidth: radius - 2, cornerHeight: radius - 2, transform: nil))
ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.16).cgColor); ctx.setLineWidth(4); ctx.strokePath()
ctx.restoreGState()

// Pulse: round-capped, optically centred, with a restrained mint tint.
let pulse = CGMutablePath()
let pts: [(CGFloat, CGFloat)] = [(206, 512), (322, 512), (408, 724), (558, 274), (668, 536), (818, 536)]
pulse.move(to: CGPoint(x: pts[0].0, y: pts[0].1))
for p in pts.dropFirst() { pulse.addLine(to: CGPoint(x: p.0, y: p.1)) }
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -7), blur: 24, color: NSColor(calibratedRed: 0.36, green: 0.78, blue: 0.64, alpha: 0.26).cgColor)
ctx.addPath(pulse); ctx.setLineWidth(58); ctx.setLineCap(.round); ctx.setLineJoin(.round)
ctx.setStrokeColor(NSColor(calibratedRed: 0.86, green: 0.95, blue: 0.91, alpha: 1).cgColor); ctx.strokePath()
ctx.restoreGState()

NSGraphicsContext.restoreGraphicsState()
try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
