import Foundation
import Network
import Testing
import Link
@testable import MacClient
@testable import VaultCore

private let fixtures = URL(fileURLWithPath: ProcessInfo.processInfo.environment["VV_FIXTURES"] ?? "/nonexistent"), fm = FileManager.default

@MainActor private func until(_ s: Double, _ f: () -> Bool) async -> Bool { let e = Date().addingTimeInterval(s); while Date() < e { if f() { return true }; try? await Task.sleep(for: .milliseconds(20)) }; return f() }

/// Stands between two Macs and cuts every connection after so many bytes.
private final class Cutter: @unchecked Sendable {
    let l: NWListener, q = DispatchQueue(label: "cutter"); var open: [NWConnection] = [], cuts = 0, blocked = false; let after: Int
    init(to port: UInt16, after: Int) throws {
        self.after = after; l = try NWListener(using: .tcp); l.newConnectionHandler = { [unowned self] a in
            if blocked { return a.cancel() }
            let b = NWConnection(host: "127.0.0.1", port: .init(rawValue: port)!, using: .tcp); a.start(queue: q); b.start(queue: q); open += [a, b]; pipe(a, b, 0); pipe(b, a, 0) }
        l.start(queue: q)
    }
    private func pipe(_ a: NWConnection, _ b: NWConnection, _ n: Int) {
        a.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [self] d, _, end, e in
            let n = n + (d?.count ?? 0); if let d { b.send(content: d, completion: .idempotent) }
            if end || e != nil || n > after { if n > after { cuts += 1 }; a.cancel(); b.cancel() } else { pipe(a, b, n) } }
    }
    func block(_ on: Bool) { q.sync { blocked = on; if on { for c in open { c.cancel() }; open = [] } } }
}

@MainActor @Suite(.serialized) struct SendTests {
    private func rig() async throws -> (HostRig, ImportQueue, Sender) {
        let r = try HostRig(); try await r.ready(); let q = ImportQueue(r.lib); r.host.takesVideos(q) { r.lib.locations[0].id }; return (r, q, Sender())
    }
    private func disk(_ r: HostRig) -> [String] { ((fm.enumerator(atPath: r.root.appending(path: "disk").path)?.allObjects as? [String]) ?? []).filter { $0.hasSuffix(".vv") || $0.hasSuffix(".part") } }
    private func open(_ r: HostRig) async throws -> String { try await PhoneLink.open(r.phoneLink) { r.keys } }

