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
    static func make() throws { Store.set("approve", P256.Signing.PrivateKey().rawRepresentation); Store.set("unlock", P256.KeyAgreement.PrivateKey().rawRepresentation) }
    private static func parts(_ a: Data, _ u: Data, _ c: LAContext?) throws -> (P256.Signing.PrivateKey, P256.KeyAgreement.PrivateKey) { (try .init(rawRepresentation: a), try .init(rawRepresentation: u)) }
    #else
    static func make() throws { let r = try rule(); Store.set("approve", try SecureEnclave.P256.Signing.PrivateKey(accessControl: r).dataRepresentation); Store.set("unlock", try SecureEnclave.P256.KeyAgreement.PrivateKey(accessControl: r).dataRepresentation) }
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
