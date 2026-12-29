import CryptoKit
import Foundation

// What devices and the host say to each other, as JSON.

/// Shown as a code on the Mac, scanned by the iPhone. The secret works once, for a few minutes.
public struct HostCode: Codable, Equatable { public var v = 1, hosts: [String], port: UInt16, id: Data, secret: Data
    public init(hosts: [String], port: UInt16, id: Data, secret: Data) { self.hosts = hosts; self.port = port; self.id = id; self.secret = secret } }
/// The same code for a device without a camera to scan it: twelve characters to type. The secret is made from them.
public enum TypedCode {
    private static let letters = Array("ABCDEFGHJKLMNPQRSTUVWXYZ23456789")   // no I, O, 0 or 1
    public static func new() -> String { String((0..<12).map { _ in letters.randomElement()! }) }   // the system's secure generator, 60 bits
    public static func shown(_ s: String) -> String { stride(from: 0, to: s.count, by: 4).map { String(s.dropFirst($0).prefix(4)) }.joined(separator: "-") }
    /// What was typed, without dashes and spaces, or nil while it can't be a code.
    public static func read(_ s: String) -> String? { let c = s.uppercased().filter { !$0.isWhitespace && $0 != "-" && $0 != "–" && $0 != "—" }; return c.count == 12 && c.allSatisfy(letters.contains) ? c : nil }
    public static func secret(_ s: String) -> Data { HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: Data(s.utf8)), info: Data("VideoVault typed code".utf8), outputByteCount: 16).withUnsafeBytes { Data($0) } }
}
/// Shown as a code on a new device, scanned by a paired iPhone or iPad. An Apple TV's code is of the kind "tv", any other's is a "device" and brings its two public keys.
/// `hosts` and `port` are where the TV itself listens, so the iPhone can tell it which Mac it now belongs to.
public struct TVCode: Codable, Equatable { public var v = 1, name: String, id: Data, secret: Data, hosts: [String]?, port: UInt16?, approve: Data?, unlock: Data?
    public init(name: String, id: Data, secret: Data, hosts: [String]? = nil, port: UInt16? = nil, approve: Data? = nil, unlock: Data? = nil) { self.name = name; self.id = id; self.secret = secret; self.hosts = hosts; self.port = port; self.approve = approve; self.unlock = unlock }
    public var isTV: Bool { approve == nil && unlock == nil }
    public var text: String { isTV ? LinkCode.text(self, "tv") : "videovault:device:" + packed.base64EncodedString() }
    public static func read(_ s: String) -> TVCode? { if let c: TVCode = LinkCode.read(s, "tv"), c.isTV { return c }; return s.hasPrefix("videovault:device:") ? Data(base64Encoded: String(s.dropFirst(18))).flatMap(TVCode.init(packed:)) : nil }
    /// With two keys in it, JSON would make a code too dense to scan easily. So each part comes with one byte for its length, and the keys in their short form.
    private var packed: Data {
        func short(_ d: Data?) -> Data { d.flatMap { try? P256.Signing.PublicKey(x963Representation: $0) }?.compressedRepresentation ?? Data() }
        var n = name; while n.utf8.count > 120 { n.removeLast() }
        let p = port ?? 0, parts = [id, secret, short(approve), short(unlock), Data([UInt8(p >> 8), UInt8(p & 255)]), Data(n.utf8), Data((hosts ?? []).prefix(6).joined(separator: ",").utf8)]
        return parts.reduce(Data([1])) { $0 + Data([UInt8(clamping: $1.count)]) + $1.prefix(255) }
    }
    private init?(packed d: Data) {
        var b = Array(d)[...], parts: [Data] = []; guard b.popFirst() == 1 else { return nil }
        while let n = b.popFirst() { guard b.count >= Int(n) else { return nil }; parts.append(Data(b.prefix(Int(n)))); b = b.dropFirst(Int(n)) }
        guard parts.count == 7, parts[0].count == 32, parts[1].count == 16, parts[4].count == 2, let a = try? P256.Signing.PublicKey(compressedRepresentation: parts[2]), let u = try? P256.Signing.PublicKey(compressedRepresentation: parts[3]) else { return nil }
        let port = UInt16(parts[4][0]) << 8 | UInt16(parts[4][1]), hosts = String(decoding: parts[6], as: UTF8.self).split(separator: ",").map(String.init)
        self.init(name: String(decoding: parts[5], as: UTF8.self), id: parts[0], secret: parts[1], hosts: port == 0 ? nil : hosts, port: port == 0 ? nil : port, approve: a.x963Representation, unlock: u.x963Representation)
    } }
