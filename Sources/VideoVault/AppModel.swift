import MacClient
import AppKit
import Combine
import Link
import LocalAuthentication
import VaultCore

/// What the windows share: the library, the import queue, and when to lock.
final class AppModel: ObservableObject {
    static let isTest = !(TestEnv["VIDEOVAULT_TEST_DIR"] ?? "").isEmpty
    static let shared = AppModel()

    let library: Library, queue: ImportQueue, host: RemoteHost
    /// The window is locked while an import still has the library open behind it.
    @Published private(set) var isCovered = false
    @Published var problem: String?
    @Published var sidebar: SmartList? = .all
    @Published var selection: Set<UUID> = []
    @Published var showInfo = false
    @Published private(set) var player: Player?
    @Published private(set) var opening = false
    @Published private(set) var backupNote: String?
    @Published var editingTags = false
    let art = ArtStore()

    private var coveredBeats = 0, lastUse = Date(), watchers: Set<AnyCancellable> = [], timer: Timer?, monitor: Any?

    private init() {
        do {
            if Self.isTest { library = try Library(folder: URL(fileURLWithPath: TestEnv["VIDEOVAULT_TEST_DIR"]!)) } else { library = try Library(secret: KeychainSecret()) }
        } catch {
            let a = NSAlert(); a.messageText = "VideoVault can't open its folder"; a.informativeText = error.localizedDescription; a.runModal(); exit(1)
        }
        queue = ImportQueue(library); host = RemoteHost(library, port: UInt16(TestEnv["VIDEOVAULT_TEST_PORT"] ?? "") ?? RemoteHost.defaultPort)
        library.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }.store(in: &watchers)
        queue.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }.store(in: &watchers)
        host.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }.store(in: &watchers)
    }

    /// Brings serving in line with the settings.
    func applyHost() { let s = AppSettings.shared; queue.convertSound = s.convertAudio; host.extraAddress = s.extraAddress; host.playClips = s.playClips; if s.serveDevices, !s.playsFromMac, !Self.isTest || TestEnv["VIDEOVAULT_TEST_PORT"] != nil { host.start() } else if !s.serveDevices || s.playsFromMac { host.stop() } }
    /// Holding a library and playing from another Mac never go on at once.
    func changedRole() { PlayFromMac.lock(); host.endAll(); lock(); applyHost(); objectWillChange.send() }

    func start() {
        // An iPhone can open the library for a TV. This Mac's own window stays locked.
        host.willOpen = { [weak self] in self?.isCovered = $0 }
        host.takesVideos(queue) { [weak self] in
            guard let self else { throw LinkError.unreachable }; if self.importLocation == nil { await self.library.refreshLocations() }
            guard let l = self.importLocation else { throw LinkError.refused("The location for new videos isn't connected to the Mac with the library.") }; return l.id
        }
        PlayFromMac.choose = { [weak self] in self?.chooseFiles() }; PlayFromMac.settings = { SettingsWindow.shared.show() }
         host.pinAllowed = { [weak self] in self?.isCovered == false }; applyHost()
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown, .scrollWheel, .mouseMoved]) { [weak self] e in self?.lastUse = Date(); return e }
        let ws = NSWorkspace.shared.notificationCenter
        ws.publisher(for: NSWorkspace.willSleepNotification).sink { [weak self] _ in self?.host.endAll(); self?.lock() }.store(in: &watchers)
        for n in [NSWorkspace.screensDidSleepNotification, NSWorkspace.sessionDidResignActiveNotification] { ws.publisher(for: n).sink { [weak self] _ in self?.lock() }.store(in: &watchers) }
        DistributedNotificationCenter.default().publisher(for: .init("com.apple.screenIsLocked")).receive(on: RunLoop.main).sink { [weak self] _ in self?.lock() }.store(in: &watchers)
        for n in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] { ws.publisher(for: n).sink { [weak self] _ in Task { await self?.library.refreshLocations() } }.store(in: &watchers) }
        var beats = 0
        timer = .scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in MainActor.assumeIsolated {
            guard let self else { return }; beats += 1; self.coveredBeats = self.isCovered ? self.coveredBeats + 1 : 0
            let limit = AppSettings.shared.autoLockMinutes
            if limit > 0, self.isOpen, -self.lastUse.timeIntervalSinceNow > Double(limit) * 60 { self.lock() }
            if PlayFromMac.isPlaying { self.lastUse = Date() } else if limit > 0, PlayFromMac.isOpen, -self.lastUse.timeIntervalSinceNow > Double(limit) * 60 { PlayFromMac.lock() }
            if self.isCovered, !self.queue.isBusy, !self.host.isServing, !self.picturing, self.coveredBeats > 1 { self.isCovered = false; self.queue.clearFinished(); self.library.lock() }
            if self.player?.isPlaying == true { self.lastUse = Date(); if beats % 6 == 0 { self.saveHistory() } }
            self.background()
            if beats % 3 == 0 { Task { await self.library.refreshLocations() } }
        } }
    }

    var isOpen: Bool { library.state == .open && !isCovered }
    var canUseEmergency: Bool { !isCovered }

    func lock() {
        PlayFromMac.lock()
        guard library.state == .open || library.state == .needsNewPasswords else { return }
        for w in NSApp.windows { if let s = w.attachedSheet { w.endSheet(s) } }
        problem = nil; closePlayer(); art.clear(); AppSettings.shared.opened(); selection = []; editingTags = false; library.stopArtwork()
        if queue.isBusy || host.isServing { isCovered = true } else { queue.clearFinished(); library.lock() }
    }
    func unlock(password: String) async throws {
        if isCovered { try await library.check(password: password); isCovered = false } else { try await library.unlock(password: password) }
        lastUse = Date(); AppSettings.shared.opened()
    }
    func unlockWithTouchID() async throws {
        let c = LAContext(); c.localizedReason = "unlock your video library"; c.localizedFallbackTitle = ""
        if isCovered { try await library.checkTouchID(c); isCovered = false } else { try await library.unlockWithTouchID(c) }
        lastUse = Date(); AppSettings.shared.opened()
    }

    // MARK: Playing

    private var play = Play(device: ""), playBase = 0.0, showing = 0
    func open(_ id: UUID, at: Double? = nil) {
        guard isOpen, !opening else { return }; closePlayer(); opening = true; showing += 1; let mine = showing
        Task {
            defer { opening = false }
            do {
                let p = try await library.player(for: id, at: at); guard isOpen, mine == showing else { return p.close() }
                p.volume = AppSettings.shared.volume; p.isMuted = true; play = Play(device: Host.current().localizedName ?? "Mac"); p.onChange = { [weak self] in self?.saveHistory() }
                if let f = p.subtitleTracks.firstIndex(where: \.isForced) { p.selectSubtitle(f) }
                player = p; MainWindow.shared.setPlaying(true, pixels: p.pixels); p.play()
            } catch { problem = error.localizedDescription }
        }
    }
    func playSelection() { if let id = selection.first, selection.count == 1 { open(id) } }
    /// Keeps the place and the history. A failure to save shows in the library window, so nothing is said here.
    func saveHistory() { guard let p = player, p.watched > 0 else { return }; play.seconds = p.watched; try? library.record(p.video.id, play, position: p.time) }
    func closePlayer() {
        showing += 1; guard let p = player else { return }; p.onChange = nil; p.pause(); saveHistory(); AppSettings.shared.volume = p.volume; p.close(); player = nil; MainWindow.shared.setPlaying(false)
        if let w = MainWindow.shared.window, w.styleMask.contains(.fullScreen), p.enteredFullScreen { w.toggleFullScreen(nil) }
        NSCursor.setHiddenUntilMouseMoves(false)
    }

    // MARK: Pictures and backup, when nothing else is going on

    private var artRunning = false, picturing = false, artTried: Set<UUID> = [], nextBackup = Date.distantPast
    private func background() {
        guard library.state == .open, !queue.isBusy, player?.isPlaying != true, !artRunning, library.backupProgress == nil else { return }
        // Pictures are also made behind the lock: a Mac that serves the library is rarely unlocked itself.
        if !host.isStreaming, let v = library.videos.first(where: { $0.needsArt && !artTried.contains($0.id) && library.status[$0.location] == .connected }) {
            artRunning = true; picturing = true
            Task {
                var stopped = false; do { try await library.makeArtwork(v.id) } catch { stopped = error as? VaultError == .cancelled }
                artRunning = false; picturing = false; if !stopped { artTried.insert(v.id); background() }   // one that was stopped gets another try
            }
            return
        }
        guard isOpen else { return }
        if let id = library.nextSound { artRunning = true; Task { do { try await library.makeSound(id) } catch { if error as? VaultError != .cancelled { problem = "The audio couldn't be converted: \(error.localizedDescription)" } }; artRunning = false; background() }; return }
        guard let b = library.backup, library.isBackupConnected, Date() > nextBackup else { return }
        let last = b.last ?? .distantPast; if -last.timeIntervalSinceNow > 86_400 || library.videos.contains(where: { $0.added > last }) { backUp() }
    }
    func backUp() {
        guard isOpen, library.backupProgress == nil else { return }; backupNote = nil
        Task { do { try await library.backUp() } catch { if error as? VaultError != .cancelled { backupNote = error.localizedDescription }; nextBackup = Date().addingTimeInterval(3600) } }
    }
    func setSound(_ ids: Set<UUID>, _ on: Bool) { attempt { try await self.library.setSound(ids, on); self.background() } }
    /// Videos whose picture is being changed.
    @Published private(set) var making: Set<UUID> = []
    func remakeArt(_ ids: Set<UUID>, random: Bool = false) {
        let ids = ids.subtracting(making); guard !ids.isEmpty else { return }; making.formUnion(ids)
        attempt { defer { self.making.subtract(ids) }; for id in ids { if random { try await self.library.makeRandomArtwork(id) } else { try await self.library.makeArtwork(id) }; self.making.remove(id) } }
    }
    /// Uses the moment on screen for the picture or the start of the clip.
    func useMoment(clip: Bool) {
        guard let p = player, let v = library.videos.first(where: { $0.id == p.video.id }) else { return }; let t = p.time
        attempt { try await self.library.makeArtwork(v.id, at: clip ? v.posterTime : t, clipAt: clip ? t : v.clipStart) }
    }

    // MARK: Importing

    /// The chosen location if it's connected, otherwise the connected one with the most room.
    var importLocation: Location? {
        let ready = library.locations.filter { library.status[$0.id] == .connected }
        if let id = AppSettings.shared.importTo, library.locations.contains(where: { $0.id == id }) { return ready.first { $0.id == id } }
        return ready.max { (library.free[$0.id] ?? 0) < (library.free[$1.id] ?? 0) }
    }
    var canImport: Bool { AppSettings.shared.playsFromMac ? PlayFromMac.isOpen : isOpen }
    func importFiles(_ urls: [URL]) {
        if AppSettings.shared.playsFromMac { return PlayFromMac.send(urls) }
        guard isOpen, !urls.isEmpty else { return }
        Task {
            if importLocation == nil { await library.refreshLocations() }   // just unlocked, or just plugged in
            guard isOpen else { return }
            guard let l = importLocation else { problem = "The location for new videos isn't connected. Connect it, or choose another in Settings › Storage."; return }
            await queue.add(urls, to: l.id)
        }
    }
    func chooseFiles() {
        guard canImport else { return MainWindow.shared.show() }
        let p = NSOpenPanel(); p.allowsMultipleSelection = true; p.canChooseDirectories = true; p.prompt = "Import"; p.message = "Choose videos or folders to import. The originals aren't changed."
        if p.runModal() == .OK { importFiles(p.urls) }
    }
    static func chooseFolder(_ message: String, prompt: String = "Choose", create: Bool = true) -> URL? {
        let p = NSOpenPanel(); p.canChooseDirectories = true; p.canChooseFiles = false; p.canCreateDirectories = create; p.prompt = prompt; p.message = message
        return p.runModal() == .OK ? p.url : nil
    }
    /// Runs something that can fail and shows why if it does.
    func attempt(_ f: @escaping () async throws -> Void) { Task { do { try await f() } catch { problem = error.localizedDescription } } }

    /// Stops cleanly: the unfinished copy is removed and saves are finished.
    func shutDown() async { host.stop(); queue.cancelAll(); await queue.finish(); if library.state == .open { await library.syncNow() }; library.lock(); await library.settle() }
}

/// Pictures shown in the window, kept in memory only and dropped when the library locks.
final class ArtStore {
    private let cache = NSCache<NSUUID, CGImage>(); private var turn = 0
    init() { cache.totalCostLimit = 300 << 20 }
    func clear() { turn += 1; cache.removeAllObjects() }
    func ready(_ v: Video) -> CGImage? { v.poster.flatMap { cache.object(forKey: $0.id as NSUUID) } }
    func picture(_ v: Video, _ l: Library) async -> CGImage? {
        guard let f = v.poster else { return nil }; if let i = ready(v) { return i }; let t = turn
        guard let d = await l.bytes(f, of: v), let i = await Task.detached(operation: { CGImageSourceCreateWithData(d as CFData, [kCGImageSourceShouldCache: false] as CFDictionary).flatMap { CGImageSourceCreateImageAtIndex($0, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) } }).value, t == turn else { return nil }
        cache.setObject(i, forKey: f.id as NSUUID, cost: i.bytesPerRow * i.height); return i
    }
}
