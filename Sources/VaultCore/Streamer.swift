import CMedia
import Foundation
import Link

/// Turns one stored video into what Apple's player wants: short pieces, made in memory when asked for.
/// The untouched video and sound are offered whenever the player can take them, with converted versions beside them.
final class Streamer: @unchecked Sendable {
    struct Tier { var width: Int, height: Int, bitrate: Int64, peak: Int64, sdr: Bool, codec: String, copy: Bool }
    struct Sound { var codec: String, channels: Int, rate: Int, copy: Bool, end: Double, index: Int, track: Track }
    static let piece: Int64 = 4096 * 24   // samples, about 2 seconds
    let video: Video, tiers: [Tier], sounds: [Sound], cuts: [Double]
    private let reader: VaultReader, companion: VaultReader?, ready: SoundFile?, gate = Gate(), pool = ReaderPool(encodes: true), info: Track
    /// Conversions share the Mac's one video engine, so only a few run at a time.
    private static let busy = DispatchSemaphore(value: 4), q = DispatchQueue(label: "stream", qos: .userInitiated, attributes: .concurrent)
    private let lock = NSLock(); private var kept: [String: Data] = [:], captions: [Int: [Caption]] = [:], early: [String: Task<Data, Error>] = [:], order: [String] = [], begun: Set<String> = [], place = (-1, 0)
    /// Pieces made in advance leave room for the ones being waited for.
    private static let few = DispatchSemaphore(value: 2), ahead = DispatchQueue(label: "stream.ahead", qos: .utility)

