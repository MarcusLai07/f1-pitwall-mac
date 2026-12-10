#!/bin/bash
# Publishes a Pit Wall release on GitHub, which copies of Pit Wall then offer as an update.
#
#   Scripts/release.sh 0.2.0                # notes from the commits since the last release
#   Scripts/release.sh 0.2.0 notes.md       # notes from a file
#
# Sets the version in project.yml, builds Release, zips PitWall.app, commits and tags vX.Y.Z,
# pushes, and creates the release with the zip attached. Run it from a clean main.
set -euo pipefail

VERSION=${1:?usage: Scripts/release.sh X.Y.Z [notes.md]}
NOTES=${2:-}
REPO=MarcusLai07/f1-pitwall-mac
cd "$(dirname "$0")/.."

[[ $VERSION =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "The version must look like 1.2.3"; exit 1; }
[ "$(git branch --show-current)" = main ] || { echo "Release from main"; exit 1; }
[ -z "$(git status --porcelain)" ] || { echo "Commit or stash your changes first"; exit 1; }
if git rev-parse -q --verify "refs/tags/v$VERSION" >/dev/null; then echo "v$VERSION is already released"; exit 1; fi
[ -z "$NOTES" ] || [ -f "$NOTES" ] || { echo "No notes file at $NOTES"; exit 1; }

# Publish as the repo's owner when gh is signed in to that account too
GH_TOKEN=${GH_TOKEN:-$(gh auth token --user MarcusLai07 2>/dev/null || gh auth token)}
export GH_TOKEN

PREVIOUS=$(git describe --tags --abbrev=0 --match 'v*' 2>/dev/null || true)

echo "Building Pit Wall $VERSION…"
sed -i '' -E "s/^(    MARKETING_VERSION: ).*/\1$VERSION/" project.yml
xcodegen generate -q
DERIVED=build.noindex/release
xcodebuild -project PitWall.xcodeproj -scheme PitWall -configuration Release -destination "generic/platform=macOS" -derivedDataPath "$DERIVED" clean build -quiet 2>&1 | grep -v appintents || true
APP="$DERIVED/Build/Products/Release/PitWall.app"
BUILT=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP/Contents/Info.plist")
[ "$BUILT" = "$VERSION" ] || { echo "The build says $BUILT, not $VERSION"; exit 1; }
codesign --verify --deep --strict "$APP"

DIST=build.noindex/dist
mkdir -p "$DIST"
ZIP="$DIST/PitWall-$VERSION.zip"
rm -f "$ZIP"
ditto -c -k --sequesterRsrc --keepParent "$APP" "$ZIP"

if [ -n "$NOTES" ]; then
    cp "$NOTES" "$DIST/notes.md"
else
    { echo "## What's new"; echo; git log --no-merges --format='- %s' ${PREVIOUS:+$PREVIOUS..}HEAD | grep -v '^- Release v' || true; } > "$DIST/notes.md"
fi
cat >> "$DIST/notes.md" <<EOF

## Install

Download **PitWall-$VERSION.zip** below, unzip it and drag **Pit Wall** into Applications. Pit Wall isn't notarized by Apple, so the first time you open it macOS stops it: open **System Settings → Privacy & Security** and click **Open Anyway**.

Already have Pit Wall? It offers this update in its header (or **Pit Wall → Check for Updates…**) and installs it for you.
EOF

git add project.yml PitWall.xcodeproj
git diff --cached --quiet || git commit -q -m "Release v$VERSION"
git tag -a "v$VERSION" -m "Pit Wall $VERSION"
git push -q origin main "v$VERSION"
gh release create "v$VERSION" "$ZIP" --repo "$REPO" --title "Pit Wall $VERSION" --notes-file "$DIST/notes.md" --verify-tag
echo "Released: https://github.com/$REPO/releases/tag/v$VERSION"
