import CryptoKit
import Foundation
import Network

// Pairing without a code, for a device that can neither scan nor be scanned: an Apple Vision Pro.
// It can be found on the local network while its pairing screen is open. A paired iPhone or iPad connects, both show a number, and both sides say that it matches.
// The new device fixes its part of the exchange before it sees the other's, so someone in between can't search for a key that gives the same number: each try is one chance in a million, and shows.

/// What the new device says about itself, with a promise about the key it shows only later.
struct NearOffer: Codable { var name: String, id: Data, approve: Data, unlock: Data, promise: Data }

enum NearProof {
    static func promise(_ key: Data, name: String, id: Data, approve: Data, unlock: Data) -> Data { LinkProof.mac(key, "near-promise", [Data(name.utf8), id, approve, unlock]) }
    /// The secret both sides end up with, and the number that shows they have the same one.
    static func agree(_ s: SharedSecret, _ o: NearOffer, new: Data, old: Data) -> (secret: Data, number: String) {
        let all = LinkProof.mac(new, "near-all", [old, Data(o.name.utf8), o.id, o.approve, o.unlock, o.promise])
        func key(_ n: String, _ c: Int) -> Data { s.hkdfDerivedSymmetricKey(using: SHA256.self, salt: all, sharedInfo: Data("VideoVault near \(n)".utf8), outputByteCount: c).withUnsafeBytes { Data($0) } }
        let n = key("number", 8).reduce(UInt64(0)) { $0 << 8 | UInt64($1) } % 1_000_000, t = String(format: "%06d", Int(n)); return (key("secret", 16), t.prefix(3) + " " + t.suffix(3))
    }
}
/// Short messages over one connection, each with its length in front.
private struct Wire: @unchecked Sendable {
    let c: NWConnection
    func send(_ d: Data) async throws {
        guard d.count > 0, d.count <= 8192 else { throw LinkError.failed("That message is too long.") }
        try await withCheckedThrowingContinuation { (k: CheckedContinuation<Void, Error>) in c.send(content: Data([UInt8(d.count >> 8), UInt8(d.count & 255)]) + d, completion: .contentProcessed { if let e = $0 { k.resume(throwing: e) } else { k.resume() } }) }
    }
    private func read(_ n: Int) async throws -> Data { try await withCheckedThrowingContinuation { k in c.receive(minimumIncompleteLength: n, maximumLength: n) { d, _, _, e in if let d, d.count == n { k.resume(returning: d) } else { k.resume(throwing: e ?? .posix(.ECONNRESET)) } } } }
    func next() async throws -> Data { let h = [UInt8](try await read(2)), n = Int(h[0]) << 8 | Int(h[1]); guard n > 0, n <= 8192 else { throw LinkError.failed("That message is too long.") }; return try await read(n) }
}

