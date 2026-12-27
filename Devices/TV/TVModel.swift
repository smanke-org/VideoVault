import AVKit
import CoreImage.CIFilterBuiltins
import Network
import SwiftUI

@MainActor final class TVModel: ObservableObject {
    enum Screen: Equatable { case pairing, locked, open }
    @Published var screen = Screen.locked
    @Published var code: TVCode?
    @Published var note: String?
    @Published var isAsking = false
    @Published var library: RemoteLibrary?
    @Published var playing: Playing?
    private(set) var link: HostLink?, token = "", me: LinkIdentity?
    private var work: Task<Void, Never>?, watch: Task<Void, Never>?, relay: Relay?, port: UInt16 = 0, lastUse = Date(), unsent: [UUID: PlayReport] = [:], byID: [UUID: RemoteVideo] = [:]
    let art = ArtStore()

    func start() {
        do { me = try Store.identity() } catch { note = error.localizedDescription; return }
        if let p = Store.paired, let me { link = p.link(me); screen = .locked; ask() } else { pair() }
    }

    // MARK: Pairing

    func pair() {
        guard let me else { return }; work?.cancel(); screen = .pairing; note = nil
        var s = Data(count: 16); _ = s.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 16, $0.baseAddress!) }
        let c = TVCode(name: UIDevice.current.name, id: me.id, secret: s); code = c; Debug.log("CODE " + LinkCode.text(c, "tv"))
        work = Task {
            var p: Paired?
            // Test runs name the address, so this Mac's firewall has nothing to ask about.
            if let h = Debug.env("VV_HOST") { while p == nil, !Task.isCancelled { p = await TVLink.claim(.hostPort(host: "127.0.0.1", port: .init(h)!), c, me: me); try? await Task.sleep(for: .seconds(1)) } } else { p = await TVLink.find(c, me: me) }
            guard let p, !Task.isCancelled else { return }
            Store.paired = p; code = nil; link = p.link(me); screen = .locked; Debug.log("PAIRED"); ask()
        }
    }
    func unpair() { leave(); Store.reset(); me = try? Store.identity(); link = nil; pair() }

    // MARK: Unlocking

    func ask() {
        guard let link else { return }; work?.cancel(); isAsking = true; note = nil
        work = Task {
            defer { isAsking = false }
            while !Task.isCancelled {
                do {
                    let t: UnlockTicket = try await link.call("/unlock/ask"); Debug.log("ASKED"); note = nil; let began = Date()
                    while -began.timeIntervalSinceNow < 170 {
                        try await Task.sleep(for: .seconds(1)); let r: UnlockResult = try await link.call("/unlock/result/\(t.id)")
                        if r.denied { note = "The iPhone said no."; return }; if let k = r.token { return enter(k) }
                    }
                } catch { if Task.isCancelled { return }; note = error.localizedDescription; try? await Task.sleep(for: .seconds(3)) }
            }
        }
    }
    func enter(pin: String) async -> String? {
        guard let link else { return nil }
        do { let r: UnlockResult = try await link.call("/unlock/pin", PINEntry(pin: pin)); if let t = r.token { work?.cancel(); enter(t) }; return nil } catch { return error.localizedDescription }
    }
    private func enter(_ t: String) {
        token = t; screen = .open; note = nil; lastUse = Date(); Debug.log("OPEN")
        if let h = link { Task { if let x: Hello = try? await h.call("/hello") { await h.learn(x.hosts); if var p = Store.paired { p.hosts = await h.hosts; Store.paired = p } } } }
        watch = Task {
            while !Task.isCancelled {
                await refresh(); await sendReports()
                if playing == nil, -lastUse.timeIntervalSinceNow > 1800 { return lock() }
                try? await Task.sleep(for: .seconds(20))
            }
        }
    }
    func used() { lastUse = Date() }
    /// Forgets everything shown and tells the Mac.
    func leave() {
        playing?.close(); playing = nil; watch?.cancel(); watch = nil; work?.cancel(); relay?.stop(); relay = nil; library = nil; byID = [:]; art.clear()
        let t = token, l = link; token = ""; if !t.isEmpty, let l {
            let left = Array(unsent.values); unsent = [:]; let b = UIApplication.shared.beginBackgroundTask()
            Task { for r in left { try? await l.send("/s/\(t)/report", r) }; _ = try? await l.data("/s/\(t)/lock"); UIApplication.shared.endBackgroundTask(b) } }
    }
    func lock() { leave(); if link != nil { screen = .locked; note = nil } }
    func resume() { if screen == .locked, link != nil, !isAsking { ask() } }

    // MARK: The library

    func path(_ s: String) -> String { "/s/\(token)/\(s)" }
    func refresh() async {
        guard let link, !token.isEmpty else { return }
        do { let d = try await link.data(path("library") + (library.map { "/" + $0.version } ?? "")); if !d.isEmpty { let l = try JSONDecoder().decode(RemoteLibrary.self, from: d); byID = Dictionary(uniqueKeysWithValues: l.videos.map { ($0.id, $0) }); library = l; Debug.log("LIBRARY \(l.videos.count) videos, \(l.lists.count) lists") }; note = nil }
        catch LinkError.locked { lock(); note = "The library was locked on the Mac."; } catch { if !Task.isCancelled { note = error.localizedDescription } }
    }
    func videos(_ l: RemoteList) -> [RemoteVideo] { l.videos.compactMap { byID[$0] } }
    func video(_ id: UUID) -> RemoteVideo? { byID[id] }
    func rate(_ v: RemoteVideo, _ n: Int) { guard let link else { return }; Task { do { try await link.send(path("rate"), RateChange(video: v.id, rating: n)); await refresh() } catch { note = error.localizedDescription } } }

    // MARK: Playing

    func play(_ v: RemoteVideo, at: Double?) {
        guard let link, v.available, playing == nil else { return }; used()
        Task {
            do {
                if relay == nil { let r = try Relay(link, prefix: "/s/\(token)/play/"); port = try await r.start(); relay = r }
                playing = Playing(v, at: at ?? v.position ?? 0, model: self)
            } catch { note = error.localizedDescription }
        }
    }
    func url(_ v: RemoteVideo, _ q: Quality) -> URL { URL(string: "http://127.0.0.1:\(port)/s/\(token)/play/\(v.id)/\(q.rawValue)/master.m3u8")! }
    func closePlayer() { playing?.close(); playing = nil; used(); Task { await sendReports(); await refresh() } }
    /// Kept until the Mac has it, so a dropped connection doesn't lose the place.
    func report(_ r: PlayReport) { unsent[r.play] = r; Task { await sendReports() } }
    private func sendReports() async { guard let link, !token.isEmpty else { return }; for (k, r) in unsent { if (try? await link.send(path("report"), r)) != nil, unsent[k]?.seconds == r.seconds { unsent[k] = nil } } }
}

/// Pictures in memory only, dropped when the library locks.
@MainActor final class ArtStore {
    private let cache = NSCache<NSUUID, UIImage>(); private var turn = 0
    init() { cache.totalCostLimit = 200 << 20 }
    func clear() { turn += 1; cache.removeAllObjects() }
    func ready(_ v: RemoteVideo) -> UIImage? { v.poster.flatMap { cache.object(forKey: $0 as NSUUID) } }
    func picture(_ v: RemoteVideo, _ m: TVModel) async -> UIImage? {
        guard let id = v.poster, let l = m.link else { return nil }; if let i = ready(v) { return i }; let t = turn
        guard let d = try? await l.data(m.path("poster/\(v.id)")), let i = await UIImage(data: d)?.byPreparingForDisplay(), t == turn else { return nil }
        cache.setObject(i, forKey: id as NSUUID, cost: Int(i.size.width * i.size.height * i.scale * i.scale) * 4); return i
    }
}
func codeImage(_ s: String) -> UIImage? { let f = CIFilter.qrCodeGenerator(); f.message = Data(s.utf8); f.correctionLevel = "M"; return f.outputImage.flatMap { CIContext().createCGImage($0, from: $0.extent) }.map { UIImage(cgImage: $0) } }
