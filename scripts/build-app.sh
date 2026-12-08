#!/bin/bash
# Builds Sweeper.app from the Swift package.
#   ./scripts/build-app.sh          release build into ./build
#   ./scripts/build-app.sh debug    debug build into ./build
#
# Used by package-dmg.sh through these variables:
#   SWEEPER_OUT_DIR        folder for the .app (default ./build)
#   SWEEPER_UNIVERSAL=1    build for Apple silicon and Intel
#   SWEEPER_SIGN_IDENTITY  certificate name or hash; "-" signs ad hoc
#   SWEEPER_HARDENED=1     hardened runtime and secure timestamp (notarization)
#   SWEEPER_VERSION        version to write instead of the VERSION file's
#   SWEEPER_BUNDLE_ID      bundle identifier instead of local.sweeper.Sweeper;
#                          test copies use their own, so they share no
#                          settings or privacy grants with the real app
#   SWEEPER_UPDATE_REPO    GitHub "owner/repo" the app checks for updates;
#                          by default the origin remote's, when it is GitHub.
#                          "none" builds an app that does not check.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CONFIG="${1:-release}"
APP_NAME="Sweeper"
BUNDLE_ID="${SWEEPER_BUNDLE_ID:-local.sweeper.Sweeper}"
VERSION="${SWEEPER_VERSION:-$(tr -d '[:space:]' < "$ROOT/VERSION")}"
if [[ ! "$VERSION" =~ ^[0-9]+(\.[0-9]+)*(-[0-9A-Za-z.]+)?$ ]]; then
    echo "VERSION must look like 1.2.3, not '$VERSION'" >&2
    exit 1
fi
# The build number counts commits, so every pushed build has a larger one.
BUILD_NUMBER="$(git -C "$ROOT" rev-list --count HEAD 2> /dev/null || echo 1)"
UPDATE_REPO="${SWEEPER_UPDATE_REPO:-}"
if [[ -z "$UPDATE_REPO" ]]; then
    UPDATE_REPO="$(git -C "$ROOT" remote get-url origin 2> /dev/null |
        sed -nE 's#^(https://github\.com/|git@github\.com:|ssh://git@github\.com/)([A-Za-z0-9._-]+/[A-Za-z0-9._-]+)$#\2#p' |
        sed -E 's#\.git$##')"
fi
if [[ "$UPDATE_REPO" == "none" ]]; then
    UPDATE_REPO=""
fi
UPDATE_REPO_PLIST=""
if [[ -n "$UPDATE_REPO" ]]; then
    UPDATE_REPO_PLIST="<key>SweeperUpdateRepo</key>
    <string>$UPDATE_REPO</string>"
fi
OUT_DIR="${SWEEPER_OUT_DIR:-$ROOT/build}"
APP="$OUT_DIR/$APP_NAME.app"

cd "$ROOT"

BUILD_ARGS=(-c "$CONFIG")
if [[ "$CONFIG" == "release" ]]; then
    # Source paths end up in the binary (crash messages, debug map); name
    # them from the project folder so this Mac's home folder is not shipped.
    BUILD_ARGS+=(-Xswiftc -file-prefix-map -Xswiftc "$ROOT=Sweeper")
fi
if [[ "${SWEEPER_UNIVERSAL:-0}" == "1" ]]; then
    BUILD_ARGS+=(--arch arm64 --arch x86_64)
fi

# xcrun picks Xcode's toolchain even when another swift is first in PATH.
xcrun swift build "${BUILD_ARGS[@]}"
BIN_DIR="$(xcrun swift build "${BUILD_ARGS[@]}" --show-bin-path)"

rm -rf "$APP" # SAFE: the bundle this script assembles, rebuilt from scratch
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/$APP_NAME" "$APP/Contents/MacOS/$APP_NAME"
if [[ "$CONFIG" == "release" ]]; then
    # Drops the debug map, which lists object files by their build path.
    strip -S -x "$APP/Contents/MacOS/$APP_NAME"
fi

if [[ -f "$ROOT/Resources/AppIcon.icns" ]]; then
    cp "$ROOT/Resources/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
fi

# A Mole tree prepared by bundle-mole.sh. The app prefers this copy over an
# installed mo (see MoleCLI.locate).
if [[ -n "${SWEEPER_BUNDLE_MOLE:-}" ]]; then
    ditto "$SWEEPER_BUNDLE_MOLE" "$APP/Contents/Resources/mole"
fi

cat > "$APP/Contents/Info.plist" << PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleExecutable</key>
    <string>$APP_NAME</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>$BUNDLE_ID</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>$APP_NAME</string>
    <key>CFBundleDisplayName</key>
    <string>$APP_NAME</string>
    <key>NSHumanReadableCopyright</key>
    <string>An unofficial window for Mole (github.com/tw93/Mole, GPL-3.0). Not affiliated with the Mole project.</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>$VERSION</string>
    <key>CFBundleVersion</key>
    <string>$BUILD_NUMBER</string>
    $UPDATE_REPO_PLIST
    <key>LSApplicationCategoryType</key>
    <string>public.app-category.utilities</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
</dict>
</plist>
PLIST

# macOS remembers privacy grants (Desktop, Documents, Downloads, Full Disk
# Access) by the app's signing identity. An ad-hoc signature changes with
# every build, so each rebuild would ask again; a development certificate
# keeps the same identity on this Mac.
IDENTITY="${SWEEPER_SIGN_IDENTITY:-}"
if [[ -z "$IDENTITY" ]]; then
    IDENTITY="$(security find-identity -v -p codesigning 2> /dev/null | awk '/"Apple Development: / { print $2; exit }')"
fi
SIGN_ARGS=(--force --sign "${IDENTITY:--}")
if [[ "${SWEEPER_HARDENED:-0}" == "1" ]]; then
    SIGN_ARGS+=(--options runtime --timestamp)
fi
# Nested executables (the bundled Mole's Go tools) get their own signature
# first; the app's signature then seals them with the other resources.
while IFS= read -r -d '' file; do
    if file -b "$file" | grep -q '^Mach-O'; then
        codesign "${SIGN_ARGS[@]}" "$file" > /dev/null
    fi
done < <(find "$APP/Contents/Resources" -type f -perm -u+x -print0)
codesign "${SIGN_ARGS[@]}" "$APP" > /dev/null
if [[ -z "$IDENTITY" || "$IDENTITY" == "-" ]]; then
    echo "Signed ad hoc"
else
    echo "Signed with $(codesign -dvv "$APP" 2>&1 | awk -F= '/^Authority=/ { print $2; exit }' | cut -d: -f1)"
fi

echo "Built $APP $VERSION ($BUILD_NUMBER) ($(lipo -archs "$APP/Contents/MacOS/$APP_NAME")), updates from ${UPDATE_REPO:-nowhere}"
