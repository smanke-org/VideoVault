#!/usr/bin/env swift
// Makes the iPhone, Apple TV and Vision Pro icons in the Mac icon's colors: swift Tools/device_icons.swift
import AppKit
let root = "Devices"
/// Green that shifts like a beetle's wing: emerald at heart, with bands of lime, aqua and a breath of violet.
func drawIridescence(in r: CGRect, ctx: CGContext) {
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    func c(_ x: Double, _ g: Double, _ b: Double, _ a: Double = 1) -> CGColor { CGColor(colorSpace: space, components: [x, g, b, a])! }
    func line(_ cs: [CGColor], _ at: [CGFloat], _ a: CGPoint, _ b: CGPoint) { ctx.drawLinearGradient(CGGradient(colorsSpace: space, colors: cs as CFArray, locations: at)!, start: a, end: b, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]) }
    func glow(_ col: (Double, Double, Double), _ a: Double, _ x: CGFloat, _ y: CGFloat, _ k: CGFloat) { let p = CGPoint(x: r.minX + r.width * x, y: r.minY + r.height * y); ctx.drawRadialGradient(CGGradient(colorsSpace: space, colors: [c(col.0, col.1, col.2, a), c(col.0, col.1, col.2, 0)] as CFArray, locations: [0, 1])!, startCenter: p, startRadius: 0, endCenter: p, endRadius: max(r.width, r.height) * k, options: []) }
    ctx.saveGState(); defer { ctx.restoreGState() }; ctx.clip(to: r)
    line([c(0.20, 0.74, 0.42), c(0.02, 0.50, 0.36), c(0.00, 0.44, 0.42), c(0.02, 0.34, 0.24), c(0.01, 0.20, 0.17)], [0, 0.3, 0.52, 0.74, 1], CGPoint(x: r.minX, y: r.maxY), CGPoint(x: r.maxX, y: r.minY))
    ctx.setBlendMode(.screen)
    glow((0.62, 0.85, 0.10), 0.62, 0.10, 0.62, 0.42); glow((0.05, 0.78, 0.85), 0.60, 0.72, 0.92, 0.50); glow((0.36, 0.26, 0.90), 0.50, 0.98, 0.42, 0.40); glow((0.10, 0.85, 0.45), 0.42, 0.42, 0.06, 0.42); glow((0.72, 0.80, 0.15), 0.32, 0.88, 0.04, 0.30)
    // Thin sheens across, where the color turns.
    line([c(1, 1, 1, 0), c(0.75, 1, 0.80, 0.20), c(0.35, 0.95, 1, 0.14), c(1, 1, 1, 0)], [0.30, 0.42, 0.50, 0.60], CGPoint(x: r.minX, y: r.maxY), CGPoint(x: r.maxX, y: r.minY))
}

