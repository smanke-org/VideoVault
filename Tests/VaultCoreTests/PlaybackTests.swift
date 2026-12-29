import AVFoundation
import CoreImage
import Foundation
import Testing
@testable import VaultCore

private let fixtures = URL(fileURLWithPath: ProcessInfo.processInfo.environment["VV_FIXTURES"] ?? "/nonexistent")
private let fm = FileManager.default, password = "correct horse battery", words = Passwords.newEmergencyWords()

@MainActor private struct Rig {
    let root = fm.temporaryDirectory.appending(path: "vvplay-\(UUID().uuidString)")
    init() throws { try fm.createDirectory(at: root, withIntermediateDirectories: true) }
    func mac(_ n: String) throws -> Library { let l = try Library(folder: root.appending(path: "mac-\(n)")); l.slotMemory = 65_536; l.slotPasses = 1; return l }
    func disk(_ n: String) throws -> URL { let u = root.appending(path: "disk-\(n)"); try fm.createDirectory(at: u, withIntermediateDirectories: true); return u }
    func library(_ names: [String]) async throws -> Library {
        let l = try mac("A"); try await l.create(password: password, emergency: words, firstLocation: disk("1")); try await add(l, names); return l
    }
    func add(_ l: Library, _ names: [String]) async throws { let q = ImportQueue(l); await q.add(names.map { fixtures.appending(path: $0) }, to: l.locations[0].id); await q.finish(); #expect(q.items.allSatisfy { $0.phase == .done }) }
    func done() { try? fm.removeItem(at: root) }
}
private func probe(_ u: URL, _ stream: String) -> Int {
    let p = Process(), o = Pipe(); p.executableURL = URL(fileURLWithPath: "/opt/homebrew/bin/ffprobe"); p.arguments = ["-v", "error", "-select_streams", stream, "-count_frames", "-show_entries", "stream=nb_read_frames", "-of", "csv=p=0", u.path]; p.standardOutput = o; try! p.run()
    let s = String(decoding: o.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self); p.waitUntilExit(); return Int(s.split(whereSeparator: { $0.isNewline || $0 == "," }).first ?? "") ?? -1
}
@MainActor private func until(_ s: Double, _ f: () -> Bool) async -> Bool { let e = Date().addingTimeInterval(s); while Date() < e { if f() { return true }; try? await Task.sleep(for: .milliseconds(20)) }; return f() }

@Suite(.serialized) @MainActor struct PlaybackTests {
    nonisolated static let all = ["full.mkv", "movtext.mp4", "rec.ts", "hevc.ts", "old.avi", "old.wmv", "mpeg2.mpg", "web.webm", "av1.mkv", "edit.mov", "h264wma.mkv", "flash.flv", "x264avi.avi"]

