import AppKit
import Observation

/// App-wide preferences in UserDefaults (never anything about the library: these are readable by other apps).
@Observable
@MainActor
final class AppSettings {
    static let shared = AppSettings()

    private let defaults = AppSettings.store

    /// Test copies (APP_STORE) keep their own preferences, so a test never changes the real ones.
    nonisolated(unsafe) static let store: UserDefaults = {
        if !(ProcessInfo.processInfo.environment["VIDEOVAULT_TEST_DIR"] ?? "").isEmpty, let suite = UserDefaults(suiteName: "com.smanke.VideoVault.test") { return suite }
        return .standard
    }()

    enum Key {
        static let confirmQuit = "confirmQuit", autoLock = "autoLockMinutes", importTo = "importTo"
    }

    /// "Ask before quitting" in General.
    var confirmQuit: Bool {
        didSet { defaults.set(confirmQuit, forKey: Key.confirmQuit) }
    }

    /// Minutes without use before the library locks; 0 is never.
    var autoLockMinutes: Int { didSet { defaults.set(autoLockMinutes, forKey: Key.autoLock) } }
    /// The location new videos go to: a random ID that says nothing by itself.
    var importTo: UUID? { didSet { defaults.set(importTo?.uuidString, forKey: Key.importTo) } }

    var didOfferLaunchAtLogin: Bool {
        get { defaults.bool(forKey: "didOfferLaunchAtLogin") }
        set { defaults.set(newValue, forKey: "didOfferLaunchAtLogin") }
    }

    /// Mirrors AppPresence, so Settings can bind to it and the Dock icon follows at once.
    var showInDock: Bool {
        didSet {
            AppPresence.showInDock = showInDock
            AppPresence.applyDock(keepInFront: NSApp.keyWindow)
        }
    }

    var showInMenuBar: Bool {
        didSet { AppPresence.showInMenuBar = showInMenuBar }
    }

    private init() {
        defaults.register(defaults: [Key.confirmQuit: true, Key.autoLock: 10])
        confirmQuit = defaults.bool(forKey: Key.confirmQuit)
        autoLockMinutes = defaults.integer(forKey: Key.autoLock)
        importTo = defaults.string(forKey: Key.importTo).flatMap(UUID.init)
        showInDock = AppPresence.showInDock
        showInMenuBar = AppPresence.showInMenuBar
    }
}
