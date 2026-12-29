import AVFoundation
import DeviceDiscoveryUI
import Network
import SwiftUI
import _DeviceDiscoveryUI_SwiftUI

@main struct VideoVaultTV: App {
    @StateObject private var model = TVModel()
    @Environment(\.scenePhase) private var phase
    var body: some Scene {
        WindowGroup {
            Group { switch model.screen { case .pairing: PairView(); case .locked: LockView(); case .open: BrowseView() } }
                .environmentObject(model).fullScreenCover(item: $model.playing, onDismiss: { model.closePlayer() }) { p in PlayerView(playing: p).environmentObject(model) }
                .onAppear { Cover.install(); try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback); if Debug.env("VV_RESET") != nil { Store.reset() }; model.start() }
                .onChange(of: phase) { _, p in if p == .background { model.lock() } else if p == .active { model.resume() } }
        }
    }
}
struct PlayerView: View {
    @EnvironmentObject var model: TVModel
    @ObservedObject var playing: Playing
    var body: some View {
        PlayerScreen(playing: playing).ignoresSafeArea()
            .overlay { if let p = playing.problem { VStack(spacing: 30) { Text(p).multilineTextAlignment(.center); HStack(spacing: 30) { Button("Try Again") { playing.load(at: playing.time) }; Button("Close") { model.closePlayer() } } }.padding(60).background(.regularMaterial, in: .rect(cornerRadius: 30)).frame(maxWidth: 1000) } }
            .overlay(alignment: .top) { if let s = playing.reconnecting ? "Reconnecting to your Mac…" : playing.said { Text(s).padding(.horizontal, 36).padding(.vertical, 18).glassEffect().padding(.top, 60) } }
    }
}

struct PairView: View {
    @EnvironmentObject var model: TVModel
    @State private var typing = false
    @State private var code = ""
    var body: some View {
        if let j = model.joining {
            VStack(spacing: 40) { if let n = model.check { Text(n).font(.system(size: 110, weight: .bold, design: .rounded).monospacedDigit()) } else { ProgressView() }; Text(j).font(.title3).multilineTextAlignment(.center).frame(maxWidth: 1000); Button("Cancel") { model.pair() } }
        } else { HStack(spacing: 90) {
            if let c = model.code, let i = codeImage(LinkCode.text(c, "tv")) { Image(uiImage: i).interpolation(.none).resizable().frame(width: 460, height: 460).padding(30).background(.white, in: .rect(cornerRadius: 30)).accessibilityLabel("Pairing code") }
            VStack(alignment: .leading, spacing: 30) {
                Text("Pair This Apple TV").font(.title2.bold())
                Text("1. On your iPhone, open VideoVault. If it isn't paired yet, pair it with your Mac first.\n\n2. Choose Add Apple TV and scan this code.\n\n3. Keep this screen open until it finishes.").foregroundStyle(.secondary)
                Text("The Mac has to be on the same network, with its library unlocked.").font(.callout).foregroundStyle(.secondary)
                if let n = model.note { Text(n).foregroundStyle(.orange) }
                HStack(spacing: 24) { Button("New Code") { model.pair() }; Button("Type a Code Instead") { code = ""; typing = true } }
            }.frame(maxWidth: 800, alignment: .leading)
        }
        .alert("Type a Code", isPresented: $typing) { TextField("ABCD-EFGH-JKLM", text: $code).autocorrectionDisabled(); Button("Pair") { model.typed(code) }; Button("Cancel", role: .cancel) {} } message: { Text("On a device that's already paired, choose Devices › Add a Device. Or on the Mac that holds the library, choose Settings › Devices › Pair a Device. Type the code shown with the square one.") }
        }
    }
}