    /// Every picture comes out once, in order, and a jump lands on the exact one.
    @Test(arguments: all) func everyFormatDecodes(_ name: String) async throws {
        let r = try Rig(); defer { r.done() }; let l = try await r.library([name]), v = l.videos[0], reader = try VaultReader(url: #require(l.url(v.main, in: v.location)), file: v.main, ahead: 4)
        let d = try TrackDecoder(reader, .video); var pts: [Double] = []; while let p = try d.picture() { pts.append(p.pts); #expect(CVPixelBufferGetWidth(p.buffer) == 640) }
        let want = probe(fixtures.appending(path: name), "v:0"); #expect(pts.count == want, "\(name) \(pts.count) of \(want)"); #expect(zip(pts, pts.dropFirst()).allSatisfy { $0 < $1 }, "\(name) order")
        for t in [2.7, 0.0, 3.3] { try d.seek(t); let p = try #require(try d.picture()); #expect(p.pts <= t + 0.05, "\(name) jump to \(t) gave \(p.pts)"); #expect(pts.contains { abs($0 - p.pts) < 0.002 }, "\(name) \(p.pts)") }
        for n in v.tracks.filter({ $0.kind == .audio }).indices { let a = try TrackDecoder(reader, .audio, n); var f = 0, rate = 1; while let s = try a.sounds() { f += s.frames; rate = s.rate }; #expect(abs(Double(f) / Double(rate) - 4) < 0.2, "\(name) sound \(n): \(Double(f) / Double(rate))") }
    }
    /// The colors that come out are the ones that went in, for the hardware and software paths alike.
    @Test(arguments: ["movtext.mp4", "web.webm", "edit.mov", "full.mkv"]) func colors(_ name: String) async throws {
        let r = try Rig(); defer { r.done() }; let l = try await r.library([name]), v = l.videos[0], d = try TrackDecoder(VaultReader(url: #require(l.url(v.main, in: v.location)), file: v.main), .video), p = try #require(try d.picture())
        let c = CIContext(), g = try #require(c.createCGImage(CIImage(cvPixelBuffer: p.buffer), from: CGRect(x: 0, y: 0, width: 640, height: 360), format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)); let m = Artwork.measure(g); #expect(m.mean > 60 && m.mean < 200 && m.spread > 20, "\(name) \(m)")
    }
    @Test func playerPlaysJumpsAndEnds() async throws {
        let r = try Rig(); defer { r.done() }; let l = try await r.library(["full.mkv"]), v = l.videos[0], p = try await l.player(for: v.id); defer { p.close() }; p.isMuted = true
        #expect(p.audioTracks.count == 3); #expect(await until(3) { !p.isWaiting }); p.play(); let a = p.clock; try await Task.sleep(for: .seconds(1)); #expect(abs(p.clock - a - 1) < 0.25, "\(p.clock - a)"); #expect(abs(p.watched - 1) < 0.35, "\(p.watched)")
        p.seek(to: 2); #expect(await until(3) { !p.isWaiting }); #expect(abs(p.clock - 2) < 0.2, "\(p.clock)")
        p.selectAudio(1); #expect(await until(3) { !p.isWaiting && p.clock > 2.3 }); #expect(p.audio == 1 && p.problem == nil)
        p.pause(); let t = p.clock; try await Task.sleep(for: .milliseconds(300)); #expect(abs(p.clock - t) < 0.01); p.setRate(2); p.play()
        #expect(await until(4) { p.hasEnded }, "at \(p.clock)"); p.play(); #expect(await until(3) { !p.isWaiting && p.clock > 0.1 && p.clock < 3 }); #expect(p.problem == nil)
        for t in [3.0, 1, 2, 0.5, 3.5] { p.seek(to: t, preview: true); try await Task.sleep(for: .milliseconds(20)) }; p.seek(to: 1.5); #expect(await until(3) { !p.isWaiting }); #expect(abs(p.clock - 1.5) < 0.3, "\(p.clock)")
    }
    @Test(arguments: all) func everyFormatPlays(_ name: String) async throws {
        let r = try Rig(); defer { r.done() }; let l = try await r.library([name]), p = try await l.player(for: l.videos[0].id, at: 1); defer { p.close() }; p.isMuted = true; p.play()
        #expect(await until(4) { p.clock > 2.2 }, "\(name) at \(p.clock) \(p.problem ?? "")"); #expect(p.problem == nil && !p.isStalled)
    }
    @Test func damageStopsWithAReason() async throws {
        let r = try Rig(); defer { r.done() }; let l = try await r.library(["edit.mov"]), v = l.videos[0], u = try #require(l.url(v.main, in: v.location)); let h = try FileHandle(forUpdating: u); try h.seek(toOffset: UInt64(3 * (chunkSize + 16) + 100)); try h.write(contentsOf: Data(repeating: 1, count: 50)); try h.close()
        let p = try await l.player(for: v.id); defer { p.close() }; p.isMuted = true; p.play(); #expect(await until(6) { p.problem != nil }); #expect(p.problem?.contains("damaged") == true)
    }
    @Test func subtitles() async throws {
        let r = try Rig(); defer { r.done() }; let l = try await r.library(["full.mkv", "movtext.mp4"])
        for v in l.videos { let x = try VaultReader(url: #require(l.url(v.companion!, in: v.location)), file: v.companion!), c = try Caption.load(x, 0, stop: { false }); #expect(c.map(\.text) == ["Hello VAULTMARKER", "Bye"], "\(c)"); #expect(abs(c[0].start - 0.5) < 0.01 && abs(c[0].end - 2) < 0.01) }
        let s = Caption.styles("[V4+ Styles]\nFormat: Name, Italic, Alignment\nStyle: Top,-1,8\nPlayResX: 100\nPlayResY: 50"), c = try #require(Caption.parse("0,0,Top,,0,0,0,,a, b{\\i0\\b1}c\\N{\\pos(50,25)}d", start: 0, end: 1, s)); #expect(c.text == "a, bc\nd"); #expect(c.align == 8 && c.runs[0].italic && !c.runs[1].italic && c.runs[1].bold); #expect(c.at == CGPoint(x: 0.5, y: 0.5))
        #expect(Caption.parse("0,0,Top,,0,0,0,,{\\p1}m 0 0 l 1 1", start: 0, end: 1, s) == nil)
    }
    /// A random picture is from somewhere else, isn't black, and takes the clip along unless that was chosen by hand.
    @Test func randomPictures() async throws {
        let r = try Rig(); defer { r.done() }; let l = try await r.library(["longindex.mp4"]), id = l.videos[0].id; try await l.makeArtwork(id); var seen: [Double] = [l.videos[0].posterTime!]
        for _ in 0..<4 { let old = l.videos[0]; try await l.makeRandomArtwork(id); let v = l.videos[0]; #expect(v.poster!.id != old.poster!.id && v.clip != nil); #expect(abs(v.posterTime! - old.posterTime!) > 9); #expect(abs(v.clipStart! - (v.posterTime! - 2)) < 0.1); seen.append(v.posterTime!) }
        #expect(Set(seen.map { Int($0) }).count == 5); try await l.makeArtwork(id, at: l.videos[0].posterTime, clipAt: 77); try await l.makeRandomArtwork(id); #expect(l.videos[0].clipStart == 77)
        // Mostly black, with something to see in the last fifth.
        let dark = r.root.appending(path: "dark.mkv"), p = Process(); p.executableURL = URL(fileURLWithPath: "/opt/homebrew/bin/ffmpeg"); p.arguments = ["-v", "error", "-f", "lavfi", "-i", "color=black:s=320x180:r=24:d=12", "-f", "lavfi", "-i", "testsrc2=s=320x180:r=24:d=8", "-filter_complex", "[0][1]concat=n=2", "-g", "240", dark.path]; try p.run(); p.waitUntilExit()
        let q = ImportQueue(l); await q.add([dark], to: l.locations[0].id); await q.finish(); let d = try #require(l.videos.first { $0.id != id }).id; var bright = 0
        for _ in 0..<6 { try await l.makeRandomArtwork(d); if l.videos.first(where: { $0.id == d })!.posterTime! >= 12 { bright += 1 } }; #expect(bright >= 5, "\(bright)")
    }
    /// A damaged stretch doesn't cost a video its picture, and one that an older version gave up on is tried again.
    @Test func damagedVideosGetPictures() async throws {
        let r = try Rig(); defer { r.done() }; let l = try await r.library([]); var b = try Data(contentsOf: fixtures.appending(path: "full.mkv")); let at = b.count / 4, n = b.count / 3; b.replaceSubrange(at..<at + n, with: (0..<n).map { _ in UInt8.random(in: 0...255) })
        let u = r.root.appending(path: "damaged.mkv"); try b.write(to: u); let q = ImportQueue(l); await q.add([u], to: l.locations[0].id); await q.finish(); let v = try #require(l.videos.first); #expect(v.needsArt)
        try await l.makeArtwork(v.id); #expect(l.videos[0].poster != nil && !l.videos[0].needsArt)
        var o = v; o.artFailed = true; #expect(o.needsArt); o.artFailedBy = Artwork.way; #expect(!o.needsArt)
    }
    @Test func pictureAndClip() async throws {
        let r = try Rig(); defer { r.done() }; let l = try await r.library(["full.mkv"]), id = l.videos[0].id; try await l.makeArtwork(id); let v = l.videos[0]
        let b = try #require(await l.bytes(v.poster!, of: v)), g = try #require(CGImageSourceCreateWithData(b as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }); #expect(g.width == 640 && g.height == 360)
        let c = try #require(await l.bytes(v.clip!, of: v)), d = try TrackDecoder(VaultReader(memory: c), .video); var n = 0; while try d.picture() != nil { n += 1 }; #expect(n > 80, "\(n)"); #expect(throws: (any Error).self) { try TrackDecoder(VaultReader(memory: c), .audio) }
        let old = [v.poster!, v.clip!].compactMap { l.url($0, in: v.location) }; try await l.makeArtwork(id, at: 3, clipAt: 1); #expect(abs(l.videos[0].posterTime! - 3) < 0.05); #expect(old.allSatisfy { !fm.fileExists(atPath: $0.path) }); #expect(l.videos[0].files.allSatisfy { fm.fileExists(atPath: l.url($0, in: v.location)!.path) })
        try await l.delete([id]); #expect(try fm.contentsOfDirectory(atPath: r.disk("1").appending(path: "VideoVault").path).sorted() == ["library.vvault", "location.json"])
    }
    @Test func listsRatingsAndHistory() async throws {
        let r = try Rig(); defer { r.done() }; let l = try await r.library(["movtext.mp4", "web.webm"]); try await r.add(l, ["old.avi"]); let ids = l.videos.map(\.id)
        #expect(l.list(.lastImport).map(\.id) == [ids[2]]); #expect(l.list(.days(30)).count == 3); try l.rate([ids[0]], 4); try l.rate([ids[1]], 5)
        #expect(l.list(.stars(4)).map(\.id) == [ids[0]] && l.list(.stars(5)).map(\.id) == [ids[1]] && l.list(.stars(3)).isEmpty && l.list(.unrated).map(\.id) == [ids[2]])
        let now = Date(); for (d, n) in [(29.9, true), (30.1, false)] { #expect(SmartList.days(30).contains(l.videos[0], lastBatch: nil, now: l.videos[0].added.addingTimeInterval(d * 86_400)) == n) }; _ = now
        var p = Play(device: "Mac"); p.seconds = 2; try l.record(ids[0], p, position: 1); #expect(l.videos[0].plays.isEmpty && !l.videos[0].played && l.videos[0].position == nil)
        p.seconds = 20; try l.edit(ids[0]) { $0.duration = 1000 }; try l.record(ids[0], p, position: 500); #expect(l.videos[0].plays.count == 1 && !l.videos[0].played && l.videos[0].position == 500); #expect(l.list(.continueWatching).map(\.id) == [ids[0]])
        p.seconds = 31; try l.record(ids[0], p, position: 949); #expect(l.videos[0].plays.count == 1 && l.videos[0].played && l.videos[0].position == 949 && !l.videos[0].isFinished); try l.record(ids[0], p, position: 950); #expect(l.videos[0].position == nil && l.videos[0].isFinished); #expect(l.list(.recentlyPlayed).count == 1 && l.list(.unwatched).count == 2)
        // Started again, it isn't finished until the end. A look of a few seconds changes nothing, and skipping to the end isn't watching.
        var again = Play(device: "Mac"); again.seconds = 60; try l.record(ids[0], again, position: 300); #expect(!l.videos[0].isFinished); again.seconds = 90; try l.record(ids[0], again, position: 990); #expect(l.videos[0].isFinished)
        var peek = Play(device: "Mac"); peek.seconds = 2; try l.record(ids[0], peek, position: 2); #expect(l.videos[0].isFinished); try l.edit(ids[1]) { $0.duration = 1000 }; peek.seconds = 6; try l.record(ids[1], peek, position: 990); #expect(!l.videos[1].isFinished)
        var part = Play(device: "Mac"); part.seconds = 40; try l.record(ids[1], part, position: 400); part.seconds = 41; try l.record(ids[1], part, position: 2); #expect(l.videos[1].played && l.videos[1].position == nil && !l.videos[1].isFinished)
        // From before this was recorded: watched, with nothing to resume.
        try l.edit(ids[1]) { $0.finished = nil }; #expect(l.videos[1].isFinished); try l.record(ids[1], part, position: 400); #expect(!l.videos[1].isFinished)
        try l.setPlayed([ids[1]], true); #expect(l.videos[1].isFinished); try l.clearHistory([ids[1]]); #expect(!l.videos[1].isFinished && !l.videos[1].played)
        try l.setTags(ids[0], [" Trip ", "trip", "", "Home"]); #expect(l.tags == ["Home", "Trip"]); #expect(l.list(.tag("Trip")).count == 1)
        l.lock(); try await l.unlock(password: password); #expect(l.videos[0].plays.first?.seconds == 31 && l.videos[0].rating == 4)
        // A library file from before these fields existed still opens.
        var o = try #require(try JSONSerialization.jsonObject(with: try JSONEncoder().encode(l.videos[1])) as? [String: Any]); for k in ["played", "plays", "tags", "artFailed"] { o[k] = nil }; #expect(try JSONDecoder().decode(Video.self, from: JSONSerialization.data(withJSONObject: o)).plays == [])
    }
    @Test func backupAndRestore() async throws {
        let r = try Rig(); defer { r.done() }; let l = try await r.library(["movtext.mp4", "web.webm"]); try await l.makeArtwork(l.videos[0].id); try await l.setBackup(r.disk("B")); #expect(l.isBackupConnected && l.locations.count == 1)
        let dir = try r.disk("B").appending(path: "VideoVault Backup"); func inBackup() -> Set<String> { Set(((try? fm.contentsOfDirectory(atPath: dir.path)) ?? []).filter { $0.hasSuffix(".vv") }) }
        try await l.backUp(); #expect(l.backup?.last != nil); #expect(inBackup() == Set(l.videos.flatMap(\.files).map(\.fileName)))
        let gone = l.videos[1]; try await l.delete([gone.id]); try await r.add(l, ["old.avi"]); try l.rate([l.videos[0].id], 3); try await l.backUp(); #expect(inBackup() == Set(l.videos.flatMap(\.files).map(\.fileName))); #expect(!inBackup().contains(gone.main.fileName))
        // The drive with the videos dies: the backup takes its place on the same Mac.
        l.lock(); try fm.removeItem(at: r.disk("1")); try await l.unlock(password: password); await l.refreshLocations(); #expect(!l.isAvailable(l.videos[0])); let spare = r.root.appending(path: "copy"); try fm.copyItem(at: dir, to: spare)
        #expect(try await l.useBackup() == 2); #expect(l.videos.allSatisfy(l.isAvailable) && l.backup == nil && l.locations.count == 1); let p = try await l.player(for: l.videos[0].id); #expect(await until(3) { !p.isWaiting }); p.close(); l.lock()
        // The Mac dies too: another Mac opens the copied backup folder.
        let b = try r.mac("B"); try fm.removeItem(at: dir); try await b.takeOver(from: spare, secret: password, emergency: false); #expect(b.state == .open && b.videos.count == 2 && b.videos.allSatisfy(b.isAvailable)); #expect(b.videos[0].rating == 3 && b.backup == nil)
    }
    @Test func emergencyFromABackup() async throws {
        let r = try Rig(); defer { r.done() }; let l = try await r.library(["movtext.mp4"]); try await l.setBackup(r.disk("B")); try await l.backUp(); l.lock(); await l.settle(); try fm.removeItem(at: r.disk("1"))
        let b = try r.mac("B"); try await b.takeOver(from: r.disk("B"), secret: words.joined(separator: " "), emergency: true); #expect(b.state == .needsNewPasswords); try await b.finishEmergency(password: "another password here", words: Passwords.newEmergencyWords()); #expect(b.videos.count == 1 && b.isAvailable(b.videos[0]))
    }
}
