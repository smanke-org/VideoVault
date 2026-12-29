import MacClient
import SwiftUI
import VaultCore

struct RootView: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        Group {
            if AppSettings.shared.playsFromMac { PlayFromMac.view { AppSettings.shared.playsFromMac = false } } else if model.isCovered { LockedView() } else {
                switch model.library.state {
                case .none: WelcomeView(moved: false)
                case .moved: WelcomeView(moved: true)
                case .locked: LockedView()
                case .needsNewPasswords: AfterEmergencyView()
                case .open:
                    ZStack {
                        LibraryView().opacity(model.player == nil ? 1 : 0).disabled(model.player != nil).accessibilityHidden(model.player != nil)
                        if let p = model.player { PlayerView(player: p).id(ObjectIdentifier(p)) } else if model.opening { ProgressView().controlSize(.large) }
                    }
                }
            }
        }
        .frame(minWidth: 576, minHeight: 324)
        .alert("VideoVault", isPresented: Binding(get: { model.problem != nil }, set: { if !$0 { model.problem = nil } })) { Button("OK") {} } message: { Text(model.problem ?? "") }
    }
}

extension Video {
    var picture: Track? { tracks.first { $0.kind == .video } }
    var resolution: String {
        guard let t = picture else { return "—" }
        let n = t.width > 3000 || t.height > 1600 ? "4K" : t.width > 1700 || t.height > 1000 ? "1080p" : t.width > 1100 || t.height > 700 ? "720p" : "\(t.height)p"
        return n + (t.dolbyVision > 0 ? " Dolby Vision" : t.hdr == 1 ? " HDR10" : t.hdr == 2 ? " HLG" : "")
    }
    var soundName: String { let a = tracks.filter { $0.kind == .audio }; guard let f = a.first(where: \.isDefault) ?? a.first else { return "None" }
        let names = ["truehd": "TrueHD", "dts": f.profile.contains("DTS") ? f.profile : "DTS", "eac3": "Dolby Digital Plus", "ac3": "Dolby Digital", "aac": "AAC", "flac": "FLAC", "opus": "Opus", "mp3": "MP3", "vorbis": "Vorbis", "wmav1": "WMA", "wmav2": "WMA", "wmapro": "WMA Pro"]
        let ch = [1: "mono", 2: "stereo", 6: "5.1", 8: "7.1"][f.channels] ?? "\(f.channels) ch"; return "\(names[f.codec] ?? (f.codec.hasPrefix("pcm_") ? "PCM" : nil) ?? f.codec.uppercased()) \(ch)" + (a.count > 1 ? " +\(a.count - 1)" : "") }
    var length: String { Duration.seconds(duration).formatted(.time(pattern: duration >= 3600 ? .hourMinuteSecond : .minuteSecond)) }
}

struct LibraryView: View {
    @EnvironmentObject var model: AppModel
    @Bindable private var settings = AppSettings.shared
    @State private var order = [KeyPathComparator(\Video.added, order: .reverse)]
    @State private var search = ""
    @State private var renaming: Video?
    @State private var newTitle = ""
    @State private var newTag = ""
    @State private var deleting: Set<UUID> = []
    @State private var moving: String?
    @State private var targeted = false

    private var shown: [Video] {
        let list = visible(model.sidebar ?? .all, all: !search.isEmpty)   // searching finds hidden ones too
        return (search.isEmpty ? list : list.filter { $0.title.localizedStandardContains(search) || $0.tags.contains { $0.localizedStandardContains(search) } }).sorted(using: order)
    }
    private func visible(_ s: SmartList, all: Bool = false) -> [Video] { let l = model.library.list(s); return settings.hideFinished && !all ? l.filter { !$0.isFinished } : l }
    private func row(_ name: String, _ symbol: String, _ s: SmartList) -> some View { Label(name, systemImage: symbol).badge(visible(s).count).tag(s) }