struct LockView: View {
    @EnvironmentObject var model: TVModel
    @Environment(\.devicePickerSupports) private var supports
    @State private var picking = false
    @State private var pin = ""
    @State private var entering = false
    @State private var error: String?
    @State private var unpairing = false
    @FocusState private var first: Bool
    private var canPick: Bool { supports(.applicationService(name: Nudge.service)) { .applicationService } }
    var body: some View {
        VStack(spacing: 36) {
            Image(systemName: "lock.fill").font(.system(size: 90)).foregroundStyle(.tint)
            Text("Unlock with Your iPhone").font(.title2.bold())
            Text(canPick ? "Open VideoVault on your iPhone, or send it a notification from here. Then confirm with Face ID." : "Open VideoVault on your iPhone, tap Unlock and confirm with Face ID.").foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 1100)
            if let n = error ?? model.note { Text(n).foregroundStyle(.orange).multilineTextAlignment(.center).frame(maxWidth: 1100) } else if model.isAsking { HStack(spacing: 20) { ProgressView(); Text("Waiting for your iPhone…").foregroundStyle(.secondary) } }
            HStack(spacing: 30) {
                Button { error = nil; if canPick { picking = true } else { model.ask() } } label: { Label(canPick ? "Notify My iPhone" : "Ask Again", systemImage: "iphone") }.focused($first)
                if model.takesPIN { Button("Use PIN") { error = nil; pin = ""; entering = true } }
                Button("Unpair…") { unpairing = true }
            }
        }
        .defaultFocus($first, true)
        .fullScreenCover(isPresented: $picking) { DevicePicker(.applicationService(name: Nudge.service)) { e in picking = false; model.nudge(e) } label: { Text("Unlock VideoVault") } fallback: { Text("Open VideoVault on your iPhone.") } parameters: { .applicationService } }
        .alert("Enter PIN", isPresented: $entering) { SecureField("PIN", text: $pin).keyboardType(.numberPad); Button("Unlock") { let p = pin; pin = ""; Task { error = await model.enter(pin: p) } }; Button("Cancel", role: .cancel) { pin = "" } }
        .confirmationDialog("Unpair this Apple TV?", isPresented: $unpairing) { Button("Unpair", role: .destructive) { model.unpair() }; Button("Cancel", role: .cancel) {} } message: { Text("It has to be paired again with your iPhone to connect. Also remove it in VideoVault on the Mac.") }
    }
}

struct BrowseView: View {
    @EnvironmentObject var model: TVModel
    @State private var path = NavigationPath()
    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if let l = model.library {
                    if l.videos.isEmpty { ContentUnavailableView("No Videos Yet", systemImage: "film.stack", description: Text("Import videos with VideoVault on your Mac.")) } else {
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 50) {
                                HStack { Text(appTitle).font(.title2.bold()).lineLimit(1).fixedSize(); Spacer(); if let n = model.note { Text(n).font(.callout).foregroundStyle(.orange).lineLimit(1) }; NavigationLink(value: "search") { Label("Search", systemImage: "magnifyingglass").labelStyle(.iconOnly) }; Button { model.hidesFinished.toggle() } label: { Label(model.hidesFinished ? "Show Finished" : "Hide Finished", systemImage: model.hidesFinished ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle") }; Button { model.used(); model.showsTitles.toggle() } label: { Label(model.showsTitles ? "Hide Thumbnails" : "Show Thumbnails", systemImage: Veil.symbol(model.showsTitles)) }; NavigationLink(value: "settings") { Label("Settings", systemImage: "gearshape").labelStyle(.iconOnly) }; Button { model.lock() } label: { Label("Lock", systemImage: "lock").labelStyle(.iconOnly) } }.focusSection()
                                ForEach(model.shelves) { s in Shelf(list: s) }
                                Playlists()
                            }.padding(.bottom, 60)
                        }.scrollClipDisabled()
                    }
                } else { VStack(spacing: 30) { ProgressView(); if let n = model.note { Text(n).foregroundStyle(.secondary) } } }
            }
            .navigationDestination(for: RemoteList.self) { GridView(list: $0) }.navigationDestination(for: RemoteVideo.self) { DetailView(id: $0.id) }.navigationDestination(for: String.self) { if $0 == "settings" { SettingsView() } else if $0 == "devices" { let d = DeviceDesk(model) { _ in nil }; DevicesView(desk: d, confirms: nil).task { await d.test() } } else { SearchView() } }
        }
        .onChange(of: model.library?.version, initial: true) { if let l = model.library, let n = Debug.env("VV_PLAY"), !tested { tested = true; if n == "browse" {} else if n == "detail" { path.append(l.videos[0]) } else if n == "devices" || n == "invite" { path.append("devices") } else if n == "settings" { path.append("settings") } else if n == "random" { model.randomPicture(l.videos[0]) } else if n != "browse" { model.play(l.videos[0], at: 0) } } }
    }
    @State private var tested = false
}
struct Shelf: View {
    @EnvironmentObject var model: TVModel
    let list: RemoteList
    var body: some View {
        let v = model.videos(list)
        VStack(alignment: .leading, spacing: 18) {
            Label(list.name, systemImage: list.symbol).font(.headline).foregroundStyle(.secondary)
            // Five full rows at most, so the playlists below stay in reach.
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 40, alignment: .top), count: 4), spacing: 50) {
                ForEach(v.prefix(v.count > 20 ? 19 : 20)) { Card(video: $0) }
                if v.count > 20, let list = model.list(list.id) { NavigationLink(value: list) { VStack { Image(systemName: "square.grid.2x2").font(.largeTitle); Text("See All \(list.videos.count)") }.frame(maxWidth: .infinity, maxHeight: .infinity).aspectRatio(16 / 9, contentMode: .fit) }.buttonStyle(.card) }
            }.padding(.vertical, 20)
        }.focusSection()
    }
}
struct SettingsView: View {
    @EnvironmentObject var model: TVModel
    @AppStorage(Veil.againKey) private var again = true
    var body: some View {
        Form {
            Section { Toggle(Veil.name, isOn: $model.showsTitles); Toggle("Hide After Unlocking", isOn: $again) } header: { Text("Thumbnails and Titles") } footer: { Text(again ? "They're hidden each time you open the library." : "They stay the way you left them, also after you open the library again.") }
            Section("Library") { Toggle("Hide Finished Videos", isOn: $model.hidesFinished); NavigationLink(value: "devices") { Label("Devices", systemImage: "laptopcomputer.and.iphone") } }
            Section("About") { LabeledContent("Version", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "") }
        }.navigationTitle("Settings").frame(maxWidth: 1200)
    }
}
/// Every list in full, by name.
struct Playlists: View {
    @EnvironmentObject var model: TVModel
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Label("Playlists", systemImage: "list.and.film").font(.headline).foregroundStyle(.secondary)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 40), count: 3), spacing: 30) { ForEach(model.lists) { l in NavigationLink(value: l) { HStack { Image(systemName: l.symbol).frame(width: 44); Text(l.name).lineLimit(1); Spacer(minLength: 12); Text("\(l.videos.count)").foregroundStyle(.secondary) }.font(.callout).padding(22) }.buttonStyle(.card) } }.padding(.vertical, 12)
        }.focusSection()
    }
}
struct GridView: View {
    @EnvironmentObject var model: TVModel
    let list: RemoteList
    var body: some View {
        let now = model.list(list.id)
        ScrollView { LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 40), count: 4), spacing: 50) { ForEach(now.map(model.videos) ?? []) { Card(video: $0) } }.padding(.vertical, 30) }.navigationTitle(list.name).scrollClipDisabled()
    }
}

