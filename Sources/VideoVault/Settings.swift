import MacClient
import SwiftUI
import VaultCore

final class SettingsWindow {
    static let shared = SettingsWindow(); private(set) var window: NSWindow?
    func show(tab: String? = nil) {
        if window == nil {
            let w = NSWindow(contentViewController: SettingsTabs()); w.styleMask = [.titled, .closable, .miniaturizable, .resizable]; w.toolbarStyle = .preference
            w.setContentSize(NSSize(width: 560, height: 560)); w.contentMinSize = NSSize(width: 520, height: 320); w.isReleasedWhenClosed = false; w.isRestorable = false; w.center(); w.setFrameAutosaveName("VideoVaultSettings"); window = w
        }
        if let tab { (window?.contentViewController as? SettingsTabs)?.select(tab) }
        AppPresence.willShowWindow(); NSApp.activate(ignoringOtherApps: true); window?.makeKeyAndOrderFront(nil); if let window { WhatsNew.shared.present(on: window) }
    }
}

final class SettingsTabs: NSTabViewController {
    init() {
        super.init(nibName: nil, bundle: nil); tabStyle = .toolbar
        add("General", "gearshape", GeneralSettings()); add("Security", "lock.shield", SecuritySettings()); add("Storage", "externaldrive", StorageSettings()); add("Devices", "appletv", DeviceSettings())
    }
    required init?(coder: NSCoder) { fatalError() }
    private func add(_ title: String, _ symbol: String, _ view: some View) {
        // The help button has a row of its own. Laid over the page, its whole strip took the clicks meant for what's under it.
        let page = VStack(spacing: 0) { Form { view }.formStyle(.grouped); Divider(); HStack { Spacer(); HelpLink { HelpWindow.shared.show(topic: Help.topic(forSettingsTab: title)) } }.padding(.horizontal, 12).padding(.vertical, 8) }
            .frame(minWidth: 520, minHeight: 320).environmentObject(AppModel.shared)
        let host = NSHostingController(rootView: page); host.sizingOptions = []   // the window keeps the size it's dragged to
        let i = NSTabViewItem(viewController: host); i.label = title; i.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title); addTabViewItem(i)
    }
    func select(_ label: String) { if let i = tabViewItems.firstIndex(where: { $0.label == label }) { selectedTabViewItemIndex = i; name() } }
    private func name() { view.window?.title = tabViewItems[selectedTabViewItemIndex].label }
    override func viewDidAppear() { super.viewDidAppear(); name() }
    override func tabView(_ t: NSTabView, didSelect i: NSTabViewItem?) { super.tabView(t, didSelect: i); name() }
}

struct GeneralSettings: View {
    @Bindable private var settings = AppSettings.shared
    @Bindable private var hub = MenuHub.shared
    @State private var login = LaunchAtLogin()
    var body: some View {
        Section {
            Toggle("Show in Dock", isOn: $settings.showInDock); if !settings.showInDock { Caption(AppPresence.dockNote) }
            Toggle("Show in menu bar", isOn: $settings.showInMenuBar)
            Toggle("Show in ToolHUD's menu when ToolHUD is running", isOn: $hub.foldIntoToolHUD)
            Toggle("Open at login", isOn: Binding(get: { login.isEnabled }, set: { login.set($0) })).disabled(!LaunchAtLogin.isInstalled)
            if login.needsApproval { Button("Allow in System Settings…") { login.openLoginItemsSettings() } }
            AppearancePicker(onChange: {}); Toggle("Ask before quitting", isOn: $settings.confirmQuit)
        } header: { Text("VideoVault") } footer: { if !settings.showInDock && !settings.showInMenuBar { Caption(AppPresence.hiddenEverywhereNote(appName: "VideoVault", settingsName: "its window")) } }
        Section("Library") {
            Picker("This Mac", selection: $settings.playsFromMac) { Text("Holds the library").tag(false); Text("Plays from another Mac").tag(true) }.disabled(AppModel.shared.queue.isBusy || PlayFromMac.isSending)
            Caption(settings.playsFromMac ? "The library stays on the other Mac. Pair with it in the main window. A library already on this Mac is kept, locked, and not shared while this is chosen." : "Your devices, and your other Macs, can play from this one once they're paired in Devices.")
        }
        Section("Thumbnails") { Picker("When pointing at a video", selection: $settings.playClips) { Text("Play a short clip").tag(true); Text("Show the picture only").tag(false) }; Toggle("Hide thumbnails and titles after unlocking", isOn: $settings.hideTitlesAgain); Caption(settings.hideTitlesAgain ? "They're hidden each time you open the library, until you click the eye in the toolbar." : "They stay the way you left them, also after you open the library again. The eye in the toolbar shows or hides them."); Caption("Right-click a video to choose differently for that one. Clips are silent.") }
        SyncSection()
        UpdateSections()
        Section { Button("What's New in This Version…") { if let w = SettingsWindow.shared.window { WhatsNew.shared.present(on: w, asked: true) } } }
    }
}

