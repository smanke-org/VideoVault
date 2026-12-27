import AVFoundation
import CryptoKit
import LocalAuthentication
import SwiftUI

/// This iPhone's two keys. They're in the Secure Enclave and only work after Face ID, and only for faces enrolled
/// when they were made: adding a new one means pairing again.
struct FaceKeys: PhoneKeys {
    let approve: Data, unlock: Data; private let a: Data, u: Data; private nonisolated(unsafe) let context: LAContext?
    private static func rule() throws -> SecAccessControl { guard let c = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, [.privateKeyUsage, .biometryCurrentSet], nil) else { throw LinkError.failed("Face ID isn't available.") }; return c }
    #if targetEnvironment(simulator)
    // The simulator has no Secure Enclave, so there a plain key sits behind its Face ID.
    static func make() throws { Store.set("approve", P256.Signing.PrivateKey().rawRepresentation); Store.set("unlock", P256.KeyAgreement.PrivateKey().rawRepresentation) }
    private static func parts(_ a: Data, _ u: Data, _ c: LAContext?) throws -> (P256.Signing.PrivateKey, P256.KeyAgreement.PrivateKey) { (try .init(rawRepresentation: a), try .init(rawRepresentation: u)) }
    #else
    static func make() throws { let r = try rule(); Store.set("approve", try SecureEnclave.P256.Signing.PrivateKey(accessControl: r).dataRepresentation); Store.set("unlock", try SecureEnclave.P256.KeyAgreement.PrivateKey(accessControl: r).dataRepresentation) }
    private static func parts(_ a: Data, _ u: Data, _ c: LAContext?) throws -> (SecureEnclave.P256.Signing.PrivateKey, SecureEnclave.P256.KeyAgreement.PrivateKey) { (try .init(dataRepresentation: a, authenticationContext: c), try .init(dataRepresentation: u, authenticationContext: c)) }
    #endif
    /// Without a context, only the public halves can be used.
    init(_ c: LAContext? = nil) throws {
        guard let a = Store.data("approve"), let u = Store.data("unlock") else { throw LinkError.failed("Pair this iPhone again.") }
        let p = try Self.parts(a, u, c); self.a = a; self.u = u; context = c; approve = p.0.publicKey.x963Representation; unlock = p.1.publicKey.x963Representation
    }
    static func confirmed(_ why: String) async throws -> FaceKeys {
        let c = LAContext(); c.localizedFallbackTitle = ""; var e: NSError?
        guard c.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &e) else { throw LinkError.failed("Face ID isn't available. Turn it on in Settings.") }
        guard try await c.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: why) else { throw LinkError.failed("Face ID didn't confirm it's you.") }
        do { return try FaceKeys(c) } catch { throw LinkError.failed("Face ID on this iPhone has changed. Pair it with the Mac again.") }
    }
    func sign(_ d: Data) throws -> Data { do { return try Self.parts(a, u, context).0.signature(for: d).derRepresentation } catch { throw LinkError.failed("Face ID on this iPhone has changed. Pair it with the Mac again.") } }
    func secret(with e: Data) throws -> SharedSecret { try Self.parts(a, u, context).1.sharedSecretFromKeyAgreement(with: P256.KeyAgreement.PublicKey(x963Representation: e)) }
}

@MainActor final class PhoneModel: ObservableObject {
    enum Scan: String, Identifiable { case mac, tv; var id: String { rawValue } }
    @Published var isPaired = false
    @Published var waiting: Waiting?
    @Published var note: String?
    @Published var good: String?
    @Published var scan: Scan?
    @Published var busy: String?
    @Published var tv: TVCode?
    private var me: LinkIdentity?, link: HostLink?, poll: Task<Void, Never>?

