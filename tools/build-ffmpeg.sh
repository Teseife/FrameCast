#!/usr/bin/env bash
# Builds the small ffmpeg FrameCast bundles for WebM export, so the feature works without Homebrew.
#
# It has only what WebM export uses: raw BGRA frames in, the recording's AAC sound in (MOV),
# VP9 with alpha (libvpx) and Opus (libopus) out, in a WebM file. It's LGPL: no --enable-gpl and
# no --enable-nonfree. libvpx and libopus are BSD-licensed.
#
# Output (not committed): Vendor/ffmpeg/ffmpeg, a universal arm64 + x86_64 binary for macOS 14+,
# plus the licence texts in Vendor/ffmpeg/licenses. The Xcode build copies both into the app.
#
# Needs: Xcode command line tools, plus `brew install nasm pkgconf`.
set -euo pipefail
cd "$(dirname "$0")/.."

FFMPEG_VERSION=9.0.2
FFMPEG_SHA256=8c3850283eb25fa026482078a04051e0be17347b09ef81a0849bec15a96e002e
LIBVPX_VERSION=1.17.0
LIBVPX_SHA256=1020f184046187baa2985dbde38e0691f49c44088bca7a1842b0236c6081dc0a
# Matches https://downloads.xiph.org/releases/opus/SHA256SUMS.txt
OPUS_VERSION=1.6
OPUS_SHA256=b7637334527201fdfd6dd6a02e67aceffb0e5e60155bbd89175647a80301c92c
MACOS_MIN=14.0

WORK="${WORK:-$HOME/Library/Caches/FrameCast/ffmpeg-build}"
OUT="$PWD/Vendor/ffmpeg"
JOBS="$(sysctl -n hw.ncpu)"

for tool in nasm pkg-config clang lipo; do
  command -v "$tool" >/dev/null || { echo "Missing $tool. Run: brew install nasm pkgconf" >&2; exit 1; }
done

fetch() { # url file sha256
  local file="$WORK/downloads/$2"
  mkdir -p "$WORK/downloads"
  [[ -f "$file" ]] || curl -fsSL -o "$file" "$1"
  echo "$3  $file" | shasum -a 256 -c --quiet || { echo "Checksum mismatch for $2" >&2; rm -f "$file"; exit 1; }
}

fetch "https://ffmpeg.org/releases/ffmpeg-$FFMPEG_VERSION.tar.xz" "ffmpeg-$FFMPEG_VERSION.tar.xz" "$FFMPEG_SHA256"
fetch "https://github.com/webmproject/libvpx/archive/refs/tags/v$LIBVPX_VERSION.tar.gz" "libvpx-$LIBVPX_VERSION.tar.gz" "$LIBVPX_SHA256"
fetch "https://downloads.xiph.org/releases/opus/opus-$OPUS_VERSION.tar.gz" "opus-$OPUS_VERSION.tar.gz" "$OPUS_SHA256"