    var body: some View {
        NavigationSplitView {
            List(selection: $model.sidebar) {
                Section("Library") {
                    row("All Videos", "film.stack", .all); row("Continue Watching", "play.circle", .continueWatching); row("Unwatched", "circle", .unwatched); row("Recently Played", "clock", .recentlyPlayed)
                }
                Section("Added") { row("Last Import", "square.and.arrow.down", .lastImport); row("Last 30 Days", "calendar", .days(30)); row("Last 90 Days", "calendar", .days(90)) }
                Section("Rating") { ForEach([5, 4, 3, 2, 1], id: \.self) { n in row(n == 1 ? "1 Star" : "\(n) Stars", "star.fill", .stars(n)) }; row("Unrated", "star", .unrated) }
                if !model.library.tags.isEmpty, settings.showTitles { Section("Tags") { ForEach(model.library.tags, id: \.self) { row($0, "tag", .tag($0)) } } }
                Section("Storage") { ForEach(model.library.locations) { l in LocationLabel(location: l).tag(SmartList.location(l.id)) } }
            }.navigationSplitViewColumnWidth(min: 190, ideal: 220)
        } detail: {
            VStack(spacing: 0) {
                if let p = model.library.saveProblem { Notice(text: "Changes aren't being saved: \(p)").padding(8) }
                if let moving { HStack { ProgressView().controlSize(.small); Text(moving) }.padding(8) }
                if settings.showGrid { grid } else { table }
                if !model.queue.items.isEmpty { Divider(); ImportPanel() }
            }
            .dropDestination(for: URL.self) { urls, _ in model.importFiles(urls); return true } isTargeted: { targeted = $0 }
            .overlay { if targeted { RoundedRectangle(cornerRadius: 10).strokeBorder(.tint, lineWidth: 3).padding(4).allowsHitTesting(false) } }
            .overlay { if shown.isEmpty { empty } }
            .inspector(isPresented: $model.showInfo) { InfoPanel().inspectorColumnWidth(min: 230, ideal: 270, max: 380) }
        }
        .searchable(text: $search, prompt: "Search titles and tags")
        .onChange(of: settings.showTitles) { if !settings.showTitles, case .tag = model.sidebar { model.sidebar = .all } }
        .onChange(of: settings.hideFinished) { model.selection = [] }   // nothing hidden stays selected
        .toolbar {
            ToolbarItem { Picker("View", selection: $settings.showGrid) { Label("Grid", systemImage: "square.grid.2x2").tag(true); Label("List", systemImage: "list.bullet").tag(false) }.pickerStyle(.segmented) }
            ToolbarItem { Toggle(isOn: $settings.hideFinished) { Label("Hide Finished Videos", systemImage: "line.3.horizontal.decrease.circle") }.help("Hide videos you've played to the end") }
            if settings.showGrid { ToolbarItem { Menu { sortMenu } label: { Label("Sort", systemImage: "arrow.up.arrow.down") }.help("Sort") } }
            ToolbarItem { Button { model.chooseFiles() } label: { Label("Import", systemImage: "plus") }.help("Import videos or folders (⌘O)") }
            ToolbarItem { Button { model.lock() } label: { Label("Lock", systemImage: "lock") }.help("Lock the library (⌃⌘L)") }
            ToolbarItem { Button { model.showInfo.toggle() } label: { Label("Info", systemImage: "info.circle") }.help("Show information (⌘I)") }
            ToolbarItem { Toggle(isOn: $settings.showTitles) { Label(Veil.name, systemImage: Veil.symbol(settings.showTitles)) }.help(settings.showTitles ? "Hide thumbnails and titles" : "Show thumbnails and titles") }
            ToolbarItem { Button { SettingsWindow.shared.show() } label: { Label("Settings", systemImage: "gearshape") }.help("Settings (⌘,)") }
        }
        .alert("Rename Video", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) { TextField("Title", text: $newTitle).autocorrectionDisabled(); Button("Cancel", role: .cancel) {}; Button("Rename") { if let v = renaming { let t = newTitle; model.attempt { try model.library.rename(v.id, to: t) } } } }
        .alert("Add Tag", isPresented: $model.editingTags) { TextField("Tag", text: $newTag).autocorrectionDisabled(); Button("Cancel", role: .cancel) { newTag = "" }; Button("Add") { let t = newTag, s = model.selection; newTag = ""; model.attempt { try model.library.addTag(s, t) } } }
        .confirmationDialog(deleting.count == 1 && !settings.showTitles ? "Delete this video?" : deleting.count == 1 ? "Delete “\(model.library.videos.first { deleting.contains($0.id) }?.title ?? "")”?" : "Delete \(deleting.count) videos?", isPresented: Binding(get: { !deleting.isEmpty }, set: { if !$0 { deleting = [] } })) {
            Button("Delete", role: .destructive) { let d = deleting; model.selection.subtract(d); model.attempt { try await model.library.delete(d) } }; Button("Cancel", role: .cancel) {}
        } message: { Text("This can't be undone. The library's copy is removed for good, and from the backup the next time it runs. It doesn't go to the Trash. Your original file isn't touched.") }
    }
    @ViewBuilder private var empty: some View {
        if model.library.videos.isEmpty { ContentUnavailableView("No Videos Yet", systemImage: "film.stack", description: Text("Drag videos or folders here, or click the plus button.")) } else if !search.isEmpty { ContentUnavailableView.search(text: search) } else { ContentUnavailableView("Nothing Here", systemImage: "film.stack", description: settings.hideFinished ? Text("Finished videos are hidden.") : nil) }
    }
    @ViewBuilder private var sortMenu: some View {
        let options: [(String, KeyPathComparator<Video>)] = [("Newest First", .init(\.added, order: .reverse)), ("Oldest First", .init(\.added)), ("Title", .init(\.title, comparator: .localizedStandard)), ("Longest First", .init(\.duration, order: .reverse)), ("Highest Rated First", .init(\.rating, order: .reverse)), ("Largest First", .init(\.sizeOnDisk, order: .reverse))]
        ForEach(options, id: \.0) { o in Button { order = [o.1] } label: { if order.first == o.1 { Label(o.0, systemImage: "checkmark") } else { Text(o.0) } } }
    }
    private var grid: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 190, maximum: 300), spacing: 16)], spacing: 20) {
                ForEach(shown) { v in
                    let picked = model.selection.contains(v.id)
                    VideoCell(video: v, picked: picked)
                        .onTapGesture(count: 2) { model.selection = [v.id]; model.open(v.id) }
                        .simultaneousGesture(TapGesture().onEnded { if NSEvent.modifierFlags.contains(.command) { model.selection.formSymmetricDifference([v.id]) } else { model.selection = [v.id] } })
                        .contextMenu { actions(picked ? model.selection : [v.id]) }
                        .accessibilityElement(children: .combine).accessibilityAddTraits(picked ? [.isButton, .isSelected] : .isButton).accessibilityAction { model.open(v.id) }
                }
            }.padding(20)
        }
        .background { Color.clear.contentShape(.rect).onTapGesture { model.selection = [] } }
        .onDeleteCommand { if moving == nil { deleting = model.selection } }
    }
    private var table: some View {
        Table(shown, selection: $model.selection, sortOrder: $order) {
            TableColumn("Title", value: \.title) { v in HStack { WatchMark(position: v.position, played: v.played, finished: v.isFinished, size: 12); VideoTitle(v.title, shown: settings.showTitles).lineLimit(1); if !model.library.isAvailable(v) { Image(systemName: "externaldrive.badge.xmark").foregroundStyle(.secondary).help("Its storage isn't connected") } }.opacity(model.library.isAvailable(v) ? 1 : 0.5) }.width(min: 160, ideal: 280)
            TableColumn("Rating", value: \.rating) { v in Stars(rating: v.rating) { n in model.attempt { try model.library.rate([v.id], n) } } }.width(min: 80, ideal: 86)
            TableColumn("Length", value: \.duration) { Text($0.length).monospacedDigit() }.width(min: 60, ideal: 70)
            TableColumn("Picture") { Text($0.resolution) }.width(min: 60, ideal: 90)
            TableColumn("Sound") { Text($0.soundName) }.width(min: 70, ideal: 120)
            TableColumn("Size", value: \.sizeOnDisk) { Text($0.sizeOnDisk.formatted(.byteCount(style: .file))).monospacedDigit() }.width(min: 60, ideal: 80)
            TableColumn("Added", value: \.added) { Text($0.added.formatted(date: .abbreviated, time: .shortened)) }.width(min: 90, ideal: 150)
        }
        .contextMenu(forSelectionType: UUID.self) { actions($0) } primaryAction: { ids in if let id = ids.first, ids.count == 1 { model.open(id) } }
        .onDeleteCommand { if moving == nil { deleting = model.selection } }
    }
    @ViewBuilder private func actions(_ ids: Set<UUID>) -> some View {
        let picked = model.library.videos.filter { ids.contains($0.id) }
        if let v = picked.first {
            if picked.count == 1 {
                Button(v.position == nil ? "Play" : "Resume") { model.open(v.id) }.disabled(!model.library.isAvailable(v)); if v.position != nil { Button("Play from Beginning") { model.open(v.id, at: 0) }.disabled(!model.library.isAvailable(v)) }
                Divider(); if settings.showTitles { Button("Rename…") { newTitle = v.title; renaming = v } }
            }
            Menu("Rating") { ForEach([5, 4, 3, 2, 1, 0], id: \.self) { n in Button(n == 0 ? "None" : String(repeating: "★", count: n)) { model.attempt { try model.library.rate(ids, n) } } } }
            Button("Add Tag…") { model.selection = ids; model.editingTags = true }
            Button("New Random Thumbnail") { model.remakeArt(ids, random: true) }.disabled(!settings.showTitles || !picked.contains(where: model.library.isAvailable))
            Menu("Thumbnail") {
                Button("Same as Settings") { model.attempt { try model.library.setArt(ids, nil) } }; Button("Picture Only") { model.attempt { try model.library.setArt(ids, .image) } }; Button("Play Clip When Pointing") { model.attempt { try model.library.setArt(ids, .clip) } }
                Divider(); Button("Choose Again Automatically") { model.remakeArt(ids) }
            }
            let need = picked.filter(\.needsSound)
            if !need.isEmpty { if need.allSatisfy(\.wantsSound) { Button("Remove Converted Audio") { model.setSound(ids, false) } } else { Button("Convert Audio for Devices") { model.setSound(ids, true) } } }
            if !picked.allSatisfy(\.isFinished) { Button("Mark as Watched") { model.attempt { try model.library.setPlayed(ids, true) } } }
            if picked.contains(where: \.played) { Button("Mark as Unwatched") { model.attempt { try model.library.setPlayed(ids, false) } } }
            Button("Clear Play History") { model.attempt { try model.library.clearHistory(ids) } }
            let places = model.library.locations.filter { l in model.library.status[l.id] == .connected && picked.contains { $0.location != l.id } }
            if !places.isEmpty { Menu("Move to") { ForEach(places) { l in Button(l.name) { move(ids, l) } } }.disabled(moving != nil || model.queue.isBusy || model.library.backupProgress != nil) }
            Divider(); Button("Delete…", role: .destructive) { deleting = ids }.disabled(moving != nil)
        }
    }
    private func move(_ ids: Set<UUID>, _ l: Location) {
        moving = "Moving to “\(l.name)”…"
        model.attempt { defer { moving = nil }; try await model.library.move(ids, to: l.id) { n, all in moving = n < all ? "Moving \(n + 1) of \(all) to “\(l.name)”…" : nil } }
    }
}

