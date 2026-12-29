import CryptoKit
import Foundation

public struct Track: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable { case video, audio, subtitle, font }
    public var kind: Kind, codec: String, profile: String, language: String, title: String
    public var width: Int, height: Int, channels: Int, sampleRate: Int, bitDepth: Int, hdr: Int, dolbyVision: Int, fps: Double
    public var isDefault: Bool, isForced: Bool
    /// False for the rare subtitle format that can't be stored; the app says so.
    public var stored: Bool
}
public struct Chapter: Codable, Hashable, Sendable { public var start: Double, end: Double, title: String }

public protocol HasDefault { init() }
extension Bool: HasDefault {}
extension Int: HasDefault {}
extension Array: HasDefault {}
/// A field added after the first version: missing in an older library file, it starts empty instead of failing to open.
@propertyWrapper public struct Added<T: Codable & Hashable & Sendable & HasDefault>: Codable, Hashable, Sendable {
    public var wrappedValue: T
    public init(wrappedValue: T) { self.wrappedValue = wrappedValue }
    public init(from d: Decoder) throws { wrappedValue = try d.singleValueContainer().decode(T.self) }
    public func encode(to e: Encoder) throws { var c = e.singleValueContainer(); try c.encode(wrappedValue) }
}
extension KeyedDecodingContainer {
    func decode<T>(_ t: Added<T>.Type, forKey k: Key) throws -> Added<T> { try decodeIfPresent(t, forKey: k) ?? Added(wrappedValue: T()) }
}

/// One sitting with a video.
public struct Play: Codable, Hashable, Identifiable, Sendable {
    public var id = UUID(), date = Date(), device: String, seconds: Double = 0
    public init(device: String) { self.device = device }
}
public enum ArtKind: String, Codable, Hashable, Sendable { case image, clip }

public struct Video: Codable, Hashable, Identifiable, Sendable {
    public enum Container: String, Codable, Sendable { case mp4, mov, mkv }
    public var id: UUID, title: String, originalName: String, added: Date, batch: UUID, location: UUID
    public var container: Container, duration: Double, rating: Int = 0
    public var main: StoredFile, companion: StoredFile?, index: StoredFile
    public var tracks: [Track], chapters: [Chapter]
    var fingerprint: Data
    public var poster: StoredFile?, clip: StoredFile?, art: ArtKind?, posterTime: Double?, clipStart: Double?
    /// Set when no picture could be made, so the app doesn't try again each time.
    @Added public var artFailed = false
    /// Which way of making pictures failed, so a better one gets its try.
    @Added var artFailedBy = 0
    public var needsArt: Bool { poster == nil && !(artFailed && artFailedBy >= Artwork.way) }
    /// Sound converted ahead of time for devices; the original stays in `main`.
    public var sound: StoredFile?
    @Added public var wantsSound = false
    @Added public var soundFailed = false
    @Added public var played = false
    /// Played to the end at least once. Missing on videos from before this was recorded.
    public var finished: Bool?
    /// Played to the end and not started again. For older history: watched, with no place to resume.
    public var isFinished: Bool { position == nil && (finished ?? played) }
    @Added public var plays: [Play] = []
    @Added public var tags: [String] = []
    /// Where to resume; nil means the beginning.
    public var position: Double?
    public var files: [StoredFile] { [main, companion, index, poster, clip, sound].compactMap { $0 } }
    public var lastPlayed: Date? { plays.map(\.date).max() }
    public var sizeOnDisk: Int { files.reduce(0) { $0 + $1.sizeOnDisk } }
}

public struct Location: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID, name: String, path: String, bookmark: Data?
}

public struct Backup: Codable, Hashable, Sendable { public var place: Location, last: Date? }

struct Catalog: Codable { var created = Date(), videos: [Video] = [], locations: [Location] = [], lastBatch: UUID?, backup: Backup?
    @Added var devices: [Device] = []
    var hostKey: Data?, pin: String?
}

/// The readable part of a library file: how to unlock it, and which Mac owns it. No names, titles or counts.
struct Header: Codable, Equatable {
    var format = 1
    var library: UUID, epoch: Int, generation: Int, host: UUID, slots: [Slot]
}

/// A library file is a header followed by the catalog, sealed as one piece. The header is authenticated with it.
enum LibraryFile {
    static let magic = Data("VVLIB1\n".utf8), name = "library.vvault"

    static func catalogKey(_ k: SymmetricKey) -> SymmetricKey { HKDF<SHA256>.deriveKey(inputKeyMaterial: k, info: Data("VideoVault catalog".utf8), outputByteCount: 32) }

    static func encode(_ h: Header, _ c: Catalog, key: SymmetricKey) throws -> Data {
        let e = JSONEncoder(); e.outputFormatting = .sortedKeys
        let head = try e.encode(h), body = try (e.encode(c) as NSData).compressed(using: .lzfse) as Data
        var out = magic; withUnsafeBytes(of: UInt32(head.count).bigEndian) { out.append(contentsOf: $0) }; out.append(head)
        out.append(try AES.GCM.seal(body, using: catalogKey(key), authenticating: out).combined!)
        return out
    }
    private static func split(_ d: Data) throws -> (Header, Int) {
        guard d.count > magic.count + 4, d.prefix(magic.count) == magic else { throw VaultError.damaged("The library file") }
        let n = d.subdata(in: magic.count..<magic.count + 4).reduce(0) { $0 << 8 | Int($1) }, end = magic.count + 4 + n
        guard n < 65_536, d.count >= end, let h = try? JSONDecoder().decode(Header.self, from: d.subdata(in: magic.count + 4..<end)) else { throw VaultError.damaged("The library file") }
        guard h.format == 1 else { throw VaultError.io("This library was made by a newer version of VideoVault. Update the app to open it.") }
        return (h, end)
    }
    static func header(_ url: URL) throws -> Header {
        let f = try FileHandle(forReadingFrom: url); defer { try? f.close() }
        return try split(f.read(upToCount: 70_000) ?? Data()).0
    }
    static func decode(_ d: Data, key: SymmetricKey) throws -> (Header, Catalog) {
        let (h, end) = try split(d)
        guard let box = try? AES.GCM.SealedBox(combined: d.subdata(in: end..<d.count)), let body = try? AES.GCM.open(box, using: catalogKey(key), authenticating: d.subdata(in: 0..<end)),
              let plain = try? (body as NSData).decompressed(using: .lzfse) as Data else { throw VaultError.damaged("The library file") }
        return (h, try JSONDecoder().decode(Catalog.self, from: plain))
    }
    /// Replaces the file in one step, so a crash or lost connection leaves the old or the new one, never half.
    static func write(_ d: Data, to url: URL) throws {
        let tmp = url.deletingLastPathComponent().appending(path: ".\(url.lastPathComponent).\(UUID().uuidString.prefix(8))")
        let fd = Darwin.open(tmp.path, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, 0o600); if fd < 0 { throw posix("The library could not be saved") }
        do {
            var done = 0; while done < d.count { let n = d.withUnsafeBytes { Darwin.write(fd, $0.baseAddress! + done, d.count - done) }; if n < 0 { if errno == EINTR { continue }; throw posix("The library could not be saved") }; done += n }
            try flush(fd); close(fd)
        } catch { close(fd); unlink(tmp.path); throw error }
        if rename(tmp.path, url.path) != 0 { let e = posix("The library could not be saved"); unlink(tmp.path); throw e }
    }
}
