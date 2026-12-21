#!/usr/bin/env bash
# Builds QT.app (universal: Apple Silicon + Intel) and packs it into dist/QT.dmg.
# Usage: scripts/build-dmg.sh [version] [build-number]
# Runs on macOS with Xcode or the Command Line Tools installed.
set -euo pipefail

VERSION="${1:-1.0}"
BUILD_NUMBER="${2:-1}"

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

DIST="$ROOT/dist"
rm -rf "$DIST"
mkdir -p "$DIST/obj"
APP="$DIST/QT.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

echo "==> Compiling (release, universal)"
swiftc -O -target arm64-apple-macos12.0  QT.swift -o "$DIST/obj/QT-arm64"
swiftc -O -target x86_64-apple-macos12.0 QT.swift -o "$DIST/obj/QT-x86_64"
lipo -create "$DIST/obj/QT-arm64" "$DIST/obj/QT-x86_64" -output "$APP/Contents/MacOS/QT"
rm -rf "$DIST/obj"

sed -e "s/__VERSION__/$VERSION/g" -e "s/__BUILD__/$BUILD_NUMBER/g" \
    "$ROOT/Resources/Info.plist" > "$APP/Contents/Info.plist"

echo "==> Ad-hoc signing (no Apple Developer account)"
codesign --force --sign - "$APP"
codesign --verify --verbose "$APP"
lipo -info "$APP/Contents/MacOS/QT"

echo "==> Creating DMG"
STAGING="$DIST/dmg-staging"
mkdir -p "$STAGING"
cp -R "$APP" "$STAGING/"
ln -s /Applications "$STAGING/Applications"
hdiutil create -volname "QT" -srcfolder "$STAGING" -ov -format UDZO "$DIST/QT.dmg"
rm -rf "$STAGING"

echo "==> Done: $DIST/QT.dmg"