struct Stars: View {
    let rating: Int, set: (Int) -> Void
    @State private var over: Int?
    var body: some View {
        HStack(spacing: 2) { ForEach(1...5, id: \.self) { n in
            Image(systemName: n <= (over ?? rating) ? "star.fill" : "star").font(.caption).foregroundStyle(n <= (over ?? rating) ? AnyShapeStyle(.yellow) : AnyShapeStyle(.secondary))
                .contentShape(.rect).onHover { over = $0 ? n : nil }.onTapGesture { set(n == rating ? 0 : n) }
        } }.accessibilityElement().accessibilityLabel("Rating").accessibilityValue(rating == 0 ? "None" : "\(rating) of 5").accessibilityAdjustableAction { set(max(0, min(5, rating + ($0 == .increment ? 1 : -1)))) }
    }
}

struct LayerView: NSViewRepresentable {
    let layer: CALayer; var rotation = 0
    final class Box: NSView {
        let shown: CALayer; let rotation: Int
        init(_ l: CALayer, _ r: Int) { shown = l; rotation = r; super.init(frame: .zero); wantsLayer = true; layer = CALayer(); layer?.masksToBounds = true; layer?.addSublayer(l) }
        required init?(coder: NSCoder) { fatalError() }
        override func layout() {
            super.layout(); CATransaction.begin(); CATransaction.setDisableActions(true); shown.transform = CATransform3DIdentity
            shown.bounds = CGRect(origin: .zero, size: rotation % 180 == 0 ? bounds.size : CGSize(width: bounds.height, height: bounds.width)); shown.position = CGPoint(x: bounds.midX, y: bounds.midY); shown.transform = CATransform3DMakeRotation(-CGFloat(rotation) * .pi / 180, 0, 0, 1); CATransaction.commit()
        }
    }
    func makeNSView(context: Context) -> Box { Box(layer, rotation) }
    func updateNSView(_ v: Box, context: Context) {}
}

