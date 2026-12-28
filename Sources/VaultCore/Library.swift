import Combine
import CryptoKit
import Foundation
import LocalAuthentication

/// The library on this Mac: its state, how it unlocks, and every change to it.
@MainActor public final class Library: ObservableObject {
    public enum State: Equatable { case none, locked, needsNewPasswords, open, moved }
    public enum Status: Equatable { case connected, missing, problem(String) }

    @Published public private(set) var state: State = .none
    @Published public private(set) var videos: [Video] = []
    @Published public private(set) var locations: [Location] = []
    @Published public private(set) var status: [UUID: Status] = [:]
    @Published public private(set) var free: [UUID: Int64] = [:]
    @Published public private(set) var lastBatch: UUID?
    @Published public private(set) var hasTouchID = false
    /// Set when saving on this Mac fails; the app shows it until a save succeeds.
    @Published public private(set) var backup: Backup?
    @Published public internal(set) var backupProgress: (done: Int, of: Int)?
    var openedBackup = false, backupGate: Gate?, artGates: [Gate] = [], isMoving = false
    var libraryID: UUID? { header?.library }
    func forgetFound(_ id: UUID) { found[id] = nil; status[id] = nil; free[id] = nil }
    @Published public private(set) var saveProblem: String?
    @Published public private(set) var devices: [Device] = []
    @Published public private(set) var hasPIN = false
    var pin: String? { catalog.pin }
    var openParts: (UUID, SymmetricKey, Catalog)? { guard state == .open, let header, let key else { return nil }; return (header.library, key, catalog) }
    func removePrevious() { try? FileManager.default.removeItem(at: previous) }

    let folder: URL, hostID: UUID, secret: LocalSecret
    private var header: Header?, key: SymmetricKey?, catalog = Catalog(), found: [UUID: URL] = [:]
    private var syncTask: Task<Void, Never>?, syncAgain = false
    /// Tests use a cheaper password check.
    var slotMemory = Slot.memoryKiB, slotPasses = Slot.passes

    private var file: URL { folder.appending(path: LibraryFile.name) }
    private var previous: URL { folder.appending(path: "library.previous") }
    private var movedFile: URL { folder.appending(path: "library.moved") }
    private var touchFile: URL { folder.appending(path: "touchid.json") }

    public nonisolated static var defaultFolder: URL { URL.applicationSupportDirectory.appending(path: "VideoVault") }

