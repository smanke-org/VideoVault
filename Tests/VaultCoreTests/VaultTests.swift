import CMedia
import CryptoKit
import Foundation
import Testing
@testable import VaultCore

/// Sample videos come from Tools/make-fixtures.sh; VV_FIXTURES says where they are.
private let fixtures = URL(fileURLWithPath: ProcessInfo.processInfo.environment["VV_FIXTURES"] ?? "/nonexistent")
private let password = "correct horse battery", words = Passwords.newEmergencyWords()
private let fm = FileManager.default

@MainActor private struct Rig {
    let root = fm.temporaryDirectory.appending(path: "vvtest-\(UUID().uuidString)")
    init() throws { try fm.createDirectory(at: root, withIntermediateDirectories: true) }
    func mac(_ n: String) throws -> Library { let l = try Library(folder: root.appending(path: "mac-\(n)")); l.slotMemory = 65_536; l.slotPasses = 1; return l }
    func disk(_ n: String) throws -> URL { let u = root.appending(path: "disk-\(n)"); try fm.createDirectory(at: u, withIntermediateDirectories: true); return u }
    func done() { try? fm.removeItem(at: root) }
    func fresh(_ n: String = "A", disk d: String = "1") async throws -> Library { let l = try mac(n); try await l.create(password: password, emergency: words, firstLocation: disk(d)); return l }
}
@MainActor private func importing(_ l: Library, _ names: [String], to: Int = 0) async -> [ImportItem] {
    let q = ImportQueue(l); await q.add(names.map { fixtures.appending(path: $0) }, to: l.locations[to].id); await q.finish(); return q.items
}
private func plain(_ u: URL, _ f: StoredFile) throws -> Data { let r = try VaultReader(url: u, file: f, fromDisk: true); var d = Data(); while d.count < f.length { d.append(try r.read(at: d.count, max: chunkSize)) }; return d }
private func files(_ u: URL) -> [String] { ((try? fm.contentsOfDirectory(atPath: u.appending(path: "VideoVault").path)) ?? []).sorted() }

@Suite(.serialized) @MainActor struct VaultTests {
    // MARK: Passwords and keys