/// What the iPhone tells a TV it just added. Only someone who saw the TV's code can make the proof.
public struct TVTold: Codable { public var mac: Paired, proof: Data; public init(mac: Paired, proof: Data) { self.mac = mac; self.proof = proof } }
public enum LinkCode {
    public static func text<T: Encodable>(_ c: T, _ kind: String) -> String { let e = JSONEncoder(); e.outputFormatting = .sortedKeys; return "videovault:\(kind):" + ((try? e.encode(c)) ?? Data()).base64EncodedString() }   // sorted, so the code looks the same each time it's drawn
    public static func read<T: Decodable>(_ s: String, _ kind: String) -> T? { s.hasPrefix("videovault:\(kind):") ? Data(base64Encoded: String(s.dropFirst(12 + kind.count))).flatMap { try? JSONDecoder().decode(T.self, from: $0) } : nil }
}

public struct Hello: Codable, Sendable { public var state: String, hosts: [String]; public init(state: String, hosts: [String]) { self.state = state; self.hosts = hosts } }
/// `tv` is an Apple TV that typed the code. It has no protected keys: `approve` is the word "tv" and `unlock` is empty, so the proof covers that too.
public struct PhonePairing: Codable { public var name: String, approve: Data, unlock: Data, proof: Data, tv: Bool?
    public init(name: String, approve: Data, unlock: Data, proof: Data, tv: Bool? = nil) { self.name = name; self.approve = approve; self.unlock = unlock; self.proof = proof; self.tv = tv } }
public struct TVPairing: Codable { public var code: TVCode, signature: Data; public init(code: TVCode, signature: Data) { self.code = code; self.signature = signature } }
/// A second key of an iPhone or iPad that also works after its passcode. It can add devices and nothing else. The key behind Face ID vouches for it.
public struct AdderKey: Codable { public var key: Data, signature: Data; public init(key: Data, signature: Data) { self.key = key; self.signature = signature } }
public struct TVClaim: Codable { public var proof: Data, port: UInt16, hosts: [String]; public init(proof: Data, port: UInt16, hosts: [String]) { self.proof = proof; self.port = port; self.hosts = hosts } }
/// `pin` says whether a PIN would work now, so a TV offers one only then.
public struct UnlockTicket: Codable, Sendable { public var id: UUID, pin: Bool?; public init(id: UUID, pin: Bool? = nil) { self.id = id; self.pin = pin } }
public struct UnlockResult: Codable, Sendable { public var token: String?, denied = false; public init(token: String? = nil, denied: Bool = false) { self.token = token; self.denied = denied } }
public struct Waiting: Codable, Sendable {
    /// `mac` is set when another Mac asks, and nil from an older VideoVault.
    public struct Ask: Codable, Identifiable, Hashable, Sendable { public var id: UUID, name: String, device: Data, at: Date, mac: Bool?; public init(id: UUID, name: String, device: Data, at: Date, mac: Bool? = nil) { self.id = id; self.name = name; self.device = device; self.at = at; self.mac = mac } }
    /// Set while the library on the Mac is locked: what this iPhone needs to open its copy of the key.
    public var library: UUID?, ephemeral: Data?, asks: [Ask], changes: [DeviceChange]?
    public init(library: UUID?, ephemeral: Data?, asks: [Ask], changes: [DeviceChange]? = nil) { self.library = library; self.ephemeral = ephemeral; self.asks = asks; self.changes = changes }
}
/// A paired device, as another one sees it.
public struct DeviceInfo: Codable, Hashable, Identifiable, Sendable { public var id: Data, name: String, symbol: String, added: Date, connected: Bool
    public init(id: Data, name: String, symbol: String, added: Date, connected: Bool) { self.id = id; self.name = name; self.symbol = symbol; self.added = added; self.connected = connected } }
