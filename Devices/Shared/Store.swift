import CryptoKit
import Foundation
import Security

/// Small secrets in this device's keychain. They never leave the device and aren't in backups.
enum Store {
    private static func query(_ n: String) -> [CFString: Any] { [kSecClass: kSecClassGenericPassword, kSecAttrService: "VideoVault", kSecAttrAccount: n] }
    static func data(_ n: String) -> Data? { var q = query(n), r: CFTypeRef?; q[kSecReturnData] = true; return SecItemCopyMatching(q as CFDictionary, &r) == errSecSuccess ? r as? Data : nil }
    static func set(_ n: String, _ d: Data?) {
        SecItemDelete(query(n) as CFDictionary); guard let d else { return }
        var q = query(n); q[kSecValueData] = d; q[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly; SecItemAdd(q as CFDictionary, nil)
    }
    static var paired: Paired? { get { data("paired").flatMap { try? JSONDecoder().decode(Paired.self, from: $0) } } set { set("paired", newValue.flatMap { try? JSONEncoder().encode($0) }) } }
    /// This device's certificate key, made the first time.
    static func identity() throws -> LinkIdentity {
        if let d = data("identity"), let k = try? P256.Signing.PrivateKey(rawRepresentation: d) { return try LinkIdentity(k) }
        let k = P256.Signing.PrivateKey(); set("identity", k.rawRepresentation); return try LinkIdentity(k)
    }
    /// The Apple TV app used to have an identifier of its own. What it kept is still readable, and is saved again under the new one.
    static func bringOver() { guard !UserDefaults.standard.bool(forKey: "broughtOver") else { return }; for n in ["identity", "paired"] { if let d = data(n) { set(n, d) } }; UserDefaults.standard.set(true, forKey: "broughtOver") }
    static func reset() { for n in ["paired", "identity", "approve", "unlock", "add", "addFor"] { set(n, nil) } }
}
enum Debug {
    #if DEBUG
    static func env(_ k: String) -> String? { ProcessInfo.processInfo.environment[k] }
    static func log(_ s: String) { print("VV \(s)"); fflush(stdout) }
    #else
    static func env(_ k: String) -> String? { nil }
    static func log(_ s: String) {}
    #endif
}
