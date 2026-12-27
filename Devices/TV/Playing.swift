import AVKit
import CoreMedia
import SwiftUI

/// One sitting with a video on this Apple TV.
@MainActor final class Playing: ObservableObject, Identifiable {
    let video: RemoteVideo, player = AVPlayer(), id = UUID(); private weak var model: TVModel?
    @Published var captions: [RemoteCaption] = []
    @Published var images: [Int: UIImage] = [:]
    @Published var time = 0.0
    @Published var subtitle: Int?
    @Published var quality = Quality.automatic
    @Published var problem: String?
    @Published var rating: Int
    private let began = Date(); private var watched = 0.0, last = 0.0, lastReport = Date(), ticks: Any?, watches: [NSKeyValueObservation] = [], ended: NSObjectProtocol?, closed = false, start: Double

    init(_ v: RemoteVideo, at: Double, model: TVModel) {
        video = v; self.model = model; start = at; rating = v.rating; player.allowsExternalPlayback = false
        ticks = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 10), queue: .main) { [weak self] t in MainActor.assumeIsolated { self?.tick(t.seconds) } }
        watches.append(player.observe(\.timeControlStatus) { [weak self] p, _ in let s = p.timeControlStatus; Task { @MainActor in if s == .paused { self?.report() } } })
        if let q = Debug.env("VV_QUALITY").flatMap(Quality.init(rawValue:)) { quality = q }
        if let i = v.subtitles.firstIndex(where: \.forced) { choose(subtitle: i) }
    }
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
    func load(at t: Double) {
        guard let model, !closed else { return }
        let i = AVPlayerItem(url: model.url(video, quality)); i.preferredForwardBufferDuration = 12
        if !video.chapters.isEmpty {
            let marks = video.chapters.enumerated().map { n, c in let m = AVMutableMetadataItem(); m.identifier = .commonIdentifierTitle; m.value = (c.title.isEmpty ? "Chapter \(n + 1)" : c.title) as NSString; m.extendedLanguageTag = "und"
                let e = n + 1 < video.chapters.count ? video.chapters[n + 1].start : video.duration; return AVTimedMetadataGroup(items: [m], timeRange: CMTimeRange(start: CMTime(seconds: c.start, preferredTimescale: 600), end: CMTime(seconds: e, preferredTimescale: 600))) }
            i.navigationMarkerGroups = [AVNavigationMarkersGroup(title: nil, timedNavigationMarkers: marks)]
        }
        problem = nil; last = t; player.replaceCurrentItem(with: i)
        watches.append(i.observe(\.status) { [weak self] i, _ in let e = i.status == .failed ? i.error : nil; Task { @MainActor in if let e { self?.problem = "This video stopped playing: \(e.localizedDescription)"; Debug.log("FAILED \(e)") } } })
        if let ended { NotificationCenter.default.removeObserver(ended) }
        ended = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: i, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.finish() } }
        if t > 1 { player.seek(to: CMTime(seconds: t, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) }; player.play()
        if Debug.env("VV_PLAY") != nil { Task { await measure() } }
    }
    private func tick(_ t: Double) {
        guard t.isFinite, !closed else { return }; time = t; let d = t - last; last = t; if d > 0, d < 1 { watched += d }
        if -lastReport.timeIntervalSinceNow > 30 { report() }
        if subtitle != nil { let near = captions.filter { $0.image != nil && $0.end > t && $0.start < t + 20 }; for c in near.prefix(4) { fetch(c.image!) }; if images.count > 40 { images = images.filter { k, _ in near.contains { $0.image == k } } } }
    }
    private func report() { guard watched > 0 else { return }; lastReport = Date(); model?.report(PlayReport(video: video.id, play: id, started: began, seconds: watched, position: time)) }
    private func finish() { time = video.duration; report(); model?.closePlayer() }
    func close() { guard !closed else { return }; player.pause(); report(); closed = true; if let ticks { player.removeTimeObserver(ticks) }; if let ended { NotificationCenter.default.removeObserver(ended) }; watches = []; player.replaceCurrentItem(with: nil) }

    func choose(quality q: Quality) { guard q != quality else { return }; quality = q; load(at: time) }
    func choose(subtitle n: Int?) {
        subtitle = n; captions = []; images = [:]; guard let n, let model, let link = model.link else { return }
        Task { do { let c: [RemoteCaption] = try await link.call(model.path("captions/\(video.id)/\(n)")); if subtitle == n { captions = c; Debug.log("CAPTIONS \(c.count)") } } catch { if subtitle == n { subtitle = nil } } }
    }
    private var fetching: Set<Int> = []
    private func fetch(_ k: Int) {
        guard images[k] == nil, !fetching.contains(k), let n = subtitle, let model, let link = model.link else { return }; fetching.insert(k)
        Task { defer { fetching.remove(k) }; if let d = try? await link.data(model.path("captions/\(video.id)/\(n)/\(k)")), subtitle == n { images[k] = UIImage(data: d) } }
    }
    func rate(_ n: Int) { rating = n; model?.rate(video, n) }

    /// Test builds only: plays, jumps, and prints how it went.
    private func measure() async {
        let item = player.currentItem, t0 = Date(); func moving(_ from: Double) async -> Double { let s = Date(); while !(player.timeControlStatus == .playing && player.currentTime().seconds > from + 0.1), -s.timeIntervalSinceNow < 25 { try? await Task.sleep(for: .milliseconds(20)) }; return -s.timeIntervalSinceNow }
        _ = await moving(start); Debug.log(String(format: "START %.2f", -t0.timeIntervalSinceNow))
        func n(_ d: Double) -> Int { d.isFinite ? Int(d) : -1 }
        func line() -> String { let e = item?.accessLog()?.events ?? []; return "t=\(n(player.currentTime().seconds)) size \(n(Double(item?.presentationSize.width ?? 0)))x\(n(Double(item?.presentationSize.height ?? 0))) Mbps \(n((e.last?.indicatedBitrate ?? 0) / 1e6)) net \(n((e.last?.observedBitrate ?? 0) / 1e6)) stalls \(e.reduce(0) { $0 + max(0, $1.numberOfStalls) }) dropped \(e.reduce(0) { $0 + max(0, $1.numberOfDroppedVideoFrames) }) uri \(e.last?.uri?.split(separator: "/").last ?? "")" }
        for _ in 0..<4 { try? await Task.sleep(for: .seconds(4)); Debug.log("PLAY " + line()) }
        for x in [0.7, 0.2, 0.5] { let to = video.duration * x; await player.seek(to: CMTime(seconds: to, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero); Debug.log(String(format: "JUMP %.2f", await moving(to))) }
        try? await Task.sleep(for: .seconds(3)); Debug.log("END " + line() + " problem \(problem ?? "none") errors \(item?.errorLog()?.events.map { "\($0.errorStatusCode)" } ?? [])"); if Debug.env("VV_PLAY") == "stay" { return }; model?.closePlayer(); Debug.log("DONE")
    }
}

