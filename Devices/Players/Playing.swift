import AVKit
import CoreMedia
import SwiftUI
#if os(macOS)
import Link
#endif

/// One sitting with a video on this device.
@MainActor final class Playing: ObservableObject, Identifiable {
    let video: RemoteVideo, player = AVPlayer(), id = UUID(); private weak var model: LibraryModel?
    @Published var captions: [RemoteCaption] = []
    @Published var images: [Int: UIImage] = [:]
    @Published var time = 0.0
    @Published var subtitle: Int?
    @Published var quality = Quality.automatic
    @Published var problem: String?
    @Published var rating: Int
    @Published var paused = false
    /// Every video starts muted, until someone asks for the sound.
    @Published var muted = true { didSet { player.isMuted = muted } }
    @Published var volume: Double = UserDefaults.standard.object(forKey: "volume") as? Double ?? 1 { didSet { player.volume = Float(volume); UserDefaults.standard.set(volume, forKey: "volume") } }
    /// Choosing a volume also turns the sound on.
    func loud(_ v: Double) { volume = v; if v > 0 { muted = false } }
    func unmute() { if volume < 0.05 { volume = 0.5 }; muted = false }
    /// On an Apple TV the button is only up for the first moments, because it takes the remote's center button.
    func soundLine() -> String { "SOUND muted \(player.isMuted) volume \(player.volume)" }
    var offersSound: Bool { muted && -began.timeIntervalSinceNow < 20 }
    @Published var waiting = true
    @Published var reconnecting = false
    /// How tall the picture is now, for the Quality menu.
    @Published var height = 0
    private var lost: Task<Void, Never>?, beat: Timer?, smooth = 0.0, strikes = 0, wants = true, stuck = 0
    private let began = Date(); private var watched = 0.0, last = 0.0, lastReport = Date(), ticks: Any?, watches: [NSKeyValueObservation] = [], ended: NSObjectProtocol?, closed = false, start: Double

