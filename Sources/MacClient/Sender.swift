import Foundation
import Link

/// Sends videos from this Mac to the one that holds the library. A dropped connection only pauses it: the other Mac says
/// how much has arrived, and it goes on from there. Originals are only ever read.
@MainActor final class Sender: ObservableObject {
    struct Item: Identifiable {
        enum Phase: Equatable { case waiting, sending, importing, verifying, done(String?), duplicate(String), failed(String), cancelled }
        let id = UUID()
        let url: URL, batch: UUID
        var phase = Phase.waiting, progress = 0.0, again = false
        var there: UUID?
        var name: String { url.lastPathComponent }
        var isFinished: Bool { switch phase { case .waiting, .sending, .importing, .verifying: false; default: true } }
    }
    @Published private(set) var items: [Item] = []
    @Published private(set) var isPaused = false
    /// Why nothing moves at the moment.
    @Published private(set) var trouble: String?
    var isBusy: Bool { items.contains { !$0.isFinished } }
    private var link: HostLink?, token = "", refused = "", runner: Task<Void, Never>?, followers: [UUID: Task<Void, Never>] = [:], awake: NSObjectProtocol?
    var arrived: () -> Void = {}
    /// Nothing is left to send, so the way in isn't needed any longer.
    var idle: () -> Void = {}

