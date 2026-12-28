#!/usr/bin/env swift
// Makes the iPhone, Apple TV and Vision Pro icons in the Mac icon's colors: swift Tools/device_icons.swift
import AppKit
let root = "Devices", colors = [NSColor(srgbRed: 0.46, green: 0.42, blue: 0.86, alpha: 1).cgColor, NSColor(srgbRed: 0.13, green: 0.10, blue: 0.38, alpha: 1).cgColor] as CFArray
/// A video player, ghosted behind the letters: a screen, a play triangle and a progress bar.
func drawPlayer(in r: CGRect, ctx: CGContext) {
    let s = r.width; ctx.saveGState(); defer { ctx.restoreGState() }
    ctx.setFillColor(NSColor.white.withAlphaComponent(0.15).cgColor); ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.15).cgColor)
    let line = s * 0.034, screen = CGRect(x: r.minX + s * 0.11, y: r.midY - s * 0.285, width: s * 0.78, height: s * 0.515)
    ctx.setLineWidth(line); ctx.addPath(CGPath(roundedRect: screen, cornerWidth: s * 0.075, cornerHeight: s * 0.075, transform: nil)); ctx.strokePath()
    let c = CGPoint(x: r.midX + s * 0.02, y: r.midY + s * 0.0), k = s * 0.205
    let a = CGPoint(x: c.x - k * 0.8, y: c.y + k), b = CGPoint(x: c.x + k, y: c.y), d = CGPoint(x: c.x - k * 0.8, y: c.y - k), t = CGMutablePath()
    t.move(to: CGPoint(x: a.x, y: c.y)); for (x, y) in [(a, b), (b, d), (d, a)] { t.addArc(tangent1End: x, tangent2End: y, radius: s * 0.022) }; t.closeSubpath(); ctx.addPath(t); ctx.fillPath()
    let bar = CGRect(x: screen.minX + s * 0.07, y: screen.minY + s * 0.042, width: screen.width - s * 0.14, height: s * 0.026), knob = s * 0.034
    let track = CGMutablePath(); track.addRoundedRect(in: bar, cornerWidth: bar.height / 2, cornerHeight: bar.height / 2); track.addEllipse(in: CGRect(x: bar.minX + bar.width * 0.38 - knob, y: bar.midY - knob, width: knob * 2, height: knob * 2))
    ctx.addPath(track); ctx.fillPath()
}
func draw(_ w: Int, _ h: Int, back: Bool, front: Bool, _ path: String) {
    let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: (back ? CGImageAlphaInfo.noneSkipLast : .premultipliedLast).rawValue)!
    if back { c.drawLinearGradient(CGGradient(colorsSpace: nil, colors: colors, locations: [0, 1])!, start: CGPoint(x: 0, y: h), end: CGPoint(x: w, y: 0), options: []) }
    if back { let k = CGFloat(min(w, h)); drawPlayer(in: CGRect(x: (CGFloat(w) - k) / 2, y: (CGFloat(h) - k) / 2, width: k, height: k), ctx: c) }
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
