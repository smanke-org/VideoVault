import CryptoKit
import Foundation
import Security

/// A random secret that belongs to this app on this Mac. The small files used while the library is locked are sealed with it,
/// so another program that can read them still can't use them.
public protocol LocalSecret: Sendable { func get(create: Bool) -> Data? }

/// Kept in the login keychain. macOS gives it to nothing but this app, going by its signature.
public final class KeychainSecret: LocalSecret, @unchecked Sendable {
    private let lock = NSLock(); private var known: Data?
    private let item: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: "VideoVault", kSecAttrAccount: "This Mac"]
    public init() {}
    public func get(create: Bool) -> Data? {
        lock.withLock {
            if let known { return known }
            var q = item, r: CFTypeRef?; q[kSecReturnData] = true; let s = SecItemCopyMatching(q as CFDictionary, &r)
            if s == errSecSuccess, let d = r as? Data, d.count == 32 { known = d; return d }
            guard create, s == errSecItemNotFound else { return nil }
            var a = item; a[kSecValueData] = randomBytes(32); a[kSecAttrLabel] = "VideoVault"
            guard SecItemAdd(a as CFDictionary, nil) == errSecSuccess else { return nil }
            known = a[kSecValueData] as? Data; return known
        }
    }
}
/// For tests, which must stay out of the real keychain.
public struct FolderSecret: LocalSecret {
    let file: URL
    public init(_ folder: URL) { file = folder.appending(path: "test-secret") }
    public func get(create: Bool) -> Data? { if let d = try? Data(contentsOf: file) { return d }; guard create else { return nil }; let d = randomBytes(32); return (try? d.write(to: file)) == nil ? nil : d }
}
extension Library {
    func readLocal(_ u: URL) -> Data? {
        guard let d = try? Data(contentsOf: u), let s = secret.get(create: false), let b = try? AES.GCM.SealedBox(combined: d) else { return nil }
        return try? AES.GCM.open(b, using: SymmetricKey(data: s), authenticating: Data(u.lastPathComponent.utf8))
    }
    func writeLocal(_ d: Data, to u: URL) throws {
        guard let s = secret.get(create: true) else { throw VaultError.io("VideoVault can't use the keychain on this Mac.") }
        try LibraryFile.write(AES.GCM.seal(d, using: SymmetricKey(data: s), authenticating: Data(u.lastPathComponent.utf8)).combined!, to: u)
    }
}
