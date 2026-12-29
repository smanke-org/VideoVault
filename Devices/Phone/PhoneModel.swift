import AVFoundation
import LocalAuthentication
import Network
import SwiftUI

@MainActor final class PhoneModel: LibraryModel {
    enum Scan: String, Identifiable { case mac, tv; var id: String { rawValue } }
    @Published var isPaired = false
    @Published var isOpen = false
    @Published var waiting: Waiting?
    @Published var good: String?
    @Published var scan: Scan?
    @Published var busy: String?
    @Published var tv: TVCode?
    private var poll: Task<Void, Never>?, left: Date?, asked = false, wanted: UUID?
    #if !os(visionOS)
    private let nudges = NudgeListener()
    #endif

    func start() {
        if Debug.env("VV_RESET") != nil { Store.reset() }
        do { me = try Store.identity() } catch { note = error.localizedDescription; return }
        if var p = Store.paired, let me { if let x = Debug.env("VV_PORT").flatMap(UInt16.init) { p.port = x; p.hosts = ["127.0.0.1"] }; link = p.link(me); isPaired = true }
        if let c = Debug.env("VV_SCAN"), !c.isEmpty { scanned(c) }
        if let t = Debug.env("VV_TYPED"), !t.isEmpty { typed(t) }
        if let n = Debug.env("VV_NUDGE") { if n == "first" { wanted = UUID() } }
    }
    func resume() {
        if let l = left { left = nil; asked = false; if isOpen { if -l.timeIntervalSinceNow > 60 { closed(nil) } else { reconnect() } } }
        #if !os(visionOS)
        // An Apple TV sent its request here: show it and ask for Face ID right away.
        nudges.start { [weak self] id in Debug.log("NUDGED"); self?.wanted = id; Task { try? await Task.sleep(for: .seconds(10)); if self?.wanted == id { self?.wanted = nil } } }
        #endif
        #if !os(visionOS)
        lookAround(isPaired)
        #endif
        poll?.cancel(); poll = Task { while !Task.isCancelled { await check(); try? await Task.sleep(for: .milliseconds(1500)) } }
    }
    /// The app went away. Back within a minute, the library is still open; after that it has to be opened again.
    func pause() {
        #if !os(visionOS)
        nudges.stop(); lookAround(false)
        #endif
        wanted = nil; poll?.cancel(); poll = nil; waiting = nil; scan = nil; good = nil; left = Date(); playing?.player.pause() }
    private func check() async {
        guard let link, busy == nil else { return }
        do {
            let w: Waiting = try await link.call("/waiting"); if waiting == nil || waiting?.asks != w.asks || waiting?.changes != w.changes || waiting?.ephemeral != w.ephemeral { waiting = w }
            if note != nil, tv == nil, !isOpen, asked == false { note = nil }
            if let id = wanted, busy == nil, let a = others.first(where: { $0.id == id || Debug.env("VV_NUDGE") != nil }) { wanted = nil; answer(a, true); return }
            #if !os(visionOS)
            lookAround(true)
            if Debug.env("VV_AUTO") != nil, isOpen || Debug.env("VV_NEAR") != nil { if let d = meeting { add(d, true) } else if let e = found.first { meet(e) } }
            #endif
            // Opening the app is asking to see the library, unless an Apple TV or a Mac is waiting for an answer.
            #if !os(visionOS)
            if !found.isEmpty || meeting != nil { return }
            #endif
            if !isOpen, !asked, others.isEmpty, changes.isEmpty, wanted == nil, busy == nil, Debug.env("VV_AUTO") == nil { open() }
        } catch { if !Task.isCancelled, !isOpen { waiting = nil; note = error.localizedDescription } }
        #if DEBUG
        if Debug.env("VV_AUTO") != nil, let a = others.first { answer(a, true) } else if Debug.env("VV_AUTO") != nil, let c = changes.first { answer(c, true) }
        #endif
    }
    /// Apple TVs and Macs that wait for an answer.
    var others: [Waiting.Ask] { waiting?.asks.filter { $0.device != me?.id } ?? [] }

    /// Devices another one wants to add or remove, which need a yes here.
    var changes: [DeviceChange] { waiting?.changes ?? [] }
    func answer(_ c: DeviceChange, _ yes: Bool) {
        asked = true
        run(yes ? "Confirming…" : "Refusing…") { [self] in
            guard let link else { return }; try await PhoneLink.answer(c, allow: yes, link, keys: yes && c.add ? Adding.confirmed("Add \(c.name)") : FaceKeys.confirmed(yes ? "Remove \(c.name)" : "Refuse \(c.byName)"))
            waiting?.changes = nil; good = yes ? "\(c.name) is \(c.add ? "paired" : "removed")." : "\(c.byName) was refused."; Debug.log(yes ? "CONFIRMED" : "REFUSED")
        }
    }

