import CryptoKit
import Foundation

/// Chunked AES-256-GCM. The nonce is the chunk index, which is safe because every file has its own random key and each
/// chunk is sealed exactly once. The file's ID and the index are authenticated, so chunks can't be moved or swapped,
/// and the length is kept in the encrypted catalog, so a shortened file is noticed.
public let chunkSize = 1 << 20
let tagSize = 16

/// Where one encrypted file is and what opens it. Lives only in the encrypted catalog.
public struct StoredFile: Codable, Hashable, Sendable {
    public var id: UUID, key: Data, length: Int
    public var fileName: String { id.uuidString.lowercased() + ".vv" }
    public var sizeOnDisk: Int { Self.sizeOnDisk(length) }
    static func sizeOnDisk(_ length: Int) -> Int { length + ((length + chunkSize - 1) / chunkSize) * tagSize }
}

private func nonce(_ i: Int) -> AES.GCM.Nonce {
    var b = [UInt8](repeating: 0, count: 12)
    withUnsafeBytes(of: UInt64(i).bigEndian) { b.replaceSubrange(4..<12, with: $0) }
    return try! AES.GCM.Nonce(data: b)
}
private func aad(_ id: UUID, _ i: Int) -> Data { Data("\(id.uuidString):\(i)".utf8) }

func posix(_ what: String) -> VaultError { .io("\(what): \(String(cString: strerror(errno)))") }

/// Pushes data to the disk itself; network drives only offer the ordinary kind.
func flush(_ fd: Int32) throws { if fcntl(fd, F_FULLFSYNC) != 0, fsync(fd) != 0 { throw posix("The copy could not be saved") } }

/// Takes the output of a media writer, which goes back to patch its first bytes. The first `headChunks` stay in memory
/// until the end, so nothing unencrypted ever reaches the disk.
final class VaultWriter {
    private var fd: Int32; let key = SymmetricKey(size: .bits256), id = UUID(), head: Int
    private var first = Data(), cur = Data(), curIndex: Int
    private(set) var pos = 0, length = 0
    init(url: URL, headChunks: Int = 1) throws {
        fd = Darwin.open(url.path, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, 0o600); head = headChunks; curIndex = headChunks - 1
        if fd < 0 { throw posix("The copy could not be created") }
    }
    deinit { if fd >= 0 { close(fd) } }
    private func seal(_ d: Data, _ i: Int) throws {
        let b = try AES.GCM.seal(d, using: key, nonce: nonce(i), authenticating: aad(id, i)); var out = b.ciphertext; out.append(b.tag)
        var done = 0; let base = i * (chunkSize + tagSize)
        while done < out.count {
            let n = out.withUnsafeBytes { pwrite(fd, $0.baseAddress! + done, out.count - done, off_t(base + done)) }
            if n < 0 { if errno == EINTR { continue }; throw posix("The copy could not be written") }
            done += n
        }
    }
    func write(_ p: UnsafeRawBufferPointer) throws {
        var off = 0
        while off < p.count {
            let i = pos / chunkSize, o = pos % chunkSize
            if i < head {
                let n = min(head * chunkSize - pos, p.count - off)
                if first.count < pos + n { first.append(Data(count: pos + n - first.count)) }
                first.replaceSubrange(pos..<(pos + n), with: p[off..<(off + n)]); pos += n; off += n
            } else {
                if i != curIndex || o != cur.count {
                    guard i == curIndex + 1, o == 0, curIndex < head || cur.count == chunkSize else { throw VaultError.io("This file is laid out in a way VideoVault can't store yet.") }
                    if curIndex >= head { try seal(cur, curIndex) }
                    cur.removeAll(keepingCapacity: true); curIndex = i
                }
                let n = min(chunkSize - o, p.count - off); cur.append(contentsOf: p[off..<(off + n)]); pos += n; off += n
            }
            length = max(length, pos)
        }
    }
    func seek(_ to: Int) { pos = to }
    func finish() throws -> StoredFile {
        if curIndex >= head { try seal(cur, curIndex) }
        var i = 0; while i * chunkSize < first.count { try seal(first.subdata(in: i * chunkSize..<min(first.count, (i + 1) * chunkSize)), i); i += 1 }
        try flush(fd); close(fd); fd = -1
        return StoredFile(id: id, key: key.data, length: length)
    }
}

