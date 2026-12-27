import CMedia
import CryptoKit
import Foundation
import LocalAuthentication

public enum VaultError: LocalizedError, Equatable {
    case wrongPassword, damaged(String), notALibrary, io(String), movedToAnotherMac, unavailable(String)
    case cancelled, noSpace(needed: Int64, free: Int64), media(String), touchID(String), notHost, locked, weakPassword

    public var errorDescription: String? {
        switch self {
        case .wrongPassword: "That password isn't right."
        case .damaged(let what): "\(what) is damaged or has been changed."
        case .notALibrary: "There's no VideoVault library in that folder."
        case .io(let what): what
        case .movedToAnotherMac: "This library now belongs to another Mac."
        case .unavailable(let name): "“\(name)” isn't connected."
        case .cancelled: "Cancelled"
        case .noSpace(let n, let f): "Not enough space: this needs \(n.formatted(.byteCount(style: .file))), and \(f.formatted(.byteCount(style: .file))) is free."
        case .media(let what): what
        case .touchID(let what): what
        case .notHost: "Only the host Mac can change the library."
        case .locked: "The library is locked."
        case .weakPassword: "Use at least \(Passwords.minimumLength) characters."
        }
    }
}

func randomBytes(_ n: Int) -> Data {
    var d = Data(count: n)
    let r = d.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, n, $0.baseAddress!) }
    precondition(r == errSecSuccess, "no secure random numbers")
    return d
}

extension SymmetricKey { var data: Data { withUnsafeBytes { Data($0) } } }

public enum Passwords {
    /// The catalog copy on each drive or NAS can be guessed at offline, so short passwords are refused.
    public static let minimumLength = 12

    public static func isStrongEnough(_ p: String) -> Bool { p.count >= minimumLength }

    /// Eight words from a 2,048-word list: 88 random bits, on top of the slow password check.
    public static func newEmergencyWords() -> [String] { (0..<8).map { _ in WordList.words.randomElement()! } }

    /// Forgives capitals, extra spaces, and punctuation between words.
    public static func normalizeWords(_ s: String) -> String {
        s.lowercased().split { !$0.isLetter }.joined(separator: " ")
    }
}

/// One locked copy of the library key. The password works out a private key; `lock` is its public half.
/// So the library can change its key at any time and lock the new one for the password and the emergency words without asking for them.
struct Slot: Codable, Equatable {
    enum Kind: String, Codable { case everyday, emergency }
    var kind: Kind, salt: Data, memoryKiB: UInt32, passes: UInt32, lock: Data, ephemeral: Data, sealed: Data

    static let memoryKiB: UInt32 = 256 * 1024, passes: UInt32 = 4

