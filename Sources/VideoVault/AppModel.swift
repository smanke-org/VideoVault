import AppKit
import Combine
import LocalAuthentication
import VaultCore

/// What the windows share: the library, the import queue, and when to lock.
final class AppModel: ObservableObject {
    static let isTest = !(ProcessInfo.processInfo.environment["VIDEOVAULT_TEST_DIR"] ?? "").isEmpty
    static let shared = AppModel()

    let library: Library, queue: ImportQueue
    /// The window is locked while an import still has the library open behind it.
    @Published private(set) var isCovered = false
    @Published var problem: String?
    @Published var sidebar: SidebarItem? = .all

    private var lastUse = Date(), watchers: Set<AnyCancellable> = [], timer: Timer?, monitor: Any?

    private init() {
        do {
            if Self.isTest { library = try Library(folder: URL(fileURLWithPath: ProcessInfo.processInfo.environment["VIDEOVAULT_TEST_DIR"]!)) } else { library = try Library() }
        } catch {
            let a = NSAlert(); a.messageText = "VideoVault can't open its folder"; a.informativeText = error.localizedDescription; a.runModal(); exit(1)
        }
        queue = ImportQueue(library)
        library.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }.store(in: &watchers)
        queue.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }.store(in: &watchers)
    }

    func start() {
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown, .scrollWheel, .mouseMoved]) { [weak self] e in self?.lastUse = Date(); return e }
        let ws = NSWorkspace.shared.notificationCenter
        for n in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification, NSWorkspace.sessionDidResignActiveNotification] { ws.publisher(for: n).sink { [weak self] _ in self?.lock() }.store(in: &watchers) }
        DistributedNotificationCenter.default().publisher(for: .init("com.apple.screenIsLocked")).receive(on: RunLoop.main).sink { [weak self] _ in self?.lock() }.store(in: &watchers)
        for n in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] { ws.publisher(for: n).sink { [weak self] _ in Task { await self?.library.refreshLocations() } }.store(in: &watchers) }
        var beats = 0
        timer = .scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in MainActor.assumeIsolated {
            guard let self else { return }; beats += 1
            let limit = AppSettings.shared.autoLockMinutes
            if limit > 0, self.isOpen, -self.lastUse.timeIntervalSinceNow > Double(limit) * 60 { self.lock() }
            if self.isCovered, !self.queue.isBusy { self.isCovered = false; self.library.lock() }
            if beats % 3 == 0 { Task { await self.library.refreshLocations() } }
        } }
    }

    var isOpen: Bool { library.state == .open && !isCovered }
    var canUseEmergency: Bool { !isCovered }

    func lock() {
        guard library.state == .open || library.state == .needsNewPasswords else { return }
        for w in NSApp.windows { if let s = w.attachedSheet { w.endSheet(s) } }
        problem = nil
        if queue.isBusy { isCovered = true } else { queue.clearFinished(); library.lock() }
    }
    func unlock(password: String) async throws {
        if isCovered { try await library.check(password: password); isCovered = false } else { try await library.unlock(password: password) }
        lastUse = Date()
    }
    func unlockWithTouchID() async throws {
        let c = LAContext(); c.localizedReason = "unlock your video library"; c.localizedFallbackTitle = ""
        if isCovered { try await library.checkTouchID(c); isCovered = false } else { try await library.unlockWithTouchID(c) }
        lastUse = Date()
    }

    // MARK: Importing

    /// The chosen location if it's connected, otherwise the connected one with the most room.
    var importLocation: Location? {
        let ready = library.locations.filter { library.status[$0.id] == .connected }
        if let id = AppSettings.shared.importTo, library.locations.contains(where: { $0.id == id }) { return ready.first { $0.id == id } }
        return ready.max { (library.free[$0.id] ?? 0) < (library.free[$1.id] ?? 0) }
    }
    func importFiles(_ urls: [URL]) {
        guard isOpen, !urls.isEmpty else { return }
        Task {
            if importLocation == nil { await library.refreshLocations() }   // just unlocked, or just plugged in
            guard isOpen else { return }
            guard let l = importLocation else { problem = "The location for new videos isn't connected. Connect it, or choose another in Settings › Storage."; return }
            await queue.add(urls, to: l.id)
        }
    }
    func chooseFiles() {
        guard isOpen else { return MainWindow.shared.show() }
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
    func shutDown() async { queue.cancelAll(); await queue.finish(); if library.state == .open { await library.syncNow() }; library.lock(); await library.settle() }
}

enum SidebarItem: Hashable { case all, lastImport, location(UUID) }
