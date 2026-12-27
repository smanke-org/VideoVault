import CMedia
import Combine
import CryptoKit
import Foundation

/// Carries pause and cancel into the media code, which runs on its own thread.
final class Gate: @unchecked Sendable {
    private let c = NSCondition(); private var paused = false, cancelled = false; private(set) var error: Error?
    func set(paused p: Bool) { c.lock(); paused = p; c.broadcast(); c.unlock() }
    func cancel() { c.lock(); cancelled = true; c.broadcast(); c.unlock() }
    func fail(_ e: Error) { c.lock(); if error == nil { error = e }; c.unlock() }
    /// Waits while paused; throws once cancelled.
    func pass() throws { c.lock(); defer { c.unlock() }; while paused && !cancelled { c.wait() }; if cancelled { throw VaultError.cancelled } }
}

/// A few sandboxed readers kept running for one video.
final class ReaderPool: @unchecked Sendable { let p: OpaquePointer?; init(encodes: Bool = false) { p = cm_pool_new(encodes ? 1 : 0) }; deinit { cm_pool_free(p) } }

private final class WriteBox { let w: VaultWriter, gate: Gate, progress: (Int) -> Void; var pool: ReaderPool?
    init(_ w: VaultWriter, _ g: Gate, _ p: @escaping (Int) -> Void) { self.w = w; gate = g; progress = p }
    var io: cm_io { cm_io(ctx: Unmanaged.passUnretained(self).toOpaque(), read: nil, write: { c, p, n in
        let b = Unmanaged<WriteBox>.fromOpaque(c!).takeUnretainedValue()
        do { try b.gate.pass(); try b.w.write(UnsafeRawBufferPointer(start: p, count: Int(n))); b.progress(b.w.length); return n } catch { b.gate.fail(error); return -1 }
    }, seek: { c, o, w in
        let b = Unmanaged<WriteBox>.fromOpaque(c!).takeUnretainedValue().w
        if w == 0x10000 { return Int64(b.length) }; guard w == SEEK_SET, o >= 0 else { return -1 }; b.seek(Int(o)); return o
    }, pool: pool?.p) } }
/// Lets the media code read an encrypted file as if it were plain. Decrypted bytes stay in memory.
final class ReadBox { let r: VaultReader, gate: Gate?, progress: ((Int) -> Void)?; var pos = 0
    let pool: ReaderPool?
    init(_ r: VaultReader, gate: Gate? = nil, pool: ReaderPool? = nil, progress: ((Int) -> Void)? = nil) { self.r = r; self.pool = pool; self.gate = gate; self.progress = progress }
    var io: cm_io { cm_io(ctx: Unmanaged.passUnretained(self).toOpaque(), read: { c, p, n in
        let b = Unmanaged<ReadBox>.fromOpaque(c!).takeUnretainedValue()
        do { try b.gate?.pass(); let d = try b.r.read(at: b.pos, max: Int(n)); d.copyBytes(to: p!, count: d.count); b.pos += d.count; b.progress?(b.pos); return Int32(d.count) } catch { b.gate?.fail(error); return -1 }
    }, write: nil, seek: { c, o, w in
        let b = Unmanaged<ReadBox>.fromOpaque(c!).takeUnretainedValue()
        let p: Int64; switch w { case 0x10000: return Int64(b.r.length)
        case SEEK_SET: p = o; case SEEK_CUR: p = Int64(b.pos) + o; case SEEK_END: p = Int64(b.r.length) + o; default: return -1 }
        guard p >= 0, p < 1 << 50 else { return -1 }; b.pos = Int(p); return p
    }, pool: pool?.p) } }

private func text<T>(_ t: T) -> String { withUnsafeBytes(of: t) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) } }

enum Media {
    static let extensions: Set<String> = ["mkv", "mp4", "m4v", "mov", "avi", "wmv", "asf", "ts", "m2ts", "mts", "mpg", "mpeg", "vob", "webm", "flv", "f4v", "3gp", "3g2", "ogv", "ogm", "divx", "mxf", "rm", "rmvb", "mk3d", "m2v", "dv", "wtv", "nut", "y4m"]

