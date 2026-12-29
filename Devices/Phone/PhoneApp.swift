import AVFoundation
import SwiftUI

@main struct VideoVaultPhone: App {
    @StateObject private var model = PhoneModel()
    @Environment(\.scenePhase) private var phase
    var body: some Scene {
        WindowGroup {
            Group { if !model.isPaired { PairView() } else if model.isOpen { BrowseView() } else { LockedView() } }
                .fullScreenCover(item: $model.playing, onDismiss: { model.closePlayer() }) { PlayerView(playing: $0).environmentObject(model) }
                .environmentObject(model).overlay { if phase != .active, model.busy == nil { Rectangle().fill(.background).ignoresSafeArea().overlay { Image(systemName: "lock.fill").font(.largeTitle).foregroundStyle(.secondary) } } }
                .onAppear { Cover.install(); CloudSettings.shared.start(); try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback); model.start(); model.resume() }
                .onChange(of: phase) { _, p in if p == .background { model.pause() } else if p == .active { model.resume() } }
        }
    }
}

/// Apple TVs that want in, and new devices. Shown on top of whatever is open.
struct Requests: View {
    @EnvironmentObject var model: PhoneModel
    #if os(visionOS)
    private var isEmpty: Bool { model.others.isEmpty && model.changes.isEmpty }
    #else
    private var isEmpty: Bool { model.others.isEmpty && model.changes.isEmpty && !(model.isOpen && (model.meeting != nil || !model.found.isEmpty)) }
    @ViewBuilder private var news: some View { if let n = model.note { Label(n, systemImage: "exclamationmark.triangle.fill").font(.footnote).foregroundStyle(.orange) } }
    #endif
    var body: some View {
        VStack(spacing: 10) { ForEach(model.others) { a in
            VStack(alignment: .leading, spacing: 12) {
                Label(a.name, systemImage: a.mac == true ? "desktopcomputer" : "appletv.fill").font(.headline); Text(model.waiting?.library == nil ? "wants to open your library." : "wants to open your library, which is locked on the Mac.").foregroundStyle(.secondary)
                HStack { Button { model.answer(a, false) } label: { Text("Refuse").frame(maxWidth: .infinity) }.buttonStyle(.bordered); Button { model.answer(a, true) } label: { Label("Unlock", systemImage: Biometry.symbol).frame(maxWidth: .infinity) }.buttonStyle(.borderedProminent) }.controlSize(.large).disabled(model.busy != nil)
            }.padding(18).background(.regularMaterial, in: .rect(cornerRadius: 22)).frame(maxWidth: 520)
        }
        ForEach(model.changes) { c in
            VStack(alignment: .leading, spacing: 12) {
                Label(c.byName, systemImage: "laptopcomputer.and.iphone").font(.headline); Text("wants to \(c.add ? "add" : "remove") “\(c.name)”\(c.add ? "." : ", which then can't connect any more.")").foregroundStyle(.secondary)
                if let n = c.check { Text(n).font(.system(size: 34, weight: .bold, design: .rounded).monospacedDigit()).frame(maxWidth: .infinity); Text("Only confirm if the new device shows this number.").font(.footnote).foregroundStyle(.secondary) }
                HStack { Button { model.answer(c, false) } label: { Text("Refuse").frame(maxWidth: .infinity) }.buttonStyle(.bordered); Button { model.answer(c, true) } label: { Label(c.add ? "Add" : "Remove", systemImage: Biometry.symbol).frame(maxWidth: .infinity) }.buttonStyle(.borderedProminent) }.controlSize(.large).disabled(model.busy != nil)
            }.padding(18).background(.regularMaterial, in: .rect(cornerRadius: 22)).frame(maxWidth: 520)
        }
        #if !os(visionOS)
        if model.isOpen, let d = model.meeting {
            VStack(alignment: .leading, spacing: 12) {
                Label("Add “\(d.code.name)”?", systemImage: "visionpro").font(.headline); Text(d.number).font(.system(size: 34, weight: .bold, design: .rounded).monospacedDigit()).frame(maxWidth: .infinity)
                Text("Only add it if it shows this same number. It will be able to open your library, play from it, and add or remove devices.").font(.footnote).foregroundStyle(.secondary); news
                HStack { Button { model.add(d, false) } label: { Text("Cancel").frame(maxWidth: .infinity) }.buttonStyle(.bordered); Button { model.add(d, true) } label: { Label("Add", systemImage: Biometry.symbol).frame(maxWidth: .infinity) }.buttonStyle(.borderedProminent) }.controlSize(.large).disabled(model.busy != nil)
            }.padding(18).background(.regularMaterial, in: .rect(cornerRadius: 22)).frame(maxWidth: 520)
        } else if model.isOpen, let e = model.found.first {
            VStack(alignment: .leading, spacing: 12) {
                Label("Apple Vision Pro", systemImage: "visionpro").font(.headline); Text("wants to join your library.").foregroundStyle(.secondary); news
                HStack { Button { model.pass(e) } label: { Text("Not Now").frame(maxWidth: .infinity) }.buttonStyle(.bordered); Button { model.meet(e) } label: { Text("Continue").frame(maxWidth: .infinity) }.buttonStyle(.borderedProminent) }.controlSize(.large).disabled(model.busy != nil)
            }.padding(18).background(.regularMaterial, in: .rect(cornerRadius: 22)).frame(maxWidth: 520)
        }
        #endif
        }.padding(.horizontal, 16).padding(.top, isEmpty ? 0 : 8)
    }
}

struct PairView: View {
    @EnvironmentObject var model: PhoneModel
    @Environment(\.scenePhase) private var phase
    var body: some View {
        NavigationStack {
            List {
                Status()
                #if !os(visionOS)   // no camera can see what a Vision Pro shows
                if let c = model.code, let p = codePicture(c.text) {
                    Section { Image(decorative: p, scale: 1).interpolation(.none).resizable().scaledToFit().frame(maxWidth: 280).padding(14).background(.white, in: .rect(cornerRadius: 18)).frame(maxWidth: .infinity).padding(.vertical, 8).accessibilityElement().accessibilityLabel("Pairing code") } header: { Text("Add this \(Biometry.device)") } footer: { Text("On an iPhone or iPad that's already paired, open VideoVault, then Settings (the gear), choose Scan a New Device and scan this code. Both have to be on the same network, and the library on the Mac has to be unlocked.") }
                }
                #endif
                #if os(visionOS)
                Joining()
                TypeCode()
                #else
                Section { Button { model.scan = .mac } label: { Label("Scan a Code Instead", systemImage: "qrcode.viewfinder") }.disabled(model.busy != nil) } header: { Text("First device, or no iPhone or iPad at hand?") } footer: { Text("On the Mac that holds the library, open VideoVault, then Settings › Devices, and click Pair a Device. Or use a device that's already paired: choose Devices › Add a Device there. Both have to be on the same network.") }
                #endif
            }
            .navigationTitle(appTitle)
            #if !os(visionOS)
            .task(id: model.busy == nil && phase != .background) { if model.busy == nil, phase != .background { await model.offer() } }
            .sheet(item: $model.scan) { _ in ScanView { model.scanned($0) } }
            #else
            .task(id: model.busy == nil && phase != .background) { if model.busy == nil, phase != .background { await model.beFound() } }
            #endif
        }
    }
}
/// What's happening, what went wrong, or what worked.
struct Status: View {
    @EnvironmentObject var model: PhoneModel
    var body: some View {
        if let b = model.busy { Section { HStack(spacing: 12) { ProgressView(); Text(b) }; if let n = model.check { Text(n).font(.system(size: 40, weight: .semibold, design: .monospaced)).frame(maxWidth: .infinity) } } }
        if let n = model.note { Section { Label(n, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange) } }
        if let g = model.good { Section { Label(g, systemImage: "checkmark.circle.fill").foregroundStyle(.green) } }
    }
}

struct LockedView: View {
    @EnvironmentObject var model: PhoneModel
    @State private var settings = false
    var body: some View {
        NavigationStack {
            VStack(spacing: 22) {
                Image(systemName: "lock.fill").font(.system(size: 60)).foregroundStyle(.tint)
                Text("VideoVault Is Locked").font(.title2.bold())
                if let n = model.note { Text(n).foregroundStyle(.orange).multilineTextAlignment(.center) } else if let g = model.good { Text(g).foregroundStyle(.secondary) }
                Button { model.open() } label: { Label("Open Library", systemImage: Biometry.symbol).frame(minWidth: 200) }.buttonStyle(.borderedProminent).controlSize(.large).disabled(model.busy != nil)
                if let b = model.busy { HStack(spacing: 10) { ProgressView(); Text(b).foregroundStyle(.secondary) } }
            }
            .padding(30).frame(maxWidth: 520, maxHeight: .infinity).frame(maxWidth: .infinity)
            .safeAreaInset(edge: .top) { Requests() }
            .toolbar { ToolbarItem { Button("Settings", systemImage: "gearshape") { settings = true } } }
            .sheet(isPresented: $settings) { SettingsView() }
        }
    }
}

struct SettingsView: View {
    @EnvironmentObject var model: PhoneModel
    @Environment(\.dismiss) private var dismiss
    @State private var unpairing = false
    @AppStorage(LibraryModel.nearKey) private var near = 0
    @AppStorage(LibraryModel.awayKey) private var away = 1080
    @AppStorage(Veil.againKey) private var again = true
    @AppStorage(CloudSettings.key) private var syncs = true
    private func limit(_ t: String, _ b: Binding<Int>) -> some View { Picker(t, selection: b) { Text("No Limit").tag(0); ForEach([1080, 720, 480, 360], id: \.self) { Text(verbatim: "Up to \($0)p").tag($0) } } }
    var body: some View {
        NavigationStack {
            Form {
                Status()
                Section {
                    if model.isOpen { NavigationLink { DevicesView(desk: DeviceDesk(model) { try await FaceKeys.confirmed($0) }, confirms: Biometry.name).navigationTitle("Devices").navigationBarTitleDisplayMode(.inline) } label: { Label("Devices", systemImage: "laptopcomputer.and.iphone") } }
                    else { Label("Devices", systemImage: "laptopcomputer.and.iphone").foregroundStyle(.secondary) }
                } footer: { Text(model.isOpen ? "Add or remove the devices that play from your library." : "Open the library to add or remove devices.") }
                #if !os(visionOS)
                Section { Button { model.scan = .tv } label: { Label("Scan a New Device", systemImage: "qrcode.viewfinder") }.disabled(model.busy != nil) } footer: { Text("Open VideoVault on the new iPhone, iPad, Mac or Apple TV and scan the code it shows. An Apple Vision Pro shows no code: open VideoVault on it, and this \(Biometry.device) offers to add it. The library on the Mac has to be unlocked.") }
                #endif
                Section { limit("On Wi-Fi", $near); limit(Biometry.away, $away) } header: { Text("Automatic Quality") } footer: { Text("Automatic follows your connection, up to the size you choose here. 1080p can use about 4 GB an hour, 720p 2 GB and 480p 1 GB. You can pick any quality while a video plays.") }
                Section { Toggle("Hide After Unlocking", isOn: $again) } header: { Text("Thumbnails and Titles") } footer: { Text(again ? "Thumbnails and titles are hidden each time you open the library. Tap the eye to show them." : "Thumbnails and titles stay the way you left them, also after you open the library again. Tap the eye to show or hide them.") }
                Section { Toggle("Sync Settings", isOn: $syncs).onChange(of: syncs) { CloudSettings.shared.turned() } } header: { Text("iCloud") } footer: { Text("The quality limits above follow you to your iPhone, iPad and Apple Vision Pro. Nothing about your videos goes to iCloud.") }
                Section { Text("VideoVault locks when you've been away from it for a minute. Opening it takes \(Biometry.name). Nothing is kept on this \(Biometry.device).").foregroundStyle(.secondary) } header: { Text("Privacy") }
                Section { Button("Unpair This \(Biometry.device)…", role: .destructive) { unpairing = true } } footer: { Text("Version \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")") }
            }
            .navigationTitle("Settings").navigationBarTitleDisplayMode(.inline).toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            #if !os(visionOS)
            .sheet(item: $model.scan) { _ in ScanView { model.scanned($0) } }
            #endif
            .alert("Add “\(model.tv?.name ?? "")”?", isPresented: Binding(get: { model.tv != nil }, set: { if !$0 { model.tv = nil } })) { Button("Add") { if let t = model.tv { model.add(t) } }; Button("Cancel", role: .cancel) {} } message: { Text(model.tv?.isTV == false ? "It will be able to open your library, play from it, and add or remove devices. Only add a device you can see in front of you." : "It will be able to ask to open your library.") }
            .confirmationDialog("Unpair this \(Biometry.device)?", isPresented: $unpairing, titleVisibility: .visible) { Button("Unpair", role: .destructive) { dismiss(); model.unpair() } } message: { Text("Also remove it from the library, under Devices on another paired device or in Settings › Devices on the Mac.") }
        }
        .onDisappear { model.good = nil }
    }
}
