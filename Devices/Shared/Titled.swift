import Foundation

/// The app's name with its version, for title bars.
let appTitle = "VideoVault " + (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")