struct SecuritySettings: View {
    @EnvironmentObject var model: AppModel
    @Bindable private var settings = AppSettings.shared
    @State private var sheet: Which?
    @State private var error: String?
    enum Which: String, Identifiable { case password, words; var id: String { rawValue } }
    var body: some View {
        Section {
            Picker("Lock after", selection: $settings.autoLockMinutes) { ForEach([1, 5, 10, 30, 60], id: \.self) { Text($0 == 1 ? "1 minute" : "\($0) minutes").tag($0) }; Divider(); Text("Never").tag(0) }
            Caption("The library also locks when the Mac sleeps, when its screen locks, and when VideoVault quits.")
        } header: { Text("Locking") }
        if model.isOpen {
            Section {
                Toggle("Unlock with Touch ID on this Mac", isOn: Binding(get: { model.library.hasTouchID }, set: { on in do { try model.library.setTouchID(on); error = nil } catch { self.error = error.localizedDescription } })).disabled(!Library.touchIDAvailable && !model.library.hasTouchID)
                if !Library.touchIDAvailable { Caption("Touch ID isn't available on this Mac right now.") }
                Notice(text: error)
                Button("Change Password…") { sheet = .password }; Button("Get New Emergency Words…") { sheet = .words }
            } header: { Text("Unlocking") }
            .sheet(item: $sheet) { w in ChangeSheet(words: w == .words) { sheet = nil }.environmentObject(model) }
        } else { Section("Unlocking") { Caption("Unlock the library to change how it opens.") } }
    }
}

struct ChangeSheet: View {
    @EnvironmentObject var model: AppModel; let words: Bool; let close: () -> Void
    @State private var current = ""
    @State private var password = ""
    @State private var again = ""
    @State private var fresh = Passwords.newEmergencyWords()
    @State private var step = 0
    @State private var error: String?
    @State private var busy = false
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(words ? "New Emergency Words" : "Change Password").font(.title2.bold())
            if step == 0 {
                SecureField("Current password", text: $current).textFieldStyle(.roundedBorder)
                if !words { NewPasswordFields(password: $password, again: $again) } else { Text("The old words stop working once you've typed the new ones back.").foregroundStyle(.secondary) }
                Notice(text: error)
                HStack { Spacer(); if busy { ProgressView().controlSize(.small) }; Button("Cancel", role: .cancel, action: close).keyboardShortcut(.cancelAction).disabled(busy)
                    Button(words ? "Continue" : "Change") { run(words ? { try await model.library.check(password: current); step = 1 } : { try await model.library.changePassword(current: current, new: password); close() }) }
                        .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(current.isEmpty || busy || (!words && !NewPasswordFields.ok(password, again))) }
            } else {
                VStack(spacing: 16) { EmergencyWords(words: fresh, busy: busy) { run { try await model.library.changeEmergency(currentPassword: current, words: fresh); close() } } }.frame(maxWidth: .infinity)
                Notice(text: error); HStack { Spacer(); Button("Cancel", role: .cancel, action: close).keyboardShortcut(.cancelAction).disabled(busy) }
            }
        }.padding(24).frame(width: 440)
    }
    private func run(_ f: @escaping () async throws -> Void) { busy = true; error = nil; Task { do { try await f() } catch { self.error = error.localizedDescription }; busy = false } }
}

