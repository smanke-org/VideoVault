import SwiftUI

/// Keeps this app's few settings the same on your iPhone, iPad and Apple Vision Pro, through iCloud's small settings
/// store. Only the names in `keys` ever go there: nothing about the library, the Mac or the pairing.
@MainActor final class CloudSettings {
    static let shared = CloudSettings(), key = "syncSettings"
    private let keys = [LibraryModel.nearKey, LibraryModel.awayKey], cloud = NSUbiquitousKeyValueStore.default, mine = UserDefaults.standard; private var seen: [String: Int] = [:], started = false
    var isOn: Bool { mine.object(forKey: Self.key) as? Bool ?? true }
    func start() {
        guard !started else { return }; started = true; seen = local()
        NotificationCenter.default.addObserver(forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification, object: cloud, queue: .main) { _ in MainActor.assumeIsolated { CloudSettings.shared.pull() } }
        NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { _ in MainActor.assumeIsolated { CloudSettings.shared.push() } }
        cloud.synchronize(); pull()
    }
    /// Turning it on takes what the other devices share.
    func turned() { if isOn { cloud.synchronize(); pull() } }
    private func local() -> [String: Int] { keys.reduce(into: [:]) { $0[$1] = mine.object(forKey: $1) as? Int } }
    private func pull() { guard isOn else { return }; for k in keys { if let v = cloud.object(forKey: k) as? Int, [0, 1080, 720, 480, 360].contains(v), v != seen[k] { seen[k] = v; mine.set(v, forKey: k) } } }
    private func push() { guard isOn else { return }; let now = local(); guard now != seen else { return }; for (k, v) in now where seen[k] != v { cloud.set(v, forKey: k) }; seen = now }
}