/// A new name for a paired device, sent within a session.
public struct DeviceName: Codable, Sendable { public var device: Data, name: String; public init(device: Data, name: String) { self.device = device; self.name = name } }
/// A code a paired device shows, so a new one can join.
public struct Invite: Codable, Equatable, Sendable { public var code: String, typed: String; public init(code: String, typed: String) { self.code = code; self.typed = typed } }
/// How an invitation is going: still on screen, or used by `device`, which shows the same number.
public struct InviteState: Codable, Equatable, Sendable { public var isOn: Bool, device: Data?, name: String?, check: String?
    public init(isOn: Bool, device: Data? = nil, name: String? = nil, check: String? = nil) { self.isOn = isOn; self.device = device; self.name = name; self.check = check } }
/// Adding the device that used the code, or removing one. `elsewhere` asks for the yes on another iPhone or iPad.
public struct ChangeRequest: Codable, Sendable { public var device: Data, add: Bool, elsewhere: Bool; public init(device: Data, add: Bool, elsewhere: Bool) { self.device = device; self.add = add; self.elsewhere = elsewhere } }
public struct DeviceChange: Codable, Hashable, Identifiable, Sendable { public var id: UUID, device: Data, add: Bool, name: String, check: String?, by: Data, byName: String
    public init(id: UUID, device: Data, add: Bool, name: String, check: String?, by: Data, byName: String) { self.id = id; self.device = device; self.add = add; self.name = name; self.check = check; self.by = by; self.byName = byName } }
public struct ChangeAnswer: Codable, Sendable { public var id: UUID, allow: Bool, signature: Data; public init(id: UUID, allow: Bool, signature: Data) { self.id = id; self.allow = allow; self.signature = signature } }
/// Nil while nobody has answered.
public struct ChangeResult: Codable, Sendable { public var allowed: Bool?; public init(allowed: Bool? = nil) { self.allowed = allowed } }
public struct Approval: Codable { public var id: UUID, allow: Bool, signature: Data, wrap: Data?; public init(id: UUID, allow: Bool, signature: Data, wrap: Data?) { self.id = id; self.allow = allow; self.signature = signature; self.wrap = wrap } }
/// New protected keys for a device that is already let in, sent within its session.
public struct NewKeys: Codable { public var approve: Data, unlock: Data; public init(approve: Data, unlock: Data) { self.approve = approve; self.unlock = unlock } }
public struct PINEntry: Codable { public var pin: String; public init(pin: String) { self.pin = pin } }

