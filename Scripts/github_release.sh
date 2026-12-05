#!/bin/bash
# github_release.sh — puts the current download on GitHub Releases, next to the website.
# Usage: Scripts/github_release.sh      (after ./release.sh, Scripts/publish_site.sh, commit and push)
# The release is tagged on the pushed commit, uses website/whats-new.json for its notes, and carries
# dist/Phone-Mirror.dmg and its SHA-256: a second place to check the fingerprint that the website
# doesn't control. Needs the GitHub command line tool (gh), signed in as the repository's owner.

set -euo pipefail
cd "$(dirname "$0")/.."

REPO="Divasdev/phone-mirror"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Resources/Info.plist)"
SHA="$(awk '{print $1}' dist/SHA256SUMS.txt)"
[ "$(shasum -a 256 dist/Phone-Mirror.dmg | awk '{print $1}')" = "$SHA" ] || { echo "dist/ is not consistent: run ./release.sh" >&2; exit 1; }
[ "$(shasum -a 256 public/download/Phone-Mirror.dmg | awk '{print $1}')" = "$SHA" ] \
    || { echo "The website (public/) has a different download: run Scripts/publish_site.sh first." >&2; exit 1; }
git fetch -q origin
[ -z "$(git log --oneline origin/main..main)" ] || { echo "Push first: the release is made from what is on GitHub." >&2; exit 1; }

NOTES="$(mktemp)"
trap 'rm -f "$NOTES"' EXIT
python3 - "$VERSION" "$SHA" > "$NOTES" <<'PY'
import json, sys
version, sha = sys.argv[1], sys.argv[2]
news = json.load(open("website/whats-new.json"))
print(f"**Your Android phone, on your Mac.** The same download as on [phonemirror.in](https://www.phonemirror.in/download/).\n")
print(f"### New in {version}")
for line in news["news"]:
    print(f"- {line}")
print(f"\n### Download\n`Phone-Mirror.dmg`, for Macs with Apple Silicon (M1 and newer) on macOS 14 or later.\n")
print(f"SHA-256: `{sha}`  \nCheck it in Terminal: `shasum -a 256 ~/Downloads/Phone-Mirror.dmg`\n")
print("**Opening it the first time:** Phone Mirror is not notarized by Apple, so macOS asks once. Open System "
      "Settings → Privacy & Security → **Open Anyway**. The [download page](https://www.phonemirror.in/download/) "
      "shows the steps.\n\nUpdating: quit Phone Mirror, drag the new one into Applications, choose Replace. "
      "Your settings stay.")
PY

gh release create "v${VERSION}" dist/Phone-Mirror.dmg dist/SHA256SUMS.txt --repo "$REPO" \
    --target "$(git rev-parse HEAD)" --title "Phone Mirror ${VERSION}" --notes-file "$NOTES"
echo "Released v${VERSION} on GitHub (SHA-256 ${SHA})."
