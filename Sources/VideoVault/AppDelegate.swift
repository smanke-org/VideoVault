import SwiftUI
import VaultCore

final class MainWindow {
    static let shared = MainWindow(); private(set) var window: NSWindow?
    func show() {
        if window == nil {
            let h = NSHostingController(rootView: RootView().environmentObject(AppModel.shared)); h.sizingOptions = []
            let w = NSWindow(contentViewController: h); w.title = "VideoVault"; w.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
            w.isRestorable = false; w.isReleasedWhenClosed = false; w.contentMinSize = NSSize(width: 640, height: 420)
            let s = NSScreen.main?.visibleFrame.size ?? NSSize(width: 1200, height: 800); w.setContentSize(NSSize(width: min(1000, s.width - 80), height: min(640, s.height - 80))); w.center(); w.setFrameAutosaveName("VideoVaultMain"); window = w
        }
        AppPresence.willShowWindow(); NSApp.activate(ignoringOtherApps: true); window?.makeKeyAndOrderFront(nil)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSMenuItemValidation {
    private var status: NSStatusItem?
    func applicationDidFinishLaunching(_ n: Notification) {
        AppPresence.followWindows(); AppAppearance.start(); NSApp.mainMenu = mainMenu(); AppPresence.applyDock(); AppModel.shared.start()
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength); item.button?.image = Self.icon; let m = NSMenu(); m.delegate = self; item.menu = m; status = item
        NotificationCenter.default.addObserver(forName: AppPresence.menuBarDidChange, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.status?.isVisible = MenuHub.shared.showsOwnIcon } }
        item.isVisible = MenuHub.shared.showsOwnIcon
        let atLogin = NSAppleEventManager.shared().currentAppleEvent?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
        if !atLogin { MainWindow.shared.show() }
        #if DEBUG
        Snapshot.runIfRequested()
        #endif
        guard !AppModel.isTest else { return }
        MenuHub.shared.start(menu: { [weak self] in let m = NSMenu(); self?.menuNeedsUpdate(m); return m }, icon: { Self.icon })
        AutoUpdater.shared.appBusyReason = { AppModel.shared.queue.isBusy ? "an import is running" : AppModel.shared.isOpen ? "the library is unlocked" : nil }
        AutoUpdater.shared.start(newInstall: AppModel.shared.library.state == .none)
    }
    private static var icon: NSImage? { let i = NSImage(systemSymbolName: "lock.rectangle.stack", accessibilityDescription: "VideoVault"); i?.isTemplate = true; return i }

    // MARK: Menus. They never name a video or a location.

