import Foundation

/// A second copy of everything, still encrypted. There is no export, so without it the library can be the only copy.
extension Library {
    public func setBackup(_ parent: URL) async throws {
        guard state == .open, let id = libraryID else { throw VaultError.locked }
        guard backup == nil else { throw VaultError.io("There is already a backup. Remove it first.") }
        let (l, dir) = try await Self.prepare(parent, library: id, named: Folder.backupName)
        do { try change { $0.backup = Backup(place: l, last: nil) } } catch { try? FileManager.default.removeItem(at: dir); throw error }
        await refreshLocations(); await syncNow()
    }
    /// Stops backing up. The files stay where they are, for the person to delete.
    public func forgetBackup() throws { guard backupProgress == nil else { throw VaultError.io("Wait for the backup to finish.") }; let id = backup?.place.id; try change { $0.backup = nil }; if let id { forgetFound(id) } }
    public var isBackupConnected: Bool { backup.map { directory($0.place.id) != nil } ?? false }
    /// Videos with no complete copy in the backup yet, as of the last look.
    public func backUp() async throws {
        guard state == .open, backupProgress == nil, let b = backup else { return }
        guard let dir = directory(b.place.id) else { throw VaultError.unavailable(b.place.name) }
        backupProgress = (0, videos.count); defer { backupProgress = nil }
        var skipped: Set<UUID> = [], done = 0
        for v in videos {
            guard state == .open, backup?.place.id == b.place.id else { throw VaultError.cancelled }
            backupProgress = (done, max(videos.count, done)); done += 1
            // What the catalog says now: artwork or a location can change while earlier videos are copied.
            guard let v = videos.first(where: { $0.id == v.id }) else { continue }
            let need = await Task.detached { v.files.filter { f in ((try? FileManager.default.attributesOfItem(atPath: dir.appending(path: f.fileName).path)[.size]) as? Int) != f.sizeOnDisk } }.value
            if need.isEmpty { continue }
            guard let from = readable(v.location) else { skipped.insert(v.id); continue }
            let size = need.reduce(0) { $0 + $1.sizeOnDisk }; if let f = Folder.freeSpace(dir), f < size + 200_000_000 { throw VaultError.noSpace(needed: Int64(size), free: f) }
            let g = Gate(); backupGate = g; defer { backupGate = nil }
            do { try await Task.detached { for f in need { try Media.copyEncrypted(from.appending(path: f.fileName), f, to: dir, gate: g) } }.value } catch {
                // Deleted, moved, or given a new picture meanwhile: the next backup takes care of it.
                if state == .open, let n = videos.first(where: { $0.id == v.id }), n.files == v.files, n.location == v.location { throw error }
            }
        }
        guard state == .open else { throw VaultError.cancelled }
        if skipped.isEmpty { try change { $0.backup?.last = Date() } }
        await syncNow()
        // Files of deleted videos go only after the new library copy is in place. Only our own naming, never anything else.
        let keep = Set(videos.flatMap(\.files).map(\.fileName))
        await Task.detached { for n in (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [] where n.hasSuffix(".vv") && UUID(uuidString: String(n.dropLast(3))) != nil && !keep.contains(n) { try? FileManager.default.removeItem(at: dir.appending(path: n)) } }.value
        if !skipped.isEmpty { throw VaultError.io("\(skipped.count == 1 ? "1 video wasn't" : "\(skipped.count) videos weren't") backed up because the storage isn't connected.") }
    }
    /// Makes the backup folder ordinary storage, and uses its copies for every video whose own storage can't be reached.
    /// Returns how many videos that brought back. A new backup should be set up afterward.
    @discardableResult public func useBackup() async throws -> Int {
        guard state == .open, let b = backup else { throw VaultError.locked }
        guard backupProgress == nil else { throw VaultError.io("Wait for the backup to finish.") }
        guard let dir = directory(b.place.id) else { throw VaultError.unavailable(b.place.name) }
        let lost = videos.filter { !isAvailable($0) }
        let back = await Task.detached { Set(lost.filter { v in v.files.allSatisfy { ((try? FileManager.default.attributesOfItem(atPath: dir.appending(path: $0.fileName).path)[.size]) as? Int) == $0.sizeOnDisk } }.map(\.id)) }.value
        let kept = Set(videos.filter { !back.contains($0.id) }.map(\.location))
        try change { c in
            for i in c.videos.indices where back.contains(c.videos[i].id) { c.videos[i].location = b.place.id }
            c.locations.removeAll { !kept.contains($0.id) && status[$0.id] == .missing }
            c.locations.append(b.place); c.backup = nil
        }
        await refreshLocations(); await syncNow(); return back.count
    }
    /// After opening a library from its backup folder on a Mac.
    func finishRestore() async throws { if openedBackup { openedBackup = false; try await useBackup() } }
    /// Stops a backup in progress, before quitting or locking. What was already copied is kept.
    public func stopBackup() { backupGate?.cancel() }
}
