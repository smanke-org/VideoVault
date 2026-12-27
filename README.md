# VideoVault

A private, encrypted video library for the Mac. Videos go in with their picture, sound, subtitles and chapters untouched, and only VideoVault can open them, after you unlock it.

It is a personal app in development. The Mac library and player are done; streaming to other devices comes next. See [PLAN.md](PLAN.md).

## What works now

- **Encrypted library:** each video has its own key. Titles and all other details are encrypted too. No unencrypted copy touches a disk.
- **Unlocking:** a password, Touch ID, or eight emergency words that replace every other way in.
- **Import:** MKV, MP4, MOV, TS, AVI, WMV, WebM and more, copied without converting, then read back and compared with the original.
- **Storage:** several places at once, on this Mac, external drives or a NAS. Videos can be moved between them.
- **Another Mac:** open a storage folder there, and it takes the library over.

- **Playing:** every imported format, untouched, with multichannel sound, subtitles, chapters and speed. It resumes where you left off.
- **Organizing:** playlists that fill themselves, star ratings, tags, search and play history.
- **Thumbnails:** a picture and a silent 10-second clip, chosen on the Mac.
- **Backup:** an encrypted copy on another drive that another Mac can open.

## Build

Needs Xcode and `brew install ffmpeg openssl@3`.

```bash
./build_app.sh
```

The app is `.build/app/VideoVault.app`, with everything it needs inside.

## Test

```bash
Tools/test.sh
```

`Tools/snap.sh <folder>` walks a test build through every screen with a throwaway library and saves pictures.

## Layout

- `Sources/CMedia`: reads any container, copies tracks, and compares them. Also the password hashing call.
- `Sources/VaultCore`: encryption, passwords, catalog, locations, import. No screens.
- `Sources/VideoVault`: the app. `House` holds the parts shared with the other apps.
- `Phase0`: throwaway experiments, kept for their results.

## License

© 2026 Steve Manke. All rights reserved. The included open source libraries keep their own licenses, listed in `Resources/Licenses.txt`.