public enum LinkProof {
    public static func adder(host: Data, device: Data, key: Data) -> Data { Data("videovault-adder|\(host.base64EncodedString())|\(device.base64EncodedString())|\(key.base64EncodedString())".utf8) }
    /// What a protected key signs to add or remove a device. It names the device, so the yes counts for no other.
    public static func change(host: Data, _ c: DeviceChange, allow: Bool) -> Data { Data("videovault-change|\(host.base64EncodedString())|\(c.by.base64EncodedString())|\(c.id.uuidString)|\(c.add ? "add" : "remove")|\(c.device.base64EncodedString())|\(allow)".utf8) }
    static func mac(_ secret: Data, _ label: String, _ parts: [Data]) -> Data { Data(HMAC<SHA256>.authenticationCode(for: parts.reduce(Data(label.utf8)) { $0 + withUnsafeBytes(of: UInt32(clamping: $1.count).bigEndian) { Data($0) } + $1 }, using: SymmetricKey(data: secret))) }
    /// The iPhone proves it saw the Mac's code, and ties its own keys to that.
    public static func phone(_ secret: Data, host: Data, device: Data, approve: Data, unlock: Data) -> Data { mac(secret, "phone", [host, device, approve, unlock]) }
    /// Six digits shown on the Mac and the iPhone. They only match when the Mac is talking to that very iPhone, not to someone who photographed the code.
    public static func check(_ secret: Data, host: Data, device: Data, approve: Data, unlock: Data) -> String { let n = mac(secret, "check", [host, device, approve, unlock]).prefix(8).reduce(UInt64(0)) { $0 << 8 | UInt64($1) } % 1_000_000, s = String(format: "%06d", Int(n)); return s.prefix(3) + " " + s.suffix(3) }
    /// The Mac proves to a TV that the iPhone passed on the TV's code.
    public static func host(_ secret: Data, host: Data, tv: Data) -> Data { mac(secret, "host", [host, tv]) }
    public static func told(_ secret: Data, _ p: Paired, tv: Data) -> Data { mac(secret, "told", [p.host, tv, Data("\(p.port)".utf8)] + p.hosts.map { Data($0.utf8) }) }
    public static func matches(_ a: Data, _ b: Data) -> Bool { a.count == b.count && zip(a, b).reduce(0) { $0 | ($1.0 ^ $1.1) } == 0 }

    public static func approval(host: Data, tv: Data, request: UUID, allow: Bool) -> Data { Data("videovault-unlock|\(host.base64EncodedString())|\(tv.base64EncodedString())|\(request.uuidString)|\(allow)".utf8) }
    /// For a device with keys of its own, the yes counts for those keys too.
    public static func adding(host: Data, tv: TVCode) -> Data {
        if !tv.isTV { return Data("videovault-add-device|\(host.base64EncodedString())|\(tv.id.base64EncodedString())|\((tv.approve ?? Data()).base64EncodedString())|\((tv.unlock ?? Data()).base64EncodedString())|".utf8) + linkDigest(tv.secret) + Data(tv.name.utf8) }
        return Data("videovault-add|\(host.base64EncodedString())|\(tv.id.base64EncodedString())|".utf8) + linkDigest(tv.secret) + Data(tv.name.utf8)
    }
    /// The key that locks this iPhone's copy of the library key. Only the iPhone's protected key can work it out again.
    public static func wrap(_ s: SharedSecret, library: UUID) -> SymmetricKey { s.hkdfDerivedSymmetricKey(using: SHA256.self, salt: Data(library.uuidString.utf8), sharedInfo: Data("VideoVault iPhone".utf8), outputByteCount: 32) }
}

// MARK: The library as a device sees it

public struct RemoteTrack: Codable, Hashable, Sendable { public var name: String, language: String, forced: Bool, isDefault: Bool; public init(name: String, language: String, forced: Bool, isDefault: Bool) { self.name = name; self.language = language; self.forced = forced; self.isDefault = isDefault } }
public struct RemoteChapter: Codable, Hashable, Sendable { public var start: Double, title: String; public init(start: Double, title: String) { self.start = start; self.title = title } }
public struct RemoteVideo: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID, title: String, duration: Double, rating: Int, played: Bool, position: Double?, available: Bool, added: Date
    /// Changes when the picture or clip does.
    public var poster: UUID?, clip: UUID?, playsClip: Bool?
    /// Played to the end. An older Mac doesn't say.
    public var finished: Bool?
    public var summary: String, hdr: Bool, height: Int, fps: Double, tags: [String], subtitles: [RemoteTrack], chapters: [RemoteChapter]
    public init(id: UUID, title: String, duration: Double, rating: Int, played: Bool, position: Double?, available: Bool, added: Date, poster: UUID?, clip: UUID?, playsClip: Bool?, summary: String, hdr: Bool, height: Int, fps: Double, tags: [String], subtitles: [RemoteTrack], chapters: [RemoteChapter]) {
        self.id = id; self.title = title; self.duration = duration; self.rating = rating; self.played = played; self.position = position; self.available = available; self.added = added; self.poster = poster; self.clip = clip; self.playsClip = playsClip
        self.summary = summary; self.hdr = hdr; self.height = height; self.fps = fps; self.tags = tags; self.subtitles = subtitles; self.chapters = chapters
    }
}
public struct RemoteList: Codable, Identifiable, Hashable, Sendable { public var id: String, name: String, symbol: String, videos: [UUID]; public init(id: String, name: String, symbol: String, videos: [UUID]) { self.id = id; self.name = name; self.symbol = symbol; self.videos = videos } }
public struct RemoteLibrary: Codable, Sendable { public var version: String, playClips: Bool, videos: [RemoteVideo], lists: [RemoteList]
    public init(version: String, playClips: Bool, videos: [RemoteVideo], lists: [RemoteList]) { self.version = version; self.playClips = playClips; self.videos = videos; self.lists = lists } }
