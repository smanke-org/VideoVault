import MacClient
#if DEBUG
import Link
import SwiftUI
import VaultCore

/// Test builds only: walks a throwaway library through every screen and saves a picture of each. Needs VIDEOVAULT_TEST_DIR, so it can
/// never touch the real library.
enum Snapshot {
    static func runIfRequested() {
        let e = ProcessInfo.processInfo.environment; guard AppModel.isTest, let out = e["VIDEOVAULT_SHOTS"], let fx = e["VV_FIXTURES"] else { return }
        setvbuf(stdout, nil, _IOLBF, 0)
        if let f = e["VV_SERVE"] { Task { do { try await serve(f.split(separator: ",").map { URL(fileURLWithPath: String($0)) }) } catch { print("SERVE FAILED \(error)"); QuitConfirmation.quitNow() } }; return }
        if e["VV_CLIENT"] != nil { Task { await client(URL(fileURLWithPath: out)); QuitConfirmation.quitNow() }; return }
        if let big = e["VV_BIG"] { Task { do { try await smooth(URL(fileURLWithPath: big), URL(fileURLWithPath: e["VV_PLACE"] ?? out)) } catch { print("SMOOTH FAILED \(error)") }; QuitConfirmation.quitNow() }; return }
        Task { do { try await run(URL(fileURLWithPath: out), URL(fileURLWithPath: fx)) } catch { print("SNAPSHOT FAILED \(error)") }; QuitConfirmation.quitNow() }
    }
    static func shot(_ w: NSWindow?, _ name: String, _ out: URL) async {
        try? await Task.sleep(for: .milliseconds(700)); guard let w, let v = w.contentView?.superview else { return print("no window for \(name)") }
        for (look, n) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
            w.appearance = NSAppearance(named: look); try? await Task.sleep(for: .milliseconds(200)); v.layoutSubtreeIfNeeded(); v.displayIfNeeded()
            guard let r = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { continue }; v.cacheDisplay(in: v.bounds, to: r)
            try? r.representation(using: .png, properties: [:])?.write(to: out.appending(path: "\(name)-\(n).png"))
        }
        w.appearance = nil
        if name.hasPrefix("08") { w.orderFrontRegardless(); let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture"); p.arguments = ["-x", "-o", "-l\(w.windowNumber)", out.appending(path: "window.png").path]; try? p.run(); p.waitUntilExit() }
    }
    /// The real pixels of this app's own window, video included.
    static func window(_ w: NSWindow?, _ name: String, _ out: URL) async {
        guard let w else { return }; print(name, w.frame.size); w.orderFrontRegardless(); try? await Task.sleep(for: .milliseconds(900))
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture"); p.arguments = ["-x", "-o", "-l\(w.windowNumber)", out.appending(path: "\(name).png").path]; try? p.run(); p.waitUntilExit()
    }
    /// This copy plays from the one that serves: its pages, then a video, locked at the end.
    static func client(_ out: URL) async {
        setvbuf(stdout, nil, _IONBF, 0); let w = MainWindow.shared.window
        if e("VV_JOIN") != nil {   // waits until its own code has been scanned
            try? await Task.sleep(for: .seconds(2)); await window(w, "30-client-pair", out); for _ in 0..<600 where !PlayFromMac.isPaired { try? await Task.sleep(for: .milliseconds(200)) }
            PlayFromMac.testOpen(); for _ in 0..<100 where PlayFromMac.videoCount == 0 { try? await Task.sleep(for: .milliseconds(200)) }; print("CLIENT open \(PlayFromMac.isOpen) videos \(PlayFromMac.videoCount)"); return
        }
        if e("VV_TYPED") == nil { await window(w, "30-client-pair", out); return }
        if e("VV_NOTOUCH") != nil || e("VV_AGAIN") != nil { PlayFromMac.testOpen(); for _ in 0..<50 where !PlayFromMac.testAsking && !PlayFromMac.isOpen { try? await Task.sleep(for: .milliseconds(100)) }; print("CLIENT asking \(PlayFromMac.testAsking)"); await shot(w, "37-client-asking", out) }
        for _ in 0..<150 { if PlayFromMac.videoCount > 0 { break }; try? await Task.sleep(for: .milliseconds(200)) }
        print("CLIENT open \(PlayFromMac.isOpen) videos \(PlayFromMac.videoCount) serving \(AppModel.shared.host.isServing)"); await window(w, "31-client-library", out); if e("VV_AGAIN") != nil { return }
        if e("VV_SETTINGS") != nil { PlayFromMac.settings(); try? await Task.sleep(for: .seconds(1)); await window(NSApp.windows.first { $0.isVisible && $0.toolbarStyle == .preference }, "43-client-settings", out); return }
        if e("VV_DEVICES") != nil { PlayFromMac.testDevices(); try? await Task.sleep(for: .seconds(1)); await window(w, "40-client-devices", out); for s in w?.sheets ?? [] { await window(s, "41-devices-sheet", out); for t in s.sheets { await window(t, "42-devices-code", out) } }; return }
        if e("VV_RANDOM") != nil { let t = Date(); print("CLIENT random \(await PlayFromMac.testRandom())", String(format: "%.1f s", -t.timeIntervalSinceNow)); try? await Task.sleep(for: .seconds(1)); await window(w, "38-client-random", out) }
        if let f = e("VV_SEND") {   // videos go the other way first
            let at = Date(); PlayFromMac.send(f.split(separator: ",").map { URL(fileURLWithPath: String($0)) }); try? await Task.sleep(for: .seconds(1)); await window(w, "34-client-sending", out)
            if e("VV_SEND_LOCKED") != nil { AppModel.shared.lock(); await window(w, "35-client-locked-sending", out) }
            for _ in 0..<600 where PlayFromMac.isSending { try? await Task.sleep(for: .milliseconds(100)) }
            print(String(format: "CLIENT sent in %.1f s", -at.timeIntervalSinceNow), PlayFromMac.testSent()); if e("VV_SEND_LOCKED") != nil { return }
            await window(w, "36-client-sent", out); for _ in 0..<60 where PlayFromMac.testPictures < PlayFromMac.videoCount { try? await Task.sleep(for: .seconds(1)) }; print("CLIENT videos \(PlayFromMac.videoCount) pictures \(PlayFromMac.testPictures)"); await window(w, "39-client-pictures", out)
        }
        PlayFromMac.testPlay(); try? await Task.sleep(for: .seconds(4)); await window(w, "32-client-player", out); print("CLIENT", PlayFromMac.testLine())
        PlayFromMac.testUnmute(); try? await Task.sleep(for: .seconds(1)); print("CLIENT", PlayFromMac.testLine())
        for _ in 0..<40 where !PlayFromMac.testDone { try? await Task.sleep(for: .milliseconds(500)) }
        AppModel.shared.lock(); print("CLIENT locked \(!PlayFromMac.isOpen) videos \(PlayFromMac.videoCount)"); await window(w, "33-client-locked", out); try? await Task.sleep(for: .seconds(1))
    }
    /// Clicks Pair a Device with the window at many heights, so it comes to lie everywhere, also beside the help button.
    static func hits() async throws {
        let h = AppModel.shared.host; SettingsWindow.shared.show(tab: "Devices"); guard let w = SettingsWindow.shared.window else { return }
        func click(_ x: CGFloat, _ y: CGFloat) async {
            for t in [NSEvent.EventType.leftMouseDown, .leftMouseUp] { if let v = NSEvent.mouseEvent(with: t, location: NSPoint(x: x, y: y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) { NSApp.postEvent(v, atStart: false) } }
            try? await Task.sleep(for: .milliseconds(40))
        }
        func size(_ n: CGFloat) async { w.setContentSize(NSSize(width: 560, height: n)); try? await Task.sleep(for: .milliseconds(400)) }
        await size(900); var top: CGFloat = 0, seen: [CGFloat] = []
        for d in stride(from: CGFloat(60), to: 880, by: 6) { await click(80, 900 - d); if h.code != nil { seen.append(d); h.cancelPairing(); try? await Task.sleep(for: .milliseconds(150)) } }
        guard !seen.isEmpty else { print("HITS never"); return }; top = seen.reduce(0, +) / CGFloat(seen.count); print("HITS button \(seen)")
        for up in stride(from: CGFloat(12), through: 90, by: 6) { await size(top + up); await click(80, up); let ok = h.code != nil; print("HITS \(Int(up)) above the bottom: \(ok)"); if ok { h.cancelPairing(); try? await Task.sleep(for: .milliseconds(150)) } }
    }
    private static func e(_ k: String) -> String? { ProcessInfo.processInfo.environment[k] }
    static func host(_ v: some View, _ name: String, _ out: URL, _ size: NSSize = NSSize(width: 640, height: 520)) async {
        let w = NSWindow(contentViewController: NSHostingController(rootView: v.environmentObject(AppModel.shared))); w.setContentSize(size); w.isReleasedWhenClosed = false; w.orderBack(nil); await shot(w, name, out); w.close()
    }
    /// A throwaway library served to test devices: accepts the first iPhone by itself and prints what devices do.
    static func serve(_ files: [URL]) async throws {
        setvbuf(stdout, nil, _IONBF, 0); let m = AppModel.shared, l = m.library, d = URL(fileURLWithPath: ProcessInfo.processInfo.environment["VV_PLACE"]!); try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        try await l.create(password: "test library password", emergency: Passwords.newEmergencyWords(), firstLocation: d); m.importFiles(files); try await Task.sleep(for: .seconds(1)); await m.queue.finish(); for v in l.videos where v.poster == nil { try? await l.makeArtwork(v.id) }; print("SERVE artwork \(l.videos.map { "\($0.poster != nil)/\($0.clip != nil)" })")
        if ProcessInfo.processInfo.environment["VV_SOUND"] != nil { for v in l.videos where v.needsSound { try await l.setSound([v.id], true); let t = Date(); try? await l.makeSound(v.id); let n = l.videos.first { $0.id == v.id }!; print(String(format: "SERVE sound %.1f s for %.0f s of video, %.1f MB", -t.timeIntervalSinceNow, v.duration, Double(n.sound?.length ?? 0) / 1e6)) } }
        if let n = ProcessInfo.processInfo.environment["VV_FINISHED"].flatMap(Int.init) { try m.library.setPlayed(Set(m.library.videos.prefix(n).map(\.id)), true); if m.library.videos.count > n { var p = Play(device: "Mac"); p.seconds = 10; try m.library.record(m.library.videos[n].id, p, position: 6) } }
        try m.host.startPairing(); print("SERVE CODE \(LinkCode.text(m.host.code!, "host"))"); print("SERVE TYPED \(m.host.typedCode)"); var was = "", locked = false
        while true {
            if m.host.newPhone != nil, !m.host.isInviting { m.host.answerPhone(true); print("SERVE paired iPhone") }
            // A second code for a Mac that an iPhone lets in.
            if ProcessInfo.processInfo.environment["VV_TWO"] == "1", l.state == .open, l.devices.count == 1, m.host.code == nil, m.host.newPhone == nil { try m.host.startPairing(); print("SERVE SECOND \(m.host.typedCode)") }
            let now = "\(l.state) covered \(!m.isOpen) devices \(l.devices.count) sessions \(m.host.sessions.count) pictures \(l.videos.count { $0.poster != nil }) played \(l.videos.map { $0.plays.map { Int($0.seconds) } })"; if now != was { print("SERVE \(now)"); was = now }
            // Locks behind a device that has the library open.
            if !locked, !m.host.sessions.isEmpty, ProcessInfo.processInfo.environment["VV_COVER"] == "1" { locked = true; m.lock(); print("SERVE locked") }
            // Locks once everything is paired, so the iPhone has to open the library.
            if !locked, l.devices.count == 2, m.host.sessions.isEmpty, ProcessInfo.processInfo.environment["VV_LOCK"] != nil { locked = true; m.lock(); print("SERVE locked") }
            try await Task.sleep(for: .milliseconds(200))
        }
    }
    /// Plays a large file in the window and reports how it went. VV_BIG is the file, VV_PLACE the folder for the library.
    static func smooth(_ file: URL, _ place: URL) async throws {
        let m = AppModel.shared, l = m.library, dir = place.appending(path: "vvtest-\(UUID().uuidString)"); try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false); defer { try? FileManager.default.removeItem(at: dir) }
        try await l.create(password: "test library password", emergency: Passwords.newEmergencyWords(), firstLocation: dir); m.importFiles([file]); try await Task.sleep(for: .seconds(1)); await m.queue.finish(); guard let v = l.videos.first else { return print("import failed") }
        func start() async -> String { let t = Date(); while m.player?.isWaiting != false, -t.timeIntervalSinceNow < 20 { try? await Task.sleep(for: .milliseconds(10)) }; return String(format: "%.2f", -t.timeIntervalSinceNow) }
        MainWindow.shared.window?.orderFrontRegardless(); m.open(v.id, at: 0); print("SMOOTH start", await start()); m.player?.isMuted = true; try await Task.sleep(for: .seconds(12)); print("SMOOTH played", m.player?.time ?? 0, "stalls", m.player?.stalls ?? -1, "frames shown, dropped", await m.player?.shownAndDropped() ?? (0, 0))
        for t in [v.duration * 0.7, 20.3, v.duration * 0.4] { m.player?.seek(to: t); print("SMOOTH jump", await start()) }; try await Task.sleep(for: .seconds(2)); print("SMOOTH after", m.player?.time ?? 0, m.player?.problem ?? "ok", "stalls", m.player?.stalls ?? -1)
        let t = Date(); m.closePlayer(); try await l.makeArtwork(v.id); print("SMOOTH thumbnail and clip", String(format: "%.1f", -t.timeIntervalSinceNow)); m.lock(); await l.settle()
    }
    static func run(_ out: URL, _ fx: URL) async throws {
        let m = AppModel.shared, l = m.library, words = ["river", "copper", "lantern", "maple", "orbit", "velvet", "harbor", "pencil"], pw = "test library password", main = MainWindow.shared.window
        let disk = URL(fileURLWithPath: TestEnv["VIDEOVAULT_TEST_DIR"]!)
        func dir(_ n: String) throws -> URL { let u = disk.appending(path: n); try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true); return u }
        await shot(main, "01-welcome", out); await host(CreateView {}, "02-password", out)
        await host(Page(symbol: "lifepreserver", title: "Emergency Words", text: "If you ever lose your password, these eight words are the only other way in.") { EmergencyWords(words: words, busy: false) {} }, "03-words", out)
        await host(OpenView {}, "04-open", out)
        try await l.create(password: pw, emergency: words, firstLocation: dir("Studio Drive")); await shot(main, "05-empty", out)
        try await l.addLocation(dir("Media NAS")); m.importFiles([fx]); try await Task.sleep(for: .milliseconds(300)); await shot(main, "06-importing", out); await m.queue.finish(); await shot(main, "07-imported", out)
        m.importFiles([fx.appending(path: "old.avi")]); try await Task.sleep(for: .seconds(1)); m.queue.clearFinished()
        for (v, t) in zip(l.videos, ["Harbor at Dawn", "Family Trip", "Garden Tour", "Workshop", "Concert", "Beach Day"]) { try l.rename(v.id, to: t) }
        try await l.move([l.videos[0].id], to: l.locations.first { $0.id != l.videos[0].location }!.id); await shot(main, "08-library", out)
        for v in l.videos.prefix(8) + l.videos.suffix(4) { try? await l.makeArtwork(v.id) }; try l.rate([l.videos[0].id], 4); try l.rate([l.videos[1].id], 5); try l.setTags(l.videos[0].id, ["Travel", "Boats"]); try await l.setBackup(dir("Backup Drive")); try await l.backUp()
        if let v = l.videos.first(where: \.needsSound) { try await l.setSound([v.id], true); try await l.makeSound(v.id); m.selection = [v.id]; m.showInfo = true; await window(main, "16b-converted", out) }
        do { let s = AppSettings.shared; m.selection = [l.videos[4].id]; m.showInfo = true; await window(main, "16-hidden", out); s.showGrid = false; await window(main, "17-hidden-list", out); s.showGrid = true
            s.showTitles = true; s.opened(); let a = s.showTitles; s.hideTitlesAgain = false; s.showTitles = true; s.opened(); let b = s.showTitles; s.hideTitlesAgain = true; s.showTitles = true; print("TITLES after unlocking: hides \(!a), keeps \(b)") }
        m.selection = [l.videos[4].id]; m.showInfo = true; await window(main, "16-grid", out); AppSettings.shared.showGrid = false; await window(main, "17-list", out); AppSettings.shared.hideFinished = true; try? l.setPlayed(Set(l.videos.prefix(5).map(\.id)), true); await window(main, "17-list-hidden", out); print("HIDDEN selection \(m.selection.count)"); AppSettings.shared.hideFinished = false; try? l.setPlayed(Set(l.videos.prefix(5).map(\.id)), false); AppSettings.shared.showGrid = true; m.showInfo = false
        if let v = l.videos.first(where: { $0.tracks.count { $0.kind == .audio } == 3 }) {
            let before = main?.frame ?? .zero
            m.open(v.id, at: 0.6); try await Task.sleep(for: .milliseconds(900)); m.player?.isMuted = true; m.player?.selectSubtitle(0); try await Task.sleep(for: .milliseconds(500)); m.player?.pause(); await window(main, "18-player", out); if let w = main { let f = w.frame; w.setFrame(NSRect(x: f.minX, y: f.minY, width: 576, height: 324), display: true); try await Task.sleep(for: .milliseconds(300)); await window(w, "18b-player-small", out); w.setFrame(f, display: true) }; print("player size \(main?.frame.size ?? .zero) scale \(main?.backingScaleFactor ?? 0) for \(m.player?.pixels ?? .zero)"); print("player at \(m.player?.time ?? -1) \(m.player?.problem ?? "ok")")
            for (px, k) in [(CGSize(width: 1920, height: 1080), 1.0), (CGSize(width: 3840, height: 2160), 1), (CGSize(width: 1920, height: 1080), 2), (CGSize(width: 1080, height: 1920), 1), (CGSize(width: 320, height: 240), 1)] { print("player \(px) at \(k)x: \(MainWindow.actualSize(px, around: NSRect(x: 3000, y: 100, width: 1000, height: 640), scale: k, screen: NSRect(x: 0, y: 0, width: 3840, height: 2135)))") }
            m.player?.play(); try await Task.sleep(for: .seconds(1)); m.closePlayer(); print("player closed, library window \(main?.frame == before ? "back" : "NOT BACK \(main?.frame ?? .zero) was \(before)")")
            if let f = l.videos.first(where: { $0.id == v.id }), let c = f.clip, let d = await l.bytes(c, of: f) { let p = ClipPlayer(d), w = NSWindow(contentViewController: NSHostingController(rootView: LayerView(layer: p.layer))); w.setContentSize(NSSize(width: 320, height: 180)); w.isReleasedWhenClosed = false; await window(w, "19-clip", out); p.stop(); w.close() }; print("history: \(l.videos.first { $0.id == v.id }!.position ?? -1)")
        }
        if e("VV_HITS") != nil { try await hits(); m.lock(); exit(0) }
        for t in ["General", "Security", "Storage", "Devices"] { SettingsWindow.shared.show(tab: t); if t == "General" { SettingsWindow.shared.window?.setContentSize(NSSize(width: 560, height: 1100)) }; await shot(SettingsWindow.shared.window, "09-settings-\(t.lowercased())", out) }
        if TestEnv["VIDEOVAULT_TEST_PORT"] != nil { try m.host.startPairing(); try await Task.sleep(for: .milliseconds(300)); await shot(SettingsWindow.shared.window, "09-settings-pairing", out); m.host.cancelPairing() }
        // A library file on the drive that this library can't confirm: same length, another owner's numbers.
        let theirs = URL(fileURLWithPath: l.locations[0].path).appending(path: "library.vvault"); await l.syncNow(); var raw = try Data(contentsOf: theirs)
        if let r = raw.range(of: Data("\"epoch\":1".utf8)) { raw.replaceSubrange(r, with: Data("\"epoch\":9".utf8)); try raw.write(to: theirs); await l.syncNow(); SettingsWindow.shared.show(tab: "Storage"); await shot(SettingsWindow.shared.window, "09b-replaced", out); print("disputed: \(l.disputed.count) \(l.state)"); try await l.putBack(l.locations[0].id); print("put back: \(l.disputed.count)") } else { print("NO EPOCH") }
        await host(RemoveVideosSheet(), "10-remove-videos", out)
        await host(ChangeSheet(words: false) {}, "10-change-password", out, NSSize(width: 440, height: 320))
        HelpWindow.shared.show(topic: "passwords"); await shot(HelpWindow.shared.window, "11-help", out); AppInfo.showAbout(); await shot(NSApp.windows.first { $0.title.contains("About") }, "12-about", out)
        m.lock(); await shot(main, "13-locked", out); print("locked: \(l.state) videos in memory: \(l.videos.count)")
        do { try await m.unlock(password: "wrong wrong wrong"); print("WRONG PASSWORD ACCEPTED") } catch { print("wrong password: \(error.localizedDescription)") }
        // Locking during an import covers the window at once and closes the library when the import ends.
        try await m.unlock(password: pw); m.queue.pause(true); m.importFiles([fx.appending(path: "edit.mov")]); try await Task.sleep(for: .milliseconds(400)); if let d = m.queue.items.first(where: { if case .duplicate = $0.phase { true } else { false } }) { m.queue.retry(d.id, allowDuplicate: true) }
        try await Task.sleep(for: .milliseconds(300)); print("busy: \(m.queue.isBusy)"); m.lock(); print("covered: \(m.isCovered) open: \(m.isOpen)"); print("TITLES after locking: \(AppSettings.shared.showTitles)"); await shot(main, "14-locked-importing", out)
        let n = l.videos.count; m.queue.pause(false); await m.queue.finish(); print("imported behind lock: \(l.videos.count - n)"); for _ in 0..<20 where l.state == .open { try await Task.sleep(for: .seconds(1)) }; print("closed after import: \(l.state)")
        try await l.unlock(emergency: words.joined(separator: " ")); await shot(main, "15-after-emergency", out); m.lock(); print("SNAPSHOT DONE")
    }
}
#endif
