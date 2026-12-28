# VideoVault

A private, encrypted video library for the Mac. Videos go in with their picture, sound, subtitles and chapters untouched, and only VideoVault can open them, after you unlock it.

It is a personal app in development. The Mac library and player are done. The iPhone, iPad and Apple TV players are built. Slow connections are handled and tested in simulators. The Vision Pro app is built and tested in the simulator. See [PLAN.md](PLAN.md).

## What works now

- **Encrypted library:** each video has its own key. Titles and all other details are encrypted too. No unencrypted copy touches a disk.
- **Unlocking:** a password, Touch ID, or eight emergency words that replace every other way in.
- **Import:** MKV, MP4, MOV, TS, AVI, WMV, WebM and more, copied without converting, then read back and compared with the original.
- **Storage:** several places at once, on this Mac, external drives or a NAS. Videos can be moved between them.
- **Another Mac:** open a storage folder there, and it takes the library over.

- **Playing:** every imported format, untouched, with multichannel sound, subtitles, chapters and speed. It resumes where you left off.
- **Organizing:** playlists that fill themselves, star ratings, tags, search and play history.
- **Thumbnails:** a picture and a silent 10-second clip, chosen on the Mac.
- **iPhone and iPad:** browse, search, rate and play from the Mac, opened with Face ID or Touch ID. Locks after a minute away. Nothing is stored on the device.
- **Slow connections:** starts at a quality the connection can carry, down to 360p, adapts while playing, and picks up again after a dropout. Separate limits for Wi-Fi and for cellular or VPN.
- **Library pictures:** right-click a playing video on the Mac, hold a finger on it on an iPhone or iPad, or use the picture button on an Apple TV.
- **Vision Pro:** open the library with Optic ID and play in the system's player, in a window or an environment. Pairs with a typed code.
- **Apple TV:** browse, rate and play from the Mac over an encrypted connection. Each session is approved with Face ID on the iPhone, which the TV can notify. A backup PIN is optional. Nothing is stored on the TV.
- **Other Macs:** a Mac can play from the one that holds the library instead of holding its own. It pairs with a typed code and opens with Touch ID, or the login password on a Mac without it. Nothing is stored there.
- **Sound:** every video starts muted, with an Unmute button on the picture.
- **Settings sync:** settings follow you through iCloud. Only settings: never anything about the library, where it is, or which devices are paired.
- **Command line and MCP:** `videovault status | lock | show | sync`. Nothing in it tells about the videos, and it can't unlock.
- **Updates:** checks this public page, and installs only releases signed by the same developer and notarized by Apple.
- **Backup:** an encrypted copy on another drive that another Mac can open.

## Build

Needs Xcode and `brew install ffmpeg openssl@3`.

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

`Tools/snap.sh <folder>` walks a test build through every screen with a throwaway library and saves pictures. `Tools/sim.sh <video>` pairs, unlocks and plays with a simulated iPhone and Apple TV; `DEVICE=<id>` uses a real Apple TV. `Tools/sim-mac.sh <video> <folder>` has one Mac copy play from another. `Tools/sim-phone.sh <video>` opens the library and plays on a simulated iPhone or iPad. `NET="1500 120 20-35"` puts it on a 1.5 Mbps line with a 120 ms round trip and an outage. `STAY=1` leaves either one running for trying by hand.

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
