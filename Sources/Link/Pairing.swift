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

public enum PhoneLink {
    /// The number the Mac shows while it waits for a yes.
    public static func check(_ c: HostCode, me: LinkIdentity, keys: PhoneKeys) -> String { LinkProof.check(c.secret, host: c.id, device: me.id, approve: keys.approve, unlock: keys.unlock) }
    public static func pair(_ c: HostCode, me: LinkIdentity, name: String, keys: PhoneKeys, patience: Int = 30) async throws -> Paired {
        let l = HostLink(me: me, host: c.id, port: c.port, hosts: c.hosts)
        // The first connection fails at once while iOS is still asking about the local network, so keep trying while that's answered.
        for left in (0..<patience).reversed() {
            do { try await l.connect().c.cancel(); break } catch LinkError.unreachable { if left == 0 { throw LinkError.failed("The Mac can't be reached. In the iPhone's Settings › Apps › VideoVault, turn on Local Network. Also check that VideoVault is open on the Mac and that both are on the same network, then scan a new code.") }; try await Task.sleep(for: .seconds(1)) }
        }
        let h: Hello = try await l.call("/pair/phone", PhonePairing(name: name, approve: keys.approve, unlock: keys.unlock, proof: LinkProof.phone(c.secret, host: c.id, device: me.id, approve: keys.approve, unlock: keys.unlock)))
        await l.learn(h.hosts); return Paired(host: c.id, port: c.port, hosts: await l.hosts)
    }
    /// Opens the library for this device itself. `confirm` asks for Face ID and gives back keys that work.
    public static func open(_ l: HostLink, confirm: () async throws -> PhoneKeys) async throws -> String {
        let k = try await confirm(), t: UnlockTicket = try await l.call("/unlock/ask"), w: Waiting = try await l.call("/waiting")
        guard let a = w.asks.first(where: { $0.id == t.id }) else { throw LinkError.refused("That request has ended. Try again.") }
        try await answer(a, allow: true, w, l, keys: k); let r: UnlockResult = try await l.call("/unlock/result/\(t.id)")
        guard let x = r.token else { throw LinkError.refused("The Mac didn't open the library. Try again.") }; return x
    }
    public static func add(_ tv: TVCode, _ l: HostLink, keys: PhoneKeys) async throws { try await l.send("/pair/tv", TVPairing(code: tv, signature: keys.sign(LinkProof.adding(host: l.host, tv: tv)))) }
    public static func answer(_ a: Waiting.Ask, allow: Bool, _ w: Waiting, _ l: HostLink, keys: PhoneKeys) async throws {
        var wrap: Data?
        if allow, let id = w.library, let e = w.ephemeral { wrap = LinkProof.wrap(try keys.secret(with: e), library: id).withUnsafeBytes { Data($0) } }
        try await l.send("/approve", Approval(id: a.id, allow: allow, signature: keys.sign(LinkProof.approval(host: l.host, tv: a.device, request: a.id, allow: allow)), wrap: wrap))
    }
}

public enum TVLink {
    /// Asks one Mac whether the iPhone passed this TV's code on to it. Any other Mac can't give the right proof.
    public static func claim(_ e: NWEndpoint, _ code: TVCode, me: LinkIdentity) async -> Paired? {
        let c = NWConnection(to: e, using: me.parameters { _ in true }), s = HTTPStream(c); defer { c.cancel() }
        // An address left over from a Mac that has gone away may never answer.
        let limit = Task { try await Task.sleep(for: .seconds(6)); c.cancel() }; defer { limit.cancel() }
        do {
            try await s.open(on: .global()); guard let host = LinkIdentity.peer(of: c) else { return nil }
            try await s.send(Data("GET /pair/claim HTTP/1.1\r\nConnection: close\r\nContent-Length: 0\r\n\r\n".utf8)); let (status, d) = try await s.response(); guard status == 200 else { return nil }
            let t = try JSONDecoder().decode(TVClaim.self, from: d); guard LinkProof.matches(t.proof, LinkProof.host(code.secret, host: host, tv: me.id)) else { return nil }
            var hosts = t.hosts; if case .hostPort(let h, _) = c.currentPath?.remoteEndpoint { let a = "\(h)".split(separator: "%")[0]; if !a.contains(":"), !hosts.contains(String(a)) { hosts.insert(String(a), at: 0) } }
            return Paired(host: host, port: t.port, hosts: hosts)
        } catch { return nil }
    }
    /// Looks for the Mac until it is found or the task is cancelled.
    public static func find(_ code: TVCode, me: LinkIdentity) async -> Paired? {
        let b = NWBrowser(for: .bonjour(type: "_vvlink._tcp", domain: nil), using: .tcp); b.start(queue: .global()); defer { b.cancel() }
        while !Task.isCancelled { 
            let found = b.browseResults.map(\.endpoint)
            let p = await withTaskGroup(of: Paired?.self) { g in for e in found { g.addTask { await claim(e, code, me: me) } }; for await p in g { if let p { g.cancelAll(); return Optional(p) } }; return nil }
            if let p { return p }; try? await Task.sleep(for: .seconds(1))
        }
        return nil
    }
}
