extension Help {
    static var topics: [HelpTopic] { [
        HelpTopic(id: "getting-started", title: "Getting Started", symbol: "sparkles", blocks: [
            .text("VideoVault keeps your videos in an encrypted library that only this app can open, and only after you unlock it."),
            .heading("Set up"),
            .text("Choose Create a Library, pick a password, write down the eight emergency words, and choose where the videos will be stored."),
            .heading("Add videos"),
            .text("Drag files or folders onto the window, or choose File › Import. When a video says Imported and Verified, its encrypted copy has been read back and matches the original."),
            .tip("VideoVault never changes, moves or deletes your originals. Whether to keep them is up to you."),
        ]),
        HelpTopic(id: "importing", title: "Importing", symbol: "square.and.arrow.down", blocks: [
            .text("Pictures and sound are stored exactly as they are in the original, along with subtitles, their fonts, and chapters. Nothing is converted, and no unencrypted copy is written to any disk."),
            .text("A file that's already in the library is skipped. Choose Import Anyway next to it if you want a second copy."),
            .text("You can pause an import. If you quit, the video being copied is discarded and has to be imported again; finished videos are kept."),
            .text("If a track can't be stored, the import says so. Keep the original if you need that track."),
            .text("Copy-protected videos, such as store purchases and rentals, can't be imported."),
        ]),
        HelpTopic(id: "passwords", title: "Passwords and Touch ID", symbol: "key", blocks: [
            .text("Your everyday password opens the library on any Mac. Touch ID opens it on this Mac. If a fingerprint is added to this Mac, Touch ID stops working for the library until you enter the password and turn it on again."),
            .heading("Emergency words"),
            .text("Eight words, shown once, for when you can't use your password. Using them replaces the library's key, so you choose a new password and get new words, and the old ones stop working."),
            .tip("If you lose both the password and the words, nobody can open the library, including the people who made VideoVault."),
            .text("A copy of the library file made before you changed a password, such as one in a backup, still opens with the password it was made with."),
        ]),
        HelpTopic(id: "storage", title: "Storage", symbol: "externaldrive", blocks: [
            .text("The library can use several places at once: this Mac, external drives, and network drives. Each gets a folder named VideoVault. Leave that folder as it is; someone looking at it sees only the number of files, their sizes and their dates."),
            .text("When a drive isn't connected, its videos stay in the list, dimmed, and come back when it does."),
            .text("If you moved the folder and VideoVault can't find it, choose Locate in Settings › Storage."),
        ]),
        HelpTopic(id: "another-mac", title: "Moving to Another Mac", symbol: "macbook.and.iphone", blocks: [
            .text("On the new Mac, choose Open an Existing Library, pick a storage folder, and enter your password or emergency words. That Mac then holds the library, and the old one stops using it the next time it sees that storage."),
            .text("Videos stored on the old Mac's own drive need copying: copy its VideoVault folder to the new Mac, then choose Locate in Settings › Storage."),
            .tip("Finish imports on the old Mac first. Changes it makes after the move are not carried over."),
        ]),
        HelpTopic(id: "locking", title: "Locking", symbol: "lock", blocks: [
            .text("The library locks when the Mac sleeps, when its screen locks, after a time without use, and when you quit. If an import is running, the window locks at once and the library closes when the import is done."),
            .keys([("⌃⌘L", "Lock now"), ("⌘O", "Import"), ("⌘,", "Settings"), ("⌘?", "Help")]),
        ]),
        HelpTopic(id: "settings", title: "Settings", symbol: "gearshape", blocks: [
            .text("General: where VideoVault shows (Dock, menu bar, either, both or neither), opening at login, its appearance, asking before quitting, and updates."),
            .text("If you hide VideoVault from both the Dock and the menu bar, open it again from Applications or Spotlight to get back to it."),
            .text("Updates come from a private GitHub page. VideoVault asks through GitHub's gh tool, so that has to be installed and signed in on this Mac. Nothing about your library is ever sent."),
        ]),
    ] }
}
