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
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CONFIG="${1:-release}"
APP_NAME="Sweeper"
BUNDLE_ID="local.sweeper.Sweeper"
VERSION="0.1.0"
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
    <string>1</string>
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

echo "Built $APP ($(lipo -archs "$APP/Contents/MacOS/$APP_NAME"))"