    /// Enough of the file to recognize it again without reading all of it.
    static func fingerprint(_ url: URL) throws -> (Data, Int) {
        let f = try FileHandle(forReadingFrom: url); defer { try? f.close() }
        let size = Int(try f.seekToEnd()), part = 262_144; var h = SHA256(); withUnsafeBytes(of: UInt64(size).littleEndian) { h.update(bufferPointer: $0) }
        for i in 0..<16 { try f.seek(toOffset: UInt64(max(0, size - part) / 15 * i)); h.update(data: try f.read(upToCount: part) ?? Data()) }
        return (Data(h.finalize()), size)
    }
    static func message(_ r: Int32, _ gate: Gate) -> Error {
        if let e = gate.error { return e }
        let e = String(cString: cm_err(r)); if r == CM_GONE { return VaultError.media("This file is damaged in a way that stopped the video reader, so it wasn't imported.") }
        return VaultError.media(r == CM_MISMATCH ? "The stored copy didn't match the original, so it was discarded." : e.contains("Stream not found") ? "No video was found in this file." : e.contains("Decoder not found") ? "This file is damaged, protected, or in an unknown format." : e.contains("Input/output") || e.contains("Invalid data") ? "This file is incomplete or damaged." : "This file couldn't be read: \(e)")
    }

    struct Stored { var main: StoredFile, companion: StoredFile?, index: StoredFile, container: Video.Container, duration: Double, tracks: [Track], chapters: [Chapter] }

    /// Copies, saves, reads back and compares one file. On any problem nothing is left behind.
    static func store(_ src: URL, size: Int, in dir: URL, gate: Gate, phase: @escaping (ImportItem.Phase, Double) -> Void) throws -> Stored {
        // The reader gets the open file, never its name or a way to open another.
        let fd = open(src.path, O_RDONLY | O_CLOEXEC); guard fd >= 0 else { throw posix("This file couldn't be opened") }; defer { close(fd) }
        let pool = ReaderPool(), hint = strdup("x." + String(src.pathExtension.lowercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) }.prefix(8))); defer { free(hint); withExtendedLifetime(pool) {} }
        let from = cm_src(fd: fd, name: hint, pool: pool.p); var info = cm_info(); defer { cm_info_free(&info) }
        var r = cm_probe(from, &info); guard r >= 0 else { throw message(r, gate) }
        let need = Int64(size) + Int64(size / 50) + 200_000_000
        if let free = Folder.freeSpace(dir), free < need { throw VaultError.noSpace(needed: need, free: free) }
        var made: [URL] = [], keep = false; defer { if !keep { for u in made { try? FileManager.default.removeItem(at: u) } } }
        func part() -> URL { let u = dir.appending(path: UUID().uuidString.lowercased() + ".vv.part"); made.append(u); return u }

        var main = part(), mainFile: StoredFile?, comp: URL?, compFile: StoredFile?
        for delay in Int32(0)...12 {   // how far pictures are reordered isn't always declared correctly
            let w = WriteBox(try VaultWriter(url: main), gate) { phase(.copying, min(1, Double($0) / Double(max(size, 1)))) }
            var c: WriteBox?; if info.has_companion != 0 { comp = part(); c = WriteBox(try VaultWriter(url: comp!, headChunks: 256), gate) { _ in } }
            r = cm_import(from, w.io, c?.io ?? cm_io(), delay, &info)
            if r == CM_REORDER, delay < 12 { for u in made { try? FileManager.default.removeItem(at: u) }; made = []; main = part(); comp = nil; continue }
            guard r >= 0 else { throw message(r, gate) }
            mainFile = try w.w.finish(); compFile = try c?.w.finish(); break
        }
        guard let mainFile else { throw VaultError.media("The order of the pictures in this file couldn't be worked out.") }

        // Read back from the disk and compare with what came out of the original.
        func check(_ u: URL, _ f: StoredFile, _ place: Int32) throws {
            let b = ReadBox(try VaultReader(url: u, file: f, fromDisk: true), gate: gate, pool: pool) { p in if place == CM_MAIN { phase(.verifying, min(1, Double(p) / Double(max(f.length, 1)))) } }
            r = withExtendedLifetime(b) { cm_verify(b.io, place, &info) }; guard r >= 0 else { throw message(r, gate) }
        }
        try check(main, mainFile, Int32(CM_MAIN)); if let comp, let compFile { try check(comp, compFile, Int32(CM_COMPANION)) }

        // Keyframe times are too many for the catalog, so they get a small encrypted file of their own.
        let idx = part(), iw = try VaultWriter(url: idx)
        try UnsafeRawBufferPointer(start: info.keyframes, count: Int(info.nkeyframes) * 8).withMemoryRebound(to: UInt8.self) { try iw.write(UnsafeRawBufferPointer($0)) }
        let idxFile = try iw.finish(); try gate.pass()

        for (u, f) in [(main, Optional(mainFile)), (idx, idxFile)] + (comp.map { [($0, compFile)] } ?? []) {
            let to = dir.appending(path: f!.fileName); guard rename(u.path, to.path) == 0 else { throw posix("The copy could not be saved") }; made.append(to)
        }
        Folder.syncDirectory(dir); keep = true
        let tracks = (0..<Int(info.ntracks)).map { i -> Track in let t = info.tracks[i]
            return Track(kind: [.video, .audio, .subtitle, .font][Int(t.kind)], codec: text(t.codec), profile: text(t.profile), language: text(t.language), title: text(t.title), width: Int(t.width), height: Int(t.height), channels: Int(t.channels), sampleRate: Int(t.sample_rate), bitDepth: Int(t.bit_depth), hdr: Int(t.hdr), dolbyVision: Int(t.dolby_vision), fps: t.fps, isDefault: t.is_default != 0, isForced: t.is_forced != 0, stored: t.place >= 0) }
        return Stored(main: mainFile, companion: compFile, index: idxFile, container: [.mp4, .mov, .mkv][Int(info.container)], duration: info.duration, tracks: tracks,
                      chapters: (0..<Int(info.nchapters)).map { Chapter(start: info.chapters[$0].start, end: info.chapters[$0].end, title: text(info.chapters[$0].title)) })
    }

    /// Copies an encrypted file as it is and reads the copy back before it counts.
    static func copyEncrypted(_ from: URL, _ f: StoredFile, to dir: URL, gate: Gate) throws {
        let tmp = dir.appending(path: f.id.uuidString.lowercased() + ".vv.part"); var ok = false; defer { if !ok { try? FileManager.default.removeItem(at: tmp) } }
        let i = Darwin.open(from.path, O_RDONLY | O_CLOEXEC); guard i >= 0 else { throw posix("The video could not be opened") }; defer { close(i) }
        try? FileManager.default.removeItem(at: tmp)
        let o = Darwin.open(tmp.path, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, 0o600); guard o >= 0 else { throw posix("The copy could not be created") }; defer { close(o) }
        var buf = [UInt8](repeating: 0, count: 4 << 20)
        while true { try gate.pass(); let n = read(i, &buf, buf.count); if n < 0 { throw posix("The video could not be read") }; if n == 0 { break }
            var d = 0; while d < n { let w = buf.withUnsafeBytes { write(o, $0.baseAddress! + d, n - d) }; if w < 0 { throw posix("The copy could not be written") }; d += w } }
        try flush(o)
        let r = try VaultReader(url: tmp, file: f, fromDisk: true); var c = 0; while c * chunkSize < f.length { try gate.pass(); _ = try r.chunk(c); c += 1 }
        guard rename(tmp.path, dir.appending(path: f.fileName).path) == 0 else { throw posix("The copy could not be saved") }; ok = true
    }
}

