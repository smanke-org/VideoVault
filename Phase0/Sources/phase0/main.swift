import Foundation
import CryptoKit
import AVFoundation
import CMedia
import VaultFile
import Link
setvbuf(stdout, nil, _IOLBF, 0)
cm_quiet()
let args = CommandLine.arguments
struct Item: Codable { var id: UUID, key: Data, length: Int, keyframes: [Double]? = nil, duration: Double? = nil }   // test-only sidecar; the real app keeps this in the encrypted catalog

final class WriteBox { let w: VaultWriter; init(_ w: VaultWriter) { self.w = w } }
final class ReadBox { let r: VaultReader; var pos = 0; init(_ r: VaultReader) { self.r = r } }
func io(_ b: ReadBox) -> cm_io {
    cm_io(ctx: Unmanaged.passUnretained(b).toOpaque(), read: { c, p, n in
        let b = Unmanaged<ReadBox>.fromOpaque(c!).takeUnretainedValue()
        let d: Data; do { d = try b.r.read(at: b.pos, max: Int(n)) } catch { print("read failed at \(b.pos): \(error) errno \(errno)"); return -1 }
        d.copyBytes(to: p!, count: d.count); b.pos += d.count; return Int32(d.count)
    }, write: nil, seek: { c, o, w in
        let b = Unmanaged<ReadBox>.fromOpaque(c!).takeUnretainedValue()
        switch w { case 0x10000: return Int64(b.r.length)
        case SEEK_SET: b.pos = Int(o); case SEEK_CUR: b.pos += Int(o); case SEEK_END: b.pos = b.r.length + Int(o); default: return -1 }
        return Int64(b.pos)
    })
}
func item(_ path: String) throws -> Item { try JSONDecoder().decode(Item.self, from: Data(contentsOf: URL(fileURLWithPath: path + ".item"))) }
func open(_ path: String, noCache: Bool = false) throws -> VaultReader {
    let i = try item(path)
    return try VaultReader(url: URL(fileURLWithPath: path), key: SymmetricKey(data: i.key), id: i.id, length: i.length, noCache: noCache)
}
func buf(_ what: String, _ f: (UnsafeMutablePointer<cm_buf>) -> Int32) throws -> Data {
    var b = cm_buf(); let r = f(&b)
    if r < 0 { throw NSError(domain: "\(what): \(String(cString: cm_err(r)))", code: Int(r)) }
    defer { cm_free(&b) }; return Data(bytes: b.data, count: Int(b.size))
}
func cpu() -> Double { var u = rusage(); getrusage(RUSAGE_SELF, &u); return Double(u.ru_utime.tv_sec + u.ru_stime.tv_sec) + Double(u.ru_utime.tv_usec + u.ru_stime.tv_usec) / 1e6 }

func importFile(_ src: String, _ dst: String) throws {
    let key = SymmetricKey(size: .bits256), id = UUID()
    let box = WriteBox(try VaultWriter(url: URL(fileURLWithPath: dst), key: key, id: id)); let t = Date()
    let out = cm_io(ctx: Unmanaged.passUnretained(box).toOpaque(), read: nil, write: { c, p, n in
        do { try Unmanaged<WriteBox>.fromOpaque(c!).takeUnretainedValue().w.write(UnsafeRawBufferPointer(start: p, count: Int(n))); return n }
        catch { print("write failed: \(error)"); return -1 }
    }, seek: { c, o, w in
        let b = Unmanaged<WriteBox>.fromOpaque(c!).takeUnretainedValue().w
        if w == 0x10000 { return Int64(b.length) }; guard w == SEEK_SET else { return -1 }; b.seek(Int(o)); return o
    })
    var keys = [Double](repeating: 0, count: 2_000_000), n: Int32 = 0, dur = 0.0
    let r = cm_import(src, out, &keys, 2_000_000, &n, &dur); guard r >= 0 else { throw NSError(domain: String(cString: cm_err(r)), code: Int(r)) }
    try box.w.finish(); let s = -t.timeIntervalSinceNow
    try JSONEncoder().encode(Item(id: id, key: key.withUnsafeBytes { Data($0) }, length: box.w.length, keyframes: Array(keys[0..<Int(n)]), duration: dur)).write(to: URL(fileURLWithPath: dst + ".item"))
    print(String(format: "import %.0f MB in %.1fs = %.0f MB/s", Double(box.w.length) / 1e6, s, Double(box.w.length) / 1e6 / s))
}

