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
        poll?.cancel(); poll = Task { while !Task.isCancelled { await check(); try? await Task.sleep(for: .milliseconds(1500)) } }
    }
    /// The app went away. Back within a minute, the library is still open; after that it has to be opened again.
    func pause() {
        #if !os(visionOS)
        nudges.stop()
        #endif
        wanted = nil; poll?.cancel(); poll = nil; waiting = nil; scan = nil; good = nil; left = Date(); playing?.player.pause() }
    private func check() async {
        guard let link, busy == nil else { return }
        do {
            let w: Waiting = try await link.call("/waiting"); if waiting == nil || waiting?.asks != w.asks || waiting?.changes != w.changes || waiting?.ephemeral != w.ephemeral { waiting = w }
            if note != nil, tv == nil, !isOpen, asked == false { note = nil }
            if let id = wanted, busy == nil, let a = others.first(where: { $0.id == id || Debug.env("VV_NUDGE") != nil }) { wanted = nil; answer(a, true); return }
            // Opening the app is asking to see the library, unless an Apple TV or a Mac is waiting for an answer.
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
            guard let link else { return }; try await PhoneLink.answer(c, allow: yes, link, keys: FaceKeys.confirmed(yes ? "\(c.add ? "Add" : "Remove") \(c.name)" : "Refuse \(c.byName)"))
            waiting?.changes = nil; good = yes ? "\(c.name) is \(c.add ? "paired" : "removed")." : "\(c.byName) was refused."; Debug.log(yes ? "CONFIRMED" : "REFUSED")
        }
    }

    // MARK: Opening the library

    func open() { asked = true; run("Opening…") { [self] in guard let link else { return }; let t = try await PhoneLink.open(link) { try await FaceKeys.confirmed("Open your library") }; enter(t); isOpen = true } }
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
    func add(_ c: TVCode) { tv = nil; run("Adding…") { [self] in guard let link else { return }; try await PhoneLink.add(c, link, keys: FaceKeys.confirmed("Add \(c.name)")); let told = await TVLink.tell(c, link); good = told ? c.isTV ? "\(c.name) is paired. It asks to be let in next." : "\(c.name) is paired." : "The Mac has added \(c.name). If it still shows its code after a minute, scan it again, with both on the same network."; Debug.log("ADDED told \(told)") } }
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
