import CoreImage.CIFilterBuiltins
import SwiftUI
#if os(macOS)
import Link
#endif

/// Looks after the devices paired with the library, from a device that has it open. Every change needs a yes with
/// biometrics: on this device if it has them, otherwise on a paired iPhone or iPad.
@MainActor final class DeviceDesk: ObservableObject {
    enum Phase: Equatable { case none, code(Invite), asking(InviteState), elsewhere(DeviceChange) }
    @Published private(set) var devices: [DeviceInfo] = []
    @Published private(set) var phase = Phase.none
    @Published private(set) var busy = false
    @Published var note: String?
    @Published var good: String?
    private let model: LibraryModel, sign: (String, Bool) async throws -> PhoneKeys?
    private var work: Task<Void, Never>?
    /// `sign` asks for a fingerprint or a look and gives back the keys, or nil where there's nothing to ask with.
    init(_ m: LibraryModel, sign: @escaping (String, Bool) async throws -> PhoneKeys?) { model = m; self.sign = sign }

    func isThis(_ d: DeviceInfo) -> Bool { d.id == model.me?.id }
    func load() async { guard let l = model.link else { return }; do { devices = try await l.call(model.path("devices")) } catch { note = error.localizedDescription } }
    private func run(_ f: @escaping (HostLink) async throws -> Void) {
        guard let l = model.link else { return }; work?.cancel(); note = nil; good = nil; busy = true
        work = Task {
            do { try await f(l) } catch { if !Task.isCancelled { if !Self.isCancel(error) { note = error.localizedDescription; Debug.log("DEVICES \(error)") }; if case .elsewhere = phase { phase = .none } } }
            if !Task.isCancelled { busy = false }
        }
    }
    private static func isCancel(_ e: Error) -> Bool { let n = e as NSError; return n.domain == "com.apple.LocalAuthentication" && [-2, -4, -9].contains(n.code) }

    /// Shows a code for a new device and waits until one has used it.
    func invite() {
        run { [self] l in
            let i: Invite = try await l.call(model.path("invite/start")); phase = .code(i); busy = false; Debug.log("INVITE \(i.typed) \(i.code)")
            while !Task.isCancelled {
                try await Task.sleep(for: .milliseconds(800)); model.used(); let s: InviteState = try await l.call(model.path("invite/state")); if Task.isCancelled { return }
                if s.device != nil { if phase != .asking(s) { phase = .asking(s); Debug.log("INVITED \(s.check ?? "")") } } else if !s.isOn { phase = .none; throw LinkError.failed("The code has run out. Show a new one.") }
            }
        }
    }
    func add(_ s: InviteState) { guard let d = s.device else { return }; change(d, add: true, s.name ?? "") }
    /// A name is only a label, so it takes no confirmation beyond the open library.
    func rename(_ d: DeviceInfo, _ n: String) { let n = n.trimmingCharacters(in: .whitespacesAndNewlines); guard !n.isEmpty, n != d.name else { return }; run { [self] l in try await l.send(model.path("rename"), DeviceName(device: d.id, name: n)); Debug.log("RENAMED"); await load() } }
    func remove(_ d: DeviceInfo) { change(d.id, add: false, d.name) }
    private func change(_ id: Data, add: Bool, _ name: String) {
        run { [self] l in
            let keys = try await sign(add ? "Add \(name)" : "Remove \(name)", add)
            let c: DeviceChange = try await l.call(model.path("change/ask"), ChangeRequest(device: id, add: add, elsewhere: keys == nil))
            if let keys { try await PhoneLink.answer(c, allow: true, l, keys: keys) } else {
                phase = .elsewhere(c); Debug.log("CHANGE waits")
                while true { try await Task.sleep(for: .seconds(1)); model.used(); let r: ChangeResult = try await l.call(model.path("change/\(c.id)")); if r.allowed == true { break }; if r.allowed == false { phase = .none; throw LinkError.failed("The iPhone said no.") } }
            }
            if Task.isCancelled { return }; phase = .none; good = add ? "\(name) is paired." : "\(name) is removed. It has to be paired again to connect."; Debug.log(add ? "ADDED \(name)" : "REMOVED \(name)"); await load()
        }
    }
    /// Test runs show a code and say yes by themselves, or remove the device named in VV_REMOVE.
    func test() async {
        #if DEBUG
        guard Debug.env("VV_PLAY") == "invite" else { return }; if devices.isEmpty { await load() }
        if let n = Debug.env("VV_REMOVE") { Debug.log("DEVICES \(devices.map(\.name))"); if let d = devices.first { rename(d, "Renamed"); try? await Task.sleep(for: .seconds(2)); Debug.log("DEVICES \(devices.map { "\($0.name) \($0.symbol)" })") }; if let d = devices.first(where: { $0.name.contains(n) && !isThis($0) }) { remove(d) }; return }
        invite(); while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(300)); if case .asking(let s) = phase { try? await Task.sleep(for: .seconds(3)); add(s); return } }
        #endif
    }
    /// Takes the code off the screen, or drops what's waiting for an answer.
    func stop() {
        guard phase != .none else { return }; work?.cancel(); busy = false; phase = .none
        if let l = model.link { let a = model.path("invite/stop"), b = model.path("change/stop"); Task { let _: [String: String]? = try? await l.call(a); let _: [String: String]? = try? await l.call(b) } }
    }
}

