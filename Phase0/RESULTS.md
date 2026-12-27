# Phase 0 results

2026-12-26, M5 Max, macOS 27.3.1. Test video: synthetic 2-minute 4K HDR10 MKV, HEVC 10-bit at about 61 Mbps with open GOPs, plus TrueHD, DTS, and Dolby Digital Plus 5.1 tracks and a text subtitle. This is throwaway code; the product does not build on it.

| Proof | Result |
|---|---|
| Encrypted 4K playback, local drive | **Pass.** Starts in 0.17 s, seeks in 0.06 s (plain file: 0.22 s, 0.05 s). CPU 4% of one core, against 3% plain |
| Read and decrypt speed | 4.1 GB/s, roughly 500 times what this video needs |
| Encrypted playback from a NAS | **Pass at converted 4K SDR.** Played on a real Apple TV with no stalls, though the Mac reached the NAS over Wi-Fi (about 18 MB/s in one copy, with Time Machine running). Starts in 2.6 s, seeks in 2.9 to 4.1 s. The untouched stream and an all-Ethernet path are untested |
| 1 TB file | **Pass, with a limit.** An encrypted 1 TB file with the video at the far end starts in 0.23 s and seeks in 0.07 s, with one brief stall reported. It was mostly empty space, so a full-size import and its much larger index are untested |
| MKV import | **Pass.** Video and all three audio tracks are bit-identical to the source. About 3 GB/s |
| No readable data on disk | **Pass.** During import only the encrypted file was open for writing, and no recognizable content was found in it |
| Tampering | **Pass.** One changed byte is detected |
| Live audio conversion | **Pass.** TrueHD and DTS 5.1 to FLAC are bit-identical across all pieces, over 90 times real time. Stereo AAC for slow links is in sync to within 0.1 ms |
| Live video conversion | **Pass.** 3 to 4.7 times real time, no missing or duplicated frames, HDR or SDR |
| Automatic quality | **Pass on simulated links.** 4 Mbps holds 480p, 40 Mbps climbs to 1080p. Starts in about 1 s |
| Seeking in converted video | About 1.2 to 1.6 s, against 0.1 s for untouched video |
| Paired connection | **Pass.** No secret or a wrong secret is refused |
| Apple TV unlock from iPhone | **Pass in simulators.** A forged approval was refused. Real Face ID and the Secure Enclave need real devices |
| Playback on iPhone | **Pass in the simulator** (720p). Not tested on a real iPhone |
| Playback on Apple TV | **Pass on a real Apple TV 4K (4th generation).** The untouched 4K HDR stream (video only) starts in 1.4 s, seeks in 1.2 to 2.7 s, with no stalls or dropped frames. With automatic quality the TV chose the converted 4K SDR version instead: starts in 3.0 s, seeks in 1.5 to 2.5 s. The simulator sometimes sticks at 0 seconds, cause unknown |

## What this changes in the design

1. MKV stores times in whole milliseconds, too coarse for TrueHD, and does not store decode times. The importer has to rebuild both, and record exact keyframe times in the catalog.
2. Players on other devices use HLS made by the Mac on request. One mechanism then covers untouched video, lower qualities, and live audio conversion.
3. A stream offering only HDR is refused on a non-HDR display. The Mac must also offer tone-mapped SDR versions.
4. Lossless audio takes too much of a slow link. Low qualities use stereo AAC.
5. Players begin with the first quality listed, so list low quality first when away from home.
6. AVPlayer cannot use a paired connection directly. Each device runs a small relay reachable only from inside that device.
7. Apple TV has no local authentication, which confirms approval from the iPhone.
8. The proof used a shared secret. The product should use per-device certificates with TLS 1.3.
9. With automatic quality, the Apple TV picked SDR although it can play HDR. Its display was reporting no HDR headroom at the time, so the app probably has to switch the TV to HDR before playback starts. This is not yet confirmed.

Not covered: Dolby Vision, 7.1 audio, subtitles, real movie files, and long playback.

## Running it

Needs Homebrew ffmpeg and xcodegen. `swift build -c release`, then run `phase0` with no arguments for the list. The `.item` files it writes hold unprotected test keys, so use it only with test videos.
