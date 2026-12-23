#!/usr/bin/env bash
# Builds Job Trail.app (Apple silicon + Intel) with its Safari extension inside, ad-hoc signs it and packs dist/JobTrail.dmg.
# Usage: scripts/build-dmg.sh [version] [build-number]. Needs macOS with Xcode; fetches XcodeGen if it's missing.
set -euo pipefail
VERSION="${1:-2.0.0}"; BUILD_NUMBER="${2:-1}"
cd "$(dirname "$0")/.."
rm -rf dist build; mkdir -p dist build
XCODEGEN="$(command -v xcodegen || true)"
if [ -z "$XCODEGEN" ]; then # Homebrew compiles it from source on Intel, which takes minutes
    curl -fsSL -o build/xcodegen.zip https://github.com/yonaskolb/XcodeGen/releases/download/2.45.3/xcodegen.zip
    echo "0c90f4d28ca57335f9fa78cf5bf6dabfe20a232036dabe36de2eef79cb7c0878  build/xcodegen.zip" | shasum -a 256 -c -
    unzip -q build/xcodegen.zip -d build; XCODEGEN=build/xcodegen/bin/xcodegen
fi
"$XCODEGEN" generate --spec project.yml
xcodebuild -project JobTrail.xcodeproj -scheme JobTrail -configuration Release -destination 'generic/platform=macOS' -derivedDataPath build \
    ARCHS="arm64 x86_64" ONLY_ACTIVE_ARCH=NO MARKETING_VERSION="$VERSION" CURRENT_PROJECT_VERSION="$BUILD_NUMBER" \
    CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= CODE_SIGNING_REQUIRED=YES CODE_SIGNING_ALLOWED=YES -quiet build

APP="dist/dmg/Job Trail.app"; mkdir -p dist/dmg
ditto "build/Build/Products/Release/Job Trail.app" "$APP"
APPEX="$APP/Contents/PlugIns/JobTrailExtension.appex"
for f in "$APPEX/Contents/Resources/manifest.json" "$APPEX/Contents/Resources/background.js" "$APPEX/Contents/Resources/icon-48.png" "$APP/Contents/Resources/Web/dashboard.html"; do
    test -f "$f" || { echo "error: missing $f"; ls -R "$APP/Contents"; exit 1; }
done
codesign --verify --deep --strict --verbose=2 "$APP"
codesign -d --entitlements - --xml "$APPEX" 2>/dev/null | grep -q "app-sandbox" || { echo "error: the extension isn't sandboxed, so Safari would ignore it"; exit 1; }
for bin in "$APP/Contents/MacOS/Job Trail" "$APPEX/Contents/MacOS/JobTrailExtension"; do lipo "$bin" -verify_arch x86_64 arm64; done
ln -s /Applications dist/dmg/Applications
hdiutil create -volname "Job Trail" -srcfolder dist/dmg -ov -format UDZO dist/JobTrail.dmg