/// Feeds AVPlayer from the encrypted file; decrypted bytes exist only in memory.
final class Loader: NSObject, AVAssetResourceLoaderDelegate {
    let r: VaultReader; let q = DispatchQueue(label: "io", attributes: .concurrent)
    init(_ r: VaultReader) { self.r = r }
    func resourceLoader(_ l: AVAssetResourceLoader, shouldWaitForLoadingOfRequestedResource q0: AVAssetResourceLoadingRequest) -> Bool {
        if let i = q0.contentInformationRequest { i.contentType = "public.mpeg-4"; i.contentLength = Int64(r.length); i.isByteRangeAccessSupported = true }
        guard let d = q0.dataRequest else { q0.finishLoading(); return true }
        q.async { [r] in
            var o = Int(d.requestedOffset); let e = d.requestsAllDataToEndOfResource ? r.length : o + d.requestedLength
            do { while o < e && !q0.isCancelled { let c = try r.read(at: o, max: e - o); if c.isEmpty { break }; d.respond(with: c); o += c.count }
                if !q0.isCancelled { q0.finishLoading() } } catch { q0.finishLoading(with: error) }
        }
        return true
    }
}

func pct(_ a: [Double], _ p: Double) -> Double { let s = a.sorted(); return s.isEmpty ? .nan : s[min(s.count - 1, Int(Double(s.count) * p))] }
/// Plays with real decoding, seeks at random, and reports what a viewer would notice.
@MainActor func playTest(_ asset: AVURLAsset, label: String, playFor: Double = 12, seeks: Int = 12) async {
    let item = AVPlayerItem(asset: asset)
    let out = AVPlayerItemVideoOutput(pixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange]); item.add(out)
    let p = AVPlayer(playerItem: item); p.isMuted = true
    func frame(_ timeout: Double = 15) async -> Bool { let t = Date(); while -t.timeIntervalSinceNow < timeout {
        if item.status == .failed { return false }
        let h = out.itemTime(forHostTime: CACurrentMediaTime()); if out.hasNewPixelBuffer(forItemTime: h), out.copyPixelBuffer(forItemTime: h, itemTimeForDisplay: nil) != nil { return true }
        try? await Task.sleep(nanoseconds: 2_000_000) }; return false }
    var stalls = 0; let n = NotificationCenter.default.addObserver(forName: AVPlayerItem.playbackStalledNotification, object: item, queue: .main) { _ in stalls += 1 }
    let t0 = Date(), c0 = cpu(); p.play()
    guard await frame() else { print("\(label): FAILED \(String(describing: item.error))"); return }
    let start = -t0.timeIntervalSinceNow; var frames = 0; let t1 = Date(), m1 = p.currentTime().seconds
    while -t1.timeIntervalSinceNow < playFor { let h = out.itemTime(forHostTime: CACurrentMediaTime()); if out.hasNewPixelBuffer(forItemTime: h), out.copyPixelBuffer(forItemTime: h, itemTimeForDisplay: nil) != nil { frames += 1 }; try? await Task.sleep(nanoseconds: 4_000_000) }
    let wall = -t1.timeIntervalSinceNow, media = p.currentTime().seconds - m1, load = (cpu() - c0) / (wall + start)
    var lat: [Double] = []; let dur = 110.0; var g = SystemRandomNumberGenerator()
    for _ in 0..<seeks { let to = Double.random(in: 1..<dur, using: &g), t = Date()
        await p.seek(to: CMTime(seconds: to, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero); if await frame() { lat.append(-t.timeIntervalSinceNow) } }
    print(String(format: "%@: start %.2fs, %.1f fps, played %.1fs in %.1fs, stalls %d, seek median %.2fs max %.2fs (%d/%d ok), CPU %.0f%% of one core", label, start, Double(frames) / wall, media, wall, stalls, pct(lat, 0.5), lat.max() ?? .nan, lat.count, seeks, load * 100))
    if let e = item.accessLog()?.events { for x in e { print("   log: bitrate \(Int(x.indicatedBitrate)) stalls \(x.numberOfStalls) uri \(x.uri?.suffix(24) ?? "")") } }
    if let e = item.errorLog()?.events { for x in e.prefix(5) { print("   err: \(x.errorStatusCode) \(x.errorComment ?? "")") } }
    p.replaceCurrentItem(with: nil); NotificationCenter.default.removeObserver(n)
}