    /// The library was opened, which lets sending start or go on.
    func use(_ l: HostLink, token t: String) { link = l; token = t; if trouble != nil { trouble = nil }; start() }
    func add(_ urls: [URL]) async {
        let files = await Task.detached { VideoFiles.expand(urls) }.value, b = UUID()
        items += files.map { Item(url: $0, batch: b) }; start()
    }
    func pause(_ p: Bool) { isPaused = p; if !p { start() } }
    func cancel(_ id: UUID) {
        guard let i = items.firstIndex(where: { $0.id == id }), !items[i].isFinished else { return }
        items[i].phase = .cancelled; followers.removeValue(forKey: id)?.cancel()
        if let u = items[i].there, let link, !token.isEmpty { let p = path("send/\(u.uuidString)/cancel"); Task { _ = try? await link.data(p) } }
    }
    func cancelAll() { for i in items { cancel(i.id) }; isPaused = false }
    func clearFinished() { items.removeAll(where: \.isFinished) }
    func retry(_ id: UUID, again: Bool = false) { guard let i = items.firstIndex(where: { $0.id == id }), items[i].isFinished else { return }; items[i].phase = .waiting; items[i].progress = 0; items[i].there = nil; items[i].again = again; start() }
    func forget() { cancelAll(); items = []; token = ""; link = nil }
    /// Used by tests.
    func finish() async { while isBusy, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(50)) } }

    private func path(_ s: String) -> String { "/s/\(token)/\(s)" }
    private func phase(_ id: UUID) -> Item.Phase? { items.first { $0.id == id }?.phase }
    private func set(_ id: UUID, _ p: Item.Phase, _ x: Double = 0) { if let i = items.firstIndex(where: { $0.id == id }), !items[i].isFinished { items[i].phase = p; items[i].progress = x } }
    private func start() {
        guard runner == nil, isBusy else { return }
        awake = ProcessInfo.processInfo.beginActivity(options: [.idleSystemSleepDisabled, .userInitiatedAllowingIdleSystemSleep], reason: "Sending to another Mac")
        runner = Task {
            while isBusy {
                // One is sent while the other Mac still imports the one before it.
                if followers.count < 2, let i = items.first(where: { $0.phase == .waiting }) { await run(i) } else { try? await Task.sleep(for: .milliseconds(200)) }
            }
            if let a = awake { ProcessInfo.processInfo.endActivity(a); awake = nil }; runner = nil; trouble = nil; idle()
        }
    }
    /// Asks until there's an answer. Only a refusal ends it; a dropout or a locked library is waited out.
    private func patiently<T>(_ id: UUID, _ f: (HostLink) async throws -> T) async throws -> T {
        var wait = 0.5
        while true {
            while isPaused, phase(id).map({ $0 != .cancelled }) ?? false { try await Task.sleep(for: .milliseconds(200)) }
            guard let p = phase(id), p != .cancelled else { throw CancellationError() }
            guard let link, !token.isEmpty, token != refused else { trouble = "Open the library to go on sending."; try await Task.sleep(for: .milliseconds(300)); continue }
            let used = token
            do { let x = try await f(link); if trouble != nil { trouble = nil }; return x }
            catch let e as LinkError {
                switch e { case .refused: throw e
                case .locked: refused = used
                default: trouble = "Waiting for the other Mac…"; try await Task.sleep(for: .seconds(wait)); wait = min(10, wait * 2) }
            } catch is CancellationError { throw CancellationError() }
            catch { try Task.checkCancellation(); trouble = "Waiting for the other Mac…"; try await Task.sleep(for: .seconds(wait)); wait = min(10, wait * 2) }
        }
    }
    private struct Gone: LocalizedError { var errorDescription: String? { "The original changed or went away while it was being sent." } }
    private func run(_ item: Item) async {
        let id = item.id, url = item.url; set(id, .sending)
        do {
            let (file, size, date, print) = try await Task.detached { () -> (FileHandle, Int, Date, Data) in
                let f = try FileHandle(forReadingFrom: url), n = Int(try f.seekToEnd())
                return (f, n, try Self.changed(f), try VideoFiles.fingerprint(size: n) { try f.seek(toOffset: UInt64($0)); return try f.read(upToCount: $1) ?? Data() })
            }.value
            defer { try? file.close() }; guard size > 0 else { throw LinkError.failed("This file is empty.") }
            let offer = SendStart(name: item.name, size: size, changed: date, fingerprint: print, batch: item.batch, again: item.again)
            func begin() async throws -> SendState { let s: SendState = try await patiently(id) { try await $0.call(path("send/start"), offer) }; if s.phase != .duplicate, let i = items.firstIndex(where: { $0.id == id }) { items[i].there = s.id }; return s }
            var s = try await begin(), stuck = 0
            while s.phase == .receiving {
                let at = s.have; set(id, .sending, Double(at) / Double(size))
                do {
                    if at >= size {
                        guard try await Task.detached(operation: { try Self.changed(file) }).value == date else { throw Gone() }
                        s = try await patiently(id) { try await $0.push(path("send/\(s.id.uuidString)/end"), Data("{}".utf8)) }
                    } else {
                        let d = try await Task.detached { try file.seek(toOffset: UInt64(at)); return try file.read(upToCount: min(SendState.piece, size - at)) ?? Data() }.value
                        guard d.count == min(SendState.piece, size - at) else { throw Gone() }
                        s = try await patiently(id) { try await $0.push(path("send/\(s.id.uuidString)/\(at)"), d) }
                    }
                    // The same piece again: the other Mac is still busy with it.
                    if s.have == at, s.phase == .receiving { stuck += 1; if stuck > 300 { throw LinkError.failed("The other Mac stopped taking this video.") }; try await Task.sleep(for: .milliseconds(100)) } else { stuck = 0 }
                } catch LinkError.refused(let why) where why == SendState.ended { s = try await begin() }   // VideoVault was reopened there
            }
            follow(id, s)
        } catch is CancellationError { set(id, .cancelled) } catch LinkError.refused(let w) where w.isEmpty { set(id, .failed("Update VideoVault on the Mac with the library first.")) }
        catch { if error is Gone, let u = items.first(where: { $0.id == id })?.there, let link { let p = path("send/\(u.uuidString)/cancel"); _ = try? await link.data(p) }; set(id, .failed(error.localizedDescription)) }
    }
    nonisolated private static func changed(_ f: FileHandle) throws -> Date {
        var s = stat(); guard fstat(f.fileDescriptor, &s) == 0 else { throw LinkError.failed("This file couldn't be opened.") }; return Date(timeIntervalSince1970: Double(s.st_mtimespec.tv_sec) + Double(s.st_mtimespec.tv_nsec) / 1e9)
    }
    /// It has all arrived; the other Mac imports it.
    private func follow(_ id: UUID, _ first: SendState) {
        if show(id, first) { return }
        followers[id] = Task {
            var s = first; defer { followers[id] = nil }
            do { while !show(id, s) { try await Task.sleep(for: .milliseconds(700)); let u = s.id; s = try await patiently(id) { try await $0.call(path("send/\(u.uuidString)")) } } }
            catch is CancellationError {} catch { set(id, .failed("The other Mac was closed before it finished. Look in the library before sending this again.")) }
        }
    }
    /// Whether that was the last word on it.
    private func show(_ id: UUID, _ s: SendState) -> Bool {
        switch s.phase {
        case .receiving, .waiting: set(id, .importing); return false
        case .copying: set(id, .importing, s.progress); return false
        case .verifying: set(id, .verifying, s.progress); return false
        case .done: set(id, .done(s.message), 1); arrived(); return true
        case .duplicate: set(id, .duplicate(s.message ?? "")); return true
        case .failed: set(id, .failed(s.message ?? "It couldn't be imported.")); return true
        case .cancelled: set(id, .cancelled); return true
        }
    }
}
