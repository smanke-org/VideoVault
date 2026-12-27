import AppKit

// A crash report must never carry decrypted memory.
var none = rlimit(rlim_cur: 0, rlim_max: 0); setrlimit(RLIMIT_CORE, &none)
UserDefaults.standard.register(defaults: ["NSQuitAlwaysKeepsWindows": false])
let delegate = MainActor.assumeIsolated { AppDelegate() }
MainActor.assumeIsolated { NSApplication.shared.delegate = delegate; NSApplication.shared.run() }