public struct RateChange: Codable, Sendable { public var video: UUID, rating: Int; public init(video: UUID, rating: Int) { self.video = video; self.rating = rating } }
/// Makes the picture at a moment the one shown in the library, or starts the clip there. `random` leaves the moment to
/// the Mac, which skips black pictures; one from before 0.1.8 uses `at`.
public struct PictureChange: Codable, Sendable { public var video: UUID, at: Double, clip: Bool, random: Bool?; public init(video: UUID, at: Double, clip: Bool, random: Bool? = nil) { self.video = video; self.at = at; self.clip = clip; self.random = random } }
public struct PlayReport: Codable, Sendable { public var video: UUID, play: UUID, started: Date, seconds: Double, position: Double
    public init(video: UUID, play: UUID, started: Date, seconds: Double, position: Double) { self.video = video; self.play = play; self.started = started; self.seconds = seconds; self.position = position } }
public struct RemoteCaption: Codable, Sendable {
    public struct Run: Codable, Sendable { public var text: String, bold: Bool, italic: Bool, underline: Bool; public init(text: String, bold: Bool, italic: Bool, underline: Bool) { self.text = text; self.bold = bold; self.italic = italic; self.underline = underline } }
    public var start: Double, end: Double, runs: [Run], align: Int, x: Double?, y: Double?
    /// A picture subtitle: its number, and where it goes as parts of the picture's size.
    public var image: Int?, frame: [Double]?
    public init(start: Double, end: Double, runs: [Run], align: Int, x: Double?, y: Double?, image: Int?, frame: [Double]?) { self.start = start; self.end = end; self.runs = runs; self.align = align; self.x = x; self.y = y; self.image = image; self.frame = frame }
}
public enum Quality: String, Codable, CaseIterable, Sendable { case automatic = "auto", original = "orig", high = "1080", medium = "720", low = "480", least = "360"
    public var name: String { switch self { case .automatic: "Automatic"; case .original: "Original"; case .high: "1080p"; case .medium: "720p"; case .low: "480p"; case .least: "360p" } } }
/// The part of a video's address that says which versions to offer: the quality, the speed the device measured in kbps, and the tallest picture Automatic may use.
public struct StreamChoice: Sendable, Equatable {
    public var quality: Quality, speed: Int?, limit: Int
    public init(_ q: Quality, speed: Int? = nil, limit: Int = 0) { quality = q; self.speed = speed; self.limit = limit }
    public init?(_ s: String) {
        let p = s.split(separator: "@", omittingEmptySubsequences: false); guard let q = Quality(rawValue: String(p[0])), p.count == 1 || p.count == 3 else { return nil }; quality = q; speed = nil; limit = 0
        if p.count == 3 { guard let a = Int(p[1]), let b = Int(p[2]), (0...100_000_000).contains(a), (0...10_000).contains(b) else { return nil }; speed = a > 0 ? a : nil; limit = b }
    }
    public var path: String { speed == nil && limit == 0 ? quality.rawValue : "\(quality.rawValue)@\(speed ?? 0)@\(limit)" }
}