/// The hand wheel of a vault door, ghosted behind the letters: the door's rim with its bolts, and a wheel with five handles.
func drawWheel(in r: CGRect, ctx: CGContext) {
    let s = r.width, m = CGPoint(x: r.midX, y: r.midY); ctx.saveGState(); defer { ctx.restoreGState() }
    ctx.setAlpha(0.20); ctx.beginTransparencyLayer(auxiliaryInfo: nil); defer { ctx.endTransparencyLayer() }
    let white = CGColor(gray: 1, alpha: 1); ctx.setFillColor(white); ctx.setStrokeColor(white); ctx.setLineCap(.round)
    func disc(_ p: CGPoint, _ k: CGFloat) { ctx.fillEllipse(in: CGRect(x: p.x - k, y: p.y - k, width: k * 2, height: k * 2)) }
    func ring(_ k: CGFloat, _ w: CGFloat) { ctx.setLineWidth(w); ctx.strokeEllipse(in: CGRect(x: m.x - k, y: m.y - k, width: k * 2, height: k * 2)) }
    func on(_ k: CGFloat, _ a: CGFloat) -> CGPoint { CGPoint(x: m.x + cos(a) * k, y: m.y + sin(a) * k) }
    ring(s * 0.425, s * 0.022); for i in 0..<10 { disc(on(s * 0.425, .pi / 2 + (CGFloat(i) + 0.5) * .pi / 5), s * 0.022) }
    ring(s * 0.235, s * 0.046)
    for i in 0..<5 { let a = .pi / 2 + CGFloat(i) * 2 * .pi / 5; ctx.setLineWidth(s * 0.042); ctx.move(to: m); ctx.addLine(to: on(s * 0.335, a)); ctx.strokePath(); disc(on(s * 0.345, a), s * 0.040) }
    disc(m, s * 0.085)
}
func draw(_ w: Int, _ h: Int, back: Bool, front: Bool, _ path: String) {
    let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: (back ? CGImageAlphaInfo.noneSkipLast : .premultipliedLast).rawValue)!
    if back { drawIridescence(in: CGRect(x: 0, y: 0, width: w, height: h), ctx: c) }
    if back { let k = CGFloat(min(w, h)); drawWheel(in: CGRect(x: (CGFloat(w) - k) / 2, y: (CGFloat(h) - k) / 2, width: k, height: k), ctx: c) }
    if front {
        NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false); let s = CGFloat(min(w, h)), f = NSFont.systemFont(ofSize: s * 0.58, weight: .bold)
        let t = NSAttributedString(string: "Vv", attributes: [.font: f, .foregroundColor: NSColor.white]), z = t.size(); t.draw(at: NSPoint(x: (CGFloat(w) - z.width) / 2, y: CGFloat(h) / 2 - f.capHeight / 2 + f.descender)); NSGraphicsContext.current = nil
    }
    try! FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
    try! NSBitmapImageRep(cgImage: c.makeImage()!).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path))
}
func json(_ dir: String, _ o: [String: Any]) { try! FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true); var x = o; x["info"] = ["author": "xcode", "version": 1]; try! JSONSerialization.data(withJSONObject: x, options: [.prettyPrinted, .sortedKeys]).write(to: URL(fileURLWithPath: dir + "/Contents.json")) }
let ph = root + "/Phone/Assets.xcassets"; json(ph, [:]); json(ph + "/AppIcon.appiconset", ["images": [["idiom": "universal", "platform": "ios", "size": "1024x1024", "filename": "icon.png"]]]); draw(1024, 1024, back: true, front: true, ph + "/AppIcon.appiconset/icon.png")
let tv = root + "/TV/Assets.xcassets", b = tv + "/App Icon & Top Shelf Image.brandassets"; json(tv, [:])
json(b, ["assets": [["filename": "App Icon - App Store.imagestack", "idiom": "tv", "role": "primary-app-icon", "size": "1280x768"], ["filename": "App Icon.imagestack", "idiom": "tv", "role": "primary-app-icon", "size": "400x240"], ["filename": "Top Shelf Image Wide.imageset", "idiom": "tv", "role": "top-shelf-image-wide", "size": "2320x720"], ["filename": "Top Shelf Image.imageset", "idiom": "tv", "role": "top-shelf-image", "size": "1920x720"]]])
for (n, w, h, scales) in [("App Icon", 400, 240, [1, 2]), ("App Icon - App Store", 1280, 768, [1])] {
    let s = "\(b)/\(n).imagestack"; json(s, ["layers": [["filename": "Front.imagestacklayer"], ["filename": "Back.imagestacklayer"]]])
    for l in ["Front", "Back"] { json("\(s)/\(l).imagestacklayer", [:]); let d = "\(s)/\(l).imagestacklayer/Content.imageset"; json(d, ["images": scales.map { ["idiom": "tv", "scale": "\($0)x", "filename": "\($0).png"] }]); for k in scales { draw(w * k, h * k, back: l == "Back", front: l == "Front", "\(d)/\(k).png") } }
}
for (n, w) in [("Top Shelf Image", 1920), ("Top Shelf Image Wide", 2320)] { let d = "\(b)/\(n).imageset"; json(d, ["images": [1, 2].map { ["idiom": "tv", "scale": "\($0)x", "filename": "\($0).png"] }]); for k in [1, 2] { draw(w * k, 720 * k, back: true, front: true, "\(d)/\(k).png") } }

// The Vision Pro icon: two layers, cut to a circle by the system.
let vi = root + "/Vision/Assets.xcassets", st = vi + "/AppIcon.solidimagestack"; json(vi, [:]); json(st, ["layers": [["filename": "Front.solidimagestacklayer"], ["filename": "Back.solidimagestacklayer"]]])
for l in ["Front", "Back"] { json("\(st)/\(l).solidimagestacklayer", [:]); let d = "\(st)/\(l).solidimagestacklayer/Content.imageset"; json(d, ["images": [["idiom": "vision", "scale": "2x", "filename": "2.png"]]]); draw(1024, 1024, back: l == "Back", front: l == "Front", d + "/2.png") }
