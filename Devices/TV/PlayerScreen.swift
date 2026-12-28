import AVKit
import SwiftUI

struct PlayerScreen: UIViewControllerRepresentable {
    @ObservedObject var playing: Playing
    final class Delegate: NSObject, AVPlayerViewControllerDelegate { var begun = false, shown: [Int]?, offered = false }
    func makeCoordinator() -> Delegate { Delegate() }
    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let c = AVPlayerViewController(); c.player = playing.player; c.allowsPictureInPicturePlayback = false; c.appliesPreferredDisplayCriteriaAutomatically = false; c.delegate = context.coordinator
        let h = UIHostingController(rootView: ZStack { CaptionLayer(playing: playing); MutedSign(playing: playing) }); h.view.backgroundColor = .clear; h.view.isUserInteractionEnabled = false; c.addChild(h)
        if let o = c.contentOverlayView { h.view.frame = o.bounds; h.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]; o.addSubview(h.view) }; h.didMove(toParent: c); return c
    }
    func updateUIViewController(_ c: AVPlayerViewController, context: Context) {
        let p = playing; if !context.coordinator.begun { context.coordinator.begun = true; Task { await p.begin(UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.windows.first }.first) } }
        if context.coordinator.offered != p.offersSound { context.coordinator.offered = p.offersSound; c.contextualActions = p.offersSound ? [UIAction(title: "Unmute", image: UIImage(systemName: "speaker.wave.2.fill")) { _ in p.unmute() }] : [] }
        // Only when a choice changed: replacing the menus on every tick of the clock drops the item being selected.
        let now = [p.subtitle ?? -1, Quality.allCases.firstIndex(of: p.quality) ?? 0, p.rating, p.muted ? 0 : 1, Int(p.volume * 100)]; if context.coordinator.shown == now { return }; context.coordinator.shown = now
        func pick(_ t: String, _ on: Bool, _ f: @escaping () -> Void) -> UIAction { UIAction(title: t, state: on ? .on : .off) { _ in f() } }
        var m: [UIMenuElement] = [UIMenu(title: "Volume", image: UIImage(systemName: p.muted ? "speaker.slash.fill" : "speaker.wave.2.fill"), options: .singleSelection, children: [pick("Muted", p.muted) { p.muted = true }] + [1.0, 0.75, 0.5, 0.25].map { v in pick("\(Int(v * 100))%", !p.muted && Int(p.volume * 100) == Int(v * 100)) { p.loud(v) } })]
        if !p.video.subtitles.isEmpty { m.append(UIMenu(title: "Subtitles", image: UIImage(systemName: "captions.bubble"), options: .singleSelection, children: [pick("Off", p.subtitle == nil) { p.choose(subtitle: nil) }] + p.video.subtitles.enumerated().map { i, s in pick(s.name + (s.forced ? " (forced)" : ""), p.subtitle == i) { p.choose(subtitle: i) } })) }
        m.append(UIMenu(title: "Quality", image: UIImage(systemName: "gauge.with.dots.needle.50percent"), options: .singleSelection, children: Quality.allCases.map { q in pick(q.name, p.quality == q) { p.choose(quality: q) } }))
        m.append(UIMenu(title: "Rating", image: UIImage(systemName: p.rating > 0 ? "star.fill" : "star"), options: .singleSelection, children: [5, 4, 3, 2, 1, 0].map { n in pick(n == 0 ? "None" : String(repeating: "★", count: n), p.rating == n) { p.rate(n) } }))
        m.append(UIMenu(title: "Library Picture", image: UIImage(systemName: "photo"), children: [UIAction(title: "Use This Picture", image: UIImage(systemName: "photo")) { _ in p.pick(clip: false) }, UIAction(title: "Start the Clip Here", image: UIImage(systemName: "film")) { _ in p.pick(clip: true) }]))
        c.transportBarCustomMenuItems = m
    }
    static func dismantleUIViewController(_ c: AVPlayerViewController, coordinator: Delegate) { c.view.window?.avDisplayManager.preferredDisplayCriteria = nil; UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.windows.first }.first?.avDisplayManager.preferredDisplayCriteria = nil; c.player = nil }
}
