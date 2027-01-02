#!/usr/bin/env bash
# Installs dist/JobTrail.dmg on a throwaway Mac (GitHub's) with made-up data and checks the parts Linux can't.
# Don't run this on a Mac you use: it writes to Job Trail's data folder and Downloads.
set -euo pipefail
[ "${CI:-}" = "true" ] || { echo "Only for CI: this would overwrite your Job Trail data."; exit 1; }
cd "$(dirname "$0")/.."; mkdir -p shots build
DATA="$HOME/Library/Application Support/Job Trail"; NOW=$(($(date +%s) * 1000)); fail=0
ok() { echo "ok   $1"; }; bad() { echo "FAIL $1"; fail=1; }
until_true() { for _ in $(seq 1 25); do eval "$2" >/dev/null 2>&1 && { ok "$1"; return; }; sleep 1; done; bad "$1"; }
shot() { screencapture -x "shots/$1.png" || true; }

hdiutil attach dist/JobTrail.dmg -nobrowse -mountpoint /tmp/jt-dmg -quiet
ditto "/tmp/jt-dmg/Job Trail.app" "/Applications/Job Trail.app"; hdiutil detach /tmp/jt-dmg -quiet
mkdir -p "$DATA/state"
job() { printf '"%s":{"key":"%s","site":"Naukri","url":"https://www.naukri.com/","title":"%s","company":"%s","location":"Pune","firstSeen":%s,"lastSeen":%s,"seconds":%s,"visits":2,"status":"%s","manual":false,"linkedin":null}' "$1" "$1" "$2" "$3" "$NOW" "$NOW" "$4" "$5"; }
echo "{$(job a 'Senior Product Manager' 'Example Payments' 412 seen),$(job b 'Program Manager' 'Sample Retail' 95 seen)}" > "$DATA/state/jobs.json"
echo 5 > "$DATA/state/lastOp.json"

echo "== Shared folder, from inside the extension's sandbox"
SB=build/Sandbox.app/Contents; mkdir -p "$SB/MacOS"
cat > "$SB/Info.plist" <<P
<?xml version="1.0"?><plist version="1.0"><dict><key>CFBundleIdentifier</key><string>com.raj.JobTrail.sandboxtest</string><key>CFBundleExecutable</key><string>t</string><key>CFBundlePackageType</key><string>APPL</string></dict></plist>
P
swiftc Shared/Store.swift test/sandbox/main.swift -o "$SB/MacOS/t"
codesign -d --entitlements - --xml "/Applications/Job Trail.app/Contents/PlugIns/JobTrailExtension.appex" 2>/dev/null > build/ent.plist
codesign -s - --entitlements build/ent.plist --force build/Sandbox.app
sips -s format jpeg test/sample-feed.png --out build/sample.jpg >/dev/null
base64 -i build/sample.jpg | "$SB/MacOS/t" && ok "the extension can reach only that folder" || bad "the extension can reach only that folder"

echo "== The app"
defaults write com.raj.JobTrail clip -bool true
open "/Applications/Job Trail.app"
until_true "the app starts" 'pgrep -x "Job Trail"'
sleep 5; shot 1-window
until_true "macOS knows the Safari extension" 'pluginkit -m -A -p com.apple.Safari.web-extension | grep com.raj.JobTrail.Extension'

echo "== A capture from Safari"
for _ in $(seq 1 45); do grep -q "We shipped the new release" "$DATA/ops.json" 2>/dev/null && break; sleep 1; done
python3 - "$DATA/ops.json" <<'PY' && ok "the capture is read on the Mac and sorted into posts" || bad "the capture is read on the Mac and sorted into posts"
import json, sys
s = [o["m"]["shot"] for o in json.load(open(sys.argv[1])) if o["m"]["type"] == "shot"][0]
print("ok   read:", s["kind"], [(e["name"], e["headline"], e["when"], e.get("reactions"), e.get("comments")) for e in s["entries"]])
sys.exit(not (s["kind"] == "post" and [e["name"] for e in s["entries"]] == ["Ana Example", "Sample Ltd"] and s["note"] == "Sample"))
PY
[ "$(ls "$DATA/Screenshots" | wc -l)" -eq 1 ] && [ -z "$(ls "$DATA/Inbox")" ] && ok "its picture is kept and the inbox is empty" || bad "its picture is kept and the inbox is empty"

