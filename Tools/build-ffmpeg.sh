#!/bin/bash
# Builds the FFmpeg that VideoVault ships: LGPL parts only, with nothing GPL (no x264 or x265) and no network code.
# Usage: Tools/build-ffmpeg.sh <ffmpeg-8.1.1.tar.xz>. Goes to .build/ffmpeg. Needs only brew's dav1d.
set -euo pipefail
cd "$(dirname "$0")/.."; SRC="${1:?the FFmpeg source archive}"; OUT="$PWD/.build/ffmpeg"; SHA=b6863adde98898f42602017462871b5f6333e65aec803fdd7a6308639c52edf3
echo "$SHA  $SRC" | shasum -a 256 -c - >/dev/null || { echo "That isn't the FFmpeg 8.1.1 source." >&2; exit 1; }
W=$(mktemp -d); trap 'rm -rf "$W"' EXIT; tar -xf "$SRC" -C "$W" --strip-components 1; D=/opt/homebrew/opt/dav1d
# configure finds dav1d through pkg-config, which this answers for.
cat > "$W/pkgconf" <<P
#!/bin/bash
case "\$*" in *--version*) echo 2.0;; *dav1d*) case "\$*" in *--cflags*) echo "-I$D/include";; *--libs*) echo "-L$D/lib -ldav1d";; *--modversion*) echo 1.5.3;; esac;; *) exit 1;; esac
P
chmod +x "$W/pkgconf"; cd "$W"
./configure --prefix="$OUT" --install-name-dir=@rpath --enable-shared --disable-static --disable-programs --disable-doc --disable-network --disable-autodetect --disable-avdevice \
  --enable-libdav1d --enable-videotoolbox --enable-audiotoolbox --enable-zlib --enable-bzlib --enable-iconv --extra-libs=-liconv --pkg-config="$W/pkgconf" --cc=clang > "$W/configure.txt" || { tail -20 "$W/configure.txt"; exit 1; }
grep -q '^License: LGPL' "$W/configure.txt" || { echo "This build is not LGPL." >&2; exit 1; }
rm -rf "$OUT"; make -j"$(sysctl -n hw.ncpu)" >/dev/null 2>"$W/make.txt" || { tail -20 "$W/make.txt"; exit 1; }; make install >/dev/null 2>&1; echo "Built $OUT ($(grep '^License' "$W/configure.txt"))"