    init(_ v: RemoteVideo, at: Double, model: LibraryModel) {
        #if !os(visionOS)
        player.allowsExternalPlayback = false
        #endif
        video = v; self.model = model; start = at; rating = v.rating; player.isMuted = true; player.volume = Float(volume)
        #if os(iOS)
        // The volume buttons turn the sound on too. Headphones coming or going also change the volume, but nobody asked for sound then.
        let a = AVAudioSession.sharedInstance(), out = a.currentRoute.outputs.map(\.uid); watches.append(a.observe(\.outputVolume, options: [.old, .new]) { [weak self] a, c in let same = a.currentRoute.outputs.map(\.uid) == out, up = (c.newValue ?? 0) > (c.oldValue ?? 0); Task { @MainActor in if same, up, self?.muted == true { self?.unmute() } } })
        #endif
        ticks = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 10), queue: .main) { [weak self] t in MainActor.assumeIsolated { self?.tick(t.seconds) } }
        watches.append(player.observe(\.timeControlStatus) { [weak self] p, _ in let s = p.timeControlStatus; Task { @MainActor in self?.paused = s == .paused; self?.waiting = s == .waitingToPlayAtSpecifiedRate; if s == .paused { self?.report() } } })
        beat = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.check() } }
        if let q = Debug.env("VV_QUALITY").flatMap(Quality.init(rawValue:)) { quality = q }
        if let i = v.subtitles.firstIndex(where: \.forced) { choose(subtitle: i) }
    }
    #if os(tvOS)
    /// The TV has to be in the right mode before an HDR stream loads, or the player settles for standard range.
    func begin(_ window: UIWindow?) async {
        if let m = window?.avDisplayManager, m.isDisplayCriteriaMatchingEnabled, video.fps > 0 {
            let hdr = video.hdr && AVPlayer.eligibleForHDRPlayback
            let x: [CFString: Any] = [kCMFormatDescriptionExtension_ColorPrimaries: hdr ? kCMFormatDescriptionColorPrimaries_ITU_R_2020 : kCMFormatDescriptionColorPrimaries_ITU_R_709_2, kCMFormatDescriptionExtension_TransferFunction: hdr ? kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ : kCMFormatDescriptionTransferFunction_ITU_R_709_2, kCMFormatDescriptionExtension_YCbCrMatrix: hdr ? kCMFormatDescriptionYCbCrMatrix_ITU_R_2020 : kCMFormatDescriptionYCbCrMatrix_ITU_R_709_2]
            var f: CMVideoFormatDescription?; CMVideoFormatDescriptionCreate(allocator: nil, codecType: kCMVideoCodecType_HEVC, width: Int32(max(video.height, 480) * 16 / 9), height: Int32(max(video.height, 480)), extensions: x as CFDictionary, formatDescriptionOut: &f)
            if let f { m.preferredDisplayCriteria = AVDisplayCriteria(refreshRate: Float(video.fps), formatDescription: f); try? await Task.sleep(for: .milliseconds(200)); let t = Date(); while m.isDisplayModeSwitchInProgress, -t.timeIntervalSinceNow < 6 { try? await Task.sleep(for: .milliseconds(50)) } }
            Debug.log("DISPLAY hdr \(hdr) matching on, screen \(window?.screen.nativeBounds.size ?? .zero)")
        } else { Debug.log("DISPLAY matching off or no rate, eligible \(AVPlayer.eligibleForHDRPlayback)") }
        load(at: start)
    }
    #else
    func begin() { if player.currentItem == nil { load(at: start) } }
    #endif
    func load(at t: Double, play: Bool = true) {
        guard let model, !closed else { return }
        let i = AVPlayerItem(url: model.url(video, quality)); i.preferredForwardBufferDuration = model.isSlow ? 60 : 12; i.startsOnFirstEligibleVariant = true; wants = play; stuck = 0
        if !video.chapters.isEmpty {
            let marks = video.chapters.enumerated().map { n, c in let m = AVMutableMetadataItem(); m.identifier = .commonIdentifierTitle; m.value = (c.title.isEmpty || !model.showsTitles ? "Chapter \(n + 1)" : c.title) as NSString; m.extendedLanguageTag = "und"
                let e = n + 1 < video.chapters.count ? video.chapters[n + 1].start : video.duration; return AVTimedMetadataGroup(items: [m], timeRange: CMTimeRange(start: CMTime(seconds: c.start, preferredTimescale: 600), end: CMTime(seconds: e, preferredTimescale: 600))) }
            #if os(tvOS)
            i.navigationMarkerGroups = [AVNavigationMarkersGroup(title: nil, timedNavigationMarkers: marks)]
            #endif
        }
        problem = nil; last = t; player.replaceCurrentItem(with: i)
        watches.append(i.observe(\.status) { [weak self] i, _ in let e = i.status == .failed ? i.error : nil; Task { @MainActor in if let e { Debug.log("ERROR \(e)"); if self?.player.currentItem === i { self?.recover(e.localizedDescription) } } } })
        if let ended { NotificationCenter.default.removeObserver(ended) }
        ended = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: i, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.finish() } }
        if t > 1 { player.seek(to: CMTime(seconds: t, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) }; time = t; if play { player.play() }; loadSounds(i)
        if let n = Debug.env("VV_PLAY"), n == "1" || n == "stay" { Task { await measure() } }
    }
    /// The way to the Mac broke, or this video did. Tries again for as long as the Mac keeps the library open for a silent device.
    private func recover(_ why: String) {
        guard lost == nil, !closed, problem == nil else { return }; reconnecting = true; let at = time, play = wants; strikes += 1; Debug.log("LOST at \(Int(at))")
        guard strikes < 4 else { reconnecting = false; problem = "This video stopped playing: \(why)"; return }
        lost = Task { [weak self] in
            let began = Date(); defer { self?.lost = nil; self?.reconnecting = false }
            while -began.timeIntervalSinceNow < 140, let m = self?.model, self?.closed == false {
                if await m.restore() { guard self?.closed == false else { return }; self?.load(at: at, play: play); Debug.log("BACK"); return }
                try? await Task.sleep(for: .seconds(2))
            }
            if self?.closed == false { self?.problem = "Your Mac can't be reached. Check this device's connection, and that the Mac is awake." }
        }
    }
    /// Once a second, playing or not.
    private func check() {
        guard !closed, let i = player.currentItem else { return }
        let h = Int(i.presentationSize.height); if h != height { height = h }
        if player.timeControlStatus == .playing { stuck = 0 } else if player.timeControlStatus == .waitingToPlayAtSpecifiedRate, model?.isCutOff == true { stuck += 1; if stuck > 7 { stuck = 0; recover("The connection to your Mac was lost.") } }
        if player.timeControlStatus != .waitingToPlayAtSpecifiedRate, lost == nil { wants = player.timeControlStatus == .playing }
    }
    private func tick(_ t: Double) {
        guard t.isFinite, !closed else { return }; time = t; let d = t - last; last = t; if d > 0, d < 1 { watched += d; if strikes > 0 { smooth += d; if smooth > 10 { strikes = 0; smooth = 0 } } }
        if -lastReport.timeIntervalSinceNow > 30 { report() }
        if subtitle != nil { let near = captions.filter { $0.image != nil && $0.end > t && $0.start < t + 20 }; for c in near.prefix(4) { fetch(c.image!) }; if images.count > 40 { images = images.filter { k, _ in near.contains { $0.image == k } } } }
    }
    private func report() { guard watched > 0 else { return }; lastReport = Date(); model?.report(PlayReport(video: video.id, play: id, started: began, seconds: watched, position: time)) }
    private func finish() { time = video.duration; report(); model?.closePlayer() }
    func close() { guard !closed else { return }; player.pause(); report(); closed = true; beat?.invalidate(); lost?.cancel(); if let ticks { player.removeTimeObserver(ticks) }; if let ended { NotificationCenter.default.removeObserver(ended) }; watches = []; player.replaceCurrentItem(with: nil) }

    func choose(quality q: Quality) { guard q != quality else { return }; quality = q; load(at: time) }

    // MARK: Sound tracks

    @Published var sounds: [String] = []
    @Published var sound = 0
    private var group: AVMediaSelectionGroup?
    private func loadSounds(_ i: AVPlayerItem) {
        #if !os(tvOS)
        Task { guard let g = try? await i.asset.loadMediaSelectionGroup(for: .audible), i === player.currentItem else { return }; let before = sounds.isEmpty ? nil : sound; group = g; sounds = g.options.map(\.displayName)
            if let b = before, g.options.indices.contains(b) { i.select(g.options[b], in: g) } else if let o = i.currentMediaSelection.selectedMediaOption(in: g), let n = g.options.firstIndex(of: o) { sound = n } }
        #endif
    }
    func choose(sound n: Int) { guard let g = group, g.options.indices.contains(n) else { return }; sound = n; player.currentItem?.select(g.options[n], in: g) }

    // MARK: The library picture

    /// What just happened, shown for a moment.
    @Published var said: String?
    func pick(clip: Bool) { let t = player.currentTime().seconds; guard let model, t.isFinite else { return }; said = "Saving…"; Task { let s = await model.pick(video, at: max(0, t), clip: clip); said = s; Debug.log("PICKED \(s)"); try? await Task.sleep(for: .seconds(2.5)); if said == s { said = nil } } }

    func choose(subtitle n: Int?) {
        subtitle = n; captions = []; images = [:]; guard let n, let model, let link = model.link else { return }
        Task { do { let c: [RemoteCaption] = try await link.call(model.path("captions/\(video.id)/\(n)")); if subtitle == n { captions = c; Debug.log("CAPTIONS \(c.count)") } } catch { if subtitle == n { subtitle = nil } } }
    }
    private var fetching: Set<Int> = []
    private func fetch(_ k: Int) {
        guard images[k] == nil, !fetching.contains(k), let n = subtitle, let model, let link = model.link else { return }; fetching.insert(k)
        Task { defer { fetching.remove(k) }; if let d = try? await link.data(model.path("captions/\(video.id)/\(n)/\(k)")), subtitle == n { images[k] = UIImage(data: d) } }
    }
    func rate(_ n: Int) { Debug.log("RATED \(n)"); rating = n; model?.rate(video, n) }

    /// Test builds only: plays, jumps, and prints how it went.
    private func measure() async {
        let item = player.currentItem, t0 = Date(); func moving(_ from: Double) async -> Double { let s = Date(); while !(player.timeControlStatus == .playing && player.currentTime().seconds > from + 0.1), -s.timeIntervalSinceNow < 25 { try? await Task.sleep(for: .milliseconds(20)) }; return -s.timeIntervalSinceNow }
        _ = await moving(start); Debug.log(String(format: "START %.2f", -t0.timeIntervalSinceNow))
        func n(_ d: Double) -> Int { d.isFinite ? Int(d) : -1 }
        func line() -> String { let e = item?.accessLog()?.events ?? []; return "t=\(n(player.currentTime().seconds)) size \(n(Double(item?.presentationSize.width ?? 0)))x\(n(Double(item?.presentationSize.height ?? 0))) Mbps \(n((e.last?.indicatedBitrate ?? 0) / 1e6)) net \(n((e.last?.observedBitrate ?? 0) / 1e6)) stalls \(e.reduce(0) { $0 + max(0, $1.numberOfStalls) }) dropped \(e.reduce(0) { $0 + max(0, $1.numberOfDroppedVideoFrames) }) uri \(e.last?.uri?.split(separator: "/").last ?? "")" }
        for _ in 0..<4 { try? await Task.sleep(for: .seconds(4)); Debug.log("PLAY " + line()) }
        for x in [0.7, 0.2, 0.5] { let to = video.duration * x; await player.seek(to: CMTime(seconds: to, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero); Debug.log(String(format: "JUMP %.2f", await moving(to))) }
        try? await Task.sleep(for: .seconds(3)); Debug.log("END " + line() + " problem \(problem ?? "none") errors \(item?.errorLog()?.events.map { "\($0.errorStatusCode) \($0.errorComment ?? "") \($0.uri?.suffix(12) ?? "")" } ?? [])"); if Debug.env("VV_PLAY") == "stay" { return }; model?.closePlayer(); Debug.log("DONE")
    }
}

