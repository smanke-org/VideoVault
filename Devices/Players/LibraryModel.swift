import AVKit
import Network
import SwiftUI
#if os(macOS)
import Link
#endif

/// The open library on this device, and what's playing from it. Everything is in memory and goes when it locks.
@MainActor class LibraryModel: ObservableObject {
    @Published var note: String?
    @Published var library: RemoteLibrary?
    @Published var playing: Playing?
    var link: HostLink?, me: LinkIdentity?; private(set) var token = ""
    private var watch: Task<Void, Never>?, relay: Relay?, port: UInt16 = 0, lastUse = Date(), unsent: [UUID: PlayReport] = [:], byID: [UUID: RemoteVideo] = [:]
    let art = ArtStore()
    /// What the way to the Mac carried when last measured, in kbps.
    private var speed: Int?, measured = Date.distantPast

    /// Leaves out videos that were played to the end. A choice of this device; searching still finds them.
    @Published var hidesFinished = UserDefaults.standard.bool(forKey: "hideFinished") || Debug.env("VV_HIDE") != nil { didSet { UserDefaults.standard.set(hidesFinished, forKey: "hideFinished") } }
    /// Pictures and titles, hidden until they're asked for. A choice of this device.
    @Published var showsTitles = Debug.env("VV_SHOW") != nil || (!LibraryModel.hidesAgain && UserDefaults.standard.bool(forKey: Veil.shownKey)) { didSet { UserDefaults.standard.set(showsTitles, forKey: Veil.shownKey) } }
    static var hidesAgain: Bool { UserDefaults.standard.object(forKey: Veil.againKey) as? Bool ?? true }
    /// Every list as shown here, without what's hidden. Tags say as much as titles, so theirs go with them.
    var lists: [RemoteList] {
        let l = (library?.lists ?? []).filter { showsTitles || !$0.id.hasPrefix("t-") }; guard hidesFinished else { return l }
        return l.map { var x = $0; x.videos = x.videos.filter { byID[$0]?.finished != true }; return x }
    }

    /// The library as rows for a home screen. A video is only in the first row it fits, and what fits nowhere else comes last.
    var shelves: [RemoteList] {
        var seen = Set<UUID>()
        let whole = list("all")?.videos.count ?? 0
        return lists.compactMap { l in
            var l = l; l.videos = l.videos.filter { byID[$0] != nil && seen.insert($0).inserted }; if l.videos.isEmpty { return nil }
            if l.id == "all", l.videos.count < whole { l.name = "More Videos" }; return l
        }
    }
    /// The whole list behind a row.
    func list(_ id: String) -> RemoteList? { lists.first { $0.id == id } }

    /// The library was locked, here or on the Mac.
    func closed(_ why: String?) { leave(); note = why }
    func enter(_ t: String) {
        token = t; note = nil; if Self.hidesAgain, Debug.env("VV_SHOW") == nil { showsTitles = false }; lastUse = Date(); Debug.log("OPEN")
        if let h = link { Task { if let x: Hello = try? await h.call("/hello") { await h.learn(x.hosts); if var p = Store.paired { p.hosts = await h.hosts; Store.paired = p } } } }
        watch?.cancel(); watch = Task {
            while !Task.isCancelled {
                await refresh(); await sendReports(); if Task.isCancelled { return }
                if playing == nil, -lastUse.timeIntervalSinceNow > 1800 { return closed(nil) }
                try? await Task.sleep(for: .seconds(20))
            }
        }
    }
    func used() { lastUse = Date() }
    /// Whether something still needs the way in after the window is locked.
    func keeps(_ t: String) -> Bool { false }
    /// Forgets everything shown and tells the Mac.
    func leave() {
        playing?.close(); playing = nil; watch?.cancel(); watch = nil; relay?.stop(); relay = nil; library = nil; byID = [:]; art.clear()
        let t = token, l = link; token = ""; speed = nil; if !t.isEmpty, let l {
            let left = Array(unsent.values), keep = keeps(t); unsent = [:]; let b = UIApplication.shared.beginBackgroundTask()
            Task { for r in left { try? await l.send("/s/\(t)/report", r) }; if !keep { _ = try? await l.data("/s/\(t)/lock") }; UIApplication.shared.endBackgroundTask(b) } }
    }

    // MARK: The library

    func path(_ s: String) -> String { "/s/\(token)/\(s)" }
    func refresh() async {
        guard let link, !token.isEmpty else { return }
        do { let d = try await link.data(path("library") + (library.map { "/" + $0.version } ?? "")); if !d.isEmpty { let l = try JSONDecoder().decode(RemoteLibrary.self, from: d); byID = Dictionary(uniqueKeysWithValues: l.videos.map { ($0.id, $0) }); library = l; Debug.log("LIBRARY \(l.videos.count) videos, \(l.lists.count) lists") }; note = nil }
        catch LinkError.locked { closed("The library was locked on the Mac."); } catch { if !Task.isCancelled { note = error.localizedDescription } }
    }
    func videos(_ l: RemoteList) -> [RemoteVideo] { l.videos.compactMap { byID[$0] } }
    func video(_ id: UUID) -> RemoteVideo? { byID[id] }
    func rate(_ v: RemoteVideo, _ n: Int) { guard let link else { return }; Task { do { try await link.send(path("rate"), RateChange(video: v.id, rating: n)); await refresh() } catch { note = error.localizedDescription } } }

