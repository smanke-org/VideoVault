import CryptoKit
import Foundation
import Network

/// The Mac this device belongs to.
public struct Paired: Codable, Equatable, Sendable { public var host: Data, port: UInt16, hosts: [String]
    public init(host: Data, port: UInt16, hosts: [String]) { self.host = host; self.port = port; self.hosts = hosts }
    public func link(_ me: LinkIdentity) -> HostLink { HostLink(me: me, host: host, port: port, hosts: hosts) } }

/// An iPhone's two keys. On a real iPhone they live in the Secure Enclave and every use needs Face ID.
public protocol PhoneKeys: Sendable {
    var approve: Data { get }
    var unlock: Data { get }
    func sign(_ d: Data) throws -> Data
    func secret(with ephemeral: Data) throws -> SharedSecret
}

/// An Apple TV has no biometrics, so it has nothing to sign with. It still takes part in the number both sides show.
public struct TVKeys: PhoneKeys {
    public init() {}; public var approve: Data { Data("tv".utf8) }; public var unlock: Data { Data() }
    public func sign(_ d: Data) throws -> Data { throw LinkError.locked }
    public func secret(with e: Data) throws -> SharedSecret { throw LinkError.locked }
}
public enum PhoneLink {
    /// Finds the Mac that shows this typed code. Any other Mac can't prove it knows it.
    public static func find(_ typed: String, me: LinkIdentity, at e: NWEndpoint? = nil, patience: Double = 30) async throws -> HostCode {
        let s = TypedCode.secret(typed), code = TVCode(name: "", id: me.id, secret: s)
        let p = await withTaskGroup(of: Paired?.self) { g in
            g.addTask { if let e { return await TVLink.claim(e, code, me: me, "/pair/find") }; return await TVLink.find(code, me: me, "/pair/find") }
            g.addTask { try? await Task.sleep(for: .seconds(patience)); return nil }
            let r = await g.next() ?? nil; g.cancelAll(); return r
        }
        guard let p else { throw LinkError.failed("No Mac with that code was found. Check the code, that the Mac still shows it, and that both are on the same network. Local Network also has to be on in Settings › Apps › VideoVault.") }
        return HostCode(hosts: p.hosts, port: p.port, id: p.host, secret: s)
    }
    /// The number the Mac shows while it waits for a yes.
    public static func check(_ c: HostCode, me: LinkIdentity, keys: PhoneKeys) -> String { LinkProof.check(c.secret, host: c.id, device: me.id, approve: keys.approve, unlock: keys.unlock) }
    public static func pair(_ c: HostCode, me: LinkIdentity, name: String, keys: PhoneKeys, tv: Bool = false, patience: Int = 30) async throws -> Paired {
        let l = HostLink(me: me, host: c.id, port: c.port, hosts: c.hosts)
        // The first connection fails at once while iOS is still asking about the local network, so keep trying while that's answered.
        for left in (0..<patience).reversed() {
            do { try await l.connect().c.cancel(); break } catch LinkError.unreachable { if left == 0 { throw LinkError.failed("The Mac can't be reached. In Settings › Apps › VideoVault on this device, turn on Local Network. Also check that VideoVault is open on the Mac and that both are on the same network, then use a new code.") }; try await Task.sleep(for: .seconds(1)) }
        }
        let h: Hello = try await l.call("/pair/phone", PhonePairing(name: name, approve: keys.approve, unlock: keys.unlock, proof: LinkProof.phone(c.secret, host: c.id, device: me.id, approve: keys.approve, unlock: keys.unlock), tv: tv ? true : nil))
        await l.learn(h.hosts); return Paired(host: c.id, port: c.port, hosts: await l.hosts)
    }
    /// Opens the library for this device itself. `confirm` asks for Face ID and gives back keys that work.
    public static func open(_ l: HostLink, confirm: () async throws -> PhoneKeys) async throws -> String {
        let k = try await confirm(), t: UnlockTicket = try await l.call("/unlock/ask"), w: Waiting = try await l.call("/waiting")
        guard let a = w.asks.first(where: { $0.id == t.id }) else { throw LinkError.refused("That request has ended. Try again.") }
        try await answer(a, allow: true, w, l, keys: k); let r: UnlockResult = try await l.call("/unlock/result/\(t.id)")
        guard let x = r.token else { throw LinkError.refused("The Mac didn't open the library. Try again.") }; return x
    }
    /// Tells the Mac about the key that may add devices after the passcode. `keys` have to be the ones behind Face ID.
    public static func letAdd(_ key: Data, _ l: HostLink, me: LinkIdentity, keys: PhoneKeys) async throws { try await l.send("/adder", AdderKey(key: key, signature: keys.sign(LinkProof.adder(host: l.host, device: me.id, key: key)))) }
    public static func add(_ tv: TVCode, _ l: HostLink, keys: PhoneKeys) async throws { try await l.send("/pair/tv", TVPairing(code: tv, signature: keys.sign(LinkProof.adding(host: l.host, tv: tv)))) }
    /// Says yes or no to adding or removing a device.
    public static func answer(_ c: DeviceChange, allow: Bool, _ l: HostLink, keys: PhoneKeys) async throws { try await l.send("/change", ChangeAnswer(id: c.id, allow: allow, signature: keys.sign(LinkProof.change(host: l.host, c, allow: allow)))) }
    public static func answer(_ a: Waiting.Ask, allow: Bool, _ w: Waiting, _ l: HostLink, keys: PhoneKeys) async throws {
        var wrap: Data?
        if allow, let id = w.library, let e = w.ephemeral { wrap = LinkProof.wrap(try keys.secret(with: e), library: id).withUnsafeBytes { Data($0) } }
        try await l.send("/approve", Approval(id: a.id, allow: allow, signature: keys.sign(LinkProof.approval(host: l.host, tv: a.device, request: a.id, allow: allow)), wrap: wrap))
    }
}

