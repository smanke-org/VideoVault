import Foundation
import CryptoKit

/// Chunked AES-256-GCM. Nonce = chunk index, which is safe because every video has its own key and each chunk is
/// sealed exactly once. The index and the video ID are authenticated, so chunks can't be moved or swapped.
public let chunkSize = 1 << 20
let tagSize = 16
public enum VaultError: Error { case tampered(Int), io, rewind }

func nonce(_ i: Int) -> AES.GCM.Nonce {
    var b = [UInt8](repeating: 0, count: 12)
    withUnsafeBytes(of: UInt64(i).bigEndian) { b.replaceSubrange(4..<12, with: $0) }
    return try! AES.GCM.Nonce(data: b)
}
func aad(_ id: UUID, _ i: Int) -> Data { Data("\(id.uuidString):\(i)".utf8) }

/// Takes the output of an MP4 writer. The writer goes back to patch its first bytes, so chunk 0 stays in memory
/// until the end. Nothing unencrypted reaches the disk.
public final class VaultWriter {
    let fd: Int32, key: SymmetricKey, id: UUID
    var first = Data(), cur = Data(), curIndex = 0
    public private(set) var pos = 0, length = 0
    public init(url: URL, key: SymmetricKey, id: UUID) throws {
        fd = open(url.path, O_CREAT | O_TRUNC | O_WRONLY, 0o600); self.key = key; self.id = id
        if fd < 0 { throw VaultError.io }
    }
    func seal(_ d: Data, _ i: Int) throws {
        let b = try AES.GCM.seal(d, using: key, nonce: nonce(i), authenticating: aad(id, i))
        let out = b.ciphertext + b.tag
        let n = out.withUnsafeBytes { pwrite(fd, $0.baseAddress, out.count, off_t(i * (chunkSize + tagSize))) }
        if n != out.count { throw VaultError.io }
    }
    public func write(_ p: UnsafeRawBufferPointer) throws {
        var off = 0
        while off < p.count {
            let i = pos / chunkSize, o = pos % chunkSize, n = min(chunkSize - o, p.count - off)
            let part = p[off..<(off + n)]
            if i == 0 {
                if first.count < o + n { first.append(Data(count: o + n - first.count)) }
                first.replaceSubrange(o..<(o + n), with: part)
            } else {
                if i != curIndex || o != cur.count { 
                    guard i == curIndex + 1, o == 0 else { throw VaultError.rewind }
                    if curIndex > 0 { try seal(cur, curIndex) }
                    cur.removeAll(keepingCapacity: true); curIndex = i
                }
                cur.append(contentsOf: part)
            }
            pos += n; off += n; length = max(length, pos)
        }
    }
    public func seek(_ to: Int) { pos = to }
    /// Test only: seals chunk 0, then the chunks covering `d` at a far offset.
    public func writeSparse(_ d: Data, at: Int) throws {
        first.append(Data(count: chunkSize - first.count)); try seal(first, 0)
        var o = 0; while o < d.count { let p = at + o, i = p / chunkSize, lead = p % chunkSize, n = min(chunkSize - lead, d.count - o)
            try seal(Data(count: lead) + d.subdata(in: o..<(o + n)), i); o += n }
        fsync(fd); close(fd)
    }
    public func finish() throws {
        if curIndex > 0 { try seal(cur, curIndex) }
        try seal(first, 0); fsync(fd); close(fd)
    }
}

public final class VaultReader: @unchecked Sendable {
    let fd: Int32, key: SymmetricKey, id: UUID
    public let length: Int
    let lock = NSLock()
    var cache: [Int: Data] = [:], order: [Int] = []
    public init(url: URL, key: SymmetricKey, id: UUID, length: Int, noCache: Bool = false) throws {
        fd = open(url.path, O_RDONLY); self.key = key; self.id = id; self.length = length
        if fd < 0 { throw VaultError.io }
        if noCache { _ = fcntl(fd, F_NOCACHE, 1) }
    }
    deinit { close(fd) }
    public func chunk(_ i: Int) throws -> Data {
        if let d = lock.withLock({ cache[i] }) { return d }
        let plain = min(chunkSize, length - i * chunkSize)
        var buf = Data(count: plain + tagSize)
        let n = buf.withUnsafeMutableBytes { pread(fd, $0.baseAddress, plain + tagSize, off_t(i * (chunkSize + tagSize))) }
        guard n == plain + tagSize else { throw VaultError.io }
        let d: Data
        do {
            let box = try AES.GCM.SealedBox(nonce: nonce(i), ciphertext: buf.prefix(plain), tag: buf.suffix(tagSize))
            d = try AES.GCM.open(box, using: key, authenticating: aad(id, i))
        } catch { throw VaultError.tampered(i) }
        lock.withLock { cache[i] = d; order.append(i); if order.count > 16 { cache[order.removeFirst()] = nil } }
        return d
    }
    /// Reads up to the end of one chunk.
    public func read(at off: Int, max n: Int) throws -> Data {
        if off >= length { return Data() }
        let i = off / chunkSize, o = off % chunkSize
        let c = try chunk(i)
        return c.subdata(in: o..<min(c.count, o + n))
    }
}
