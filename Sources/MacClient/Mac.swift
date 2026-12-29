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
    static func reset() { for n in ["paired", "identity", "approve", "unlock", "ways"] { set(n, nil) } }
}

/// This Mac's two keys, in its Secure Enclave. They work after Touch ID, for the fingers enrolled when they were made, or after
/// a yes on an Apple Watch. Never after the login password: a Mac that has neither is let in from an iPhone.
struct TouchKeys: PhoneKeys {
    enum Way { case touch, watch }
    /// The keys exist but don't work any more, because the fingers on this Mac changed.
    struct Changed: Error {}
    let approve: Data, unlock: Data; private let a: Data, u: Data; private nonisolated(unsafe) let context: LAContext?
    private static func can(_ p: LAPolicy) -> Bool { LAContext().canEvaluatePolicy(p, error: nil) }
    private static var noTouch: Bool { Debug.env("VV_NOTOUCH") != nil }
    static var hasTouchID: Bool { !noTouch && can(.deviceOwnerAuthenticationWithBiometrics) }
    static var hasWatch: Bool { !noTouch && can(.deviceOwnerAuthenticationWithCompanion) }
    /// Which ways the stored keys accept. Keys from before 0.1.7 have no note: if they're still here, they're for Touch ID.
    private static var ways: String { Store.data("approve") == nil ? "" : Store.data("ways").map { String(decoding: $0, as: UTF8.self) } ?? "touch" }
    static func opens(_ w: Way) -> Bool { switch w { case .touch: ways.contains("touch") && hasTouchID; case .watch: ways.contains("watch") && hasWatch } }
    /// True while the keys could accept more than they do.
    static var isShort: Bool { let w = ways; return !w.contains("watch") || (hasTouchID && !w.contains("touch")) }
    /// Up to 0.1.6 a Mac without Touch ID got keys that open with its login password, and a key keeps its rule for good.
    /// The rule is part of what's stored, so those keys can be told apart, and they're thrown away.
    static func dropPasswordKeys() {
        guard ["approve", "unlock"].contains(where: { Store.data($0).map(takesPassword) == true }) else { return }
        forget(); Debug.log("OLD KEYS DROPPED")
    }
    static func takesPassword(_ key: Data) -> Bool { key.range(of: Data("DeviceOwnerAuthentication".utf8)) != nil }
    static func forget() { for n in ["approve", "unlock", "ways"] { Store.set(n, nil) } }

    /// New keys, not stored yet.
    struct Fresh { let a: Data, u: Data, ways: String; func store() { TouchKeys.forget(); Store.set("ways", Data(ways.utf8)); Store.set("approve", a); Store.set("unlock", u) }
        var keys: TouchKeys { get throws { try TouchKeys(a, u, nil) } } }
    /// `plain` leaves the Apple Watch out on a Mac with Touch ID.
    static func make(plain: Bool = false) throws -> Fresh {
        if Store.test != nil { return Fresh(a: P256.Signing.PrivateKey().rawRepresentation, u: P256.KeyAgreement.PrivateKey().rawRepresentation, ways: noTouch ? "watch" : "touch watch") }
        func keys(_ f: SecAccessControlCreateFlags, _ ways: String) throws -> Fresh {
            guard let r = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, f.union(.privateKeyUsage), nil) else { throw LinkError.failed("This Mac's secure keys aren't available.") }
            return Fresh(a: try SecureEnclave.P256.Signing.PrivateKey(accessControl: r).dataRepresentation, u: try SecureEnclave.P256.KeyAgreement.PrivateKey(accessControl: r).dataRepresentation, ways: ways)
        }
        guard hasTouchID else { return try keys(.companion, "watch") }
        return try (plain ? nil : try? keys([.biometryCurrentSet, .or, .companion], "touch watch")) ?? keys(.biometryCurrentSet, "touch")
    }
    init(_ c: LAContext? = nil) throws {
        guard let a = Store.data("approve"), let u = Store.data("unlock") else { throw Changed() }; try self.init(a, u, c)
    }
    private init(_ a: Data, _ u: Data, _ c: LAContext?) throws {
        self.a = a; self.u = u; context = c
        if Store.test != nil { approve = try P256.Signing.PrivateKey(rawRepresentation: a).publicKey.x963Representation; unlock = try P256.KeyAgreement.PrivateKey(rawRepresentation: u).publicKey.x963Representation }
        else { approve = try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: a, authenticationContext: c).publicKey.x963Representation; unlock = try SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: u, authenticationContext: c).publicKey.x963Representation }
    }
    static func confirmed(_ w: Way, _ c: LAContext = LAContext(), why: String = "open your library") async throws -> TouchKeys {
        if Store.test != nil { return try TouchKeys() }
        c.localizedFallbackTitle = ""
        guard try await c.evaluatePolicy(w == .touch ? .deviceOwnerAuthenticationWithBiometrics : .deviceOwnerAuthenticationWithCompanion, localizedReason: why) else { throw LinkError.failed("That wasn't confirmed.") }
        return try TouchKeys(c)
    }
    /// Whether new keys accept the yes these were just used with, without asking again.
    func vouches(for n: Fresh) -> Bool { context?.interactionNotAllowed = true; return (try? TouchKeys(n.a, n.u, context).sign(Data("check".utf8))) != nil }
    func sign(_ d: Data) throws -> Data {
        if Store.test != nil { return try P256.Signing.PrivateKey(rawRepresentation: a).signature(for: d).derRepresentation }
        do { return try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: a, authenticationContext: context).signature(for: d).derRepresentation } catch { throw Changed() }
    }
    func secret(with e: Data) throws -> SharedSecret {
        let k = try P256.KeyAgreement.PublicKey(x963Representation: e); if Store.test != nil { return try P256.KeyAgreement.PrivateKey(rawRepresentation: u).sharedSecretFromKeyAgreement(with: k) }
        do { return try SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: u, authenticationContext: context).sharedSecretFromKeyAgreement(with: k) } catch { throw Changed() }
    }
}