/// This device's own addresses.
public enum LinkAddress {
    public static func all() -> [String] {
        var out: [String] = [], p: UnsafeMutablePointer<ifaddrs>?; guard getifaddrs(&p) == 0 else { return out }; defer { freeifaddrs(p) }
        var c = p; while let i = c { c = i.pointee.ifa_next
            guard let a = i.pointee.ifa_addr, a.pointee.sa_family == UInt8(AF_INET), i.pointee.ifa_flags & UInt32(IFF_LOOPBACK) == 0, i.pointee.ifa_flags & UInt32(IFF_UP) != 0 else { continue }
            var h = [CChar](repeating: 0, count: 64); if getnameinfo(a, socklen_t(a.pointee.sa_len), &h, 64, nil, 0, NI_NUMERICHOST) == 0 { let s = String(cString: h); if !s.hasPrefix("169.254."), !out.contains(s) { out.append(s) } } }
        return out
    }
}

/// Where a TV hears from the iPhone that scanned its code which Mac it belongs to. The TV can also find the Mac by
/// itself, but not when the Mac isn't allowed to announce itself on the network.
public final class TVDoor: @unchecked Sendable {
    private let listener: NWListener, q = DispatchQueue(label: "tvdoor"), found: AsyncStream<Paired>, out: AsyncStream<Paired>.Continuation; private var code: TVCode?, open = 0
    public init() throws { listener = try NWListener(using: .tcp); (found, out) = AsyncStream.makeStream() }
    /// Starts listening and gives back the port.
    public func start() async -> UInt16? {
        let l = listener, s = AsyncStream<UInt16?> { k in
            l.stateUpdateHandler = { switch $0 { case .ready: k.yield(l.port?.rawValue); k.finish(); case .failed, .cancelled: k.yield(nil); k.finish(); default: break } }
            l.newConnectionHandler = { [weak self] c in self?.serve(c) }; l.start(queue: self.q)
            self.q.asyncAfter(deadline: .now() + 3) { k.yield(nil); k.finish() }
        }
        for await p in s { return p }; return nil
    }
    public func expect(_ c: TVCode) { q.async { self.code = c } }
    public func stop() { listener.cancel(); out.finish() }
    public func told() async -> Paired? { for await p in found { return p }; return nil }
    private func serve(_ c: NWConnection) {   // on q
        guard open < 8 else { c.cancel(); return }; open += 1; var ended = false
        let end = { [weak self] in if !ended { ended = true; self?.open -= 1; c.cancel() } }
        c.stateUpdateHandler = { if case .failed = $0 { end() } }; c.start(queue: q); q.asyncAfter(deadline: .now() + 10, execute: end)
        c.receive(minimumIncompleteLength: 2, maximumLength: 2) { [weak self] d, _, _, _ in
            guard let d, d.count == 2 else { return end() }; let n = Int(d[d.startIndex]) << 8 | Int(d[d.startIndex + 1]); guard n > 0, n <= 8192 else { return end() }
            c.receive(minimumIncompleteLength: n, maximumLength: n) { b, _, _, _ in
                guard let self, let code = self.code, let b, let t = try? JSONDecoder().decode(TVTold.self, from: b), t.mac.host.count == 32, LinkProof.matches(t.proof, LinkProof.told(code.secret, t.mac, tv: code.id)) else { return end() }
                c.send(content: Data([1]), completion: .contentProcessed { _ in self.out.yield(t.mac); self.q.asyncAfter(deadline: .now() + 1, execute: end) })
            }
        }
    }
}

