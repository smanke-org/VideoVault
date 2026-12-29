import MacClient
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
        if !(TestEnv["VIDEOVAULT_TEST_DIR"] ?? "").isEmpty, let suite = UserDefaults(suiteName: "com.smanke.VideoVault.test") { return suite }
        return .standard
    }()

    enum Key {
        static let confirmQuit = "confirmQuit", autoLock = "autoLockMinutes", importTo = "importTo", clips = "playClips", volume = "volume", grid = "showGrid", serve = "serveDevices", address = "extraAddress", convert = "convertAudio", plays = "playsFromAnotherMac", finished = "hideFinished", titles = Veil.shownKey, again = Veil.againKey
    }

    /// "Ask before quitting" in General.
    var confirmQuit: Bool {
        didSet { defaults.set(confirmQuit, forKey: Key.confirmQuit) }
    }

    /// Minutes without use before the library locks; 0 is never.
    var autoLockMinutes: Int { didSet { defaults.set(autoLockMinutes, forKey: Key.autoLock) } }
    /// The location new videos go to: a random ID that says nothing by itself.
    var importTo: UUID? { didSet { defaults.set(importTo?.uuidString, forKey: Key.importTo) } }

    /// Whether pointing at a video plays its clip. A video can have its own choice.
    var playClips: Bool { didSet { defaults.set(playClips, forKey: Key.clips); AppModel.shared.host.playClips = playClips } }
    var serveDevices: Bool { didSet { defaults.set(serveDevices, forKey: Key.serve); AppModel.shared.applyHost() } }
    var extraAddress: String { didSet { defaults.set(extraAddress, forKey: Key.address); AppModel.shared.host.extraAddress = extraAddress } }
    /// Off by default: sound is stored untouched, and converted while a device plays it.
    var convertAudio: Bool { didSet { defaults.set(convertAudio, forKey: Key.convert); AppModel.shared.queue.convertSound = convertAudio } }
    /// This Mac plays from the Mac that holds the library, instead of holding one itself. Belongs to this Mac: never synced.
    var playsFromMac: Bool { didSet { guard playsFromMac != oldValue else { return }; defaults.set(playsFromMac, forKey: Key.plays); AppModel.shared.changedRole() } }
    var volume: Float { didSet { defaults.set(volume, forKey: Key.volume) } }
    /// Leaves out videos that were played to the end. Stays on this Mac.
    var hideFinished: Bool { didSet { defaults.set(hideFinished, forKey: Key.finished) } }
    /// Pictures and titles, hidden until they're asked for. Both choices stay on this Mac.
    var showTitles: Bool { didSet { defaults.set(showTitles, forKey: Key.titles) } }
    var hideTitlesAgain: Bool { didSet { defaults.set(hideTitlesAgain, forKey: Key.again) } }
    func opened() { if hideTitlesAgain { showTitles = false } }
    var showGrid: Bool { didSet { defaults.set(showGrid, forKey: Key.grid) } }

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

    /// After another Mac's settings were adopted. Reads everything first: each change below is saved again at once.
    func reload() {
        let quit = defaults.bool(forKey: Key.confirmQuit), lock = defaults.integer(forKey: Key.autoLock), clips = defaults.bool(forKey: Key.clips), grid = defaults.bool(forKey: Key.grid), convert = defaults.bool(forKey: Key.convert), dock = AppPresence.showInDock, bar = AppPresence.showInMenuBar
        confirmQuit = quit; autoLockMinutes = lock; playClips = clips; showGrid = grid; convertAudio = convert; showInDock = dock; showInMenuBar = bar
    }

    private init() {
        defaults.register(defaults: [Key.confirmQuit: true, Key.autoLock: 10, Key.clips: true, Key.volume: 1.0, Key.grid: true, Key.serve: true, Key.again: true])
        confirmQuit = defaults.bool(forKey: Key.confirmQuit)
        convertAudio = defaults.bool(forKey: Key.convert)
        autoLockMinutes = defaults.integer(forKey: Key.autoLock)
        importTo = defaults.string(forKey: Key.importTo).flatMap(UUID.init)
        serveDevices = defaults.bool(forKey: Key.serve); extraAddress = defaults.string(forKey: Key.address) ?? ""
        playsFromMac = defaults.bool(forKey: Key.plays) || AppModel.isTest && TestEnv["VV_CLIENT"] != nil
        playClips = defaults.bool(forKey: Key.clips); volume = defaults.float(forKey: Key.volume); showGrid = defaults.bool(forKey: Key.grid); hideFinished = defaults.bool(forKey: Key.finished); hideTitlesAgain = defaults.bool(forKey: Key.again); showTitles = !defaults.bool(forKey: Key.again) && defaults.bool(forKey: Key.titles)
        showInDock = AppPresence.showInDock
        showInMenuBar = AppPresence.showInMenuBar
    }
}