struct VideoCell: View {
    @EnvironmentObject var model: AppModel
    @Bindable private var settings = AppSettings.shared
    let video: Video
    let picked: Bool
    @State private var picture: CGImage?
    @State private var clip: ClipPlayer?
    @State private var pointing = false

    var body: some View {
        let here = model.library.isAvailable(video)
        VStack(alignment: .leading, spacing: 6) {
            Color.clear.aspectRatio(16 / 9, contentMode: .fit)
                .background { Rectangle().fill(.quaternary) }
                .overlay { if let picture, settings.showTitles { Image(decorative: picture, scale: 1).resizable().scaledToFill() } else { Image(systemName: "film").font(.largeTitle).foregroundStyle(.tertiary) } }
                .overlay { if let clip, settings.showTitles { LayerView(layer: clip.layer) } }.overlay { if model.making.contains(video.id) { ProgressView().padding(10).background(.regularMaterial, in: .circle) } }
                .overlay(alignment: .bottomTrailing) { Text(video.length).font(.caption.monospacedDigit()).padding(.horizontal, 6).padding(.vertical, 2).background(.black.opacity(0.65), in: .capsule).foregroundStyle(.white).padding(6) }
                .overlay(alignment: .bottom) { if let p = video.position, video.duration > 0 { GeometryReader { g in Rectangle().fill(.tint).frame(width: g.size.width * p / video.duration, height: 3).frame(maxHeight: .infinity, alignment: .bottom) } } }
                .overlay(alignment: .topTrailing) { if !here { Image(systemName: "externaldrive.badge.xmark").padding(6).background(.black.opacity(0.65), in: .circle).foregroundStyle(.white).padding(6).help("Its storage isn't connected") } }
                .clipShape(.rect(cornerRadius: 8)).overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(picked ? AnyShapeStyle(.tint) : AnyShapeStyle(.separator), lineWidth: picked ? 3 : 1) }
                .onHover { pointing = $0 }
            HStack(spacing: 4) { WatchMark(position: video.position, played: video.played, finished: video.isFinished, size: 12); VideoTitle(video.title, shown: settings.showTitles).lineLimit(1) }
            Stars(rating: video.rating) { n in model.attempt { try model.library.rate([video.id], n) } }
        }
        .opacity(here ? 1 : 0.5).contentShape(.rect)
        .task(id: [video.poster?.id.uuidString, here ? "1" : "0", settings.showTitles ? "1" : "0"]) { if video.poster == nil || !settings.showTitles { picture = nil } else if let p = await model.art.picture(video, model.library) { picture = p } }
        .task(id: [pointing, settings.showTitles]) {
            clip?.stop(); clip = nil; guard pointing, settings.showTitles, video.art.map({ $0 == .clip }) ?? settings.playClips, let f = video.clip else { return }
            try? await Task.sleep(for: .milliseconds(350)); guard !Task.isCancelled, let d = await model.library.bytes(f, of: video), !Task.isCancelled else { return }; clip = ClipPlayer(d)
        }
        .onDisappear { clip?.stop(); clip = nil }
    }
}

