import SwiftUI
import VaultCore

struct RootView: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        Group {
            if model.isCovered { LockedView() } else {
                switch model.library.state {
                case .none: WelcomeView(moved: false)
                case .moved: WelcomeView(moved: true)
                case .locked: LockedView()
                case .needsNewPasswords: AfterEmergencyView()
                case .open: LibraryView()
                }
            }
        }
        .frame(minWidth: 640, minHeight: 420)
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
    var sound: String { let a = tracks.filter { $0.kind == .audio }; guard let f = a.first(where: \.isDefault) ?? a.first else { return "None" }
        let names = ["truehd": "TrueHD", "dts": f.profile.contains("DTS") ? f.profile : "DTS", "eac3": "Dolby Digital Plus", "ac3": "Dolby Digital", "aac": "AAC", "flac": "FLAC", "opus": "Opus", "mp3": "MP3", "vorbis": "Vorbis", "wmav1": "WMA", "wmav2": "WMA", "wmapro": "WMA Pro"]
        let ch = [1: "mono", 2: "stereo", 6: "5.1", 8: "7.1"][f.channels] ?? "\(f.channels) ch"; return "\(names[f.codec] ?? (f.codec.hasPrefix("pcm_") ? "PCM" : nil) ?? f.codec.uppercased()) \(ch)" + (a.count > 1 ? " +\(a.count - 1)" : "") }
    var length: String { Duration.seconds(duration).formatted(.time(pattern: duration >= 3600 ? .hourMinuteSecond : .minuteSecond)) }
}

struct LibraryView: View {
    @EnvironmentObject var model: AppModel
    @State private var selection: Set<UUID> = []
    @State private var order = [KeyPathComparator(\Video.added, order: .reverse)]
    @State private var search = ""
    @State private var renaming: Video?
    @State private var newTitle = ""
    @State private var deleting: Set<UUID> = []
    @State private var moving: String?
    @State private var targeted = false

