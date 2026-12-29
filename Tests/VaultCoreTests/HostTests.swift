import AVFoundation
import CryptoKit
import Foundation
@testable import Link
import Network
import Testing
@testable import VaultCore

private let fixtures = URL(fileURLWithPath: ProcessInfo.processInfo.environment["VV_FIXTURES"] ?? "/nonexistent"), fm = FileManager.default, password = "correct horse battery"

/// Stands in for an iPhone's Secure Enclave.
struct SoftKeys: PhoneKeys {
    let a = P256.Signing.PrivateKey(), u = P256.KeyAgreement.PrivateKey()
    var approve: Data { a.publicKey.x963Representation }; var unlock: Data { u.publicKey.x963Representation }
    func sign(_ d: Data) throws -> Data { try a.signature(for: d).derRepresentation }
    func secret(with e: Data) throws -> SharedSecret { try u.sharedSecretFromKeyAgreement(with: P256.KeyAgreement.PublicKey(x963Representation: e)) }
}
@MainActor private func until(_ s: Double, _ f: () -> Bool) async -> Bool { let e = Date().addingTimeInterval(s); while Date() < e { if f() { return true }; try? await Task.sleep(for: .milliseconds(20)) }; return f() }
func fails(_ f: () async throws -> Void) async -> Bool { do { try await f(); return false } catch { return true } }

