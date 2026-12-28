import Foundation
import Link

/// Videos on their way in from another Mac. Each piece is encrypted before it touches the disk, with a key that is only
/// ever in memory, so what a crash or a pulled cable leaves behind can't be read. Then it's imported like any original.
@MainActor final class Receiving {
    private final class One { let start: SendStart, device: Data, url: URL, place: UUID, writer: VaultWriter; let id = UUID()
        var have = 0, writing = false, item: UUID?, seen = Date(), end: SendState?
        init(_ s: SendStart, _ d: Data, _ u: URL, _ p: UUID) throws { start = s; device = d; url = u; place = p; writer = try VaultWriter(url: u) } }
    private var all: [UUID: One] = [:]; private let library: Library
    var queue: ImportQueue?
    /// Where new videos go, or an error the other Mac can show.
    var place: () async throws -> UUID = { throw LinkError.refused("The Mac with the library isn't taking videos.") }
    init(_ l: Library) { library = l }
    var isBusy: Bool { all.values.contains { $0.end == nil } }

    func start(_ s: SendStart, from d: Data) async throws -> SendState {
        guard queue != nil, s.size > 0, s.size < 1 << 46, s.fingerprint.count == 32, !s.name.isEmpty, s.name.utf8.count < 1024, !s.name.contains("/"), !s.name.contains("\0") else { throw LinkError.refused("That file can't be sent.") }
        if !s.again, let v = library.videos.first(where: { $0.fingerprint == s.fingerprint }) { return SendState(id: UUID(), phase: .duplicate, message: v.title) }
        if let o = all.values.first(where: { $0.device == d && $0.end == nil && $0.item == nil && $0.start.fingerprint == s.fingerprint && $0.start.size == s.size && $0.start.changed == s.changed }) { o.seen = Date(); return state(o) }
        guard all.values.count(where: { $0.device == d && $0.end == nil }) < 4 else { throw LinkError.refused("Too many videos are being sent at once.") }
        let p = try await place(); guard let dir = library.directory(p) else { throw LinkError.refused("The location for new videos isn't connected to the Mac with the library.") }
        // Room for what arrives and for the finished copy beside it.
        let need = Int64(s.size) * 2 + Int64(s.size / 25) + 400_000_000
        if let free = Folder.freeSpace(dir), free < need { throw LinkError.refused(VaultError.noSpace(needed: need, free: free).localizedDescription) }
        library.isReceiving = true; let o = try One(s, d, dir.appending(path: UUID().uuidString.lowercased() + ".vv.part"), p); all[o.id] = o; return state(o)
    }
    func take(_ id: UUID, at: Int, _ b: Data, from d: Data) async throws -> SendState {
        let o = try find(id, d); guard o.item == nil, o.end == nil else { return state(o) }
        // A piece that already arrived, or one after a gap, is answered with where to go on.
        guard at == o.have, !o.writing else { return state(o) }; guard !b.isEmpty, at + b.count <= o.start.size else { throw LinkError.refused("That piece doesn't fit.") }
        o.writing = true; defer { o.writing = false }; nonisolated(unsafe) let w = o.writer
        do { try await Task.detached { try b.withUnsafeBytes { try w.write($0) } }.value } catch { finish(o, SendState(id: id, phase: .failed, message: error.localizedDescription)); return state(o) }
        if o.end == nil { o.have += b.count; o.seen = Date() } else { try? FileManager.default.removeItem(at: o.url) }
        return state(o)
    }
    func end(_ id: UUID, from d: Data) async throws -> SendState {
        let o = try find(id, d); guard o.item == nil, o.end == nil, !o.writing, let queue else { return state(o) }
        guard o.have == o.start.size else { return state(o) }; o.writing = true; defer { o.writing = false }
        nonisolated(unsafe) let w = o.writer; let u = o.url, print = o.start.fingerprint
        do {
            let f = try await Task.detached { () -> StoredFile in let f = try w.finish(); guard try Media.fingerprint(VaultReader(url: u, file: f, fromDisk: true)) == print else { throw VaultError.media("The video changed on its way here. Send it again.") }; return f }.value
            guard o.end == nil else { return state(o) }
            o.item = queue.add(sealed: f, at: u, name: o.start.name, batch: o.start.batch, to: o.place, allowDuplicate: o.start.again)
        } catch { finish(o, SendState(id: id, phase: .failed, message: error.localizedDescription)) }
        return state(o)
    }
    func look(_ id: UUID, from d: Data) throws -> SendState { state(try find(id, d)) }
    func cancel(_ id: UUID, from d: Data) throws { let o = try find(id, d); if let i = o.item { queue?.cancel(i) } else if o.end == nil { finish(o, SendState(id: id, phase: .cancelled)) } }

    private func find(_ id: UUID, _ d: Data) throws -> One { guard let o = all[id], o.device == d else { throw LinkError.refused(SendState.ended) }; return o }
    private func finish(_ o: One, _ s: SendState) { o.end = s; o.seen = Date(); if o.item == nil { try? FileManager.default.removeItem(at: o.url) }; library.isReceiving = isBusy }
    private func state(_ o: One) -> SendState {
        o.seen = Date(); if let e = o.end { return e }; guard let i = o.item else { return SendState(id: o.id, have: o.have, progress: Double(o.have) / Double(o.start.size)) }
        let s = Self.state(o, queue?.items.first { $0.id == i }); if ![.waiting, .copying, .verifying].contains(s.phase) { finish(o, s) }; return s
    }
    private static func state(_ o: One, _ i: ImportItem?) -> SendState {
        let n = o.start.size; guard let i else { return SendState(id: o.id, have: n, phase: .done, progress: 1) }   // cleared from the list
        switch i.phase {
        case .waiting: return SendState(id: o.id, have: n, phase: .waiting)
        case .copying: return SendState(id: o.id, have: n, phase: .copying, progress: i.progress)
        case .verifying: return SendState(id: o.id, have: n, phase: .verifying, progress: i.progress)
        case .done: return SendState(id: o.id, have: n, phase: .done, progress: 1, message: i.notStored.isEmpty ? nil : "Not kept: " + i.notStored.joined(separator: ", "))
        case .duplicate(let t): return SendState(id: o.id, have: n, phase: .duplicate, message: t)
        case .failed(let t): return SendState(id: o.id, have: n, phase: .failed, message: t)
        case .cancelled: return SendState(id: o.id, have: n, phase: .cancelled)
        }
    }
    /// A Mac that never came back loses its place after half a day. Imports that have begun go on without it.
    func tidy() {
        for o in all.values where o.end == nil && o.item != nil { let was = o.seen; _ = state(o); if o.end == nil { o.seen = was } }
        for o in all.values where !o.writing && o.item == nil && -o.seen.timeIntervalSinceNow > 43_200 || o.end != nil && -o.seen.timeIntervalSinceNow > 3600 { if o.end == nil { finish(o, SendState(id: o.id, phase: .cancelled)) }; all[o.id] = nil }
    }
    func removeAll(of d: Data? = nil) { for o in all.values where (d == nil || o.device == d) && o.item == nil { if o.end == nil { finish(o, SendState(id: o.id, phase: .cancelled)) }; all[o.id] = nil } }
}
