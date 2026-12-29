import AVFoundation
import SwiftUI

struct PlayerView: View {
    @EnvironmentObject var model: PhoneModel
    @ObservedObject var playing: Playing
    @State private var controls = true
    @State private var touched = Date()
    @State private var dragging: Double?
    @State private var picking = false
    @State private var goesOn = false

    private var length: Double { max(1, playing.video.duration) }
    private var visible: Bool { controls || playing.paused || dragging != nil }
    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VideoLayer(player: playing.player).ignoresSafeArea(); CaptionLayer(playing: playing).allowsHitTesting(false)
            // Taps and presses land here, so they don't get in the way of the buttons.
            Color.clear.contentShape(.rect).ignoresSafeArea()
                .onTapGesture { touched = Date(); withAnimation(.easeOut(duration: 0.2)) { if picking { goOn() } else { controls = playing.paused ? true : !controls } } }
                .onLongPressGesture { choose(); UIImpactFeedbackGenerator(style: .medium).impactOccurred() }
                .accessibilityLabel("Video").accessibilityHint("Press and hold to choose the library picture")
            if playing.waiting, !playing.paused, playing.problem == nil { ProgressView().controlSize(.large).tint(.white).allowsHitTesting(false) }
            if picking { chooser.transition(.opacity) } else if visible, playing.problem == nil { buttons.transition(.opacity) }
            if let p = playing.problem { VStack(spacing: 16) { Text(p).multilineTextAlignment(.center); HStack { Button("Try Again") { playing.load(at: playing.time) }.buttonStyle(.borderedProminent); Button("Close") { model.closePlayer() }.buttonStyle(.bordered) } }.padding(24).background(.regularMaterial, in: .rect(cornerRadius: 20)).frame(maxWidth: 420).padding() }
            if let s = playing.reconnecting ? "Reconnecting to your Mac…" : playing.said { Text(s).padding(.horizontal, 18).padding(.vertical, 10).glassEffect().frame(maxHeight: .infinity, alignment: .top).padding(.top, 70).transition(.opacity) }
            if playing.muted, !picking, playing.problem == nil { unmute }
            Requests().frame(maxHeight: .infinity, alignment: .top)
        }
        .foregroundStyle(.white).environment(\.colorScheme, .dark).statusBarHidden(!visible).persistentSystemOverlays(visible ? .automatic : .hidden)
        .onAppear { playing.begin() }
        .task { while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(500)); if controls, !playing.paused, dragging == nil, -touched.timeIntervalSinceNow > 3.5 { withAnimation { controls = false } } } }
    }
    /// Stays on the picture until the sound is on, smaller while the controls are hidden.
    private var unmute: some View {
        Button { touched = Date(); playing.unmute(); withAnimation { controls = true } } label: { HStack(spacing: 8) { Image(systemName: "speaker.slash.fill"); if visible { Text("Unmute") } }.font(.body.weight(.semibold)).padding(.horizontal, visible ? 16 : 0).frame(minWidth: 44, minHeight: 44).contentShape(.capsule) }
            .glassEffect(.regular.interactive(), in: .capsule).opacity(visible ? 1 : 0.7).accessibilityLabel("Unmute").padding(.trailing, 16).padding(.top, 64).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
    }
    private func goOn() { withAnimation(.easeOut(duration: 0.2)) { picking = false }; if goesOn { goesOn = false; playing.player.play() }; touched = Date() }
    private func choose() { guard !picking else { return }; goesOn = !playing.paused; playing.player.pause(); withAnimation(.easeOut(duration: 0.2)) { picking = true } }
    /// Below the picture, so what's being chosen stays in sight.
    private var chooser: some View {
        VStack(spacing: 10) {
            Text("Library Picture").font(.headline)
            HStack(spacing: 24) { ForEach([-1.0, -0.1, 0.1, 1.0], id: \.self) { d in Button { jump(playing.player.currentTime().seconds + d) } label: { Text((d < 0 ? "−" : "+") + abs(d).formatted() + " s").font(.callout.monospacedDigit()).frame(minWidth: 52, minHeight: 40).contentShape(.rect) }.accessibilityLabel("\(d < 0 ? "Back" : "Forward") \(abs(d).formatted()) seconds") } }
            Button { playing.pick(clip: false); goOn() } label: { Text("Use This Picture in the Library").frame(maxWidth: .infinity) }.buttonStyle(.borderedProminent)
            Button { playing.pick(clip: true); goOn() } label: { Text("Start the Library Clip Here").frame(maxWidth: .infinity) }.buttonStyle(.bordered)
            Button("Cancel") { goOn() }.frame(minHeight: 36)
        }.controlSize(.large).padding(18).glassEffect(in: .rect(cornerRadius: 26)).frame(maxWidth: 440).padding(16).frame(maxHeight: .infinity, alignment: .bottom)
    }
    private func jump(_ t: Double) { touched = Date(); let x = min(max(0, t), length - 0.5); playing.time = x; playing.player.seek(to: CMTime(seconds: x, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) }
    private func toggle() { touched = Date(); if playing.paused { playing.player.play() } else { playing.player.pause() } }

    private var buttons: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                Button { model.closePlayer() } label: { Image(systemName: "xmark").font(.headline).frame(width: 44, height: 44) }.glassEffect(.regular.interactive(), in: .circle).accessibilityLabel("Close").keyboardShortcut(.cancelAction)
                VideoTitle(playing.video.title, shown: model.showsTitles).font(.headline).lineLimit(1).shadow(radius: 4); Spacer(minLength: 0)
            }
            Spacer()
            HStack(spacing: 44) {
                round("gobackward.10", "Back 10 seconds", 54) { jump(playing.time - 10) }.keyboardShortcut(.leftArrow, modifiers: [])
                round(playing.paused ? "play.fill" : "pause.fill", playing.paused ? "Play" : "Pause", 72) { toggle() }.keyboardShortcut(.space, modifiers: [])
                round("goforward.10", "Forward 10 seconds", 54) { jump(playing.time + 10) }.keyboardShortcut(.rightArrow, modifiers: [])
            }.opacity(playing.waiting && !playing.paused ? 0 : 1)
            Spacer()
            VStack(spacing: 6) {
                HStack(spacing: 10) {
                    Text(time(dragging ?? playing.time)); Slider(value: Binding(get: { min(dragging ?? playing.time, length) }, set: { dragging = $0 }), in: 0...length) { on in if !on, let d = dragging { jump(d); dragging = nil } }.accessibilityLabel("Position"); Text("-" + time(max(0, length - (dragging ?? playing.time))))
                }.font(.footnote.monospacedDigit())
                HStack(spacing: 8) {
                    Button { touched = Date(); if playing.muted { playing.unmute() } else { playing.muted = true } } label: { Image(systemName: playing.muted ? "speaker.slash.fill" : "speaker.wave.2.fill").frame(width: 36, height: 40).contentShape(.rect) }.accessibilityLabel(playing.muted ? "Unmute" : "Mute")
                    Slider(value: Binding(get: { playing.muted ? 0 : playing.volume }, set: { touched = Date(); playing.loud($0) }), in: 0...1).frame(minWidth: 50, maxWidth: 130).accessibilityLabel("Volume")
                    Spacer(minLength: 0); menus
                }
            }.padding(.horizontal, 16).padding(.vertical, 10).glassEffect(in: .rect(cornerRadius: 22)).frame(maxWidth: 760)
        }.padding(.horizontal, 16).padding(.vertical, 8)
    }
    private func time(_ s: Double) -> String { Duration.seconds(s).formatted(.time(pattern: length >= 3600 ? .hourMinuteSecond : .minuteSecond)) }
    private func round(_ symbol: String, _ name: String, _ size: CGFloat, _ f: @escaping () -> Void) -> some View { Button(action: f) { Image(systemName: symbol).font(.system(size: size * 0.42, weight: .semibold)).frame(width: size, height: size) }.glassEffect(.regular.interactive(), in: .circle).accessibilityLabel(name) }
    @ViewBuilder private var menus: some View {
        let v = playing.video
        if playing.sounds.count > 1 { menu("waveform", "Sound") { ForEach(Array(playing.sounds.enumerated()), id: \.offset) { i, n in choice(n, playing.sound == i) { playing.choose(sound: i) } } } }
        if !v.subtitles.isEmpty { menu("captions.bubble", "Subtitles") { choice("Off", playing.subtitle == nil) { playing.choose(subtitle: nil) }; ForEach(Array(v.subtitles.enumerated()), id: \.offset) { i, s in choice(s.name + (s.forced ? " (forced)" : ""), playing.subtitle == i) { playing.choose(subtitle: i) } } } }
        if v.chapters.count > 1 { menu("list.bullet", "Chapters") { ForEach(Array(v.chapters.enumerated()), id: \.offset) { i, c in Button("\(time(c.start))  \(c.title.isEmpty || !model.showsTitles ? "Chapter \(i + 1)" : c.title)") { jump(c.start) } } } }
        Button { choose() } label: { Image(systemName: "photo").font(.title3).frame(width: 44, height: 40).contentShape(.rect) }.accessibilityLabel("Library Picture")
        menu("ellipsis.circle", "More") {
            Menu("Quality", systemImage: "gauge.with.dots.needle.50percent") { ForEach(Quality.allCases, id: \.self) { q in choice(q == .automatic && playing.quality == q && playing.height > 0 ? "Automatic (now \(playing.height)p)" : q.name, playing.quality == q) { playing.choose(quality: q) } } }
            Menu("Speed", systemImage: "speedometer") { ForEach([0.5, 0.75, 1, 1.25, 1.5, 2] as [Float], id: \.self) { r in choice("\(r.formatted())×", playing.player.defaultRate == r) { playing.player.defaultRate = r; if !playing.paused { playing.player.rate = r } } } }
            Menu("Rating", systemImage: "star") { ForEach([5, 4, 3, 2, 1, 0], id: \.self) { n in choice(n == 0 ? "None" : String(repeating: "★", count: n), playing.rating == n) { playing.rate(n) } } }
        }
    }
    private func menu(_ symbol: String, _ name: String, @ViewBuilder _ c: () -> some View) -> some View { Menu(content: c) { Image(systemName: symbol).font(.title3).frame(width: 44, height: 40).contentShape(.rect) }.accessibilityLabel(name) }
    private func choice(_ t: String, _ on: Bool, _ f: @escaping () -> Void) -> some View { Toggle(t, isOn: Binding(get: { on }, set: { _ in touched = Date(); f() })) }
}
struct VideoLayer: UIViewRepresentable {
    let player: AVPlayer
    final class V: UIView { override class var layerClass: AnyClass { AVPlayerLayer.self } }
    func makeUIView(context: Context) -> V { let v = V(), l = v.layer as! AVPlayerLayer; l.videoGravity = .resizeAspect; l.player = player; l.preferredDynamicRange = .high; return v }
    func updateUIView(_ v: V, context: Context) {}
    static func dismantleUIView(_ v: V, coordinator: ()) { (v.layer as! AVPlayerLayer).player = nil }
}
