import Combine
import CryptoKit
import Foundation
import ImageIO
import Link
import Network
import UniformTypeIdentifiers

/// Serves this Mac's library to its paired devices, and to nothing else.
@MainActor public final class RemoteHost: ObservableObject {
    public struct Session: Identifiable { public let id = UUID(); public let device: Data, name: String; let token: String; public let since = Date(); public internal(set) var seen = Date(), used = Date(); public internal(set) var playing: Date? }
    public struct NewPhone: Identifiable { public let id = UUID(); public let name: String, check: String; let device: Device }
    /// `help` is a Mac asking for a yes on an iPhone. It lasts only while that Mac keeps looking for the answer.
    private struct Ask { var ask: Waiting.Ask; var answer: UnlockResult?, help = false, seen = Date() }

    /// The paired device that shows the code on screen now, and what devices want to change about others.
    private var inviter: Data?, joining: Data?, changes: [UUID: Change] = [:]
    private struct Change { var it: DeviceChange, elsewhere: Bool, at = Date(), allowed: Bool? = nil }

    /// Whether a paired device, not this Mac, shows the code and decides.
    public var isInviting: Bool { inviter != nil }
    @Published public private(set) var isOn = false
    @Published public private(set) var problem: String?
    @Published public private(set) var sessions: [Session] = []
    /// The code on screen for an iPhone to scan, while pairing.
    @Published public private(set) var code: HostCode?
    public private(set) var typedCode = ""
    private var beats = 0
    /// An iPhone that scanned the code and waits for a yes here.
    @Published public private(set) var newPhone: NewPhone?
    @Published public private(set) var lastPaired: String?
    public var isServing: Bool { !sessions.isEmpty }
    /// Someone is watching right now, so heavy work can wait.
    public var isStreaming: Bool { streams.values.contains { -$0.used.timeIntervalSinceNow < 30 } }
    /// Runs just before an iPhone opens a locked library, so the app can keep its own window locked; false when that failed.
    public var willOpen: (Bool) -> Void = { _ in }
    /// False while this Mac's own window is locked: a PIN must not open what the owner has locked.
    public var pinAllowed: () -> Bool = { true }
    public var extraAddress = "", playClips = true
    public nonisolated static let defaultPort: UInt16 = 8791

    let library: Library, port: UInt16
    private var listener: NWListener?, me: LinkIdentity?, codeEnds = Date.distantPast, phoneAnswer: CheckedContinuation<Bool, Never>?
    private var tv: (code: TVCode, ends: Date)?, asks: [UUID: Ask] = [:], streams: [UUID: (s: Streamer, used: Date, file: UUID)] = [:]
    private var watch: AnyCancellable?, version = 0, cached: (Int, Data)?, timer: Timer?, awake: NSObjectProtocol?, restart: Task<Void, Never>?
    private let trust = Trust(), q = DispatchQueue(label: "host", qos: .userInitiated, attributes: .concurrent), boot = UUID().uuidString.prefix(8)
    private var unlocking = false
    private var links: [ObjectIdentifier: (Data, HTTPStream)] = [:]

    /// Who may finish a handshake. Read from connection threads.
    private final class Trust: @unchecked Sendable {
        private let l = NSLock(); private var known: Set<Data> = [], open = false
        func set(_ k: Set<Data>, open o: Bool) { l.withLock { known = k; open = o } }
        func allows(_ d: Data) -> Bool { l.withLock { open || known.contains(d) } }
    }

    /// Keeps strangers from piling up connections. Counted before anything is known about the caller.
    private final class Door: @unchecked Sendable {
        private let l = NSLock(); private var open: [ObjectIdentifier: (from: String, met: Bool)] = [:]
        func enter(_ c: NWConnection) -> Bool {
            var from = ""; if case .hostPort(let h, _) = c.endpoint { from = "\(h)" }
            return l.withLock { guard open.count < 128, open.values.count(where: { !$0.met }) < 32, open.values.count(where: { !$0.met && $0.from == from }) < 12 else { return false }; open[ObjectIdentifier(c)] = (from, false); return true }
        }
        func met(_ c: NWConnection) { l.withLock { open[ObjectIdentifier(c)]?.met = true } }
        func leave(_ c: NWConnection) { l.withLock { _ = open.removeValue(forKey: ObjectIdentifier(c)) } }
    }
    private let door = Door()
    /// Hangs up unless it's cancelled in time.
    private nonisolated static func hangUp(_ c: NWConnection, after s: Double) -> Task<Void, Never> { Task.detached { try? await Task.sleep(for: .seconds(s)); if !Task.isCancelled { c.cancel() } } }

    public init(_ l: Library, port: UInt16 = RemoteHost.defaultPort) {
        library = l; self.port = port
        watch = l.objectWillChange.sink { [weak self] in Task { @MainActor in self?.libraryChanged() } }
    }

    // MARK: On and off