switch args.dropFirst().first {
case "import": try importFile(args[2], args[3])
case "sparse":   // HEAD BODY OFFSET DST TEMPLATE: write only the chunks that hold data, leaving a hole
    let head = try Data(contentsOf: URL(fileURLWithPath: args[2])), body = try Data(contentsOf: URL(fileURLWithPath: args[3])), at = Int(args[4])!, key = SymmetricKey(size: .bits256), id = UUID(), t = try item(args[6])
    let w = try VaultWriter(url: URL(fileURLWithPath: args[5]), key: key, id: id); try head.withUnsafeBytes { try w.write($0) }
    try w.writeSparse(body, at: at); try JSONEncoder().encode(Item(id: id, key: key.withUnsafeBytes { Data($0) }, length: at + body.count, keyframes: t.keyframes, duration: t.duration)).write(to: URL(fileURLWithPath: args[5] + ".item"))
case "decrypt-speed":
    let r = try open(args[2]); let t = Date(); var n = 0; while n < r.length { n += try r.read(at: n, max: chunkSize).count }
    print(String(format: "read+decrypt %.2f GB/s", Double(n) / 1e9 / -t.timeIntervalSinceNow))
case "dump":   // test only: piped to a hash, to compare with the original
    let r = try open(args[2]); var n = 0; while n < r.length { let d = try r.read(at: n, max: chunkSize); FileHandle.standardOutput.write(d); n += d.count }
case "play":
    let label = args.count > 3 ? args[3] : "encrypted"
    if args[2].hasPrefix("http") || args[2].hasSuffix(".mp4") { await playTest(AVURLAsset(url: args[2].hasPrefix("http") ? URL(string: args[2])! : URL(fileURLWithPath: args[2])), label: label) }
    else { let l = Loader(try open(args[2], noCache: true)); let a = AVURLAsset(url: URL(string: "vault://v/movie.mp4")!); a.resourceLoader.setDelegate(l, queue: DispatchQueue(label: "rl")); await playTest(a, label: label); withExtendedLifetime(l) {} }
case "serve": try serve(args[2], port: UInt16(args[3])!, kbps: args.count > 4 ? Int(args[4])! : 0, secret: ProcessInfo.processInfo.environment["VAULT_SECRET"].flatMap { Data(base64Encoded: $0) })
case "relay-play":   // full path a device uses: AVPlayer -> loopback relay -> paired TLS -> host
    let sec = Data(base64Encoded: ProcessInfo.processInfo.environment["VAULT_SECRET"]!)!; let r = try Relay(host: "127.0.0.1", port: UInt16(args[2])!, secret: sec); let p = await r.start()
    await playTest(AVURLAsset(url: URL(string: "http://127.0.0.1:\(p)/\(pathToken(sec))/master.m3u8")!), label: args.count > 4 ? args[4] : "relay", playFor: args.count > 5 ? Double(args[5])! : 12, seeks: args.count > 3 ? Int(args[3])! : 12); withExtendedLifetime(r) {}
case "segbench": try segbench(args[2])
default: print("import SRC DST | decrypt-speed F | play F|URL | serve F PORT [KBPS] | segbench F")
}