struct PlayerScreen: UIViewControllerRepresentable {
    @ObservedObject var playing: Playing
    final class Delegate: NSObject, AVPlayerViewControllerDelegate { var begun = false }
    func makeCoordinator() -> Delegate { Delegate() }
    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let c = AVPlayerViewController(); c.player = playing.player; c.allowsPictureInPicturePlayback = false; c.appliesPreferredDisplayCriteriaAutomatically = false; c.delegate = context.coordinator
        let h = UIHostingController(rootView: CaptionLayer(playing: playing)); h.view.backgroundColor = .clear; h.view.isUserInteractionEnabled = false; c.addChild(h)
        if let o = c.contentOverlayView { h.view.frame = o.bounds; h.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]; o.addSubview(h.view) }; h.didMove(toParent: c); return c
    }
    func updateUIViewController(_ c: AVPlayerViewController, context: Context) {
        let p = playing; if !context.coordinator.begun { context.coordinator.begun = true; Task { await p.begin(UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.windows.first }.first) } }
        func pick(_ t: String, _ on: Bool, _ f: @escaping () -> Void) -> UIAction { UIAction(title: t, state: on ? .on : .off) { _ in f() } }
        var m: [UIMenuElement] = []
        if !p.video.subtitles.isEmpty { m.append(UIMenu(title: "Subtitles", image: UIImage(systemName: "captions.bubble"), options: .singleSelection, children: [pick("Off", p.subtitle == nil) { p.choose(subtitle: nil) }] + p.video.subtitles.enumerated().map { i, s in pick(s.name + (s.forced ? " (forced)" : ""), p.subtitle == i) { p.choose(subtitle: i) } })) }
        m.append(UIMenu(title: "Quality", image: UIImage(systemName: "gauge.with.dots.needle.50percent"), options: .singleSelection, children: Quality.allCases.map { q in pick(q.name, p.quality == q) { p.choose(quality: q) } }))
        m.append(UIMenu(title: "Rating", image: UIImage(systemName: p.rating > 0 ? "star.fill" : "star"), options: .singleSelection, children: [5, 4, 3, 2, 1, 0].map { n in pick(n == 0 ? "None" : String(repeating: "★", count: n), p.rating == n) { p.rate(n) } }))
        c.transportBarCustomMenuItems = m
    }
    static func dismantleUIViewController(_ c: AVPlayerViewController, coordinator: Delegate) { c.view.window?.avDisplayManager.preferredDisplayCriteria = nil; UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.windows.first }.first?.avDisplayManager.preferredDisplayCriteria = nil; c.player = nil }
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
    private func styled(_ c: RemoteCaption, _ r: CGRect) -> some View {
        c.runs.reduce(Text("")) { a, n in var t = Text(n.text); if n.bold { t = t.bold() }; if n.italic { t = t.italic() }; if n.underline { t = t.underline() }; return Text("\(a)\(t)") }
            .font(.system(size: max(24, r.height * 0.046), weight: .medium)).foregroundStyle(.white).multilineTextAlignment(.center).padding(.horizontal, 14).padding(.vertical, 4).background(.black.opacity(0.55), in: .rect(cornerRadius: 8))
    }
}
