# VideoVault

A private, encrypted video library for the Mac. Videos go in with their picture, sound, subtitles and chapters untouched, and only VideoVault can open them, after you unlock it.

One Mac holds the library; your other Macs, iPhone, iPad, Apple TV and Vision Pro play from it. It is a personal app in development. See [PLAN.md](PLAN.md).

![The library on a Mac](docs/videovault-mac-library.webp)

## Download

### [⬇ Download VideoVault.dmg](https://github.com/smanke-org/VideoVault/releases/latest/download/VideoVault.dmg)

Needs macOS 27 on Apple silicon.

1. Open the disk image and drag VideoVault to Applications.
2. Open VideoVault and create a library, or choose Play from Another Mac.
3. It updates itself from this page. Choose how in Settings › General.

| Device | Install |
| --- | --- |
| Mac | [Download](https://github.com/smanke-org/VideoVault/releases/latest/download/VideoVault.dmg) |
| iPhone and iPad | [Install guide](INSTALL.md#iphone-and-ipad) |
| Apple TV | [Install guide](INSTALL.md#apple-tv) |
| Apple Vision Pro | [Install guide](INSTALL.md#apple-vision-pro) |

Only the Mac app is a ready-made download. The others are built and installed with one command, signed with your own Apple Developer account.

## What works now

- **Encrypted library:** each video has its own key. Titles and all other details are encrypted too. No unencrypted copy touches a disk.
- **Unlocking:** a password, Touch ID, or eight emergency words that replace every other way in.
- **Import:** MKV, MP4, MOV, TS, AVI, WMV, WebM and more, copied without converting, then read back and compared with the original.
- **Storage:** several places at once, on this Mac, external drives or a NAS. Videos can be moved between them.
- **Another Mac:** open a storage folder there, and it takes the library over.

- **Playing:** every imported format, untouched, with multichannel sound, subtitles, chapters and speed. It resumes where you left off.
- **Organizing:** playlists that fill themselves, star ratings, tags, search and play history.
- **Finished videos:** a filter in every app hides what you've played to the end. Searching still finds it. Marks tell unwatched, in-progress and finished videos apart.
- **Hidden by default:** thumbnails and titles stay blank until you click the eye next to the gear, and hide again after each unlocking. A setting on each device keeps them showing instead.
- **Thumbnails:** a picture and a silent 10-second clip, chosen on the Mac. Right-click a video, or press and hold it, for a new random one.
- **iPhone and iPad:** browse, search, rate and play from the Mac, opened with Face ID or Touch ID. Locks after a minute away. Nothing is stored on the device.
- **Slow connections:** starts at a quality the connection can carry, down to 360p, adapts while playing, and picks up again after a dropout. Separate limits for Wi-Fi and for cellular or VPN.
- **Library pictures:** right-click a playing video on the Mac, hold a finger on it on an iPhone or iPad, or use the picture button on an Apple TV.
- **Vision Pro:** open the library with Optic ID and play in the system's player, in a window or an environment. A paired iPhone or iPad nearby offers to add it: both show a number, and you confirm that it matches. A typed code works too.
- **Apple TV:** browse, rate and play from the Mac over an encrypted connection. Each session is approved with Face ID on the iPhone, which the TV can notify. A backup PIN is optional. Nothing is stored on the TV.
- **Other Macs:** a Mac can play from the one that holds the library instead of holding its own. It pairs by showing a QR code to a paired iPhone or iPad, or with a typed code, and opens with Touch ID. Without it, a paired iPhone or iPad, or an Apple Watch, approves instead; the login password never does. Nothing is stored there. It can also send its own videos to the library, encrypted all the way, and goes on by itself after a dropped connection.
- **Devices look after devices:** a new iPhone, iPad, Mac or Apple TV shows a QR code, and a paired iPhone or iPad scans it to add it. Without one at hand, any device with the library open can show a code to scan or type instead. Any of them can also remove the ones you no longer use. You confirm each change with Face ID, Touch ID or Optic ID (to add a device, an iPhone or iPad also takes its passcode if that fails); an Apple TV, or a Mac without Touch ID, asks a paired iPhone or iPad. A removed device is cut off at once.
- **Sound:** every video starts muted, with an Unmute button on the picture.
- **Settings sync:** settings follow you through iCloud. Only settings: never anything about the library, where it is, or which devices are paired.
- **Command line and MCP:** `videovault status | lock | show | sync`. Nothing in it tells about the videos, and it can't unlock.
- **Always available:** paired devices can open the library whenever VideoVault is running on the Mac that holds it, even if nobody has unlocked it there.
- **Updates:** checks this public page, and installs only releases signed by the same developer and notarized by Apple.
- **Backup:** an encrypted copy on another drive that another Mac can open.

## On your devices

The videos in these pictures were made for them.

**iPhone:** the library, one video, and playing it.

![VideoVault on an iPhone](docs/videovault-iphone.webp)

**iPad**

<img src="docs/videovault-ipad.webp" alt="VideoVault on an iPad" width="450">

**Apple TV**

![VideoVault on an Apple TV](docs/videovault-apple-tv.webp)

**Apple Vision Pro**

![VideoVault on an Apple Vision Pro](docs/videovault-vision.jpg)

**Devices:** any device with the library open can add, rename and remove the others.

![The paired devices on an Apple TV](docs/videovault-devices.webp)

## Build

Needs Xcode, `brew install dav1d openssl@3`, and the [FFmpeg 8.1.1 source](https://ffmpeg.org/releases/ffmpeg-8.1.1.tar.xz), which is built once without its GPL parts. The tests also need `brew install ffmpeg` to make their sample videos.

```bash
Tools/build-ffmpeg.sh ffmpeg-8.1.1.tar.xz
```

```bash
./build_app.sh
```

The app is `.build/app/VideoVault.app`, with everything it needs inside.

The Apple TV and iPhone apps need `brew install xcodegen` and an Apple developer team (set in `Devices/project.yml`):

```bash
CONFIG=Release Tools/build_devices.sh device
```

## Test

```bash
Tools/test.sh
```

`Tools/snap.sh <folder>` walks a test build through every screen with a throwaway library and saves pictures. `Tools/sim.sh <video>` pairs, unlocks and plays with a simulated iPhone and Apple TV; `DEVICE=<id>` uses a real Apple TV. `Tools/sim-mac.sh <video> <folder>` has one Mac copy play from another. `Tools/sim-devices.sh <video>` has simulated devices add and remove each other. `Tools/sim-scan.sh <video>` has new devices show a code and a simulated iPhone scan it. `Tools/sim-phone.sh <video>` opens the library and plays on a simulated iPhone or iPad. `NET="1500 120 20-35"` puts it on a 1.5 Mbps line with a 120 ms round trip and an outage. `STAY=1` leaves either one running for trying by hand.

## Layout

- `Sources/CMedia`: reads any container, copies tracks, and compares them. Also the password hashing call.
- `Sources/VaultCore`: encryption, passwords, catalog, locations, import. No screens.
- `Sources/VideoVault`: the app. `House` holds the parts shared with the other apps.
- `Sources/Link`: the encrypted connection and pairing, shared by the Mac, Apple TV and iPhone.
- `Sources/MacClient`: playing from another Mac. Its `Players` folder is a link to the device apps' own.
- `Devices`: the Apple TV app and the iPhone and iPad app.
- `Phase0`: throwaway experiments, kept for their results.

## License

© 2026 Steve Manke. All rights reserved. The included open source libraries keep their own licenses, listed in `Resources/Licenses.txt`.
