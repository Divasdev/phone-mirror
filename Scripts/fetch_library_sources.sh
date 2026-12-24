#!/bin/bash
# fetch_library_sources.sh — gets the source code of the libraries inside scrcpy 5.0.1, for the GitHub release.
# Usage: Scripts/fetch_library_sources.sh      (prints the folder; github_release.sh calls it)
# FFmpeg and libusb are under the LGPL, which asks whoever passes the program on to offer their source too.
# Versions, addresses and fingerprints are those in scrcpy's own app/deps/*.sh for that release. When
# scrcpy is updated (Scripts/fetch_engine.sh), update them here and in Resources/THIRD-PARTY-NOTICES.txt.

set -euo pipefail
cd "$(dirname "$0")/.."

grep -q '^SCRCPY_VERSION="5.0.1"' Scripts/fetch_engine.sh \
    || { echo "scrcpy is another version now: update the list in $0 first." >&2; exit 1; }
OUT="$PWD/build/library-sources"
mkdir -p "$OUT"

get() { # address, file name, SHA-256
    if ! echo "$3  $OUT/$2" | shasum -a 256 -c - >/dev/null 2>&1; then
        curl -fsSL --proto '=https' --max-time 300 -o "$OUT/$2" "$1"
        echo "$3  $OUT/$2" | shasum -a 256 -c - >/dev/null || { rm -f "$OUT/$2"; echo "$2 is not the expected file." >&2; exit 1; }
    fi
}
get https://ffmpeg.org/releases/ffmpeg-9.0.2.tar.xz ffmpeg-9.0.2.tar.xz \
    8c3850283eb25fa026482078a04051e0be17347b09ef81a0849bec15a96e002e
get https://github.com/libusb/libusb/archive/refs/tags/v1.0.30.tar.gz libusb-1.0.30.tar.gz \
    2ae28adb0bb9558c86135c4e1c11b320b0805461e207a64a6e520a114094bf07
get https://github.com/libsdl-org/SDL/archive/refs/tags/release-3.4.18.tar.gz SDL-3.4.18.tar.gz \
    c4b08b950bd29d83caae0ab8d884298d27046a9d30700fb42841c50992665c90
get https://downloads.videolan.org/pub/videolan/dav1d/1.5.4/dav1d-1.5.4.tar.xz dav1d-1.5.4.tar.xz \
    686616b7c69eb88d44459391ab25cac13b6647a3b288835c5784e71c1514a5c5
echo "$OUT"