    init(_ v: Video, main: URL, companion c: URL?, index: Data, sound: URL? = nil) throws {
        ready = sound.flatMap { u in v.sound.flatMap { try? SoundFile(u, $0) } }
        video = v; reader = try VaultReader(url: main, file: v.main, ahead: 6); companion = try c.flatMap { u in try v.companion.map { try VaultReader(url: u, file: $0, ahead: 2) } }
        guard let t = v.tracks.first(where: { $0.kind == .video }) else { throw VaultError.media("There's no picture in this video.") }; info = t
        var name = [CChar](repeating: 0, count: 64), level: Int32 = 0, n: Int32 = 0, tracks = [cm_out_track](repeating: cm_out_track(), count: 32)
        let box = ReadBox(reader, gate: gate, pool: pool), r = cm_out_info(box.io, &name, &level, &tracks, 32, &n); withExtendedLifetime(box) {}
        if r < 0 { throw VaultError.media("This video can't be streamed: \(String(cString: cm_err(r)))") }
        let d = try TrackDecoder(reader, .video), codec = String(cString: name), hdr = t.hdr > 0

        // Pieces begin at keyframes, so untouched and converted versions line up. With keyframes too far apart, everything is converted.
        let keys = index.withUnsafeBytes { Array($0.bindMemory(to: Double.self)) }; var at = [0.0]
        for k in keys where k - at.last! >= 1.9 { at.append(k) }
        if at.count > 1, v.duration - at.last! < 1 { at.removeLast() }; at.append(v.duration)
        let direct = !codec.isEmpty && d.rotation == 0 && level <= 156 && t.bitDepth <= 10 && !(codec.hasPrefix("avc1") && t.bitDepth > 8) && zip(at, at.dropFirst()).allSatisfy { $1 - $0 <= 15 }
        if !direct, zip(at, at.dropFirst()).contains(where: { $1 - $0 > 6 }) { at = Array(stride(from: 0, to: max(v.duration - 1, 0.1), by: 4)) + [v.duration] }
        cuts = at

        var out: [Tier] = []; let tall = d.rotation % 180 == 0 ? t.height : t.width, a = d.aspect
        func size(_ h: Int) -> (Int, Int) { (max(64, Int((Double(h) * a / 2).rounded()) * 2), h & ~1) }
        func hevc(_ w: Int, _ h: Int, ten: Bool) -> String { let px = Double(w * h) * max(t.fps, 24); return "hvc1.\(ten ? "2.4" : "1.6").L\(px > 270e6 ? 156 : px > 133e6 ? 153 : px > 67e6 ? 123 : px > 28e6 ? 120 : 93).B0" }
        if direct { let b = Int64(Double(v.main.length) * 8 / max(v.duration, 1)); out.append(Tier(width: size(tall).0, height: tall, bitrate: b, peak: b * 3 / 2, sdr: !hdr, codec: codec, copy: true)) }
        let steps = [(2160, Int64(25_000_000)), (1080, 8_000_000), (720, 4_000_000), (480, 1_500_000), (360, 600_000)]
        for sdr in hdr ? [false, true] : [true] {
            let top = steps.dropLast().last { $0.0 >= tall }?.1 ?? 25_000_000
            var list = steps.filter { $0.0 < tall * 9 / 10 }; if !direct || sdr != !hdr || list.isEmpty || out[0].bitrate > top * 3 / 2 { list.insert((min(tall, 2160), top), at: 0) }
            for (h, b) in list where !(h > 2160) { let s = size(h); if out.contains(where: { !$0.copy && $0.sdr == sdr && $0.height == s.1 }) { continue }; let r = t.fps > 40 ? b * 3 / 2 : b; out.append(Tier(width: s.0, height: s.1, bitrate: r, peak: r * 3 / 2, sdr: sdr, codec: hevc(s.0, s.1, ten: hdr), copy: false)) }
        }
        tiers = out
        sounds = zip(v.tracks.filter { $0.kind == .audio }, tracks.prefix(Int(n))).enumerated().map { i, p in
            let (t, o) = p; let c = withUnsafeBytes(of: o.codec) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }, copy = !c.isEmpty && o.start < 0.5 && (o.rate == 44_100 || o.rate == 48_000)
            let ch = copy ? Int(o.channels) : o.channels > 2 ? 6 : max(1, Int(o.channels))
            return Sound(codec: copy ? c : "fLaC", channels: ch, rate: copy || o.rate == 44_100 ? Int(o.rate) : 48_000, copy: copy, end: copy ? min(o.end, v.duration) : v.duration, index: i, track: t)
        }
    }
    func stop() { gate.cancel(); lock.withLock { early = [:]; order = []; begun = [] } }

    // MARK: Playlists

    private func isSmall(_ t: Tier) -> Bool { t.height <= 720 && !t.copy }
    private func sound(_ t: Tier) -> Int64 { sounds.isEmpty ? 0 : isSmall(t) ? 170_000 : sounds.contains { !$0.copy } ? 1_800_000 : 800_000 }
    /// `speed` is what the device just measured, so playback starts with a version that fits. `limit` is the tallest picture Automatic may use.
    func master(_ q: Quality, speed: Int64? = nil, limit: Int = 0) -> String {
        let top = tiers.map(\.height).max() ?? 0
        let picked = Array(tiers.enumerated()).filter { _, t in switch q { case .automatic: true; case .original: t.copy || (t.height == top && (!tiers[0].copy || t.sdr != tiers[0].sdr)); default: false } }
        var use = picked; if use.isEmpty { let h = Int(q.rawValue) ?? top; let best = tiers.filter { !$0.copy && $0.height <= h }.map(\.height).max() ?? tiers.filter { !$0.copy }.map(\.height).min() ?? top; use = Array(tiers.enumerated()).filter { !$1.copy && $1.height == best }; if use.isEmpty { use = [(0, tiers[0])] } }
        if q == .automatic {
            if limit > 0 { let low = tiers.map(\.height).min() ?? 0; use = use.filter { $1.height <= max(limit, low) } }
            // The player starts with the first one it can show and moves up or down from there.
            if let speed { let fits = use.filter { ($1.bitrate + sound($1)) * 4 / 3 <= speed }; let rest = use.filter { x in !fits.contains { $0.offset == x.offset } }; use = fits + rest.sorted { $0.element.bitrate < $1.element.bitrate } }
        }
        var s = "#EXTM3U\n#EXT-X-VERSION:7\n#EXT-X-INDEPENDENT-SEGMENTS\n"; let first = sounds.firstIndex { $0.track.isDefault } ?? 0
        for small in [false, true] where use.contains(where: { isSmall($1) == small }) {
            for (i, x) in sounds.enumerated() {
                let l = x.track.language
                s += "#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=\"\(small ? "s" : "a")\",NAME=\"\(i + 1). \(clean(Streamer.name(x.track, i)))\"\(l.isEmpty || l == "und" ? "" : ",LANGUAGE=\"\(clean(l))\""),DEFAULT=\(i == first ? "YES" : "NO"),AUTOSELECT=YES,CHANNELS=\"\(small ? 2 : x.channels)\",URI=\"\(small ? "s" : "a")\(i).m3u8\"\n"
            }
        }
        for (i, t) in use {
            let small = isSmall(t), ac = sounds.isEmpty ? [] : small ? ["mp4a.40.2"] : Array(Set(sounds.map(\.codec))).sorted(), sound = sound(t)
            s += "#EXT-X-STREAM-INF:BANDWIDTH=\(t.peak + sound),AVERAGE-BANDWIDTH=\(t.bitrate + sound),CODECS=\"\(([t.codec] + ac).joined(separator: ","))\",RESOLUTION=\(t.width)x\(t.height)\(info.fps > 0 ? String(format: ",FRAME-RATE=%.3f", info.fps) : ""),VIDEO-RANGE=\(t.sdr ? "SDR" : info.hdr == 2 ? "HLG" : "PQ")\(sounds.isEmpty ? "" : ",AUDIO=\"\(small ? "s" : "a")\"")\nv\(i).m3u8\n"
        }
        return s
    }
    private func clean(_ s: String) -> String { String(s.unicodeScalars.filter { $0 != "\"" && !CharacterSet.controlCharacters.contains($0) }) }
    static func name(_ t: Track, _ i: Int) -> String {
        let l = t.language.isEmpty || t.language == "und" ? nil : Locale(identifier: "en_US").localizedString(forLanguageCode: t.language), c = t.kind == .audio ? "\(t.codec.uppercased()) \([1: "mono", 2: "stereo", 6: "5.1", 8: "7.1"][t.channels] ?? "\(t.channels) ch")" : nil
        let p = [l, t.title.isEmpty ? nil : t.title, c].compactMap { $0 }; return p.isEmpty ? "Track \(i + 1)" : p.joined(separator: ", ")
    }
    func pieces(_ kind: Character, _ n: Int) -> [Double]? {
        if kind == "v" { return tiers.indices.contains(n) ? zip(cuts, cuts.dropFirst()).map { $1 - $0 } : nil }
        guard sounds.indices.contains(n) else { return nil }; let x = sounds[n], step = Double(Self.piece) / Double(x.rate), end = kind == "a" ? x.end : video.duration
        return (0..<max(1, Int((end / step - 0.02).rounded(.up)))).map { min(step, max(0.05, end - Double($0) * step)) }
    }
    private func list(_ kind: Character, _ n: Int) -> String? {
        guard let d = pieces(kind, n) else { return nil }
        return "#EXTM3U\n#EXT-X-VERSION:7\n#EXT-X-TARGETDURATION:\(Int(d.max()!.rounded(.up)))\n#EXT-X-PLAYLIST-TYPE:VOD\n#EXT-X-MAP:URI=\"\(kind)\(n)/init.mp4\"\n" + d.enumerated().map { String(format: "#EXTINF:%.5f,\n%@%d/%d.m4s\n", $1, String(kind), n, $0) }.joined() + "#EXT-X-ENDLIST\n"
    }

    // MARK: Pieces

    func piece(_ kind: Character, _ n: Int, _ i: Int?) throws -> Data {
        if kind == "a", let ready, sounds.indices.contains(n), !sounds[n].copy, let d = try? ready.piece(sounds[n], i, of: pieces(kind, n)?.count ?? 0) { return d }
        return try live(kind, n, i)
    }
    func live(_ kind: Character, _ n: Int, _ i: Int?) throws -> Data {
        guard let d = pieces(kind, n), i.map({ d.indices.contains($0) }) ?? true else { throw VaultError.media("No such piece") }
        try gate.pass(); let first = i == nil ? 1 : 0 as Int32, box = ReadBox(reader, gate: gate, pool: pool); var b = cm_buf(), r: Int32
        if kind == "v" {
            let t = tiers[n], a = cuts[i ?? 0], e = cuts[(i ?? 0) + 1]
            r = t.copy ? cm_out_copy(box.io, Int32(CM_VIDEO), 0, first, a, i == cuts.count - 2 ? e + 60 : e, &b) : cm_out_video(box.io, first, a, i == cuts.count - 2 ? e + 60 : e, Int32(t.width), Int32(t.height), t.bitrate, info.fps, t.codec.hasPrefix("hvc1.2") ? 1 : 0, t.sdr ? 1 : 0, &b)
        } else {
            let x = sounds[n], from = Int64(i ?? 0) * Self.piece, rate = Double(x.rate)
            if kind == "a", x.copy { r = cm_out_copy(box.io, Int32(CM_AUDIO), Int32(x.index), first, Double(from) / rate, i == d.count - 1 ? 1e7 : Double(from + Self.piece) / rate, &b) }
            else { r = cm_out_audio(box.io, Int32(x.index), kind == "s" ? 1 : 0, kind == "s" ? 2 : Int32(x.channels), Int32(x.rate), first, from, min(from + Self.piece, from + max(1024, Int64(video.duration * rate) - from)), &b) }
        }
        defer { cm_buf_free(&b); withExtendedLifetime(box) {} }
        if r < 0 { throw gate.error ?? VaultError.media(String(cString: cm_err(r))) }
        return Data(bytes: b.data, count: Int(b.size))
    }
    /// Answers the player: a playlist, a header or a piece.
    func get(_ p: String, _ q: Quality, speed: Int64? = nil, limit: Int = 0) async throws -> (String, Data)? {
        if p == "master.m3u8" { return ("application/vnd.apple.mpegurl", Data(master(q, speed: speed, limit: limit).utf8)) }
        guard let k = p.first, "vas".contains(k) else { return nil }; let c = p.dropFirst().split(separator: "/")
        if c.count == 1, c[0].hasSuffix(".m3u8"), let n = Int(c[0].dropLast(5)) { return list(k, n).map { ("application/vnd.apple.mpegurl", Data($0.utf8)) } }
        guard c.count == 2, let n = Int(c[0]) else { return nil }; let i: Int?
        if c[1] == "init.mp4" { i = nil } else { guard c[1].hasSuffix(".m4s"), let x = Int(c[1].dropLast(4)) else { return nil }; i = x }
        if i == nil, let d = lock.withLock({ kept[p] }) { return ("video/mp4", d) }
        // The player takes the wait for a conversion for a slow connection, so the next pieces are made before it asks.
        guard let i, converts(k, n) else { let d = try await make(k, n, i); if i == nil { lock.withLock { kept[p] = d } }; return ("video/mp4", d) }
        if k == "v" { lock.withLock { place = (n, i) } }
        let now = soon(k, n, i, spare: false); let last = pieces(k, n)?.count ?? 0; for x in i + 1..<max(i + 1, min(i + 4, last)) { _ = soon(k, n, x, spare: true) }
        do { return ("video/mp4", try await now.value) } catch { lock.withLock { early[p] = nil }; try gate.pass(); return ("video/mp4", try await make(k, n, i)) }
    }
    private func converts(_ k: Character, _ n: Int) -> Bool { switch k { case "v": tiers.indices.contains(n) && !tiers[n].copy; case "s": true; default: ready == nil && sounds.indices.contains(n) && !sounds[n].copy } }
    private func make(_ k: Character, _ n: Int, _ i: Int?, spare: Bool = false) async throws -> Data {
        // Sound takes a moment, so it never waits behind a picture.
        let heavy = k == "v", p = "\(k)\(n)/\(i ?? -1).m4s"
        return try await withCheckedThrowingContinuation { w in (spare && heavy ? Self.ahead : Self.q).async {
            if heavy { if spare { Self.few.wait() }; Self.busy.wait() }; defer { if heavy { Self.busy.signal(); if spare { Self.few.signal() } } }
            w.resume(with: Result {
                // Made by now, or no longer wanted after a jump or a change of quality.
                if spare, heavy, let i, !self.lock.withLock({ self.place.0 == n && i > self.place.1 && i <= self.place.1 + 4 && self.begun.insert(p).inserted }) { throw CancellationError() }
                return try self.piece(k, n, i)
            })
        } }
    }
    private func soon(_ k: Character, _ n: Int, _ i: Int, spare: Bool) -> Task<Data, Error> {
        let p = "\(k)\(n)/\(i).m4s"
        return lock.withLock {
            // One that's still waiting its turn is too late for the piece the player wants now.
            if let t = early[p], spare || k != "v" || begun.contains(p) { return t }
            if !spare { begun.insert(p) }
            let t = Task { do { return try await self.make(k, n, i, spare: spare) } catch { if spare { self.lock.withLock { if !self.begun.contains(p) { self.early[p] = nil } } }; throw error } }
            if early.updateValue(t, forKey: p) == nil { order.append(p) }
            // Enough to go back a little; sound is small and doesn't push pictures out.
            let same = order.filter { $0.first == k }; if same.count > 14 { let o = same[0]; order.removeAll { $0 == o }; early[o] = nil; begun.remove(o) }
            return t
        }
    }
    func subtitles(_ n: Int) async throws -> [Caption] {
        if let c = lock.withLock({ captions[n] }) { return c }
        guard let companion, n >= 0, n < video.tracks.count(where: { $0.kind == .subtitle && $0.stored }) else { return [] }
        let c = try await Task.detached { try Caption.load(companion, n, stop: { (try? self.gate.pass()) == nil }) }.value; lock.withLock { captions[n] = c }; return c
    }
}