public struct ImportItem: Identifiable, Equatable, Sendable {
    public enum Phase: Equatable, Sendable { case waiting, copying, verifying, done, duplicate(String), failed(String), cancelled }
    public let id = UUID()
    public let url: URL, batch: UUID
    public var phase: Phase = .waiting, progress = 0.0, allowDuplicate = false
    /// Tracks the library couldn't keep, so the user knows before removing an original.
    public var notStored: [String] = []
    public var name: String { url.lastPathComponent }
    public var isFinished: Bool { switch phase { case .waiting, .copying, .verifying: false; default: true } }
}

/// Imports one file at a time. Originals are only ever read.
@MainActor public final class ImportQueue: ObservableObject {
    @Published public private(set) var items: [ImportItem] = []
    @Published public private(set) var isPaused = false
    public var isBusy: Bool { items.contains { !$0.isFinished } }
    private let library: Library; private var gate: Gate?, runner: Task<Void, Never>?, current: UUID?
    /// Asks for converted sound for every new video that needs it.
    public var convertSound = false
    public init(_ l: Library) { library = l }

    /// Files and folders dropped together are one import, which is what the Last Import playlist shows.
    public func add(_ urls: [URL], to location: UUID) async {
        let files = await Task.detached { () -> [URL] in
            var out: [URL] = []
            for u in urls {
                var dir: ObjCBool = false; guard FileManager.default.fileExists(atPath: u.path, isDirectory: &dir) else { continue }
                if !dir.boolValue { out.append(u); continue }
                let e = FileManager.default.enumerator(at: u, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles, .skipsPackageDescendants])
                while let f = e?.nextObject() as? URL { if Media.extensions.contains(f.pathExtension.lowercased()), (try? f.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true { out.append(f) } }
            }
            return out.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        }.value
        let batch = UUID(); target[batch] = location; items += files.map { ImportItem(url: $0, batch: batch) }; start()
    }
    private var target: [UUID: UUID] = [:]

