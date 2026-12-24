#!/bin/bash
# publish_site.sh — builds the website and puts the finished copy in public/, the folder the web host serves.
# Usage: Scripts/publish_site.sh
# Then commit and push. The host (Vercel) watches the GitHub repository and shows the new site about a
# minute after the push. Nothing is built on the host: the download can only be made on a Mac, so the
# whole finished site, download included, is made here and kept in the repository.

set -euo pipefail
cd "$(dirname "$0")/.."

# Only a disk image made from exactly this source goes out. An older one (also of the same version) is refused.
INPUTS="Sources Resources Launcher Package.swift Scripts/fetch_engine.sh Scripts/make_icon.swift build.sh"
if [ ! -f dist/Phone-Mirror.dmg ] || [ ! -f dist/COMMIT ]; then
    echo "There is no finished download in dist/: run ./release.sh first." >&2
    exit 1
fi
if ! git diff --quiet "$(cat dist/COMMIT)" -- $INPUTS || [ -n "$(git status --porcelain -- $INPUTS)" ]; then
    echo "The app's source has changed since the download was made: run ./release.sh again." >&2
    git diff --stat "$(cat dist/COMMIT)" -- $INPUTS >&2
    exit 1
fi
( cd dist && shasum -a 256 -c SHA256SUMS.txt >/dev/null ) || { echo "dist/ is not consistent: run ./release.sh" >&2; exit 1; }
python3 website/build.py
rm -rf public
ditto dist/site public
echo "public/ is ready: $(find public -type f | wc -l | tr -d ' ') files, $(du -sh public | awk '{print $1}')"
echo "Next: git add -A && git commit -m \"...\" && git push"
echo "Then, a minute later: Scripts/tell_search_engines.sh"
