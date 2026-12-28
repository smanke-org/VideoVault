import AVKit
import SwiftUI

/// The system's own player, so a video can fill the room, dock in an environment and play in HDR. What it doesn't
/// have (quality, our subtitles, rating, the library picture) is in the Options tab below the video.
struct PlayerView: View {
    @EnvironmentObject var model: PhoneModel
    @ObservedObject var playing: Playing
    var body: some View { VisionPlayer(playing: playing, asks: model.others, problem: playing.problem, model: model).ignoresSafeArea().onAppear { playing.begin() } }
}
/// Subtitles, and what's going on, over the picture. The system shows the video in a place of its own, so anything
/// that has to be seen goes in here, and buttons are the player's own.
private struct OverPicture: View {
    @ObservedObject var playing: Playing
    var body: some View {
        ZStack { CaptionLayer(playing: playing); MutedSign(playing: playing) }
            .overlay(alignment: .top) { if playing.problem == nil, let s = playing.reconnecting ? "Reconnecting to your Mac…" : playing.said { Text(s).padding(.horizontal, 28).padding(.vertical, 14).glassBackgroundEffect(in: .capsule).padding(.top, 110) } }
            .overlay { if let p = playing.problem { Text(p).multilineTextAlignment(.center).padding(36).glassBackgroundEffect().frame(maxWidth: 560) } }
    }
}
struct VisionPlayer: UIViewControllerRepresentable {
    let playing: Playing, asks: [Waiting.Ask], problem: String?, model: PhoneModel
    final class Keeper { var over: UIViewController?, shown: [String] = [] }
    func makeCoordinator() -> Keeper { Keeper() }
    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let c = AVPlayerViewController(); c.player = playing.player; c.allowsPictureInPicturePlayback = false; c.updatesNowPlayingInfoCenter = false
        let h = UIHostingController(rootView: OverPicture(playing: playing)); h.view.backgroundColor = .clear; h.view.isUserInteractionEnabled = false; context.coordinator.over = h
        if let o = c.contentOverlayView { h.view.frame = o.bounds; h.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]; o.addSubview(h.view) }
        let o = UIHostingController(rootView: PlayerOptions(playing: playing)); o.title = "Options"; o.preferredContentSize = CGSize(width: 860, height: 230); c.customInfoViewControllers = [o]; return c
    }
    func updateUIViewController(_ c: AVPlayerViewController, context: Context) {
        let now = [problem ?? "", playing.muted ? "muted" : ""] + asks.map(\.id.uuidString); guard context.coordinator.shown != now else { return }; context.coordinator.shown = now; let p = playing, m = model
        if problem != nil { c.contextualActions = [UIAction(title: "Try Again", image: UIImage(systemName: "arrow.clockwise")) { _ in p.load(at: p.time) }, UIAction(title: "Close", image: UIImage(systemName: "xmark")) { _ in m.closePlayer() }] }
        else { c.contextualActions = asks.prefix(1).flatMap { a in [UIAction(title: "Unlock \(a.name)", image: UIImage(systemName: Biometry.symbol)) { _ in m.answer(a, true) }, UIAction(title: "Refuse", image: UIImage(systemName: "xmark")) { _ in m.answer(a, false) }] } + (p.muted ? [UIAction(title: "Unmute", image: UIImage(systemName: "speaker.wave.2.fill")) { _ in p.unmute() }] : []) }
    }
    static func dismantleUIViewController(_ c: AVPlayerViewController, coordinator: Keeper) { c.player = nil }
}

struct PlayerOptions: View {
    @ObservedObject var playing: Playing
    private func choice(_ t: String, _ on: Bool, _ f: @escaping () -> Void) -> some View { Toggle(t, isOn: Binding(get: { on }, set: { _ in f() })) }
    private func step(_ d: Double) -> some View {
        Button { playing.player.pause(); let t = min(max(0, playing.player.currentTime().seconds + d), max(0, playing.video.duration - 0.5)); playing.player.seek(to: CMTime(seconds: t, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) } label: { Text((d < 0 ? "−" : "+") + abs(d).formatted() + " s").monospacedDigit() }
            .accessibilityLabel("\(d < 0 ? "Back" : "Forward") \(abs(d).formatted()) seconds")
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            HStack(spacing: 14) {
                Menu { ForEach(Quality.allCases, id: \.self) { q in choice(q.name, playing.quality == q) { playing.choose(quality: q) } } } label: { Label(playing.quality.name, systemImage: "gauge.with.dots.needle.50percent") }.accessibilityLabel("Quality")
                if !playing.video.subtitles.isEmpty {
                    Menu { choice("Off", playing.subtitle == nil) { playing.choose(subtitle: nil) }; ForEach(Array(playing.video.subtitles.enumerated()), id: \.offset) { i, s in choice(s.name + (s.forced ? " (forced)" : ""), playing.subtitle == i) { playing.choose(subtitle: i) } } } label: { Label("Subtitles", systemImage: "captions.bubble") }
                }
                Button { if playing.muted { playing.unmute() } else { playing.muted = true } } label: { Image(systemName: playing.muted ? "speaker.slash.fill" : "speaker.wave.2.fill") }.accessibilityLabel(playing.muted ? "Unmute" : "Mute")
                Slider(value: Binding(get: { playing.muted ? 0 : playing.volume }, set: { playing.loud($0) }), in: 0...1).frame(width: 130).accessibilityLabel("Volume")
                if playing.sounds.count > 1 { Menu { ForEach(Array(playing.sounds.enumerated()), id: \.offset) { i, s in choice(s, playing.sound == i) { playing.choose(sound: i) } } } label: { Label("Sound", systemImage: "waveform") } }
                Spacer()
                HStack(spacing: 2) { ForEach(1...5, id: \.self) { n in Button { playing.rate(n == playing.rating ? 0 : n) } label: { Image(systemName: n <= playing.rating ? "star.fill" : "star").foregroundStyle(n <= playing.rating ? .yellow : .secondary) }.buttonStyle(.borderless).buttonBorderShape(.circle).accessibilityLabel("\(n) \(n == 1 ? "star" : "stars")") } }
            }
            VStack(alignment: .leading, spacing: 12) {
                Text("Library Picture").font(.headline)
                HStack(spacing: 12) { ForEach([-1.0, -0.1, 0.1, 1.0], id: \.self) { step($0) }; Spacer(); Button("Use This Picture") { playing.pick(clip: false) }; Button("Start the Clip Here") { playing.pick(clip: true) } }
            }
        }.buttonStyle(.bordered).buttonBorderShape(.capsule).padding(28)
    }
}