    func start() {
        if Debug.env("VV_RESET") != nil { Store.reset() }
        do { me = try Store.identity() } catch { note = error.localizedDescription; return }
        if let p = Store.paired, let me { link = p.link(me); isPaired = true }
        if let c = Debug.env("VV_SCAN") { scanned(c) }
    }
    func resume() { poll?.cancel(); poll = Task { while !Task.isCancelled { await check(); try? await Task.sleep(for: .milliseconds(1500)) } } }
    func pause() { poll?.cancel(); poll = nil; waiting = nil; scan = nil; good = nil }
    private func check() async {
        guard let link, busy == nil else { return }
        do { let w: Waiting = try await link.call("/waiting"); if waiting == nil || waiting?.asks != w.asks || waiting?.ephemeral != w.ephemeral { waiting = w }; if note != nil, tv == nil { note = nil } } catch { if !Task.isCancelled { waiting = nil; note = error.localizedDescription } }
        #if DEBUG
        if Debug.env("VV_AUTO") != nil, let a = waiting?.asks.first { answer(a, true) }
        #endif
    }
    func scanned(_ s: String) {
        scan = nil; note = nil; good = nil
        if let c: HostCode = LinkCode.read(s, "host") { pair(c) }
        else if let c: TVCode = LinkCode.read(s, "tv") { if !isPaired { note = "Pair this iPhone with your Mac first." } else if Debug.env("VV_AUTO") != nil { add(c) } else { tv = c } }
        else { note = "That isn't a VideoVault code." }
    }
    private func run(_ what: String, _ f: @escaping () async throws -> Void) { guard busy == nil else { return }; busy = what; note = nil; good = nil; Task { do { try await f() } catch LAError.userCancel { } catch LAError.appCancel { } catch LAError.systemCancel { } catch { note = error.localizedDescription; Debug.log("ERROR \(error)") }; busy = nil } }
    private func pair(_ c: HostCode) {
        run("Compare this number with the one on the Mac, then click Pair there.") { [self] in
            guard let me else { return }; _ = try await FaceKeysCheck.available(); try FaceKeys.make()
            let k = try FaceKeys(); check = PhoneLink.check(c, me: me, keys: k); defer { check = nil }
            let p = try await PhoneLink.pair(c, me: me, name: UIDevice.current.name, keys: k); Store.paired = p; link = p.link(me); isPaired = true; good = "Paired with your Mac."; Debug.log("PAIRED")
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
    func unpair() { poll?.cancel(); Store.reset(); me = try? Store.identity(); link = nil; isPaired = false; waiting = nil; note = nil; good = nil; resume() }
}
enum FaceKeysCheck { static func available() async throws { var e: NSError?; if !LAContext().canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &e) { throw LinkError.failed("Turn on Face ID in Settings first. VideoVault needs it to protect this iPhone's keys.") } } }

@main struct VideoVaultPhone: App {
    @StateObject private var model = PhoneModel()
    @Environment(\.scenePhase) private var phase
    var body: some Scene {
        WindowGroup {
            HomeView().environmentObject(model).overlay { if phase != .active, model.busy == nil { Rectangle().fill(.background).ignoresSafeArea().overlay { Image(systemName: "lock.fill").font(.largeTitle).foregroundStyle(.secondary) } } }
                .onAppear { Cover.install(); model.start(); model.resume() }.onChange(of: phase) { _, p in if p == .background { model.pause() } else if p == .active { model.resume() } }
        }
    }
}

struct HomeView: View {
    @EnvironmentObject var model: PhoneModel
    @State private var unpairing = false
    var body: some View {
        NavigationStack {
            List {
                if let b = model.busy { Section { HStack(spacing: 12) { ProgressView(); Text(b) }; if let n = model.check { Text(n).font(.system(size: 40, weight: .semibold, design: .monospaced)).frame(maxWidth: .infinity) } } }
                if let n = model.note { Section { Label(n, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange) } }
                if let g = model.good { Section { Label(g, systemImage: "checkmark.circle.fill").foregroundStyle(.green) } }
                if !model.isPaired {
                    Section { Button { model.scan = .mac } label: { Label("Scan the Mac's Code", systemImage: "qrcode.viewfinder") }.disabled(model.busy != nil) } header: { Text("Pair with your Mac") } footer: { Text("On the Mac, open VideoVault, then Settings › Devices, and click Pair an iPhone. Both have to be on the same network.") }
                } else {
                    ForEach(model.waiting?.asks ?? []) { a in
                        Section { VStack(alignment: .leading, spacing: 14) {
                            Label(a.name, systemImage: "appletv.fill").font(.title2.bold()); Text(model.waiting?.library == nil ? "wants to open your library." : "wants to open your library, which is locked on the Mac.").foregroundStyle(.secondary)
                            HStack { Button { model.answer(a, false) } label: { Text("Refuse").frame(maxWidth: .infinity) }.buttonStyle(.bordered); Button { model.answer(a, true) } label: { Label("Unlock", systemImage: "faceid").frame(maxWidth: .infinity) }.buttonStyle(.borderedProminent) }.controlSize(.large).disabled(model.busy != nil)
                        }.padding(.vertical, 6) }
                    }
                    if let w = model.waiting, w.asks.isEmpty, model.busy == nil { Section { Label(w.library == nil ? "No Apple TV is asking to be unlocked." : "The library is locked on the Mac. No Apple TV is asking to be unlocked.", systemImage: "appletv").foregroundStyle(.secondary) } footer: { Text("That's all this app does for now: it pairs your Apple TVs and unlocks the library for them. Your videos and settings are in VideoVault on the Mac.") } }
                    Section { Button { model.scan = .tv } label: { Label("Add Apple TV", systemImage: "qrcode.viewfinder") }.disabled(model.busy != nil) } footer: { Text("Open VideoVault on the Apple TV and scan the code it shows. The library on the Mac has to be unlocked.") }
                    Section { Button("Unpair This iPhone…", role: .destructive) { unpairing = true } }
                }
            }
            .navigationTitle("VideoVault")
            .sheet(item: $model.scan) { _ in ScanView { model.scanned($0) } }
            .alert("Add “\(model.tv?.name ?? "")”?", isPresented: Binding(get: { model.tv != nil }, set: { if !$0 { model.tv = nil } })) { Button("Add") { if let t = model.tv { model.add(t) } }; Button("Cancel", role: .cancel) {} } message: { Text("It will be able to ask to open your library.") }
            .confirmationDialog("Unpair this iPhone?", isPresented: $unpairing, titleVisibility: .visible) { Button("Unpair", role: .destructive) { model.unpair() } } message: { Text("Also remove it in VideoVault on the Mac, in Settings › Devices.") }
        }
    }
}

struct ScanView: View {
    let found: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var allowed: Bool?
    var body: some View {
        NavigationStack {
            Group { if allowed == true { Camera(found: found).ignoresSafeArea() } else if allowed == false { ContentUnavailableView("No Camera Access", systemImage: "camera", description: Text("Allow the camera for VideoVault in Settings to scan the code.")) } else { ProgressView() } }
                .navigationTitle("Scan the Code").navigationBarTitleDisplayMode(.inline).toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }.task { allowed = await AVCaptureDevice.requestAccess(for: .video) }
    }
}
struct Camera: UIViewRepresentable {
    let found: (String) -> Void
    final class V: UIView, AVCaptureMetadataOutputObjectsDelegate {
        nonisolated(unsafe) let session = AVCaptureSession(); var found: ((String) -> Void)?
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        func start() {
            guard let d = AVCaptureDevice.default(for: .video), let i = try? AVCaptureDeviceInput(device: d), session.canAddInput(i) else { return }; session.addInput(i)
            let o = AVCaptureMetadataOutput(); guard session.canAddOutput(o) else { return }; session.addOutput(o); o.setMetadataObjectsDelegate(self, queue: .main); o.metadataObjectTypes = [.qr]
            let l = layer as! AVCaptureVideoPreviewLayer; l.session = session; l.videoGravity = .resizeAspectFill; let s = session; DispatchQueue.global().async { s.startRunning() }
        }
        nonisolated func metadataOutput(_ o: AVCaptureMetadataOutput, didOutput m: [AVMetadataObject], from c: AVCaptureConnection) { guard let s = (m.first as? AVMetadataMachineReadableCodeObject)?.stringValue else { return }; MainActor.assumeIsolated { let f = found; found = nil; f?(s) } }
    }
    func makeUIView(context: Context) -> V { let v = V(); v.found = found; v.start(); return v }
    func updateUIView(_ v: V, context: Context) {}
    static func dismantleUIView(_ v: V, coordinator: ()) { let s = v.session; DispatchQueue.global().async { s.stopRunning() } }
}
