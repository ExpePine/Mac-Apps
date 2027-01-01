#!/usr/bin/env bash
# Temporary: what does macOS make of the packaged Safari extension, compared with ResumeForge's?
set -x
cd "$(dirname "$0")/.."
sw_vers; defaults read /Applications/Safari.app/Contents/Info CFBundleShortVersionString
LS=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
mkdir -p /tmp/d && hdiutil attach -nobrowse -mountpoint /tmp/d dist/LinkLog.dmg && cp -R /tmp/d/LinkLog.app /Applications/ && hdiutil detach /tmp/d
(cd /tmp && GH_TOKEN="${GH_TOKEN:-}" gh release download resumeforge-latest -R ExpePine/Mac-Apps -p '*.dmg' -O rf.dmg && hdiutil attach -nobrowse -mountpoint /tmp/d rf.dmg && cp -R /tmp/d/ResumeForge.app /Applications/ && hdiutil detach /tmp/d)
pkill -x LinkLog; rm -rf dist/LinkLog.app build/DerivedData/Build/Products
"$LS" -u "$PWD/dist/LinkLog.app"; "$LS" -u "$PWD/build/DerivedData/Build/Products/Release/LinkLog.app"
open /Applications/LinkLog.app; open /Applications/ResumeForge.app; sleep 10
pluginkit -mAvvv -p com.apple.Safari.web-extension
for a in LinkLog ResumeForge; do X="/Applications/$a.app/Contents/PlugIns/${a}Extension.appex"
  plutil -p "$X/Contents/Info.plist"; codesign -dvv --entitlements - "$X"; ls -R "$X/Contents/Resources" | head -20; done
open -a Safari; sleep 8
log show --last 2m --style compact --predicate '(process == "pkd" OR process == "Safari" OR process == "amfid" OR process == "taskgated-helper") AND (eventMessage CONTAINS[c] "linklog" OR eventMessage CONTAINS[c] "resumeforge" OR eventMessage CONTAINS[c] "unsigned")' | cut -c1-500 | head -80
