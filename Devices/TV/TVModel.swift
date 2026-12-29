import CoreImage.CIFilterBuiltins
import Network
import SwiftUI

@MainActor final class TVModel: LibraryModel {
    enum Screen: Equatable { case pairing, locked, open }
    @Published var screen = Screen.locked
    @Published var code: TVCode?
    @Published var isAsking = false
    /// Only when one is set on the Mac and would work now.
    @Published var takesPIN = false
    private var ticket: UUID?
    private var work: Task<Void, Never>?

    func start() {
        Store.bringOver(); do { me = try Store.identity() } catch { note = error.localizedDescription; return }
        if let p = Store.paired, let me { link = p.link(me); screen = .locked; Debug.log("KNOWN \(p.port)"); ask() } else if let c = Debug.env("VV_TYPED"), !c.isEmpty { typed(c) } else { pair() }
    }

    // MARK: Pairing

    func pair() {
        guard let me else { return }; work?.cancel(); screen = .pairing; note = nil
        var s = Data(count: 16); _ = s.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 16, $0.baseAddress!) }
        work = Task {
            let door = try? TVDoor(), port = await door?.start(); defer { door?.stop() }; if Task.isCancelled { return }
            let c = TVCode(name: UIDevice.current.name, id: me.id, secret: s, hosts: port == nil ? nil : Debug.env("VV_TOLD") != nil ? ["127.0.0.1"] : LinkAddress.all(), port: port ?? nil); door?.expect(c); code = c; Debug.log("CODE " + LinkCode.text(c, "tv"))
            var p: Paired?
            // Test runs name the address, so this Mac's firewall has nothing to ask about.
            if let h = Debug.env("VV_HOST"), !h.isEmpty { while p == nil, !Task.isCancelled { p = await TVLink.claim(.hostPort(host: "127.0.0.1", port: .init(h)!), c, me: me); try? await Task.sleep(for: .seconds(1)) } } else {
                // The iPhone says which Mac it is, or this TV finds it, whichever comes first.
                p = await withTaskGroup(of: Paired?.self) { g in
                    if let door { g.addTask { let p = await door.told(); if p == nil { while !Task.isCancelled { try? await Task.sleep(for: .seconds(1)) } }; return p } }
                    if Debug.env("VV_TOLD") == nil { g.addTask { await TVLink.find(c, me: me) } }
                    for await p in g { g.cancelAll(); return p }; return nil
                }
            }
            guard let p, !Task.isCancelled else { return }
            Store.paired = p; code = nil; link = p.link(me); screen = .locked; Debug.log("PAIRED"); ask()
        }
    }
    /// Pairs with a code that another device or the Mac shows, for when no iPhone is around to scan this TV's.
    func typed(_ s: String) {
        guard let me else { return }; guard let c = TypedCode.read(s) else { note = "That isn't a complete code."; return }
        work?.cancel(); note = nil; code = nil; joining = "Looking for your library…"
        work = Task {
            defer { joining = nil; check = nil }
            do {
                let h = try await PhoneLink.find(c, me: me, at: Debug.env("VV_HOST").flatMap(NWEndpoint.Port.init).map { .hostPort(host: "127.0.0.1", port: $0) })
                check = PhoneLink.check(h, me: me, keys: TVKeys()); joining = "Compare this number with the one shown next to the code, then confirm it there."
                let p = try await PhoneLink.pair(h, me: me, name: UIDevice.current.name, keys: TVKeys(), tv: true); if Task.isCancelled { return }
                Store.paired = p; link = p.link(me); screen = .locked; Debug.log("PAIRED typed"); ask()
            } catch { if !Task.isCancelled { let n = error.localizedDescription; pair(); note = n } }
        }
    }
    @Published var joining: String?
    @Published var check: String?
    func unpair() { leave(); Store.reset(); me = try? Store.identity(); link = nil; pair() }

    // MARK: Unlocking

    func ask() {
        guard let link else { return }; work?.cancel(); isAsking = true; note = nil; ticket = nil
        work = Task {
            defer { if !Task.isCancelled { isAsking = false } }
            while !Task.isCancelled {
                do {
                    let t: UnlockTicket = try await link.call("/unlock/ask"); Debug.log("ASKED"); note = nil; ticket = t.id; takesPIN = t.pin == true; let began = Date()
                    while -began.timeIntervalSinceNow < 170 {
                        try await Task.sleep(for: .seconds(1)); let r: UnlockResult = try await link.call("/unlock/result/\(t.id)")
                        if r.denied { note = "The iPhone said no."; return }; if let k = r.token { return enter(k) }
                    }
                } catch { if Task.isCancelled { return }; note = error.localizedDescription; try? await Task.sleep(for: .seconds(3)) }
            }
        }
    }
    /// Shows this request on the iPhone that was picked.
    func nudge(_ e: NWEndpoint) {
        if !isAsking { ask() }
        Task { var n = 0; while ticket == nil, n < 50 { n += 1; try? await Task.sleep(for: .milliseconds(100)) }
            guard let t = ticket else { return }; if !(await Nudge.send(t, to: e)), screen == .locked { note = "Your iPhone didn't answer. Open VideoVault on it instead." } }
    }
    func enter(pin: String) async -> String? {
        guard let link else { return nil }
        do { let r: UnlockResult = try await link.call("/unlock/pin", PINEntry(pin: pin)); if let t = r.token { work?.cancel(); enter(t) }; return nil } catch { return error.localizedDescription }
    }
    override func enter(_ t: String) { super.enter(t); isAsking = false; screen = .open }
    override func leave() { work?.cancel(); isAsking = false; super.leave() }
    override func closed(_ why: String?) { super.closed(why); if link != nil { screen = .locked } }
    func lock() { closed(nil) }
    func resume() { if screen == .locked, link != nil, !isAsking { ask() } }
}
func codeImage(_ s: String) -> UIImage? { let f = CIFilter.qrCodeGenerator(); f.message = Data(s.utf8); f.correctionLevel = "M"; return f.outputImage.flatMap { CIContext().createCGImage($0, from: $0.extent) }.map { UIImage(cgImage: $0) } }
