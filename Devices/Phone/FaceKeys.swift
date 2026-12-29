import CryptoKit
import LocalAuthentication
import SwiftUI

enum Biometry {
    static var name: String { let c = LAContext(); _ = c.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil); return c.biometryType == .touchID ? "Touch ID" : c.biometryType == .opticID ? "Optic ID" : "Face ID" }
    static var symbol: String { switch name { case "Touch ID": "touchid"; case "Optic ID": "opticid"; default: "faceid" } }
    #if os(visionOS)
    static let device = "Apple Vision Pro", away = "On VPN"; static let cardWidth = 220.0
    #else
    static let device = UIDevice.current.model.contains("iPad") ? "iPad" : "iPhone", away = "On cellular or VPN"; static let cardWidth = 160.0
    #endif
}
/// This iPhone's two keys. They're in the Secure Enclave and only work after Face ID, and only for faces enrolled
/// when they were made: adding a new one means pairing again.
struct FaceKeys: PhoneKeys {
    let approve: Data, unlock: Data; private let a: Data, u: Data; private nonisolated(unsafe) let context: LAContext?
    private static func rule() throws -> SecAccessControl { guard let c = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, [.privateKeyUsage, .biometryCurrentSet], nil) else { throw LinkError.failed("\(Biometry.name) isn't available.") }; return c }
    #if targetEnvironment(simulator)
    // The simulator has no Secure Enclave, so there a plain key sits behind its Face ID.
    static func make() throws { Adding.forget(); Store.set("approve", P256.Signing.PrivateKey().rawRepresentation); Store.set("unlock", P256.KeyAgreement.PrivateKey().rawRepresentation) }
    private static func parts(_ a: Data, _ u: Data, _ c: LAContext?) throws -> (P256.Signing.PrivateKey, P256.KeyAgreement.PrivateKey) { (try .init(rawRepresentation: a), try .init(rawRepresentation: u)) }
    #else
    static func make() throws { Adding.forget(); let r = try rule(); Store.set("approve", try SecureEnclave.P256.Signing.PrivateKey(accessControl: r).dataRepresentation); Store.set("unlock", try SecureEnclave.P256.KeyAgreement.PrivateKey(accessControl: r).dataRepresentation) }
    private static func parts(_ a: Data, _ u: Data, _ c: LAContext?) throws -> (SecureEnclave.P256.Signing.PrivateKey, SecureEnclave.P256.KeyAgreement.PrivateKey) { (try .init(dataRepresentation: a, authenticationContext: c), try .init(dataRepresentation: u, authenticationContext: c)) }
    #endif
    /// Without a context, only the public halves can be used.
    init(_ c: LAContext? = nil) throws {
        guard let a = Store.data("approve"), let u = Store.data("unlock") else { throw LinkError.failed("Pair this \(Biometry.device) again.") }
        let p = try Self.parts(a, u, c); self.a = a; self.u = u; context = c; approve = p.0.publicKey.x963Representation; unlock = p.1.publicKey.x963Representation
    }
    static func confirmed(_ why: String) async throws -> FaceKeys {
        let c = LAContext(); c.localizedFallbackTitle = ""; var e: NSError?
        guard c.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &e) else { throw LinkError.failed("\(Biometry.name) isn't available. Turn it on in Settings.") }
        guard try await c.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: why) else { throw LinkError.failed("\(Biometry.name) didn't confirm it's you.") }
        do { return try FaceKeys(c) } catch { throw LinkError.failed("\(Biometry.name) on this \(Biometry.device) has changed. Pair it with the Mac again.") }
    }
    func sign(_ d: Data) throws -> Data { do { return try Self.parts(a, u, context).0.signature(for: d).derRepresentation } catch { throw LinkError.failed("\(Biometry.name) on this \(Biometry.device) has changed. Pair it with the Mac again.") } }
    func secret(with e: Data) throws -> SharedSecret { try Self.parts(a, u, context).1.sharedSecretFromKeyAgreement(with: P256.KeyAgreement.PublicKey(x963Representation: e)) }
}

