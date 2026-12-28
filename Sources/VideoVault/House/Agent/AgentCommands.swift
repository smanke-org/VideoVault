import AppKit
import MacClient

/// Everything a script or an agent can do in VideoVault. On purpose there is nothing here about the library: no titles,
/// no counts, no places, and no way to unlock it. Anything on this Mac can run these.
enum AgentCommands {
    static let all: [AgentCommand] = [
        AgentCommand(name: "status", summary: "Show the version and whether the library is locked, an import is running, or a device is connected. Says nothing about the videos.", example: "videovault status --json", readOnly: true) { _ in
            let m = AppModel.shared; return ["app": "VideoVault", "version": AppInfo.version, "locked": !(m.isOpen || PlayFromMac.isOpen), "playsFromAnotherMac": AppSettings.shared.playsFromMac, "importing": m.queue.isBusy || PlayFromMac.isSending, "deviceConnected": m.host.isServing]
        },
        AgentCommand(name: "lock", summary: "Lock the library now, as Lock Now does. Only the person can unlock it again, with Touch ID or the password.", example: "videovault lock --json") { _ in
            AppModel.shared.lock(); return ["locked": !(AppModel.shared.isOpen || PlayFromMac.isOpen)]
        },
        AgentCommand(name: "show", summary: "Bring VideoVault's window to the front.", example: "videovault show") { _ in MainWindow.shared.show(); return ["shown": true] },
        AgentCommand(name: "sync", summary: "Sync the settings with iCloud Drive now, if settings sync is on.", example: "videovault sync --json") { _ in
            guard SettingsSync.shared.isEnabled else { throw AgentError.invalid("settings sync is off; the person can turn it on in Settings › General") }
            SettingsSync.shared.syncNow(); if let e = SettingsSync.shared.lastError { throw AgentError.invalid(e) }; return ["synced": true]
        },
    ]
}
