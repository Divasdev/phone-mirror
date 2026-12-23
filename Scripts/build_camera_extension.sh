#!/bin/bash
# build_camera_extension.sh — builds "Phone Mirror Camera", the part that makes the phone's camera a camera
# of the Mac (a Core Media I/O camera extension).
#
#   Scripts/build_camera_extension.sh --check <folder>
#       Compiles it and puts the bundle together in this folder, to see that it still builds. It is signed
#       ad-hoc, and macOS would never load it like that.
#
#   SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" PROFILE=<file> Scripts/build_camera_extension.sh --into "build/Phone Mirror.app"
#       Puts it inside the app and signs both. build.sh does this when it is started with WEBCAM=1.
#
# What the second form needs, and nothing here can replace:
#   1. a membership in the Apple Developer Program, with a "Developer ID Application" certificate in the keychain;
#   2. the app ID in.phonemirror.app at developer.apple.com, with the capability "System Extension";
#   3. a Developer ID provisioning profile for that app ID. PROFILE is the path of the downloaded file;
#   4. afterwards, Apple's notarization of the whole app (release.sh does that when it is given a real identity).

set -euo pipefail
cd "$(dirname "$0")/.."

MODE="${1:-}"
TARGET="${2:-}"
SIGN_IDENTITY="${SIGN_IDENTITY:--}"
ID="in.phonemirror.app.camera"
SOURCE="CameraExtension"

if [ -z "$TARGET" ] || { [ "$MODE" != "--check" ] && [ "$MODE" != "--into" ]; }; then
    echo "Usage: $0 --check <folder>   or   $0 --into <app>" >&2
    exit 2
fi

if [ "$MODE" = "--into" ]; then
    if [ "$SIGN_IDENTITY" = "-" ]; then
        echo "❌ The camera extension needs a Developer ID (SIGN_IDENTITY). macOS doesn’t load one that is signed ad-hoc." >&2
        exit 1
    fi
    # The ten characters in brackets at the end of the certificate's name.
    TEAM="$(printf '%s' "$SIGN_IDENTITY" | sed -n 's/.*(\([A-Z0-9]\{10\}\))$/\1/p')"
    if [ -z "$TEAM" ]; then
        echo "❌ SIGN_IDENTITY has to be the certificate’s whole name, with the team ID: \"Developer ID Application: Your Name (TEAMID)\"" >&2
        exit 1
    fi
    PROFILE="${PROFILE:-}"
    if [ ! -f "$PROFILE" ]; then
        echo "❌ PROFILE has to be the Developer ID provisioning profile of in.phonemirror.app, with the capability System Extension." >&2
        exit 1
    fi
    if [ ! -d "$TARGET/Contents/MacOS" ]; then
        echo "❌ Not an app: $TARGET" >&2
        exit 1
    fi
    FOLDER="$TARGET/Contents/Library/SystemExtensions"
    PLIST="$TARGET/Contents/Info.plist"
else
    TEAM="CHECKONLY0"
    FOLDER="$TARGET"
    PLIST="Resources/Info.plist"
fi

VERSION="$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$PLIST")"
BUILD="$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "$PLIST")"
BUNDLE="$FOLDER/$ID.systemextension"

WORK="$(mktemp -d "${TMPDIR:-/tmp}/phone-mirror-camera.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

fill() { sed -e "s/__TEAM__/$TEAM/g" -e "s/__VERSION__/$VERSION/g" -e "s/__BUILD__/$BUILD/g" "$1" > "$2"; }

echo "    Building the camera extension…"
swiftc -O -swift-version 5 -target "$(uname -m)-apple-macos14.0" -module-name PhoneMirrorCamera \
    Sources/PhoneMirror/WebcamFormat.swift Sources/PhoneMirror/WebcamPicture.swift "$SOURCE"/*.swift -o "$WORK/camera"

rm -rf "$BUNDLE"
mkdir -p "$BUNDLE/Contents/MacOS"
cp "$WORK/camera" "$BUNDLE/Contents/MacOS/$ID"
fill "$SOURCE/Info.plist" "$BUNDLE/Contents/Info.plist"
fill "$SOURCE/Extension.entitlements" "$WORK/extension.entitlements"
plutil -lint -s "$BUNDLE/Contents/Info.plist" "$WORK/extension.entitlements"

if [ "$MODE" = "--check" ]; then
    codesign --force --sign - --options runtime --entitlements "$WORK/extension.entitlements" "$BUNDLE"
    codesign --verify --strict "$BUNDLE"
    echo "    ✅ It builds: $BUNDLE (only a check, macOS won’t load it)"
    exit 0
fi

# From the inside out: the extension, then the app around it with the permission to install it.
codesign --force --sign "$SIGN_IDENTITY" --options runtime --timestamp --entitlements "$WORK/extension.entitlements" "$BUNDLE"
cp "$PROFILE" "$TARGET/Contents/embedded.provisionprofile"
/usr/libexec/PlistBuddy -c "Delete :NSCameraUsageDescription" "$PLIST" 2>/dev/null || true
/usr/libexec/PlistBuddy -c "Add :NSCameraUsageDescription string Phone Mirror passes your phone’s camera on to “Phone Mirror Camera”. The Mac’s own camera is never used." "$PLIST"
fill "$SOURCE/App.entitlements" "$WORK/app.entitlements"
plutil -lint -s "$WORK/app.entitlements"
codesign --force --sign "$SIGN_IDENTITY" --options runtime --timestamp --entitlements "$WORK/app.entitlements" "$TARGET"
codesign --verify --strict --deep "$TARGET"
echo "    ✅ The camera extension is inside the app"
