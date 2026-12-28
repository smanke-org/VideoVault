import AppKit
import CryptoKit
import Foundation
import Link
import LocalAuthentication
import Security
import SwiftUI

// What the shared player files expect from iOS, in the Mac's own terms.
typealias UIImage = NSImage
extension Image { init(uiImage: NSImage) { self.init(nsImage: uiImage) } }
extension NSImage { var scale: CGFloat { 1 }; func byPreparingForDisplay() async -> NSImage? { self } }
@MainActor final class UIApplication { static let shared = UIApplication(); func beginBackgroundTask() -> Int { 0 }; func endBackgroundTask(_ i: Int) {} }

enum Debug {
    #if DEBUG
    static func env(_ k: String) -> String? { ProcessInfo.processInfo.environment[k] }
    static func log(_ s: String) { print("VV \(s)"); fflush(stdout) }
    #else
    static func env(_ k: String) -> String? { nil }
    static func log(_ s: String) {}
    #endif
}
/// This Mac's side of a pairing with another Mac, in the login keychain. Test runs keep it in their own folder.
enum Store {
    static let test = Debug.env("VIDEOVAULT_TEST_DIR").flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
    private static func query(_ n: String) -> [CFString: Any] { [kSecClass: kSecClassGenericPassword, kSecAttrService: "VideoVault Player", kSecAttrAccount: n] }
    static func data(_ n: String) -> Data? {
        if let test { return try? Data(contentsOf: test.appending(path: "client-\(n)")) }
        var q = query(n), r: CFTypeRef?; q[kSecReturnData] = true; return SecItemCopyMatching(q as CFDictionary, &r) == errSecSuccess ? r as? Data : nil
    }
    static func set(_ n: String, _ d: Data?) {
        if let test { let f = test.appending(path: "client-\(n)"); if let d { try? d.write(to: f) } else { try? FileManager.default.removeItem(at: f) }; return }
        SecItemDelete(query(n) as CFDictionary); guard let d else { return }
        var q = query(n); q[kSecValueData] = d; q[kSecAttrLabel] = "VideoVault"; SecItemAdd(q as CFDictionary, nil)
    }
    static var paired: Paired? { get { data("paired").flatMap { try? JSONDecoder().decode(Paired.self, from: $0) } } set { set("paired", newValue.flatMap { try? JSONEncoder().encode($0) }) } }
    static func identity() throws -> LinkIdentity {
        if let d = data("identity"), let k = try? P256.Signing.PrivateKey(rawRepresentation: d) { return try LinkIdentity(k) }
        let k = P256.Signing.PrivateKey(); set("identity", k.rawRepresentation); guard data("identity") != nil else { throw LinkError.failed("VideoVault can't use the login keychain.") }; return try LinkIdentity(k)
    }
    static func reset() { for n in ["paired", "identity", "approve", "unlock"] { set(n, nil) } }
}

/// This Mac's two keys, in its Secure Enclave. They work after Touch ID, for the fingers enrolled when they were made.
/// A Mac without Touch ID asks for its login password instead.
struct TouchKeys: PhoneKeys {
    let approve: Data, unlock: Data; private let a: Data, u: Data; private nonisolated(unsafe) let context: LAContext?
    static var hasTouchID: Bool { LAContext().canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil) }
    static func make() throws {
        if Store.test != nil { Store.set("approve", P256.Signing.PrivateKey().rawRepresentation); Store.set("unlock", P256.KeyAgreement.PrivateKey().rawRepresentation); return }
        guard let r = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, [.privateKeyUsage, hasTouchID ? .biometryCurrentSet : .userPresence], nil) else { throw LinkError.failed("This Mac's secure keys aren't available.") }
        Store.set("approve", try SecureEnclave.P256.Signing.PrivateKey(accessControl: r).dataRepresentation); Store.set("unlock", try SecureEnclave.P256.KeyAgreement.PrivateKey(accessControl: r).dataRepresentation)
    }
    init(_ c: LAContext? = nil) throws {
        guard let a = Store.data("approve"), let u = Store.data("unlock") else { throw LinkError.failed("Pair this Mac again.") }; self.a = a; self.u = u; context = c
        if Store.test != nil { approve = try P256.Signing.PrivateKey(rawRepresentation: a).publicKey.x963Representation; unlock = try P256.KeyAgreement.PrivateKey(rawRepresentation: u).publicKey.x963Representation }
        else { approve = try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: a, authenticationContext: c).publicKey.x963Representation; unlock = try SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: u, authenticationContext: c).publicKey.x963Representation }
    }
    static func confirmed() async throws -> TouchKeys {
        if Store.test != nil { return try TouchKeys() }
        let c = LAContext(), p: LAPolicy = hasTouchID ? .deviceOwnerAuthenticationWithBiometrics : .deviceOwnerAuthentication; if hasTouchID { c.localizedFallbackTitle = "" }
        guard try await c.evaluatePolicy(p, localizedReason: "open your library") else { throw LinkError.failed("That wasn't confirmed.") }
        return try TouchKeys(c)
    }
    private static let changed = LinkError.failed("Touch ID on this Mac has changed. Unpair this Mac and pair it again.")
    func sign(_ d: Data) throws -> Data {
        if Store.test != nil { return try P256.Signing.PrivateKey(rawRepresentation: a).signature(for: d).derRepresentation }
        do { return try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: a, authenticationContext: context).signature(for: d).derRepresentation } catch { throw Self.changed }
    }
    func secret(with e: Data) throws -> SharedSecret {
        let k = try P256.KeyAgreement.PublicKey(x963Representation: e); if Store.test != nil { return try P256.KeyAgreement.PrivateKey(rawRepresentation: u).sharedSecretFromKeyAgreement(with: k) }
        do { return try SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: u, authenticationContext: context).sharedSecretFromKeyAgreement(with: k) } catch { throw Self.changed }
    }
}
