#!/bin/bash
# Makes the short sample videos the tests use, in many formats. Needs Homebrew ffmpeg.
set -e; D="${1:?folder}"; mkdir -p "$D"; cd "$D"; F="ffmpeg -v error -y"
V="-f lavfi -i testsrc2=s=640x360:r=24000/1001:d=4"; A="-f lavfi -i sine=f=440:r=48000:d=4"
printf '1\n00:00:00,500 --> 00:00:02,000\nHello VAULTMARKER\n\n2\n00:00:02,500 --> 00:00:03,500\nBye\n' > s.srt
printf ';FFMETADATA1\n[CHAPTER]\nTIMEBASE=1/1000\nSTART=0\nEND=2000\ntitle=One\n[CHAPTER]\nTIMEBASE=1/1000\nSTART=2000\nEND=4000\ntitle=Two\n' > c.txt
FONT=$(ls /System/Library/Fonts/Supplemental/*.ttf | head -1)
$F $V $A -i s.srt -i c.txt -map 0 -map 1 -map 1 -map 1 -map 2 -map 2 -map_metadata 3 -attach "$FONT" -metadata:s:t mimetype=font/ttf -c:v libx265 -x265-params log-level=none -pix_fmt yuv420p10le -c:a:0 truehd -c:a:1 dca -c:a:2 eac3 -strict -2 -c:s:0 srt -c:s:1 ass -metadata:s:a:0 language=eng full.mkv
$F $V $A -i s.srt -c:v libx264 -bf 3 -c:a aac -c:s mov_text movtext.mp4
$F $V $A -c:v libx264 -bf 2 -c:a aac -output_ts_offset 5000 rec.ts
$F $V $A -c:v libx265 -x265-params log-level=none -c:a ac3 hevc.ts
$F $V $A -c:v mpeg4 -bf 2 -c:a libmp3lame old.avi
$F $V $A -c:v wmv2 -c:a wmav2 old.wmv
$F $V $A -c:v mpeg2video -bf 2 -c:a ac3 mpeg2.mpg
$F $V $A -c:v libvpx-vp9 -b:v 500k -c:a libopus web.webm
$F $V $A -c:v libsvtav1 -c:a flac av1.mkv 2>/dev/null
$F $V $A -c:v prores_ks -c:a pcm_s24le edit.mov
$F $V $A -c:v libx264 -c:a wmav2 h264wma.mkv
$F $V $A -c:v flv1 -ar 44100 -c:a libmp3lame flash.flv
$F $V $A -c:v libx264 -bf 0 -c:a pcm_s16le x264avi.avi
$F $A -c:a aac audio.m4a
head -c 500000 /dev/urandom > junk.mkv
# Hours long with a big index: the index has to be written after everything else, and its sizes filled in afterwards.
ffmpeg -y -v error -f lavfi -i testsrc2=s=160x90:r=60:d=10 -f lavfi -i sine=d=10 -c:v libx264 -preset ultrafast -bf 2 -crf 45 -c:a aac -b:a 32k .long.mp4
ffmpeg -y -v error -stream_loop 900 -i .long.mp4 -c copy longindex.mp4
ffmpeg -y -v error -stream_loop 900 -i .long.mp4 -c copy longindex.mov
ffmpeg -y -v error -f lavfi -i testsrc2=s=160x90:r=30:d=10 -c:v mpeg4 -q:v 31 .long.avi; ffmpeg -y -v error -stream_loop 900 -i .long.avi -c copy longindex.avi; rm -f .long.mp4 .long.avi