echo "== The message sent with an invitation"
sips -s format jpeg test/sample-note.png --out "$DATA/Inbox/note-test.jpg" >/dev/null
echo '{"url":"https://www.linkedin.com/search/results/people/","title":"Search | LinkedIn","kind":"","note":"","at":1798900000000}' > "$DATA/Inbox/note-test.json"
for _ in $(seq 1 45); do grep -q "note-test" "$DATA/ops.json" 2>/dev/null && break; sleep 1; done
python3 - "$DATA/ops.json" <<'PY' && ok "the message is read with the right person" || bad "the message is read with the right person"
import json, sys
e = [o["m"]["shot"] for o in json.load(open(sys.argv[1])) if o["m"]["type"] == "shot" and o["m"]["shot"]["id"] == "note-test"][0]["entries"]
print("ok   read:", e)
words = " ".join(e[0]["talk"][0]["text"].split())
sys.exit(not (len(e) == 1 and e[0]["name"] == "Bo Sample" and words.startswith("Hi Bo") and words.endswith("short chat about the team.")))
PY

echo "== LinkLog's library"
LL="$HOME/Library/Application Support/LinkLog"; mkdir -p "$LL/Screenshots"; cp test/sample-feed.png "$LL/Screenshots/LL1.png"; echo '[{"name":"Ana"}]' > "$LL/library.json"
swiftc App/Shots.swift App/Search.swift Shared/Store.swift test/linklog/main.swift -o build/linklog-test && build/linklog-test && [ -f "$LL/Screenshots/LL1.png" ] && ok "LinkLog's lists and pictures are copied, and its own stay" || bad "LinkLog's lists and pictures are copied, and its own stay"

echo "== A copied post link"
front() { lsappinfo info -only name "$(lsappinfo front)"; }
open -a Safari
for _ in $(seq 1 30); do front | grep -q Safari && break; sleep 1; open -a Safari; done; sleep 4; echo "in front: $(front)"
printf 'https://www.linkedin.com/in/not-a-post/' | pbcopy; sleep 3
printf 'https://www.linkedin.com/posts/jane-doe_a-sample-post-activity-7000000000000000000-abcd?utm_source=share' | pbcopy
until_true "a copied post link is saved by itself" 'grep -q a-sample-post "$DATA/ops.json"'
echo "in front after: $(front)"
grep -q not-a-post "$DATA/ops.json" 2>/dev/null && bad "other links are left alone" || ok "other links are left alone"
shot 2-copied

echo "== LinkedIn's data file"
osascript -e 'quit app "Job Trail"' || pkill -x "Job Trail"; sleep 2
defaults write com.raj.JobTrail downloads -bool true
mkdir -p "$HOME/Downloads/Basic_LinkedInDataExport_12-23-2026"; ditto -x -k test/export.zip "$HOME/Downloads/Basic_LinkedInDataExport_12-23-2026"
"/Applications/Job Trail.app/Contents/MacOS/Job Trail" & # started from here, so it can use this shell's access to Downloads
until_true "an unzipped data folder is imported by itself" 'grep -q ravi-p "$DATA/ops.json"'
sleep 2; shot 3-imported
cp test/export.zip "$HOME/Downloads/Complete_LinkedInDataExport_12-24-2026.zip"; touch "$HOME/Downloads/Complete_LinkedInDataExport_12-24-2026.zip"
until_true "a .zip is imported by itself" '[ "$(grep -o "\"import\"" "$DATA/ops.json" | wc -l)" -ge 2 ]'

echo "== The extension in Apple's WebKit"
if swiftc -target "$(uname -m)-apple-macos15.4" Shared/Store.swift test/webkit/main.swift -o build/webkit-test; then
    build/webkit-test "/Applications/Job Trail.app/Contents/PlugIns/JobTrailExtension.appex/Contents/Resources" && ok "WebKit loads the extension and it syncs with the app" || bad "WebKit loads the extension and it syncs with the app"
else bad "the WebKit test compiles"; fi
if swiftc -target "$(uname -m)-apple-macos15.4" test/asks/main.swift -o build/asks-test; then
    build/asks-test "/Applications/Job Trail.app/Contents/PlugIns/JobTrailExtension.appex/Contents/Resources" && ok "Job Trail asks for no other website, and still times the feed" || bad "Job Trail asks for no other website, and still times the feed"
else bad "the website access test compiles"; fi
sleep 4; shot 4-synced
exit $fail
