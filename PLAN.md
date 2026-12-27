# VideoVault: plan

Written 2026-12-26. Phase 0 test results are in [Phase0/RESULTS.md](Phase0/RESULTS.md); its iPhone checks were skipped and move to phase 3. Phase 1, the Mac library, and phase 2, the Mac player, are built. Phase 3 is built, with Convert Audio. The Bedroom Apple TV plays 4K HDR untouched and the Living Room one plays 4K; HDR there needs Match Content turned on, and an iPhone is paired. Phase 4, the iPhone and iPad player, phase 5, slow networks, and phase 6, Vision Pro, are built. The Vision Pro app has only run in the simulator. Real use over the VPN on cellular still has to be tried.

A private, encrypted video library hosted on a Mac and played on Mac, iPhone, iPad, Apple TV, and Vision Pro. One user. No cloud, no App Store.

## 1. Decisions so far

| Topic | Decision |
|---|---|
| Host | Any Apple silicon Mac, chosen at setup and changeable later. It holds the catalog and serves every other device |
| Video storage | Internal drive, external drive, or NAS, in any mix |
| Devices | Stream only. No downloads, and nothing about the library stored on the device |
| Largest video | 1 TB. Unusual, but supported |
| Formats | Accept all common formats, including MKV |
| Audio | Imported untouched. Converting is the user's choice |
| Slow networks | The Mac converts to a lower quality while streaming |
| Away from home | Through the existing VPN. The Mac is never exposed to the internet |
| Originals | The app never moves, changes, or deletes them |
| Export | None, including with the emergency password |
| Passwords | Everyday password plus an emergency ("break glass") password |
| Installation | Development mode, from Xcode |

## 2. How it fits together

- **Host Mac:** imports, encrypts, stores the catalog, makes thumbnails, converts, and serves streams.
- **Players:** iPhone, iPad, Apple TV, Vision Pro, and any other Mac. They browse, rate, and play by asking the host.
- **One source of truth:** ratings, history, and positions live only on the host, so there are no sync conflicts. If the connection drops mid-video, the player keeps the position in memory and sends it when it reconnects.

### Choosing and moving the host

- The same Mac app runs as host or player. The choice is made on first launch, and nothing in the design depends on a particular Mac.
- To move the host, open the library on the new Mac with the everyday password and make it the host. Videos on a NAS or external drive stay where they are. Videos on the old Mac's internal drive are copied over, still encrypted.
- A Mac gives up its library only for a file its own key can open. If a drive or NAS holds a library file it can't confirm, it keeps the library, leaves that file alone, and asks in Settings › Storage.
- An older copy isn't accepted while a newer one is connected.
- Paired devices carry over and only need the new address. Touch ID is set up again on the new Mac.
- Only one Mac can be host at a time. The old one becomes a player, so the catalog cannot split in two.

The host Mac must be on, awake, and logged in, with the app running. The app can start at login and keep the Mac awake while streaming.

The host will be always on.

## 3. Encryption

- Each video has its own random key and is stored as individually encrypted and authenticated chunks (AES-256-GCM). Any point can be read without decrypting the rest, so seeking stays fast. Tampered, swapped, or missing chunks are detected.
- Stored files have random names. Titles, dates, thumbnails, clips, ratings, and history are all encrypted.
- Decryption happens in memory. No decrypted video, thumbnail, or temporary file is written to disk, including during import and conversion.
- Someone with access to the drive or NAS can see only the number of files, their sizes, and their dates.

### Keys and unlocking

One random library key protects everything. It is never stored unprotected. Separately locked copies exist for:

1. The everyday password
2. The emergency password
3. Touch ID on the host Mac
4. Each paired device, released by Face ID, Touch ID, or Optic ID

Changing the password, changing the emergency words, or removing an iPhone gives the library a new key, so an older copy of the library file can't read anything saved afterward. Videos have keys of their own and are never re-encrypted. Each password unlocks a private key and the library key is sealed to its public half, which is why the key can change without asking for the other password. An older copy still opens with the password it was made with, and shows what the library held then.

