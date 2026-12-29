import Foundation
import Network

/// Small HTTP over a paired connection: enough for these apps and for Apple's player, and nothing more.
public struct HTTPRequest: Sendable { public var method: String, path: String, body = Data(), keep = true }

public final class HTTPStream: @unchecked Sendable {
    public let c: NWConnection; private var buf = Data()
    public init(_ c: NWConnection) { self.c = c }
    public func open(on q: DispatchQueue) async throws {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (k: CheckedContinuation<Void, Error>) in
                let once = Once()
                c.stateUpdateHandler = { s in
                    switch s { case .ready: if once.first() { k.resume() }
                    case .failed(let e): if once.first() { k.resume(throwing: e) }
                    case .waiting(let e): if once.first() { k.resume(throwing: e) }; self.c.cancel()
                    case .cancelled: if once.first() { k.resume(throwing: CancellationError()) }
                    default: break } }
                c.start(queue: q)
            }
        } onCancel: { c.cancel() }
    }
    final class Once: @unchecked Sendable { private let l = NSLock(); private var done = false; func first() -> Bool { l.withLock { defer { done = true }; return !done } } }
    /// How long to wait for the other side to say something, or 0 for as long as it takes.
    var patience = 0.0
    private func more() async throws -> Bool {
        let late = DispatchWorkItem { [c] in c.cancel() }; if patience > 0 { DispatchQueue.global().asyncAfter(deadline: .now() + patience, execute: late) }; defer { late.cancel() }
        let d: Data? = try await withCheckedThrowingContinuation { k in c.receive(minimumIncompleteLength: 1, maximumLength: 1 << 18) { d, _, end, e in if let e { k.resume(throwing: e) } else { k.resume(returning: d ?? (end ? nil : Data())) } } }
        guard let d else { return false }; buf.append(d); return true
    }
    public func send(_ d: Data) async throws { try await withCheckedThrowingContinuation { (k: CheckedContinuation<Void, Error>) in c.send(content: d, completion: .contentProcessed { e in if let e { k.resume(throwing: e) } else { k.resume() } }) } }
    /// The first line and headers, or nil when the other side is done.
    private func head(limit: Int) async throws -> (String, [String: String])? {
        while true {
            if let r = buf.range(of: Data("\r\n\r\n".utf8)) {
                let t = String(decoding: buf[..<r.lowerBound], as: UTF8.self).components(separatedBy: "\r\n"); buf = Data(buf[r.upperBound...]); var h: [String: String] = [:]
                for l in t.dropFirst() { if let c = l.firstIndex(of: ":") { h[l[..<c].lowercased()] = l[l.index(after: c)...].trimmingCharacters(in: .whitespaces) } }
                return (t[0], h)
            }
            if buf.count > limit { throw LinkError.failed("Bad request") }
            if try await !more() { return nil }
        }
    }
    private func body(_ h: [String: String], limit: Int) async throws -> Data {
        let n = Int(h["content-length"] ?? "0") ?? -1; guard n >= 0, n <= limit else { throw LinkError.failed("Bad length") }
        while buf.count < n { if try await !more() { throw LinkError.unreachable } }
        let d = Data(buf.prefix(n)); buf = Data(buf.dropFirst(n)); return d
    }
    public func request(limit: Int = 1 << 16) async throws -> HTTPRequest? {
        guard let (l, h) = try await head(limit: 16_384) else { return nil }
        let p = l.split(separator: " "); guard p.count == 3 else { throw LinkError.failed("Bad request") }
        return HTTPRequest(method: String(p[0]), path: String(p[1]), body: try await body(h, limit: limit), keep: h["connection"]?.lowercased() != "close")
    }
    public func respond(_ status: Int, _ type: String = "application/json", _ d: Data = Data(), headOnly: Bool = false) async throws {
        try await send(Data("HTTP/1.1 \(status) \(status < 300 ? "OK" : "No")\r\nContent-Type: \(type)\r\nContent-Length: \(d.count)\r\nCache-Control: no-store\r\n\r\n".utf8) + (headOnly ? Data() : d))
    }
    public func response() async throws -> (Int, Data) {
        guard let (l, h) = try await head(limit: 16_384) else { throw LinkError.unreachable }
        let s = l.split(separator: " "); return (s.count > 1 ? Int(s[1]) ?? 0 : 0, try await body(h, limit: 1 << 27))
    }
}

