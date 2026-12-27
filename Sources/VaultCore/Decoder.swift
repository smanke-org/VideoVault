import AVFoundation
import CMedia
import CoreVideo

/// Reads one track of a stored video. Everything stays in this process's memory.
final class TrackDecoder: @unchecked Sendable {
    struct Picture { let buffer: CVPixelBuffer, pts: Double, duration: Double }
    private let box: ReadBox, gate = Gate(); private var d: OpaquePointer?; private var sound = cm_sound()
    init(_ reader: VaultReader, _ kind: Track.Kind, _ n: Int = 0) throws {
        box = ReadBox(reader, gate: gate)
        let r = cm_dec_open(box.io, kind == .video ? Int32(CM_VIDEO) : kind == .audio ? Int32(CM_AUDIO) : Int32(CM_SUBTITLE), Int32(n), &d)
        if r < 0 { throw gate.error ?? VaultError.media("This track can't be played: \(String(cString: cm_err(r)))") }
    }
    deinit { cm_dec_close(d); cm_sound_free(&sound) }
    private func check(_ r: Int32) throws { if r < 0 { throw gate.error ?? VaultError.media("This video can't be played: \(String(cString: cm_err(r)))") } }
    /// Makes a read in progress give up.
    func cancel() { gate.cancel() }
    func seek(_ t: Double) throws { try check(cm_dec_seek(d, t)) }
    var rotation: Int { Int(cm_dec_rotation(d)) }
    /// Width divided by height once turned upright.
    var aspect: Double { let a = cm_dec_aspect(d); return rotation % 180 == 0 ? a : 1 / a }
    var styles: String { cm_dec_styles(d).map { String(cString: $0) } ?? "" }
    func picture() throws -> Picture? {
        var b: Unmanaged<CVPixelBuffer>?, p = 0.0, l = 0.0; let r = cm_dec_picture(d, &b, &p, &l); try check(r); if r == 1 { return nil }
        return Picture(buffer: b!.takeRetainedValue(), pts: p, duration: l)
    }
    struct Sound { var samples: Data, frames: Int, channels: Int, rate: Int, mask: UInt32, pts: Double }
    func sounds() throws -> Sound? {
        let r = cm_dec_sound(d, &sound); try check(r); if r == 1 { return nil }
        return Sound(samples: Data(bytes: sound.data, count: Int(sound.frames * sound.channels) * 4), frames: Int(sound.frames), channels: Int(sound.channels), rate: Int(sound.rate), mask: sound.mask, pts: sound.pts)
    }
    func caption(_ f: (cm_caption) -> Void) throws -> Bool { var c = cm_caption(); let r = cm_dec_caption(d, &c); defer { cm_caption_free(&c) }; try check(r); if r == 1 { return false }; f(c); return true }
}