public final class VaultReader: @unchecked Sendable {
    let fd: Int32, key: SymmetricKey, id: UUID
    public let length: Int
    private let state = NSCondition(); private var cache: [Int: Data] = [:], order: [Int] = [], loading: Set<Int> = [], planned: Set<Int> = [], at = 0
    private let ahead: Int, helpers = OperationQueue()
    /// `fromDisk` drops what the Mac still has in memory, so a check reads what is really stored.
    /// `ahead` reads that many chunks before they are asked for, which is what makes a network drive play smoothly.
    public init(url: URL, file: StoredFile, fromDisk: Bool = false, ahead: Int = 0) throws {
        self.ahead = ahead; helpers.maxConcurrentOperationCount = 4; helpers.qualityOfService = .userInitiated
        fd = Darwin.open(url.path, O_RDONLY | O_CLOEXEC); key = SymmetricKey(data: file.key); id = file.id; length = file.length
        if fd < 0 { throw posix("The video could not be opened") }
        if fromDisk {
            _ = fcntl(fd, F_NOCACHE, 1); let n = file.sizeOnDisk
            if n > 0, let m = mmap(nil, n, PROT_READ, MAP_SHARED, fd, 0), m != MAP_FAILED { msync(m, n, MS_INVALIDATE); munmap(m, n) }
        }
    }
    /// A small file that's already decrypted in memory.
    init(memory d: Data) throws { fd = -1; key = SymmetricKey(size: .bits256); id = UUID(); length = d.count; ahead = 0; whole = d }
    private var whole: Data?
    deinit { if fd >= 0 { close(fd) } }
    public func chunk(_ i: Int) throws -> Data {
        if let whole { return whole.subdata(in: i * chunkSize..<min(length, (i + 1) * chunkSize)) }
        state.lock(); at = i; plan(after: i)
        while loading.contains(i) { state.wait() }
        if let d = cache[i] { state.unlock(); return d }
        loading.insert(i); state.unlock()
        return try load(i)
    }
    /// Called with the lock held.
    private func plan(after i: Int) {
        guard ahead > 0 else { return }
        for n in i + 1..<i + 1 + ahead where n * chunkSize < length && cache[n] == nil && !loading.contains(n) && !planned.contains(n) {
            planned.insert(n)
            helpers.addOperation { [weak self] in
                guard let self else { return }; self.state.lock(); self.planned.remove(n)
                // A jump elsewhere in the video makes earlier plans pointless.
                guard self.cache[n] == nil, !self.loading.contains(n), n > self.at, n <= self.at + self.ahead else { self.state.unlock(); return }
                self.loading.insert(n); self.state.unlock(); _ = try? self.load(n)
            }
        }
    }
    private func load(_ i: Int) throws -> Data {
        var got: Data?; defer { state.lock(); loading.remove(i); if let got { cache[i] = got; order.append(i); if order.count > 16 + ahead * 2 { cache[order.removeFirst()] = nil } }; state.broadcast(); state.unlock() }
        let plain = min(chunkSize, length - i * chunkSize); var buf = Data(count: plain + tagSize), done = 0
        while done < buf.count {
            let left = buf.count - done, n = buf.withUnsafeMutableBytes { pread(fd, $0.baseAddress! + done, left, off_t(i * (chunkSize + tagSize) + done)) }
            if n < 0 { if errno == EINTR { continue }; throw posix("The video could not be read") }
            if n == 0 { throw VaultError.damaged("The stored video") }
            done += n
        }
        guard let box = try? AES.GCM.SealedBox(nonce: nonce(i), ciphertext: buf.prefix(plain), tag: buf.suffix(tagSize)),
              let d = try? AES.GCM.open(box, using: key, authenticating: aad(id, i)) else { throw VaultError.damaged("The stored video") }
        got = d; return d
    }
    /// Reads up to the end of one chunk; empty at the end of the file.
    public func read(at off: Int, max n: Int) throws -> Data {
        if off >= length || off < 0 { return Data() }
        let c = try chunk(off / chunkSize), o = off % chunkSize
        return c.subdata(in: o..<min(c.count, o + n))
    }
}