/// Confirms adding a device. On an iPhone or iPad, Face ID comes first and then the passcode, because it can't see a face behind an Apple Vision Pro.
/// That takes a key of its own: the two above never work with a passcode, and this one can't do anything but add.
enum Adding {
    static func forget() { Store.set("add", nil); Store.set("addFor", nil) }
    #if os(visionOS)
    static let hint = ""
    static func confirmed(_ why: String) async throws -> PhoneKeys { try await FaceKeys.confirmed(why) }
    static func register(_ l: HostLink, _ me: LinkIdentity, _ k: FaceKeys) async {}
    #else
    static var hint: String { Store.data("addFor") == nil ? "" : " To add one, your passcode works too if \(Biometry.name) doesn't." }
    private struct Key: PhoneKeys {
        let approve: Data, unlock = Data(); fileprivate let d: Data; fileprivate nonisolated(unsafe) let context: LAContext?
        func sign(_ x: Data) throws -> Data { do { return try Adding.key(d, context).signature(for: x).derRepresentation } catch { throw LinkError.failed("That couldn't be confirmed. Try again.") } }
        func secret(with e: Data) throws -> SharedSecret { throw LinkError.locked }
    }
    #if targetEnvironment(simulator)
    private static func new() throws -> Data { P256.Signing.PrivateKey().rawRepresentation }
    fileprivate static func key(_ d: Data, _ c: LAContext?) throws -> P256.Signing.PrivateKey { try .init(rawRepresentation: d) }
    #else
    private static func new() throws -> Data {
        guard let r = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly, [.privateKeyUsage, .biometryAny, .or, .devicePasscode], nil) else { throw LinkError.failed("The passcode isn't available.") }
        return try SecureEnclave.P256.Signing.PrivateKey(accessControl: r).dataRepresentation
    }
    fileprivate static func key(_ d: Data, _ c: LAContext?) throws -> SecureEnclave.P256.Signing.PrivateKey { try .init(dataRepresentation: d, authenticationContext: c) }
    #endif
    /// Right after Face ID opened the library, so nothing has to be asked again.
    static func register(_ l: HostLink, _ me: LinkIdentity, _ k: FaceKeys) async {
        guard Store.data("addFor") != l.host else { return }
        do { let d = try Store.data("add") ?? new(), p = try key(d, nil).publicKey.x963Representation; try await PhoneLink.letAdd(p, l, me: me, keys: k); Store.set("add", d); Store.set("addFor", l.host); Debug.log("CAN ADD") } catch { Debug.log("ERROR adder \(error)") }
    }
    static func confirmed(_ why: String) async throws -> PhoneKeys {
        guard Store.data("addFor") != nil, let d = Store.data("add"), let p = try? key(d, nil).publicKey.x963Representation else { return try await FaceKeys.confirmed(why) }
        let c = LAContext(); c.localizedFallbackTitle = ""; c.localizedCancelTitle = "Use Passcode"   // there from the first miss on; the passcode prompt has a Cancel of its own
        guard c.canEvaluatePolicy(.deviceOwnerAuthentication, error: nil) else { return try await FaceKeys.confirmed(why) }
        do {
            guard try await c.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: why) else { throw LinkError.failed("That wasn't confirmed.") }
        } catch let e as LAError where [.userCancel, .userFallback, .authenticationFailed, .biometryLockout, .biometryNotAvailable, .biometryNotEnrolled].contains(e.code) {
            Debug.log("PASSCODE \(e.code.rawValue)"); let n = LAContext(); guard let r = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly, [.privateKeyUsage, .devicePasscode], nil) else { throw e }
            #if !targetEnvironment(simulator)   // it has no passcode to ask for
            guard try await n.evaluateAccessControl(r, operation: .useKeySign, localizedReason: why) else { throw LinkError.failed("That wasn't confirmed.") }
            #else
            _ = r
            #endif
            return Key(approve: p, d: d, context: n)
        }
        return Key(approve: p, d: d, context: c)
    }
    #endif
}