/// Says that the sound is off, for players whose own controls can't.
struct MutedSign: View {
    @ObservedObject var playing: Playing
    var body: some View {
        if playing.muted, playing.problem == nil { Image(systemName: "speaker.slash.fill").font(.title3).foregroundStyle(.white).padding(16).background(.black.opacity(0.45), in: .circle).padding(48).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing).accessibilityLabel("Muted") }
    }
}
struct CaptionLayer: View {
    @ObservedObject var playing: Playing
    var body: some View {
        GeometryReader { g in
            let s = playing.player.currentItem?.presentationSize ?? .zero, a = s.height > 0 ? s.width / s.height : 16 / 9, w = min(g.size.width, g.size.height * a), h = w / a, r = CGRect(x: (g.size.width - w) / 2, y: (g.size.height - h) / 2, width: w, height: h)
            let now = playing.captions.filter { $0.start <= playing.time && $0.end > playing.time }
            ForEach(now.filter { $0.image != nil }, id: \.image) { c in if let i = playing.images[c.image!], let f = c.frame, f.count == 4 { Image(uiImage: i).resizable().frame(width: r.width * f[2], height: r.height * f[3]).position(x: r.minX + r.width * (f[0] + f[2] / 2), y: r.minY + r.height * (f[1] + f[3] / 2)) } }
            let text = now.filter { !$0.runs.isEmpty }
            ForEach(1...9, id: \.self) { k in let l = text.filter { $0.x == nil && $0.align == k }
                if !l.isEmpty { VStack(spacing: 4) { ForEach(Array(l.enumerated()), id: \.offset) { styled($1, r) } }.padding(.horizontal, r.width * 0.06).padding(.vertical, r.height * 0.05).frame(width: r.width, height: r.height, alignment: Alignment(horizontal: k % 3 == 1 ? .leading : k % 3 == 2 ? .center : .trailing, vertical: k <= 3 ? .bottom : k <= 6 ? .center : .top)).position(x: r.midX, y: r.midY) } }
            ForEach(Array(text.filter { $0.x != nil }.enumerated()), id: \.offset) { _, c in styled(c, r).fixedSize().position(x: r.minX + r.width * c.x!, y: r.minY + r.height * (c.y ?? 0.9)) }
        }.ignoresSafeArea()
    }
    #if os(tvOS)
    private static func size(_ h: Double) -> Double { max(24, h * 0.046) }
    #else
    private static func size(_ h: Double) -> Double { max(13, h * 0.055) }
    #endif
    private func styled(_ c: RemoteCaption, _ r: CGRect) -> some View {
        c.runs.reduce(Text("")) { a, n in var t = Text(n.text); if n.bold { t = t.bold() }; if n.italic { t = t.italic() }; if n.underline { t = t.underline() }; return Text("\(a)\(t)") }
            .font(.system(size: Self.size(r.height), weight: .medium)).foregroundStyle(.white).multilineTextAlignment(.center).padding(.horizontal, 14).padding(.vertical, 4).background(.black.opacity(0.55), in: .rect(cornerRadius: 8))
    }
}
