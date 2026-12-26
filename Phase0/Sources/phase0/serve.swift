import Foundation
import Network
import CMedia
import VaultFile
import Link
import CryptoKit

/// Host-side HLS made on request, in memory: the original video plus lower qualities, with audio converted to FLAC.
final class Streamer: @unchecked Sendable {
    let r: VaultReader; var cuts: [Double] = []; let rate = 48000, aseg = 4096 * 24   // about 2 s of audio
    /// Name, height (0 = untouched), bitrate, SDR. A playlist with only HDR versions is refused on a non-HDR display.
    static let tiers: [(String, Int, Int64, Bool)] = [("orig", 0, 66_000_000, false), ("1080", 1080, 8_000_000, false), ("720", 720, 4_000_000, false), ("480", 480, 1_500_000, false),
        ("2160 SDR", 2160, 25_000_000, true), ("1080 SDR", 1080, 8_000_000, true), ("720 SDR", 720, 4_000_000, true), ("480 SDR", 480, 1_500_000, true)]
    init(_ path: String) throws {
        r = try open(path); let i = try item(path); for t in i.keyframes! where cuts.isEmpty || t - cuts.last! >= 1.9 { cuts.append(t) }
        if i.duration! - cuts.last! < 1 { cuts.removeLast() }; cuts.append(i.duration!)
    }
    var audioCount: Int { Int((cuts.last! * Double(rate) / Double(aseg)).rounded(.up)) }
    func video(_ tier: Int, _ i: Int?) throws -> Data { let b = ReadBox(r), t = Streamer.tiers[tier]; return try withExtendedLifetime(b) { try buf("video") { cm_video(io(b), i == nil ? 1 : 0, cuts[i ?? 0], cuts[(i ?? 0) + 1], Int32(t.1), t.2, t.3 ? 1 : 0, $0) } } }
    func audio(_ track: Int, _ i: Int?) throws -> Data { let b = ReadBox(r); return try withExtendedLifetime(b) { try buf("audio") { cm_audio(io(b), Int32(track % 10), track >= 10 ? 1 : 0, i == nil ? 1 : 0, Int64((i ?? 0) * aseg), Int64(((i ?? 0) + 1) * aseg), $0) } } }
    func text(_ p: String) -> String? {
        if p == "master.m3u8" {
            var s = "#EXTM3U\n#EXT-X-VERSION:7\n#EXT-X-INDEPENDENT-SEGMENTS\n"
            for (i, n) in ["TrueHD", "DTS"].enumerated() { s += "#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=\"a\",NAME=\"\(n)\",LANGUAGE=\"en\",DEFAULT=\(i == 0 ? "YES" : "NO"),AUTOSELECT=YES,CHANNELS=\"6\",URI=\"a\(i).m3u8\"\n#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=\"s\",NAME=\"\(n)\",LANGUAGE=\"en\",DEFAULT=\(i == 0 ? "YES" : "NO"),AUTOSELECT=YES,CHANNELS=\"2\",URI=\"a1\(i).m3u8\"\n" }
            let order = Array(Streamer.tiers.enumerated())   // players begin with the first version listed, so start low when away
            for (i, t) in ProcessInfo.processInfo.environment["VAULT_AWAY"] != nil ? order.reversed() : order { let (w, h, l) = [(3840, 2160, 153), (1920, 1080, 120), (1280, 720, 93), (854, 480, 90)][i % 4]
                s += "#EXT-X-STREAM-INF:BANDWIDTH=\(Int(Double(t.2) * 1.4) + (t.1 == 480 || t.1 == 720 ? 170_000 : 1_800_000)),AVERAGE-BANDWIDTH=\(t.2 + (t.1 == 480 || t.1 == 720 ? 165_000 : 1_500_000)),CODECS=\"hvc1.2.4.L\(l).B0,\(t.1 == 480 || t.1 == 720 ? "mp4a.40.2" : "fLaC")\",RESOLUTION=\(w)x\(h),FRAME-RATE=23.976,VIDEO-RANGE=\(t.3 ? "SDR" : "PQ"),AUDIO=\"\(t.1 == 480 || t.1 == 720 ? "s" : "a")\"\nv\(i).m3u8\n" }
            return s
        }
        guard p.hasSuffix(".m3u8"), let n = Int(p.dropFirst().dropLast(5)) else { return nil }
        let v = p.hasPrefix("v"); let d = v ? zip(cuts, cuts.dropFirst()).map { $1 - $0 } : (0..<audioCount).map { min(Double(aseg), cuts.last! * Double(rate) - Double($0 * aseg)) / Double(rate) }
        return "#EXTM3U\n#EXT-X-VERSION:7\n#EXT-X-TARGETDURATION:\(Int(d.max()!.rounded(.up)))\n#EXT-X-PLAYLIST-TYPE:VOD\n#EXT-X-MAP:URI=\"\(p.first!)\(n)/init.mp4\"\n" + d.enumerated().map { String(format: "#EXTINF:%.5f,\n%@%d/%d.m4s\n", $1, String(p.first!), n, $0) }.joined() + "#EXT-X-ENDLIST\n"
    }
    func get(_ p: String) -> Data? {
        if let t = text(p) { return Data(t.utf8) }
        let c = p.split(separator: "/"); guard c.count == 2, let n = Int(c[0].dropFirst()) else { return nil }
        let i = Int(c[1].split(separator: ".")[0]); do { return try c[0].first == "v" ? video(n, i) : audio(n, i) } catch { print("ERR \(p) \(error)"); return nil }
    }
}
func serve(_ path: String, port: UInt16, kbps: Int, secret: Data?) throws -> Never {
    let desk = UnlockDesk(), token = secret.map(pathToken)
    let s = try Streamer(path); let q = DispatchQueue(label: "http", attributes: .concurrent), pace = DispatchQueue(label: "pace")
    let l: NWListener
    if let secret { l = try NWListener(using: pairedTLS(secret), on: .init(rawValue: port)!) }   // reachable on the network, paired devices only
    else { let params = NWParameters.tcp; params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .init(rawValue: port)!); l = try NWListener(using: params) }
    @Sendable func loop(_ c: NWConnection, _ acc: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { d, _, end, e in
            guard let d, e == nil else { c.cancel(); return }; let a = acc + d
            guard let h = a.range(of: Data("\r\n\r\n".utf8)) else { return loop(c, a) }
            if ProcessInfo.processInfo.environment["VAULT_TRACE"] != nil { print("REQ " + String(decoding: a, as: UTF8.self).replacingOccurrences(of: "\r\n", with: " | ") + " extra \(a.count - h.upperBound)") }
            let p = String(decoding: a[..<h.lowerBound], as: UTF8.self).split(separator: " ")[1].dropFirst(), t = Date(); var path = String(p), ok = true
            if let token { ok = path.hasPrefix(token + "/"); path = String(path.dropFirst(token.count + 1)) }
            let body = !ok ? nil : path.hasPrefix("unlock/") ? desk.handle(path) : s.get(path)
            if p.hasSuffix(".m4s") { print(String(format: "%@ %.1fMB made in %.2fs", path, Double(body?.count ?? 0) / 1e6, -t.timeIntervalSinceNow)) }
            let ty = p.hasSuffix("m3u8") ? "application/vnd.apple.mpegurl" : "video/mp4"
            let out = Data("HTTP/1.1 \(body == nil ? "404 Not Found" : "200 OK")\r\nContent-Type: \(ty)\r\nContent-Length: \(body?.count ?? 0)\r\n\r\n".utf8) + (body ?? Data())
            if kbps == 0 { c.send(content: out, completion: .contentProcessed { _ in loop(c, Data()) }); return }
            // simulated slow link shared by all connections
            func step(_ o: Int) { if o >= out.count { return loop(c, Data()) }; pace.async { let n = min(16384, out.count - o); usleep(UInt32(n * 8 * 1000 / kbps)); c.send(content: out.subdata(in: o..<(o + n)), completion: .contentProcessed { e in e == nil ? step(o + n) : c.cancel() }) } }
            step(0)
        }
    }
    l.newConnectionHandler = { $0.start(queue: q); loop($0, Data()) }; l.start(queue: q); print("ready \(s.cuts.count - 1) segments"); dispatchMain()
}
func segbench(_ path: String) throws {
    let s = try Streamer(path)
    for (t, x) in Streamer.tiers.enumerated() { let t0 = Date(); var b = 0; for i in 5..<11 { b += try s.video(t, i).count }; let m = s.cuts[11] - s.cuts[5], e = -t0.timeIntervalSinceNow
        print(String(format: "video %@: %.1fx real time, %.1f Mbps", x.0, m / e, Double(b) * 8 / m / 1e6)) }
    for a in [0, 1, 10] { let t0 = Date(); var b = 0; for i in 5..<11 { b += try s.audio(a, i).count }; let m = Double(6 * s.aseg) / 48000; print(String(format: "audio %d: %.0fx real time, %.1f Mbps", a, m / -t0.timeIntervalSinceNow, Double(b) * 8 / m / 1e6)) }
}

