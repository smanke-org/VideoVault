import AVKit
import Link
import SwiftUI

struct ClientPlayer: View {
    @EnvironmentObject var model: ClientModel
    @ObservedObject var playing: Playing
    @State private var controls = true
    @State private var lastMove = Date()
    @State private var overBar = false
    @State private var dragging: Double?
    @State private var keys: Any?
    private var length: Double { max(1, playing.video.duration) }
    private var visible: Bool { controls || playing.paused || overBar || dragging != nil }
    var body: some View {
        ZStack {
            Color.black; ClientLayer(player: playing.player); CaptionLayer(playing: playing).allowsHitTesting(false)
            if playing.waiting, !playing.paused, playing.problem == nil { ProgressView().controlSize(.large).tint(.white) }
            if let p = playing.problem { VStack(spacing: 12) { Text(p).multilineTextAlignment(.center); HStack { Button("Try Again") { playing.load(at: playing.time) }; Button("Close") { model.closePlayer() } } }.padding(20).frame(maxWidth: 400).glassEffect(in: .rect(cornerRadius: 16)) }
        }
        .contentShape(.rect).onTapGesture(count: 2) { fullScreen() }.onTapGesture { toggle() }.contextMenu { moments; Divider(); Button("Close Video") { model.closePlayer() } }
        .overlay(alignment: .topTrailing) { if playing.muted, playing.problem == nil { muted } }
        .overlay(alignment: .top) { if visible { top } }
        .overlay(alignment: .top) { if playing.problem == nil, let s = playing.reconnecting ? "Reconnecting to the other Mac…" : playing.said { Text(s).padding(.horizontal, 18).padding(.vertical, 10).glassEffect().padding(.top, 64) } }
        .overlay(alignment: .bottom) { if visible { bar } }
        .onContinuousHover { if case .active = $0 { lastMove = Date(); controls = true } }
        .ignoresSafeArea().environment(\.colorScheme, .dark).foregroundStyle(.white)
        .task { while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(500)); if controls, !playing.paused, !overBar, dragging == nil, -lastMove.timeIntervalSinceNow > 2.5 { withAnimation { controls = false }; NSCursor.setHiddenUntilMouseMoves(true) } } }
        .onAppear { playing.begin(); keys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { key($0) ? nil : $0 } }
        .onDisappear { if let keys { NSEvent.removeMonitor(keys) }; keys = nil; NSCursor.setHiddenUntilMouseMoves(false) }
    }
    private var top: some View {
        HStack { Button { model.closePlayer() } label: { Label("Library", systemImage: "chevron.left").padding(.horizontal, 12).padding(.vertical, 6).contentShape(.capsule) }.buttonStyle(.plain).glassEffect(.regular.interactive(), in: .capsule); Spacer()
            HStack(spacing: 2) { ForEach(1...5, id: \.self) { n in Button { playing.rate(n == playing.rating ? 0 : n) } label: { Image(systemName: n <= playing.rating ? "star.fill" : "star").foregroundStyle(n <= playing.rating ? .yellow : .white) }.buttonStyle(.plain).accessibilityLabel("\(n) stars") } }
        }.overlay { VideoTitle(playing.video.title, shown: model.showsTitles).font(.headline).lineLimit(1).padding(.horizontal, 130).allowsHitTesting(false) }.padding(.leading, 84).padding(.trailing, 16).padding(.top, 10)
    }
    /// Every video starts muted. This stays on the picture until the sound is on.
    private var muted: some View {
        Button { playing.unmute(); lastMove = Date(); controls = true } label: { HStack(spacing: 8) { Image(systemName: "speaker.slash.fill"); if visible { Text("Unmute") } }.font(.system(size: 15, weight: .semibold)).padding(.horizontal, visible ? 16 : 11).frame(height: 38).contentShape(.capsule) }
            .buttonStyle(.plain).glassEffect(.regular.interactive(), in: .capsule).opacity(visible ? 1 : 0.7).help("Unmute (M)").accessibilityLabel("Unmute").padding(.trailing, 16).padding(.top, 64)
    }
    private var bar: some View {
        VStack(spacing: 8) {
            HStack(spacing: 10) { Text(clock(dragging ?? playing.time)); Slider(value: Binding(get: { min(dragging ?? playing.time, length) }, set: { dragging = $0 }), in: 0...length) { on in if !on, let d = dragging { playing.seek(d); dragging = nil } }.accessibilityLabel("Position"); Text("-" + clock(max(0, length - (dragging ?? playing.time)))) }.font(.caption.monospacedDigit())
            HStack(spacing: 16) {
                HStack(spacing: 6) { button(playing.muted ? "speaker.slash.fill" : "speaker.wave.2.fill", playing.muted ? "Unmute (M)" : "Mute (M)") { if playing.muted { playing.unmute() } else { playing.muted = true } }; Slider(value: Binding(get: { playing.muted ? 0 : playing.volume }, set: { playing.loud($0) }), in: 0...1).frame(width: 80).accessibilityLabel("Volume") }
                Spacer(); button("gobackward.10", "Back 10 seconds (←)") { playing.skip(-10) }; button(playing.paused ? "play.fill" : "pause.fill", "Play or pause (Space)", 22) { toggle() }; button("goforward.10", "Forward 10 seconds (→)") { playing.skip(10) }; Spacer()
                if playing.sounds.count > 1 { menu("waveform", "Sound") { ForEach(Array(playing.sounds.enumerated()), id: \.offset) { i, n in choice(n, playing.sound == i) { playing.choose(sound: i) } } } }
                if !playing.video.subtitles.isEmpty { menu("captions.bubble", "Subtitles") { choice("Off", playing.subtitle == nil) { playing.choose(subtitle: nil) }; ForEach(Array(playing.video.subtitles.enumerated()), id: \.offset) { i, s in choice(s.name + (s.forced ? " (forced)" : ""), playing.subtitle == i) { playing.choose(subtitle: i) } } } }
                if playing.video.chapters.count > 1 { menu("list.bullet", "Chapters") { ForEach(Array(playing.video.chapters.enumerated()), id: \.offset) { i, c in Button(c.title.isEmpty || !model.showsTitles ? "Chapter \(i + 1)" : c.title) { playing.seek(c.start) } } } }
                menu("ellipsis.circle", "More") { Menu("Quality") { ForEach(Quality.allCases, id: \.self) { q in choice(q.name, playing.quality == q) { playing.choose(quality: q) } } }
                    Menu("Speed") { ForEach([0.5, 0.75, 1, 1.25, 1.5, 2] as [Float], id: \.self) { r in choice("\(r.formatted())×", playing.player.defaultRate == r) { playing.player.defaultRate = r; if !playing.paused { playing.player.rate = r } } } }; Divider(); moments }
                button("arrow.up.left.and.arrow.down.right", "Full screen (F)") { fullScreen() }
            }
        }.padding(.horizontal, 18).padding(.vertical, 12).glassEffect(in: .rect(cornerRadius: 18)).frame(maxWidth: 760).onHover { overBar = $0 }.padding(16)
    }
    @ViewBuilder private var moments: some View { Button("Use This Picture in the Library") { playing.pick(clip: false) }; Button("Start the Library Clip Here") { playing.pick(clip: true) } }
    private func button(_ s: String, _ help: String, _ size: Double = 16, _ f: @escaping () -> Void) -> some View { Button(action: f) { Image(systemName: s).font(.system(size: size)).frame(minWidth: 24, minHeight: 24).contentShape(.rect) }.buttonStyle(.plain).help(help).accessibilityLabel(help) }
    private func menu<C: View>(_ s: String, _ n: String, @ViewBuilder _ c: () -> C) -> some View { Menu(content: c) { Image(systemName: s) }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().help(n).accessibilityLabel(n) }
    private func choice(_ t: String, _ on: Bool, _ f: @escaping () -> Void) -> some View { Toggle(t, isOn: Binding(get: { on }, set: { _ in f() })) }
    private func clock(_ s: Double) -> String { Duration.seconds(s).formatted(.time(pattern: length >= 3600 ? .hourMinuteSecond : .minuteSecond)) }
    private func toggle() { lastMove = Date(); controls = true; if playing.paused { playing.player.play() } else { playing.player.pause() } }
    private var isFull: Bool { NSApp.keyWindow?.styleMask.contains(.fullScreen) == true }
    private func fullScreen() { NSApp.keyWindow?.toggleFullScreen(nil) }
    private func key(_ e: NSEvent) -> Bool {
        guard e.modifierFlags.isDisjoint(with: [.command, .option, .control]), NSApp.keyWindow?.attachedSheet == nil, !(NSApp.keyWindow is NSPanel) else { return false }; lastMove = Date()
        switch e.keyCode {
        case 49: if !e.isARepeat { toggle() }
        case 123: playing.skip(-10); controls = true
        case 124: playing.skip(10); controls = true
        case 126: playing.loud(min(1, playing.volume + 0.05)); controls = true
        case 125: playing.loud(max(0, playing.volume - 0.05)); controls = true
        case 53: if isFull { fullScreen() } else { model.closePlayer() }
        case 3: fullScreen()
        case 46: if playing.muted { playing.unmute() } else { playing.muted = true }
        default: return false
        }
        return true
    }
}
struct ClientLayer: NSViewRepresentable {
    let player: AVPlayer
    final class V: NSView { let l = AVPlayerLayer(); override init(frame: NSRect) { super.init(frame: frame); layer = CALayer(); wantsLayer = true; layer?.addSublayer(l) }; required init?(coder: NSCoder) { nil }
        override func layout() { super.layout(); CATransaction.begin(); CATransaction.setDisableActions(true); l.frame = bounds; CATransaction.commit() } }
    func makeNSView(context: Context) -> V { let v = V(); v.l.player = player; v.l.preferredDynamicRange = .high; return v }
    func updateNSView(_ v: V, context: Context) { v.l.player = player }
}