Files used while the library is locked (paired devices, the host's own key, Touch ID) are sealed with a secret in the login keychain that belongs to this app, so another program on the Mac can't use them. Players receive decrypted video over the encrypted connection and never hold a library or video key. An approved device can unlock the host remotely, so a locked host does not block streaming.

### Emergency password

- Eight random words, generated by the app, shown once to print, and never stored. Setup requires typing it back.
- Works only on a Mac, including a replacement Mac opening the library.
- Using it unlocks the library, unpairs every device, and requires a new everyday password and a new emergency password.
- If both passwords are lost and no device can unlock the library, the library cannot be recovered.

## 4. Access on each device

| Device | Unlock | Fallback |
|---|---|---|
| Mac | Touch ID | Everyday password |
| iPhone, iPad | Face ID or Touch ID | None: pair it again from the Mac |
| Vision Pro | Optic ID | Everyday password |
| Apple TV | Approve on iPhone with Face ID | Optional PIN, with limited attempts, offered only when one is set |

- Pairing: scan a code shown on the host, or type it on a Vision Pro, then approve on the host. The Apple TV shows a code to scan with the iPhone.
- Locks on sleep, when leaving the app, and after a set idle time. Playback does not count as idle.
- Adding a new face or fingerprint to a device requires the password again.
- Contents are hidden in the app switcher. No titles in Spotlight, notifications, the Lock Screen, or logs.
- Screenshots and screen recordings by the unlocked user cannot be fully prevented.

## 5. Storage

- The library can span several locations. Each video records where it is, and the app can move videos between locations.
- The catalog stays on the host's internal drive, because databases are unreliable over network shares. An encrypted copy of it is saved to each storage location, so a replacement Mac can open the library.
- If a drive or NAS is disconnected, its videos stay in the library, marked unavailable, and return when it reconnects.
- NAS videos travel twice: NAS to Mac, then Mac to player. Wired Ethernet for both the NAS and the Mac is strongly recommended.
- **Backup:** incremental encrypted copy of the library to a second location. This matters because there is no export: if an original is deleted, the library holds the only copy.

## 6. Import and formats

1. Drop files or folders on the Mac app.
2. Check for duplicates and inspect the video, audio, and subtitle tracks.
3. Copy every track untouched into the encrypted library.
4. Read the encrypted copy back from the disk and compare every track with the original.
5. Make the thumbnail and clip.
   Large imports can be paused and resumed, and check free space first.
6. Report "Imported and verified". What happens to the original is up to the user.

| Content | Handling |
|---|---|
| All video, including AV1, VP9, WMV, DivX, MPEG-2 and ProRes | Stored untouched, from MKV or any other container. Whatever a device can't play is converted live while it plays, so nothing is lost at import |
| All audio, including DTS and TrueHD | Copied untouched. See Audio below |
| HDR10, HLG | Kept |
| Dolby Vision | Kept where supported. Blu-ray versions are converted or fall back to HDR10 |
| Subtitles, their fonts, and chapters | Stored untouched. Text is shown by the player; image and styled ones are drawn by the app over the video |

### Audio

- Every audio track is stored exactly as it came in.
- Apple's player cannot play some formats, mainly DTS and TrueHD. For those, the Mac converts the audio live during playback, in memory, to a supported multichannel format. The video and the stored audio are not changed.
- **Convert Audio** is optional: for one video, a selection, or automatically at import (off by default). The converted sound is saved in its own encrypted file beside the video, holding exactly the lossless pieces the Mac would otherwise make live, so the video's own file is never rewritten. The Mac does it in the background and carries on after a lock or a restart.
- The original track is always kept, and the Mac keeps playing it. Removing the converted sound gives its space back.
- TrueHD Atmos and DTS:X lose height effects whenever they are converted, live or permanently. The untouched track keeps them.

Multiple audio tracks, subtitle tracks, and chapters are kept. DRM-protected files (such as store purchases and rentals) cannot be imported.

## 7. Streaming

- **Original quality** whenever the connection can carry it: the video is sent unchanged over the encrypted connection. If the audio needs live conversion, the Mac sends converted audio alongside the original video.
- **How it is delivered:** the Mac prepares short pieces on request (HLS) and the player switches quality by itself. Playback on the host Mac reads the encrypted file directly and decodes every format inside the app, so nothing is converted, served or written.
- **HDR and SDR:** both are offered, because a non-HDR display refuses an HDR-only stream.
- **Audio on slow links:** the lowest qualities use compact stereo.
- **Very large files:** a 1 TB, 3-hour video averages about 740 Mbps, more than Wi-Fi reliably carries. It plays untouched on the host or over fast wired networks, and at reduced quality elsewhere.
- **Reduced quality** when it cannot: the Mac converts live with its hardware video encoder, about 1080p, 720p, 480p, or 360p. The result is held in memory and never saved.
- Automatic by default, with a manual choice in the player. Separate limits for home and away.
- All traffic uses a mutually authenticated, encrypted connection that only paired devices can open, inside the VPN when away.
- Players remember the host's address, because automatic discovery does not normally cross a VPN.

## 8. Library features

**Playlists**
- All Videos
- Last Import (the most recent import action)
- Added in the Last 30 Days
- Added in the Last 90 Days
- 1, 2, 3, 4, and 5 Stars, each an exact match
- Suggested extras: Unwatched, Continue Watching, Recently Played, Unrated

**Tracking, per video**
- Ever played: set after 30 seconds of playback
- Play history: date, device, and how much was watched
- Last position: resumes there, and resets once 95% is watched

**Thumbnails**
- On-device analysis picks a sharp, well-composed frame and avoids black frames, credits, and blur. The clip starts just before that frame.
- A silent 10-second clip is made at the same time.
- Global setting for image or clip, with a per-video override. Any frame or clip start can be chosen by hand.
- Clips play on hover (Mac), focus (Apple TV), long press (iPhone, iPad), and pinch and hold (Vision Pro, which does not tell apps where the user is looking).

**Also:** search, sort, tags, title editing, and deletion from the library with confirmation.

**Backup:** one folder on another drive, updated once a day and after imports. It holds the encrypted videos and the library file, so another Mac can open it directly. It mirrors the library: deleted videos leave it at the next backup.

**Subtitles:** drawn in one clear style. Bold, italics and position are kept; special fonts, colors and effects are not. Dolby Vision plays as its HDR10 base; files without one (profile 5) will show wrong colors.

## 9. Deliberately left out

Cloud sync, analytics, online movie lookups, HabitLens reporting, export, downloads, and AirPlay video (each device plays directly instead).

The app has the usual features of the other apps: updates, About, What's New, Help, Settings, appearance, Dock and menu bar choices, open at login, ask before quitting, and a place in ToolHUD's menu. Two are left out on purpose, because they would move information out of the vault: settings sync through iCloud, and the command line for agents. Menus, logs and preferences never name a video or a location.

The repository is private, so updates are fetched through GitHub's `gh` tool, which has to be signed in on that Mac.

## 10. Build order

| Phase | Result | Done when |
|---|---|---|
| 0. Proofs | Small tests of the risky parts | Encrypted 4K HDR plays and seeks smoothly from a local drive and a NAS. MKV imports with no decrypted temporary file. Live conversion plays on a phone. DTS and TrueHD convert live and stay in sync, including after seeking. Apple TV unlocks from the iPhone |
| 1. Mac library | Encryption, passwords, import, storage locations | Library survives restart, a disconnected drive, a move to another host Mac, and an emergency unlock on a second Mac |
| 2. Mac player | Playback, playlists, ratings, history, thumbnails, backup | The Mac app is useful by itself |
| 3. Host and Apple TV | Pairing, streaming, unlock from iPhone (a small approval-only iPhone app) | 4K HDR streams to both TVs |
| 4. iPhone and iPad | Full players | Works at home |
| 5. Slow networks | Live conversion and quality control | Watchable over the VPN on cellular |
| 6. Vision Pro | Native player | Optic ID, playback, and clips work |

**How phase 3 is built**

- Each device has its own key and certificate. The Mac accepts only paired ones (TLS 1.3, both sides checked). Nothing listens until a first device is being paired.
- The iPhone pairs by scanning a one-time code on the Mac, and the Mac asks before accepting it. An Apple TV shows a code that a paired iPhone scans and signs with Face ID.
- To open the library for a TV, the iPhone signs with Face ID. If the library is locked, the iPhone also helps the Mac unwrap its key. Neither the iPhone nor the TV ever receives the library key.
- The TV gets a random pass that ends when it leaves, goes quiet, or the Mac sleeps.
- Video goes out as short pieces made in memory. The TV app covers its screen before the system saves a picture of it.

**How phase 4 is built**

- The iPhone and iPad share the Apple TV's code for the connection, the library and playback (`Devices/Players`). Only the screens differ.
- Opening the library uses the same signed request that opens it for a TV, so it works while the Mac is locked. A short absence pauses the video; after a minute the app locks.
- The player is VideoVault's own. No AirPlay, no picture in picture, and nothing on the lock screen, since those would show titles or video outside the app.
- Every player can change a video's library picture or where its clip starts.

**How phase 5 is built**

- Before playing, the device asks the Mac for a little noise and times it. The Mac then lists the versions that fit first, and the player starts with one of those.
- The Mac makes the next three pieces before they're asked for. Otherwise the player takes the wait for a conversion for a slow connection and drops the quality for no reason.
- When the Mac goes silent or playback fails, the device makes new connections and goes on from the same place, for up to 140 seconds. After 150 the Mac locks a silent device out.
- "Away" means the connection runs over cellular or a VPN, as reported by the system.
- Measured in simulators with a 65 Mbps 4K HDR film: at 6 Mbps it starts in 2.6 seconds and settles at 480p; at 1.5 Mbps it starts in 5 seconds at 360p. No stalls. A 15-second outage recovers by itself.

The security design gets a separate review after phase 1, before real videos go in.

**How phase 6 is built**

- **One app, two platforms:** the Vision Pro app uses the iPhone app's code for pairing, Optic ID and the library, with the iPad's sidebar layout. Only the player and the pairing screen are its own.
- **Player:** the system's own, so a video can fill a window or play in an environment. Its Options tab has quality, subtitles, sound, rating and the library picture. Subtitles and messages are drawn over the picture inside it, because the system shows the video in a place of its own.
- **Adding an Apple TV:** its code also says where the TV listens, so the iPhone that scans it tells the TV which Mac it belongs to, with a proof made from the code's secret. Before, the TV had to find the Mac on the network itself, and stayed unpaired when macOS didn't let the Mac announce itself. It still looks, as a fallback.
- **Typed code:** apps can't use a Vision Pro's cameras to scan. The Mac also shows its code as twelve characters (60 bits), and the pairing secret is made from them. The Vision Pro finds the Mac on the network, and only the Mac showing that code can prove it. The number on both screens and the yes on the Mac work as on an iPhone. The Mac can be found only while something is being paired.
- **Apple TV unlock:** the lock screen offers a PIN only if one is set and would work. Notify My iPhone uses tvOS's own list of nearby iPhones, and the one picked gets a notification that opens VideoVault. Only the request's number is sent. The answer still goes through the Mac, signed with Face ID. tvOS requires both apps to share an identifier, so the Apple TV app now uses the iPhone app's, and carries its pairing over from the old one.
- **Tested in the simulator:** a Vision Pro pairs with the typed code, opens the library with Optic ID, and plays 4K HDR, with jumps of 0.6 seconds or less. Notify My iPhone can only be tried on real devices.

## 11. Main risks

- **Apple's player:** it is particular about how encrypted and converted streams are supplied. Phase 0 settles this before anything depends on it.
- **MKV variety:** unusual files will turn up. Import must fail clearly and never leave a partial video.
- **Upload speed:** away-from-home quality is limited by the home connection.
- **App dependency:** with no export, the videos are readable only while the app works. The storage format should be documented so the app can always be rebuilt.
- **Yearly reinstall:** development builds stop opening when their provisioning expires, usually after a year.

## 12. Still to confirm

Approximate library size, to size the drives and backup. This does not hold up building.

## Security review, December 2026

Two independent reviews, one of the network side and one of storage. Neither found a way for a stranger on the network to get in, or to read videos or metadata from a drive, NAS or backup without a password. Everything they found is fixed except one point, accepted:

- A photographed Apple TV pairing code lets someone else's Mac claim that Apple TV. It gives them nothing from this library.

### The video reader

Video files are only parsed by `VideoVaultReader`, a separate process inside the app. The app itself no longer links FFmpeg, and `build_app.sh` stops if it ever does.

- Each video gets its own readers. One closes itself into a sandbox before it sees any data: no files (only the system's own code), no network, no other programs, no environment. It never receives a key.
- It gets an original as an already open, read-only file, and stored videos piece by piece from the app, which does all encryption. Pictures come back as shared surfaces.
- The system service that checks the encoders' signatures can reach the internet, so it stays shut out. The encoder list is loaded before the sandbox closes instead.
- The app checks every answer, and gives up on a reader that crashes, misbehaves or goes silent for 30 seconds (3 minutes while it reads an original, whose drive may have to wake up).
- A hijacked reader could still see the one video it's reading, and return wrong pictures or a wrong copy of it. It can't reach other videos, the catalog, passwords or keys.
- `Tools/fuzz-reader.sh` plays a hostile reader against the app's side. The tests ask a real reader to break out.
- Measured on an M-series Mac with a 4K HDR film: same pixels, 172 pictures a second instead of 177, imports at 1.27 GB/s instead of 1.4, about 25 ms to start.