    // MARK: Opening the library

    func open() { asked = true; run("Opening…") { [self] in guard let link else { return }; var used: FaceKeys?; let t = try await PhoneLink.open(link) { let k = try await FaceKeys.confirmed("Open your library"); used = k; return k }; enter(t); isOpen = true; if let me, let used { await Adding.register(link, me, used) } } }
    func lock() { asked = true; closed(nil) }
    override func closed(_ why: String?) { super.closed(why); isOpen = false }

    /// The Mac's code typed in, for a device that can't scan it.
    func typed(_ s: String) {
        note = nil; good = nil; guard let me, let c = TypedCode.read(s) else { note = "That isn't a complete code."; return }
        run("Looking for your Mac…") { [self] in try await FaceKeysCheck.available(); let h = try await PhoneLink.find(c, me: me, at: Debug.env("VV_PORT").flatMap(NWEndpoint.Port.init).map { .hostPort(host: "127.0.0.1", port: $0) }); busy = Self.compare; try await pairing(h) }
    }
    func scanned(_ s: String) {
        scan = nil; note = nil; good = nil
        if let c: HostCode = LinkCode.read(s, "host") { pair(c) }
        else if let c: TVCode = TVCode.read(s) { if !isPaired { note = "Pair this \(Biometry.device) with your Mac first." } else if Debug.env("VV_AUTO") != nil { add(c) } else { tv = c } }
        else { note = "That isn't a VideoVault code." }
    }
    private func run(_ what: String, _ f: @escaping () async throws -> Void) { guard busy == nil else { return }; busy = what; note = nil; good = nil; Task { do { try await f() } catch LAError.userCancel { } catch LAError.appCancel { } catch LAError.systemCancel { } catch { note = error.localizedDescription; Debug.log("ERROR \(error)") }; busy = nil } }
    private static let compare = "Compare this number with the one shown next to the code, then confirm it there."
    private func pair(_ c: HostCode) { run(Self.compare) { [self] in try await FaceKeysCheck.available(); try await pairing(c) } }
    private func pairing(_ c: HostCode) async throws {
        guard let me else { return }; try FaceKeys.make()
        let k = try FaceKeys(); check = PhoneLink.check(c, me: me, keys: k); defer { check = nil }
        let p = try await PhoneLink.pair(c, me: me, name: UIDevice.current.name, keys: k); Store.paired = p; link = p.link(me); isPaired = true; good = nil; Debug.log("PAIRED")
    }
    @Published var check: String?
    #if os(visionOS)
    /// The number a paired iPhone or iPad should show too, while it's adding this device.
    @Published var number: String?
    /// The person said it matches; then only the other one's yes is missing.
    @Published var matches = false
    private var told: Paired?, near: NearDoor?
    func beFound() async {
        while me == nil { if Task.isCancelled { return }; try? await Task.sleep(for: .milliseconds(100)) }
        guard let me, !isPaired, busy == nil else { return }
        do {
            try await FaceKeysCheck.available(); if Task.isCancelled { return }; if !made { try FaceKeys.make(); made = true }
            let d = try NearDoor(name: UIDevice.current.name, me: me, keys: FaceKeys()); near = d; defer { d.stop(); near = nil; number = nil; matches = false; told = nil }
            guard let p = await d.start() else { if !Task.isCancelled { note = "This device can't be found. Turn on Local Network in Settings › Apps › VideoVault, or type a code." }; return }; Debug.log("NEAR \(p)")
            await withTaskCancellationHandler {
                for await e in d.events { if Task.isCancelled || isPaired { return }
                    switch e {
                    case .number(let n): number = n; matches = Debug.env("VV_AUTO") != nil; told = nil; note = nil; Debug.log("NUMBER \(n)")
                    case .gone: number = nil; matches = false; told = nil
                    case .told(let m): told = m; finish()
                    }
                }
            } onCancel: { d.stop() }
        } catch { if !Task.isCancelled { note = error.localizedDescription } }
    }
    func answerNumber(_ yes: Bool) { if yes { matches = true; finish() } else { number = nil; matches = false; told = nil; near?.refuse() } }
    private func finish() { guard matches, let p = told, let me, !isPaired else { return }; Store.paired = p; link = p.link(me); note = nil; isPaired = true; near?.stop(); Debug.log("PAIRED near") }
    #else
    /// A new Apple Vision Pro nearby that shows its pairing screen, and the one being added.
    @Published var found: [NWEndpoint] = []
    @Published var meeting: NearDevice?
    private var look: NWBrowser?, passed: Set<NWEndpoint> = []
    private func lookAround(_ on: Bool) {
        if !on { look?.cancel(); look = nil; found = []; meeting?.leave(); meeting = nil; return }; guard look == nil else { return }
        let b = NWBrowser(for: .bonjour(type: NearDoor.type, domain: nil), using: .tcp); look = b
        b.browseResultsChangedHandler = { [weak self] r, _ in let e = r.map(\.endpoint); MainActor.assumeIsolated { guard let self else { return }; self.found = e.filter { !self.passed.contains($0) }; if !e.isEmpty { Debug.log("FOUND \(e.count)") } } }
        b.stateUpdateHandler = { [weak self] s in if case .failed = s { MainActor.assumeIsolated { self?.look = nil; self?.found = [] } } }; b.start(queue: .main)
    }
    func meet(_ e: NWEndpoint) { asked = true; run("Connecting…") { [self] in meeting = try await NearDevice.meet(e); Debug.log("NUMBER \(meeting?.number ?? "")") } }
    func pass(_ e: NWEndpoint) { passed.insert(e); found.removeAll { $0 == e } }
    func add(_ d: NearDevice, _ yes: Bool) {
        guard yes else { d.leave(); meeting = nil; return }
        run("Adding…") { [self] in
            guard let link else { return }; try await PhoneLink.add(d.code, link, keys: Adding.confirmed("Add \(d.code.name)")); let told = await d.tell(link); meeting = nil
            if told { good = "\(d.code.name) is paired."; Debug.log("ADDED near") } else { note = "The Mac has added \(d.code.name), but it stopped listening. Keep VideoVault open on it and add it again." }
        }
    }
    #endif
    /// This new device's own code, for a paired iPhone or iPad to scan.
    @Published var code: TVCode?
    private var made = false
    func offer() async {
        while me == nil { if Task.isCancelled { return }; try? await Task.sleep(for: .milliseconds(100)) }
        guard let me, !isPaired, busy == nil else { return }
        do {
            try await FaceKeysCheck.available(); if Task.isCancelled { return }; if !made { try FaceKeys.make(); made = true }; let k = try FaceKeys()
            let at = Debug.env("VV_PORT").flatMap(NWEndpoint.Port.init).map { NWEndpoint.hostPort(host: "127.0.0.1", port: $0) }
            let p = await TVLink.join(name: UIDevice.current.name, me: me, keys: k, at: at, local: Debug.env("VV_TOLD") != nil) { [weak self] c in if !Task.isCancelled { self?.code = c; Debug.log("CODE " + c.text) } }
            code = nil; guard let p, !Task.isCancelled, !isPaired else { return }
            Store.paired = p; link = p.link(me); note = nil; isPaired = true; Debug.log("PAIRED scanned")
        } catch { code = nil; if !Task.isCancelled { note = error.localizedDescription } }
    }
    func add(_ c: TVCode) { tv = nil; run("Adding…") { [self] in guard let link else { return }; try await PhoneLink.add(c, link, keys: Adding.confirmed("Add \(c.name)")); let told = await TVLink.tell(c, link); good = told ? c.isTV ? "\(c.name) is paired. It asks to be let in next." : "\(c.name) is paired." : "The Mac has added \(c.name). If it still shows its code after a minute, scan it again, with both on the same network."; Debug.log("ADDED told \(told)") } }
    func answer(_ a: Waiting.Ask, _ yes: Bool) {
        asked = true   // it was opened for the TV, so it doesn't go on to ask for itself
        run(yes ? "Unlocking…" : "Refusing…") { [self] in
            guard let link else { return }; let w: Waiting = try await link.call("/waiting")   // the newest key material
            try await PhoneLink.answer(a, allow: yes, w, link, keys: FaceKeys.confirmed(yes ? "Unlock \(a.name)" : "Refuse \(a.name)")); waiting = nil; good = yes ? "\(a.name) is unlocked." : "\(a.name) was refused."; Debug.log(yes ? "APPROVED" : "REFUSED")
        }
    }
    func unpair() { poll?.cancel(); made = false; leave(); isOpen = false; Store.reset(); me = try? Store.identity(); link = nil; isPaired = false; waiting = nil; note = nil; good = nil; resume() }
}
enum FaceKeysCheck { static func available() async throws { var e: NSError?; if !LAContext().canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &e) { throw LinkError.failed("Turn on \(Biometry.name) in Settings first. VideoVault needs it to protect this \(Biometry.device)'s keys.") } } }