/// The new device's side: found by others only while this is running, and talking to one at a time.
public final class NearDoor: @unchecked Sendable {
    public static let type = "_vvnew._tcp"
    public enum Event: Equatable, Sendable { case number(String), gone, told(Paired) }
    public let events: AsyncStream<Event>
    private let out: AsyncStream<Event>.Continuation, listener: NWListener, q = DispatchQueue(label: "neardoor"), name: String, id: Data, approve: Data, unlock: Data
    private var now: NWConnection?   // on q
    public init(name: String, me: LinkIdentity, keys: PhoneKeys, announced: Bool = true) throws {
        self.name = name; id = me.id; approve = keys.approve; unlock = keys.unlock; listener = try NWListener(using: .tcp); (events, out) = AsyncStream.makeStream()
        if announced { listener.service = .init(name: UUID().uuidString, type: Self.type) }   // the name says nothing
    }
    public func start() async -> UInt16? {
        let l = listener, s = AsyncStream<UInt16?> { k in
            l.stateUpdateHandler = { switch $0 { case .ready: k.yield(l.port?.rawValue); k.finish(); case .failed, .cancelled: k.yield(nil); k.finish(); default: break } }
            l.newConnectionHandler = { [weak self] c in guard let self, self.now == nil else { return c.cancel() }; self.now = c; c.start(queue: self.q); Task { await self.serve(c) } }
            l.start(queue: q); q.asyncAfter(deadline: .now() + 10) { k.yield(nil); k.finish() }
        }
        for await p in s { return p }; return nil
    }
    public func stop() { listener.cancel(); q.async { self.now?.cancel() }; out.finish() }
    /// Ends the exchange that shows a number now.
    public func refuse() { q.async { self.now?.cancel() } }
    private func serve(_ c: NWConnection) async {
        let w = Wire(c: c), early = Task { try await Task.sleep(for: .seconds(10)); c.cancel() }, late = Task { try await Task.sleep(for: .seconds(180)); c.cancel() }; var shown = false, done = false
        do {
            let e = P256.KeyAgreement.PrivateKey(), new = e.publicKey.x963Representation, o = NearOffer(name: name, id: id, approve: approve, unlock: unlock, promise: NearProof.promise(new, name: name, id: id, approve: approve, unlock: unlock))
            try await w.send(JSONEncoder().encode(o)); let old = try await w.next(), s = try e.sharedSecretFromKeyAgreement(with: P256.KeyAgreement.PublicKey(x963Representation: old)); try await w.send(new); early.cancel()
            let a = NearProof.agree(s, o, new: new, old: old); shown = true; out.yield(.number(a.number))
            let t = try JSONDecoder().decode(TVTold.self, from: try await w.next())
            guard t.mac.host.count == 32, LinkProof.matches(t.proof, LinkProof.told(a.secret, t.mac, tv: id)) else { throw LinkError.refused("") }
            done = true; out.yield(.told(t.mac)); try await w.send(Data([1])); try? await Task.sleep(for: .milliseconds(500))
        } catch {}
        early.cancel(); late.cancel(); c.cancel(); q.async { self.now = nil }; if shown, !done { out.yield(.gone) }
    }
}
/// The paired iPhone's side of one exchange.
public final class NearDevice: @unchecked Sendable {
    /// Ready to be added like a scanned one. It only is the device in front of the person if that shows the same number.
    public let code: TVCode, number: String
    private let w: Wire
    private init(_ w: Wire, _ c: TVCode, _ n: String) { self.w = w; code = c; number = n }
    public static func meet(_ e: NWEndpoint) async throws -> NearDevice {
        let c = NWConnection(to: e, using: .tcp), w = Wire(c: c); c.start(queue: .global()); let limit = Task { try await Task.sleep(for: .seconds(10)); c.cancel() }; defer { limit.cancel() }
        do {
            let o = try JSONDecoder().decode(NearOffer.self, from: try await w.next()), mine = P256.KeyAgreement.PrivateKey(), old = mine.publicKey.x963Representation; try await w.send(old); let new = try await w.next()
            guard o.id.count == 32, o.name.utf8.count <= 240, o.approve.count == 65, o.unlock.count == 65, LinkProof.matches(o.promise, NearProof.promise(new, name: o.name, id: o.id, approve: o.approve, unlock: o.unlock)) else { throw LinkError.refused("") }
            let a = NearProof.agree(try mine.sharedSecretFromKeyAgreement(with: .init(x963Representation: new)), o, new: new, old: old)
            return NearDevice(w, TVCode(name: o.name, id: o.id, secret: a.secret, approve: o.approve, unlock: o.unlock), a.number)
        } catch { c.cancel(); throw LinkError.failed("The new device didn't answer. Keep VideoVault open on it and try again.") }
    }
    /// Tells it which Mac it now belongs to. False when it has gone.
    public func tell(_ l: HostLink) async -> Bool {
        let p = Paired(host: l.host, port: l.port, hosts: await l.hosts), c = w.c, limit = Task { try await Task.sleep(for: .seconds(10)); c.cancel() }; defer { limit.cancel(); c.cancel() }
        do { try await w.send(JSONEncoder().encode(TVTold(mac: p, proof: LinkProof.told(code.secret, p, tv: code.id)))); return try await w.next() == Data([1]) } catch { return false }
    }
    public func leave() { w.c.cancel() }
}