    static func secret(_ password: String, kind: Kind) -> Data {
        Data((kind == .emergency ? Passwords.normalizeWords(password) : password.precomposedStringWithCanonicalMapping).utf8)
    }
    private static func derive(_ password: String, kind: Kind, salt: Data, memory: UInt32, passes: UInt32) throws -> Curve25519.KeyAgreement.PrivateKey {
        // Limits come from an unauthenticated header, so refuse absurd ones.
        guard (65_536...4_194_304).contains(memory), (1...64).contains(passes), salt.count >= 16 else { throw VaultError.damaged("The library file") }
        let pw = secret(password, kind: kind); var out = Data(count: 32)
        let ok = out.withUnsafeMutableBytes { o in pw.withUnsafeBytes { p in salt.withUnsafeBytes { s in
            cm_argon2id(p.bindMemory(to: UInt8.self).baseAddress, pw.count, s.bindMemory(to: UInt8.self).baseAddress, salt.count, memory, passes, o.bindMemory(to: UInt8.self).baseAddress, 32) } } }
        guard ok == 1 else { throw VaultError.io("The password could not be checked. The Mac may be low on memory.") }
        return try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: out)
    }
    private static func wrap(_ s: SharedSecret, _ library: UUID) -> SymmetricKey { s.hkdfDerivedSymmetricKey(using: SHA256.self, salt: Data(library.uuidString.utf8), sharedInfo: Data("VideoVault slot".utf8), outputByteCount: 32) }
    private static func aad(_ library: UUID, _ kind: Kind) -> Data { Data("slot:\(library.uuidString):\(kind.rawValue)".utf8) }

    static func make(_ password: String, kind: Kind, key: SymmetricKey, library: UUID, memory: UInt32 = memoryKiB, passes: UInt32 = passes) throws -> Slot {
        let salt = randomBytes(32), k = try derive(password, kind: kind, salt: salt, memory: memory, passes: passes)
        return try Slot(kind: kind, salt: salt, memoryKiB: memory, passes: passes, lock: k.publicKey.rawRepresentation, ephemeral: Data(), sealed: Data()).holding(key, library: library)
    }
    /// The same password, a different library key.
    func holding(_ key: SymmetricKey, library: UUID) throws -> Slot {
        let e = Curve25519.KeyAgreement.PrivateKey(), s = try e.sharedSecretFromKeyAgreement(with: .init(rawRepresentation: lock)); var n = self
        n.ephemeral = e.publicKey.rawRepresentation; n.sealed = try AES.GCM.seal(key.data, using: Self.wrap(s, library), authenticating: Self.aad(library, kind)).combined!; return n
    }
    func open(_ password: String, library: UUID) throws -> SymmetricKey {
        let k = try Self.derive(password, kind: kind, salt: salt, memory: memoryKiB, passes: passes)
        guard let e = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: ephemeral), let s = try? k.sharedSecretFromKeyAgreement(with: e),
              let box = try? AES.GCM.SealedBox(combined: sealed), let d = try? AES.GCM.open(box, using: Self.wrap(s, library), authenticating: Self.aad(library, kind)) else { throw VaultError.wrongPassword }
        return SymmetricKey(data: d)
    }
}

/// Touch ID on this Mac: the library key sealed to a Secure Enclave key that only answers to a fingerprint
/// enrolled today. Adding a fingerprint makes it useless, and the password is needed again.
struct TouchIDSlot: Codable {
    var library: UUID, key: Data, ephemeral: Data, sealed: Data

    static var isAvailable: Bool { SecureEnclave.isAvailable && LAContext().canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil) }

    private static func wrap(_ s: SharedSecret, _ library: UUID) -> SymmetricKey {
        s.hkdfDerivedSymmetricKey(using: SHA256.self, salt: Data(library.uuidString.utf8), sharedInfo: Data("VideoVault Touch ID".utf8), outputByteCount: 32)
    }
    static func make(_ libraryKey: SymmetricKey, library: UUID) throws -> TouchIDSlot {
        var e: Unmanaged<CFError>?
        guard let ac = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, [.privateKeyUsage, .biometryCurrentSet], &e) else { throw VaultError.touchID("Touch ID isn't available.") }
        let k = try SecureEnclave.P256.KeyAgreement.PrivateKey(accessControl: ac), eph = P256.KeyAgreement.PrivateKey()
        let w = wrap(try eph.sharedSecretFromKeyAgreement(with: k.publicKey), library)
        return TouchIDSlot(library: library, key: k.dataRepresentation, ephemeral: eph.publicKey.x963Representation, sealed: try AES.GCM.seal(libraryKey.data, using: w).combined!)
    }
    /// Blocks while the Touch ID prompt is up; call off the main thread.
    func open(_ context: LAContext) throws -> SymmetricKey {
        do {
            let k = try SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: key, authenticationContext: context)
            let w = Self.wrap(try k.sharedSecretFromKeyAgreement(with: P256.KeyAgreement.PublicKey(x963Representation: ephemeral)), library)
            return SymmetricKey(data: try AES.GCM.open(AES.GCM.SealedBox(combined: sealed), using: w))
        } catch { throw VaultError.touchID("Touch ID didn't unlock the library. Use your password.") }
    }
}

/// For checking against published answers.
func argonRaw(_ p: [UInt8], _ s: [UInt8], _ m: UInt32, _ t: UInt32, _ out: inout [UInt8]) -> Int32 { cm_argon2id(p, p.count, s, s.count, m, t, &out, out.count) }
