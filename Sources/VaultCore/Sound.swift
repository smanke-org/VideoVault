import Foundation

/// Sound converted ahead of time for devices, so the Mac doesn't have to do it during playback.
/// The file holds exactly the pieces the Mac would otherwise make, one after another, then a table saying where each begins. The video's own file is never changed.
struct SoundTable: Codable {
    /// `starts` has the header, every piece, and the end of the last one.
    struct Track: Codable { var index: Int, channels: Int, rate: Int, starts: [Int] }
    var format = 1
    var piece: Int64, tracks: [Track]
}
final class SoundFile: @unchecked Sendable {
    private let reader: VaultReader, table: SoundTable
    init(_ u: URL, _ f: StoredFile) throws {
        reader = try VaultReader(url: u, file: f, ahead: 2); let bad = VaultError.media("The converted sound can't be read.")
        guard f.length > 8 else { throw bad }; let n = try Self.read(reader, f.length - 8, 8).reduce(0) { $0 << 8 | Int($1) }; guard n > 0, n < 64 << 20, n <= f.length - 8 else { throw bad }
        table = try JSONDecoder().decode(SoundTable.self, from: Self.read(reader, f.length - 8 - n, n)); guard table.format == 1, table.piece == Streamer.piece else { throw bad }
    }
    private static func read(_ r: VaultReader, _ at: Int, _ n: Int) throws -> Data {
        var d = Data(); d.reserveCapacity(n); while d.count < n { let c = try r.read(at: at + d.count, max: n - d.count); guard !c.isEmpty else { throw VaultError.media("The converted sound can't be read.") }; d.append(c) }; return d
    }
    /// Nil when this track isn't here in the wanted form; the Mac then converts it live.
    func piece(_ s: Streamer.Sound, _ i: Int?, of count: Int) throws -> Data? {
        guard let t = table.tracks.first(where: { $0.index == s.index }), t.channels == s.channels, t.rate == s.rate, t.starts.count == count + 2 else { return nil }
        let k = i.map { $0 + 1 } ?? 0; guard k >= 0, k + 1 < t.starts.count, t.starts[k] >= 0, t.starts[k] < t.starts[k + 1], t.starts[k + 1] <= reader.length else { return nil }
        return try Self.read(reader, t.starts[k], t.starts[k + 1] - t.starts[k])
    }

    /// Nil when every track can already go out as it is.
    static func make(_ s: Streamer, in dir: URL, gate: Gate, progress: @escaping @Sendable (Double) -> Void) async throws -> StoredFile? {
        let list = Array(s.sounds.enumerated()).filter { !$1.copy }; guard !list.isEmpty else { return nil }
        let need = Int64(list.reduce(0.0) { $0 + s.video.duration * Double($1.element.rate * $1.element.channels * 3) }) + 200_000_000
        if let free = Folder.freeSpace(dir), free < need { throw VaultError.noSpace(needed: need, free: free) }
        let tmp = dir.appending(path: UUID().uuidString.lowercased() + ".vv.part"); var ok = false; defer { if !ok { try? FileManager.default.removeItem(at: tmp) } }
        let w = try VaultWriter(url: tmp); var table = SoundTable(piece: Streamer.piece, tracks: []), at = 0, done = 0; let all = max(1, list.reduce(0) { $0 + (s.pieces("a", $1.offset)?.count ?? 0) })
        func put(_ d: Data) throws { try d.withUnsafeBytes { try w.write($0) }; at += d.count }
        for (n, x) in list {
            let count = s.pieces("a", n)?.count ?? 0; var starts = [at]; try put(s.live("a", n, nil)); starts.append(at)
            for from in stride(from: 0, to: count, by: 3) {   // three at a time, so a device that's watching still gets its turn
                try gate.pass(); let part = from..<min(count, from + 3)
                let made = try await withThrowingTaskGroup(of: (Int, Data).self) { g in
                    for i in part { g.addTask(priority: .utility) { (i, try s.live("a", n, i)) } }
                    var m: [Int: Data] = [:]; for try await (i, d) in g { m[i] = d }; return m
                }
                for i in part { try put(made[i]!); starts.append(at) }
                done += part.count; progress(Double(done) / Double(all))
            }
            table.tracks.append(.init(index: x.index, channels: x.channels, rate: x.rate, starts: starts))
        }
        let t = try JSONEncoder().encode(table); try put(t); try put(Data((0..<8).reversed().map { UInt8(t.count >> ($0 * 8) & 255) }))
        let f = try w.finish(), r = try VaultReader(url: tmp, file: f, fromDisk: true); var c = 0; while c * chunkSize < f.length { try gate.pass(); _ = try r.chunk(c); c += 1 }
        guard rename(tmp.path, dir.appending(path: f.fileName).path) == 0 else { throw posix("The converted sound could not be saved") }; ok = true; Folder.syncDirectory(dir); return f
    }
}