    public init(folder: URL = Library.defaultFolder, secret: LocalSecret? = nil) throws {
        self.folder = folder; self.secret = secret ?? FolderSecret(folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let idFile = folder.appending(path: "this-mac")
        if let s = try? String(contentsOf: idFile, encoding: .utf8), let id = UUID(uuidString: s) { hostID = id }
        else { hostID = UUID(); try hostID.uuidString.write(to: idFile, atomically: true, encoding: .utf8) }
        refreshState()
    }
    private func refreshState() {
        let fm = FileManager.default
        hasTouchID = fm.fileExists(atPath: touchFile.path)
        state = key != nil ? .open : fm.fileExists(atPath: file.path) || fm.fileExists(atPath: previous.path) ? .locked : fm.fileExists(atPath: movedFile.path) ? .moved : .none
    }
    private var memory: (UInt32, UInt32) { (slotMemory, slotPasses) }

    // MARK: Creating

    /// Makes a new, empty library. The words have already been shown and typed back.
    public func create(password: String, emergency: [String], firstLocation parent: URL) async throws {
        guard state == .none || state == .moved else { throw VaultError.io("There is already a library on this Mac.") }
        guard Passwords.isStrongEnough(password) else { throw VaultError.weakPassword }
        let id = UUID(), k = SymmetricKey(size: .bits256), (m, p) = memory, words = emergency.joined(separator: " ")
        let slots = try await Task.detached { [try Slot.make(password, kind: .everyday, key: k, library: id, memory: m, passes: p), try Slot.make(words, kind: .emergency, key: k, library: id, memory: m, passes: p)] }.value
        let place = try await Self.prepare(parent, library: id)
        header = Header(library: id, epoch: 1, generation: 0, host: hostID, slots: slots); key = k; catalog = Catalog(); catalog.locations = [place.0]; found = [place.0.id: place.1]
        do { try save() } catch { try? FileManager.default.removeItem(at: place.1); forget(); throw error }
        removeTouchID(); state = .open; publish(); for l in catalog.locations { status[l.id] = .connected }; await refreshLocations(); await syncNow()
    }

    nonisolated static func prepare(_ parent: URL, library: UUID, named: String = Folder.name) async throws -> (Location, URL) {
        try await Task.detached {
            let dir = parent.appending(path: named), fm = FileManager.default
            guard !fm.fileExists(atPath: dir.path) else { throw VaultError.io(Folder.readMarker(dir) == nil ? "That folder already contains something named \(named). Choose another folder." : "That folder already holds a VideoVault library.") }
            let l = Location(id: UUID(), name: (try? parent.resourceValues(forKeys: [.localizedNameKey]).localizedName) ?? parent.lastPathComponent, path: dir.path, bookmark: nil)
            do {
                try fm.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
                try JSONEncoder().encode(LocationMarker(library: library, location: l.id)).write(to: dir.appending(path: Folder.marker), options: .atomic)
            } catch { throw VaultError.io("VideoVault can't write to that folder: \(error.localizedDescription)") }
            var r = l; r.bookmark = try? dir.bookmarkData(); return (r, dir)
        }.value
    }

    // MARK: Unlocking

    public func unlock(password: String) async throws { try await unlock(password, kind: .everyday) }
    /// Opens the library only far enough to set new passwords; see `finishEmergency`.
    public func unlock(emergency words: String) async throws { try await unlock(words, kind: .emergency) }

    private func unlock(_ secret: String, kind: Slot.Kind) async throws {
        let (url, prev) = (file, previous)
        let (h, k, c) = try await Task.detached { () -> (Header, SymmetricKey, Catalog) in
            // A damaged file falls back to the previous save; a wrong password doesn't.
            do { return try Self.open(url, secret, kind) } catch VaultError.wrongPassword { throw VaultError.wrongPassword } catch let first { do { return try Self.open(prev, secret, kind) } catch VaultError.wrongPassword { throw VaultError.wrongPassword } catch { throw first } }
        }.value
        begin(h, k, c, emergency: kind == .emergency)
    }
    private nonisolated static func open(_ url: URL, _ secret: String, _ kind: Slot.Kind) throws -> (Header, SymmetricKey, Catalog) {
        let d = try Data(contentsOf: url), h = try LibraryFile.header(url)
        guard let s = h.slots.first(where: { $0.kind == kind }) else { throw VaultError.damaged("The library file") }
        let k = try s.open(secret, library: h.library), (h2, c) = try LibraryFile.decode(d, key: k)
        return (h2, k, c)
    }
    private func begin(_ h: Header, _ k: SymmetricKey, _ c: Catalog, emergency: Bool) {
        header = h; key = k; catalog = c
        if emergency { state = .needsNewPasswords } else { publish(); state = .open; writeDeviceFile(); Task { await refreshLocations() } }
    }

    public func unlockWithTouchID(_ context: LAContext) async throws {
        let (t, u, p) = (readLocal(touchFile), file, previous); guard let t else { throw VaultError.touchID("Use your password.") }
        let (h, k, c) = try await Task.detached { () -> (Header, SymmetricKey, Catalog) in
            let slot = try JSONDecoder().decode(TouchIDSlot.self, from: t), k = try slot.open(context)
            let (h, c) = try (try? LibraryFile.decode(Data(contentsOf: u), key: k)) ?? LibraryFile.decode(Data(contentsOf: p), key: k)
            guard h.library == slot.library else { throw VaultError.touchID("Use your password.") }
            return (h, k, c)
        }.value
        begin(h, k, c, emergency: false)
    }
    /// Opens the library with a paired iPhone's help: `wrap` is what only its protected key could work out.
    func unlock(device: Data, wrap: Data) async throws {
        guard state == .locked, wrap.count == 32, let df = readDeviceFile(), let slot = df.slots.first(where: { $0.device == device }) else { throw VaultError.locked }
        let (u, p) = (file, previous)
        let (h, k, c) = try await Task.detached { () -> (Header, SymmetricKey, Catalog) in
            guard let box = try? AES.GCM.SealedBox(combined: slot.sealed), let d = try? AES.GCM.open(box, using: SymmetricKey(data: wrap), authenticating: device) else { throw VaultError.wrongPassword }
            let k = SymmetricKey(data: d), (h, c) = try (try? LibraryFile.decode(Data(contentsOf: u), key: k)) ?? LibraryFile.decode(Data(contentsOf: p), key: k)
            return (h, k, c)
        }.value
        // The list inside the library decides; the one used while locked could have been changed.
        guard state == .locked, h.library == df.library, c.devices.contains(where: { $0.id == device && $0.kind == .phone }) else { throw VaultError.wrongPassword }
        begin(h, k, c, emergency: false)
    }
    public static var touchIDAvailable: Bool { TouchIDSlot.isAvailable }
    public func setTouchID(_ on: Bool) throws {
        guard on else { return removeTouchID() }
        guard state == .open, let key, let header else { throw VaultError.locked }
        try writeLocal(JSONEncoder().encode(TouchIDSlot.make(key, library: header.library)), to: touchFile); hasTouchID = true
    }
    private func removeTouchID() { try? FileManager.default.removeItem(at: touchFile); hasTouchID = false }

    /// Forgets the key and everything it opened.
    public func lock() {
        guard state == .open || state == .needsNewPasswords else { return }
        stopBackup(); stopArtwork()
        // Copies still being updated are finished first. They're already encrypted, so this needs no key.
        if state == .open, let running = syncTask, let h = header, let d = try? Data(contentsOf: file) {
            let dirs = found; lastSync = Task { await running.value; await Task.detached { for (id, dir) in dirs where Folder.matches(dir, library: h.library, location: id) { _ = Folder.sync(dir, header: h, data: d) } }.value }
        }
        forget(); refreshState()
    }
    private var lastSync: Task<Void, Never>?
    /// Waits for saving that was still going on when the library locked. Call before quitting.
    public func settle() async { await lastSync?.value; lastSync = nil }
    private func forget() { key = nil; header = nil; catalog = Catalog(); videos = []; locations = []; lastBatch = nil; backup = nil; devices = []; hasPIN = false; backupProgress = nil; found = [:]; status = [:]; free = [:]; disputed = []; state = .locked }

    /// Confirms who is there without reopening anything, for a window locked while an import runs.
    public func check(password: String) async throws {
        guard let h = header, let slot = h.slots.first(where: { $0.kind == .everyday }) else { throw VaultError.locked }
        _ = try await Task.detached { try slot.open(password, library: h.library) }.value
    }
    public func checkTouchID(_ context: LAContext) async throws {
        guard let t = readLocal(touchFile) else { throw VaultError.touchID("Use your password.") }; let k = key?.data
        guard try await Task.detached(operation: { try JSONDecoder().decode(TouchIDSlot.self, from: t).open(context).data }).value == k else { throw VaultError.touchID("Use your password.") }
    }

    // MARK: Passwords

    public func changePassword(current: String, new: String) async throws {
        guard state == .open, let key, let header else { throw VaultError.locked }
        guard Passwords.isStrongEnough(new) else { throw VaultError.weakPassword }
        try await replace(.everyday, with: new, checking: current, header, key)
    }
    public func changeEmergency(currentPassword: String, words: [String]) async throws {
        guard state == .open, let key, let header else { throw VaultError.locked }
        try await replace(.emergency, with: words.joined(separator: " "), checking: currentPassword, header, key)
    }
    private func replace(_ kind: Slot.Kind, with new: String, checking current: String, _ h: Header, _ k: SymmetricKey) async throws {
        let (m, p) = memory, id = h.library, old = h.slots.first { $0.kind == .everyday }
        let slot = try await Task.detached { _ = try old?.open(current, library: id); return try Slot.make(new, kind: kind, key: k, library: id, memory: m, passes: p) }.value
        guard state == .open, header != nil else { throw VaultError.locked }
        try rekey { $0.removeAll { $0.kind == kind }; $0.append(slot) }; await syncNow()
    }
    /// Gives the library a new key, so an older copy of the library file can't be used to read what comes after it. Only the catalog is encrypted again; the videos have keys of their own.
    func rekey(_ f: (inout [Slot]) -> Void = { _ in }, _ edit: (inout Catalog) -> Void = { _ in }) throws {
        guard state == .open, var h = header, let was = key else { throw VaultError.locked }
        let k = SymmetricKey(size: .bits256), old = (h, was, catalog); f(&h.slots); h.slots = try h.slots.map { try $0.holding(k, library: h.library) }
        edit(&catalog); header = h; key = k; do { try save() } catch { (header, key, catalog) = (old.0, old.1, old.2); throw error }
        removePrevious(); if hasTouchID { do { try setTouchID(true) } catch { removeTouchID() } }; writeDeviceFile(); scheduleSync()
    }

    /// After an emergency unlock: a new library key, a new password and new words. Everything set up before stops working,
    /// including Touch ID and every paired device.
    public func finishEmergency(password: String, words: [String]) async throws {
        guard state == .needsNewPasswords, var h = header else { throw VaultError.locked }
        guard Passwords.isStrongEnough(password) else { throw VaultError.weakPassword }
        let k = SymmetricKey(size: .bits256), id = h.library, (m, p) = memory, w = words.joined(separator: " ")
        h.slots = try await Task.detached { [try Slot.make(password, kind: .everyday, key: k, library: id, memory: m, passes: p), try Slot.make(w, kind: .emergency, key: k, library: id, memory: m, passes: p)] }.value
        guard state == .needsNewPasswords else { throw VaultError.locked }
        let old = (header, key, catalog); header = h; key = k; catalog.devices = []; catalog.hostKey = nil; catalog.pin = nil
        do { try save() } catch { (header, key, catalog) = old; throw error }
        removeDeviceFiles()
        try? FileManager.default.removeItem(at: previous); removeTouchID(); publish(); state = .open
        await refreshLocations(); await syncNow(); try await finishRestore()
    }

    // MARK: Moving to another Mac

    /// What a storage folder says before any password is typed.
    public nonisolated static func holdsLibrary(_ picked: URL) -> URL? {
        [picked, picked.appending(path: Folder.name), picked.appending(path: Folder.backupName)].first { FileManager.default.fileExists(atPath: $0.appending(path: LibraryFile.name).path) }
    }
    /// Opens the library from one of its storage folders and makes this Mac the host.
    public func takeOver(from picked: URL, secret: String, emergency: Bool) async throws {
        guard state != .open, state != .needsNewPasswords else { throw VaultError.io("There is already a library open on this Mac.") }
        guard let dir = Self.holdsLibrary(picked) else { throw VaultError.notALibrary }
        // Also repairs this Mac's own library when its file is damaged, but never replaces a different one.
        if state == .locked, let mine = try? LibraryFile.header(file), (try? LibraryFile.header(dir.appending(path: LibraryFile.name)))?.library != mine.library { throw VaultError.io("This Mac already has a different library.") }
        let kind: Slot.Kind = emergency ? .emergency : .everyday
        let (h, k, c, here) = try await Task.detached { () -> (Header, SymmetricKey, Catalog, UUID?) in let r = try Self.open(dir.appending(path: LibraryFile.name), secret, kind); return (r.0, r.1, r.2, Folder.readMarker(dir)?.location) }.value
        // An old copy must not win over a newer one that's connected.
        let newer = await Task.detached { c.locations.first { l in Folder.find(l, library: h.library).flatMap { try? LibraryFile.header($0.appending(path: LibraryFile.name)) }.map { $0.library == h.library && ($0.epoch, $0.generation) > (h.epoch, h.generation) } ?? false }?.name }.value
        if let newer { throw VaultError.io("There's a newer copy of this library in “\(newer)”. Choose that folder instead.") }
        var n = h; n.epoch += 1; n.host = hostID
        header = n; key = k; catalog = c
        if let here, let i = catalog.locations.firstIndex(where: { $0.id == here }) { catalog.locations[i].path = dir.path; catalog.locations[i].bookmark = try? dir.bookmarkData() }
        if let here, catalog.backup?.place.id == here { catalog.backup?.place.path = dir.path; catalog.backup?.place.bookmark = try? dir.bookmarkData(); openedBackup = true }
        do { try save() } catch { forget(); refreshState(); throw error }
        if (try? LibraryFile.header(movedFile))?.library == h.library { try? FileManager.default.removeItem(at: movedFile) }; removeTouchID()
        if emergency { state = .needsNewPasswords } else { publish(); state = .open; writeDeviceFile(); await refreshLocations(); await syncNow(); try await finishRestore() }
    }
    /// Another Mac is the host now. This Mac's copy is set aside so it can't be used by accident, and never written again.
    private func wasTakenOver() {
        let fm = FileManager.default; if fm.fileExists(atPath: movedFile.path) { try? fm.moveItem(at: movedFile, to: folder.appending(path: "library.moved-\(UUID().uuidString.prefix(8))")) }; try? fm.moveItem(at: file, to: movedFile); try? fm.removeItem(at: previous); removeTouchID(); removeDeviceFiles()
        forget(); state = .moved
    }

    // MARK: Changes

    private func publish() { videos = catalog.videos; locations = catalog.locations; lastBatch = catalog.lastBatch; backup = catalog.backup; devices = catalog.devices; hasPIN = catalog.pin != nil }

    /// Saves on this Mac first, keeping the last save, then updates the copies in each location.
    private func save() throws {
        guard var h = header, let key else { throw VaultError.locked }
        h.generation += 1; let d = try LibraryFile.encode(h, catalog, key: key)
        do {
            if FileManager.default.fileExists(atPath: file.path) { try? FileManager.default.removeItem(at: previous); try? FileManager.default.copyItem(at: file, to: previous) }
            try LibraryFile.write(d, to: file)
        } catch { saveProblem = error.localizedDescription; throw error }
        saveProblem = nil; header = h; if state == .open { publish() }
    }
    func change(_ f: (inout Catalog) throws -> Void) throws {
        guard state == .open else { throw state == .moved ? VaultError.movedToAnotherMac : VaultError.locked }
        let old = catalog; try f(&catalog)
        do { try save() } catch { catalog = old; throw error }
        scheduleSync()
    }
    func edit(_ id: UUID, _ f: (inout Video) -> Void) throws { try change { c in if let i = c.videos.firstIndex(where: { $0.id == id }) { f(&c.videos[i]) } } }
    func add(_ v: Video) throws { try change { $0.videos.append(v); $0.lastBatch = v.batch } }
    public func rename(_ id: UUID, to title: String) throws {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines); guard !t.isEmpty else { return }
        try change { c in if let i = c.videos.firstIndex(where: { $0.id == id }) { c.videos[i].title = t } }
    }
    func setLocation(_ id: UUID, _ to: UUID) throws { try change { c in if let i = c.videos.firstIndex(where: { $0.id == id }) { c.videos[i].location = to } } }
    public func renameLocation(_ id: UUID, to name: String) throws {
        let t = name.trimmingCharacters(in: .whitespacesAndNewlines); guard !t.isEmpty else { return }
        try change { c in if let i = c.locations.firstIndex(where: { $0.id == id }) { c.locations[i].name = t } }
    }
    /// Deletes for good. The library forgets the key first, so even a file that can't be removed is unreadable.
    public func delete(_ ids: Set<UUID>) async throws {
        let gone = videos.filter { ids.contains($0.id) }
        for v in gone where url(v.main, in: v.location) == nil { throw VaultError.unavailable(name(v.location)) }
        let files = gone.flatMap { v in v.files.compactMap { url($0, in: v.location) } }
        try change { c in c.videos.removeAll { ids.contains($0.id) } }
        try? FileManager.default.removeItem(at: previous); await syncNow()
        await Task.detached { for f in files { try? FileManager.default.removeItem(at: f) } }.value
    }

