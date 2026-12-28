import MacClient
import SwiftUI

/// The update choices, as a section of General's grouped Form.
/// The iCloud settings sync, as a section of General's grouped Form.
struct SyncSection: View {
    @ObservedObject private var sync = SettingsSync.shared
    var body: some View {
        Section {
            Toggle("Sync settings with your other Macs", isOn: $sync.isEnabled)
            if sync.isEnabled {
                LabeledContent {
                    Button("Sync Now") { sync.syncNow() }.controlSize(.small)
                } label: {
                    Group {
                        if let error = sync.lastError {
                            Text(error).foregroundStyle(.red)
                        } else if let date = sync.lastSynced {
                            Text("Synced \(date.formatted(date: .omitted, time: .shortened))\(sync.lastSource.map { $0 == (Host.current().localizedName ?? "") ? "" : " from \($0)" } ?? "")")
                                .foregroundStyle(.secondary)
                        } else {
                            Text("Waiting for iCloud Drive…").foregroundStyle(.secondary)
                        }
                    }
                    .font(.caption)
                }
            }
        } header: { Text("iCloud") } footer: { Caption("Appearance, thumbnails, locking, asking before quitting, where VideoVault appears and the update choices follow you to your other Macs. Your videos, passwords, storage places and paired devices are never synced.") }
    }
}
struct UpdateSections: View {
    @ObservedObject private var updater = AutoUpdater.shared

    var body: some View {
        Section {
            Picker("When an update is available", selection: $updater.policy) {
                ForEach(UpdatePolicy.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            if updater.policy != .off {
                UpdateIntervalPicker(interval: $updater.interval)
            }
            LabeledContent("Version \(AppInfo.displayVersion)") {
                Button("Check Now") { UpdateController.checkForUpdates() }.controlSize(.small)
            }
        } header: {
            Text("Updates")
        }
    }
}

struct Caption: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

/// Quits VideoVault without asking: for quitting itself (installing an update, ending a test).
@MainActor
enum QuitConfirmation {
    private(set) static var confirmed = false

    static func quitNow() {
        confirmed = true
        // From the run loop, not from the task that asked: quitting waits for the library to finish saving, and that
        // work couldn't run while a main-thread task was still waiting for terminate to return.
        RunLoop.main.perform(inModes: [.common]) { MainActor.assumeIsolated { NSApp.terminate(nil) } }
    }

    /// "Ask before quitting": not when macOS logs out or restarts, nor when VideoVault quits itself.
    static func reply() -> NSApplication.TerminateReply {
        let systemQuit = NSAppleEventManager.shared().currentAppleEvent?
            .attributeDescriptor(forKeyword: AEKeyword(kAEQuitReason)) != nil
        guard AppSettings.shared.confirmQuit || AppModel.shared.queue.isBusy || PlayFromMac.isSending || AppModel.shared.host.isReceiving, !confirmed, !systemQuit, !AppModel.isTest else { return .terminateNow }
        let previousPolicy = NSApp.activationPolicy()
        NSApp.setActivationPolicy(.regular)
        defer { DispatchQueue.main.async { NSApp.setActivationPolicy(previousPolicy) } }
        let alert = NSAlert()
        alert.messageText = "Quit VideoVault?"
        alert.informativeText = AppModel.shared.queue.isBusy ? "An import is still running. Quitting stops it, and the video being copied has to be imported again." : PlayFromMac.isSending ? "Videos are still being sent to the other Mac. Quitting stops that." : AppModel.shared.host.isReceiving ? "Another Mac is still sending videos here. Quitting stops that, and they have to be sent again." : "The library locks when VideoVault quits."
        // Quit has no key, so Return does nothing: quitting takes a click, never a stray keystroke.
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Quit").keyEquivalent = ""
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = "Don't ask again"
        alert.layout()
        NSApp.activate(ignoringOtherApps: true)
        alert.window.makeKeyAndOrderFront(nil)
        guard alert.runModal() == .alertSecondButtonReturn else { return .terminateCancel }
        if alert.suppressionButton?.state == .on { AppSettings.shared.confirmQuit = false }
        return .terminateNow
    }
}