    func menuNeedsUpdate(_ m: NSMenu) {
        m.removeAllItems(); m.autoenablesItems = false
        let q = AppModel.shared.queue, open = AppModel.shared.isOpen
        func add(_ t: String, _ s: Selector?, on: Bool = true) { let i = NSMenuItem(title: t, action: s, keyEquivalent: ""); i.target = self; i.isEnabled = on && s != nil; m.addItem(i) }
        add(q.isBusy ? (q.isPaused ? "Import paused" : "Importing \(q.items.count { !$0.isFinished }) videos") : open ? "Unlocked" : "Locked", nil); m.addItem(.separator())
        add("Open VideoVault", #selector(showMain)); add("Import…", #selector(importFiles), on: open); add("Lock Now", #selector(lockNow), on: open); m.addItem(.separator())
        add(UpdateAvailability.shared.pending.map { "Update to \($0)…" } ?? "Check for Updates…", #selector(checkForUpdates)); add("VideoVault Help", #selector(showHelp)); add("Settings…", #selector(showSettings)); add("About VideoVault", #selector(showAbout)); add("Our other apps…", #selector(otherApps)); m.addItem(.separator())
        add("Quit VideoVault", #selector(quit)); m.addItem(.separator()); add("VideoVault \(AppInfo.displayVersion)", nil)
    }
    private func mainMenu() -> NSMenu {
        let main = NSMenu()
        func menu(_ t: String, _ f: (NSMenu) -> Void) -> NSMenu { let i = NSMenuItem(), m = NSMenu(title: t); i.submenu = m; f(m); main.addItem(i); return m }
        func add(_ m: NSMenu, _ t: String, _ s: Selector, _ k: String = "", _ mods: NSEvent.ModifierFlags = .command, mine: Bool = true) { let i = NSMenuItem(title: t, action: s, keyEquivalent: k); i.keyEquivalentModifierMask = mods; if mine { i.target = self }; m.addItem(i) }
        _ = menu("VideoVault") { m in
            add(m, "About VideoVault", #selector(showAbout)); add(m, "Check for Updates…", #selector(checkForUpdates)); add(m, "Our Other Apps…", #selector(otherApps)); m.addItem(.separator()); add(m, "Settings…", #selector(showSettings), ","); m.addItem(.separator())
            add(m, "Lock Now", #selector(lockNow), "l", [.command, .control]); m.addItem(.separator()); add(m, "Hide VideoVault", #selector(NSApplication.hide(_:)), "h", mine: false); add(m, "Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option], mine: false); add(m, "Show All", #selector(NSApplication.unhideAllApplications(_:)), mine: false); m.addItem(.separator()); add(m, "Quit VideoVault", #selector(NSApplication.terminate(_:)), "q", mine: false) }
        _ = menu("File") { m in add(m, "Import…", #selector(importFiles), "o"); m.addItem(.separator()); add(m, "Close", #selector(NSWindow.performClose(_:)), "w", mine: false) }
        _ = menu("Edit") { m in add(m, "Undo", Selector(("undo:")), "z", mine: false); add(m, "Redo", Selector(("redo:")), "z", [.command, .shift], mine: false); m.addItem(.separator()); add(m, "Cut", #selector(NSText.cut(_:)), "x", mine: false); add(m, "Copy", #selector(NSText.copy(_:)), "c", mine: false); add(m, "Paste", #selector(NSText.paste(_:)), "v", mine: false); add(m, "Select All", #selector(NSText.selectAll(_:)), "a", mine: false) }
        _ = menu("View") { m in add(m, "Toggle Sidebar", #selector(NSSplitViewController.toggleSidebar(_:)), "s", [.command, .control], mine: false); add(m, "Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control], mine: false) }
        NSApp.windowsMenu = menu("Window") { m in add(m, "Minimize", #selector(NSWindow.performMiniaturize(_:)), "m", mine: false); add(m, "Zoom", #selector(NSWindow.performZoom(_:)), mine: false); m.addItem(.separator()); add(m, "VideoVault Library", #selector(showMain), "0") }
        NSApp.helpMenu = menu("Help") { m in add(m, "VideoVault Help", #selector(showHelp), "?") }
        return main
    }
    func validateMenuItem(_ i: NSMenuItem) -> Bool { i.action == #selector(lockNow) || i.action == #selector(importFiles) ? AppModel.shared.isOpen : true }
    @objc func showMain() { MainWindow.shared.show() }
    @objc func importFiles() { MainWindow.shared.show(); AppModel.shared.chooseFiles() }
    @objc func lockNow() { AppModel.shared.lock() }
    @objc func checkForUpdates() { UpdateController.checkForUpdates() }
    @objc func showHelp() { HelpWindow.shared.show() }
    @objc func showSettings() { SettingsWindow.shared.show() }
    @objc func showAbout() { AppPresence.willShowWindow(); NSApp.activate(ignoringOtherApps: true); AppInfo.showAbout() }
    @objc func otherApps() { if let u = URL(string: "https://stevemanke.com/") { NSWorkspace.shared.open(u) } }
    @objc func quit() { NSApp.terminate(nil) }

    func applicationShouldTerminateAfterLastWindowClosed(_ s: NSApplication) -> Bool { false }
    func applicationShouldHandleReopen(_ s: NSApplication, hasVisibleWindows f: Bool) -> Bool { MainWindow.shared.show(); if !AppPresence.showInDock && !AppPresence.showInMenuBar { SettingsWindow.shared.show() }; return false }
    func applicationDockMenu(_ s: NSApplication) -> NSMenu? { let m = AppPresence.dockMenu(title: "Settings…", target: self, action: #selector(showSettings)); if AppModel.shared.isOpen { let i = NSMenuItem(title: "Lock Now", action: #selector(lockNow), keyEquivalent: ""); i.target = self; m.addItem(i) }; return m }
    func application(_ a: NSApplication, open urls: [URL]) { MainWindow.shared.show(); AppModel.shared.importFiles(urls.filter(\.isFileURL)) }
    func applicationSupportsSecureRestorableState(_ a: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ s: NSApplication) -> NSApplication.TerminateReply {
        guard QuitConfirmation.reply() == .terminateNow else { return .terminateCancel }
        // A lost network drive must not keep the app from quitting.
        var answered = false; let answer = { if !answered { answered = true; NSApp.reply(toApplicationShouldTerminate: true) } }
        Task { await AppModel.shared.shutDown(); answer() }; Task { try? await Task.sleep(for: .seconds(15)); answer() }
        return .terminateLater
    }
}
