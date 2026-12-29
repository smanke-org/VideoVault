import MacClient
import SwiftUI
import VaultCore

struct PlayerView: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var player: Player
    @State private var controls = true
    @State private var lastMove = Date()
    @State private var overBar = false
    @State private var dragging: Double?
    @State private var resume = false
    @State private var keys: Any?

    private var visible: Bool { controls || !player.isPlaying || overBar || dragging != nil }
    var body: some View {
        GeometryReader { g in
            let r = fit(player.aspect, g.size)
            ZStack {
                Color.black
                LayerView(layer: player.layer, rotation: player.rotation)
                captions(r, lift: visible)
                if player.isWaiting, player.problem == nil { ProgressView().controlSize(.large).tint(.white) }
                if let p = player.problem { VStack(spacing: 12) { Label(p, systemImage: "exclamationmark.triangle.fill"); Button("Close") { model.closePlayer() } }.padding(20).glassEffect(in: .rect(cornerRadius: 16)) }
            }
            .contentShape(.rect).onTapGesture(count: 2) { fullScreen() }.onTapGesture { player.toggle() }.contextMenu { moments; Divider(); Button("Close Video") { model.closePlayer() } }
            .overlay(alignment: .topTrailing) { if player.isMuted, player.problem == nil { muted } }
            .overlay(alignment: .top) { if visible { top } }
            .overlay(alignment: .bottom) { if visible { bar } }
            .onContinuousHover { if case .active = $0 { lastMove = Date(); controls = true } }
        }
        .ignoresSafeArea().environment(\.colorScheme, .dark)
        .task { while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(500)); if controls, player.isPlaying, !overBar, -lastMove.timeIntervalSinceNow > 2.5 { withAnimation { controls = false }; NSCursor.setHiddenUntilMouseMoves(true) } } }
        .onAppear { keys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { key($0) ? nil : $0 } }
        .onDisappear { if let keys { NSEvent.removeMonitor(keys) }; keys = nil }
    }
    /// Every video starts muted. This stays on the picture, smaller while the controls are hidden, until the sound is on.
    private var muted: some View {
        Button { player.isMuted = false; if player.volume < 0.05 { player.volume = 0.5 }; lastMove = Date(); controls = true } label: { HStack(spacing: 8) { Image(systemName: "speaker.slash.fill"); if visible { Text("Unmute") } }.font(.system(size: 15, weight: .semibold)).padding(.horizontal, visible ? 16 : 11).frame(height: 38).contentShape(.capsule) }
            .buttonStyle(.plain).glassEffect(.regular.interactive(), in: .capsule).opacity(visible ? 1 : 0.7).foregroundStyle(.white).help("Unmute (M)").accessibilityLabel("Unmute").padding(.trailing, 16).padding(.top, 64)
    }
    /// Choosing a volume also turns the sound on.
    private func loud(_ v: Float) { player.volume = v; if v > 0 { player.isMuted = false } }
    private func fit(_ a: Double, _ s: CGSize) -> CGRect { let w = min(s.width, s.height * a), h = w / max(a, 0.01); return CGRect(x: (s.width - w) / 2, y: (s.height - h) / 2, width: w, height: h) }

    private var top: some View {
        HStack { Button { model.closePlayer() } label: { Label("Library", systemImage: "chevron.left") }.buttonStyle(.glass).help("Back to the library (Esc)"); Spacer(); VideoTitle(player.video.title, shown: AppSettings.shared.showTitles).font(.headline).lineLimit(1).shadow(radius: 4); Spacer()
            Stars(rating: model.library.videos.first { $0.id == player.video.id }?.rating ?? 0) { n in model.attempt { try model.library.rate([player.video.id], n) } } }
            .padding(.leading, isFull ? 16 : 84).padding(.trailing, 16).padding(.top, 10).foregroundStyle(.white)
    }
    private var bar: some View {
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                Text(clock(dragging ?? player.time)).monospacedDigit()
                Slider(value: Binding(get: { dragging ?? player.time }, set: { t in if dragging == nil { resume = player.isPlaying; player.pause() }; dragging = t; player.seek(to: t, preview: true) }), in: 0...max(1, player.video.duration)) { editing in
                    if !editing, let t = dragging { dragging = nil; player.seek(to: t); if resume { player.play() } } }.accessibilityLabel("Position")
                Text("-" + clock(max(0, player.video.duration - (dragging ?? player.time)))).monospacedDigit()
            }.font(.callout)
            HStack(spacing: 18) {
                HStack(spacing: 6) { button(player.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill", player.isMuted ? "Unmute (M)" : "Mute (M)") { player.isMuted.toggle() }; Slider(value: Binding(get: { player.isMuted ? 0 : player.volume }, set: { loud($0) }), in: 0...1).frame(width: 80).accessibilityLabel("Volume") }
                Spacer()
                button("gobackward.10", "Back 10 seconds (←)") { player.skip(-10) }
                button(player.hasEnded ? "arrow.counterclockwise" : player.isPlaying ? "pause.fill" : "play.fill", "Play or pause (Space)") { player.toggle() }.font(.title)
                button("goforward.10", "Forward 10 seconds (→)") { player.skip(10) }
                Spacer(); menus; button("arrow.up.left.and.arrow.down.right", "Full screen (F)") { fullScreen() }
            }.font(.title3)
        }
        .padding(.horizontal, 18).padding(.vertical, 12).frame(maxWidth: 760).glassEffect(in: .rect(cornerRadius: 20)).padding(20).onHover { overBar = $0 }
    }
    private func button(_ symbol: String, _ help: String, _ f: @escaping () -> Void) -> some View { Button(action: f) { Image(systemName: symbol).frame(width: 26, height: 26).contentShape(.rect) }.buttonStyle(.plain).help(help).accessibilityLabel(help) }
    @ViewBuilder private var menus: some View {
        if player.audioTracks.count > 1 { menu("waveform", "Sound") { ForEach(Array(player.audioTracks.enumerated()), id: \.offset) { i, t in choice(name(t, i), player.audio == i) { player.selectAudio(i) } } } }
        if !player.subtitleTracks.isEmpty { menu("captions.bubble", "Subtitles") { choice("Off", player.subtitle == nil) { player.selectSubtitle(nil) }; Divider(); ForEach(Array(player.subtitleTracks.enumerated()), id: \.offset) { i, t in choice(name(t, i) + (t.isForced ? " (forced)" : ""), player.subtitle == i) { player.selectSubtitle(i) } } } }
        if player.video.chapters.count > 1 { menu("list.bullet", "Chapters") { ForEach(Array(player.video.chapters.enumerated()), id: \.offset) { i, c in choice("\(clock(c.start))  \(c.title.isEmpty || !AppSettings.shared.showTitles ? "Chapter \(i + 1)" : c.title)", player.time >= c.start && player.time < c.end) { player.seek(to: c.start) } } } }
        menu("ellipsis.circle", "More") {
            Picker("Speed", selection: Binding(get: { player.rate }, set: { player.setRate($0) })) { ForEach([0.5, 0.75, 1, 1.25, 1.5, 2] as [Float], id: \.self) { Text("\($0.formatted())×").tag($0) } }.pickerStyle(.menu)
            Divider(); moments
        }
    }
    @ViewBuilder private var moments: some View { Button("Use This Picture in the Library", systemImage: "photo") { model.useMoment(clip: false) }; Button("Start the Library Clip Here", systemImage: "film") { model.useMoment(clip: true) } }
    private func menu(_ symbol: String, _ name: String, @ViewBuilder _ c: () -> some View) -> some View { Menu(content: c) { Image(systemName: symbol) }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help(name).accessibilityLabel(name) }
    private func choice(_ t: String, _ on: Bool, _ f: @escaping () -> Void) -> some View { Toggle(t, isOn: Binding(get: { on }, set: { _ in f() })) }
    private func name(_ t: Track, _ i: Int) -> String {
        let l = t.language.isEmpty || t.language == "und" ? nil : Locale.current.localizedString(forLanguageCode: t.language); let c = t.kind == .audio ? "\(t.codec.uppercased()) \([1: "mono", 2: "stereo", 6: "5.1", 8: "7.1"][t.channels] ?? "\(t.channels) ch")" : nil
        let p = [l, t.title.isEmpty ? nil : t.title, c].compactMap { $0 }; return p.isEmpty ? "Track \(i + 1)" : p.joined(separator: ", ")
    }
    private func clock(_ t: Double) -> String { Duration.seconds(t).formatted(.time(pattern: player.video.duration >= 3600 ? .hourMinuteSecond : .minuteSecond)) }

    // MARK: Subtitles

    @ViewBuilder private func captions(_ r: CGRect, lift: Bool) -> some View {
        ForEach(Array(player.onScreen.enumerated()), id: \.offset) { _, c in
            if let i = c.image() { Image(decorative: i, scale: 1).resizable().frame(width: r.width * c.frame.width, height: r.height * c.frame.height).position(x: r.minX + r.width * c.frame.midX, y: r.minY + r.height * c.frame.midY) }
        }
        let text = player.onScreen.filter { !$0.runs.isEmpty }
        ForEach([1, 2, 3, 4, 5, 6, 7, 8, 9], id: \.self) { a in
            let lines = text.filter { $0.at == nil && $0.align == a }
            if !lines.isEmpty { VStack(spacing: 2) { ForEach(Array(lines.enumerated()), id: \.offset) { styled($0.element, r) } }.padding(.horizontal, r.width * 0.06).padding(.vertical, r.height * 0.045).padding(.bottom, a <= 3 && lift ? 110 : 0)
                .frame(width: r.width, height: r.height, alignment: Alignment(horizontal: a % 3 == 1 ? .leading : a % 3 == 2 ? .center : .trailing, vertical: a <= 3 ? .bottom : a <= 6 ? .center : .top)).position(x: r.midX, y: r.midY) }
        }
        ForEach(Array(text.filter { $0.at != nil }.enumerated()), id: \.offset) { _, c in styled(c, r).fixedSize().position(x: r.minX + r.width * c.at!.x, y: r.minY + r.height * c.at!.y) }
    }
    private func styled(_ c: VaultCore.Caption, _ r: CGRect) -> some View {
        c.runs.reduce(Text("")) { a, n in var t = Text(n.text); if n.bold { t = t.bold() }; if n.italic { t = t.italic() }; if n.underline { t = t.underline() }; return Text("\(a)\(t)") }
            .font(.system(size: max(14, r.height * 0.048), weight: .medium)).foregroundStyle(.white).multilineTextAlignment(.center).padding(.horizontal, 10).padding(.vertical, 3).background(.black.opacity(0.55), in: .rect(cornerRadius: 6)).allowsHitTesting(false)
    }

    // MARK: Keys and full screen

    private var isFull: Bool { MainWindow.shared.window?.styleMask.contains(.fullScreen) == true }
    private func fullScreen() { guard let w = MainWindow.shared.window else { return }; player.enteredFullScreen = !isFull; w.toggleFullScreen(nil) }
    private func key(_ e: NSEvent) -> Bool {
        guard let w = MainWindow.shared.window, e.window === w, w.attachedSheet == nil, e.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return false }
        lastMove = Date()
        switch e.keyCode {
        case 49: if !e.isARepeat { player.toggle() }
        case 123: player.skip(-10); controls = true
        case 124: player.skip(10); controls = true
        case 126: loud(min(1, player.volume + 0.05)); controls = true
        case 125: loud(max(0, player.volume - 0.05)); controls = true
        case 53: if isFull, player.enteredFullScreen { fullScreen() } else { model.closePlayer() }
        case 3: fullScreen()
        case 46: player.isMuted.toggle()
        default: return false
        }
        return true
    }
}