public enum TVLink {
    /// Shows a code on this new device until a paired iPhone or iPad has scanned it and the Mac is known. A code lasts ten minutes, then another takes its place.
    /// `at` and `local` are for test runs, so this Mac's firewall has nothing to ask about.
    public static func join(name: String, me: LinkIdentity, keys: PhoneKeys? = nil, at: NWEndpoint? = nil, local: Bool = false, life: Double = 600, show: @MainActor @Sendable (TVCode) -> Void) async -> Paired? {
        while !Task.isCancelled {
            var s = Data(count: 16); guard s.withUnsafeMutableBytes({ SecRandomCopyBytes(kSecRandomDefault, 16, $0.baseAddress!) }) == errSecSuccess else { return nil }
            let door = try? TVDoor(), port = await door?.start() ?? nil; defer { door?.stop() }; if Task.isCancelled { return nil }
            let c = TVCode(name: name, id: me.id, secret: s, hosts: port == nil ? nil : local ? ["127.0.0.1"] : LinkAddress.all(), port: port, approve: keys?.approve, unlock: keys?.unlock); door?.expect(c); await show(c)
            // The iPhone says which Mac it is, or this device finds it, whichever comes first.
            let p = await withTaskGroup(of: Paired?.self) { g in
                g.addTask { try? await Task.sleep(for: .seconds(life)); return nil }
                if let door { g.addTask { let p = await door.told(); if p == nil { while !Task.isCancelled { try? await Task.sleep(for: .seconds(1)) } }; return p } }
                if let at { g.addTask { while !Task.isCancelled { if let p = await claim(at, c, me: me) { return p }; try? await Task.sleep(for: .seconds(1)) }; return nil } } else if !local { g.addTask { await find(c, me: me) } }
                let p = await g.next() ?? nil; g.cancelAll(); return p
            }
            if let p { return Task.isCancelled ? nil : p }
        }
        return nil
    }
    /// Tells a TV which Mac it belongs to. False when the TV couldn't be reached.
    public static func tell(_ code: TVCode, _ l: HostLink) async -> Bool {
        guard let port = code.port.flatMap(NWEndpoint.Port.init(rawValue:)), let hosts = code.hosts else { return false }
        let p = Paired(host: l.host, port: l.port, hosts: await l.hosts); guard let b = try? JSONEncoder().encode(TVTold(mac: p, proof: LinkProof.told(code.secret, p, tv: code.id))), b.count <= 8192 else { return false }
        let m = Data([UInt8(b.count >> 8), UInt8(b.count & 255)]) + b
        return await withTaskGroup(of: Bool.self) { g in
            for h in hosts.prefix(6) { g.addTask {
                let c = NWConnection(host: NWEndpoint.Host(h), port: port, using: .tcp), s = AsyncStream<Bool> { k in
                    c.stateUpdateHandler = { if case .failed = $0 { k.yield(false); k.finish() } else if case .cancelled = $0 { k.yield(false); k.finish() } }
                    c.send(content: m, completion: .contentProcessed { _ in }); c.receive(minimumIncompleteLength: 1, maximumLength: 1) { d, _, _, _ in k.yield(d?.first == 1); k.finish() }
                    c.start(queue: .global()); DispatchQueue.global().asyncAfter(deadline: .now() + 6) { c.cancel() }
                }
                defer { c.cancel() }; for await ok in s { return ok }; return false
            } }
            for await ok in g where ok { g.cancelAll(); return true }; return false
        }
    }
    /// Asks one Mac whether the iPhone passed this TV's code on to it. Any other Mac can't give the right proof.
    public static func claim(_ e: NWEndpoint, _ code: TVCode, me: LinkIdentity, _ path: String = "/pair/claim") async -> Paired? {
        let c = NWConnection(to: e, using: me.parameters { _ in true }), s = HTTPStream(c); defer { c.cancel() }
        // An address left over from a Mac that has gone away may never answer.
        let limit = Task { try await Task.sleep(for: .seconds(6)); c.cancel() }; defer { limit.cancel() }
        do {
            try await s.open(on: .global()); guard let host = LinkIdentity.peer(of: c) else { return nil }
            try await s.send(Data("GET \(path) HTTP/1.1\r\nConnection: close\r\nContent-Length: 0\r\n\r\n".utf8)); let (status, d) = try await s.response(); guard status == 200 else { return nil }
            let t = try JSONDecoder().decode(TVClaim.self, from: d); guard LinkProof.matches(t.proof, LinkProof.host(code.secret, host: host, tv: me.id)) else { return nil }
            var hosts = t.hosts; if case .hostPort(let h, _) = c.currentPath?.remoteEndpoint { let a = "\(h)".split(separator: "%")[0]; if !a.contains(":"), !hosts.contains(String(a)) { hosts.insert(String(a), at: 0) } }
            return Paired(host: host, port: t.port, hosts: hosts)
        } catch { return nil }
    }
    /// Looks for the Mac until it is found or the task is cancelled.
    public static func find(_ code: TVCode, me: LinkIdentity, _ path: String = "/pair/claim") async -> Paired? {
        let b = NWBrowser(for: .bonjour(type: "_vvlink._tcp", domain: nil), using: .tcp); b.start(queue: .global()); defer { b.cancel() }
        while !Task.isCancelled { 
            let found = b.browseResults.map(\.endpoint)
            let p = await withTaskGroup(of: Paired?.self) { g in for e in found { g.addTask { await claim(e, code, me: me, path) } }; for await p in g { if let p { g.cancelAll(); return Optional(p) } }; return nil }
            if let p { return p }; try? await Task.sleep(for: .seconds(1))
        }
        return nil
    }
}