    public func pause(_ p: Bool) { isPaused = p; gate?.set(paused: p) }
    public func cancel(_ id: UUID) { guard let i = items.firstIndex(where: { $0.id == id }), !items[i].isFinished else { return }; if id == current { gate?.cancel() } else { items[i].phase = .cancelled } }
    public func cancelAll() { for i in items { cancel(i.id) }; if isPaused { pause(false) } }
    public func clearFinished() { items.removeAll(where: \.isFinished) }
    public func retry(_ id: UUID, allowDuplicate: Bool = false) { guard let i = items.firstIndex(where: { $0.id == id }), items[i].isFinished else { return }; items[i].phase = .waiting; items[i].progress = 0; items[i].allowDuplicate = allowDuplicate; start() }
    /// Used by tests and before quitting.
    public func finish() async { while let r = runner { await r.value; await Task.yield() } }

    private func start() { guard runner == nil else { return }; library.isImporting = true
        runner = Task { while let i = items.first(where: { $0.phase == .waiting }) { await run(i) }; library.isImporting = false; runner = nil } }
    private func set(_ id: UUID, _ p: ImportItem.Phase, _ x: Double = 0) { if let i = items.firstIndex(where: { $0.id == id }) { items[i].phase = p; items[i].progress = x } }

    private func run(_ item: ImportItem) async {
        let g = Gate(); g.set(paused: isPaused); gate = g; current = item.id; defer { gate = nil; current = nil }
        set(item.id, .copying)
        do {
            await library.syncNow()   // notices here if another Mac took over
            guard library.state == .open else { throw library.state == .moved ? VaultError.movedToAnotherMac : VaultError.locked }
            let loc = target[item.batch] ?? UUID(); guard let dir = library.directory(loc) else { throw VaultError.unavailable(library.name(loc)) }
            let src = item.url, (print, size) = try await Task.detached { try Media.fingerprint(src) }.value
            if !item.allowDuplicate, let v = library.videos.first(where: { $0.fingerprint == print }) { set(item.id, .duplicate(v.title)); return }
            let id = item.id; nonisolated(unsafe) var last = Date.distantPast
            let s = try await Task.detached { [weak self] in try Media.store(src, size: size, in: dir, gate: g) { p, x in
                guard -last.timeIntervalSinceNow > 0.1 else { return }; last = Date(); Task { @MainActor in if self?.current == id { self?.set(id, p, x) } } } }.value
            var v = Video(id: UUID(), title: src.deletingPathExtension().lastPathComponent, originalName: src.lastPathComponent, added: Date(), batch: item.batch, location: loc, container: s.container, duration: s.duration,
                          main: s.main, companion: s.companion, index: s.index, tracks: s.tracks, chapters: s.chapters, fingerprint: print)
            v.wantsSound = convertSound && v.needsSound
            do { try library.add(v) } catch { for f in v.files { try? FileManager.default.removeItem(at: dir.appending(path: f.fileName)) }; throw error }
            current = nil; set(id, .done, 1)
            if let i = items.firstIndex(where: { $0.id == id }) { items[i].notStored = s.tracks.filter { !$0.stored }.map { "\($0.codec) \($0.kind.rawValue)" } }
        } catch { current = nil; set(item.id, error as? VaultError == .cancelled ? .cancelled : .failed(error.localizedDescription)) }
    }
}

extension Library {
    /// Moves videos to another location: copy, check the copy, record it, and only then remove the old files.
    public func move(_ ids: Set<UUID>, to target: UUID, progress: @escaping (Int, Int) -> Void = { _, _ in }) async throws {
        guard let to = directory(target) else { throw VaultError.unavailable(name(target)) }
        let list = videos.filter { ids.contains($0.id) && $0.location != target }; isImporting = true; isMoving = true; stopArtwork(); defer { isImporting = false; isMoving = false }
        for (n, was) in list.enumerated() {
            guard let v = videos.first(where: { $0.id == was.id }) else { continue }
            progress(n, list.count); guard let from = readable(v.location) else { throw VaultError.unavailable(name(v.location)) }
            if let f = Folder.freeSpace(to), f < v.sizeOnDisk + 200_000_000 { throw VaultError.noSpace(needed: Int64(v.sizeOnDisk), free: f) }
            try await Task.detached { let g = Gate(); do { for f in v.files { try Media.copyEncrypted(from.appending(path: f.fileName), f, to: to, gate: g) } } catch { for f in v.files { try? FileManager.default.removeItem(at: to.appending(path: f.fileName)) }; throw error } }.value
            do { try setLocation(v.id, target) } catch { for f in v.files { try? FileManager.default.removeItem(at: to.appending(path: f.fileName)) }; throw error }
            await syncNow(); await Task.detached { for f in v.files { try? FileManager.default.removeItem(at: from.appending(path: f.fileName)) } }.value
        }
        progress(list.count, list.count)
    }
}
