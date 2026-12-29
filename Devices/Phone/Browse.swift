import SwiftUI

private func clock(_ s: Double, _ of: Double) -> String { Duration.seconds(s).formatted(.time(pattern: of >= 3600 ? .hourMinuteSecond : .minuteSecond)) }

private extension View {
    @ViewBuilder func wideSidebar() -> some View {
        #if os(visionOS)
        navigationSplitViewColumnWidth(400)
        #else
        self
        #endif
    }
    @ViewBuilder func playGlass() -> some View {
        #if os(visionOS)
        glassBackgroundEffect(in: .circle)
        #else
        glassEffect(.regular.interactive(), in: .circle)
        #endif
    }
}

/// Rows of videos on an iPhone, a sidebar of playlists on an iPad.
struct BrowseView: View {
    @EnvironmentObject var model: PhoneModel
    @Environment(\.horizontalSizeClass) private var size
    @State private var path = NavigationPath()
    @State private var chosen: String? = "all"
    @State private var query = ""
    @State private var settings = false
    var body: some View {
        Group {
            if size == .regular {
                NavigationSplitView {
                    List(selection: $chosen) { ForEach(model.lists) { l in Label(l.name, systemImage: l.symbol).badge(l.videos.count).tag(l.id) } }.navigationTitle(appTitle).wideSidebar()
                } detail: { NavigationStack(path: $path) { detail.toolbar { filter; bar }.navigationDestination(for: RemoteVideo.self) { DetailView(id: $0.id).toolbar { ends } } } }
                .onChange(of: chosen) { path = NavigationPath() }.onChange(of: model.showsTitles) { if chosen.flatMap(model.list) == nil { chosen = "all" } }
            } else {
                NavigationStack(path: $path) {
                    home.navigationTitle(appTitle).toolbar { filter; bar }.searchable(text: $query, prompt: "Titles and tags")
                        .navigationDestination(for: RemoteList.self) { VideoGrid(list: $0).navigationTitle(model.list($0.id)?.name ?? "").toolbar { ends } }
                        .navigationDestination(for: RemoteVideo.self) { DetailView(id: $0.id) }
                }
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) { Requests() }
        .sheet(isPresented: $settings) { SettingsView() }
        #if DEBUG
        .sheet(isPresented: $managing) { NavigationStack { let d = DeviceDesk(model) { try await $1 ? Adding.confirmed($0) : FaceKeys.confirmed($0) }; DevicesView(desk: d, confirms: Biometry.name).navigationTitle("Devices").task { await d.test() } } }
        #endif
        .onChange(of: model.library?.version, initial: true) {
            guard let l = model.library else { return }; if !l.lists.contains(where: { $0.id == chosen }) { chosen = "all" }
            guard let n = Debug.env("VV_PLAY"), !tested, let v = l.videos.first else { return }; tested = true
            switch n { case "browse": break; case "devices", "invite": managing = true; case "random": model.randomPicture(v); case "detail": path.append(v); case "settings": settings = true; case "list": if let x = l.lists.first(where: { $0.id == "all" }) { path.append(x) }; default: model.play(v, at: 0) }
        }
    }
    @State private var tested = false
    @State private var managing = false
    /// All beside the videos where there's a sidebar, so the sidebar's title keeps room for the version.
    @ToolbarContentBuilder private var filter: some ToolbarContent {
        ToolbarItem { Menu("Filter", systemImage: model.hidesFinished ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle") { Toggle("Hide Finished Videos", isOn: $model.hidesFinished) } }
    }
    @ToolbarContentBuilder private var bar: some ToolbarContent {
        ToolbarItem { Button("Lock", systemImage: "lock") { model.lock() } }; ends
    }
    @ToolbarContentBuilder private var ends: some ToolbarContent {
        ToolbarItem { Button(model.showsTitles ? "Hide Thumbnails and Titles" : Veil.name, systemImage: Veil.symbol(model.showsTitles)) { model.used(); model.showsTitles.toggle() } }
        ToolbarItem { Button("Settings", systemImage: "gearshape") { settings = true } }
    }
    private var found: [RemoteVideo] { let q = query.trimmingCharacters(in: .whitespaces); return (model.library?.videos ?? []).filter { v in v.title.localizedStandardContains(q) || v.tags.contains { $0.localizedStandardContains(q) } } }
    @ViewBuilder private var detail: some View {
        if let l = model.library {
            if l.videos.isEmpty { Empty() } else { VideoGrid(list: query.isEmpty ? chosen.flatMap(model.list) : nil, found: query.isEmpty ? nil : found).navigationTitle(query.isEmpty ? l.lists.first { $0.id == chosen }?.name ?? "" : "Search").searchable(text: $query, prompt: "Titles and tags") }
        } else { Loading() }
    }
    @ViewBuilder private var home: some View {
        if let l = model.library {
            if l.videos.isEmpty { Empty() } else if !query.isEmpty { VideoGrid(list: nil, found: found) } else {
                ScrollView { LazyVStack(alignment: .leading, spacing: 28) { ForEach(model.shelves) { Shelf(list: $0) }; Playlists() }.padding(.vertical, 12) }.refreshable { await model.refresh() }
            }
        } else { Loading() }
    }
    private struct Empty: View { var body: some View { ContentUnavailableView("No Videos Yet", systemImage: "film.stack", description: Text("Import videos with VideoVault on your Mac.")) } }
    private struct Loading: View { @EnvironmentObject var model: PhoneModel; var body: some View { VStack(spacing: 16) { ProgressView(); if let n = model.note { Text(n).foregroundStyle(.secondary).multilineTextAlignment(.center) } }.padding().frame(maxWidth: .infinity, maxHeight: .infinity) } }
}

struct Shelf: View {
    @EnvironmentObject var model: PhoneModel
    let list: RemoteList
    var body: some View {
        let v = model.videos(list), all = model.list(list.id) ?? list
        VStack(alignment: .leading, spacing: 10) {
            NavigationLink(value: all) { HStack(spacing: 6) { Label(list.name, systemImage: list.symbol).font(.headline); Spacer(); Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(.tertiary) }.contentShape(.rect) }.buttonStyle(.plain).padding(.horizontal, 16)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: Biometry.cardWidth, maximum: 300), spacing: 14, alignment: .top)], alignment: .leading, spacing: 20) { ForEach(v.prefix(20)) { Card(video: $0) } }.padding(.horizontal, 16)
            if v.count > 20 { NavigationLink(value: all) { Text("See All \(all.videos.count)").frame(maxWidth: .infinity) }.buttonStyle(.bordered).padding(.horizontal, 16).padding(.top, 6) }
        }
    }
}
/// Every list in full, by name.
struct Playlists: View {
    @EnvironmentObject var model: PhoneModel
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Playlists").font(.headline).padding(.bottom, 6)
            ForEach(model.lists) { l in NavigationLink(value: l) { HStack(spacing: 12) { Image(systemName: l.symbol).foregroundStyle(.tint).frame(width: 26); Text(l.name); Spacer(); Text("\(l.videos.count)").foregroundStyle(.secondary); Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(.tertiary) }.padding(.vertical, 12).contentShape(.rect) }.buttonStyle(.plain); Divider().padding(.leading, 38) }
        }.padding(.horizontal, 16)
    }
}
struct VideoGrid: View {
    @EnvironmentObject var model: PhoneModel
    let list: RemoteList?; var found: [RemoteVideo]?
    var body: some View {
        // The list as it is now, not as it was when it was opened.
        let v = found ?? list.flatMap { model.list($0.id) }.map(model.videos) ?? []
        if v.isEmpty { ContentUnavailableView(found == nil ? "No Videos Here" : "Nothing Found", systemImage: found == nil ? "film.stack" : "magnifyingglass", description: found == nil && model.hidesFinished ? Text("Finished videos are hidden.") : nil) } else {
            ScrollView { LazyVGrid(columns: [GridItem(.adaptive(minimum: Biometry.cardWidth, maximum: 300), spacing: 14)], alignment: .leading, spacing: 20) { ForEach(v) { Card(video: $0) } }.padding(16) }.refreshable { await model.refresh() }
        }
    }
}

