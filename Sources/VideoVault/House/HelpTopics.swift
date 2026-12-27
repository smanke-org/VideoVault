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
        HelpTopic(id: "playing", title: "Playing Videos", symbol: "play.circle", blocks: [
            .text("A video opens at 100%: one video pixel for each screen pixel. One that's bigger than the screen is made to fit, and a very small one is enlarged a little so the controls fit. The library window gets its own size back when you close the video."),
            .text("Double-click a video to play it. It starts where you left off, or from the beginning once you've seen 95 percent of it. Everything is decoded inside VideoVault and in memory only."),
            .keys([("Space", "Play or pause"), ("← →", "Back or forward 10 seconds"), ("↑ ↓", "Volume"), ("F", "Full screen"), ("M", "Mute"), ("⌘1 to ⌘5", "Rate"), ("Esc", "Back to the library")]),
            .text("The buttons at the bottom right choose the sound track, subtitles, chapter and speed. The More button can use the current picture as the thumbnail, or start the clip there."),
            .text("Subtitles are drawn in one clear style. Bold, italics and position are kept; special fonts and colors aren't."),
        ]),
        HelpTopic(id: "organizing", title: "Playlists, Ratings and Tags", symbol: "star", blocks: [
            .text("The playlists in the sidebar fill themselves. Each star playlist holds exactly that rating. Last Import is the most recent import you started."),
            .text("Click the stars under a video to rate it, and the same star again to clear it. Right-click to add tags, mark it watched, or change its thumbnail. ⌘I shows its details and play history."),
            .text("A video counts as watched after 30 seconds of playing."),
            .text("VideoVault picks each thumbnail and a silent 10-second clip by itself, on this Mac. Point at a video to see the clip."),
        ]),
        HelpTopic(id: "backup", title: "Backup", symbol: "externaldrive.badge.timemachine", blocks: [
            .text("Choose a folder on another drive in Settings › Storage. VideoVault copies new videos there once a day and after imports, still encrypted, and checks each copy. Only what's new is copied."),
            .text("Videos you delete are removed from the backup the next time it runs."),
            .heading("If a drive is lost"),
            .text("On the same Mac, choose Use as Storage next to the backup. On another Mac, choose Open an Existing Library and pick the backup folder."),
        ]),
        HelpTopic(id: "passwords", title: "Passwords and Touch ID", symbol: "key", blocks: [
            .text("Your everyday password opens the library on any Mac. Touch ID opens it on this Mac. If a fingerprint is added to this Mac, Touch ID stops working for the library until you enter the password and turn it on again."),
            .heading("Emergency words"),
            .text("Eight words, shown once, for when you can't use your password. Using them replaces the library's key, so you choose a new password and get new words, and the old ones stop working."),
            .tip("If you lose both the password and the words, nobody can open the library, including the people who made VideoVault."),
            .text("An older copy of the library file, such as one in a disk snapshot, still opens with the password it was made with. It can't open anything saved after the change, because changing the password, changing the emergency words, or removing an iPhone gives the library a new key."),
        ]),
        HelpTopic(id: "storage", title: "Storage", symbol: "externaldrive", blocks: [
            .text("The library can use several places at once: this Mac, external drives, and network drives. Each gets a folder named VideoVault. Leave that folder as it is; someone looking at it sees only the number of files, their sizes and their dates."),
            .text("When a drive isn't connected, its videos stay in the list, dimmed, and come back when it does."),
            .text("If you moved the folder and VideoVault can't find it, choose Locate in Settings › Storage."),
        ]),
        HelpTopic(id: "devices", title: "Apple TV and iPhone", symbol: "appletv", blocks: [
            .text("Apple TVs play from this Mac. Your iPhone lets them in. Nothing is stored on either one, and nothing goes through the internet."),
            .text("1. In Settings › Devices, click Pair an iPhone and scan the code with VideoVault on the iPhone."),
            .text("2. Check the name and click Pair on the Mac."),
            .text("3. Open VideoVault on the Apple TV. On the iPhone, choose Add Apple TV and scan the code on the TV."),
            .text("Each time you open VideoVault on an Apple TV, it asks your iPhone. Open VideoVault there and confirm with Face ID. This works when the library is locked too: it opens for the TV while the window on this Mac stays locked."),
            .text("The TV locks when you leave the app and after 30 minutes without use. With a PIN, you can also open it from the TV while the library is open on this Mac."),
            .text("If the connection can't keep up, the picture is converted to a smaller size as you watch. You can pick the quality, subtitles and a rating from the player's controls."),
            .heading("Audio on your devices"),
            .text("Apple devices can't play some sound formats, such as DTS and TrueHD. The Mac converts those while a video plays. To do it ahead of time, right-click one or more videos and choose Convert Audio for Devices, or turn on Convert audio when importing in Settings › Devices."),
            .text("The original sound is always kept, and this Mac keeps playing it. Converted sound needs extra space: roughly 1 to 2 GB an hour for each surround track. Choose Remove Converted Audio to get the space back. ⌘I shows whether a video's sound is converted."),
            .text("Lost a device? Remove it in Settings › Devices. If you use the emergency words, every device has to be paired again."),
            .tip("If a device can't connect, check that this Mac is awake and that its firewall allows VideoVault to receive connections."),
        ]),
        HelpTopic(id: "another-mac", title: "Moving to Another Mac", symbol: "macbook.and.iphone", blocks: [
            .text("On the new Mac, choose Open an Existing Library, pick a storage folder, and enter your password or emergency words. That Mac then holds the library, and the old one stops using it the next time it sees that storage."),
            .text("Videos stored on the old Mac's own drive need copying: copy its VideoVault folder to the new Mac, then choose Locate in Settings › Storage."),
            .tip("Finish imports on the old Mac first. Changes it makes after the move are not carried over."),
        ]),
        HelpTopic(id: "locking", title: "Locking", symbol: "lock", blocks: [
            .text("The library locks when the Mac sleeps, when its screen locks, after a time without use, and when you quit. Playing a video counts as use. If an import is running, or a TV is connected, the window locks at once and the library closes when that is done. Putting the Mac to sleep ends TV connections too."),
            .keys([("⌃⌘L", "Lock now"), ("⌘O", "Import"), ("⌘,", "Settings"), ("⌘?", "Help")]),
        ]),
        HelpTopic(id: "settings", title: "Settings", symbol: "gearshape", blocks: [
            .text("Open Settings with the gear in the library window's toolbar, or press ⌘,."),
            .text("General: where VideoVault shows (Dock, menu bar, either, both or neither), opening at login, its appearance, asking before quitting, and updates."),
            .text("If you hide VideoVault from both the Dock and the menu bar, open it again from Applications or Spotlight to get back to it."),
            .text("Updates come from a private GitHub page. VideoVault asks through GitHub's gh tool, so that has to be installed and signed in on this Mac. Nothing about your library is ever sent."),
        ]),
    ] }
}