struct SearchView: View {
    @EnvironmentObject var model: TVModel
    @State private var query = ""
    var body: some View {
        let q = query.trimmingCharacters(in: .whitespaces), v = (model.library?.videos ?? []).filter { v in q.isEmpty || v.title.localizedStandardContains(q) || v.tags.contains { $0.localizedStandardContains(q) } }
        ScrollView { if v.isEmpty { ContentUnavailableView("Nothing Found", systemImage: "magnifyingglass") } else { LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 40), count: 4), spacing: 50) { ForEach(v) { Card(video: $0) } }.padding(.vertical, 30) } }.scrollClipDisabled().searchable(text: $query, prompt: "Titles and tags")
    }
}

struct Card: View {
    @EnvironmentObject var model: TVModel
    let video: RemoteVideo
    @FocusState private var focused: Bool
    @State private var picture: UIImage?
    @State private var clip: Clip?
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            NavigationLink(value: video) {
                Color.clear.aspectRatio(16 / 9, contentMode: .fit).background(.quaternary)
                    .overlay { if let picture, model.showsTitles { Image(uiImage: picture).resizable().scaledToFill() } else { Image(systemName: "film").font(.largeTitle).foregroundStyle(.tertiary) } }
                    .overlay { if let clip, model.showsTitles { ClipView(clip: clip) } }.overlay { if model.making.contains(video.id) { ProgressView() } }
                    .overlay(alignment: .bottomTrailing) { Text(Duration.seconds(video.duration).formatted(.time(pattern: video.duration >= 3600 ? .hourMinuteSecond : .minuteSecond))).font(.caption2.monospacedDigit()).padding(.horizontal, 10).padding(.vertical, 3).background(.black.opacity(0.65), in: .capsule).foregroundStyle(.white).padding(10) }
                    .overlay(alignment: .bottomLeading) { if let p = video.position, video.duration > 0 { GeometryReader { g in Rectangle().fill(.tint).frame(width: g.size.width * p / video.duration, height: 6).frame(maxHeight: .infinity, alignment: .bottom) } } }
                    .clipped().opacity(video.available ? 1 : 0.4)
            }.buttonStyle(.card).focused($focused).onPlayPauseCommand { model.play(video, at: nil) }.accessibilityLabel(model.showsTitles ? video.title : "Hidden title")
                .contextMenu { Button("New Random Thumbnail", systemImage: "photo") { model.randomPicture(video) }.disabled(!video.available || !model.showsTitles) }
            HStack(spacing: 8) { WatchMark(position: video.position, played: video.played, finished: video.finished, size: 22); VideoTitle(video.title, shown: model.showsTitles).lineLimit(1); Spacer(minLength: 0); if video.rating > 0 { Label("\(video.rating)", systemImage: "star.fill").foregroundStyle(.yellow) } }.font(.caption).foregroundStyle(focused ? .primary : .secondary)
        }
        .task(id: [video.poster?.uuidString, model.showsTitles ? "1" : "0"]) { guard model.showsTitles else { picture = nil; return }; if let p = await model.art.picture(video, model) { picture = p } }
        .task(id: [focused ? "1" : "0", model.showsTitles ? "1" : "0", video.clip?.uuidString]) {
            clip = nil; guard focused else { return }; model.used()
            guard model.showsTitles, video.clip != nil, video.playsClip ?? model.library?.playClips ?? true, video.available, model.playing == nil, let l = model.link else { return }
            try? await Task.sleep(for: .milliseconds(700)); guard !Task.isCancelled, let d = try? await l.data(model.path("clip/\(video.id)")), !Task.isCancelled else { return }; clip = Clip(d); Debug.log("CLIP \(d.count)")
        }
        .onDisappear { clip = nil }
    }
}
struct DetailView: View {
    /// HDR needs the TV to change modes, which tvOS only allows with this setting on.
    private var needsMatching: Bool { AVPlayer.eligibleForHDRPlayback && UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.windows.first }.first?.avDisplayManager.isDisplayCriteriaMatchingEnabled == false }
    @EnvironmentObject var model: TVModel
    let id: UUID
    @State private var picture: UIImage?
    var body: some View {
        if let v = model.video(id) {
            HStack(alignment: .top, spacing: 70) {
                Color.clear.aspectRatio(16 / 9, contentMode: .fit).background(.quaternary).overlay { if let picture, model.showsTitles { Image(uiImage: picture).resizable().scaledToFill() } else { Image(systemName: "film").font(.system(size: 90)).foregroundStyle(.tertiary) } }.clipShape(.rect(cornerRadius: 24)).frame(width: 860)
                VStack(alignment: .leading, spacing: 28) {
                    VideoTitle(v.title, shown: model.showsTitles).font(.title2.bold()).lineLimit(3)
                    Text([Duration.seconds(v.duration).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .abbreviated, maximumUnitCount: 2)), v.summary].joined(separator: " · ")).foregroundStyle(.secondary)
                    if !v.tags.isEmpty, model.showsTitles { Text(v.tags.joined(separator: ", ")).font(.callout).foregroundStyle(.secondary) }
                    if !v.available { Label("The drive it's on isn't connected to the Mac.", systemImage: "externaldrive.badge.xmark").foregroundStyle(.orange) }
                    if v.hdr, needsMatching { Label("This plays without HDR. To get HDR, open Settings › Video and Audio › Match Content on this Apple TV and turn on Match Dynamic Range.", systemImage: "info.circle").font(.callout).foregroundStyle(.secondary) }
                    HStack(spacing: 24) {
                        Button { model.play(v, at: nil) } label: { Label(v.position.map { "Resume at " + Duration.seconds($0).formatted(.time(pattern: v.duration >= 3600 ? .hourMinuteSecond : .minuteSecond)) } ?? "Play", systemImage: "play.fill") }
                        if v.position != nil { Button { model.play(v, at: 0) } label: { Label("Start Over", systemImage: "arrow.counterclockwise") } }
                    }.disabled(!v.available)
                    HStack(spacing: 6) { ForEach(1...5, id: \.self) { n in Button { model.used(); model.rate(v, n == v.rating ? 0 : n) } label: { Image(systemName: n <= v.rating ? "star.fill" : "star").foregroundStyle(n <= v.rating ? .yellow : .secondary) }.buttonStyle(.borderless).accessibilityLabel("\(n) \(n == 1 ? "star" : "stars")") } }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.task(id: [v.poster?.uuidString, model.showsTitles ? "1" : "0"]) { picture = !model.showsTitles ? nil : await model.art.picture(v, model) }
        }
    }
}