    @Test func argonMatchesKnownAnswer() throws {   // from `argon2`'s own test list: Argon2id v19, t=2, m=64 MiB, p=1
        let s = try #require(try? Slot.make("x", kind: .everyday, key: SymmetricKey(size: .bits256), library: UUID(), memory: 65_536, passes: 1)); #expect(s.sealed.count == 60)
        #expect(argon("password", "somesalt", 65_536, 2) == "09316115d5cf24ed5a15a31a3ba326e5cf32edc24702987c02b6566f61913cf7")
    }
    @Test func passwords() async throws {
        let r = try Rig(); defer { r.done() }; let l = try await r.fresh(); #expect(l.state == .open); l.lock(); #expect(l.state == .locked); #expect(l.videos.isEmpty && l.locations.isEmpty)
        await #expect(throws: VaultError.wrongPassword) { try await l.unlock(password: "correct horse batterz") }
        await #expect(throws: VaultError.wrongPassword) { try await l.unlock(password: words.joined(separator: " ")) }
        await #expect(throws: VaultError.wrongPassword) { try await l.unlock(emergency: password) }
        try await l.unlock(password: password)
        await #expect(throws: VaultError.wrongPassword) { try await l.changePassword(current: "nope nope nope", new: "a brand new password") }
        await #expect(throws: VaultError.weakPassword) { try await l.changePassword(current: password, new: "short") }
        try await l.changePassword(current: password, new: "a brand new password"); l.lock()
        await #expect(throws: VaultError.wrongPassword) { try await l.unlock(password: password) }
        try await l.unlock(password: "a brand new password"); #expect(l.state == .open)
    }
    private func parts(_ d: Data) throws -> (Header, Int) { let n = d[7..<11].reduce(0) { $0 << 8 | Int($1) }; return (try JSONDecoder().decode(Header.self, from: d.subdata(in: 11..<11 + n)), 11 + n) }
    private func forged(_ d: Data, _ f: (inout Header) -> Void) throws -> Data { var (h, end) = try parts(d); f(&h); let j = try JSONEncoder().encode(h); var o = LibraryFile.magic; withUnsafeBytes(of: UInt32(j.count).bigEndian) { o.append(contentsOf: $0) }; return o + j + d.subdata(in: end..<d.count) }
    @Test func aNewPasswordShutsOutOldCopies() async throws {
        let r = try Rig(); defer { r.done() }; let l = try await r.fresh(), u = try r.disk("1").appending(path: "VideoVault/library.vvault"), old = try Data(contentsOf: u), (h, _) = try parts(old), k = try h.slots.first { $0.kind == .everyday }!.open(password, library: h.library)
        _ = try LibraryFile.decode(old, key: k); try await l.changePassword(current: password, new: "a brand new password"); #expect(throws: (any Error).self) { try LibraryFile.decode(Data(contentsOf: u), key: k) }
        #expect(!fm.fileExists(atPath: r.root.appending(path: "mac-A/library.previous").path)); l.lock(); await l.settle()
        try await l.unlock(emergency: words.joined(separator: " ")); #expect(l.state == .needsNewPasswords); l.lock()   // the words weren't asked for, and still work
        let w = Passwords.newEmergencyWords(); try await l.unlock(password: "a brand new password"); try await l.changeEmergency(currentPassword: "a brand new password", words: w); l.lock()
        await #expect(throws: VaultError.wrongPassword) { try await l.unlock(emergency: words.joined(separator: " ")) }; try await l.unlock(emergency: w.joined(separator: " ")); l.lock(); try await l.unlock(password: "a brand new password"); #expect(l.state == .open)
    }
    @Test func aForgedFileCantTakeTheLibrary() async throws {
        let r = try Rig(); defer { r.done() }; let l = try await r.fresh(); _ = await importing(l, ["rec.ts"]); await l.syncNow(); let u = try r.disk("1").appending(path: "VideoVault/library.vvault"), good = try Data(contentsOf: u), id = l.locations[0].id
        for f: (inout Header) -> Void in [{ $0.epoch += 5 }, { $0.host = UUID() }, { $0.generation += 50 }] {
            let bad = try forged(good, f); try bad.write(to: u); await l.syncNow(); #expect(l.state == .open && l.videos.count == 1 && l.disputed == [id]); #expect(try Data(contentsOf: u) == bad); #expect(l.isAvailable(l.videos[0]))
            try await l.putBack(id); #expect(l.disputed.isEmpty && l.status[id] == .connected); _ = try LibraryFile.decode(Data(contentsOf: u), key: #require(l.openParts).1)
        }
        // The same numbers with other contents are noticed as well.
        var junk = good; junk[junk.count - 1] ^= 1; let now = try Data(contentsOf: r.root.appending(path: "mac-A/library.vvault")); junk = now; junk[junk.count - 1] ^= 1; try junk.write(to: u); await l.syncNow(); #expect(try Data(contentsOf: u) == now)
        l.handOver(); #expect(l.state == .open)
    }
    @Test func anOldCopyDoesntWin() async throws {
        let r = try Rig(); defer { r.done() }; let a = try await r.fresh(); let old = r.root.appending(path: "old"); try fm.copyItem(at: r.disk("1").appending(path: "VideoVault"), to: old); _ = await importing(a, ["rec.ts"]); a.lock(); await a.settle()
        let b = try r.mac("B"); await #expect(throws: (any Error).self) { try await b.takeOver(from: old, secret: password, emergency: false) }; #expect(b.state == .none); try await b.takeOver(from: r.disk("1"), secret: password, emergency: false); #expect(b.videos.count == 1)
    }
    /// The process that parses videos tries to open files, reach the network, start programs and look at this process.
    @Test func theReaderCantGetOut() throws {
        let u = fixtures.appending(path: "full.mkv"); #expect(fm.isReadableFile(atPath: u.path)); #expect(cm_reader_escapes(u.path) == 0)
    }
    /// A video that crashes the reader is a video that can't be read, and nothing more.
    /// An index bigger than one encrypted piece, which FFmpeg goes back into to fill in sizes.
    @Test(arguments: ["longindex.mp4", "longindex.mov", "longindex.avi"]) func longVideosImport(_ name: String) async throws {
        let r = try Rig(); defer { r.done() }; let l = try await r.fresh(), i = await importing(l, [name])
        #expect(i.count == 1 && i[0].phase == .done, "\(name): \(i.map(\.phase))"); #expect(l.videos.count == 1 && abs(l.videos[0].duration - 9010) < 30, "\(l.videos.first?.duration ?? 0)")
    }
    @Test func aCrashedReaderIsReplaced() async throws {
        let r = try Rig(); defer { r.done() }; let l = try await r.fresh(); #expect(await importing(l, ["movtext.mp4"]).allSatisfy { $0.phase == .done }); let v = l.videos[0], f = try VaultReader(url: l.url(v.main, in: v.location)!, file: v.main)
        let d = try TrackDecoder(f, .video); #expect(try d.picture() != nil)
        var kids = [pid_t](repeating: 0, count: 64); let n = proc_listchildpids(getpid(), &kids, Int32(MemoryLayout<pid_t>.size * 64)); #expect(n > 0); for k in kids.prefix(Int(n)) where k > 0 { kill(k, SIGKILL) }
        #expect(throws: VaultError.self) { while try d.picture() != nil {} }; #expect(throws: VaultError.self) { _ = try d.picture() }; #expect(throws: VaultError.self) { try d.seek(0) }
        #expect(try TrackDecoder(f, .video).picture() != nil)
    }
    @Test func playlistsInDisguiseAreRefused() async throws {
        let r = try Rig(); defer { r.done() }; let l = try await r.fresh(), p = r.root.appending(path: "trick.mkv"); try fm.copyItem(at: fixtures.appending(path: "rec.ts"), to: r.root.appending(path: "private.ts")); try "ffconcat version 1.0\nfile private.ts\n".write(to: p, atomically: true, encoding: .utf8)
        let q = ImportQueue(l); await q.add([p], to: l.locations[0].id); await q.finish(); #expect(l.videos.isEmpty); #expect(q.items.allSatisfy { if case .failed = $0.phase { true } else { false } })
    }
    @Test func emergencyReplacesEverything() async throws {
        let r = try Rig(); defer { r.done() }; let l = try await r.fresh(); let got = await importing(l, ["movtext.mp4"]); #expect(got.allSatisfy { $0.phase == .done })
        let old = try Data(contentsOf: r.disk("1").appending(path: "VideoVault/library.vvault")); l.lock()
        try await l.unlock(emergency: "  " + words.joined(separator: ", ").uppercased()); #expect(l.state == .needsNewPasswords); #expect(l.videos.isEmpty)
        #expect(throws: VaultError.locked) { try l.rename(UUID(), to: "x") }
        let w2 = Passwords.newEmergencyWords(); try await l.finishEmergency(password: "another password here", words: w2); #expect(l.state == .open && l.videos.count == 1); l.lock()
        await #expect(throws: VaultError.wrongPassword) { try await l.unlock(password: password) }
        await #expect(throws: VaultError.wrongPassword) { try await l.unlock(emergency: words.joined(separator: " ")) }
        try await l.unlock(password: "another password here"); await l.refreshLocations(); await l.syncNow()
        // The key itself changed, so what the old passwords open can't read the new catalog.
        let new = try Data(contentsOf: r.disk("1").appending(path: "VideoVault/library.vvault")); #expect(new != old)
        let h = try JSONDecoder().decode(Header.self, from: old.subdata(in: 11..<11 + old[7..<11].reduce(0) { $0 << 8 | Int($1) })); let k = try h.slots.first { $0.kind == .everyday }!.open(password, library: h.library)
        _ = try LibraryFile.decode(old, key: k); #expect(throws: (any Error).self) { try LibraryFile.decode(new, key: k) }
        #expect(!fm.fileExists(atPath: r.root.appending(path: "mac-A/library.previous").path) || (try? LibraryFile.decode(Data(contentsOf: r.root.appending(path: "mac-A/library.previous")), key: k)) == nil)
    }