    // MARK: Locations

    func name(_ location: UUID) -> String { catalog.locations.first { $0.id == location }?.name ?? "The location" }
    public func isAvailable(_ v: Video) -> Bool { readable(v.location) != nil }
    /// A location whose library copy can't be saved (a full disk, say) can still be read.
    func readable(_ location: UUID) -> URL? { status[location] == .missing || status[location] == nil ? nil : found[location] }
    /// Where a stored file is now, or nil while its location isn't connected.
    public func url(_ f: StoredFile, in location: UUID) -> URL? { readable(location)?.appending(path: f.fileName) }
    func directory(_ location: UUID) -> URL? { status[location] == .connected ? found[location] : nil }

    public func addLocation(_ parent: URL) async throws {
        guard state == .open, let header else { throw VaultError.locked }
        let (l, dir) = try await Self.prepare(parent, library: header.library)
        do { try change { $0.locations.append(l) } } catch { try? FileManager.default.removeItem(at: dir); throw error }
        found[l.id] = dir; await refreshLocations(); await syncNow()
    }
    /// For a folder that was moved or copied somewhere the app didn't look.
    public func locate(_ id: UUID, at picked: URL) async throws {
        guard state == .open, let header else { throw VaultError.locked }
        guard let dir = [picked, picked.appending(path: Folder.name)].first(where: { Folder.matches($0, library: header.library, location: id) }) else { throw VaultError.io("That folder isn't “\(name(id))”.") }
        try change { c in if let i = c.locations.firstIndex(where: { $0.id == id }) { c.locations[i].path = dir.path; c.locations[i].bookmark = try? dir.bookmarkData() } }
        await refreshLocations(); await syncNow()
    }
    public func removeLocation(_ id: UUID) async throws {
        guard !videos.contains(where: { $0.location == id }) else { throw VaultError.io("Move or delete the videos in “\(name(id))” first.") }
        guard locations.count > 1 else { throw VaultError.io("The library needs at least one location.") }
        let dir = directory(id); try change { c in c.locations.removeAll { $0.id == id } }
        found[id] = nil; status[id] = nil; free[id] = nil
        // Only our own two files, then the folder if nothing else is in it.
        if let dir { await Task.detached { for f in [LibraryFile.name, Folder.marker] { try? FileManager.default.removeItem(at: dir.appending(path: f)) }; rmdir(dir.path) }.value }
        await syncNow()
    }

