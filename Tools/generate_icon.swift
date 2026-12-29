#!/usr/bin/env swift
// Generates the app icon in the same periodic-table style as M3 Tracker: atomic number
// "27", tipped 45° to the left, the "Vv" symbol, and the name along the bottom, on
// iridescent green, with a vault's hand wheel ghosted behind.
// Run with:
//   swift Tools/generate_icon.swift
//
// Produces two variants, because the name is an unreadable smudge at the 16
// and 32 point sizes macOS uses in Finder lists and dialogs:
//   Resources/AppIcon.png       — full tile, used from 128pt up
//   Resources/AppIcon-small.png — no name, larger symbol, used at 16-64pt

import AppKit

let textColor = NSColor.white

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

func renderIcon(includeName: Bool) -> NSImage {
let canvas: CGFloat = 1024
let image = NSImage(size: NSSize(width: canvas, height: canvas))

image.lockFocus()
guard let ctx = NSGraphicsContext.current?.cgContext else {
    fatalError("no graphics context")
}

// A small margin keeps the tile from looking oversized beside other Dock icons.
let margin = canvas * 0.045
let tile = CGRect(x: margin, y: margin, width: canvas - margin * 2, height: canvas - margin * 2)
let side = tile.width
let cornerRadius = side * 0.215

let tilePath = CGPath(roundedRect: tile, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)

// MARK: - Iridescent body

ctx.saveGState()
ctx.addPath(tilePath)
ctx.clip()

drawIridescence(in: tile, ctx: ctx)

// Glossy sheen sweeping across the upper-left, as in the reference art.
let gloss = CGMutablePath()
gloss.move(to: CGPoint(x: tile.minX, y: tile.minY + side * 0.52))
gloss.addCurve(
    to: CGPoint(x: tile.minX + side * 0.68, y: tile.maxY),
    control1: CGPoint(x: tile.minX + side * 0.30, y: tile.minY + side * 0.78),
    control2: CGPoint(x: tile.minX + side * 0.34, y: tile.maxY)
)
gloss.addLine(to: CGPoint(x: tile.minX, y: tile.maxY))
gloss.closeSubpath()
ctx.addPath(gloss)
ctx.setFillColor(NSColor.white.withAlphaComponent(0.10).cgColor)
ctx.fillPath()

ctx.restoreGState()
drawWheel(in: tile, ctx: ctx)

// MARK: - Text

func draw(_ string: String, size: CGFloat, at point: CGPoint) {
    let attributes: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: size, weight: .bold),
        .foregroundColor: textColor,
    ]
    NSAttributedString(string: string, attributes: attributes).draw(at: point)
}

func size(of string: String, size: CGFloat) -> NSSize {
    let attributes: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: size, weight: .bold)
    ]
    return NSAttributedString(string: string, attributes: attributes).size()
}

// Atomic number, top-left, tipped 45° to the left (counterclockwise) about
// its own center. Nudged up in the small variant so it still reads once the
// name is gone.
let number = "27"
let numberSize = side * (includeName ? 0.115 : 0.135)
let numberInset = side * 0.075
let numberBox = size(of: number, size: numberSize)
let numberCenter = CGPoint(
    x: tile.minX + numberInset + numberBox.width / 2,
    y: tile.maxY - numberInset - numberBox.height / 2
)
ctx.saveGState()
ctx.translateBy(x: numberCenter.x, y: numberCenter.y)
ctx.rotate(by: .pi / 4)
draw(number, size: numberSize, at: CGPoint(x: -numberBox.width / 2, y: -numberBox.height / 2))
ctx.restoreGState()

// The element symbol, centered. Without the name below it, it grows and recenters to
// fill the tile.
let symbol = "Vv"
// A two-letter symbol is wider than M3's "M³", so the nameless variant can't grow as far without
// running into the 27; it sits a little below center to clear it.
drawSymbol(symbol, in: tile, includeName: includeName, ctx: ctx)

// Name along the bottom.
if includeName {
    let nameSize = side * 0.088
    let name = "VideoVault"
    let nameWidth = size(of: name, size: nameSize).width
    draw(name, size: nameSize, at: CGPoint(
        x: tile.midX - nameWidth / 2,
        y: tile.minY + side * 0.105
    ))
}

image.unlockFocus()
return image
}

// MARK: - Element symbol (shared rule across every app's icon)

/// Draws the element symbol at the same visual size in every app's icon, matched to
/// Migraine Tracker's "Mt": capitals 43.5% of the tile tall, baseline 29% of the way up.
/// A wide symbol shrinks only as far as needed to stay within 66% of the tile's width.
/// Without the name (the 16-64pt variant) it grows a little and sits just below center,
/// clear of the 27.
func drawSymbol(_ symbol: String, in tile: CGRect, includeName: Bool, ctx: CGContext,
                superscript: String? = nil) {
    let side = tile.width
    let capTarget = side * (includeName ? 0.435 : 0.46)
    let maxWidth = side * (includeName ? 0.66 : 0.70)
    func font(_ size: CGFloat) -> NSFont { NSFont.systemFont(ofSize: size, weight: .bold) }
    func line(_ text: String, _ size: CGFloat) -> CTLine {
        CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
            .font: font(size), .foregroundColor: textColor,
        ]))
    }
    func ink(_ text: String, _ size: CGFloat) -> CGRect {
        ctx.textPosition = .zero
        return CTLineGetImageBounds(line(text, size), ctx)
    }
    // A superscript (M3 Tracker's "³") rides at 40% of the symbol's size, top-aligned with it.
    func totalWidth(_ size: CGFloat) -> CGFloat {
        let main = ink(symbol, size)
        guard let superscript else { return main.width }
        return main.maxX - main.minX + ink(superscript, size * 0.40).width + size * 0.02
    }
    let reference: CGFloat = 100
    let size = min(capTarget / font(reference).capHeight * reference,
                   maxWidth / totalWidth(reference) * reference)
    let capHeight = font(size).capHeight
    let main = ink(symbol, size)
    let x = tile.midX - totalWidth(size) / 2 - main.minX
    let baseline = includeName ? tile.minY + side * 0.29 : tile.midY - capHeight / 2 - side * 0.07

    ctx.saveGState()
    ctx.textMatrix = .identity
    ctx.textPosition = CGPoint(x: x, y: baseline)
    CTLineDraw(line(symbol, size), ctx)
    if let superscript {
        let small = size * 0.40
        let supInk = ink(superscript, small)
        ctx.textPosition = CGPoint(x: x + main.maxX + size * 0.02 - supInk.minX,
                                   y: baseline + capHeight - supInk.maxY)
        CTLineDraw(line(superscript, small), ctx)
    }
    ctx.restoreGState()
}


// MARK: - Write PNGs

func write(_ image: NSImage, to path: String) throws {
    guard let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
          let png = rep.representation(using: .png, properties: [:]) else {
        fatalError("failed to render PNG")
    }
    try png.write(to: URL(fileURLWithPath: path))
    print("Wrote \(path)")
}

try write(renderIcon(includeName: true), to: "Resources/AppIcon.png")
try write(renderIcon(includeName: false), to: "Resources/AppIcon-small.png")
