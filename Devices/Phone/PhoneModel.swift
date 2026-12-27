import AVFoundation
import LocalAuthentication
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
    private var poll: Task<Void, Never>?, left: Date?, asked = false

    func start() {
        if Debug.env("VV_RESET") != nil { Store.reset() }
        do { me = try Store.identity() } catch { note = error.localizedDescription; return }
        if var p = Store.paired, let me { if let x = Debug.env("VV_PORT").flatMap(UInt16.init) { p.port = x; p.hosts = ["127.0.0.1"] }; link = p.link(me); isPaired = true }
        if let c = Debug.env("VV_SCAN") { scanned(c) }
    }
    func resume() {
        if let l = left { left = nil; asked = false; if isOpen { if -l.timeIntervalSinceNow > 60 { closed(nil) } else { reconnect() } } }
        poll?.cancel(); poll = Task { while !Task.isCancelled { await check(); try? await Task.sleep(for: .milliseconds(1500)) } }
    }
    /// The app went away. Back within a minute, the library is still open; after that it has to be opened again.
    func pause() { poll?.cancel(); poll = nil; waiting = nil; scan = nil; good = nil; left = Date(); playing?.player.pause() }
    private func check() async {
        guard let link, busy == nil else { return }
        do {
            let w: Waiting = try await link.call("/waiting"); if waiting == nil || waiting?.asks != w.asks || waiting?.ephemeral != w.ephemeral { waiting = w }
            if note != nil, tv == nil, !isOpen, asked == false { note = nil }
            // Opening the app is asking to see the library, unless an Apple TV is waiting for an answer.
            if !isOpen, !asked, others.isEmpty, busy == nil, Debug.env("VV_AUTO") == nil { open() }
        } catch { if !Task.isCancelled, !isOpen { waiting = nil; note = error.localizedDescription } }
        #if DEBUG
        if Debug.env("VV_AUTO") != nil, let a = others.first { answer(a, true) }
        #endif
    }
    /// Apple TVs that wait for an answer.
    var others: [Waiting.Ask] { waiting?.asks.filter { $0.device != me?.id } ?? [] }

    // MARK: Opening the library

    func open() { asked = true; run("Opening…") { [self] in guard let link else { return }; let t = try await PhoneLink.open(link) { try await FaceKeys.confirmed("Open your library") }; enter(t); isOpen = true } }
    func lock() { asked = true; closed(nil) }
    override func closed(_ why: String?) { super.closed(why); isOpen = false }

    func scanned(_ s: String) {
        scan = nil; note = nil; good = nil
        if let c: HostCode = LinkCode.read(s, "host") { pair(c) }
        else if let c: TVCode = LinkCode.read(s, "tv") { if !isPaired { note = "Pair this \(Biometry.device) with your Mac first." } else if Debug.env("VV_AUTO") != nil { add(c) } else { tv = c } }
        else { note = "That isn't a VideoVault code." }
    }
    private func run(_ what: String, _ f: @escaping () async throws -> Void) { guard busy == nil else { return }; busy = what; note = nil; good = nil; Task { do { try await f() } catch LAError.userCancel { } catch LAError.appCancel { } catch LAError.systemCancel { } catch { note = error.localizedDescription; Debug.log("ERROR \(error)") }; busy = nil } }
    private func pair(_ c: HostCode) {
        run("Compare this number with the one on the Mac, then click Pair there.") { [self] in
            guard let me else { return }; _ = try await FaceKeysCheck.available(); try FaceKeys.make()
            let k = try FaceKeys(); check = PhoneLink.check(c, me: me, keys: k); defer { check = nil }
            let p = try await PhoneLink.pair(c, me: me, name: UIDevice.current.name, keys: k); Store.paired = p; link = p.link(me); isPaired = true; good = nil; Debug.log("PAIRED")
        }
    }
    @Published var check: String?
    func add(_ c: TVCode) { tv = nil; run("Adding…") { [self] in guard let link else { return }; try await PhoneLink.add(c, link, keys: FaceKeys.confirmed("Add \(c.name)")); good = "\(c.name) is paired. It connects in a few seconds."; Debug.log("ADDED") } }
    func answer(_ a: Waiting.Ask, _ yes: Bool) {
        run(yes ? "Unlocking…" : "Refusing…") { [self] in
            guard let link else { return }; let w: Waiting = try await link.call("/waiting")   // the newest key material
            try await PhoneLink.answer(a, allow: yes, w, link, keys: FaceKeys.confirmed(yes ? "Unlock \(a.name)" : "Refuse \(a.name)")); waiting = nil; good = yes ? "\(a.name) is unlocked." : "\(a.name) was refused."; Debug.log(yes ? "APPROVED" : "REFUSED")
        }
    }
    func unpair() { poll?.cancel(); leave(); isOpen = false; Store.reset(); me = try? Store.identity(); link = nil; isPaired = false; waiting = nil; note = nil; good = nil; resume() }
}
enum FaceKeysCheck { static func available() async throws { var e: NSError?; if !LAContext().canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &e) { throw LinkError.failed("Turn on \(Biometry.name) in Settings first. VideoVault needs it to protect this \(Biometry.device)'s keys.") } } }