struct InfoPanel: View {
    private func soundState(_ v: Video) -> String {
        if !v.needsSound { return "Sent as it is" }; if v.sound != nil { return "Converted" }; if v.soundFailed { return "Couldn't be converted" }
        if model.library.soundVideo == v.id { return "Converting, \((model.library.soundProgress ?? 0).formatted(.percent.precision(.fractionLength(0))))" }
        return v.wantsSound ? "Waiting to convert" : "Converted while playing"
    }
    @EnvironmentObject var model: AppModel
    @State private var title = ""
    @State private var tags = ""
    @Bindable private var settings = AppSettings.shared
    private var video: Video? { model.selection.count == 1 ? model.library.videos.first { $0.id == model.selection.first } : nil }
    var body: some View {
        if let v = video {
            Form {
                Section { if !settings.showTitles { LabeledContent("Title") { VideoTitle(v.title, shown: false) } } else { TextField("Title", text: $title).autocorrectionDisabled().onSubmit { model.attempt { try model.library.rename(v.id, to: title) } } }; LabeledContent("Rating") { Stars(rating: v.rating) { n in model.attempt { try model.library.rate([v.id], n) } } }
                    if settings.showTitles { TextField("Tags", text: $tags, prompt: Text("Separated by commas")).autocorrectionDisabled().onSubmit { model.attempt { try model.library.setTags(v.id, tags.components(separatedBy: ",")) } } } }
                Section("Details") {
                    LabeledContent("Length", value: v.length); LabeledContent("Picture", value: "\(v.picture?.width ?? 0) × \(v.picture?.height ?? 0), \(v.resolution)"); LabeledContent("Format", value: (v.picture?.codec ?? "").uppercased()); LabeledContent("Sound", value: v.soundName); LabeledContent("On devices", value: soundState(v))
                    LabeledContent("Subtitles", value: "\(v.tracks.count { $0.kind == .subtitle && $0.stored })"); LabeledContent("Size", value: v.sizeOnDisk.formatted(.byteCount(style: .file))); LabeledContent("Added", value: v.added.formatted(date: .abbreviated, time: .shortened)); if settings.showTitles { LabeledContent("Original name", value: v.originalName) }; LabeledContent("Stored in", value: model.library.locations.first { $0.id == v.location }?.name ?? "")
                }
                Section("History") {
                    LabeledContent("Status", value: WatchMark.name(position: v.position, played: v.played, finished: v.isFinished)); if let p = v.position { LabeledContent("Resumes at", value: Duration.seconds(p).formatted(.time(pattern: .hourMinuteSecond))) }
                    ForEach(v.plays.suffix(20).reversed()) { p in LabeledContent(p.date.formatted(date: .abbreviated, time: .shortened)) { VStack(alignment: .trailing) { Text(Duration.seconds(p.seconds).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .narrow, maximumUnitCount: 2))); Text(p.device).font(.caption) } } }
                }
            }.formStyle(.grouped).task(id: v) { title = v.title; tags = v.tags.joined(separator: ", ") }
        } else { ContentUnavailableView(model.selection.isEmpty ? "No Selection" : "\(model.selection.count) Videos Selected", systemImage: "info.circle") }
    }
}

