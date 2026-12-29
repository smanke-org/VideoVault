import CryptoKit
import Foundation
import Link

/// A paired device. Its id is the digest of its certificate's key; nothing else can use its place.
public struct Device: Codable, Hashable, Identifiable, Sendable {
    public enum Kind: String, Codable, Sendable { case phone, tv }
    public var id: Data, name: String, kind: Kind, added = Date()
    /// An iPhone's two protected keys. One signs approvals, the other opens its copy of the library key. Both need Face ID.
    var approve: Data?, unlock: Data?
    /// An iPhone's or iPad's key that also works after its passcode, only for adding devices.
    var adds: Data?
    /// Wrong PINs since this Apple TV was last let in.
    @Added var wrongPINs = 0
    /// Its symbol, kept from before it was renamed. Until then the name it came with tells.
    var form: String?
    public var isMac: Bool { symbol == "desktopcomputer" }
    public var symbol: String { form ?? (kind == .tv ? "appletv" : name.hasSuffix("(Mac)") ? "desktopcomputer" : name.contains("Vision") ? "visionpro" : name.contains("iPad") ? "ipad" : "iphone") }
}

/// What this Mac needs before the library is open: who may ask, and each iPhone's locked copy of the library key.
struct DeviceFile: Codable {
    struct Slot: Codable { var device: Data, ephemeral: Data, sealed: Data }
    var library: UUID, devices: [Device], slots: [Slot]

    static func make(_ c: Catalog, library: UUID, key: SymmetricKey) -> DeviceFile {
        DeviceFile(library: library, devices: c.devices, slots: c.devices.compactMap { d in
            guard let u = d.unlock, let p = try? P256.KeyAgreement.PublicKey(x963Representation: u) else { return nil }
            let e = P256.KeyAgreement.PrivateKey(); guard let s = try? e.sharedSecretFromKeyAgreement(with: p), let b = try? AES.GCM.seal(key.data, using: LinkProof.wrap(s, library: library), authenticating: d.id).combined else { return nil }
            return Slot(device: d.id, ephemeral: e.publicKey.x963Representation, sealed: b)
        })
    }
}

/// This Mac's side of the connection has to work while the library is locked, so its key is also kept here,
/// tied to this Mac's Secure Enclave and sealed with this app's own secret (see `LocalSecret`). Another Mac or another program can't use it.
enum HostKeyFile {
    private struct Sealed: Codable { var enclave: Data? = nil, ephemeral: Data? = nil, body: Data }
    private static func wrap(_ s: SharedSecret) -> SymmetricKey { s.hkdfDerivedSymmetricKey(using: SHA256.self, salt: Data(), sharedInfo: Data("VideoVault host".utf8), outputByteCount: 32) }
    static func seal(_ key: Data) throws -> Data {
        var out = Sealed(body: key)
        if SecureEnclave.isAvailable {
            let k = try SecureEnclave.P256.KeyAgreement.PrivateKey(), e = P256.KeyAgreement.PrivateKey()
            out = Sealed(enclave: k.dataRepresentation, ephemeral: e.publicKey.x963Representation, body: try AES.GCM.seal(key, using: wrap(try e.sharedSecretFromKeyAgreement(with: k.publicKey))).combined!)
        }
        return try JSONEncoder().encode(out)
    }
    static func read(_ d: Data) throws -> Data {
        let s = try JSONDecoder().decode(Sealed.self, from: d); guard let k = s.enclave, let e = s.ephemeral else { return s.body }
        let p = try SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: k)
        return try AES.GCM.open(AES.GCM.SealedBox(combined: s.body), using: wrap(try p.sharedSecretFromKeyAgreement(with: P256.KeyAgreement.PublicKey(x963Representation: e))))
    }
}

extension Library {
    private var deviceFile: URL { folder.appending(path: "devices.json") }
    private var hostKeyFile: URL { folder.appending(path: "host-key.json") }
    func readDeviceFile() -> DeviceFile? { readLocal(deviceFile).flatMap { try? JSONDecoder().decode(DeviceFile.self, from: $0) } }
    func removeDeviceFiles() { for f in [deviceFile, hostKeyFile] { try? FileManager.default.removeItem(at: f) } }

    /// Brings the files used while locked in line with the library. Each iPhone's copy of the key is locked afresh.
    func writeDeviceFile() {
        guard let (id, key, c) = openParts else { return }
        if c.devices.isEmpty { try? FileManager.default.removeItem(at: deviceFile); return }
        if let d = try? JSONEncoder().encode(DeviceFile.make(c, library: id, key: key)) { try? writeLocal(d, to: deviceFile) }
        if let k = c.hostKey, readLocal(hostKeyFile).flatMap({ try? HostKeyFile.read($0) }) != k, let d = try? HostKeyFile.seal(k) { try? writeLocal(d, to: hostKeyFile) }
    }
    /// The identity devices know this library's host by. It moves with the library to a new Mac.
    func hostIdentity() throws -> LinkIdentity? {
        if let (_, _, c) = openParts {
            if let k = c.hostKey { return try LinkIdentity(P256.Signing.PrivateKey(rawRepresentation: k)) }
            let k = P256.Signing.PrivateKey(); try change { $0.hostKey = k.rawRepresentation }; return try LinkIdentity(k)
        }
        guard let k = readLocal(hostKeyFile).flatMap({ try? HostKeyFile.read($0) }) else { return nil }
        return try LinkIdentity(P256.Signing.PrivateKey(rawRepresentation: k))
    }
    func addDevice(_ d: Device) throws { try change { c in c.devices.removeAll { $0.id == d.id }; c.devices.append(d) }; writeDeviceFile() }
    /// The old keys stop working with this: the list and its copies of the library key are written again.
    func setAdder(_ id: Data, _ key: Data) throws { try change { c in if let i = c.devices.firstIndex(where: { $0.id == id && $0.kind == .phone }) { c.devices[i].adds = key } } }
    func setKeys(_ id: Data, approve: Data, unlock: Data) throws { try change { c in if let i = c.devices.firstIndex(where: { $0.id == id && $0.kind == .phone }) { c.devices[i].approve = approve; c.devices[i].unlock = unlock; c.devices[i].adds = nil } }; writeDeviceFile() }
    func countPIN(_ id: Data, _ n: Int) throws { guard devices.first(where: { $0.id == id })?.wrongPINs != n else { return }; try change { c in if let i = c.devices.firstIndex(where: { $0.id == id }) { c.devices[i].wrongPINs = n } } }
    public func renameDevice(_ id: Data, to n: String) throws { let t = RemoteHost.tidyName(n, ""); guard !t.isEmpty else { return }; try change { c in if let i = c.devices.firstIndex(where: { $0.id == id }) { c.devices[i].form = c.devices[i].symbol; c.devices[i].name = t } }; writeDeviceFile() }
    /// An iPhone could open its own copy of the key, so the key changes with it. An Apple TV never had one.
    public func removeDevice(_ id: Data) throws {
        if devices.first(where: { $0.id == id })?.kind == .phone { try rekey({ _ in }) { $0.devices.removeAll { $0.id == id } } } else { try change { $0.devices.removeAll { $0.id == id } }; removePrevious(); writeDeviceFile() }
    }
    /// For Apple TVs when no iPhone is at hand. Nil turns it off.
    public func setPIN(_ p: String?) throws {
        if let p, p.count < 6 || p.count > 12 || !p.allSatisfy({ $0.isASCII && $0.isNumber }) { throw VaultError.io("Use 6 to 12 digits.") }
        try change { $0.pin = p }
    }
}
