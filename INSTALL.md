# Installing VideoVault

One Mac holds the library. Every other device plays from it. Install that Mac first.

| Device | How to install | Needs |
| --- | --- | --- |
| [Mac](#mac) | Download and drag to Applications | macOS 27, Apple silicon |
| [iPhone and iPad](#iphone-and-ipad) | One command, from a Mac with Xcode | iOS or iPadOS 26 |
| [Apple TV](#apple-tv) | One command, from a Mac with Xcode | tvOS 26 |
| [Apple Vision Pro](#apple-vision-pro) | One command, from a Mac with Xcode | visionOS 26 |

Only the Mac app is a ready-made download. Apple lets apps from outside the App Store onto the other devices only when they're signed with your own Apple Developer account, so those are built on your Mac and installed from there.

## Mac

### [⬇ Download VideoVault.dmg](https://github.com/smanke-org/VideoVault/releases/latest/download/VideoVault.dmg)

1. Open the disk image and drag VideoVault to Applications.
2. Open it and create a library. On your other Macs, choose Play from Another Mac instead.
3. It updates itself.

## Before the other devices

Do this once, on a Mac:

1. Install Xcode from the App Store, open it, and sign in with your Apple Developer account in Settings › Accounts. Membership is paid, because the iPhone, iPad and Vision Pro apps use iCloud to sync their settings.
2. Install [Homebrew](https://brew.sh), then:

   ```bash
   brew install xcodegen
   ```

3. Get the source:

   ```bash
   git clone https://github.com/smanke-org/VideoVault.git
   ```

   ```bash
   cd VideoVault
   ```

4. Find your team ID at [developer.apple.com](https://developer.apple.com/account) under Membership details. In the commands below, replace `ABCDE12345` with it, `com.example` with a prefix of your own, and the device's name with yours. To see the names, run `xcrun devicectl list devices`.

To update later, run `git pull` and the same command again.

## iPhone and iPad

1. Connect it to the Mac with a cable, unlock it, and tap Trust.
2. On the device, turn on Settings › Privacy & Security › Developer Mode, and let it restart.
3. Install:

   ```bash
   TEAM=ABCDE12345 ID=com.example Tools/install-device.sh phone "My iPhone"
   ```

4. Open VideoVault and scan a code. The code is on the Mac that holds the library, in Settings › Devices › Pair a Device, or on any device that's already paired, under Devices › Add a Device.

## Apple TV

1. On the Apple TV, open Settings › Remotes and Devices › Remote App and Devices. In Xcode, open Window › Devices and Simulators, choose the Apple TV, click Pair, and type the code it shows.
2. Install:

   ```bash
   TEAM=ABCDE12345 ID=com.example Tools/install-device.sh tv "My Apple TV"
   ```

3. Open VideoVault and scan its code with a paired iPhone or iPad, or choose Type a Code Instead.

## Apple Vision Pro

1. On the Vision Pro, open Settings › General › Remote Devices. In Xcode, open Window › Devices and Simulators, choose the Vision Pro, click Pair, and type the code it shows. Then turn on Settings › Privacy & Security › Developer Mode.
2. Install:

   ```bash
   TEAM=ABCDE12345 ID=com.example Tools/install-device.sh vision "My Vision Pro"
   ```

3. Open VideoVault and type a code. Apps can't use the cameras there, so it can't scan one.