/// Apple TV unlock. The TV asks, a paired iPhone signs after Face ID, and only then does the TV get a session key,
/// sealed to the one-time key it sent. Requests expire and work once.
final class UnlockDesk: @unchecked Sendable {
    struct Req { var tv, key: String; var at = Date(); var sealed: Data? }
    let lock = NSLock(); var reqs: [String: Req] = [:]; var phone: P256.Signing.PublicKey?
    func handle(_ p: String) -> Data? { lock.withLock {
        let c = p.split(separator: "/").map(String.init)
        func dec(_ s: String) -> Data? { Data(base64Encoded: s.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")) }
        reqs = reqs.filter { -$0.value.at.timeIntervalSinceNow < 60 }
        switch c[1] {
        case "enroll": guard phone == nil, let k = dec(c[2]), let pk = try? P256.Signing.PublicKey(x963Representation: k) else { return nil }; phone = pk; print("iPhone enrolled"); return Data("ok".utf8)
        case "request": let id = UUID().uuidString; reqs[id] = Req(tv: c[2], key: c[3]); print("unlock requested by \(c[2])"); return Data(id.utf8)
        case "pending": return Data(reqs.filter { $0.value.sealed == nil }.map { "\($0.key) \($0.value.tv) \($0.value.key)" }.joined(separator: "\n").utf8)
        case "approve":
            guard var r = reqs[c[2]], r.sealed == nil, let sig = dec(c[3]).flatMap({ try? P256.Signing.ECDSASignature(derRepresentation: $0) }), let phone,
                  phone.isValidSignature(sig, for: approvalMessage(tv: r.tv, request: c[2], tvKey: r.key)), let kd = dec(r.key), let tvk = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: kd) else { print("approval REJECTED"); return nil }
            var h = try! HPKE.Sender(recipientKey: tvk, ciphersuite: .Curve25519_SHA256_ChachaPoly, info: Data(c[2].utf8))
            r.sealed = h.encapsulatedKey + (try! h.seal(SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) })); reqs[c[2]] = r; print("approved \(r.tv)"); return Data("ok".utf8)
        case "result": guard let s = reqs[c[2]]?.sealed else { return nil }; reqs[c[2]] = nil; return s
        default: return nil }
    } }
}