@MainActor final class HostRig {
    static var next: UInt16 = 18_800
    let root = fm.temporaryDirectory.appending(path: "vvhost-\(UUID().uuidString)"), keys = SoftKeys(), phone: LinkIdentity, tv: LinkIdentity
    var phoneLink: HostLink!, tvLink: HostLink!, lib: Library, host: RemoteHost
    init() throws {
        try fm.createDirectory(at: root.appending(path: "disk"), withIntermediateDirectories: true); Self.next += 1
        lib = try Library(folder: root.appending(path: "mac")); lib.slotMemory = 65_536; lib.slotPasses = 1; host = RemoteHost(lib, port: Self.next); phone = try LinkIdentity(.init()); tv = try LinkIdentity(.init())
    }
    func ready(_ names: [String] = []) async throws {
        try await lib.create(password: password, emergency: Passwords.newEmergencyWords(), firstLocation: root.appending(path: "disk"))
        if !names.isEmpty { let q = ImportQueue(lib); await q.add(names.map { $0.hasPrefix("/") ? URL(fileURLWithPath: $0) : fixtures.appending(path: $0) }, to: lib.locations[0].id); await q.finish(); #expect(q.items.allSatisfy { $0.phase == .done }) }
        host.start(); try await pairPhone(); try await pairTV()
    }
    func local(_ p: Paired) -> Paired { var p = p; p.hosts = ["127.0.0.1"]; return p }
    func pairPhone() async throws {
        try host.startPairing(); var c = try #require(host.code); c.hosts = ["127.0.0.1"]; try? await Task.sleep(for: .milliseconds(300))
        let c1 = c; async let p = PhoneLink.pair(c1, me: phone, name: "Test iPhone", keys: keys); #expect(await until(5) { host.newPhone != nil }); host.answerPhone(true); phoneLink = local(try await p).link(phone)
    }
    func pairTV() async throws {
        let c = TVCode(name: "Den TV", id: tv.id, secret: randomBytes(16)); try await PhoneLink.add(c, phoneLink, keys: keys)
        let p = try #require(await TVLink.claim(.hostPort(host: "127.0.0.1", port: .init(rawValue: host.port)!), c, me: tv)); tvLink = local(p).link(tv)
    }
    /// The TV asks, the iPhone allows, the TV gets its session.
    func letIn(allow: Bool = true) async throws -> UnlockResult {
        let t: UnlockTicket = try await tvLink.call("/unlock/ask"), w: Waiting = try await phoneLink.call("/waiting"), a = try #require(w.asks.first { $0.id == t.id })
        try await PhoneLink.answer(a, allow: allow, w, phoneLink, keys: keys); return try await tvLink.call("/unlock/result/\(t.id)")
    }
    func done() async { host.stop(); lib.lock(); await lib.settle(); try? fm.removeItem(at: root) }
}

@Suite(.serialized) @MainActor struct HostTests {
    @Test func convertedSoundIsWhatPlaysLive() async throws {
        let r = try HostRig(); defer { try? fm.removeItem(at: r.root) }; let l = r.lib
        try await l.create(password: password, emergency: Passwords.newEmergencyWords(), firstLocation: r.root.appending(path: "disk"))
        let q = ImportQueue(l); q.convertSound = true; await q.add(["full.mkv", "h264wma.mkv", "movtext.mp4"].map { fixtures.appending(path: $0) }, to: l.locations[0].id); await q.finish()
        let dir = r.root.appending(path: "disk/VideoVault"); func names() -> Set<String> { Set((try? fm.contentsOfDirectory(atPath: dir.path)) ?? []).filter { $0.contains(".vv.") || $0.hasSuffix(".vv") } }
        let before = names(); #expect(l.videos.contains(where: \.needsSound) && l.videos.contains { !$0.needsSound }); #expect(l.videos.allSatisfy { $0.wantsSound == $0.needsSound })
        while let id = l.nextSound { try await l.makeSound(id) }
        for v in l.videos where v.needsSound {
            let f = try #require(v.sound), x = try #require(await l.bytes(v.index, of: v)), m = l.url(v.main, in: v.location)!, a = try Streamer(v, main: m, companion: nil, index: x), b = try Streamer(v, main: m, companion: nil, index: x, sound: l.url(f, in: v.location)), file = try SoundFile(l.url(f, in: v.location)!, f)
            #expect(a.sounds.contains { !$0.copy })
            for (n, s) in a.sounds.enumerated() where !s.copy { let c = a.pieces("a", n)!.count
                for i in [nil] + (0..<c).map(Optional.some) { let live = try a.live("a", n, i); #expect(try file.piece(s, i, of: c) == live); #expect(try b.piece("a", n, i) == live) }
                #expect(try file.piece(s, 0, of: c + 1) == nil) }
        }
        #expect(!names().contains { $0.hasSuffix(".part") }); #expect(!before.isEmpty); #expect(names().count == before.count + l.videos.count(where: \.needsSound))
        // Taking it away restores the folder exactly; the video itself was never touched.
        let ids = Set(l.videos.map(\.id)); try await l.setSound(ids, false); #expect(names() == before); #expect(l.nextSound == nil)
        // Locking in the middle leaves nothing behind, and the wish is still there afterwards.
        try await l.setSound(ids, true); let id = try #require(l.nextSound), t = Task { try await l.makeSound(id) }; while l.soundVideo == nil { await Task.yield() }; l.lock(); #expect(await fails { try await t.value }); await l.settle()
        #expect(names() == before); try await l.unlock(password: password); #expect(await until(5) { l.nextSound == id })
    }
    @Test func pairingAndUnlocking() async throws {
        let r = try HostRig(); try await r.ready(["full.mkv"]); #expect(r.lib.devices.map(\.name).sorted() == ["Den TV", "Test iPhone"])
        // A paired TV sees nothing until it's let in, and only with its own token.
        #expect(await fails { _ = try await r.tvLink.data("/s/none/library") })
        #expect(try await r.letIn(allow: false).denied)
        let t = try #require(try await r.letIn().token), l: RemoteLibrary = try await r.tvLink.call("/s/\(t)/library"); #expect(l.videos.count == 1); #expect(l.lists.contains { $0.id == "last" })
        #expect(try await r.tvLink.data("/s/\(t)/library/\(l.version)").isEmpty)
        #expect(await fails { _ = try await r.phoneLink.data("/s/\(t)/library") })
        try await r.tvLink.send("/s/\(t)/rate", RateChange(video: l.videos[0].id, rating: 4)); #expect(r.lib.videos[0].rating == 4)
        try await r.tvLink.send("/s/\(t)/report", PlayReport(video: l.videos[0].id, play: UUID(), started: Date(), seconds: 40, position: 0)); #expect(r.lib.videos[0].played); #expect(r.lib.videos[0].plays.first?.device == "Den TV")
        // Locking on the Mac ends it; then the iPhone alone opens the locked library.
        r.lib.lock(); #expect(await until(3) { r.host.sessions.isEmpty }); #expect(await fails { _ = try await r.tvLink.data("/s/\(t)/library") })
        var covered = false; r.host.willOpen = { covered = $0 }; let t2 = try #require(try await r.letIn().token); #expect(covered); #expect(r.lib.state == .open); #expect(try await !r.tvLink.data("/s/\(t2)/library").isEmpty)
        await r.done()
    }
    /// After the Mac restarts, before anyone unlocks VideoVault there, a paired iPhone opens the library for itself and for a TV.
    @Test func servesAfterARestartWithNobodyUnlockingTheMac() async throws {
        let r = try HostRig(); try await r.ready(["longindex.mp4"]); let port = r.host.port, id = r.lib.videos[0].id
        r.host.stop(); r.lib.lock(); await r.lib.settle()
        r.lib = try Library(folder: r.root.appending(path: "mac")); r.lib.slotMemory = 65_536; r.lib.slotPasses = 1; r.host = RemoteHost(r.lib, port: port); #expect(r.lib.state == .locked); r.host.start(); try? await Task.sleep(for: .milliseconds(500))
        await r.phoneLink.renew(); await r.tvLink.renew()
        let t = try #require(try await r.letIn().token), l: RemoteLibrary = try await r.tvLink.call("/s/\(t)/library"); #expect(l.videos.map(\.id) == [id])
        let m = try await r.tvLink.data("/s/\(t)/play/\(id)/auto/master.m3u8"); #expect(!m.isEmpty)
        await r.done()
    }
    @Test func strangersAreRefused() async throws {
        let r = try HostRig(); try await r.ready(); let at = ["127.0.0.1"], hostID = r.phoneLink.host
        // An unknown certificate doesn't get through the handshake, and neither does a Mac that isn't the paired one.
        let x = try LinkIdentity(.init()); #expect(await fails { _ = try await HostLink(me: x, host: hostID, port: r.host.port, hosts: at).data("/hello") })
        #expect(await fails { _ = try await HostLink(me: r.tv, host: x.id, port: r.host.port, hosts: at).data("/hello") })
        // Plain and shared-secret connections get nothing.
        let c = HTTPStream(NWConnection(host: "127.0.0.1", port: .init(rawValue: r.host.port)!, using: .tcp)); #expect(await fails { try await c.open(on: .global()); try await c.send(Data("GET /hello HTTP/1.1\r\n\r\n".utf8)); guard try await c.response().0 == 200 else { throw LinkError.unreachable } })
        // Forged approvals: someone else's keys, and the TV approving itself.
        let t: UnlockTicket = try await r.tvLink.call("/unlock/ask"), w: Waiting = try await r.phoneLink.call("/waiting"); #expect(await fails { try await PhoneLink.answer(w.asks[0], allow: true, w, r.phoneLink, keys: SoftKeys()) }); #expect(await fails { try await PhoneLink.answer(w.asks[0], allow: true, w, r.tvLink, keys: r.keys) })
        #expect(try await (r.tvLink.call("/unlock/result/\(t.id)") as UnlockResult).token == nil)
        // A wrong pairing proof, and a stranger while pairing is open.
        try r.host.startPairing(); var code = try #require(r.host.code); code.hosts = at; let good = code.secret; code.secret = randomBytes(16); #expect(await fails { _ = try await PhoneLink.pair(code, me: x, name: "X", keys: SoftKeys()) }); #expect(r.host.newPhone == nil)
        #expect(await fails { _ = try await HostLink(me: x, host: hostID, port: r.host.port, hosts: at).data("/waiting") })
        // Saying no on the Mac pairs nothing, and the code is used up.
        code.secret = good; let c2 = code; async let p = fails { _ = try await PhoneLink.pair(c2, me: x, name: "X", keys: SoftKeys()) }; #expect(await until(5) { r.host.newPhone != nil }); r.host.answerPhone(false); #expect(await p); #expect(r.lib.devices.count == 2); #expect(r.host.code == nil)
        // While locked, a device added to the unlocked list by hand gets no further than the library's own list.
        r.lib.lock(); var f = try #require(r.lib.readDeviceFile()); f.devices.append(Device(id: x.id, name: "Fake TV", kind: .tv)); let df = r.lib.folder.appending(path: "devices.json"); try LibraryFile.write(JSONEncoder().encode(f), to: df); #expect(r.lib.readDeviceFile() == nil)   // written by another program: ignored
        try r.lib.writeLocal(JSONEncoder().encode(f), to: df); r.host.stop(); r.host.start(); try await Task.sleep(for: .milliseconds(300))
        let fake = HostLink(me: x, host: hostID, port: r.host.port, hosts: at), ft: UnlockTicket = try await fake.call("/unlock/ask"), w2: Waiting = try await r.phoneLink.call("/waiting"); #expect(await fails { try await PhoneLink.answer(w2.asks[0], allow: true, w2, r.phoneLink, keys: r.keys) }); #expect(r.host.sessions.isEmpty)
        #expect(await fails { let u: UnlockResult = try await fake.call("/unlock/result/\(ft.id)"); if u.token == nil { throw LinkError.locked } })
        await r.done()
    }
    /// An iPhone opens the library for itself, locked or not. No other device can answer for it.
    @Test func phonesOpenTheLibrary() async throws {
        let r = try HostRig(); try await r.ready(["movtext.mp4"]); let t = try await PhoneLink.open(r.phoneLink) { r.keys }, l: RemoteLibrary = try await r.phoneLink.call("/s/\(t)/library"); #expect(l.videos.count == 1)
        #expect(await fails { _ = try await r.tvLink.data("/s/\(t)/library") })
        #expect(await fails { _ = try await PhoneLink.open(r.phoneLink) { SoftKeys() } }); #expect(await fails { _ = try await PhoneLink.open(r.phoneLink) { throw LinkError.failed("Face ID") } })
        // A second iPhone doesn't see the first one's request and can't answer it.
        let keys = SoftKeys(), me = try LinkIdentity(.init()); try r.host.startPairing(); var c = try #require(r.host.code); c.hosts = ["127.0.0.1"]; let code = c
        async let p = PhoneLink.pair(code, me: me, name: "Second", keys: keys); #expect(await until(5) { r.host.newPhone != nil }); r.host.answerPhone(true); let second = r.local(try await p).link(me)
        let k: UnlockTicket = try await r.phoneLink.call("/unlock/ask"), w: Waiting = try await second.call("/waiting"); #expect(w.asks.isEmpty)
        #expect(await fails { try await PhoneLink.answer(.init(id: k.id, name: "", device: r.phone.id, at: Date()), allow: true, w, second, keys: keys) }); let none: UnlockResult = try await r.phoneLink.call("/unlock/result/\(k.id)"); #expect(none.token == nil)
        r.lib.lock(); await r.lib.settle(); #expect(r.lib.state == .locked); let t2 = try await PhoneLink.open(r.phoneLink) { r.keys }; #expect(r.lib.state == .open); #expect(!(await fails { _ = try await r.phoneLink.data("/s/\(t2)/library") })); await r.done()
    }
    /// A Mac without Touch ID is let in from an iPhone, also while the library is locked, and then gets new keys.
    @Test func iPhonesLetMacsIn() async throws {
        let r = try HostRig(); try await r.ready(["movtext.mp4"]); let old = SoftKeys(), new = SoftKeys(), me = try LinkIdentity(.init())
        try r.host.startPairing(); var c = try #require(r.host.code); c.hosts = ["127.0.0.1"]; let code = c
        async let p = PhoneLink.pair(code, me: me, name: "Den (Mac)", keys: old); #expect(await until(5) { r.host.newPhone != nil }); r.host.answerPhone(true); let mac = r.local(try await p).link(me)
        func ask(_ allow: Bool = true) async throws -> UnlockResult {
            let t: UnlockTicket = try await mac.call("/unlock/help"), none: UnlockResult = try await mac.call("/unlock/result/\(t.id)"); #expect(none.token == nil && !none.denied)
            let w: Waiting = try await r.phoneLink.call("/waiting"), a = try #require(w.asks.first { $0.id == t.id }); #expect(a.mac == true && a.name == "Den (Mac)")
            // Only a paired iPhone's own signature counts, not a stranger's and not one for another request.
            #expect(await fails { try await PhoneLink.answer(a, allow: true, w, r.phoneLink, keys: SoftKeys()) }); #expect(await fails { try await PhoneLink.answer(a, allow: true, w, r.tvLink, keys: r.keys) })
            #expect(await fails { let _: UnlockResult = try await r.phoneLink.call("/unlock/result/\(t.id)") })
            try await PhoneLink.answer(a, allow: allow, w, r.phoneLink, keys: r.keys); return try await mac.call("/unlock/result/\(t.id)")
        }
        let no = try await ask(false); #expect(no.denied && no.token == nil)
        let t = try #require(try await ask().token), l: RemoteLibrary = try await mac.call("/s/\(t)/library"); #expect(l.videos.count == 1)
        r.lib.lock(); await r.lib.settle(); #expect(r.lib.state == .locked); let t2 = try #require(try await ask().token); #expect(r.lib.state == .open)
        // New keys, only within its own session. The old ones open nothing after that, locked or not.
        #expect(await fails { try await r.phoneLink.send("/s/\(t2)/keys", NewKeys(approve: new.approve, unlock: new.unlock)) }); #expect(await fails { try await mac.send("/s/\(t2)/keys", NewKeys(approve: Data(count: 65), unlock: new.unlock)) })
        try await mac.send("/s/\(t2)/keys", NewKeys(approve: new.approve, unlock: new.unlock))
        #expect(await fails { _ = try await PhoneLink.open(mac) { old } }); #expect(!(await fails { _ = try await PhoneLink.open(mac) { new } }))
        r.lib.lock(); await r.lib.settle(); #expect(await fails { _ = try await PhoneLink.open(mac) { old } }); #expect(r.lib.state == .locked); #expect(!(await fails { _ = try await PhoneLink.open(mac) { new } }))
        // A request nobody looks after goes away. Without an iPhone there is nobody to ask.
        let _: UnlockTicket = try await mac.call("/unlock/help"); try? await Task.sleep(for: .seconds(18)); let w: Waiting = try await r.phoneLink.call("/waiting"); #expect(w.asks.isEmpty)
        try r.lib.removeDevice(r.phone.id); #expect(await fails { let _: UnlockTicket = try await mac.call("/unlock/help") }); await r.done()
    }
    /// Any device with the library open can add and remove others, but only a protected key's yes to that very device counts.
    @Test func devicesManageDevices() async throws {
        let r = try HostRig(); try await r.ready(["movtext.mp4"]); let l = r.phoneLink!, k = r.keys, t = try await PhoneLink.open(l) { k }, tt = try #require(try await r.letIn().token)
        func names() -> [String] { r.lib.devices.map(\.name).sorted() }
        func state(_ x: HostLink, _ t: String) async throws -> InviteState { try await x.call("/s/\(t)/invite/state") }
        func ask(_ x: HostLink, _ t: String, _ d: Data, add: Bool, elsewhere: Bool) async throws -> DeviceChange { try await x.call("/s/\(t)/change/ask", ChangeRequest(device: d, add: add, elsewhere: elsewhere)) }
        func join(_ x: HostLink, _ t: String, _ me: LinkIdentity, _ keys: PhoneKeys, _ name: String, tv: Bool = false) async throws -> (InviteState, Task<Paired, Error>) {
            let i: Invite = try await x.call("/s/\(t)/invite/start"); var c: HostCode = try #require(LinkCode.read(i.code, "host")); #expect(TypedCode.read(i.typed).map(TypedCode.secret) == c.secret); c.hosts = ["127.0.0.1"]; let code = c
            let p = Task { try await PhoneLink.pair(code, me: me, name: name, keys: keys, tv: tv) }; #expect(await until(5) { r.host.newPhone != nil }); await r.lib.refreshLocations(); try r.lib.rate([r.lib.videos[0].id], r.lib.videos[0].rating == 3 ? 4 : 3); try? await Task.sleep(for: .milliseconds(100)); let s = try await state(x, t); #expect(s.check == PhoneLink.check(code, me: me, keys: keys) && s.name == name && s.device == me.id); return (s, p)
        }
        let list: [DeviceInfo] = try await r.tvLink.call("/s/\(tt)/devices"); #expect(list.map(\.name) == ["Test iPhone", "Den TV"] && list.allSatisfy(\.connected))
        // An iPhone adds an iPad with its own key. A stranger's signature, or one for another request, doesn't.
        let pad = try LinkIdentity(.init()), padKeys = SoftKeys(); #expect(await fails { _ = try await ask(l, t, pad.id, add: true, elsewhere: false) }); let (_, p) = try await join(l, t, pad, padKeys, "Den iPad"); #expect(try await !state(r.tvLink, tt).isOn)
        #expect(await fails { _ = try await ask(r.tvLink, tt, pad.id, add: true, elsewhere: true) }); #expect(await fails { let _: Invite = try await r.tvLink.call("/s/\(tt)/invite/start") })
        let old = try await ask(l, t, r.tv.id, add: false, elsewhere: false), c = try await ask(l, t, pad.id, add: true, elsewhere: false); #expect(await fails { try await PhoneLink.answer(c, allow: true, l, keys: SoftKeys()) }); #expect(await fails { try await PhoneLink.answer(old, allow: true, l, keys: k) })
        var other = c; other.add = false; #expect(await fails { try await PhoneLink.answer(other, allow: true, l, keys: k) }); other = c; other.device = r.tv.id; #expect(await fails { try await PhoneLink.answer(other, allow: true, l, keys: k) }); #expect(names() == ["Den TV", "Test iPhone"])
        try await PhoneLink.answer(c, allow: true, l, keys: k); let padLink = r.local(try await p.value).link(pad); #expect(names() == ["Den TV", "Den iPad", "Test iPhone"]); #expect(await fails { try await PhoneLink.answer(c, allow: true, l, keys: k) }); let pt = try await PhoneLink.open(padLink) { padKeys }
        // An Apple TV has no key: it asks on the iPhones, and can't say yes itself. The new device types the code and is a TV too.
        let tv2 = try LinkIdentity(.init()); let (s2, p2) = try await join(r.tvLink, tt, tv2, TVKeys(), "Attic TV", tv: true); let c2 = try await ask(r.tvLink, tt, try #require(s2.device), add: true, elsewhere: true); #expect(await fails { try await PhoneLink.answer(c2, allow: true, r.tvLink, keys: k) })
        var w: Waiting = try await l.call("/waiting"); #expect(w.changes == [c2] && c2.check == s2.check && c2.byName == "Den TV"); try await PhoneLink.answer(c2, allow: true, padLink, keys: padKeys); let r2: ChangeResult = try await r.tvLink.call("/s/\(tt)/change/\(c2.id)"); #expect(r2.allowed == true)
        _ = try await p2.value; #expect(r.lib.devices.first { $0.id == tv2.id }?.kind == .tv); w = try await l.call("/waiting"); #expect(w.changes?.isEmpty == true)
        // A no refuses the newcomer.
        let (s3, p3) = try await join(r.tvLink, tt, try LinkIdentity(.init()), SoftKeys(), "Nobody"); let c3 = try await ask(r.tvLink, tt, s3.device!, add: true, elsewhere: true); try await PhoneLink.answer(c3, allow: false, l, keys: k); #expect(await fails { _ = try await p3.value }); #expect(!names().contains("Nobody"))
        // Removing cuts off at once, also for one that has the library open. Nobody confirms their own removal, or removes themselves.
        let c4 = try await ask(r.tvLink, tt, pad.id, add: false, elsewhere: true); #expect(await fails { try await PhoneLink.answer(c4, allow: true, padLink, keys: padKeys) }); try await PhoneLink.answer(c4, allow: true, l, keys: k); #expect(!names().contains("Den iPad"))
        #expect(await fails { let _: RemoteLibrary = try await padLink.call("/s/\(pt)/library") }); #expect(await fails { _ = try await PhoneLink.open(padLink) { padKeys } }); #expect(await fails { _ = try await ask(l, t, r.phone.id, add: false, elsewhere: false) })
        #expect(await fails { _ = try await ask(r.tvLink, tt, r.phone.id, add: false, elsewhere: true) })   // the only iPhone left can't be removed from a TV
        let c5 = try await ask(l, t, r.tv.id, add: false, elsewhere: false); try await PhoneLink.answer(c5, allow: true, l, keys: k); #expect(names() == ["Attic TV", "Test iPhone"]); #expect(await fails { let _: Hello = try await r.tvLink.call("/hello") })
        // Any device can be renamed from another. Its symbol stays, also when the new name sounds like something else.
        try await l.send("/s/\(t)/rename", DeviceName(device: tv2.id, name: "  Mom's iPad (Mac)\n")); try await l.send("/s/\(t)/rename", DeviceName(device: r.phone.id, name: "Vision (Mac)")); try await l.send("/s/\(t)/rename", DeviceName(device: tv2.id, name: " ")); let now: [DeviceInfo] = try await l.call("/s/\(t)/devices")
        #expect(Set(now.map(\.name)) == ["Mom's iPad (Mac)", "Vision (Mac)"] && now.first { $0.id == tv2.id }?.symbol == "appletv" && now.first { $0.id == r.phone.id }?.symbol == "iphone"); #expect(r.lib.devices.allSatisfy { !$0.isMac }); #expect(await fails { try await l.send("/s/\(t)/rename", DeviceName(device: r.tv.id, name: "Gone")) })
        // The library still opens for who stayed. A device that leaves takes its code along.
        r.lib.lock(); await r.lib.settle(); let t9 = try await PhoneLink.open(l) { k }; let _: Invite = try await l.call("/s/\(t9)/invite/start"); #expect(r.host.code != nil); r.host.end(try #require(r.host.sessions.first).id); #expect(r.host.code == nil); await r.done()
    }
    /// A device without a camera types the code. It finds the Mac by it, and nothing answers a wrong or old one.
    @Test func typedCodesPair() async throws {
        #expect(TypedCode.read("abcd-efgh jkmn") == "ABCDEFGHJKMN"); #expect(TypedCode.read("ABCD") == nil); #expect(TypedCode.read("ABCDEFGHJKM0") == nil); #expect(TypedCode.shown("ABCDEFGHJKMN") == "ABCD-EFGH-JKMN")
        let r = try HostRig(); try await r.ready(); let me = try LinkIdentity(.init()), at = NWEndpoint.hostPort(host: "127.0.0.1", port: .init(rawValue: r.host.port)!), keys = SoftKeys()
        try r.host.startPairing(); let typed = r.host.typedCode; #expect(TypedCode.read(TypedCode.shown(typed)) == typed)
        #expect(await fails { _ = try await PhoneLink.find(TypedCode.new(), me: me, at: at, patience: 3) })
        var c = try await PhoneLink.find(typed, me: me, at: at); #expect(c.id == r.host.code?.id); #expect(c.secret == r.host.code?.secret); c.hosts = ["127.0.0.1"]; let code = c
        async let p = PhoneLink.pair(code, me: me, name: "Apple Vision Pro", keys: keys); #expect(await until(5) { r.host.newPhone != nil }); r.host.answerPhone(true); let l = r.local(try await p).link(me)
        #expect(try await !PhoneLink.open(l) { keys }.isEmpty); let other = try LinkIdentity(.init()); #expect(await fails { _ = try await PhoneLink.find(typed, me: other, at: at, patience: 3) }); await r.done()   // used up
    }
    /// The iPhone tells the TV which Mac it belongs to, so nothing has to be found on the network. A made-up message is ignored.
    @Test func tvHearsFromTheIPhone() async throws {
        let r = try HostRig(); try await r.ready(); let tv = try LinkIdentity(.init()), door = try TVDoor(), port = try #require(await door.start()), c = TVCode(name: "Attic TV", id: tv.id, secret: randomBytes(16), hosts: ["127.0.0.1"], port: port); door.expect(c)
        var bad = c; bad.secret = randomBytes(16); #expect(await !TVLink.tell(bad, r.phoneLink))
        try await PhoneLink.add(c, r.phoneLink, keys: r.keys); async let told = door.told(); #expect(await TVLink.tell(c, r.phoneLink)); let p = try #require(await told); #expect(p.port == r.host.port); #expect(p.hosts.contains("127.0.0.1"))
        let t: UnlockTicket = try await p.link(tv).call("/unlock/ask"), w: Waiting = try await r.phoneLink.call("/waiting"); #expect(w.asks.contains { $0.id == t.id }); door.stop(); #expect(await !TVLink.tell(c, r.phoneLink)); await r.done()
    }
    /// A new iPhone, iPad, Mac or Vision Pro shows a code of its own. A paired iPhone scans it, and it can open the library.
    @Test func newDevicesShowTheirOwnCode() async throws {
        let r = try HostRig(); try await r.ready(); let at = NWEndpoint.hostPort(host: "127.0.0.1", port: .init(rawValue: r.host.port)!)
        for told in [true, false] {   // the iPhone tells it which Mac, or it finds the Mac itself
            let me = try LinkIdentity(.init()), keys = SoftKeys(), (codes, k) = AsyncStream<TVCode>.makeStream()
            async let joined = TVLink.join(name: "New iPad", me: me, keys: keys, at: told ? nil : at, local: told) { k.yield($0) }
            var it = codes.makeAsyncIterator(); let shown = try #require(await it.next()), c = try #require(TVCode.read(shown.text)); #expect(c == shown && !c.isTV && c.text == shown.text && c.text.count < 320 && LinkCode.read(c.text, "tv") as TVCode? == nil)
            let was = r.lib.devices.count
            var other = c; other.approve = SoftKeys().approve; let signed = try TVPairing(code: other, signature: r.keys.sign(LinkProof.adding(host: r.phoneLink.host, tv: c))); #expect(await fails { try await r.phoneLink.send("/pair/tv", signed) })   // a yes for one device's keys is no yes for others
            #expect(await fails { try await PhoneLink.add(c, r.phoneLink, keys: SoftKeys()) }); #expect(r.lib.devices.count == was)
            var half = c; half.unlock = nil; #expect(await fails { try await PhoneLink.add(half, r.phoneLink, keys: r.keys) })
            try await PhoneLink.add(c, r.phoneLink, keys: r.keys); if told { #expect(await TVLink.tell(c, r.phoneLink)) }
            let l = r.local(try #require(await joined)).link(me); #expect(try await !PhoneLink.open(l) { keys }.isEmpty); #expect(r.lib.devices.last?.kind == .phone && r.lib.devices.count == was + 1)
            try await PhoneLink.add(c, r.phoneLink, keys: r.keys); #expect(r.lib.devices.count == was + 1); #expect(await fails { try await PhoneLink.add(other, r.phoneLink, keys: r.keys) })   // twice is fine, other keys aren't
        }
        for bad in ["videovault:device:", "videovault:device:AQ==", "videovault:device:Af8A", "videovault:device:" + randomBytes(200).base64EncodedString()] { #expect(TVCode.read(bad) == nil) }
        // An unused code gives way to another, and a cancelled one lets go.
        let me = try LinkIdentity(.init()), (codes, k) = AsyncStream<TVCode>.makeStream(), t = Task { await TVLink.join(name: "Old", me: me, keys: SoftKeys(), local: true, life: 0.3) { k.yield($0) } }
        var it = codes.makeAsyncIterator(); let a = await it.next(), b = await it.next(); #expect(a?.secret != b?.secret && a?.id == b?.id); t.cancel(); #expect(await t.value == nil); await r.done()
    }
    /// An Apple Vision Pro is added without a code: both sides show one number, and nobody in between can make them match.
    @Test func nearbyDevicesCompareANumber() async throws {
        let r = try HostRig(); try await r.ready(); let me = try LinkIdentity(.init()), keys = SoftKeys(), door = try NearDoor(name: "Apple Vision Pro", me: me, keys: keys, announced: false), port = try #require(await door.start()), at = NWEndpoint.hostPort(host: "127.0.0.1", port: .init(rawValue: port)!); var it = door.events.makeAsyncIterator()
        let a = try await NearDevice.meet(at), first = await it.next(); #expect(first == .number(a.number)); #expect(a.code.id == me.id && a.code.approve == keys.approve && a.code.unlock == keys.unlock)
        #expect(await fails { _ = try await NearDevice.meet(at) })   // one at a time
        a.leave(); #expect(await it.next() == .gone); try await Task.sleep(for: .milliseconds(200))
        let b = try await NearDevice.meet(at); #expect(await it.next() == .number(b.number)); #expect(b.code.secret != a.code.secret && b.number != a.number)
        #expect(!r.lib.devices.contains { $0.id == me.id }); try await PhoneLink.add(b.code, r.phoneLink, keys: r.keys); async let told = b.tell(r.phoneLink)
        guard case .told(let p)? = await it.next() else { Issue.record("not told"); return }; #expect(await told); #expect(try await !PhoneLink.open(r.local(p).link(me)) { keys }.isEmpty); door.stop(); await r.done()
    }
    /// Someone between the two passes everything on but the keys: the numbers differ. A changed offer or key is refused outright.
    @Test func nearbyPairingNoticesSomeoneInBetween() async throws {
        let me = try LinkIdentity(.init()), door = try NearDoor(name: "A", me: me, keys: SoftKeys(), announced: false), other = try NearDoor(name: "A", me: LinkIdentity(.init()), keys: SoftKeys(), announced: false)
        let p1 = try #require(await door.start()), p2 = try #require(await other.start()); func at(_ p: UInt16) -> NWEndpoint { .hostPort(host: "127.0.0.1", port: .init(rawValue: p)!) }
        var e1 = door.events.makeAsyncIterator(); let toNew = try await NearDevice.meet(at(p1)), toOld = try await NearDevice.meet(at(p2)); #expect(await e1.next() == .number(toNew.number)); #expect(toNew.number != toOld.number)
        let k = P256.KeyAgreement.PrivateKey(), late = P256.KeyAgreement.PrivateKey().publicKey.x963Representation, x = SoftKeys(), o = NearOffer(name: "A", id: me.id, approve: x.approve, unlock: x.unlock, promise: NearProof.promise(k.publicKey.x963Representation, name: "A", id: me.id, approve: x.approve, unlock: x.unlock))
        #expect(!LinkProof.matches(o.promise, NearProof.promise(late, name: "A", id: me.id, approve: x.approve, unlock: x.unlock)))   // a key picked after seeing the other's
        for bad in [Data([0, 0]), Data([255, 255]), Data([0, 3, 1, 2, 3])] {   // nonsense lets go of the door again
            toNew.leave(); try await Task.sleep(for: .milliseconds(300)); let c = NWConnection(to: at(p1), using: .tcp); c.start(queue: .global()); c.send(content: bad, completion: .idempotent); try await Task.sleep(for: .milliseconds(300)); c.cancel()
        }
        try await Task.sleep(for: .milliseconds(300)); let again = try await NearDevice.meet(at(p1)); again.leave(); door.stop(); other.stop()
    }
    /// The key that works after an iPhone's passcode adds devices, and nothing else.
    @Test func passcodeKeyOnlyAdds() async throws {
        struct Adder: PhoneKeys { let s: SoftKeys; var approve: Data { s.approve }; var unlock: Data { Data() }; func sign(_ d: Data) throws -> Data { try s.sign(d) }; func secret(with e: Data) throws -> SharedSecret { try s.secret(with: e) } }
        let r = try HostRig(); try await r.ready(); let k = Adder(s: SoftKeys()), l = r.phoneLink!, me = try #require(r.lib.devices.first { $0.kind == .phone }?.id), new = TVCode(name: "Den", id: randomBytes(32), secret: randomBytes(16))
        func letAdd(_ by: PhoneKeys, _ device: Data) async throws { try await l.send("/adder", AdderKey(key: k.approve, signature: by.sign(LinkProof.adder(host: l.host, device: device, key: k.approve)))) }
        #expect(await fails { try await PhoneLink.add(new, l, keys: k) }); #expect(await fails { try await letAdd(k, me) }); #expect(await fails { try await letAdd(r.keys, randomBytes(32)) })   // it can't vouch for itself
        try await letAdd(r.keys, me); try await PhoneLink.add(new, l, keys: k); #expect(r.lib.devices.contains { $0.id == new.id })
        #expect(await fails { _ = try await PhoneLink.open(l) { k } })   // doesn't open the library
        let t: UnlockTicket = try await r.tvLink.call("/unlock/ask"), w: Waiting = try await l.call("/waiting"), a = try #require(w.asks.first { $0.id == t.id }); #expect(await fails { try await PhoneLink.answer(a, allow: true, w, l, keys: k) })   // lets nobody in
        let s = try await PhoneLink.open(l) { r.keys }, c: DeviceChange = try await l.call("/s/\(s)/change/ask", ChangeRequest(device: new.id, add: false, elsewhere: false)); #expect(await fails { try await PhoneLink.answer(c, allow: true, l, keys: k) }); #expect(r.lib.devices.contains { $0.id == new.id })   // removes nothing
        try await PhoneLink.answer(c, allow: true, l, keys: r.keys); #expect(!r.lib.devices.contains { $0.id == new.id })
        try r.lib.setKeys(me, approve: r.keys.approve, unlock: r.keys.unlock); #expect(await fails { try await PhoneLink.add(new, l, keys: k) }); await r.done()   // new keys, and it has to be vouched for again
    }
    /// A TV is told about a PIN only when one is set and would work.
    @Test func pinIsOfferedOnlyWhenSet() async throws {
        let r = try HostRig(); try await r.ready(); func offered() async throws -> Bool? { try await (r.tvLink.call("/unlock/ask") as UnlockTicket).pin }
        #expect(try await offered() == false); try r.lib.setPIN("246810"); #expect(try await offered() == true); r.host.pinAllowed = { false }; #expect(try await offered() == false); await r.done()
    }
    /// On a slow connection, playback starts with a version that fits, and Automatic stays within the chosen size.
    @Test func slowConnectionsStartSmall() async throws {
        #expect(StreamChoice("auto") == StreamChoice(.automatic)); #expect(StreamChoice("auto@900@720") == StreamChoice(.automatic, speed: 900, limit: 720)); #expect(StreamChoice(StreamChoice(.low, speed: 5, limit: 1080).path) == StreamChoice(.low, speed: 5, limit: 1080))
        for bad in ["", "auto@", "auto@1", "auto@-1@0", "auto@1@99999999", "auto@1@2@3", "best@1@1"] { #expect(StreamChoice(bad) == nil) }
        let r = try HostRig(); try await r.ready(["longindex.mp4"]); let v = r.lib.videos[0], t = try #require(try await r.letIn().token), at = "/s/\(t)/play/\(v.id)/"
        func offered(_ c: String) async throws -> [(rate: Int, tall: Int, uri: String)] {
            let l = String(decoding: try await r.tvLink.data(at + c + "/master.m3u8"), as: UTF8.self).components(separatedBy: "\n")
            func n(_ s: String, _ k: String) -> Int { s.range(of: k).map { Int(s[$0.upperBound...].prefix { $0.isNumber }) ?? 0 } ?? 0 }
            return l.indices.filter { l[$0].hasPrefix("#EXT-X-STREAM-INF") }.map { i in (n(l[i], "AVERAGE-BANDWIDTH="), l[i].range(of: "RESOLUTION=").map { n(String(l[i][$0.upperBound...]), "x") } ?? 0, l[i + 1]) }
        }
        let all = try await offered("auto"), least = all.map(\.rate).min()!, slow = try await offered("auto@\(least * 7 / 5000)@0"), crawl = try await offered("auto@100@0"), small = try await offered("auto@0@240")
        #expect(all.count > 1 && Set(slow.map(\.uri)) == Set(all.map(\.uri))); #expect(slow[0].rate == least); #expect(crawl[0].rate == least); #expect(!small.isEmpty && small.allSatisfy { $0.tall <= max(240, all.map(\.tall).min()!) })
        let noise = try await r.tvLink.data("/s/\(t)/speed/50000"); #expect(noise.count == 50_000); #expect(await fails { _ = try await r.tvLink.data("/s/\(t)/speed/99999999") })
        // Pieces made in advance are the same ones, in any order and after a jump.
        let u = try #require(all.last).uri.dropLast(5); for i in [0, 1, 40, 2, 0] { let a = try await r.tvLink.data(at + "auto/\(u)/\(i).m4s"); #expect(a.count > 100) }; await r.done()
    }
    /// The picture in the library can be picked from any device that has it open.
    @Test func picturesCanBePicked() async throws {
        let r = try HostRig(); try await r.ready(["longindex.mp4"]); let id = r.lib.videos[0].id; try await r.lib.makeArtwork(id); let old = r.lib.videos[0], t = try #require(try await r.letIn().token); func near(_ a: Double?, _ b: Double) -> Bool { abs((a ?? -9) - b) < 0.1 }
        try await r.tvLink.send("/s/\(t)/picture", PictureChange(video: id, at: 200, clip: false)); var v = r.lib.videos[0]; #expect(v.poster != nil && v.poster?.id != old.poster?.id && near(v.posterTime, 200) && v.clipStart == old.clipStart)
        try await r.tvLink.send("/s/\(t)/picture", PictureChange(video: id, at: 100, clip: true)); v = r.lib.videos[0]; #expect(near(v.posterTime, 200) && near(v.clipStart, 100))
        try await r.tvLink.send("/s/\(t)/picture", PictureChange(video: id, at: 5, clip: false, random: true)); v = r.lib.videos[0]; #expect(!near(v.posterTime, 200) && !near(v.posterTime, 5) && near(v.clipStart, 100))
        #expect(await fails { try await r.tvLink.send("/s/\(t)/picture", PictureChange(video: id, at: 99_000, clip: false)) }); #expect(await fails { try await r.tvLink.send("/s/\(t)/picture", PictureChange(video: UUID(), at: 1, clip: false)) }); await r.done()
    }
    /// The first connections fail while iOS asks about the local network.
    @Test func pairingWaitsForTheNetwork() async throws {
        let r = try HostRig(); try await r.ready(); try r.host.startPairing(); var c = try #require(r.host.code); c.hosts = ["127.0.0.1"]; let to = c.port; c.port = 8797; let code = c, me = try LinkIdentity(.init()), keys = SoftKeys()
        #expect(await fails { _ = try await PhoneLink.pair(code, me: me, name: "Late", keys: keys, patience: 1) })
        async let p = PhoneLink.pair(code, me: me, name: "Late", keys: keys); try await Task.sleep(for: .seconds(2)); #expect(r.host.newPhone == nil)
        // The way to the Mac opens only now.
        @Sendable func pipe(_ a: NWConnection, _ b: NWConnection) { a.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { d, _, end, e in if let d { b.send(content: d, completion: .contentProcessed { _ in }) }; if end || e != nil { b.cancel() } else { pipe(a, b) } } }
        let l = try NWListener(using: .tcp, on: 8797); l.newConnectionHandler = { a in let b = NWConnection(host: "127.0.0.1", port: .init(rawValue: to)!, using: .tcp); a.start(queue: .global()); b.start(queue: .global()); pipe(a, b); pipe(b, a) }; l.start(queue: .global())
        #expect(await until(8) { r.host.newPhone != nil }); r.host.answerPhone(true); _ = try await p; #expect(r.lib.devices.contains { $0.id == me.id }); l.cancel(); await r.done()
    }
    @Test func strangersCantCrashOrLinger() async throws {
        let r = try HostRig(); try await r.ready(); let stranger = try LinkIdentity(.init()); #expect(await fails { _ = try await HostLink(me: stranger, host: r.lib.hostIdentity()!.id, port: r.host.port, hosts: ["127.0.0.1"]).data("/hello") })
        try r.host.startPairing(); let c = try #require(r.host.code), l = HostLink(me: stranger, host: c.id, port: c.port, hosts: ["127.0.0.1"])
        for n in [0, 64, 300, 40_000] { #expect(await fails { _ = try await l.data("/pair/phone", try JSONEncoder().encode(PhonePairing(name: "x", approve: Data(count: n), unlock: Data(count: n), proof: Data(count: 32)))) }) }
        #expect(r.host.code != nil && r.host.newPhone == nil)
        // The number on both screens is the same for the real iPhone, and different for anyone else's keys.
        let mine = PhoneLink.check(c, me: r.phone, keys: r.keys); #expect(mine == PhoneLink.check(c, me: r.phone, keys: r.keys)); #expect(mine.count == 7); #expect(mine != PhoneLink.check(c, me: stranger, keys: SoftKeys()))
        // Silent connections are limited, and paired devices still get through.
        var idle: [NWConnection] = []; for _ in 0..<60 { let k = NWConnection(host: "127.0.0.1", port: .init(rawValue: r.host.port)!, using: .tcp); k.start(queue: .global()); idle.append(k) }; try await Task.sleep(for: .milliseconds(300))
        #expect(await until(12) { false } == false); _ = try await r.tvLink.data("/hello"); idle.forEach { $0.cancel() }; await r.done()
    }
    @Test func pinRemovalAndEmergency() async throws {
        let r = try HostRig(); try await r.ready(); #expect(await fails { _ = try await (r.tvLink.call("/unlock/pin", PINEntry(pin: "123456")) as UnlockResult) })
        try r.lib.setPIN("246810"); #expect(try await (r.tvLink.call("/unlock/pin", PINEntry(pin: "246810")) as UnlockResult).token != nil)
        for _ in 0..<5 { #expect(await fails { _ = try await (r.tvLink.call("/unlock/pin", PINEntry(pin: "000000")) as UnlockResult) }) }
        #expect(await fails { _ = try await (r.tvLink.call("/unlock/pin", PINEntry(pin: "246810")) as UnlockResult) })   // locked out, even when right
        #expect(r.lib.devices.first { $0.id == r.tv.id }?.wrongPINs == 5)   // kept in the library, so a restart doesn't give more tries
        _ = try await r.letIn(); #expect(try await (r.tvLink.call("/unlock/pin", PINEntry(pin: "246810")) as UnlockResult).token != nil)
        r.host.pinAllowed = { false }; #expect(await fails { _ = try await (r.tvLink.call("/unlock/pin", PINEntry(pin: "246810")) as UnlockResult) }); r.host.pinAllowed = { true }
        // The files used while locked say nothing without this app's own secret.
        for n in ["devices.json", "host-key.json"] { let d = try Data(contentsOf: r.lib.folder.appending(path: n)); #expect(d.range(of: Data("Den TV".utf8)) == nil && (try? JSONSerialization.jsonObject(with: d)) == nil) }
        #expect(r.lib.readDeviceFile()?.devices.count == 2); try fm.removeItem(at: r.lib.folder.appending(path: "test-secret")); #expect(r.lib.readDeviceFile() == nil); try r.lib.renameDevice(r.tv.id, to: "Den TV 2"); #expect(r.lib.readDeviceFile()?.devices.count == 2)
        let was = try #require(r.lib.openParts).1
        // Nothing readable about devices' keys or the host's key sits next to the library.
        let k = try #require(try r.lib.hostIdentity()).key.rawRepresentation; for f in try fm.contentsOfDirectory(at: r.lib.folder, includingPropertiesForKeys: nil) { let d = try Data(contentsOf: f); #expect(d.range(of: k) == nil && d.range(of: Data(k.base64EncodedString().utf8)) == nil) }
        let phone = try #require(r.lib.devices.first { $0.kind == .phone }); try r.lib.removeDevice(phone.id); #expect(try #require(r.lib.openParts).1 != was); try await Task.sleep(for: .milliseconds(200)); #expect(await fails { _ = try await r.phoneLink.data("/hello") }); #expect(r.lib.readDeviceFile()?.slots.isEmpty == true)
        try r.lib.removeDevice(r.tv.id); #expect(await until(2) { r.host.sessions.isEmpty }); #expect(await fails { _ = try await r.tvLink.data("/hello") })
        await r.done()
    }

    nonisolated static let files = ["full.mkv", "movtext.mp4", "rec.ts", "hevc.ts", "old.avi", "old.wmv", "mpeg2.mpg", "web.webm", "av1.mkv", "edit.mov", "h264wma.mkv", "flash.flv", "x264avi.avi"]
    /// Every version of every format, put back together, has each picture once and in order, and sound of the right length.
    @Test(arguments: files) func pieces(_ name: String) async throws {
        let r = try HostRig(); defer { try? fm.removeItem(at: r.root) }; try await r.lib.create(password: password, emergency: Passwords.newEmergencyWords(), firstLocation: r.root.appending(path: "disk"))
        let q = ImportQueue(r.lib); await q.add([fixtures.appending(path: name)], to: r.lib.locations[0].id); await q.finish(); let v = r.lib.videos[0], l = r.lib
        let x = try #require(await l.bytes(v.index, of: v)), s = try Streamer(v, main: l.url(v.main, in: v.location)!, companion: v.companion.flatMap { l.url($0, in: v.location) }, index: x)
        func probe(_ d: Data, _ e: String) throws -> [Double] {
            let u = r.root.appending(path: UUID().uuidString + ".mp4"); try d.write(to: u); defer { try? fm.removeItem(at: u) }
            let p = Process(), o = Pipe(); p.executableURL = URL(fileURLWithPath: "/opt/homebrew/bin/ffprobe"); p.arguments = ["-v", "error", "-show_entries", e, "-of", "csv=p=0", u.path]; p.standardOutput = o; try p.run(); let t = String(decoding: o.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self); p.waitUntilExit()
            return t.split(whereSeparator: \.isNewline).flatMap { $0.split(separator: ",").compactMap { Double($0) } }
        }
        func whole(_ k: Character, _ n: Int) throws -> Data { var d = try s.piece(k, n, nil); for i in 0..<s.pieces(k, n)!.count { d.append(try s.piece(k, n, i)) }; return d }
        let box = try VaultReaderFrames(try VaultReader(url: l.url(v.main, in: v.location)!, file: v.main)), want = try box.times()
        for i in s.tiers.indices { let got = try probe(whole("v", i), "frame=pts_time"), off = got.isEmpty ? 0 : got[0] - want[0]
            #expect(got.count == want.count, "\(name) tier \(i) copy \(s.tiers[i].copy): \(got.count) of \(want.count)"); #expect(zip(got, want).allSatisfy { abs($0 - $1 - off) < 0.003 }, "\(name) tier \(i) times"); #expect(abs(off - 10) < 0.05, "\(name) tier \(i) offset \(off)") }
        for i in s.sounds.indices { for k in ["a", "s"] as [Character] { let p = try probe(whole(k, i), "packet=pts_time,duration_time"), t = stride(from: 0, to: p.count - 1, by: 2).map { (p[$0], p[$0 + 1]) }; #expect(!t.isEmpty)
            #expect(zip(t, t.dropFirst()).allSatisfy { abs($0.0 + $0.1 - $1.0) < 0.0015 } || (name == "mpeg2.mpg" && k == "a" /* the file itself lacks a frame */), "\(name) sound \(k)\(i) has gaps \(zip(t, t.dropFirst()).filter { abs($0.0 + $0.1 - $1.0) >= 0.0015 }.prefix(3))"); let end = t.last!.0 + t.last!.1 - 10; #expect(abs(end - v.duration) < 0.3, "\(name) sound \(k)\(i) ends \(end) of \(v.duration)") } }
        l.lock(); await l.settle()
    }
    /// Apple's own player, through the relay, as on the TV.
    @Test(arguments: ["full.mkv", "mpeg2.mpg", "web.webm"]) func applePlayer(_ name: String) async throws {
        let r = try HostRig(); try await r.ready([name]); let t = try #require(try await r.letIn().token), v = r.lib.videos[0]
        let relay = try Relay(r.tvLink, prefix: "/s/\(t)/play/"), port = try await relay.start()
        // Without the session's secret the relay forwards nothing.
        #expect(await fails { _ = try await URLSession(configuration: .ephemeral).data(from: URL(string: "http://127.0.0.1:\(port)/hello")!) })
        for q in [Quality.automatic, .low] {
            let item = AVPlayerItem(url: URL(string: "http://127.0.0.1:\(port)/s/\(t)/play/\(v.id)/\(q.rawValue)/master.m3u8")!), p = AVPlayer(playerItem: item); p.isMuted = true; p.play()
            #expect(await until(15) { p.currentTime().seconds > 1 }, "\(name) \(q) \(item.status.rawValue) \(String(describing: item.error)) \(item.errorLog()?.events.map { "\($0.errorStatusCode) \($0.errorComment ?? "")" } ?? [])")
            await p.seek(to: CMTime(seconds: 2.5, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero); #expect(await until(10) { p.currentTime().seconds > 2.8 }, "\(name) \(q) after a jump"); p.replaceCurrentItem(with: nil)
        }
        #expect(r.host.isPlayingSomewhere); relay.stop(); await r.done()
    }
}
private struct VaultReaderFrames { let d: TrackDecoder; init(_ r: VaultReader) throws { d = try TrackDecoder(r, .video) }; func times() throws -> [Double] { var o: [Double] = []; while let p = try d.picture() { o.append(p.pts) }; return o } }
