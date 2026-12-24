import AppKit
import CoreGraphics

let out = CommandLine.arguments[1]
let S: CGFloat = 1024
let rect = CGRect(x: 100, y: 100, width: 824, height: 824)
let radius: CGFloat = 185

func color(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(red: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: a)
}
func gradient(_ a: UInt32, _ b: UInt32) -> CGGradient {
    CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [color(a), color(b)] as CFArray, locations: [0, 1])!
}
func roundRect(_ r: CGRect, _ rad: CGFloat) -> CGPath { CGPath(roundedRect: r, cornerWidth: rad, cornerHeight: rad, transform: nil) }

/// The icon tile: shadow, gradient, soft top highlight. Returns after clipping is released.
func tile(_ ctx: CGContext, top: UInt32, bottom: UInt32) {
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 28, color: color(0x000000, 0.30))
    ctx.addPath(roundRect(rect, radius)); ctx.setFillColor(color(bottom)); ctx.fillPath()
    ctx.restoreGState()
    ctx.saveGState()
    ctx.addPath(roundRect(rect, radius)); ctx.clip()
    ctx.drawLinearGradient(gradient(top, bottom), start: CGPoint(x: 0, y: rect.maxY), end: CGPoint(x: 0, y: rect.minY), options: [])
    let hi = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [color(0xFFFFFF, 0.20), color(0xFFFFFF, 0.0)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(hi, start: CGPoint(x: 0, y: rect.maxY), end: CGPoint(x: 0, y: rect.midY + 60), options: [])
    ctx.restoreGState()
}
func bar(_ ctx: CGContext, x: CGFloat, midY: CGFloat, w: CGFloat, h: CGFloat, _ c: CGColor) {
    ctx.addPath(roundRect(CGRect(x: x - w / 2, y: midY - h / 2, width: w, height: h), w / 2)); ctx.setFillColor(c); ctx.fillPath()
}
func line(_ ctx: CGContext, _ a: CGPoint, _ b: CGPoint, w: CGFloat, _ c: CGColor) {
    ctx.setStrokeColor(c); ctx.setLineWidth(w); ctx.setLineCap(.round); ctx.move(to: a); ctx.addLine(to: b); ctx.strokePath()
}
func soft(_ ctx: CGContext, _ draw: () -> Void) {
    ctx.saveGState(); ctx.setShadow(offset: CGSize(width: 0, height: -6), blur: 10, color: color(0x000000, 0.22)); draw(); ctx.restoreGState()
}

// A: voice becomes text (indigo)
func iconA(_ ctx: CGContext) {
    tile(ctx, top: 0x7B7CF6, bottom: 0x3A2FA8)
    let white = color(0xFFFFFF)
    soft(ctx) {
        let hs: [CGFloat] = [150, 270, 400, 290, 190]
        for (i, h) in hs.enumerated() { bar(ctx, x: 232 + CGFloat(i) * 58, midY: 512, w: 34, h: h, white) }
        let ys: [CGFloat] = [610, 512, 414]; let ls: [CGFloat] = [230, 270, 150]
        for (i, y) in ys.enumerated() { line(ctx, CGPoint(x: 548, y: y), CGPoint(x: 548 + ls[i], y: y), w: 34, color(0xFFFFFF, 0.92)) }
    }
}
// FINAL: shape A (voice becomes text) in the teal colours of B
func iconFinal(_ ctx: CGContext) {
    tile(ctx, top: 0x2BD3C6, bottom: 0x0B5E8A)
    let white = color(0xFFFFFF)
    soft(ctx) {
        let hs: [CGFloat] = [150, 270, 400, 290, 190]
        for (i, h) in hs.enumerated() { bar(ctx, x: 232 + CGFloat(i) * 58, midY: 512, w: 34, h: h, white) }
        let ys: [CGFloat] = [610, 512, 414]; let ls: [CGFloat] = [230, 270, 150]
        for (i, y) in ys.enumerated() { line(ctx, CGPoint(x: 548, y: y), CGPoint(x: 548 + ls[i], y: y), w: 34, color(0xFFFFFF, 0.92)) }
    }
}
// B: microphone with ripples (teal)
func iconB(_ ctx: CGContext) {
    tile(ctx, top: 0x2BD3C6, bottom: 0x0B5E8A)
    let white = color(0xFFFFFF)
    soft(ctx) {
        ctx.addPath(roundRect(CGRect(x: 412, y: 450, width: 200, height: 330), 100)); ctx.setFillColor(white); ctx.fillPath()
        ctx.setStrokeColor(white); ctx.setLineWidth(34); ctx.setLineCap(.round)
        ctx.addArc(center: CGPoint(x: 512, y: 470), radius: 150, startAngle: .pi, endAngle: 0, clockwise: false); ctx.strokePath()
        line(ctx, CGPoint(x: 512, y: 320), CGPoint(x: 512, y: 250), w: 34, white)
        line(ctx, CGPoint(x: 430, y: 250), CGPoint(x: 594, y: 250), w: 34, white)
        for (r, a) in [(CGFloat(215), 0.75), (CGFloat(280), 0.45)] {
            ctx.setStrokeColor(color(0xFFFFFF, CGFloat(a))); ctx.setLineWidth(26)
            ctx.addArc(center: CGPoint(x: 512, y: 615), radius: r, startAngle: .pi * 0.80, endAngle: .pi * 0.62, clockwise: true); ctx.strokePath()
            ctx.addArc(center: CGPoint(x: 512, y: 615), radius: r, startAngle: .pi * 0.20, endAngle: .pi * 0.38, clockwise: false); ctx.strokePath()
        }
    }
}
// C: speech bubble with transcript lines (warm)
func iconC(_ ctx: CGContext) {
    tile(ctx, top: 0xFFB347, bottom: 0xE5446D)
    soft(ctx) {
        let bubble = CGMutablePath()
        bubble.addPath(roundRect(CGRect(x: 232, y: 400, width: 560, height: 380), 110))
        bubble.move(to: CGPoint(x: 330, y: 420)); bubble.addLine(to: CGPoint(x: 300, y: 290)); bubble.addLine(to: CGPoint(x: 450, y: 405)); bubble.closeSubpath()
        ctx.addPath(bubble); ctx.setFillColor(color(0xFFFFFF)); ctx.fillPath()
    }
    let ink = color(0xD23B64)
    line(ctx, CGPoint(x: 330, y: 665), CGPoint(x: 694, y: 665), w: 34, ink)
    line(ctx, CGPoint(x: 330, y: 590), CGPoint(x: 640, y: 590), w: 34, color(0xD23B64, 0.75))
    line(ctx, CGPoint(x: 330, y: 515), CGPoint(x: 560, y: 515), w: 34, color(0xD23B64, 0.5))
}
// D: M monogram from a waveform, with a record dot (graphite)
func iconD(_ ctx: CGContext) {
    tile(ctx, top: 0x4A4F63, bottom: 0x14161F)
    soft(ctx) {
        let white = color(0xFFFFFF)
        ctx.setStrokeColor(white); ctx.setLineWidth(70); ctx.setLineCap(.round); ctx.setLineJoin(.round)
        ctx.move(to: CGPoint(x: 262, y: 300)); ctx.addLine(to: CGPoint(x: 262, y: 700)); ctx.addLine(to: CGPoint(x: 512, y: 420))
        ctx.addLine(to: CGPoint(x: 762, y: 700)); ctx.addLine(to: CGPoint(x: 762, y: 300)); ctx.strokePath()
        ctx.setFillColor(color(0xFF3B30)); ctx.fillEllipse(in: CGRect(x: 720, y: 715, width: 110, height: 110))
    }
}