build_arch() { # arm64 | x86_64
  local arch="$1" src="$WORK/$1/src" prefix="$WORK/$1/prefix"
  local flags="-arch $arch -mmacosx-version-min=$MACOS_MIN -O2"
  rm -rf "$WORK/$arch" && mkdir -p "$src" "$prefix"
  for archive in "ffmpeg-$FFMPEG_VERSION.tar.xz" "libvpx-$LIBVPX_VERSION.tar.gz" "opus-$OPUS_VERSION.tar.gz"; do
    tar -xf "$WORK/downloads/$archive" -C "$src"
  done

  echo "== libvpx ($arch)"
  local vpx_target=arm64-darwin23-gcc
  [[ "$arch" == x86_64 ]] && vpx_target=x86_64-darwin23-gcc
  (cd "$src/libvpx-$LIBVPX_VERSION" &&
    CFLAGS="$flags" CXXFLAGS="$flags" LDFLAGS="$flags" ./configure --target="$vpx_target" --prefix="$prefix" \
      --enable-static --disable-shared --enable-pic --disable-vp8 --disable-vp9-decoder \
      --disable-examples --disable-tools --disable-docs --disable-unit-tests >/dev/null &&
    make -j"$JOBS" >/dev/null && make install >/dev/null)

  echo "== opus ($arch)"
  local host=aarch64-apple-darwin
  [[ "$arch" == x86_64 ]] && host=x86_64-apple-darwin
  (cd "$src/opus-$OPUS_VERSION" &&
    CFLAGS="$flags" LDFLAGS="$flags" ./configure --host="$host" --prefix="$prefix" \
      --enable-static --disable-shared --disable-doc --disable-extra-programs >/dev/null &&
    make -j"$JOBS" >/dev/null && make install >/dev/null)

  echo "== ffmpeg ($arch)"
  local cross=()
  [[ "$arch" != "$(uname -m)" ]] && cross=(--enable-cross-compile)
  (cd "$src/ffmpeg-$FFMPEG_VERSION" &&
    PKG_CONFIG_PATH="$prefix/lib/pkgconfig" ./configure --prefix="$prefix" \
      --arch="$arch" --target-os=darwin ${cross[@]+"${cross[@]}"} --cc="clang -arch $arch" \
      --extra-cflags="-mmacosx-version-min=$MACOS_MIN -I$prefix/include" \
      --extra-ldflags="-mmacosx-version-min=$MACOS_MIN -L$prefix/lib" \
      --pkg-config-flags=--static \
      --disable-everything --disable-autodetect --disable-doc --disable-debug \
      --disable-ffplay --disable-ffprobe --disable-network --disable-shared --enable-static \
      --enable-libvpx --enable-libopus \
      --enable-protocol=file,pipe \
      --enable-demuxer=rawvideo,mov \
      --enable-decoder=rawvideo,aac,pcm_s16le,pcm_f32le \
      --enable-parser=aac \
      --enable-encoder=libvpx_vp9,libopus \
      --enable-muxer=webm \
      --enable-bsf=vp9_superframe,aac_adtstoasc \
      --enable-filter=scale,format,aformat,aresample,null,anull,setpts,asetpts,trim,atrim >/dev/null &&
    make -j"$JOBS" >/dev/null && cp ffmpeg "$WORK/$arch/ffmpeg")
  strip "$WORK/$arch/ffmpeg"
}

build_arch arm64
build_arch x86_64

rm -rf "$OUT" && mkdir -p "$OUT/licenses"
lipo -create "$WORK/arm64/ffmpeg" "$WORK/x86_64/ffmpeg" -output "$OUT/ffmpeg"
src="$WORK/arm64/src"
cp "$src/ffmpeg-$FFMPEG_VERSION/COPYING.LGPLv2.1" "$OUT/licenses/ffmpeg-LGPL-2.1.txt"
cp "$src/libvpx-$LIBVPX_VERSION/LICENSE" "$OUT/licenses/libvpx-LICENSE.txt"
cp "$src/libvpx-$LIBVPX_VERSION/PATENTS" "$OUT/licenses/libvpx-PATENTS.txt"
cp "$src/opus-$OPUS_VERSION/COPYING" "$OUT/licenses/opus-COPYING.txt"
cat > "$OUT/licenses/SOURCES.txt" <<EOF
FrameCast bundles an ffmpeg program for WebM export, built unmodified from these sources by
tools/build-ffmpeg.sh in the FrameCast repository:

ffmpeg $FFMPEG_VERSION (LGPL 2.1 or later): https://ffmpeg.org/releases/ffmpeg-$FFMPEG_VERSION.tar.xz
libvpx $LIBVPX_VERSION (BSD): https://github.com/webmproject/libvpx/archive/refs/tags/v$LIBVPX_VERSION.tar.gz
opus $OPUS_VERSION (BSD): https://downloads.xiph.org/releases/opus/opus-$OPUS_VERSION.tar.gz
EOF

lipo -info "$OUT/ffmpeg"
du -h "$OUT/ffmpeg"