/// One subtitle: styled text, or a picture kept compressed until it's shown.
public struct Caption: Sendable, Equatable {
    public struct Run: Sendable, Equatable { public var text: String, bold = false, italic = false, underline = false }
    public var start: Double, end: Double
    public var runs: [Run] = []
    /// Numeric keypad position: 2 is bottom center, 8 top center.
    public var align = 2
    /// Position given by the subtitle, as a part of the picture's size.
    public var at: CGPoint?
    var pixels: Data?; public var frame = CGRect.zero   // part of the picture's size
    var w = 0, h = 0
    public var text: String { runs.map(\.text).joined() }
    public func image() -> CGImage? {
        guard let pixels, let raw = try? (pixels as NSData).decompressed(using: .lzfse) as Data, let p = CGDataProvider(data: raw as CFData) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue), provider: p, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    struct Style { var bold = false, italic = false, underline = false, align = 2 }
    /// The parts of a styles header this app draws. Colors and fonts are left to the viewer's own settings.
    static func styles(_ h: String) -> (styles: [String: Style], size: CGSize) {
        var out: [String: Style] = [:], w = 384.0, ht = 288.0, names: [String] = []
        for l in h.split(whereSeparator: \.isNewline) {
            let p = l.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }; guard p.count == 2 else { continue }
            switch p[0] {
            case "PlayResX": w = Double(p[1]) ?? w
            case "PlayResY": ht = Double(p[1]) ?? ht
            case "Format" where names.isEmpty: names = p[1].split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            case "Style":
                let v = p[1].split(separator: ",", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }; func g(_ n: String) -> String? { names.firstIndex(of: n).flatMap { $0 < v.count ? v[$0] : nil } }
                if let n = g("Name") { out[n] = Style(bold: (Int(g("Bold") ?? "0") ?? 0) != 0, italic: (Int(g("Italic") ?? "0") ?? 0) != 0, underline: (Int(g("Underline") ?? "0") ?? 0) != 0, align: Int(g("Alignment") ?? "2") ?? 2) }
            default: break
            }
        }
        return (out, CGSize(width: max(1, w), height: max(1, ht)))
    }
    /// Reads one styled event: ReadOrder, Layer, Style, Name, three margins, Effect, Text.
    static func parse(_ line: String, start: Double, end: Double, _ known: (styles: [String: Style], size: CGSize)) -> Caption? {
        let f = line.split(separator: ",", maxSplits: 8, omittingEmptySubsequences: false); guard f.count == 9 else { return nil }
        let base = known.styles[f[2].trimmingCharacters(in: .whitespaces)] ?? Style(); var s = base, c = Caption(start: start, end: end), cur = "", drawing = false; c.align = base.align
        func flush() { if !cur.isEmpty { c.runs.append(Run(text: cur, bold: s.bold, italic: s.italic, underline: s.underline)); cur = "" } }
        var i = f[8].startIndex; let t = f[8]
        while i < t.endIndex {
            if t[i] == "{", let e = t[i...].firstIndex(of: "}") {
                flush()
                for tag in t[t.index(after: i)..<e].split(separator: "\\") {
                    if tag.hasPrefix("an"), let n = Int(tag.dropFirst(2)), 1...9 ~= n { c.align = n }
                    else if tag.hasPrefix("pos("), let e = tag.firstIndex(of: ")") { let n = tag[tag.index(tag.startIndex, offsetBy: 4)..<e].split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }; if n.count == 2 { c.at = CGPoint(x: n[0] / known.size.width, y: n[1] / known.size.height) } }
                    else if tag == "r" || tag.hasPrefix("r") && known.styles[String(tag.dropFirst())] != nil { s = known.styles[String(tag.dropFirst())] ?? base }
                    else if tag.count > 1, let n = Int(tag.dropFirst()) { switch tag.first { case "b": s.bold = n != 0; case "i": s.italic = n != 0; case "u": s.underline = n != 0; case "p": drawing = n != 0; default: break } }
                }
                i = t.index(after: e); continue
            }
            if t[i] == "\\", let n = t.index(i, offsetBy: 1, limitedBy: t.endIndex), n < t.endIndex, "Nnh".contains(t[n]) { cur += t[n] == "h" ? "\u{a0}" : "\n"; i = t.index(after: n); continue }
            if !drawing { cur.append(t[i]) }; i = t.index(after: i)
        }
        flush(); return c.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : c
    }

    /// Reads a whole subtitle track. They're small, so this happens once, when the track is chosen.
    static func load(_ reader: VaultReader, _ n: Int, stop: () -> Bool) throws -> [Caption] {
        let d = try TrackDecoder(reader, .subtitle, n), known = styles(d.styles); var out: [Caption] = [], open: [Int] = []
        while !stop() {
            let more = try d.caption { c in
                // Pictures stay up until the next one replaces or clears them.
                for i in open where c.start > out[i].start { out[i].end = min(out[i].end, c.start) }
                open.removeAll { out[$0].end <= c.start }; let end = c.end < 0 ? .infinity : c.end
                if let t = c.text { if let x = parse(String(cString: t), start: c.start, end: end, known) { if c.end < 0 { open.append(out.count) }; out.append(x) } }
                else if let p = c.bgra, c.w > 0 {
                    var x = Caption(start: c.start, end: end); x.w = Int(c.w); x.h = Int(c.h); x.pixels = try? (Data(bytes: p, count: x.w * x.h * 4) as NSData).compressed(using: .lzfse) as Data
                    let cw = Double(max(c.canvas_w, c.x + c.w, 1)), ch = Double(max(c.canvas_h, c.y + c.h, 1)); x.frame = CGRect(x: Double(c.x) / cw, y: Double(c.y) / ch, width: Double(c.w) / cw, height: Double(c.h) / ch); open.append(out.count); out.append(x)
                }
            }
            if !more { break }
        }
        return out.sorted { $0.start < $1.start }
    }
}