struct Poster: View {
    @EnvironmentObject var model: PhoneModel
    let video: RemoteVideo
    @State private var picture: UIImage?
    var body: some View {
        Color.clear.aspectRatio(16 / 9, contentMode: .fit).background(.quaternary)
            .overlay { if let picture, model.showsTitles { Image(uiImage: picture).resizable().scaledToFill() } else { Image(systemName: "film").font(.title).foregroundStyle(.tertiary) } }.clipped()
            .task(id: [video.poster?.uuidString, model.showsTitles ? "1" : "0"]) { guard model.showsTitles else { picture = nil; return }; if let p = await model.art.picture(video, model) { picture = p } }
    }
}
/// The clip, when the video has one that plays; otherwise its picture.
struct ClipPreview: View {
    let video: RemoteVideo, model: PhoneModel
    @State private var clip: Clip?
    var body: some View {
        Poster(video: video).environmentObject(model).overlay { if let clip, model.showsTitles { ClipView(clip: clip) } }.frame(width: 340)
            .task { guard model.showsTitles, video.clip != nil, video.playsClip ?? model.library?.playClips ?? true, video.available, let l = model.link, let d = try? await l.data(model.path("clip/\(video.id)")), !Task.isCancelled else { return }; clip = Clip(d); Debug.log("CLIP \(d.count)") }
    }
}
struct Card: View {
    @EnvironmentObject var model: PhoneModel
    let video: RemoteVideo
    var body: some View {
        NavigationLink(value: video) {
            VStack(alignment: .leading, spacing: 6) {
                Poster(video: video)
                    .overlay { if model.making.contains(video.id) { ProgressView().padding(10).background(.regularMaterial, in: .circle) } }
                    .overlay(alignment: .bottomTrailing) { Text(clock(video.duration, video.duration)).font(.caption2.monospacedDigit()).padding(.horizontal, 6).padding(.vertical, 2).background(.black.opacity(0.65), in: .capsule).foregroundStyle(.white).padding(6) }
                    .overlay(alignment: .bottomLeading) { if let p = video.position, video.duration > 0 { GeometryReader { g in Rectangle().fill(.tint).frame(width: g.size.width * p / video.duration, height: 3).frame(maxHeight: .infinity, alignment: .bottom) } } }
                    .clipShape(.rect(cornerRadius: 12)).hoverEffect().opacity(video.available ? 1 : 0.4)
                HStack(spacing: 5) { WatchMark(position: video.position, played: video.played, finished: video.finished, size: 12); VideoTitle(video.title, shown: model.showsTitles).lineLimit(1); Spacer(minLength: 0); if video.rating > 0 { Label("\(video.rating)", systemImage: "star.fill").labelStyle(.titleAndIcon).foregroundStyle(.yellow) } }.font(.caption)
            }.contentShape(.rect)
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button(video.position == nil ? "Play" : "Resume", systemImage: "play.fill") { model.play(video, at: nil) }.disabled(!video.available)
            if video.position != nil { Button("Start Over", systemImage: "arrow.counterclockwise") { model.play(video, at: 0) }.disabled(!video.available) }
            Menu("Rating", systemImage: "star") { ForEach([5, 4, 3, 2, 1, 0], id: \.self) { n in Toggle(n == 0 ? "None" : String(repeating: "★", count: n), isOn: Binding(get: { video.rating == n }, set: { _ in model.rate(video, n) })) } }
            Button("New Random Thumbnail", systemImage: "photo.on.rectangle.angled") { model.randomPicture(video) }.disabled(!video.available || !model.showsTitles)
        } preview: { ClipPreview(video: video, model: model) }
    }
}