/// A device's way to its Mac. Tries every address it knows and keeps the one that works.
public actor HostLink {
    public nonisolated let me: LinkIdentity, host: Data, port: UInt16
    public private(set) var hosts: [String]
    private let q = DispatchQueue(label: "link", attributes: .concurrent)
    public init(me: LinkIdentity, host: Data, port: UInt16, hosts: [String]) { self.me = me; self.host = host; self.port = port; self.hosts = hosts }
    /// The Mac's addresses as they are now. The one that works stays first.
    public func learn(_ h: [String]) { guard !h.isEmpty else { return }; let first = hosts.prefix(1).filter { !h.contains($0) || h.first != $0 }; hosts = Array((first + h.filter { !first.contains($0) }).prefix(16)) }
    /// Reached over cellular or a VPN, as far as the system says.
    public private(set) var away = false
    private var idle: [(HTTPStream, Date)] = []
    /// Drops the connections kept for reuse, after the network changed.
    public func renew() { for (s, _) in idle { s.c.cancel() }; idle = [] }
    private func spare() -> HTTPStream? { while let (s, t) = idle.popLast() { if -t.timeIntervalSinceNow < 60, case .ready = s.c.state { return s }; s.c.cancel() }; return nil }
    private func keep(_ s: HTTPStream) { if idle.count < 3 { idle.append((s, Date())) } else { s.c.cancel() } }

    public func connect() async throws -> HTTPStream {
        // The last good address first; the others join in if it's slow.
        let me = me, id = host, port = port, q = q, list = hosts
        let won: (String, HTTPStream)? = await withTaskGroup(of: (String, HTTPStream)?.self) { g in
            for (i, h) in list.enumerated() { g.addTask {
                if i > 0 { try? await Task.sleep(for: .milliseconds(250 * min(i, 4))) }; if Task.isCancelled { return nil }
                let s = HTTPStream(NWConnection(host: .init(h), port: .init(rawValue: port)!, using: me.parameters { $0 == id }))
                // The system's own limit covers only the first step, not the secure handshake after it.
                let late = DispatchWorkItem { s.c.cancel() }; q.asyncAfter(deadline: .now() + 8, execute: late); defer { late.cancel() }
                do { try await s.open(on: q) } catch { s.c.cancel(); return nil }; return (h, s)
            } }
            var first: (String, HTTPStream)?
            for await r in g { guard let r else { continue }; if first == nil { first = r; g.cancelAll() } else { r.1.c.cancel() } }
            return first
        }
        guard let won else { try Task.checkCancellation(); throw LinkError.unreachable }
        if let i = hosts.firstIndex(of: won.0), i > 0 { hosts.remove(at: i); hosts.insert(won.0, at: 0) }
        if let p = won.1.c.currentPath { away = p.usesInterfaceType(.cellular) || p.usesInterfaceType(.other) }
        return won.1
    }
    public func data(_ path: String, _ body: Data? = nil) async throws -> Data {
        // Reading what's in the library can go over a connection that's already there, which saves several round trips on a slow way.
        let again = body == nil && path.hasPrefix("/s/") && !path.hasSuffix("/lock")
        if again, let s = spare() { do { return try await ask(s, path, nil, keep: true, patience: 6) } catch let e as LinkError { if case .unreachable = e {} else { throw e } } catch { try Task.checkCancellation() } }
        return try await ask(try await connect(), path, body, keep: again, patience: path == "/pair/phone" ? 130 : 45)   // someone has to say yes to a new device first
    }
    private func ask(_ s: HTTPStream, _ path: String, _ body: Data?, keep k: Bool, patience: Double) async throws -> Data {
        var good = false; defer { if good, k { keep(s) } else { s.c.cancel() } }; s.patience = patience
        let (code, d): (Int, Data) = try await withTaskCancellationHandler {
            try await s.send(Data("\(body == nil ? "GET" : "POST") \(path) HTTP/1.1\r\nHost: vault\r\nConnection: \(k ? "keep-alive" : "close")\r\nContent-Length: \(body?.count ?? 0)\r\n\r\n".utf8) + (body ?? Data()))
            return try await s.response()
        } onCancel: { s.c.cancel() }
        good = true
        switch code { case 200, 204: return d; case 401: throw LinkError.locked; default: throw LinkError.refused(String(decoding: d, as: UTF8.self)) }
    }
    /// Sends a piece of a video. A piece says where it belongs, so sending it twice does no harm, and it can use a connection that's already there.
    public func push<T: Decodable>(_ path: String, _ body: Data, _ t: T.Type = T.self) async throws -> T {
        let s: HTTPStream; if let x = spare() { s = x } else { s = try await connect() }
        let late = DispatchWorkItem { s.c.cancel() }; DispatchQueue.global().asyncAfter(deadline: .now() + 120, execute: late); defer { late.cancel() }
        return try JSONDecoder().decode(T.self, from: try await ask(s, path, body, keep: true, patience: 60))
    }
    public func call<T: Decodable>(_ path: String, _ t: T.Type = T.self) async throws -> T { try JSONDecoder().decode(T.self, from: try await data(path)) }
    public func send<B: Encodable>(_ path: String, _ b: B) async throws { _ = try await data(path, try JSONEncoder().encode(b)) }
    public func call<B: Encodable, T: Decodable>(_ path: String, _ b: B, _ t: T.Type = T.self) async throws -> T { try JSONDecoder().decode(T.self, from: try await data(path, try JSONEncoder().encode(b))) }
}