struct LocationLabel: View {
    @EnvironmentObject var model: AppModel; let location: Location
    var body: some View {
        let s = model.library.status[location.id]
        Label { Text(location.name) } icon: { Image(systemName: s == .connected ? "externaldrive" : s == .missing ? "externaldrive.badge.xmark" : "externaldrive.badge.exclamationmark") }
            .foregroundStyle(s == .missing ? .secondary : .primary).help(Self.describe(s, model.library.free[location.id]))
    }
    static func describe(_ s: Library.Status?, _ free: Int64?) -> String {
        switch s { case .connected: free.map { "Connected, \($0.formatted(.byteCount(style: .file))) free" } ?? "Connected"; case .missing: "Not connected"; case .problem(let p): p; case nil: "Checking…" }
    }
}

struct ImportPanel: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        let q = model.queue, done = q.items.count { $0.isFinished }
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(q.isBusy ? (q.isPaused ? "Import paused" : "Importing \(min(done + 1, q.items.count)) of \(q.items.count)") : "Import finished").font(.headline); Spacer()
                if q.isBusy { Button(q.isPaused ? "Resume" : "Pause") { q.pause(!q.isPaused) }; Button("Cancel All") { q.cancelAll() } }
                if done > 0 { Button("Clear Finished") { q.clearFinished() } }
            }.controlSize(.small)
            ScrollView { LazyVStack(alignment: .leading, spacing: 6) { ForEach(q.items) { ImportRow(item: $0) } } }.frame(maxHeight: 150)
        }.padding(12)
    }
}

