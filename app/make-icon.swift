import AppKit

// Flat light icon in the panel's own language: near-white squircle, hairline
// edge, a quiet cloud bed and one deep-green monoline pulse (Palette.live).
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

ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 28, color: NSColor.black.withAlphaComponent(0.10).cgColor)
ctx.addPath(shape); ctx.setFillColor(NSColor(calibratedWhite: 0.97, alpha: 1).cgColor); ctx.fillPath()
ctx.restoreGState()

ctx.saveGState(); ctx.addPath(shape); ctx.clip()
let colors = [NSColor(calibratedWhite: 0.995, alpha: 1).cgColor,
              NSColor(calibratedRed: 0.945, green: 0.955, blue: 0.95, alpha: 1).cgColor] as CFArray
let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1])!
ctx.drawLinearGradient(grad, start: CGPoint(x: 512, y: 928), end: CGPoint(x: 512, y: 96), options: [])
ctx.restoreGState()

ctx.saveGState()
ctx.addPath(CGPath(roundedRect: tile.insetBy(dx: 1.5, dy: 1.5), cornerWidth: radius - 1.5, cornerHeight: radius - 1.5, transform: nil))
ctx.setStrokeColor(NSColor(calibratedRed: 0.80, green: 0.83, blue: 0.815, alpha: 1).cgColor); ctx.setLineWidth(3); ctx.strokePath()
ctx.restoreGState()

let cloud = CGMutablePath()
cloud.addRoundedRect(in: CGRect(x: 250, y: 330, width: 524, height: 250), cornerWidth: 120, cornerHeight: 120)
cloud.addEllipse(in: CGRect(x: 300, y: 430, width: 260, height: 260))
cloud.addEllipse(in: CGRect(x: 470, y: 470, width: 300, height: 300))
cloud.addEllipse(in: CGRect(x: 600, y: 400, width: 220, height: 220))
ctx.saveGState()
ctx.addPath(cloud); ctx.setFillColor(NSColor(calibratedRed: 0.885, green: 0.925, blue: 0.905, alpha: 1).cgColor); ctx.fillPath()
ctx.restoreGState()

let pulse = CGMutablePath()
let pts: [(CGFloat, CGFloat)] = [(286, 512), (392, 512), (452, 648), (560, 352), (640, 540), (742, 540)]
pulse.move(to: CGPoint(x: pts[0].0, y: pts[0].1))
for p in pts.dropFirst() { pulse.addLine(to: CGPoint(x: p.0, y: p.1)) }
ctx.saveGState()
ctx.addPath(pulse); ctx.setLineWidth(52); ctx.setLineCap(.round); ctx.setLineJoin(.round)
ctx.setStrokeColor(NSColor(calibratedRed: 0.09, green: 0.52, blue: 0.34, alpha: 1).cgColor); ctx.strokePath()
ctx.restoreGState()

NSGraphicsContext.restoreGraphicsState()
try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
