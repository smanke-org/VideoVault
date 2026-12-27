// Phase 0 test client. HOST, PORT, SECRET and MODE (play, approve, unlock) come from the launch environment.
import SwiftUI
import AVKit
import CryptoKit
#if os(iOS)
import LocalAuthentication
#endif

@MainActor final class Model: ObservableObject {
    @Published var lines: [String] = []; @Published var player: AVPlayer?; @Published var pending: [String] = []
    let env = ProcessInfo.processInfo.environment; var relay: Relay?, base = ""
    func log(_ s: String) { print("VV " + s); fflush(stdout); lines.append(s); if lines.count > 14 { lines.removeFirst() } }
    func b64(_ d: Data) -> String { d.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_") }
    func get(_ p: String) async -> Data? { guard let (d, r) = try? await URLSession.shared.data(from: URL(string: base + p)!), (r as? HTTPURLResponse)?.statusCode == 200 else { return nil }; return d }
    func run() async {
        guard let h = env["HOST"], let s = env["SECRET"].flatMap({ Data(base64Encoded: $0) }) else { return log("Launch this from the phase 0 script") }
        do { let r = try Relay(host: h, port: UInt16(env["PORT"] ?? "8790")!, secret: s); relay = r; base = "http://127.0.0.1:\(await r.start())/\(pathToken(s))/" } catch { return log("relay failed \(error)") }
        switch env["MODE"] { case "approve": await approve(); case "unlock": await unlock(); default: await play() }
    }
    func play() async {
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        log("display gamut \(UIScreen.main.traitCollection.displayGamut.rawValue) EDR \(UIScreen.main.potentialEDRHeadroom)"); log("4K HEVC hardware \(VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC)) HDR \(AVPlayer.eligibleForHDRPlayback)")
        let item = AVPlayerItem(url: URL(string: env["URL"] ?? base + (env["PLAYLIST"] ?? "master.m3u8"))!), p = AVPlayer(playerItem: item), t = Date(); player = p; p.volume = 0.2; p.play()
        while item.status == .unknown || p.timeControlStatus != .playing { if item.status == .failed { return log("FAILED \(String(describing: item.error))") }; if -t.timeIntervalSinceNow > 30 { return log("FAILED no start in 30s") }; try? await Task.sleep(nanoseconds: 10_000_000) }
        log(String(format: "started in %.2fs", -t.timeIntervalSinceNow))
        for n in 0..<8 { try? await Task.sleep(nanoseconds: 3_000_000_000); let e = item.accessLog()?.events.last
            log("t=\(Int(p.currentTime().seconds))s \(Int(item.presentationSize.height))p tier \(Int((e?.indicatedBitrate ?? 0) / 1e6))M net \(Int((e?.observedBitrate ?? 0) / 1e6))M stalls \(e?.numberOfStalls ?? 0) dropped \(e?.numberOfDroppedVideoFrames ?? 0)"); _ = n }
        var l: [Double] = []
        for x in [90.0, 20, 70, 5, 100, 40] { let s = Date(); await p.seek(to: CMTime(seconds: x + 0.37, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
            while !(p.timeControlStatus == .playing && p.currentTime().seconds > x + 0.4) && -s.timeIntervalSinceNow < 15 { try? await Task.sleep(nanoseconds: 10_000_000) }; l.append(-s.timeIntervalSinceNow) }
        log("seeks " + l.map { String(format: "%.2f", $0) }.joined(separator: " ")); for e in item.errorLog()?.events ?? [] { log("err \(e.errorStatusCode) \(e.errorComment ?? "")") }
        p.pause(); log("DONE")
    }
    // MARK: Apple TV side
    func unlock() async {
        let k = Curve25519.KeyAgreement.PrivateKey(), pub = b64(k.publicKey.rawRepresentation), t = Date()
        guard let id = await get("unlock/request/TestTV/\(pub)").map({ String(decoding: $0, as: UTF8.self) }) else { return log("FAILED request") }
        log("Locked. Approve on your iPhone.")
        while -t.timeIntervalSinceNow < 60 { if let d = await get("unlock/result/\(id)") {
            do { var r = try HPKE.Recipient(privateKey: k, ciphersuite: .Curve25519_SHA256_ChachaPoly, info: Data(id.utf8), encapsulatedKey: d.prefix(32)); let key = try r.open(d.dropFirst(32)); return log(String(format: "UNLOCKED, %d-byte session key after %.1fs", key.count, -t.timeIntervalSinceNow)) } catch { return log("FAILED \(error)") } }
            try? await Task.sleep(nanoseconds: 300_000_000) }
        log("FAILED timed out")
    }
    // MARK: iPhone side
    // The simulator has no Face ID-protected keys, so there a plain key sits behind a simulated Face ID check.
    #if targetEnvironment(simulator)
    typealias Key = P256.Signing.PrivateKey
    #else
    typealias Key = SecureEnclave.P256.Signing.PrivateKey
    #endif
    var signer: Key?
    func approve() async {
        #if os(iOS)
        do { let ac = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, [.privateKeyUsage, .biometryCurrentSet], nil)!
            
            #if targetEnvironment(simulator)
            _ = ac; let k = Key(), place = "software (simulator)"
            #else
            let k = try Key(accessControl: ac), place = "Secure Enclave"
            #endif
            signer = k
            guard await get("unlock/enroll/\(b64(k.publicKey.x963Representation))") != nil else { return log("FAILED enroll") }
            log("enrolled, key in \(place)") } catch { return log("FAILED \(error)") }
        if env["FORGE"] != nil { log("forged approval refused: \(await forge())") }
        while true { if let d = await get("unlock/pending") { pending = String(decoding: d, as: UTF8.self).split(separator: "\n").map(String.init) }
            if env["AUTO"] != nil, let f = pending.first { await sign(f); return }; try? await Task.sleep(nanoseconds: 500_000_000) }
        #endif
    }
    func forge() async -> Bool { while true { if let d = await get("unlock/pending"), let f = String(decoding: d, as: UTF8.self).split(separator: "\n").first { let c = f.split(separator: " ").map(String.init)
        let s = try! P256.Signing.PrivateKey().signature(for: approvalMessage(tv: c[1], request: c[0], tvKey: c[2])); return await get("unlock/approve/\(c[0])/\(b64(s.derRepresentation))") == nil }; try? await Task.sleep(nanoseconds: 300_000_000) } }
    func sign(_ line: String) async {
        #if os(iOS)
        let c = line.split(separator: " ").map(String.init); guard let signer else { return }
        do { let ctx = LAContext(); ctx.localizedReason = "Unlock \(c[1])"
            
            #if targetEnvironment(simulator)
            guard try await ctx.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: ctx.localizedReason) else { return }; let k = signer
            #else
            let k = try Key(dataRepresentation: signer.dataRepresentation, authenticationContext: ctx)
            #endif
            let s = try await Task.detached { try k.signature(for: approvalMessage(tv: c[1], request: c[0], tvKey: c[2])) }.value
            log(await get("unlock/approve/\(c[0])/\(b64(s.derRepresentation))") != nil ? "APPROVED \(c[1])" : "FAILED approve") } catch { log("FAILED \(error)") }
        #endif
    }
}
import VideoToolbox
@main struct P0: App { @StateObject var m = Model()
    var body: some Scene { WindowGroup { ZStack(alignment: .topLeading) {
        if let p = m.player { VideoPlayer(player: p).ignoresSafeArea() }
        VStack(alignment: .leading) { ForEach(Array(m.lines.enumerated()), id: \.offset) { Text($1).font(.caption.monospaced()) }
            ForEach(m.pending, id: \.self) { x in Button("Approve \(x.split(separator: " ").dropFirst().first ?? "")") { Task { await m.sign(x) } }.buttonStyle(.borderedProminent) } }.padding().background(.black.opacity(0.6)).foregroundStyle(.white)
    }.task { await m.run() } } } }