/// Apple's player can't use a paired connection itself, so it talks to this relay, which only this device can reach.
/// It forwards nothing unless the first request carries the session's secret, so other apps can't use it.
public final class Relay: @unchecked Sendable {
    private let l: NWListener, q = DispatchQueue(label: "relay", attributes: .concurrent), link: HostLink, prefix: String
    private let lock = NSLock(); private var open: [ObjectIdentifier: NWConnection] = [:], heard = Date()
    /// How long nothing has come from the Mac.
    public var quiet: Double { lock.withLock { -heard.timeIntervalSinceNow } }
    public init(_ link: HostLink, prefix: String) throws {
        self.link = link; self.prefix = prefix
        let p = NWParameters.tcp; p.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any); l = try NWListener(using: p)
        l.newConnectionHandler = { [weak self] in self?.accept($0) }
    }
    public func start() async throws -> UInt16 {
        try await withCheckedThrowingContinuation { c in
            let once = HTTPStream.Once()
            l.stateUpdateHandler = { [l] s in switch s { case .ready: if once.first() { c.resume(returning: l.port!.rawValue) }; case .failed(let e): if once.first() { c.resume(throwing: e) }; default: break } }; l.start(queue: q) }
    }
    public func stop() { l.cancel(); for c in lock.withLock({ defer { open = [:] }; return Array(open.values) }) { c.cancel() } }
    private func track(_ c: NWConnection) { lock.withLock { open[ObjectIdentifier(c)] = c } }
    private func end(_ a: NWConnection, _ b: NWConnection?) { a.cancel(); b?.cancel(); lock.withLock { open[ObjectIdentifier(a)] = nil; if let b { open[ObjectIdentifier(b)] = nil } } }
    private func accept(_ a: NWConnection) {
        track(a); a.start(queue: q)
        a.receive(minimumIncompleteLength: 8 + prefix.utf8.count, maximumLength: 16_384) { [weak self] d, _, _, _ in
            guard let self, let d, d.starts(with: Data("GET \(self.prefix)".utf8)) || d.starts(with: Data("HEAD \(self.prefix)".utf8)) else { a.cancel(); return }
            Task {
                guard let s = try? await self.link.connect() else { return self.end(a, nil) }; let b = s.c; self.track(b)
                b.stateUpdateHandler = { if case .failed = $0 { self.end(a, b) } }
                do { try await s.send(d) } catch { return self.end(a, b) }; self.pump(a, b); self.pump(b, a, true)
            }
        }
    }
    private func pump(_ a: NWConnection, _ b: NWConnection, _ mac: Bool = false) {
        a.receive(minimumIncompleteLength: 1, maximumLength: 1 << 18) { d, _, end, e in
            if mac, d?.isEmpty == false { self.lock.withLock { self.heard = Date() } }
            if let d, !d.isEmpty { b.send(content: d, completion: .contentProcessed { x in x == nil && !end ? self.pump(a, b, mac) : self.end(a, b) }) } else if end || e != nil { self.end(a, b) } else { self.pump(a, b, mac) }
        }
    }
}