    // MARK: Import

    @Test(arguments: [("full.mkv", "mp4", 7), ("movtext.mp4", "mp4", 3), ("rec.ts", "mp4", 2), ("hevc.ts", "mp4", 2), ("old.avi", "mp4", 2), ("old.wmv", "mkv", 2), ("mpeg2.mpg", "mp4", 2), ("web.webm", "mp4", 2), ("av1.mkv", "mp4", 2), ("edit.mov", "mov", 2), ("h264wma.mkv", "mkv", 2), ("flash.flv", "mkv", 2), ("x264avi.avi", "mp4", 2)])
    func everyFormatIsStoredUntouched(_ name: String, _ container: String, _ tracks: Int) async throws {
        let r = try Rig(); defer { r.done() }; let l = try await r.fresh(); let i = await importing(l, [name]); #expect(i.map(\.phase) == [.done], "\(name): \(i.map(\.phase))")
        let v = try #require(l.videos.first); #expect(v.container.rawValue == container, "\(v.container)"); #expect(v.tracks.count == tracks); #expect(abs(v.duration - 4) < 0.15, "\(v.duration)")
        // An independent check: a different program decodes both and must see and hear the same thing.
        let out = r.root.appending(path: "plain.\(container)"); try plain(#require(l.url(v.main, in: v.location)), v.main).write(to: out)
        let src = fixtures.appending(path: name), a = decoded(src), b = decoded(out); #expect(!a.isEmpty && a.count == b.count && a[0] == b[0], "\(name)\n\(a)\n\(b)")
        // MP4 notes the padding at the ends of some audio differently, so where decoding differs the coded sound itself must be the same.
        for t in 1..<a.count where a[t] != b[t] { let x = decoded(src, copy: true), y = decoded(out, copy: true); #expect(x[t] == y[t], "\(name) track \(t)") }
        let idx = try plain(#require(l.url(v.index, in: v.location)), v.index); #expect(idx.count >= 8 && idx.count % 8 == 0)
        #expect(files(try r.disk("1")).allSatisfy { !$0.hasSuffix(".part") })
    }
    @Test func subtitlesFontsAndChapters() async throws {
        let r = try Rig(); defer { r.done() }; let l = try await r.fresh(); _ = await importing(l, ["full.mkv", "movtext.mp4"]); let v = l.videos[0]; #expect(v.chapters.map(\.title) == ["One", "Two"])
        #expect(v.tracks.filter { $0.kind == .audio }.map(\.codec) == ["truehd", "dts", "eac3"]); #expect(v.tracks.first { $0.kind == .audio }?.language == "eng")
        for v in l.videos { let c = try #require(v.companion), d = try plain(l.url(c, in: v.location)!, c); #expect(d.range(of: Data("Hello VAULTMARKER".utf8)) != nil) }
    }
    @Test func nothingReadableOnDisk() async throws {
        let r = try Rig(); defer { r.done() }; let l = try await r.fresh(); _ = await importing(l, ["full.mkv", "movtext.mp4"]); try l.rename(l.videos[0].id, to: "SECRETTITLE")
        await l.syncNow(); let marks = ["VAULTMARKER", "SECRETTITLE", "movtext", "ftyp", "moov", "mdat", "x265", "matroska", "disk-1"].map { Data($0.utf8) }; var n = 0
        for u in fm.enumerator(at: r.root, includingPropertiesForKeys: nil)!.allObjects as! [URL] { guard let d = try? Data(contentsOf: u) else { continue }; n += 1; for m in marks { #expect(d.range(of: m) == nil, "\(String(decoding: m, as: UTF8.self)) in \(u.lastPathComponent)") } }
        #expect(n >= 8)
    }
    @Test func badFilesLeaveNothing() async throws {
        let r = try Rig(); defer { r.done() }; let l = try await r.fresh(); let i = await importing(l, ["junk.mkv", "audio.m4a"])
        for x in i { if case .failed = x.phase {} else { Issue.record("\(x.name) \(x.phase)") } }; #expect(l.videos.isEmpty); #expect(files(try r.disk("1")) == ["library.vvault", "location.json"])
    }
    @Test func duplicatesAndBatches() async throws {
        let r = try Rig(); defer { r.done() }; let l = try await r.fresh(); _ = await importing(l, ["old.avi"]); let q = ImportQueue(l); await q.add([fixtures.appending(path: "old.avi"), fixtures.appending(path: "rec.ts")], to: l.locations[0].id); await q.finish()
        #expect(q.items.map(\.phase) == [.duplicate("old"), .done]); #expect(l.videos.filter { $0.batch == l.lastBatch }.map(\.title) == ["rec"])
        q.retry(q.items[0].id, allowDuplicate: true); await q.finish(); #expect(l.videos.count == 3)
    }
    @Test func pauseAndCancel() async throws {
        let r = try Rig(); defer { r.done() }; let l = try await r.fresh(); let q = ImportQueue(l); q.pause(true); await q.add([fixtures.appending(path: "edit.mov"), fixtures.appending(path: "rec.ts")], to: l.locations[0].id)
        try await Task.sleep(for: .milliseconds(400)); #expect(l.videos.isEmpty && q.isBusy); q.cancel(q.items[0].id); q.pause(false); await q.finish()
        await l.syncNow(); #expect(q.items.map(\.phase) == [.cancelled, .done]); #expect(files(try r.disk("1")).count == 4)
    }

    // MARK: Damage

    @Test func tamperingIsNoticed() async throws {
        let r = try Rig(); defer { r.done() }; let l = try await r.fresh(); _ = await importing(l, ["edit.mov"]); let v = l.videos[0], u = l.url(v.main, in: v.location)!, good = try Data(contentsOf: u); let c = chunkSize + tagSize
        var flip = good; flip[5_000_000] ^= 1; try flip.write(to: u); #expect(throws: VaultError.damaged("The stored video")) { try plain(u, v.main) }
        var swap = good; swap.replaceSubrange(c..<2 * c, with: good[2 * c..<3 * c]); swap.replaceSubrange(2 * c..<3 * c, with: good[c..<2 * c]); try swap.write(to: u); #expect(throws: VaultError.damaged("The stored video")) { try plain(u, v.main) }
        try good.dropLast(100).write(to: u); #expect(throws: VaultError.damaged("The stored video")) { try plain(u, v.main) }
        try good.write(to: u); #expect(try plain(u, v.main).count == v.main.length)
    }
    @Test func damagedLibraryFileFallsBack() async throws {
        let r = try Rig(); defer { r.done() }; let l = try await r.fresh(); _ = await importing(l, ["rec.ts"]); try l.rename(l.videos[0].id, to: "B"); await l.syncNow(); l.lock()
        let f = r.root.appending(path: "mac-A/library.vvault"); var d = try Data(contentsOf: f); d[d.count - 5] ^= 1; try d.write(to: f)
        try await l.unlock(password: password); #expect(l.videos.count == 1); await l.refreshLocations(); await l.syncNow(); #expect(l.videos[0].title == "B")   // the location's newer copy wins
        l.lock(); for n in ["library.vvault", "library.previous"] { try Data("x".utf8).write(to: r.root.appending(path: "mac-A/\(n)")) }
        await #expect(throws: VaultError.damaged("The library file")) { try await l.unlock(password: password) }
        try await l.takeOver(from: r.disk("1"), secret: password, emergency: false); #expect(l.state == .open && l.videos.count == 1)
    }

    // MARK: Done when: restart, a disconnected drive, another host, an emergency unlock on a second Mac

    @Test func survivesRestart() async throws {
        let r = try Rig(); defer { r.done() }; let l = try await r.fresh(); _ = await importing(l, ["rec.ts"]); let id = l.videos[0].id
        try Data().write(to: r.disk("1").appending(path: "VideoVault/\(UUID().uuidString.lowercased()).vv.part")); try Data().write(to: r.disk("1").appending(path: "VideoVault/mine.vv.part"))
        let b = try r.mac("A"); #expect(b.state == .locked); try await b.unlock(password: password); await b.refreshLocations(); await b.syncNow(); #expect(b.videos.map(\.id) == [id]); #expect(b.isAvailable(b.videos[0]))
        #expect(files(try r.disk("1")).filter { $0.hasSuffix(".part") } == ["mine.vv.part"])
    }
    @Test func survivesALostDrive() async throws {
        let r = try Rig(); defer { r.done() }; let l = try await r.fresh(); try await l.addLocation(r.disk("2")); _ = await importing(l, ["rec.ts"], to: 1); let v = l.videos[0], d = try r.disk("2"), away = r.root.appending(path: "unplugged")
        try fm.moveItem(at: d, to: away); try hide(away, true); await l.refreshLocations(); #expect(!l.isAvailable(v)); #expect(l.videos.count == 1); #expect(l.url(v.main, in: v.location) == nil)
        try fm.createDirectory(at: d.appending(path: "VideoVault"), withIntermediateDirectories: true); await l.refreshLocations(); #expect(!l.isAvailable(v))   // an empty mount point isn't the drive
        #expect(files(d).isEmpty); let i = await importing(l, ["old.avi"], to: 1); #expect(i[0].phase == .failed("“disk-2” isn't connected.")); try l.rename(v.id, to: "While away")
        await #expect(throws: VaultError.unavailable("disk-2")) { try await l.delete([v.id]) }
        try fm.removeItem(at: d); try hide(away, false); try fm.moveItem(at: away, to: d); await l.refreshLocations(); await l.syncNow(); #expect(l.isAvailable(v)); #expect(try plain(l.url(v.main, in: v.location)!, v.main).count == v.main.length)
        #expect(try LibraryFile.header(d.appending(path: "VideoVault/library.vvault")).generation == LibraryFile.header(r.disk("1").appending(path: "VideoVault/library.vvault")).generation)
    }
    @Test func driveLostDuringImport() async throws {
        let r = try Rig(); defer { r.done() }; let l = try await r.fresh(); let q = ImportQueue(l); q.pause(true); await q.add([fixtures.appending(path: "edit.mov")], to: l.locations[0].id); try await Task.sleep(for: .milliseconds(400))
        try fm.moveItem(at: r.disk("1").appending(path: "VideoVault"), to: r.root.appending(path: "gone")); q.pause(false); await q.finish(); if case .failed = q.items[0].phase {} else { Issue.record("\(q.items[0].phase)") }; #expect(l.videos.isEmpty)
    }
    @Test func movesToAnotherMac() async throws {
        let r = try Rig(); defer { r.done() }; let a = try await r.fresh(); try await a.addLocation(r.disk("2")); _ = await importing(a, ["rec.ts"]); _ = await importing(a, ["old.avi"], to: 1); a.lock(); await a.settle()
        // Disk 2 stays behind at first, as an internal drive would, and is copied over later.
        let d2 = try r.disk("2"), away = r.root.appending(path: "old-mac-disk"); try fm.moveItem(at: d2, to: away); try hide(away, true)
        let b = try r.mac("B"); await #expect(throws: VaultError.wrongPassword) { try await b.takeOver(from: r.disk("1"), secret: "not the password", emergency: false) }; #expect(b.state == .none)
        try await b.takeOver(from: r.disk("1"), secret: password, emergency: false); #expect(b.state == .open && b.videos.count == 2); #expect(b.videos.map(b.isAvailable) == [true, false])
        let copied = r.root.appending(path: "copied"); try hide(away, false); try fm.copyItem(at: away.appending(path: "VideoVault"), to: copied); await #expect(throws: (any Error).self) { try await b.locate(b.locations[1].id, at: r.disk("1")) }
        try await b.locate(b.locations[1].id, at: copied); #expect(b.videos.allSatisfy(b.isAvailable)); #expect(try plain(b.url(b.videos[1].main, in: b.videos[1].location)!, b.videos[1].main).count == b.videos[1].main.length)
        // The old Mac notices, stops, and stays stopped after a restart.
        try await a.unlock(password: password); await a.refreshLocations(); await a.syncNow(); #expect(a.state == .moved && a.videos.isEmpty); #expect(try r.mac("A").state == .moved); await b.syncNow(); #expect(b.state == .open)
        try await a.takeOver(from: r.disk("1"), secret: password, emergency: false); #expect(a.state == .open); try b.rename(b.videos[0].id, to: "late"); await b.syncNow(); #expect(b.state == .moved)
    }
    @Test func emergencyOnASecondMac() async throws {
        let r = try Rig(); defer { r.done() }; let a = try await r.fresh(); _ = await importing(a, ["rec.ts"]); a.lock(); await a.settle(); let b = try r.mac("B")
        try await b.takeOver(from: r.disk("1").appending(path: "VideoVault"), secret: words.joined(separator: " "), emergency: true); #expect(b.state == .needsNewPasswords && b.videos.isEmpty)
        let w = Passwords.newEmergencyWords(); try await b.finishEmergency(password: "second mac password", words: w); try #require(b.videos.count == 1, "\(b.state) \(b.status)"); #expect(try plain(b.url(b.videos[0].main, in: b.videos[0].location)!, b.videos[0].main).count > 0); b.lock()
        let c = try r.mac("C"); await #expect(throws: VaultError.wrongPassword) { try await c.takeOver(from: r.disk("1"), secret: password, emergency: false) }
        try await c.takeOver(from: r.disk("1"), secret: w.joined(separator: " "), emergency: true); #expect(c.state == .needsNewPasswords)
        // The first Mac can't confirm that file, so it asks instead of giving up its library.
        try await a.unlock(password: password); await a.refreshLocations(); await a.syncNow(); #expect(a.state == .open && a.videos.count == 1 && !a.disputed.isEmpty); a.handOver(); #expect(a.state == .moved)
    }

    /// Optional: VV_BIG is a large video, VV_PLACE an existing folder to keep the library in (a NAS, say). Uses the real password cost.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["VV_BIG"] != nil)) func bigFile() async throws {
        let e = ProcessInfo.processInfo.environment, r = try Rig(); defer { r.done() }; let place = URL(fileURLWithPath: e["VV_PLACE"] ?? r.root.path).appending(path: "vvtest-\(UUID().uuidString)"); try fm.createDirectory(at: place, withIntermediateDirectories: false); defer { try? fm.removeItem(at: place) }
        let l = try Library(folder: r.root.appending(path: "mac")); try await l.create(password: password, emergency: words, firstLocation: place); await l.syncNow(); l.lock(); let t = Date(); try await l.unlock(password: password); print("BIG unlock \(-t.timeIntervalSinceNow)s"); await l.refreshLocations()
        let q = ImportQueue(l), i = Date(); await q.add([URL(fileURLWithPath: e["VV_BIG"]!)], to: l.locations[0].id); await q.finish(); print("BIG import \(-i.timeIntervalSinceNow)s \(q.items.map(\.phase))"); #expect(q.items.map(\.phase) == [.done]); await l.syncNow(); #expect(l.status[l.locations[0].id] == .connected)
        let v = try #require(l.videos.first); print("BIG \(v.sizeOnDisk) \(v.duration)s \(v.tracks.map(\.codec))"); try await l.delete([v.id]); #expect(files(place) == ["library.vvault", "location.json"])
    }

    // MARK: Moving, deleting, locations

    @Test func moveDeleteRemove() async throws {
        let r = try Rig(); defer { r.done() }; let l = try await r.fresh(); try await l.addLocation(r.disk("2")); _ = await importing(l, ["full.mkv"]); let v = l.videos[0], (one, two) = (l.locations[0].id, l.locations[1].id)
        await #expect(throws: (any Error).self) { try await l.removeLocation(one) }; try await l.move([v.id], to: two); #expect(files(try r.disk("1")) == ["library.vvault", "location.json"]); #expect(files(try r.disk("2")).count == 5)
        #expect(try plain(l.url(v.main, in: two)!, v.main).count == v.main.length); try await l.removeLocation(one); #expect(files(try r.disk("1")).isEmpty); #expect(!fm.fileExists(atPath: try r.disk("1").appending(path: "VideoVault").path))
        try await l.delete([v.id]); #expect(l.videos.isEmpty); #expect(files(try r.disk("2")) == ["library.vvault", "location.json"]); await #expect(throws: (any Error).self) { try await l.removeLocation(two) }
    }
}

private func argon(_ p: String, _ s: String, _ m: UInt32, _ t: UInt32) -> String {
    var out = [UInt8](repeating: 0, count: 32); let a = Array(p.utf8), b = Array(s.utf8); _ = argonRaw(a, b, m, t, &out); return out.map { String(format: "%02x", $0) }.joined()
}
/// A bookmark follows a folder that only moved, so an unplugged drive is also made unreadable.
private func hide(_ u: URL, _ on: Bool) throws { try fm.setAttributes([.posixPermissions: on ? 0 : 0o700], ofItemAtPath: u.path) }
/// MD5 of every decoded picture and sound track, from ffmpeg.
private func decoded(_ u: URL, copy: Bool = false) -> [String] {
    let p = Process(), o = Pipe(); p.executableURL = URL(fileURLWithPath: "/opt/homebrew/bin/ffmpeg"); p.arguments = ["-v", "error", "-i", u.path, "-map", "0:v", "-map", "0:a?", "-fps_mode", "passthrough"] + (copy ? ["-c", "copy"] : []) + ["-f", "streamhash", "-hash", "md5", "-"]; p.standardOutput = o; p.standardError = FileHandle.nullDevice
    try? p.run(); let d = o.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit(); return String(decoding: d, as: UTF8.self).split(separator: "\n").map(String.init)
}
