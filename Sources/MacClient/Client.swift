import AppKit
import AVFoundation
import Link
import LocalAuthentication
import Network
import SwiftUI

/// Playing a library that another Mac holds. This Mac keeps nothing of it: everything comes over the paired connection.
@MainActor public enum PlayFromMac {
    static let model = ClientModel()
    /// The window takes the size of a video while one plays: (playing, size in pixels).
    public static var onPlaying: (Bool, CGSize) -> Void = { _, _ in }
    public static var isPaired: Bool { model.isPaired }
    public static var isOpen: Bool { model.isOpen }
    public static var isPlaying: Bool { model.playing.map { !$0.paused } ?? false }
    public static func start() { model.start() }
    public static func lock() { if model.isOpen { model.closed(nil) } }
    public static func unpair() { model.unpair() }
    /// Sends videos to the library on the other Mac.
    public static func send(_ urls: [URL]) { guard model.isOpen, !urls.isEmpty else { return }; Task { await model.sender.add(urls) } }
    public static var isSending: Bool { model.sender.isBusy }
    public static func testSent() -> [String] { model.sender.items.map { "\($0.phase)" } }
    /// Set by the app: the same panel as for importing here.
    public static var choose: () -> Void = {}
    /// Opens the app's Settings window.
    public static var settings: () -> Void = {}
    public static func toggle() { if let p = model.playing { if p.paused { p.player.play() } else { p.player.pause() } } }
    public static func skip(_ s: Double) { model.playing?.skip(s) }
    public static var videoCount: Int { model.library?.videos.count ?? 0 }
    /// Opens it if it was paired in an earlier run.
    public static func testOpen() { if model.isPaired, !model.isOpen { model.open() } }
    public static var testAsking: Bool { model.asking != nil }
    public static func testPlay() { if let v = model.library?.videos.first { model.play(v, at: 0) } }
    public static func testLine() -> String { (model.playing?.soundLine() ?? "NOT PLAYING") + String(format: " at %.1f", model.playing?.time ?? 0) }
    /// Changes the first video's picture and waits for the new one.
    public static func testRandom() async -> Bool {
        guard let v = model.library?.videos.first else { return false }; model.randomPicture(v); for _ in 0..<300 where !model.making.isEmpty { try? await Task.sleep(for: .milliseconds(100)) }
        return model.library?.videos.first?.poster != v.poster
    }
    public static var testPictures: Int { model.library?.videos.count { $0.poster != nil } ?? 0 }
    public static func testDevices() { model.managing = true }
    public static func testUnmute() { model.playing?.unmute() }
    public static var testDone: Bool { model.playing == nil }
    /// `back` is for a Mac that would rather hold a library itself.
    public static func view(back: @escaping () -> Void) -> some View { ClientRoot(back: back).environmentObject(model) }
}
extension Playing { func skip(_ s: Double) { seek(player.currentTime().seconds + s) }
    func seek(_ t: Double) { let x = min(max(0, t), max(0, video.duration - 0.5)); time = x; player.seek(to: CMTime(seconds: x, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) } }

@MainActor final class ClientModel: LibraryModel {
    @Published var managing = false   // looking after the other devices
    @Published var isPaired = false
    @Published var isOpen = false
    @Published var busy: String?
    @Published var check: String?
    /// Waiting for a yes on an iPhone, or on an Apple Watch too.
    @Published var asking: Asking?
    enum Asking { case phone, phoneOrWatch }
    private var stopAsking = false, renewed = false
    private var started = false
    /// Videos on their way to the library. Locking only hides them; the way in stays until they're done.
    let sender = Sender(); private var kept: String?
    override init() {
        super.init(); sender.arrived = { [weak self] in Task { await self?.refresh() } }; sender.idle = { [weak self] in self?.release() }
    }
    override func keeps(_ t: String) -> Bool { if sender.isBusy { kept = t; return true }; return false }
    private func release() { if let t = kept, let link { kept = nil; Task { _ = try? await link.data("/s/\(t)/lock") } } }
    func start() {
        guard !started else { return }; started = true
        do { me = try Store.identity() } catch { note = error.localizedDescription; return }
        TouchKeys.dropPasswordKeys()
        if let p = Store.paired, let me { link = p.link(me); isPaired = true }
        if let t = Debug.env("VV_TYPED"), !t.isEmpty, !isPaired { pair(t, address: Debug.env("VV_ADDRESS") ?? "") }
    }
    private func run(_ what: String, _ f: @escaping () async throws -> Void) { guard busy == nil else { return }; busy = what; note = nil; Task { do { try await f() } catch LAError.userCancel { } catch LAError.appCancel { } catch LAError.systemCancel { } catch { note = error.localizedDescription; Debug.log("ERROR \(error)") }; busy = nil; check = nil } }
    /// This Mac's own code, for a paired iPhone or iPad to scan.
    @Published var code: TVCode?
    func offer() async {
        while me == nil { if Task.isCancelled || note != nil { return }; try? await Task.sleep(for: .milliseconds(100)) }
        guard let me, !isPaired, busy == nil, let new = try? TouchKeys.make(), let k = try? new.keys else { return }
        let at = Debug.env("VV_OFFER").flatMap(NWEndpoint.Port.init).map { NWEndpoint.hostPort(host: "127.0.0.1", port: $0) }
        let p = await TVLink.join(name: "\(Host.current().localizedName ?? "Mac") (Mac)", me: me, keys: k, at: at, local: Debug.env("VV_TOLD") != nil) { [weak self] c in if !Task.isCancelled { self?.code = c; Debug.log("CODE " + c.text) } }
        code = nil; guard let p, !Task.isCancelled, !isPaired else { return }
        new.store(); Store.paired = p; link = p.link(me); note = nil; isPaired = true; Debug.log("PAIRED scanned")
    }
    /// `address` is only needed when the Macs can't find each other by themselves.
    func pair(_ code: String, address: String) {
        guard let me, let c = TypedCode.read(code) else { note = "That isn't a complete code."; return }
        let a = address.trimmingCharacters(in: .whitespaces), parts = a.split(separator: ":"), port = parts.count == 2 ? UInt16(parts[1]) ?? 8791 : 8791
        run("Looking for the other Mac…") { [self] in
            let h = try await PhoneLink.find(c, me: me, at: a.isEmpty ? nil : .hostPort(host: .init(parts.count == 2 ? String(parts[0]) : a), port: .init(rawValue: port)!)); busy = "Compare this number with the one on the other Mac, then click Pair there."
            let new = try TouchKeys.make(), k = try new.keys; check = PhoneLink.check(h, me: me, keys: k)
            let p = try await PhoneLink.pair(h, me: me, name: "\(Host.current().localizedName ?? "Mac") (Mac)", keys: k); new.store(); Store.paired = p; link = p.link(me); isPaired = true; Debug.log("PAIRED"); if Debug.env("VV_TYPED") != nil { Task { try? await Task.sleep(for: .milliseconds(300)); self.open() } }
        }
    }
    func open() { run("Opening…") { [self] in
        guard let link else { return }; let t: String; var dead = false, used: TouchKeys?
        // Keys that stopped working, here or at the library, are replaced after a yes on the iPhone.
        if TouchKeys.opens(.touch) { do { t = try await PhoneLink.open(link) { let k = try await TouchKeys.confirmed(.touch); used = k; return k } } catch is TouchKeys.Changed { dead = true; t = try await help(link) } catch LinkError.refused { dead = true; t = try await help(link) } } else { t = try await help(link) }
        release(); enter(t); isOpen = true; sender.use(link, token: t); renew(link, t, dead: dead, used: used)
    } }
    /// Asks on the paired iPhones and iPads, and on an Apple Watch if one can answer. The first yes counts.
    private func help(_ link: HostLink) async throws -> String {
        let ticket: UnlockTicket = try await link.call("/unlock/help"), c = LAContext(), began = Date(); var keys: TouchKeys?
        let watch = TouchKeys.opens(.watch); stopAsking = false; asking = watch ? .phoneOrWatch : .phone; Debug.log("ASKING"); defer { asking = nil; c.invalidate() }
        if watch { Task { keys = try? await TouchKeys.confirmed(.watch, c) } }   // a no there still leaves the iPhone
        while -began.timeIntervalSinceNow < 170 {
            try await Task.sleep(for: .milliseconds(700)); if stopAsking { throw LAError(.userCancel) }
            if let k = keys { keys = nil; do { return try await PhoneLink.open(link) { k } } catch is TouchKeys.Changed { throw LinkError.failed("Your Apple Watch couldn't open the library. Try again and use your iPhone.") } }
            do {
                let r: UnlockResult = try await link.call("/unlock/result/\(ticket.id)")
                if r.denied { throw LinkError.failed("The request was refused on the iPhone.") }; if let t = r.token { return t }
            } catch LinkError.unreachable { }
        }
        throw LinkError.failed("Nobody answered. Try again with VideoVault open on your iPhone or iPad.")
    }
    /// Asks for Touch ID, or for a yes on the Apple Watch. Nil means an iPhone has to answer instead.
    static func confirm(_ why: String) async throws -> PhoneKeys? {
        let why = why.prefix(1).lowercased() + why.dropFirst()   // macOS puts it in the middle of a sentence
        if TouchKeys.opens(.touch) { do { return try await TouchKeys.confirmed(.touch, why: why) } catch is TouchKeys.Changed { return nil } }
        return TouchKeys.opens(.watch) ? try? await TouchKeys.confirmed(.watch, why: why) : nil
    }
    func cancelAsking() { stopAsking = true }
    /// Once this Mac is let in, it gets keys for every way that works here. The library learns them before they're stored.
    private func renew(_ link: HostLink, _ t: String, dead: Bool, used: TouchKeys?) {
        guard dead || (!renewed && TouchKeys.isShort) else { return }; renewed = true
        Task { do {
            var n = try TouchKeys.make(plain: dead); if !dead, let used, !used.vouches(for: n) { n = try TouchKeys.make(plain: true); guard used.vouches(for: n) else { return } }   // never swaps working keys for ones that don't
            let k = try n.keys; try await link.send("/s/\(t)/keys", NewKeys(approve: k.approve, unlock: k.unlock)); n.store(); Debug.log("NEW KEYS") } catch { Debug.log("KEYS \(error)") } }
    }
    override func closed(_ why: String?) { super.closed(why); isOpen = false; managing = false; PlayFromMac.onPlaying(false, .zero) }
    func unpair() { sender.forget(); if isOpen { closed(nil) }; Store.reset(); link = nil; isPaired = false; me = try? Store.identity() }
}

struct ClientRoot: View {
    let back: () -> Void
    @EnvironmentObject var model: ClientModel
    var body: some View {
        Group {
            if !model.isPaired { PairPage(back: back) } else if !model.isOpen { ClosedPage(back: back) } else {
                ZStack {
                    ClientLibrary(sender: model.sender).opacity(model.playing == nil ? 1 : 0).disabled(model.playing != nil).accessibilityHidden(model.playing != nil)
                    if let p = model.playing { ClientPlayer(playing: p).id(p.id) }
                }
            }
        }
        .onAppear { model.start() }
        .onChange(of: model.playing?.id) { let v = model.playing?.video; PlayFromMac.onPlaying(v != nil, v.map { CGSize(width: $0.height * 16 / 9, height: $0.height) } ?? .zero) }
    }
}
private struct Page<C: View>: View {
    let symbol: String, title: String; @ViewBuilder let content: C
    var body: some View { VStack(spacing: 16) { if !symbol.isEmpty { Image(systemName: symbol).font(.system(size: 44)).foregroundStyle(.tint) }; Text(title).font(.title.bold()); content }.multilineTextAlignment(.center).frame(maxWidth: 440).padding(40).frame(maxWidth: .infinity, maxHeight: .infinity) }
}
private struct PairPage: View {
    let back: () -> Void
    @EnvironmentObject var model: ClientModel
    @State private var code = ""
    @State private var address = ""
    var body: some View { ViewThatFits(in: .vertical) { page; ScrollView { page } }.task(id: model.busy == nil) { await model.offer() } }
    private var page: some View {
        Page(symbol: model.code == nil ? "macbook.and.iphone" : "", title: "Play from Another Mac") {
            if let c = model.check { Text(c).font(.system(size: 44, weight: .bold, design: .rounded).monospacedDigit()); Text(model.busy ?? "").foregroundStyle(.secondary) }
            else {
                if let c = model.code, let p = codePicture(c.text) {
                    Image(decorative: p, scale: 1).interpolation(.none).resizable().frame(width: 200, height: 200).padding(12).background(.white, in: .rect(cornerRadius: 14)).accessibilityElement().accessibilityLabel("Pairing code")
                    Text("On an iPhone or iPad that's already paired, open VideoVault, then Settings (the gear), choose Scan a New Device and scan this code.").foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Divider().frame(width: 260)
                }
                Text("Or type a code. On the Mac that holds your library, choose Settings › Devices › Pair a Device. On any paired device, choose Devices › Add a Device.").foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                TextField("Code", text: $code, prompt: Text("ABCD-EFGH-JKLM")).font(.title2.monospaced()).textFieldStyle(.roundedBorder).multilineTextAlignment(.center).frame(width: 260).autocorrectionDisabled().onSubmit { model.pair(code, address: address) }
                TextField("Address", text: $address, prompt: Text("That Mac's address (optional)")).textFieldStyle(.roundedBorder).multilineTextAlignment(.center).frame(width: 260).autocorrectionDisabled().help("Only needed when the Macs can't find each other, for example 10.0.1.20")
                HStack { Button("Back", action: back); Button("Pair") { model.pair(code, address: address) }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(TypedCode.read(code) == nil) }.disabled(model.busy != nil)
                if let b = model.busy { ProgressView(b).controlSize(.small) }
            }
            if let n = model.note { Label(n, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red) }
        }
    }
}
private struct ClientDevices: View {
    @StateObject private var desk: DeviceDesk
    init(model: ClientModel) { _desk = StateObject(wrappedValue: DeviceDesk(model) { why, _ in try await ClientModel.confirm(why) }) }
    var body: some View { DevicesView(desk: desk, confirms: TouchKeys.opens(.touch) ? "Touch ID" : TouchKeys.opens(.watch) ? "your Apple Watch or iPhone" : nil).task { await desk.test() } }
}
private struct ClosedPage: View {
    let back: () -> Void
    @EnvironmentObject var model: ClientModel
    var body: some View {
        Page(symbol: "lock.fill", title: "Library Locked") {
            Text("Your library is on another Mac.").foregroundStyle(.secondary); SendingNote(sender: model.sender)
            if let a = model.asking {
                ProgressView().controlSize(.small)
                Text(a == .phone ? "Open VideoVault on your iPhone or iPad and approve this Mac there." : "Approve on your Apple Watch, or open VideoVault on your iPhone or iPad and approve this Mac there.").fixedSize(horizontal: false, vertical: true)
                Button("Cancel") { model.cancelAsking() }.keyboardShortcut(.cancelAction)
            } else {
                let touch = TouchKeys.opens(.touch)
                Button { model.open() } label: { Label(touch ? "Open with Touch ID" : TouchKeys.opens(.watch) ? "Open with iPhone or Apple Watch" : "Open with iPhone", systemImage: touch ? "touchid" : "iphone") }.buttonStyle(.borderedProminent).controlSize(.large).keyboardShortcut(.defaultAction).disabled(model.busy != nil)
                if model.busy != nil { ProgressView().controlSize(.small) }
            }
            if let n = model.note { Label(n, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red) }
            Menu("More") { Button("Unpair from the Other Mac") { model.unpair() }; Button("Keep a Library on This Mac Instead…", action: back) }.menuStyle(.borderlessButton).fixedSize()
        }
    }
}

struct ClientLibrary: View {
    @EnvironmentObject var model: ClientModel; @ObservedObject var sender: Sender; @State private var targeted = false
    @State private var chosen: String? = "home"
    @State private var search = ""
    private var found: [RemoteVideo] { (model.library?.videos ?? []).filter { v in v.title.localizedStandardContains(search) || v.tags.contains { $0.localizedStandardContains(search) } } }
    var body: some View {
        NavigationSplitView {
            List(selection: $chosen) { Label("Home", systemImage: "house").tag("home"); Section("Playlists") { ForEach(model.lists, id: \.id) { l in Label(l.name, systemImage: l.symbol).badge(l.videos.count).tag(l.id) } } }.navigationSplitViewColumnWidth(min: 170, ideal: 200)
        } detail: {
            ScrollView {
                if let n = model.note { Label(n, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red).padding() }
                if model.library == nil { ProgressView().padding(60) }
                else if !search.isEmpty { grid(found) }
                else if let l = chosen.flatMap(model.list) { grid(model.videos(l)) }
                else { LazyVStack(alignment: .leading, spacing: 24) { ForEach(model.shelves, id: \.id) { l in VStack(alignment: .leading, spacing: 8) { Text(l.name).font(.title2.bold()).padding(.horizontal, 20); cards(model.videos(l)).padding(.horizontal, 20) } } }.padding(.vertical, 16) }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) { if !sender.items.isEmpty { VStack(spacing: 0) { Divider(); SendPanel(sender: sender, shown: model.showsTitles) }.background(.bar) } }
            .overlay { if targeted { RoundedRectangle(cornerRadius: 12).strokeBorder(.tint, lineWidth: 3).padding(6).allowsHitTesting(false) } }
            .dropDestination(for: URL.self) { u, _ in PlayFromMac.send(u); return true } isTargeted: { targeted = $0 }
            .onChange(of: model.showsTitles) { if chosen != "home", chosen.flatMap(model.list) == nil { chosen = "home" } }
            .searchable(text: $search, prompt: "Titles and tags").toolbar { Toggle(isOn: $model.hidesFinished) { Label("Hide Finished Videos", systemImage: "line.3.horizontal.decrease.circle") }.help("Hide videos you've played to the end"); Button { model.managing = true } label: { Label("Devices", systemImage: "laptopcomputer.and.iphone") }.help("Add or remove devices that play from this library"); Button { PlayFromMac.choose() } label: { Label("Import", systemImage: "plus") }.help("Send videos to the library on the other Mac"); Button { PlayFromMac.lock() } label: { Label("Lock", systemImage: "lock") }.help("Lock Now (⌃⌘L)"); Toggle(isOn: $model.showsTitles) { Label(Veil.name, systemImage: Veil.symbol(model.showsTitles)) }.help(model.showsTitles ? "Hide thumbnails and titles" : "Show thumbnails and titles"); Button { PlayFromMac.settings() } label: { Label("Settings", systemImage: "gearshape") }.help("Settings (⌘,)") }
            .sheet(isPresented: $model.managing) { VStack(spacing: 0) { ClientDevices(model: model); Divider(); HStack { Spacer(); Button("Done") { model.managing = false }.keyboardShortcut(.defaultAction) }.padding(14) }.frame(width: 520, height: 480) }
        }
    }
    private func grid(_ v: [RemoteVideo]) -> some View { Group { if v.isEmpty { ContentUnavailableView("No Videos", systemImage: "film") .padding(.top, 60) } else { cards(v).padding(20) } } }
    private func cards(_ v: [RemoteVideo]) -> some View { LazyVGrid(columns: [GridItem(.adaptive(minimum: 200), spacing: 16, alignment: .top)], alignment: .leading, spacing: 20) { ForEach(v, id: \.id) { ClientCard(video: $0) } } }
}
struct ClientCard: View {
    @EnvironmentObject var model: ClientModel
    let video: RemoteVideo
    @State private var picture: NSImage?
    @State private var clip: Clip?
    @State private var over = false
    private var length: String { Duration.seconds(video.duration).formatted(.time(pattern: video.duration >= 3600 ? .hourMinuteSecond : .minuteSecond)) }
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Color.clear.aspectRatio(16 / 9, contentMode: .fit).background(.quaternary)
                .overlay { if let picture, model.showsTitles { Image(nsImage: picture).resizable().scaledToFill() } else { Image(systemName: "film").font(.largeTitle).foregroundStyle(.secondary) } }
                .overlay { if let clip, model.showsTitles { ClipView(clip: clip) } }.overlay { if model.making.contains(video.id) { ProgressView().padding(10).background(.regularMaterial, in: .circle) } }
                .overlay(alignment: .bottomTrailing) { Text(length).font(.caption.monospacedDigit()).padding(.horizontal, 6).padding(.vertical, 2).background(.black.opacity(0.6), in: .rect(cornerRadius: 5)).foregroundStyle(.white).padding(6) }
                .overlay(alignment: .bottom) { if let p = video.position, video.duration > 0 { GeometryReader { g in Rectangle().fill(.tint).frame(width: g.size.width * min(1, p / video.duration), height: 3).frame(maxHeight: .infinity, alignment: .bottom) } } }
                .clipShape(.rect(cornerRadius: 10)).shadow(radius: over ? 8 : 0)
            HStack(alignment: .firstTextBaseline, spacing: 5) { WatchMark(position: video.position, played: video.played, finished: video.finished, size: 12).alignmentGuide(.firstTextBaseline) { $0[.bottom] - 1 }; VideoTitle(video.title, shown: model.showsTitles).lineLimit(2).font(.callout.weight(.medium)) }
            HStack(spacing: 6) { if video.rating > 0 { Text(String(repeating: "★", count: video.rating)).foregroundStyle(.yellow) }; Text(video.available ? video.summary : "Not available").foregroundStyle(.secondary).lineLimit(1) }.font(.caption)
        }
        .opacity(video.available ? 1 : 0.5).contentShape(.rect).onTapGesture(count: 2) { model.play(video, at: nil) }.help("Double-click to play")
        .accessibilityElement(children: .combine).accessibilityAddTraits(.isButton).accessibilityAction { model.play(video, at: nil) }
        .contextMenu {
            Button(video.position == nil ? "Play" : "Resume") { model.play(video, at: nil) }.disabled(!video.available); if video.position != nil { Button("Play from the Beginning") { model.play(video, at: 0) }.disabled(!video.available) }
            Menu("Rating") { ForEach([5, 4, 3, 2, 1, 0], id: \.self) { n in Button(n == 0 ? "None" : String(repeating: "★", count: n)) { model.rate(video, n) } } }
            Button("New Random Thumbnail") { model.randomPicture(video) }.disabled(!video.available || !model.showsTitles)
        }
        .onHover { over = $0 }.task(id: [video.poster?.uuidString, model.showsTitles ? "1" : "0"]) { picture = !model.showsTitles ? nil : await model.art.picture(video, model) }
        .task(id: [over ? "1" : "0", model.showsTitles ? "1" : "0", video.clip?.uuidString]) {
            clip = nil; guard over, model.showsTitles else { return }; try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled, video.clip != nil, video.playsClip ?? model.library?.playClips ?? true, video.available, let l = model.link, let d = try? await l.data(model.path("clip/\(video.id)")), !Task.isCancelled else { return }; clip = Clip(d)
        }
    }
}