struct DetailView: View {
    @EnvironmentObject var model: PhoneModel
    let id: UUID
    var body: some View {
        if let v = model.video(id) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Button { model.play(v, at: nil) } label: { Poster(video: v).clipShape(.rect(cornerRadius: 18)).overlay { Image(systemName: "play.fill").font(.title).foregroundStyle(.white).padding(22).playGlass() } }.buttonStyle(.plain).disabled(!v.available).accessibilityLabel("Play")
                    VideoTitle(v.title, shown: model.showsTitles).font(.title2.bold())
                    Text([Duration.seconds(v.duration).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .abbreviated, maximumUnitCount: 2)), v.summary].filter { !$0.isEmpty }.joined(separator: " · ")).foregroundStyle(.secondary)
                    if !v.available { Label("The drive it's on isn't connected to the Mac.", systemImage: "externaldrive.badge.xmark").foregroundStyle(.orange) }
                    HStack(spacing: 12) {
                        Button { model.play(v, at: nil) } label: { Label(v.position.map { "Resume at " + clock($0, v.duration) } ?? "Play", systemImage: "play.fill").frame(maxWidth: .infinity) }.buttonStyle(.borderedProminent)
                        if v.position != nil { Button { model.play(v, at: 0) } label: { Label("Start Over", systemImage: "arrow.counterclockwise").frame(maxWidth: .infinity) }.buttonStyle(.bordered) }
                    }.controlSize(.large).disabled(!v.available)
                    HStack(spacing: 10) { ForEach(1...5, id: \.self) { n in Button { model.used(); model.rate(v, n == v.rating ? 0 : n) } label: { Image(systemName: n <= v.rating ? "star.fill" : "star").font(.title2).foregroundStyle(n <= v.rating ? .yellow : .secondary).frame(width: 40, height: 44) }.buttonStyle(.plain).accessibilityLabel("\(n) \(n == 1 ? "star" : "stars")") } }
                    if !v.tags.isEmpty, model.showsTitles { Text(v.tags.joined(separator: ", ")).foregroundStyle(.secondary) }
                    if let n = model.note { Text(n).foregroundStyle(.orange) }
                }.padding(20).frame(maxWidth: 760).frame(maxWidth: .infinity)
            }.navigationBarTitleDisplayMode(.inline)
        } else { ContentUnavailableView("Not in the Library", systemImage: "film") }
    }
}