    // MARK: Playing

    func play(_ v: RemoteVideo, at: Double?) {
        guard let link, v.available, playing == nil else { return }; used()
        Task {
            do {
                try await connect(link); await measure(); guard playing == nil, !token.isEmpty else { return }
                playing = Playing(v, at: at ?? v.position ?? 0, model: self)
            } catch { note = error.localizedDescription }
        }
    }
    func url(_ v: RemoteVideo, _ q: Quality) -> URL { URL(string: "http://127.0.0.1:\(port)/s/\(token)/play/\(v.id)/\(StreamChoice(q, speed: speed, limit: limit).path)/master.m3u8")! }
    /// Settings: the tallest picture Automatic may use, 0 for no limit.
    static let nearKey = "quality.near", awayKey = "quality.away"
    private var isAway = false
    private var limit: Int { UserDefaults.standard.object(forKey: isAway ? Self.awayKey : Self.nearKey) as? Int ?? (isAway ? 1080 : 0) }
    /// On a slow connection the player should fetch further ahead.
    var isSlow: Bool { isAway || (speed ?? .max) < 30_000 }
    /// Asks the Mac for a little noise, then more while it comes quickly. Takes a moment at home and a few seconds at worst.
    func measure(again: Bool = false) async {
        guard let link, !token.isEmpty, again || -measured.timeIntervalSinceNow > 120 else { return }
        var best: Double?; _ = try? await link.data(path("ping"))
        for n in [48 << 10, 512 << 10, 4 << 20] {
            let t = Date(); guard let d = try? await link.data(path("speed/\(n)")), d.count == n else { break }
            let s = -t.timeIntervalSinceNow; best = max(best ?? 0, Double(n) * 8 / max(s, 0.001) / 1000); if s > 0.25 { break }
        }
        isAway = await link.away || Debug.env("VV_AWAY") != nil; if let best { speed = Int(best); measured = Date() }; Debug.log("SPEED \(speed ?? 0) kbps, away \(isAway), limit \(limit)")
    }
    /// Whether the Mac has stopped sending, as opposed to sending slowly.
    var isCutOff: Bool { (relay?.quiet ?? 0) > 8 }
    /// Makes new connections to the Mac. False while it can't be reached.
    func restore() async -> Bool {
        guard let link, !token.isEmpty else { return false }; await link.renew()
        do { _ = try await link.data(path("ping")) } catch LinkError.locked { closed("The library was locked on the Mac."); return false } catch { return false }
        relay?.stop(); relay = nil; do { try await connect(link) } catch { return false }; await measure(again: true); return !token.isEmpty
    }
    func closePlayer() { playing?.close(); playing = nil; used(); Task { await sendReports(); await refresh() } }
    private func connect(_ l: HostLink) async throws { if relay == nil { let r = try Relay(l, prefix: "/s/\(token)/play/"); port = try await r.start(); relay = r } }
    /// iOS drops the way to the Mac while an app is away, so it's made again, and a video goes on from its place, paused.
    func reconnect() { guard let link, !token.isEmpty, relay != nil else { return }; relay?.stop(); relay = nil; Task { do { await link.renew(); try await connect(link); playing?.load(at: playing?.time ?? 0, play: false) } catch { note = error.localizedDescription } } }
    /// Videos whose picture is being changed.
    @Published private(set) var making: Set<UUID> = []
    /// Asks the Mac for a picture from somewhere else in the video.
    func randomPicture(_ v: RemoteVideo) {
        used(); guard let link, making.insert(v.id).inserted else { return }
        Task { defer { making.remove(v.id) }; do { try await link.send(path("picture"), PictureChange(video: v.id, at: v.duration * .random(in: 0.05...0.95), clip: false, random: true)); await refresh(); Debug.log("RANDOM done") } catch { note = error.localizedDescription } }
    }
    /// Makes the picture on screen the one in the library, or starts the library's clip there. Says how it went.
    func pick(_ v: RemoteVideo, at: Double, clip: Bool) async -> String { guard let link else { return "" }; do { try await link.send(path("picture"), PictureChange(video: v.id, at: at, clip: clip)); await refresh(); return clip ? "The library clip starts here now." : "This is the library picture now." } catch { return error.localizedDescription } }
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
    func picture(_ v: RemoteVideo, _ m: LibraryModel) async -> UIImage? {
        guard let id = v.poster, let l = m.link else { return nil }; if let i = ready(v) { return i }; let t = turn
        // A drive that has to wake up, or a busy network, gets a few more tries.
        for wait in [0, 1, 3, 8] {
            if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }; if Task.isCancelled || t != turn { return nil }
            guard let d = try? await l.data(m.path("poster/\(v.id)")), let i = await UIImage(data: d)?.byPreparingForDisplay() else { continue }
            guard t == turn else { return nil }; cache.setObject(i, forKey: id as NSUUID, cost: Int(i.size.width * i.size.height * i.scale * i.scale) * 4); return i
        }
        return nil
    }
}