let designs: [(String, String, (CGContext) -> Void)] = [
    ("A", "Voice to text", iconA), ("B", "Microphone", iconB), ("C", "Speech bubble", iconC), ("D", "M monogram", iconD),
]
func render(_ draw: (CGContext) -> Void) -> CGImage {
    let ctx = CGContext(data: nil, width: Int(S), height: Int(S), bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    draw(ctx); return ctx.makeImage()!
}
func save(_ image: CGImage, _ path: String) {
    let rep = NSBitmapImageRep(cgImage: image); try? rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path))
}
// Usage: make-icons <output folder> [final]   ("final" writes only AppIcon-1024.png)
if CommandLine.arguments.count > 2 && CommandLine.arguments[2] == "final" {
    save(render(iconFinal), "\(out)/AppIcon-1024.png"); print("final ok"); exit(0)
}
var images: [CGImage] = []
for (key, name, draw) in designs {
    let img = render(draw); images.append(img)
    save(img, "\(out)/icon-\(key)-\(name.lowercased().replacingOccurrences(of: " ", with: "-")).png")
}

// Contact sheet: big icons on light, then small sizes on light and dark.
let W = 2200, H = 1100
let sheet = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
sheet.setFillColor(color(0xF2F3F7)); sheet.fill(CGRect(x: 0, y: 0, width: W, height: H))
sheet.setFillColor(color(0x1C1D22)); sheet.fill(CGRect(x: 0, y: 0, width: W, height: 330))
func label(_ text: String, x: CGFloat, y: CGFloat, size: CGFloat, _ c: NSColor) {
    NSGraphicsContext.current = NSGraphicsContext(cgContext: sheet, flipped: false)
    (text as NSString).draw(at: NSPoint(x: x, y: y), withAttributes: [.font: NSFont.systemFont(ofSize: size, weight: .semibold), .foregroundColor: c])
}
for (i, img) in images.enumerated() {
    let x = CGFloat(40 + i * 540)
    sheet.draw(img, in: CGRect(x: x, y: 450, width: 500, height: 500))
    label("\(designs[i].0)  \(designs[i].1)", x: x + 130, y: 1010, size: 40, .black)
    // small sizes on dark strip
    var sx = x + 30
    for size in [160.0, 96.0, 48.0, 24.0] {
        sheet.draw(img, in: CGRect(x: sx, y: 90 + (160 - size) / 2, width: size, height: size)); sx += CGFloat(size) + 24
    }
    // small sizes on light strip
    sx = x + 30
    for size in [128.0, 64.0, 32.0] {
        sheet.draw(img, in: CGRect(x: sx, y: 350 + (128 - size) / 2 - 0, width: size, height: size)); sx += CGFloat(size) + 20
    }
}
label("Small sizes: Dock/Finder (light) and menu/permission prompts (dark)", x: 40, y: 20, size: 26, NSColor(white: 0.7, alpha: 1))
save(sheet.makeImage()!, "\(out)/icon-options-sheet.png")
print("ok")
