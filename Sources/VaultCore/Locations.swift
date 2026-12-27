import Foundation

/// The readable label in each storage folder. It only says which library and location the folder belongs to.
struct LocationMarker: Codable, Equatable {
    var format = 1
    var library: UUID, location: UUID
}

/// File work on a storage folder. Runs off the main thread, because a sleeping drive or a lost NAS can take a while to answer.
enum Folder {
    static let name = "VideoVault", backupName = "VideoVault Backup", marker = "location.json"

    static func matches(_ dir: URL, library: UUID, location: UUID) -> Bool {
        guard let d = try? Data(contentsOf: dir.appending(path: marker)), let m = try? JSONDecoder().decode(LocationMarker.self, from: d) else { return false }
        return m.library == library && m.location == location
    }
    static func readMarker(_ dir: URL) -> LocationMarker? { (try? Data(contentsOf: dir.appending(path: marker))).flatMap { try? JSONDecoder().decode(LocationMarker.self, from: $0) } }

    /// Finds the folder again: where it was, where its bookmark points, or the same place on another mounted volume.
    /// It only counts if its label matches, so nothing is written into an empty mount point.
    static func find(_ l: Location, library: UUID) -> URL? {
        let ok = { (u: URL) in matches(u, library: library, location: l.id) }
        let was = URL(fileURLWithPath: l.path); if ok(was) { return was }
        if let b = l.bookmark { var stale = false; if let u = try? URL(resolvingBookmarkData: b, options: [.withoutUI, .withoutMounting], bookmarkDataIsStale: &stale), ok(u) { return u } }
        let parts = was.pathComponents, tail = parts.count > 3 && parts[1] == "Volumes" ? parts.dropFirst(3).joined(separator: "/") : Folder.name
        for v in FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: .skipHiddenVolumes) ?? [] { let u = v.appending(path: tail); if ok(u) { return u } }
        return nil
    }
    static func freeSpace(_ dir: URL) -> Int64? {
        let v = try? dir.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        if let n = v?.volumeAvailableCapacityForImportantUsage, n > 0 { return n }
        return v?.volumeAvailableCapacity.map(Int64.init)
    }
    /// Unfinished copies left by a crash or a pulled cable. Only our own naming, never anything else in the folder.
    static func removeUnfinished(_ dir: URL) {
        for f in (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [] where f.hasSuffix(".vv.part") && UUID(uuidString: String(f.dropLast(8))) != nil { try? FileManager.default.removeItem(at: dir.appending(path: f)) }
    }
    static func syncDirectory(_ dir: URL) { let fd = open(dir.path, O_RDONLY); if fd >= 0 { fsync(fd); close(fd) } }

    enum SyncResult: Equatable { case saved, takenOver, newer(Data), failed(String) }
    /// Saves the encrypted library file next to the videos, unless another Mac has taken the library over.
    static func sync(_ dir: URL, header: Header, data: Data) -> SyncResult {
        let url = dir.appending(path: LibraryFile.name)
        if FileManager.default.fileExists(atPath: url.path) {
            do {
                let there = try LibraryFile.header(url)
                guard there.library == header.library else { return .failed("Another library is in this folder.") }
                if there.epoch > header.epoch || (there.epoch == header.epoch && there.host != header.host) { return .takenOver }
                if there.epoch == header.epoch {
                    if there.generation == header.generation, (try? Data(contentsOf: url)) == data { return .saved }
                    if there.generation > header.generation, let d = try? Data(contentsOf: url) { return .newer(d) }
                }
            } catch VaultError.damaged { /* a damaged copy is replaced by the good one */ } catch { return .failed(error.localizedDescription) }
        }
        do { try LibraryFile.write(data, to: url); syncDirectory(dir); return .saved } catch { return .failed(error.localizedDescription) }
    }
}
