import CoreImage.CIFilterBuiltins
import Link
import SwiftUI
import VaultCore

struct DeviceSettings: View {
    @EnvironmentObject var model: AppModel
    @Bindable private var settings = AppSettings.shared
    @State private var error: String?
    @State private var removing: Device?
    @State private var renaming: Device?
    @State private var name = ""
    @State private var pin = ""
    @State private var settingPIN = false
    private func attempt(_ f: () throws -> Void) { do { try f(); error = nil } catch { self.error = error.localizedDescription } }

    var body: some View {
        let h = model.host
        Section { Toggle("Let paired devices connect", isOn: $settings.serveDevices); Caption("Only devices you pair can connect, over an encrypted connection. They can open the library while it's locked on this Mac, as long as VideoVault is running. Nothing leaves your network or your VPN."); Notice(text: h.problem) }
        Section { Toggle("Convert audio when importing", isOn: $settings.convertAudio); Caption("Apple devices can't play some sound formats, such as DTS and TrueHD. VideoVault converts those while a video plays, or ahead of time if you turn this on. The original sound is always kept.") } header: { Text("Audio") }
        if !model.isOpen { Section { Caption("Unlock the library to see and add devices.") } } else {
            Section {
                ForEach(model.library.devices) { d in
                    let s = h.sessions.first { $0.device == d.id }
                    HStack {
                        Image(systemName: d.kind == .tv ? "appletv" : d.name.hasSuffix("(Mac)") ? "desktopcomputer" : d.name.contains("Vision") ? "visionpro" : d.name.contains("iPad") ? "ipad" : "iphone").foregroundStyle(.secondary).frame(width: 24)
                        VStack(alignment: .leading, spacing: 2) { Text(d.name); Caption(s.map { $0.playing.map { -$0.timeIntervalSinceNow < 90 } ?? false ? "Playing now" : "Connected" } ?? "Paired \(d.added.formatted(date: .abbreviated, time: .omitted))") }
                        Spacer(); if let s { Button("Disconnect") { h.end(s.id) } }
                        Menu { Button("Rename…") { name = d.name; renaming = d }; Button("Remove…", role: .destructive) { removing = d } } label: { Image(systemName: "ellipsis.circle") }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("More for \(d.name)")
                    }
                }
                if let n = h.newPhone {
                    VStack(alignment: .leading, spacing: 8) { Text("Pair with “\(n.name)”?").font(.headline); Caption("It will be able to open this library with Face ID, Touch ID or Optic ID, play from it, and let Apple TVs in. Pair only if it shows this same number:"); Text(n.check).font(.system(size: 28, weight: .semibold, design: .monospaced)).textSelection(.disabled); HStack { Button("Don't Pair") { h.answerPhone(false) }; Button("Pair") { h.answerPhone(true) }.buttonStyle(.borderedProminent) } }
                } else if let c = h.code {
                    HStack(alignment: .top, spacing: 16) {
                        if let q = Self.code(LinkCode.text(c, "host")) { Image(decorative: q, scale: 1).interpolation(.none).resizable().frame(width: 190, height: 190).padding(8).background(.white, in: .rect(cornerRadius: 8)).accessibilityLabel("Pairing code") }
                        VStack(alignment: .leading, spacing: 8) { Text("Scan this with VideoVault on your iPhone or iPad").font(.headline); Caption("On an Apple Vision Pro, type this instead:"); Text(TypedCode.shown(h.typedCode)).font(.system(size: 20, weight: .semibold, design: .monospaced)).textSelection(.disabled); Caption("The code works once, for five minutes. Don't share it."); Button("Cancel") { h.cancelPairing() } }
                    }
                } else { Button("Pair a Device…") { attempt { try h.startPairing() } }.disabled(!settings.serveDevices) }
                if let n = h.lastPaired { Label("“\(n)” is paired.", systemImage: "checkmark.circle.fill").foregroundStyle(.green) }
                Notice(text: error)
            } header: { Text("Devices") } footer: { Caption("To add an iPhone, iPad, Apple Vision Pro or another Mac, click Pair a Device. To add an Apple TV, open VideoVault on it and scan its code with a paired iPhone or iPad.") }
            .confirmationDialog("Remove “\(removing?.name ?? "")”?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })) { Button("Remove", role: .destructive) { if let d = removing { attempt { try model.library.removeDevice(d.id) } } }; Button("Cancel", role: .cancel) {} } message: { Text("It's cut off right away and has to be paired again to connect.") }
            .alert("Rename Device", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) { TextField("Name", text: $name); Button("Cancel", role: .cancel) {}; Button("Rename") { if let d = renaming { let n = name; attempt { try model.library.renameDevice(d.id, to: n) } } } }
            Section {
                HStack { Text(model.library.hasPIN ? "PIN is set" : "Not set"); Spacer(); if model.library.hasPIN { Button("Turn Off") { attempt { try model.library.setPIN(nil) } } }; Button(model.library.hasPIN ? "Change…" : "Set PIN…") { pin = ""; settingPIN = true } }
                Caption("Optional. Your iPhone unlocks an Apple TV, so you don't need a PIN. Set one only for times when your iPhone isn't at hand. The TV then offers it too. It works only while this library is open on the Mac, and five wrong tries turn it off for that TV until you approve from the iPhone.")
            } header: { Text("Backup PIN for Apple TV") }
            .alert("Apple TV PIN", isPresented: $settingPIN) { SecureField("6 to 12 digits", text: $pin); Button("Cancel", role: .cancel) { pin = "" }; Button("Set") { let p = pin; pin = ""; attempt { try model.library.setPIN(p) } } }
            Section { TextField("Extra address", text: $settings.extraAddress, prompt: Text("For example, this Mac's VPN address")).autocorrectionDisabled(); Caption("Devices already learn this Mac's network addresses. Add one here only if they should also reach it another way.") }
        }
    }
    static func code(_ s: String) -> CGImage? { let f = CIFilter.qrCodeGenerator(); f.message = Data(s.utf8); f.correctionLevel = "M"; return f.outputImage.flatMap { CIContext().createCGImage($0, from: $0.extent) } }
}
