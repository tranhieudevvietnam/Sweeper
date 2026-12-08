#!/bin/bash
# Packages Sweeper, with its own copy of Mole, into a disk image to share.
#   ./scripts/package-dmg.sh
#
# Writes dist/Sweeper-<version>.dmg holding:
#   Sweeper.app              universal app (Apple silicon and Intel) with Mole
#                            inside, built by bundle-mole.sh from your Mole
#                            checkout (MOLE_SOURCE / MOLE_REF pick it)
#   Applications             shortcut to drag the app onto
#   Read Me First.txt        how to open it, and the Mole license notice
#   Mole source (GPL-3.0)/   the Mole source the copy was built from, and its
#                            license: GPL-3.0 requires offering both
# The copy in ./build that you use yourself is left alone.
#
# Signing:
# - A "Developer ID Application" certificate (paid Apple Developer Program)
#   is used when the keychain has one, or when SWEEPER_DEVELOPER_ID names it.
#   Set SWEEPER_NOTARY_PROFILE to a profile saved with
#   `xcrun notarytool store-credentials` to notarize and staple the image;
#   a notarized app opens on any Mac without a warning.
# - Otherwise the app is signed ad hoc, and macOS blocks its first launch on
#   other Macs until the user allows it (Read Me First.txt says how). An
#   Apple Development certificate is not used: other Macs reject it the same
#   way, and the shared signature would carry your Apple ID.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
MOLE_OUT="$ROOT/build/mole-bundle"
OUT_DIR="$ROOT/build/package"
APP="$OUT_DIR/Sweeper.app"
DIST="$ROOT/dist"

DEV_ID="${SWEEPER_DEVELOPER_ID:-}"
if [[ -z "$DEV_ID" ]]; then
    DEV_ID="$(security find-identity -v -p codesigning 2> /dev/null | awk '/"Developer ID Application: / { print $2; exit }')"
fi
NOTARY_PROFILE="${SWEEPER_NOTARY_PROFILE:-}"
NOTARIZE=0
if [[ -n "$DEV_ID" && -n "$NOTARY_PROFILE" ]]; then
    NOTARIZE=1
fi

"$ROOT/scripts/bundle-mole.sh" "$MOLE_OUT"
MOLE_LABEL="$(cat "$MOLE_OUT/version")"

if [[ -n "$DEV_ID" ]]; then
    SWEEPER_SIGN_IDENTITY="$DEV_ID" SWEEPER_HARDENED=1 SWEEPER_BUNDLE_MOLE="$MOLE_OUT/mole" \
        SWEEPER_OUT_DIR="$OUT_DIR" SWEEPER_UNIVERSAL=1 "$ROOT/scripts/build-app.sh" release
else
    SWEEPER_SIGN_IDENTITY=- SWEEPER_BUNDLE_MOLE="$MOLE_OUT/mole" \
        SWEEPER_OUT_DIR="$OUT_DIR" SWEEPER_UNIVERSAL=1 "$ROOT/scripts/build-app.sh" release
fi

VERSION="$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP/Contents/Info.plist")"
DMG="$DIST/Sweeper-$VERSION.dmg"

STAGE="$(mktemp -d "${TMPDIR:-/tmp}/sweeper-dmg.XXXXXX")"
trap 'rm -rf "$STAGE"' EXIT # SAFE: the mktemp staging folder made above
ditto "$APP" "$STAGE/Sweeper.app"
ln -s /Applications "$STAGE/Applications"
SOURCE_DIR="$STAGE/Mole source (GPL-3.0)"
mkdir -p "$SOURCE_DIR"
cp "$MOLE_OUT"/Mole-*-source.tar.gz "$MOLE_OUT/mole/LICENSE" "$MOLE_OUT/mole/BUILD-INFO.txt" "$SOURCE_DIR/"

if [[ "$NOTARIZE" == "1" ]]; then
    OPEN_STEP="2. Open Sweeper."
else
    OPEN_STEP='2. Open Sweeper. This copy is not notarized by Apple, so macOS refuses the
   first launch. Open System Settings > Privacy & Security, scroll down,
   click "Open Anyway" next to Sweeper and confirm. You only do this once.
   The same thing in Terminal, which also clears the check for the Mole
   tools inside the app if Status or Analyze is ever blocked:
     xattr -dr com.apple.quarantine /Applications/Sweeper.app'
fi
cat > "$STAGE/Read Me First.txt" << TXT
Sweeper is an unofficial window for Mole, the command-line Mac cleaner
(https://github.com/tw93/Mole). It is not made or endorsed by the Mole project.

1. Drag Sweeper onto Applications.

$OPEN_STEP

Sweeper carries its own copy of Mole ($MOLE_LABEL), so there is nothing
else to install. If you also use mo in Terminal, both share your Mole
settings and whitelist.

The first Clean preview asks for access to Desktop, Documents and Downloads.
Giving Sweeper Full Disk Access (System Settings > Privacy & Security)
answers all of them at once and lets Mole empty the Trash.

Mole is free software under the GNU GPL version 3. The folder
"Mole source (GPL-3.0)" holds the license, the source this copy was built
from, and BUILD-INFO.txt, which says whether it was changed from a release.
TXT

mkdir -p "$DIST"
# macOS 27 calls hdiutil deprecated but it still works, and its replacement
# (diskutil image) does not exist on older macOS.
hdiutil create -volname "Sweeper $VERSION" -srcfolder "$STAGE" -fs HFS+ -format UDZO -ov "$DMG" > /dev/null

if [[ -n "$DEV_ID" ]]; then
    codesign --force --sign "$DEV_ID" --timestamp "$DMG"
fi
if [[ "$NOTARIZE" == "1" ]]; then
    xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait
    xcrun stapler staple "$DMG"
    echo "Notarized: opens on other Macs without a warning"
elif [[ -n "$DEV_ID" ]]; then
    echo "Signed with Developer ID but not notarized: set SWEEPER_NOTARY_PROFILE to notarize"
else
    echo "Signed ad hoc: other Macs need \"Open Anyway\" once (see Read Me First.txt)"
fi

echo "Created $DMG ($(du -h "$DMG" | cut -f1)) with Mole $MOLE_LABEL"
shasum -a 256 "$DMG"
