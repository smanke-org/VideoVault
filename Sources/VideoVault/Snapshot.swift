#if DEBUG
import SwiftUI
import VaultCore

/// Test builds only: walks a throwaway library through every screen and saves a picture of each. Needs VIDEOVAULT_TEST_DIR, so it can
/// never touch the real library.
enum Snapshot {
    static func runIfRequested() {
        let e = ProcessInfo.processInfo.environment; guard AppModel.isTest, let out = e["VIDEOVAULT_SHOTS"], let fx = e["VV_FIXTURES"] else { return }
        setvbuf(stdout, nil, _IOLBF, 0)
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
    static func host(_ v: some View, _ name: String, _ out: URL, _ size: NSSize = NSSize(width: 640, height: 520)) async {
        let w = NSWindow(contentViewController: NSHostingController(rootView: v.environmentObject(AppModel.shared))); w.setContentSize(size); w.isReleasedWhenClosed = false; w.orderBack(nil); await shot(w, name, out); w.close()
    }
    static func run(_ out: URL, _ fx: URL) async throws {
        let m = AppModel.shared, l = m.library, words = ["river", "copper", "lantern", "maple", "orbit", "velvet", "harbor", "pencil"], pw = "test library password", main = MainWindow.shared.window
        let disk = URL(fileURLWithPath: ProcessInfo.processInfo.environment["VIDEOVAULT_TEST_DIR"]!)
        func dir(_ n: String) throws -> URL { let u = disk.appending(path: n); try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true); return u }
        await shot(main, "01-welcome", out); await host(CreateView {}, "02-password", out)
        await host(Page(symbol: "lifepreserver", title: "Emergency Words", text: "If you ever lose your password, these eight words are the only other way in.") { EmergencyWords(words: words, busy: false) {} }, "03-words", out)
        await host(OpenView {}, "04-open", out)
        try await l.create(password: pw, emergency: words, firstLocation: dir("Studio Drive")); await shot(main, "05-empty", out)
        try await l.addLocation(dir("Media NAS")); m.importFiles([fx]); try await Task.sleep(for: .milliseconds(300)); await shot(main, "06-importing", out); await m.queue.finish(); await shot(main, "07-imported", out)
        m.importFiles([fx.appending(path: "old.avi")]); try await Task.sleep(for: .seconds(1)); m.queue.clearFinished()
        for (v, t) in zip(l.videos, ["Harbor at Dawn", "Family Trip", "Garden Tour", "Workshop", "Concert", "Beach Day"]) { try l.rename(v.id, to: t) }
        try await l.move([l.videos[0].id], to: l.locations.first { $0.id != l.videos[0].location }!.id); await shot(main, "08-library", out)
        for t in ["General", "Security", "Storage"] { SettingsWindow.shared.show(tab: t); await shot(SettingsWindow.shared.window, "09-settings-\(t.lowercased())", out) }
        await host(ChangeSheet(words: false) {}, "10-change-password", out, NSSize(width: 440, height: 320))
        HelpWindow.shared.show(topic: "passwords"); await shot(HelpWindow.shared.window, "11-help", out); AppInfo.showAbout(); await shot(NSApp.windows.first { $0.title.contains("About") }, "12-about", out)
        m.lock(); await shot(main, "13-locked", out); print("locked: \(l.state) videos in memory: \(l.videos.count)")
        do { try await m.unlock(password: "wrong wrong wrong"); print("WRONG PASSWORD ACCEPTED") } catch { print("wrong password: \(error.localizedDescription)") }
        // Locking during an import covers the window at once and closes the library when the import ends.
        try await m.unlock(password: pw); m.queue.pause(true); m.importFiles([fx.appending(path: "edit.mov")]); try await Task.sleep(for: .milliseconds(400)); if let d = m.queue.items.first(where: { if case .duplicate = $0.phase { true } else { false } }) { m.queue.retry(d.id, allowDuplicate: true) }
        try await Task.sleep(for: .milliseconds(300)); print("busy: \(m.queue.isBusy)"); m.lock(); print("covered: \(m.isCovered) open: \(m.isOpen)"); await shot(main, "14-locked-importing", out)
        let n = l.videos.count; m.queue.pause(false); await m.queue.finish(); print("imported behind lock: \(l.videos.count - n)"); try await Task.sleep(for: .seconds(6)); print("closed after import: \(l.state)")
        try await l.unlock(emergency: words.joined(separator: " ")); await shot(main, "15-after-emergency", out); m.lock(); print("SNAPSHOT DONE")
    }
}
#endif
