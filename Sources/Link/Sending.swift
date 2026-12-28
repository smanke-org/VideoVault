import CryptoKit
import Foundation

/// What counts as a video file, and how one is recognized again.
public enum VideoFiles {
    public static let extensions: Set<String> = ["mkv", "mp4", "m4v", "mov", "avi", "wmv", "asf", "ts", "m2ts", "mts", "mpg", "mpeg", "vob", "webm", "flv", "f4v", "3gp", "3g2", "ogv", "ogm", "divx", "mxf", "rm", "rmvb", "mk3d", "m2v", "dv", "wtv", "nut", "y4m"]
    /// Files as they are, and every video inside folders, in the order Finder shows them.
    public static func expand(_ urls: [URL]) -> [URL] {
        var out: [URL] = []
        for u in urls {
            var dir: ObjCBool = false; guard FileManager.default.fileExists(atPath: u.path, isDirectory: &dir) else { continue }
            if !dir.boolValue { out.append(u); continue }
            let e = FileManager.default.enumerator(at: u, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles, .skipsPackageDescendants])
            while let f = e?.nextObject() as? URL { if extensions.contains(f.pathExtension.lowercased()), (try? f.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true { out.append(f) } }
        }
        return out.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }
    /// Enough of the file to recognize it without reading all of it. `read` gives up to so many bytes from a place in it.
    public static func fingerprint(size: Int, _ read: (Int, Int) throws -> Data) throws -> Data {
        let part = 262_144; var h = SHA256(); withUnsafeBytes(of: UInt64(size).littleEndian) { h.update(bufferPointer: $0) }
        for i in 0..<16 { let at = max(0, size - part) / 15 * i; var d = Data(); while d.count < part { let x = try read(at + d.count, part - d.count); if x.isEmpty { break }; d.append(x) }; h.update(data: d) }
        return Data(h.finalize())
    }
}
/// A Mac offers a video to the one that holds the library.
public struct SendStart: Codable, Sendable {
    public var name: String, size: Int, changed: Date, fingerprint: Data, batch: UUID, again: Bool
    public init(name: String, size: Int, changed: Date, fingerprint: Data, batch: UUID, again: Bool) { self.name = name; self.size = size; self.changed = changed; self.fingerprint = fingerprint; self.batch = batch; self.again = again }
}
public struct SendState: Codable, Sendable {
    public enum Phase: String, Codable, Sendable { case receiving, waiting, copying, verifying, done, duplicate, failed, cancelled }
    /// `have` is how much has arrived, so a transfer goes on from there.
    public var id: UUID, have = 0, phase = Phase.receiving, progress = 0.0, message: String?
    public init(id: UUID, have: Int = 0, phase: Phase = .receiving, progress: Double = 0, message: String? = nil) { self.id = id; self.have = have; self.phase = phase; self.progress = progress; self.message = message }
    public static let piece = 4 << 20
    /// The answer for a transfer that isn't there anymore.
    public static let ended = "That transfer has ended. Send the video again."
}