func codePicture(_ s: String) -> CGImage? { let f = CIFilter.qrCodeGenerator(); f.message = Data(s.utf8); f.correctionLevel = "M"; return f.outputImage.flatMap { CIContext().createCGImage($0, from: $0.extent) } }

/// The paired devices, with a way to add and remove them.
struct DevicesView: View {
    @StateObject var desk: DeviceDesk
    /// What confirms a change here, such as Face ID.
    let confirms: String?
    @State private var removing: DeviceInfo?
    @State private var renaming: DeviceInfo?
    @State private var chosen: DeviceInfo?
    var body: some View {
        #if os(tvOS)
        HStack(alignment: .top, spacing: 80) {
            VStack(alignment: .leading, spacing: 26) {
                Text("Devices").font(.title2.bold()); Text("These devices are paired with your library. Choose one to rename or remove it.").foregroundStyle(.secondary)
                Button { desk.invite() } label: { Label("Add a Device", systemImage: "plus") }.disabled(desk.busy); Text(rule).font(.callout).foregroundStyle(.secondary); news
            }.frame(width: 620, alignment: .leading).focusSection()
            ScrollView { VStack(spacing: 18) { ForEach(desk.devices) { d in Button { chosen = d } label: { row(d).padding(.vertical, 8) }.disabled(desk.busy) } }.padding(30) }.focusSection()
        }
        .padding(60).modifier(Asking(desk: desk, removing: $removing, renaming: $renaming))
        .confirmationDialog(chosen?.name ?? "", isPresented: Binding(get: { chosen != nil }, set: { if !$0 { chosen = nil } }), titleVisibility: .visible, presenting: chosen) { d in Button("Rename…") { renaming = d }; if !desk.isThis(d) { Button("Remove…", role: .destructive) { removing = d } } }
        .fullScreenCover(isPresented: Binding(get: { desk.phase != .none }, set: { if !$0 { desk.stop() } })) { AddView(desk: desk).padding(80).frame(maxWidth: .infinity, maxHeight: .infinity).background(.background) }
        #else
        Form {
            Section { ForEach(desk.devices) { d in HStack { row(d); Menu { Button("Rename…", systemImage: "pencil") { renaming = d }; if !desk.isThis(d) { Button("Remove…", systemImage: "trash", role: .destructive) { removing = d } } } label: { Image(systemName: "ellipsis.circle") }.menuIndicator(.hidden).fixedSize().disabled(desk.busy).accessibilityLabel("More for \(d.name)") } } } header: { Text("Paired with Your Library") } footer: { Text("A removed device is cut off right away and has to be paired again to connect.") }
            Section { Button("Add a Device…", systemImage: "plus") { desk.invite() }.disabled(desk.busy); news } footer: { Text("Shows a code for the new device. " + rule) }
        }
        .formStyle(.grouped).modifier(Asking(desk: desk, removing: $removing, renaming: $renaming))
        .sheet(isPresented: Binding(get: { desk.phase != .none }, set: { if !$0 { desk.stop() } })) {
            #if os(macOS)
            AddView(desk: desk).padding(28).frame(width: 440)
            #else
            NavigationStack { ScrollView { AddView(desk: desk).padding(24) }.toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { desk.stop() } } } }
            #endif
        }
        #endif
    }
    private var rule: String { confirms.map { "You confirm each change with \($0)." } ?? "You confirm each change on a paired iPhone or iPad." }
    @ViewBuilder private var news: some View {
        if let n = desk.note { Label(n, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
        if let g = desk.good { Label(g, systemImage: "checkmark.circle.fill").foregroundStyle(.green) }
    }
    private func row(_ d: DeviceInfo) -> some View {
        HStack(spacing: 14) {
            Image(systemName: d.symbol).foregroundStyle(.secondary).frame(minWidth: 28)
            VStack(alignment: .leading, spacing: 2) { Text(d.name); Text(desk.isThis(d) ? "This device" : d.connected ? "Connected" : "Paired \(d.added.formatted(date: .abbreviated, time: .omitted))").font(.caption).foregroundStyle(.secondary) }; Spacer(minLength: 0)
        }
    }
}
private struct Asking: ViewModifier {
    @ObservedObject var desk: DeviceDesk
    @Binding var removing: DeviceInfo?
    @Binding var renaming: DeviceInfo?
    @State private var name = ""
    func body(content: Content) -> some View {
        content.task { await desk.load() }.onDisappear { desk.stop() }.onChange(of: renaming) { name = renaming?.name ?? name }
            .alert("Rename Device", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }), presenting: renaming) { d in TextField("Name", text: $name); Button("Rename") { desk.rename(d, name) }; Button("Cancel", role: .cancel) {} }
            .alert("Remove “\(removing?.name ?? "")”?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { d in Button("Remove", role: .destructive) { desk.remove(d) }; Button("Cancel", role: .cancel) {} } message: { _ in Text("It's cut off right away and has to be paired again to connect.") }
    }
}
/// The code, then who used it, then who has to say yes.
private struct AddView: View {
    @ObservedObject var desk: DeviceDesk
    #if os(tvOS)
    private let side = 400.0, wide = 1200.0
    #else
    private let side = 230.0, wide = 520.0
    #endif
    var body: some View {
        VStack(spacing: 20) {
            switch desk.phase {
            case .code(let i):
                Text("Add a Device").font(.title2.bold())
                if let p = codePicture(i.code) { Image(decorative: p, scale: 1).interpolation(.none).resizable().frame(width: side, height: side).padding(16).background(.white, in: .rect(cornerRadius: 18)).accessibilityElement().accessibilityLabel("Pairing code") }
                Text(i.typed).font(.title2.monospaced().bold())
                Text("On an iPhone or iPad, open VideoVault and scan the square code. On a Mac, Apple TV or Apple Vision Pro, type the code below it. The new device has to be on the same network. The code works once, for five minutes.").foregroundStyle(.secondary).frame(maxWidth: wide).fixedSize(horizontal: false, vertical: true)
            case .asking(let s):
                Text("Add “\(s.name ?? "")”?").font(.title2.bold()); Text(s.check ?? "").font(.system(size: 52, weight: .bold, design: .rounded).monospacedDigit())
                Text("Only add it if the new device shows the same number.").foregroundStyle(.secondary); if let n = desk.note { Text(n).foregroundStyle(.orange) }
                HStack(spacing: 16) { Button("Refuse") { desk.stop() }; Button("Add") { desk.add(s) }.buttonStyle(.borderedProminent).disabled(desk.busy) }
            case .elsewhere(let c):
                ProgressView(); Text("Confirm on Your iPhone").font(.title2.bold()); if let n = c.check { Text(n).font(.system(size: 52, weight: .bold, design: .rounded).monospacedDigit()) }
                Text("Open VideoVault on a paired iPhone or iPad and confirm \(c.add ? "adding" : "removing") “\(c.name)” there.").foregroundStyle(.secondary).frame(maxWidth: 760)
            case .none: EmptyView()
            }
            #if !os(iOS) && !os(visionOS)
            if case .asking = desk.phase {} else { Button("Cancel") { desk.stop() }.keyboardShortcutIfMac() }
            #endif
        }.multilineTextAlignment(.center)
    }
}
private extension View {
    @ViewBuilder func keyboardShortcutIfMac() -> some View {
        #if os(macOS)
        keyboardShortcut(.cancelAction)
        #else
        self
        #endif
    }
}