struct ImportRow: View {
    @EnvironmentObject var model: AppModel; let item: ImportItem
    var body: some View {
        HStack(spacing: 8) {
            icon.frame(width: 18)
            VideoTitle(item.name, shown: AppSettings.shared.showTitles).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 12)
            Text(status).font(.callout).foregroundStyle(.secondary).lineLimit(2).multilineTextAlignment(.trailing)
            switch item.phase {
            case .copying, .verifying: ProgressView(value: item.progress).frame(width: 90); Button { model.queue.cancel(item.id) } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("Cancel this import")
            case .waiting: Button { model.queue.cancel(item.id) } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("Cancel this import")
            case .duplicate where item.sealed != nil: EmptyView()
            case .duplicate: Button("Import Anyway") { model.queue.retry(item.id, allowDuplicate: true) }.controlSize(.small)
            case .failed where item.sealed != nil, .cancelled where item.sealed != nil: EmptyView()   // the Mac that sent it can
            case .failed, .cancelled: Button("Try Again") { model.queue.retry(item.id) }.controlSize(.small)
            case .done: EmptyView()
            }
        }
    }
    @ViewBuilder private var icon: some View {
        switch item.phase {
        case .done: Image(systemName: item.notStored.isEmpty ? "checkmark.circle.fill" : "exclamationmark.circle.fill").foregroundStyle(item.notStored.isEmpty ? .green : .orange)
        case .failed: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
        case .duplicate: Image(systemName: "equal.circle").foregroundStyle(.secondary)
        case .cancelled: Image(systemName: "minus.circle").foregroundStyle(.secondary)
        case .waiting: Image(systemName: "clock").foregroundStyle(.secondary)
        default: Image(systemName: "arrow.down.circle").foregroundStyle(.tint)
        }
    }
    private var status: String {
        switch item.phase {
        case .waiting: "Waiting"; case .copying: "Copying"; case .verifying: "Checking the copy"; case .cancelled: "Cancelled"
        case .done: item.notStored.isEmpty ? "Imported and verified" : "Imported, without: \(item.notStored.joined(separator: ", "))"
        case .duplicate(let t): AppSettings.shared.showTitles ? "Already in the library as “\(t)”" : "Already in the library"; case .failed(let why): why
        }
    }
}