    private var shown: [Video] {
        let l = model.library
        return l.videos.filter { v in
            let here = switch model.sidebar { case .lastImport: v.batch == l.lastBatch; case .location(let id): v.location == id; default: true }
            return here && (search.isEmpty || v.title.localizedStandardContains(search))
        }.sorted(using: order)
    }
    var body: some View {
        NavigationSplitView {
            List(selection: $model.sidebar) {
                Section("Library") {
                    Label("All Videos", systemImage: "film.stack").badge(model.library.videos.count).tag(SidebarItem.all)
                    Label("Last Import", systemImage: "square.and.arrow.down").badge(model.library.videos.count { $0.batch == model.library.lastBatch }).tag(SidebarItem.lastImport)
                }
                Section("Storage") { ForEach(model.library.locations) { l in LocationLabel(location: l).tag(SidebarItem.location(l.id)) } }
            }.navigationSplitViewColumnWidth(min: 180, ideal: 210)
        } detail: {
            VStack(spacing: 0) {
                if let p = model.library.saveProblem { Notice(text: "Changes aren't being saved: \(p)").padding(8) }
                if let moving { HStack { ProgressView().controlSize(.small); Text(moving) }.padding(8) }
                table
                if !model.queue.items.isEmpty { Divider(); ImportPanel() }
            }
            .dropDestination(for: URL.self) { urls, _ in model.importFiles(urls); return true } isTargeted: { targeted = $0 }
            .overlay { if targeted { RoundedRectangle(cornerRadius: 10).strokeBorder(.tint, lineWidth: 3).padding(4).allowsHitTesting(false) } }
        }
        .searchable(text: $search, prompt: "Search titles")
        .toolbar {
            ToolbarItem { Button { model.chooseFiles() } label: { Label("Import", systemImage: "plus") }.help("Import videos or folders") }
            ToolbarItem { Button { model.lock() } label: { Label("Lock", systemImage: "lock") }.help("Lock the library (⌃⌘L)") }
        }
        .alert("Rename Video", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) { TextField("Title", text: $newTitle); Button("Cancel", role: .cancel) {}; Button("Rename") { if let v = renaming { let t = newTitle; model.attempt { try model.library.rename(v.id, to: t) } } } }
        .confirmationDialog(deleting.count == 1 ? "Delete “\(model.library.videos.first { deleting.contains($0.id) }?.title ?? "")”?" : "Delete \(deleting.count) videos?", isPresented: Binding(get: { !deleting.isEmpty }, set: { if !$0 { deleting = [] } })) {
            Button("Delete", role: .destructive) { let d = deleting; model.attempt { try await model.library.delete(d) } }; Button("Cancel", role: .cancel) {}
        } message: { Text("This can't be undone. The library's copy is removed for good; it doesn't go to the Trash. Your original file isn't touched.") }
    }
    private var table: some View {
        Table(shown, selection: $selection, sortOrder: $order) {
            TableColumn("Title", value: \.title) { v in HStack { Text(v.title).lineLimit(1); if !model.library.isAvailable(v) { Image(systemName: "externaldrive.badge.xmark").foregroundStyle(.secondary).help("Its storage isn't connected") } }.opacity(model.library.isAvailable(v) ? 1 : 0.5) }.width(min: 160, ideal: 300)
            TableColumn("Length", value: \.duration) { Text($0.length).monospacedDigit() }.width(min: 60, ideal: 70)
            TableColumn("Picture") { Text($0.resolution) }.width(min: 60, ideal: 90)
            TableColumn("Sound") { Text($0.sound) }.width(min: 70, ideal: 120)
            TableColumn("Size", value: \.sizeOnDisk) { Text($0.sizeOnDisk.formatted(.byteCount(style: .file))).monospacedDigit() }.width(min: 60, ideal: 80)
            TableColumn("Added", value: \.added) { Text($0.added.formatted(date: .abbreviated, time: .shortened)) }.width(min: 90, ideal: 150)
        }
        .contextMenu(forSelectionType: UUID.self) { ids in
            if let id = ids.first, ids.count == 1, let v = model.library.videos.first(where: { $0.id == id }) { Button("Rename…") { newTitle = v.title; renaming = v } }
            if !ids.isEmpty {
                let places = model.library.locations.filter { l in model.library.status[l.id] == .connected && model.library.videos.contains { ids.contains($0.id) && $0.location != l.id } }
                if !places.isEmpty { Menu("Move to") { ForEach(places) { l in Button(l.name) { move(ids, l) } } }.disabled(moving != nil || model.queue.isBusy) }
                Divider(); Button("Delete…", role: .destructive) { deleting = ids }.disabled(moving != nil)
            }
        }
        .onDeleteCommand { if moving == nil { deleting = selection } }
        .overlay { if shown.isEmpty { if model.library.videos.isEmpty { ContentUnavailableView("No Videos Yet", systemImage: "film.stack", description: Text("Drag videos or folders here, or click the plus button.")) } else if !search.isEmpty { ContentUnavailableView.search(text: search) } else { ContentUnavailableView("Nothing Here", systemImage: "film.stack") } } }
    }
    private func move(_ ids: Set<UUID>, _ l: Location) {
        moving = "Moving to “\(l.name)”…"
        model.attempt { defer { moving = nil }; try await model.library.move(ids, to: l.id) { n, all in moving = n < all ? "Moving \(n + 1) of \(all) to “\(l.name)”…" : nil } }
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
            Text(item.name).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 12)
            Text(status).font(.callout).foregroundStyle(.secondary).lineLimit(2).multilineTextAlignment(.trailing)
            switch item.phase {
            case .copying, .verifying: ProgressView(value: item.progress).frame(width: 90); Button { model.queue.cancel(item.id) } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("Cancel this import")
            case .waiting: Button { model.queue.cancel(item.id) } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("Cancel this import")
            case .duplicate: Button("Import Anyway") { model.queue.retry(item.id, allowDuplicate: true) }.controlSize(.small)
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
        case .duplicate(let t): "Already in the library as “\(t)”"; case .failed(let why): why
        }
    }
}
