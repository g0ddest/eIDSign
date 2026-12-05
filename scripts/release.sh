#!/usr/bin/env bash
# Release build: a universal app signed with Developer ID, notarized and stapled, in a signed and notarized DMG with
# a drag-to-Applications window. Needs create-dmg (brew) and a notarytool profile, created once:
#   xcrun notarytool store-credentials eidsign-notary --team-id <TEAM>
# The Bit4id driver is not bundled unless BIT4ID_DRIVER names it (and Bit4id has agreed to the distribution):
#   scripts/release.sh                                  → dist/eIDSign-<version>.dmg, no driver
#   BIT4ID_DRIVER=/path/to/libbit4xpki.dylib scripts/release.sh   → with the driver in Contents/Frameworks
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="${VERSION:-$(sed -n 's/.*MARKETING_VERSION: "\([^"]*\)".*/\1/p' App/project.yml | head -1)}"
BUILD_NUMBER="${BUILD_NUMBER:-$(date +%Y%m%d%H%M)}"
NOTARY_PROFILE="${NOTARY_PROFILE:-eidsign-notary}"
IDENTITY="${IDENTITY:-Developer ID Application: Vitalii Velicodnii (TXY49DW96F)}"
TEAM="${TEAM:-TXY49DW96F}"

DIST=dist
# Intermediates live in a .noindex folder, so Spotlight and Launchpad don't list extra copies of the app.
BUILD="$DIST/build.noindex"
ARCHIVE="$BUILD/eIDSign-$VERSION.xcarchive"
APP_DIR="$BUILD/app"
APP="$APP_DIR/eIDSign.app"
DMG="$DIST/eIDSign-$VERSION.dmg"

rm -rf "$APP_DIR" "$ARCHIVE" "$DMG"
mkdir -p "$APP_DIR"

scripts/app.sh generate
xcodebuild archive -project App/EIDSign.xcodeproj -scheme EIDSign -configuration Release \
    -derivedDataPath "$BUILD/derived" -archivePath "$ARCHIVE" -destination 'generic/platform=macOS' \
    ARCHS="arm64 x86_64" ONLY_ACTIVE_ARCH=NO \
    MARKETING_VERSION="$VERSION" CURRENT_PROJECT_VERSION="$BUILD_NUMBER" BIT4ID_DRIVER="${BIT4ID_DRIVER:-}" \
    CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM="$TEAM" CODE_SIGN_IDENTITY="$IDENTITY" \
    OTHER_CODE_SIGN_FLAGS="-o runtime --timestamp" | grep -E '^(\*\*|error:|Bit4id driver)' || true
[[ -d "$ARCHIVE/Products/Applications/eIDSign.app" ]] || { echo "archive failed" >&2; exit 1; }
ditto "$ARCHIVE/Products/Applications/eIDSign.app" "$APP"
codesign --verify --deep --strict --verbose=2 "$APP"
if [[ -f "$APP/Contents/Frameworks/libbit4xpki.dylib" ]]; then echo "Bit4id driver: bundled"; else echo "Bit4id driver: not bundled"; fi

# The app gets its own ticket too, so it opens without a network check once copied out of the DMG.
ditto -c -k --keepParent "$APP" "$BUILD/eIDSign.zip"
xcrun notarytool submit "$BUILD/eIDSign.zip" --keychain-profile "$NOTARY_PROFILE" --wait
xcrun stapler staple "$APP"
rm "$BUILD/eIDSign.zip"

create-dmg \
    --volname "eIDSign" \
    --background "scripts/dmg/background.tiff" \
    --window-pos 200 120 \
    --window-size 660 400 \
    --icon-size 160 \
    --icon "eIDSign.app" 180 170 \
    --hide-extension "eIDSign.app" \
    --app-drop-link 480 170 \
    --no-internet-enable \
    --codesign "$IDENTITY" \
    --notarize "$NOTARY_PROFILE" \
    "$DMG" \
    "$APP_DIR/"
spctl --assess --type open --context context:primary-signature --verbose=2 "$DMG"
shasum -a 256 "$DMG"