    @Test func videosArriveWhole() async throws {
        let (r, q, s) = try await rig(); let names = ["full.mkv", "old.wmv", "rec.ts", "junk.mkv", "audio.m4a"], src = names.map { fixtures.appending(path: $0) }, was = try src.map { try Data(contentsOf: $0) }
        s.use(r.phoneLink, token: try await open(r)); await s.add(src); await s.finish()
        let bad = Set(names.suffix(2)); #expect(s.items.count == 5); for i in s.items where !bad.contains(i.name) { if case .done = i.phase {} else { Issue.record("\(i.name) \(i.phase)") } }
        for i in s.items where bad.contains(i.name) { if case .failed = i.phase {} else { Issue.record("\(i.name) \(i.phase)") } }
        #expect(r.lib.videos.count == 3); #expect(!disk(r).contains { $0.hasSuffix(".part") }); #expect(try src.map { try Data(contentsOf: $0) } == was)
        // The same as when they're imported on the Mac itself.
        let d = try HostRig(); try await d.ready(Array(names.prefix(3)))
        for v in d.lib.videos { let o = try #require(r.lib.videos.first { $0.originalName == v.originalName }); #expect(o.title == v.title && o.fingerprint == v.fingerprint && o.main.length == v.main.length && o.tracks == v.tracks && o.duration == v.duration && o.companion?.length == v.companion?.length) }
        // Sent before: noticed before anything travels, unless it's wanted twice.
        s.clearFinished(); await s.add([src[0]]); await s.finish(); #expect(s.items[0].phase == .duplicate("full")); s.retry(s.items[0].id, again: true); await s.finish(); #expect(r.lib.videos.count == 4)
        #expect(await until(3) { !q.isBusy && !r.host.isReceiving }); await d.done(); await r.done()
    }
    @Test func dropoutsAndLocking() async throws {
        let (r, _, s) = try await rig(); let c = try Cutter(to: r.host.port, after: 30 << 20); #expect(await until(5) { c.l.port != nil && c.l.port!.rawValue != 0 })
        let link = HostLink(me: r.phone, host: r.phoneLink.host, port: c.l.port!.rawValue, hosts: ["127.0.0.1"]), big = fixtures.appending(path: "longindex.mp4")
        s.use(link, token: try await open(r)); await s.add([big]); #expect(await until(30) { (s.items.first?.progress ?? 0) > 0.3 && s.items.first?.phase == .sending })
        // What has arrived so far is on the disk, and none of it can be read there.
        let part = try #require(disk(r).first { $0.hasSuffix(".part") }), stored = try Data(contentsOf: r.root.appending(path: "disk/\(part)")), plain = try Data(contentsOf: big)
        for at in [2 << 20, 5 << 20, 9 << 20] { #expect(stored.range(of: plain.subdata(in: at..<at + 24)) == nil) }
        // Cut off for a while, then the library is locked on the Mac: it waits, and goes on after it's opened again.
        c.block(true); #expect(await until(5) { s.trouble != nil }); let had = s.items[0].progress; r.host.endAll(); c.block(false)
        #expect(await until(15) { s.trouble == "Open the library to go on sending." }); #expect(s.items[0].progress >= had)
        s.use(link, token: try await open(r)); #expect(await until(5) { s.items[0].progress >= had }); await s.finish(); if case .done = s.items[0].phase {} else { Issue.record("\(s.items[0].phase)") }
        #expect(c.cuts > 2); let v = try #require(r.lib.videos.first); #expect(v.fingerprint == (try Media.fingerprint(big).0)); #expect(!disk(r).contains { $0.hasSuffix(".part") }); await r.done()
    }
    @Test func cancelingCleansUp() async throws {
        let (r, _, s) = try await rig(); s.use(r.phoneLink, token: try await open(r)); s.pause(true); await s.add([fixtures.appending(path: "longindex.mov")]); s.pause(false)
        #expect(await until(20) { (s.items.first?.progress ?? 0) > 0.05 }); s.cancelAll(); #expect(await until(5) { disk(r).isEmpty && !r.host.isReceiving }); #expect(r.lib.videos.isEmpty)
        // The host quits halfway: nothing stays behind either.
        s.clearFinished(); await s.add([fixtures.appending(path: "longindex.mov")]); #expect(await until(20) { (s.items.first?.progress ?? 0) > 0.05 }); r.host.stop(); #expect(await until(5) { disk(r).isEmpty }); s.cancelAll(); await r.done()
    }
    @Test func onlyWhatFits() async throws {
        let (r, _, _) = try await rig(); let t = try await open(r), d = try Data(contentsOf: fixtures.appending(path: "movtext.mp4")), print = try Media.fingerprint(fixtures.appending(path: "movtext.mp4")).0, l = r.phoneLink!
        func offer(_ n: String = "a.mp4", _ size: Int? = nil, _ f: Data? = nil) -> SendStart { SendStart(name: n, size: size ?? d.count, changed: .distantPast, fingerprint: f ?? print, batch: UUID(), again: false) }
        for o in [offer(""), offer("../a.mp4"), offer("a.mp4", 0), offer("a.mp4", -5), offer("a.mp4", 1 << 45), offer("a.mp4", nil, Data(count: 5)), offer(String(repeating: "x", count: 2000))] { #expect(await fails { let _: SendState = try await l.call("/s/\(t)/send/start", o) }) }
        #expect(disk(r).isEmpty)
        // A TV may play, not add. Nor may anyone reach into another device's transfer.
        let tv = try #require(try await r.letIn().token); #expect(await fails { let _: SendState = try await r.tvLink.call("/s/\(tv)/send/start", offer()) })
        let s: SendState = try await l.call("/s/\(t)/send/start", offer()), p = "/s/\(t)/send/\(s.id)"; #expect(await fails { _ = try await r.tvLink.data("/s/\(tv)/send/\(s.id)") })
        let half = d.count / 2; var x: SendState = try await l.push("\(p)/\(half)", d.suffix(from: half)); #expect(x.have == 0)   // a gap
        x = try await l.push("\(p)/0", d.prefix(half)); #expect(x.have == half); x = try await l.push("\(p)/0", d.prefix(half)); #expect(x.have == half)   // twice
        #expect(await fails { let _: SendState = try await l.push("\(p)/\(half)", Data(count: d.count)) }); #expect(await fails { let _: SendState = try await l.push("\(p)/-1", Data(count: 5)) }); #expect(await fails { let _: SendState = try await l.push("\(p)/\(half)", Data(count: SendState.piece + 5000)) })
        x = try await l.push("\(p)/end", Data("{}".utf8)); #expect(x.phase == .receiving)   // not all there
        x = try await l.push("\(p)/\(half)", Data(count: d.count - half)); x = try await l.push("\(p)/end", Data("{}".utf8)); #expect(x.phase == .failed); #expect(disk(r).isEmpty); #expect(r.lib.videos.isEmpty); await r.done()
    }
}