    public func start() {
        guard !isOn else { return }; isOn = true; problem = nil
        timer = .scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tidy() } }
        listen()
    }
    public func stop() { receiving.removeAll();
        isOn = false; timer?.invalidate(); timer = nil; restart?.cancel(); listener?.cancel(); listener = nil; me = nil; cancelPairing(); tv = nil; endAll(); for (_, s) in links.values { s.c.cancel() }; links = [:]; asks = [:]
    }
    /// Nothing listens until a first device is being paired or has been.
    private func listen() {
        guard isOn, listener == nil, let id = try? library.hostIdentityIfNeeded(code != nil) else { return }
        do {
            let t = trust, p = id.parameters { t.allows($0) }; p.allowLocalEndpointReuse = true
            let l = try NWListener(using: p, on: .init(rawValue: port)!); me = id; listener = l; refreshTrust()
            l.stateUpdateHandler = { [weak self] s in Task { @MainActor in
                guard let self, self.listener === l else { return }
                switch s { case .ready: self.problem = nil
                case .failed(let e): self.problem = "Devices can't connect: \(e.localizedDescription)"; self.listener = nil; self.restart = Task { try? await Task.sleep(for: .seconds(10)); if !Task.isCancelled { self.listen() } }
                default: break } } }
            l.newConnectionHandler = { [weak self, door] c in guard door.enter(c) else { c.cancel(); return }; Task { await self?.serve(c); door.leave(c) } }
            l.start(queue: q)
        } catch { problem = "Devices can't connect: \(error.localizedDescription)" }
    }
    private func libraryChanged() {
        version += 1
        if library.state != .open { if !sessions.isEmpty || !streams.isEmpty { endAll() }; cancelPairing() }   // a TV just added may still collect its answer
        refreshTrust(); if isOn, listener == nil { listen() }
        // A removed device is cut off at once.
        if library.state == .open { let k = Set(library.devices.map(\.id)); for s in sessions where !k.contains(s.device) { end(s.id) }; for (i, l) in links where !k.contains(l.0) && !isPairing && l.0 != joining { l.1.c.cancel(); links[i] = nil } }
        if library.state == .none || library.state == .moved || (library.state == .open && me != nil && ((try? library.hostIdentityIfNeeded(false)) ?? nil)?.id != me?.id) { listener?.cancel(); listener = nil; me = nil; if isOn { listen() } }
    }
    private var isPairing: Bool { code != nil || tv != nil }
    private func refreshTrust() { trust.set(Set(library.state == .open ? library.devices.map(\.id) : library.readDeviceFile()?.devices.map(\.id) ?? []), open: isPairing) }
    private func device(_ id: Data) -> Device? { (library.state == .open ? library.devices : library.readDeviceFile()?.devices ?? []).first { $0.id == id } }
    private func tidy() {
        let now = Date(); beats += 1; if isPairing, beats % 3 == 0 { advertise(again: true) }
        if code != nil, now > codeEnds, newPhone == nil { cancelPairing() }
        if let t = tv, now > t.ends { tv = nil; refreshTrust(); advertise() }
        asks = asks.filter { now.timeIntervalSince($0.value.ask.at) < 180 && (!$0.value.help || now.timeIntervalSince($0.value.seen) < 12) }
        // A device that went quiet has left; it has to be let in again.
        for s in sessions where now.timeIntervalSince(s.seen) > 150 || now.timeIntervalSince(s.used) > 45 * 60 { end(s.id) }   // checking for changes doesn't count as use
        changes = changes.filter { now.timeIntervalSince($0.value.at) < 180 }; receiving.tidy()
        for (k, v) in streams where now.timeIntervalSince(v.used) > 600 { v.s.stop(); streams[k] = nil }
        if sessions.isEmpty != (awake == nil) { if let a = awake { ProcessInfo.processInfo.endActivity(a); awake = nil } else { awake = ProcessInfo.processInfo.beginActivity(options: [.idleSystemSleepDisabled, .userInitiatedAllowingIdleSystemSleep], reason: "Playing on another device") } }
    }
    /// Lets other Macs add videos, through this queue. `place` says where they go.
    public func takesVideos(_ q: ImportQueue, place: @escaping () async throws -> UUID) { receiving.queue = q; receiving.place = place }
    public var isReceiving: Bool { receiving.isBusy }
    private lazy var receiving = Receiving(library)
    public var isPlayingSomewhere: Bool { sessions.contains { $0.playing.map { -$0.timeIntervalSinceNow < 90 } ?? false } }
    public func end(_ id: UUID) {
        if let s = sessions.first(where: { $0.id == id }) { if inviter == s.device { cancelPairing() }; changes = changes.filter { $0.value.it.by != s.device } }   // what it was changing ends with it
        sessions.removeAll { $0.id == id }; if sessions.isEmpty { stopStreams() }
    }
    public func endAll() { sessions = []; stopStreams() }
    private func stopStreams() { for s in streams.values { s.s.stop() }; streams = [:]; cached = nil }

    // MARK: Pairing

    /// Every address a device could reach this Mac by, VPN included.
    public nonisolated static func addresses(_ extra: String = "") -> [String] {
        var out = LinkAddress.all(); var n = [CChar](repeating: 0, count: 256); if gethostname(&n, 256) == 0 { let s = String(cString: n); if s.hasSuffix(".local") { out.append(s) } }
        let e = extra.trimmingCharacters(in: .whitespaces); if !e.isEmpty { out.append(e) }; return out
    }
    public func startPairing() throws {
        guard library.state == .open else { throw VaultError.locked }; lastPaired = nil; inviter = nil
        guard let id = try library.hostIdentity() else { throw VaultError.locked }
        let typed = TypedCode.new(); code = HostCode(hosts: Self.addresses(extraAddress), port: port, id: id.id, secret: TypedCode.secret(typed)); typedCode = typed; codeEnds = Date().addingTimeInterval(300)
        if let m = me, m.id != id.id { listener?.cancel(); listener = nil; me = nil }
        if !isOn { start() } else { listen() }; refreshTrust(); advertise()
    }
    public func cancelPairing() { code = nil; inviter = nil; answerPhone(false); refreshTrust(); advertise() }
    public func answerPhone(_ yes: Bool) { newPhone = nil; let a = phoneAnswer; phoneAnswer = nil; a?.resume(returning: yes) }

    private func pairPhone(_ id: Data, _ b: PhonePairing) async throws -> Data {
        guard let c = code, let me, Date() < codeEnds, newPhone == nil, library.state == .open, b.tv == true ? b.approve == TVKeys().approve && b.unlock.isEmpty : b.approve.count == 65 && b.unlock.count == 65, LinkProof.matches(b.proof, LinkProof.phone(c.secret, host: me.id, device: id, approve: b.approve, unlock: b.unlock)),
              b.tv == true || (try? P256.Signing.PublicKey(x963Representation: b.approve)) != nil && (try? P256.KeyAgreement.PublicKey(x963Representation: b.unlock)) != nil else { throw LinkError.refused("That code is no longer valid. Show a new one on the Mac.") }
        let d = b.tv == true ? Device(id: id, name: Self.tidyName(b.name, "Apple TV"), kind: .tv) : Device(id: id, name: Self.tidyName(b.name, "iPhone"), kind: .phone, approve: b.approve, unlock: b.unlock)
        code = nil; joining = id; advertise(); defer { joining = nil }   // the code is used up, but this one still waits for its answer
        let yes = await withCheckedContinuation { k in phoneAnswer = k; newPhone = NewPhone(name: d.name, check: LinkProof.check(c.secret, host: me.id, device: id, approve: b.approve, unlock: b.unlock), device: d); Task { try? await Task.sleep(for: .seconds(120)); if self.newPhone?.device.id == id { self.answerPhone(false) } } }
        guard yes, library.state == .open else { refreshTrust(); throw LinkError.refused("The Mac didn't accept this device.") }
        try library.addDevice(d); lastPaired = d.name; refreshTrust(); return try JSONEncoder().encode(hello())
    }
    // MARK: Devices that add and remove devices

    private func info() -> [DeviceInfo] { library.devices.map { d in DeviceInfo(id: d.id, name: d.name, symbol: d.symbol, added: d.added, connected: sessions.contains { $0.device == d.id }) } }
    /// Shows a code on a paired device. Nobody gets in with it before a protected key has said yes to that very device.
    private func invite(_ d: Device) throws -> Invite {
        guard inviter == d.id || code == nil && newPhone == nil else { throw LinkError.refused("Another device is being added right now. Try again in a few minutes.") }
        if newPhone != nil { answerPhone(false) }
        do { try startPairing() } catch { throw LinkError.refused("A code can't be shown right now. Try again in a moment.") }
        inviter = d.id; return Invite(code: code.map { LinkCode.text($0, "host") } ?? "", typed: TypedCode.shown(typedCode))
    }
    private func invited(_ d: Device) -> InviteState {
        guard inviter == d.id else { return InviteState(isOn: false) }
        if let n = newPhone { return InviteState(isOn: true, device: n.device.id, name: n.name, check: n.check) }; return InviteState(isOn: code != nil)
    }
    /// Notes what a device wants to change. It happens only with a signature from this device or, if that has no biometrics, from a paired iPhone or iPad.
    private func ask(_ d: Device, _ r: ChangeRequest) throws -> DeviceChange {
        let name: String, check: String?
        if r.add { guard inviter == d.id, let n = newPhone, n.device.id == r.device else { throw LinkError.refused("That device is no longer waiting. Show a new code.") }; (name, check) = (n.name, n.check) }
        else { guard r.device != d.id, let t = device(r.device) else { throw LinkError.refused("That device isn't paired any more.") }; (name, check) = (t.name, nil) }
        if r.elsewhere, !library.devices.contains(where: { $0.kind == .phone && !$0.isMac && $0.id != d.id && $0.id != r.device }) { throw LinkError.refused("An iPhone or iPad has to confirm this, and no other one is paired. Do it in VideoVault on the Mac that holds the library.") }
        changes = changes.filter { $0.value.it.by != d.id }
        let c = DeviceChange(id: UUID(), device: r.device, add: r.add, name: name, check: check, by: d.id, byName: d.name); changes[c.id] = Change(it: c, elsewhere: r.elsewhere); return c
    }
    private static func signed(_ key: Data?, _ signature: Data, _ what: Data) -> Bool { guard let key, let k = try? P256.Signing.PublicKey(x963Representation: key), let s = try? P256.Signing.ECDSASignature(derRepresentation: signature) else { return false }; return k.isValidSignature(s, for: what) }
    /// Adding a device takes the key behind Face ID, or on an iPhone or iPad the one that also works after the passcode. Nothing else accepts that one.
    private static func mayAdd(_ d: Device, _ signature: Data, _ what: Data) -> Bool { signed(d.approve, signature, what) || signed(d.adds, signature, what) }
    private func adder(_ d: Device, _ b: AdderKey) throws {
        guard library.state == .open, let me, ["iphone", "ipad"].contains(d.symbol), b.key.count == 65, b.key != d.approve, (try? P256.Signing.PublicKey(x963Representation: b.key)) != nil, Self.signed(d.approve, b.signature, LinkProof.adder(host: me.id, device: d.id, key: b.key)) else { throw LinkError.refused("The Mac didn't accept that key.") }
        if d.adds != b.key { try library.setAdder(d.id, b.key) }
    }
    private func answer(_ d: Device, _ a: ChangeAnswer) async throws {
        guard library.state == .open, let me, let c = changes[a.id], c.allowed == nil else { throw LinkError.refused("That request has ended. Ask again.") }
        guard c.it.by == d.id || c.elsewhere, c.it.device != d.id, case let what = LinkProof.change(host: me.id, c.it, allow: a.allow), c.it.add && a.allow ? Self.mayAdd(d, a.signature, what) : Self.signed(d.approve, a.signature, what) else { throw LinkError.refused("The Mac didn't accept that approval.") }
        changes[a.id]?.allowed = a.allow
        guard a.allow else { if c.it.add, newPhone?.device.id == c.it.device { answerPhone(false) }; return }
        do {
            if c.it.add {
                guard newPhone?.device.id == c.it.device else { throw LinkError.refused("That device is no longer waiting. Show a new code.") }
                answerPhone(true); let end = Date().addingTimeInterval(5); while !library.devices.contains(where: { $0.id == c.it.device }), Date() < end { try? await Task.sleep(for: .milliseconds(20)) }
                guard library.devices.contains(where: { $0.id == c.it.device }) else { throw LinkError.refused("The device couldn't be added. Try again.") }
            } else {
                guard device(c.it.device) != nil else { return }
                do { try library.removeDevice(c.it.device) } catch { throw LinkError.refused("The device couldn't be removed. Try again, or remove it on the Mac that holds the library.") }
            }
        } catch { changes[a.id]?.allowed = false; throw error }
    }
    private func pairTV(_ from: Device, _ b: TVPairing) throws {
        guard library.state == .open else { throw LinkError.refused("Unlock VideoVault on the Mac first.") }
        guard let me, b.code.secret.count >= 16, b.code.id.count == 32, Self.mayAdd(from, b.signature, LinkProof.adding(host: me.id, tv: b.code)) else { throw LinkError.refused("This device isn't allowed to add another one.") }
        let known = device(b.code.id), d: Device
        if b.code.isTV { guard known?.kind != .phone else { throw LinkError.refused("That isn't an Apple TV.") }; d = Device(id: b.code.id, name: Self.tidyName(b.code.name, "Apple TV"), kind: .tv) } else {
            guard let a = b.code.approve, let u = b.code.unlock, a.count == 65, u.count == 65, (try? P256.Signing.PublicKey(x963Representation: a)) != nil, (try? P256.KeyAgreement.PublicKey(x963Representation: u)) != nil else { throw LinkError.refused("That code isn't complete. Show a new one on the new device.") }
            // Scanned twice is fine. Nobody's keys are ever swapped for others this way.
            guard known == nil || known?.kind == .phone && known?.approve == a && known?.unlock == u else { throw LinkError.refused("That device is already paired. Remove it first, then pair it again.") }
            d = Device(id: b.code.id, name: known?.name ?? Self.tidyName(b.code.name, "iPhone"), kind: .phone, approve: a, unlock: u)
        }
        if known == nil || b.code.isTV { try library.addDevice(d) }
        // The new device doesn't know this Mac yet, so it can be found for two minutes. The name says nothing.
        tv = (b.code, Date().addingTimeInterval(120)); refreshTrust(); advertise(); lastPaired = d.name
    }
    /// Only while something is being paired can this Mac be found on the network, under a name that says nothing.
    /// Announced again now and then: the first time, macOS asks the owner about the local network, and what was announced before the answer is lost.
    private func advertise(again: Bool = false) { let on = isPairing; if again, on { listener?.service = nil }; if on, listener?.service == nil { listener?.service = .init(name: UUID().uuidString, type: "_vvlink._tcp") } else if !on, listener?.service != nil { listener?.service = nil } }
    nonisolated static func tidyName(_ s: String, _ none: String) -> String { let t = String(s.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }).trimmingCharacters(in: .whitespacesAndNewlines); return t.isEmpty ? none : String(t.prefix(60)) }

    // MARK: Unlocking

    private func hello() -> Hello { Hello(state: library.state == .open ? "open" : library.state == .locked ? "locked" : "unavailable", hosts: Self.addresses(extraAddress)) }
    private func waiting(_ d: Device) -> Waiting {
        let f = library.state == .locked ? library.readDeviceFile() : nil
        return Waiting(library: f?.library, ephemeral: f?.slots.first { $0.device == d.id }?.ephemeral, asks: asks.values.filter { a in a.answer == nil && (a.ask.device == d.id || a.help || device(a.ask.device)?.kind == .tv) }.map(\.ask).sorted { $0.at < $1.at },
                       changes: library.state == .open ? changes.values.filter { $0.elsewhere && $0.allowed == nil && $0.it.by != d.id && $0.it.device != d.id }.sorted { $0.at < $1.at }.map(\.it) : nil)
    }
    private func approve(_ d: Device, _ a: Approval) async throws {
        guard let me, let ask = asks[a.id], ask.answer == nil else { throw LinkError.refused("That request has ended. Ask again.") }
        guard let pk = d.approve, let k = try? P256.Signing.PublicKey(x963Representation: pk), let s = try? P256.Signing.ECDSASignature(derRepresentation: a.signature), k.isValidSignature(s, for: LinkProof.approval(host: me.id, tv: ask.ask.device, request: a.id, allow: a.allow)) else { throw LinkError.refused("The Mac didn't accept that approval.") }
        guard a.allow else { asks[a.id]?.answer = UnlockResult(denied: true); return }
        guard !unlocking else { throw LinkError.refused("Another iPhone is unlocking the library. Try again in a moment.") }
        if library.state == .locked {
            unlocking = true; defer { unlocking = false }
            guard let w = a.wrap else { throw LinkError.refused("The library on the Mac is locked.") }
            willOpen(true); do { try await library.unlock(device: d.id, wrap: w) } catch { if library.state != .open { willOpen(false) }; throw LinkError.refused("The library on the Mac couldn't be opened. Unlock it there.") }
            // The device's first look should find the videos there. A drive that has to wake up doesn't hold it back for long.
            var found = false; Task { await library.refreshLocations(); found = true }; let end = Date().addingTimeInterval(3); while !found, Date() < end { try? await Task.sleep(for: .milliseconds(20)) }
        }
        // Checked again: only the list inside the open library counts.
        guard library.state == .open, let now = device(d.id), now.kind == .phone, now.approve == pk, let t = device(ask.ask.device), t.kind == .tv || t.id == d.id || ask.help, asks[a.id] != nil else { throw LinkError.refused("That device isn't paired any more.") }
        if t.kind == .tv { try? library.countPIN(t.id, 0) }; let token = open(t); asks[a.id]?.answer = UnlockResult(token: token)
    }
    private func open(_ d: Device) -> String { let t = randomBytes(32).map { String(format: "%02x", $0) }.joined(); sessions.removeAll { $0.device == d.id }; sessions.append(Session(device: d.id, name: d.name, token: t)); tidy(); return t }
    private func pin(_ d: Device, _ p: String) throws -> UnlockResult {
        guard library.state == .open, pinAllowed() else { throw LinkError.refused("The library on the Mac is locked. Approve on your iPhone instead.") }
        guard let real = library.pin else { throw LinkError.refused("No PIN has been set on the Mac.") }
        let tried = device(d.id)?.wrongPINs ?? 5; guard tried < 5 else { throw LinkError.refused("Too many wrong PINs. Approve on your iPhone instead.") }
        do { try library.countPIN(d.id, tried + 1) } catch { throw LinkError.refused("The Mac can't check PINs right now. Approve on your iPhone instead.") }   // saved first, so quitting doesn't give more tries
        guard LinkProof.matches(Data(SHA256.hash(data: Data(p.utf8))), Data(SHA256.hash(data: Data(real.utf8)))) else { let n = 4 - tried; throw LinkError.refused(n == 0 ? "Too many wrong PINs. Approve on your iPhone instead." : "That PIN isn't right. \(n) \(n == 1 ? "try" : "tries") left.") }
        try? library.countPIN(d.id, 0); return UnlockResult(token: open(d))
    }

    // MARK: Answering

    private func serve(_ c: NWConnection) async {
        let s = HTTPStream(c); let first = Self.hangUp(c, after: 10); do { try await s.open(on: q) } catch { first.cancel(); c.cancel(); return }; first.cancel()
        guard isOn, let id = LinkIdentity.peer(of: c) else { c.cancel(); return }
        let key = ObjectIdentifier(s); links[key] = (id, s); defer { links[key] = nil; c.cancel() }
        do {
            while true {
                let known = device(id) != nil; if known { door.met(c) }
                let quiet = Self.hangUp(c, after: known ? 180 : 10), next = try? await s.request(limit: known ? SendState.piece + 1024 : 1 << 16); quiet.cancel(); guard let r = next else { break }
                if !known, !isPairing { break }
                do {
                    guard let (type, d) = try await answer(id, r) else { try await s.respond(404, "text/plain", Data("Not found".utf8)); continue }
                    try await s.respond(200, type, d, headOnly: r.method == "HEAD")
                } catch LinkError.locked { try await s.respond(401, "text/plain") }
                catch let e as NWError { throw e }
                catch { try await s.respond(403, "text/plain", Data(error.localizedDescription.utf8)) }
                if !r.keep { break }
            }
        } catch {}
        // Let the last bytes leave before closing.
        c.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in }); try? await Task.sleep(for: .milliseconds(300))
    }
    private func body<T: Decodable>(_ r: HTTPRequest) throws -> T { do { return try JSONDecoder().decode(T.self, from: r.body) } catch { throw LinkError.refused("The app on this device needs updating.") } }
    private func json<T: Encodable>(_ v: T) throws -> (String, Data) { ("application/json", try JSONEncoder().encode(v)) }

    private func answer(_ id: Data, _ r: HTTPRequest) async throws -> (String, Data)? {
        let ok = ("application/json", Data("{}".utf8)), p = r.path.split(separator: "/").map(String.init)
        guard let d = device(id) else {   // not paired: only these two, and only while pairing
            if r.path == "/pair/phone" { return ("application/json", try await pairPhone(id, body(r))) }
            // A device whose code was typed doesn't know which Mac it's for. The proof only helps someone who has the code.
            if r.path == "/pair/find", let c = code, let me, Date() < codeEnds, newPhone == nil { return try json(TVClaim(proof: LinkProof.host(c.secret, host: me.id, tv: id), port: port, hosts: Self.addresses(extraAddress))) }
            return nil
        }
        if r.path == "/hello" { return try json(hello()) }
        switch (d.kind, p.first) {
        case (.phone, "waiting"): return try json(waiting(d))
        case (.phone, "approve"): try await approve(d, body(r)); return ok
        case (.phone, "change"): try await answer(d, body(r)); return ok
        case (.phone, "adder"): try adder(d, body(r)); return ok
        case (.phone, "pair") where p.last == "tv": try pairTV(d, body(r)); return ok
        case (_, "pair") where p.last == "claim":
            guard let t = tv, t.code.id == id, let me else { return nil }; tv = (t.code, min(t.ends, Date().addingTimeInterval(15)))   // it can ask again if the answer got lost
            return try json(TVClaim(proof: LinkProof.host(t.code.secret, host: me.id, tv: id), port: port, hosts: Self.addresses(extraAddress)))
        // An iPhone asks for itself the same way, and only its own signature lets it in.
        case (.tv, "unlock"), (.phone, "unlock"):
            if tv?.code.id == id { tv = nil; refreshTrust(); advertise() }
            if p.last == "help", d.kind == .phone {
                let all = library.state == .open ? library.devices : library.readDeviceFile()?.devices ?? []
                guard all.contains(where: { $0.kind == .phone && $0.id != id && !$0.isMac }) else { throw LinkError.refused("No iPhone or iPad is paired with the library. On the Mac that holds it, choose Settings › Devices, then Pair a Device.") }
                asks = asks.filter { $0.value.ask.device != id }; let a = Waiting.Ask(id: UUID(), name: d.name, device: id, at: Date(), mac: true); asks[a.id] = Ask(ask: a, help: true); return try json(UnlockTicket(id: a.id))
            }
            if p.last == "ask" {
                asks = asks.filter { $0.value.ask.device != id }; let a = Waiting.Ask(id: UUID(), name: d.name, device: id, at: Date()); asks[a.id] = Ask(ask: a); return try json(UnlockTicket(id: a.id, pin: d.kind == .tv && library.state == .open && pinAllowed() && library.pin != nil && d.wrongPINs < 5))
            }
            if p.last == "pin", d.kind == .tv { let e: PINEntry = try body(r); return try json(pin(d, e.pin)) }
            guard p.count == 3, p[1] == "result", let i = UUID(uuidString: p[2]), let a = asks[i], a.ask.device == id else { throw LinkError.refused("That request has ended.") }
            if a.answer != nil { asks[i] = nil } else { asks[i]?.seen = Date() }; return try json(a.answer ?? UnlockResult())
        case (_, "s"):
            guard p.count >= 3, library.state == .open, let i = sessions.firstIndex(where: { LinkProof.matches(Data($0.token.utf8), Data(p[1].utf8)) && $0.device == id }) else { throw LinkError.locked }
            sessions[i].seen = Date(); if p[2] != "library", p[2] != "ping" { sessions[i].used = Date() }; return try await session(i, d, Array(p.dropFirst(2)), r)
        default: return nil
        }
    }
    private func session(_ i: Int, _ d: Device, _ p: [String], _ r: HTTPRequest) async throws -> (String, Data)? {
        let ok = ("application/json", Data("{}".utf8))
        func video(_ s: String) throws -> Video { guard let u = UUID(uuidString: s), let v = library.videos.first(where: { $0.id == u }) else { throw LinkError.refused("That video is no longer in the library.") }; return v }
        switch p[0] {
        case "ping": return ok
        case "lock": end(sessions[i].id); return ok
        case "devices": return try json(info())
        case "rename":
            let b: DeviceName = try body(r); guard device(b.device) != nil else { throw LinkError.refused("That device isn't paired any more.") }
            do { try library.renameDevice(b.device, to: b.name) } catch { throw LinkError.refused("The name couldn't be saved. Try again.") }; return ok
        case "invite":
            switch p.last { case "start": return try json(invite(d)); case "stop": if inviter == d.id { cancelPairing() }; return ok; default: return try json(invited(d)) }
        case "change":
            if p.last == "ask" { return try json(ask(d, body(r))) }; if p.last == "stop" { changes = changes.filter { $0.value.it.by != d.id }; return ok }
            guard p.count == 2, let u = UUID(uuidString: p[1]), let c = changes[u], c.it.by == d.id else { throw LinkError.refused("Nobody answered in time. Try again.") }; return try json(ChangeResult(allowed: c.allowed))
        case "keys":   // a Mac whose old keys are gone makes new ones once it has been let in
            let k: NewKeys = try body(r)
            guard d.kind == .phone, k.approve.count == 65, k.unlock.count == 65, (try? P256.Signing.PublicKey(x963Representation: k.approve)) != nil, (try? P256.KeyAgreement.PublicKey(x963Representation: k.unlock)) != nil else { throw LinkError.refused("Those keys can't be used.") }
            try library.setKeys(d.id, approve: k.approve, unlock: k.unlock); return ok
        case "library":
            let tag = "\(boot)-\(version)-\(playClips)"; if p.count > 1, p[1] == tag { return ("application/json", Data()) }
            if cached?.0 != version { cached = (version, try JSONEncoder().encode(snapshot(tag))) }; return ("application/json", cached!.1)
        case "poster", "clip":
            guard p.count > 1 else { return nil }; let v = try video(p[1]); guard let f = p[0] == "clip" ? v.clip : v.poster, let b = await library.bytes(f, of: v) else { return nil }
            return (p[0] == "clip" ? "video/mp4" : "image/heic", b)
        case "rate": let b: RateChange = try body(r); try library.rate([b.video], b.rating); return ok
        case "picture":
            let b: PictureChange = try body(r), v = try video(b.video.uuidString); guard b.at.isFinite, b.at >= 0, b.at <= v.duration + 1 else { return nil }
            do { if b.random == true { try await library.makeRandomArtwork(v.id) } else { try await library.makeArtwork(v.id, at: b.clip ? v.posterTime : b.at, clipAt: b.clip ? b.at : v.clipStart) } } catch { throw LinkError.refused("The picture couldn't be made. Try again in a moment.") }; return ok
        case "send":   // only a device that could open the library by itself may add to it
            guard d.kind == .phone else { return nil }; if p.count == 2, p[1] == "start" { return try json(try await receiving.start(body(r), from: d.id)) }
            guard p.count >= 2, let u = UUID(uuidString: p[1]) else { return nil }; if p.count == 2 { return try json(receiving.look(u, from: d.id)) }
            switch p[2] { case "end": return try json(try await receiving.end(u, from: d.id)); case "cancel": try receiving.cancel(u, from: d.id); return ok
            default: guard let at = Int(p[2]), at >= 0 else { return nil }; return try json(try await receiving.take(u, at: at, r.body, from: d.id)) }
        case "report":
            let b: PlayReport = try body(r); guard b.seconds.isFinite, b.position.isFinite, b.seconds >= 0, b.position >= 0 else { return nil }
            var x = Play(device: d.name); x.id = b.play; x.date = min(b.started, Date()); x.seconds = min(b.seconds, 86_400); sessions[i].playing = Date(); try library.record(b.video, x, position: b.position); return ok
        case "play":
            let c = p.count > 3 ? StreamChoice(p[2]) : nil; guard let c else { return nil }; sessions[i].playing = Date()
            return try await stream(try video(p[1])).get(p.dropFirst(3).joined(separator: "/"), c.quality, speed: c.speed.map { Int64($0) * 1000 }, limit: c.limit)
        case "speed": guard p.count > 1, let n = Int(p[1]), n > 0, n <= Self.filler.count else { return nil }; return ("application/octet-stream", Self.filler.prefix(n))
        case "captions":
            guard p.count > 2, let n = Int(p[2]) else { return nil }; let c = try await stream(try video(p[1])).subtitles(n)
            if p.count > 3 { guard let k = Int(p[3]), c.indices.contains(k), let m = c[k].image() else { return nil }; return Self.png(m).map { ("image/png", $0) } }
            return try json(c.enumerated().map { k, x in RemoteCaption(start: x.start, end: min(x.end, 1e7), runs: x.runs.map { .init(text: $0.text, bold: $0.bold, italic: $0.italic, underline: $0.underline) }, align: x.align, x: x.at.map { Double($0.x) }, y: x.at.map { Double($0.y) },
                                                              image: x.runs.isEmpty ? k : nil, frame: x.runs.isEmpty ? [x.frame.minX, x.frame.minY, x.frame.width, x.frame.height] : nil) })
        default: return nil
        }
    }
    /// Noise, so nothing on the way can squeeze it and make a slow connection look fast.
    private nonisolated static let filler: Data = { var d = Data(count: 4 << 20); d.withUnsafeMutableBytes { arc4random_buf($0.baseAddress!, $0.count) }; return d }()
    private nonisolated static func png(_ i: CGImage) -> Data? { let d = NSMutableData(); guard let o = CGImageDestinationCreateWithData(d, UTType.png.identifier as CFString, 1, nil) else { return nil }; CGImageDestinationAddImage(o, i, nil); return CGImageDestinationFinalize(o) ? d as Data : nil }
    private func stream(_ v: Video) async throws -> Streamer {
        if let s = streams[v.id], s.file == v.main.id, s.s.video.location == v.location { streams[v.id]!.used = Date(); return s.s }
        guard let m = library.url(v.main, in: v.location) else { throw LinkError.refused("The drive this video is on isn't connected to the Mac.") }
        guard let x = await library.bytes(v.index, of: v) else { throw LinkError.refused("This video can't be read.") }
        let c = v.companion.flatMap { library.url($0, in: v.location) }, a = v.sound.flatMap { library.url($0, in: v.location) }, s = try await Task.detached { try Streamer(v, main: m, companion: c, index: x, sound: a) }.value
        guard library.state == .open, !sessions.isEmpty else { s.stop(); throw LinkError.locked }
        if let o = streams[v.id], o.file == v.main.id { return o.s }; streams[v.id] = (s, Date(), v.main.id); return s
    }

    private func snapshot(_ tag: String) -> RemoteLibrary {
        let l = library; var lists: [RemoteList] = []
        func add(_ id: String, _ n: String, _ s: String, _ k: SmartList, by: (Video, Video) -> Bool = { $0.added > $1.added }) { let v = l.list(k).sorted(by: by).map(\.id); if !v.isEmpty { lists.append(RemoteList(id: id, name: n, symbol: s, videos: v)) } }
        let recent: (Video, Video) -> Bool = { ($0.lastPlayed ?? .distantPast) > ($1.lastPlayed ?? .distantPast) }
        add("continue", "Continue Watching", "play.circle", .continueWatching, by: recent); add("last", "Last Import", "square.and.arrow.down", .lastImport); add("unwatched", "Unwatched", "circle", .unwatched); add("recent", "Recently Played", "clock", .recentlyPlayed, by: recent)
        add("d30", "Added in the Last 30 Days", "calendar", .days(30)); add("d90", "Added in the Last 90 Days", "calendar", .days(90))
        for n in (1...5).reversed() { add("s\(n)", n == 1 ? "1 Star" : "\(n) Stars", "star.fill", .stars(n)) }; add("unrated", "Unrated", "star", .unrated)
        for t in l.tags { add("t-" + t, t, "tag", .tag(t)) }
        add("all", "All Videos", "film.stack", .all) { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        return RemoteLibrary(version: tag, playClips: playClips, videos: l.videos.map { v in
            let t = v.tracks.first { $0.kind == .video }, h = t?.height ?? 0, w = t?.width ?? 0
            let size = w > 3000 || h > 1500 ? "4K" : w > 1800 || h > 1000 ? "1080p" : w > 1200 || h > 700 ? "720p" : "SD", sound = v.tracks.first { $0.kind == .audio }.map { [1: "Mono", 2: "Stereo", 6: "5.1", 8: "7.1"][$0.channels] ?? "\($0.channels) channels" }
            var r = RemoteVideo(id: v.id, title: v.title, duration: v.duration, rating: v.rating, played: v.played, position: v.position, available: l.isAvailable(v), added: v.added, poster: v.poster?.id, clip: v.clip?.id, playsClip: v.art.map { $0 == .clip },
                               summary: [size, (t?.hdr ?? 0) > 0 ? "HDR" : nil, sound].compactMap { $0 }.joined(separator: " · "), hdr: (t?.hdr ?? 0) > 0, height: h, fps: t?.fps ?? 0, tags: v.tags,
                               subtitles: v.tracks.filter { $0.kind == .subtitle && $0.stored }.enumerated().map { RemoteTrack(name: Streamer.name($1, $0), language: $1.language, forced: $1.isForced, isDefault: $1.isDefault) }, chapters: v.chapters.count > 1 ? v.chapters.map { RemoteChapter(start: $0.start, title: $0.title) } : [])
            r.finished = v.isFinished; return r
        }, lists: lists)
    }
}
extension Library {
    /// The host identity, made only when a device is about to be paired.
    func hostIdentityIfNeeded(_ make: Bool) throws -> LinkIdentity? { if let (_, _, c) = openParts, c.hostKey == nil, !make { return nil }; return try hostIdentity() }
}