    /// Looks for every location again. Called on a timer and whenever a drive or share comes or goes.
    public func refreshLocations() async {
        guard state == .open, let header else { return }
        for l in catalog.locations + [catalog.backup?.place].compactMap({ $0 }) {
            let before = status[l.id], (u, f) = await Task.detached { () -> (URL?, Int64?) in let u = Folder.find(l, library: header.library); return (u, u.flatMap(Folder.freeSpace)) }.value
            guard state == .open else { return }
            found[l.id] = u; free[l.id] = f
            if u == nil { status[l.id] = .missing }
            else if before != .connected { if before == nil || before == .missing { status[l.id] = .connected; uncleaned.insert(l.id) }; scheduleSync() }
        }
    }
    var isImporting = false
    /// Another Mac is sending a video.
    var isReceiving = false
    /// How far the conversion that is running has come.
    @Published public internal(set) var soundProgress: Double?
    @Published var soundGate: (UUID, Gate)?
    public var soundVideo: UUID? { soundGate?.0 }
    var soundTried: Set<UUID> = []
    private var uncleaned: Set<UUID> = []

    /// Places whose library file isn't ours: opened on another Mac with the emergency words, or tampered with. Only the person can tell which.
    @Published public private(set) var disputed: Set<UUID> = []
    /// Keeps the other file under a new name and saves this library's own copy again.
    public func putBack(_ id: UUID) async throws {
        guard disputed.contains(id), let dir = found[id] else { return }; let u = dir.appending(path: LibraryFile.name)
        guard Darwin.rename(u.path, dir.appending(path: "library.replaced-\(UUID().uuidString.prefix(8))").path) == 0 else { throw posix("The file could not be set aside") }
        disputed.remove(id); await syncNow()
    }
    /// The person says another Mac has the library now.
    public func handOver() { if state == .open, !disputed.isEmpty { wasTakenOver() } }