struct StorageSettings: View {
    @EnvironmentObject var model: AppModel
    @Bindable private var settings = AppSettings.shared
    @State private var removing: Location?
    @State private var error: String?
    @State private var restoring = false
    @State private var handing = false
    @State private var clearing = false
    private func attempt(_ f: @escaping () async throws -> Void) { error = nil; Task { do { try await f() } catch { self.error = error.localizedDescription } } }
    var body: some View {
        if !model.isOpen { Section { Caption("Unlock the library to see where its videos are stored.") } } else {
            let l = model.library
            ForEach(Array(l.disputed), id: \.self) { d in
                Section {
                    let n = (l.locations + [l.backup?.place].compactMap { $0 }).first { $0.id == d }?.name ?? "A location"
                    Text("“\(n)” holds a library file that isn't from this Mac.").font(.headline)
                    Caption("Did you open this library on another Mac, with the emergency words or from an older copy? Then that Mac has it now. If you didn't, someone may have changed the file. This Mac's library is safe either way.")
                    HStack { Button("Another Mac Has It…") { handing = true }; Button("Put This Library Back") { attempt { try await l.putBack(d) } }.buttonStyle(.borderedProminent) }
                }
            }
            .confirmationDialog("Stop using the library on this Mac?", isPresented: $handing) { Button("Stop Using", role: .destructive) { l.handOver() }; Button("Cancel", role: .cancel) {} } message: { Text("This Mac sets its copy aside. Changes made here since the other Mac took over aren't carried over.") }
            Section {
                ForEach(l.locations) { p in
                    HStack(alignment: .firstTextBaseline) {
                        VStack(alignment: .leading, spacing: 2) { Text(p.name); Caption(p.path); Caption((l.videos.count { $0.location == p.id } == 1 ? "1 video · " : "\(l.videos.count { $0.location == p.id }) videos · ") + LocationLabel.describe(l.status[p.id], l.free[p.id])) }
                        Spacer(); if l.status[p.id] == .missing { Button("Locate…") { if let u = AppModel.chooseFolder("Choose the VideoVault folder for “\(p.name)”.", create: false) { attempt { try await l.locate(p.id, at: u) } } } }
                        Button("Remove…") { removing = p }.disabled(l.locations.count < 2)
                    }
                }
                Button("Add Location…") { if let u = AppModel.chooseFolder("Choose a folder on this Mac, an external drive, or a network drive.") { attempt { try await l.addLocation(u) } } }
                Notice(text: error)
            } header: { Text("Locations") }
            Section("Videos") {
                LabeledContent("\(l.videos.count) \(l.videos.count == 1 ? "video" : "videos"), \(Int64(l.videos.reduce(0) { $0 + $1.sizeOnDisk }).formatted(.byteCount(style: .file)))") { Button("Remove Videos…") { clearing = true }.disabled(l.videos.isEmpty) }
                    .sheet(isPresented: $clearing) { RemoveVideosSheet().environmentObject(model) }
            }
            Section {
                if let b = l.backup {
                    VStack(alignment: .leading, spacing: 2) { Text(b.place.name); Caption(b.place.path); Caption(l.backupProgress.map { "Backing up \($0.done) of \($0.of)…" } ?? (b.last.map { "Last backed up \($0.formatted(date: .abbreviated, time: .shortened))" } ?? "Not backed up yet") + (l.isBackupConnected ? "" : " · Not connected")) }
                    Notice(text: model.backupNote)
                    HStack {
                        if l.backupProgress != nil { Button("Stop") { l.stopBackup() } } else { Button("Back Up Now") { model.backUp() }.disabled(!l.isBackupConnected) }
                        Button("Use as Storage…") { restoring = true }.disabled(!l.isBackupConnected || l.backupProgress != nil); Button("Stop Using") { attempt { try l.forgetBackup() } }.disabled(l.backupProgress != nil)
                    }
                } else {
                    Caption("There is no export, so the library can be the only copy of a video. A backup on another drive stays encrypted and opens with the same password.")
                    Button("Choose Backup Folder…") { if let u = AppModel.chooseFolder("Choose a folder on a different drive for the encrypted backup.") { attempt { try await l.setBackup(u); model.backUp() } } }
                }
            } header: { Text("Backup") }
            .confirmationDialog("Use the backup as storage?", isPresented: $restoring) { Button("Use as Storage") { attempt { let n = try await l.useBackup(); error = nil; model.problem = n == 1 ? "1 video now plays from the backup. Choose a new backup folder soon." : "\(n) videos now play from the backup. Choose a new backup folder soon." } }; Button("Cancel", role: .cancel) {} } message: { Text("For when a drive is lost for good. Videos whose own storage isn't connected will use their backup copies, and that storage is forgotten. You'll need a new backup.") }
            Section { Picker("Import new videos to", selection: $settings.importTo) { Text("The one with the most space").tag(UUID?.none); ForEach(l.locations) { Text($0.name).tag(Optional($0.id)) } } }
            .confirmationDialog("Stop using “\(removing?.name ?? "")”?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })) { Button("Remove", role: .destructive) { if let r = removing { attempt { try await l.removeLocation(r.id) } } }; Button("Cancel", role: .cancel) {} } message: { Text("Only an empty location can be removed. Move or delete its videos first.") }
        }
    }
}