extension Video {
    /// Sound Apple's player can't take as it is. The Mac converts it, live or ahead of time.
    public var needsSound: Bool { tracks.contains { $0.kind == .audio && $0.stored && !["aac", "ac3", "eac3"].contains($0.codec) } }
}
extension Library {
    /// Asks for converted sound, or takes it away again. The work itself is done in the background, and goes on after a lock or a restart.
    public func setSound(_ ids: Set<UUID>, _ on: Bool) async throws {
        let old = videos.filter { ids.contains($0.id) }
        if on { try change { c in for i in c.videos.indices where ids.contains(c.videos[i].id) && c.videos[i].needsSound { c.videos[i].wantsSound = true; c.videos[i].soundFailed = false } }; return }
        if let s = soundGate, ids.contains(s.0) { s.1.cancel() }
        let files = old.compactMap { v in v.sound.flatMap { url($0, in: v.location) } }
        try change { c in for i in c.videos.indices where ids.contains(c.videos[i].id) { c.videos[i].wantsSound = false; c.videos[i].soundFailed = false; c.videos[i].sound = nil } }
        await syncNow(); await Task.detached { for f in files { try? FileManager.default.removeItem(at: f) } }.value
    }
    /// The next video waiting for its sound.
    public var nextSound: UUID? { videos.first { $0.wantsSound && $0.sound == nil && !$0.soundFailed && !soundTried.contains($0.id) && status[$0.location] == .connected }?.id }

    public func makeSound(_ id: UUID) async throws {
        guard state == .open, let v = videos.first(where: { $0.id == id }), v.wantsSound, v.sound == nil else { return }
        guard !isMoving, soundGate == nil else { throw VaultError.cancelled }
        guard let dir = directory(v.location), let u = url(v.main, in: v.location) else { throw VaultError.unavailable(name(v.location)) }
        let g = Gate(); artGates.append(g); soundGate = (id, g); soundProgress = 0; defer { artGates.removeAll { $0 === g }; soundGate = nil; soundProgress = nil }
        let made: StoredFile?
        do {
            guard let x = await bytes(v.index, of: v) else { throw VaultError.io("The video could not be read") }
            made = try await Task.detached(priority: .utility) { [weak self] in
                let show: @Sendable (Double) -> Void = { [weak self] p in Task { @MainActor [weak self] in if let self, self.soundGate?.1 === g { self.soundProgress = p } } }
                return try await SoundFile.make(Streamer(v, main: u, companion: nil, index: x), in: dir, gate: g, progress: show)
            }.value
        } catch {
            // A drive that went away or a full disk can work later; a track that can't be decoded won't.
            if error as? VaultError != .cancelled { soundTried.insert(id) }; if case VaultError.media = error, state == .open { try? edit(id) { $0.soundFailed = true } }; throw error
        }
        guard let made else { try edit(id) { $0.wantsSound = false }; return }
        func drop() { try? FileManager.default.removeItem(at: dir.appending(path: made.fileName)) }
        guard state == .open, !isMoving, let now = videos.first(where: { $0.id == id }), now.location == v.location, now.wantsSound else { drop(); throw VaultError.cancelled }
        do { try edit(id) { $0.sound = made } } catch { drop(); throw error }
        await syncNow()
    }
}