    private func scheduleSync() { if syncTask != nil { syncAgain = true; return }; syncTask = Task { await syncOnce(); syncTask = nil; if syncAgain { syncAgain = false; scheduleSync() } } }
    /// Brings every connected copy up to date and waits for it.
    public func syncNow() async { scheduleSync(); while let t = syncTask { await t.value; await Task.yield() } }

    private func syncOnce() async {
        guard state == .open, let h = header, let d = try? Data(contentsOf: file), let key else { return }
        for (id, dir) in found {
            guard Folder.matches(dir, library: h.library, location: id) else { status[id] = .missing; continue }
            let r = await Task.detached { Folder.sync(dir, header: h, data: d) }.value
            guard state == .open else { return }
            switch r {
            case .saved:
                status[id] = .connected; disputed.remove(id)
                if !isImporting, !isReceiving, uncleaned.remove(id) != nil { await Task.detached { Folder.removeUnfinished(dir) }.value }
            case .takenOver:
                // Anyone who can write to the folder can change the readable part, so only a file this library's key opens counts.
                let u = dir.appending(path: LibraryFile.name), real = await Task.detached { (try? LibraryFile.decode(Data(contentsOf: u), key: key)).map { $0.0.epoch > h.epoch || ($0.0.epoch == h.epoch && $0.0.host != h.host) } ?? false }.value
                guard state == .open else { return }; if real { return wasTakenOver() }
                disputed.insert(id); status[id] = .problem("The library file there was replaced by one that this library can't confirm.")
            case .failed(let why): status[id] = .problem(why)
            case .newer(let theirs):
                // This Mac was restored from an older backup: the newer copy wins if it opens with the same key.
                if let (nh, nc) = try? LibraryFile.decode(theirs, key: key), header == h { header = nh; catalog = nc; try? save(); syncAgain = true; return }
                disputed.insert(id); status[id] = .problem("The library file there was replaced by one that this library can't confirm.")
            }
        }
    }
}
