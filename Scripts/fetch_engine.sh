#!/bin/bash
# fetch_engine.sh — gets the mirroring engine that is put INSIDE the app for other people:
#   1. the official scrcpy release for Apple Silicon Macs (github.com/Genymobile/scrcpy), and
#   2. adb from Google's own Android SDK Platform-Tools download, which is newer than the adb
#      that comes inside the scrcpy release.
# Each download is checked against a known SHA-256 fingerprint before it is unpacked, and adb
# must carry Google's own signature. Nothing is installed on this Mac: the files only go into
# Vendor/ in this folder.
#
# To move to a newer version: change the VERSION and SHA256 lines below.
#   scrcpy: the fingerprint is in SHA256SUMS.txt on the release page.
#   adb:    download platform-tools_r<version>-darwin.zip, compare its SHA-1 with the one in
#           https://dl.google.com/android/repository/repository2-1.xml, then use its SHA-256.
#
# The way back to the adb inside the scrcpy release (37.0.1):  ADB_SOURCE=scrcpy ./build.sh

set -euo pipefail
cd "$(dirname "$0")/.."

SCRCPY_VERSION="5.0.1"
SCRCPY_SHA256="33611e51977a8289e2e124b220f727895181ef2eb9060e0987a4dc2db9cf0d6b"
ADB_VERSION="37.0.3"
ADB_SHA256="df21339b9371fef9b19264404338dc686f59a88a1dce634b963da344909001d6"
ADB_SOURCE="${ADB_SOURCE:-google}"
GOOGLE_TEAM="EQHXZ8M8AV" # the signing team of Google's Developer ID

NAME="scrcpy-macos-aarch64-v${SCRCPY_VERSION}"
SCRCPY_URL="https://github.com/Genymobile/scrcpy/releases/download/v${SCRCPY_VERSION}/${NAME}.tar.gz"
ADB_URL="https://dl.google.com/android/repository/platform-tools_r${ADB_VERSION}-darwin.zip"
DEST="Vendor/engine"

if [ "$ADB_SOURCE" = "google" ]; then
    WANTED="scrcpy ${SCRCPY_VERSION}, adb ${ADB_VERSION}"
elif [ "$ADB_SOURCE" = "scrcpy" ]; then
    WANTED="scrcpy ${SCRCPY_VERSION}, adb from the scrcpy release"
else
    echo "ADB_SOURCE must be \"google\" or \"scrcpy\"." >&2
    exit 1
fi

if [ "$(uname -m)" != "arm64" ]; then
    echo "This script only knows the Apple Silicon build of scrcpy." >&2
    exit 1
fi

if [ -f "$DEST/VERSION" ] && [ "$(cat "$DEST/VERSION")" = "$WANTED" ] \
   && [ -x "$DEST/scrcpy" ] && [ -x "$DEST/adb" ] && [ -f "$DEST/scrcpy-server" ]; then
    echo "    Engine already here: ${WANTED}"
    exit 0
fi

# Downloads $1 to $2 and checks it against the SHA-256 $3. A file that doesn't match is deleted.
download_checked() {
    local url="$1" file="$2" expected="$3" actual
    curl --fail --location --silent --show-error --proto '=https' --tlsv1.2 -o "$file" "$url"
    actual="$(shasum -a 256 "$file" | awk '{print $1}')"
    if [ "$actual" != "$expected" ]; then
        echo "The download from $url does not match the expected fingerprint. It was deleted." >&2
        echo "  expected: $expected" >&2
        echo "  got:      $actual" >&2
        rm -f "$file"
        exit 1
    fi
}

mkdir -p Vendor
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

echo "    Downloading scrcpy ${SCRCPY_VERSION} from github.com/Genymobile/scrcpy…"
download_checked "$SCRCPY_URL" "$WORK/${NAME}.tar.gz" "$SCRCPY_SHA256"
tar -xzf "$WORK/${NAME}.tar.gz" -C "$WORK"

if [ "$ADB_SOURCE" = "google" ]; then
    echo "    Downloading adb ${ADB_VERSION} (Android SDK Platform-Tools) from dl.google.com…"
    download_checked "$ADB_URL" "$WORK/platform-tools.zip" "$ADB_SHA256"
    unzip -q "$WORK/platform-tools.zip" platform-tools/adb platform-tools/NOTICE.txt -d "$WORK"
    ADB="$WORK/platform-tools/adb"
    codesign --verify --strict "$ADB"
    # (Read into a variable first: with pipefail, "grep -q" quitting early would count as a failure.)
    SIGNATURE="$(codesign -dv "$ADB" 2>&1)"
    if ! grep -qx "TeamIdentifier=${GOOGLE_TEAM}" <<< "$SIGNATURE"; then
        echo "This adb is not signed by Google. Stopped." >&2
        exit 1
    fi
    ADB_SAYS="$("$ADB" version)"
    if ! grep -q "Version ${ADB_VERSION}-" <<< "$ADB_SAYS"; then
        echo "This adb does not say it is version ${ADB_VERSION}. Stopped." >&2
        exit 1
    fi
    # Google's adb replaces the older one that came with scrcpy.
    mv -f "$ADB" "$WORK/${NAME}/adb"
    mv -f "$WORK/platform-tools/NOTICE.txt" "$WORK/${NAME}/NOTICE-adb.txt"
fi

rm -rf "$DEST"
mv "$WORK/${NAME}" "$DEST"
echo "$WANTED" > "$DEST/VERSION"
echo "    Fingerprints OK. Engine unpacked to $DEST: ${WANTED}"
