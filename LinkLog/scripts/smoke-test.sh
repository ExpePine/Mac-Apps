#!/usr/bin/env bash
# Usage: scripts/smoke-test.sh [path to LinkLog.app]
# Starts the built app with one made-up capture waiting, and checks that it was read and stored.
# For CI only: it refuses to run where LinkLog already has data.
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$HOME/Library/Application Support/LinkLog"
[ ! -e "$ROOT" ] || { echo "error: $ROOT already exists"; exit 1; }

# First start: the sandboxed app must be able to create its shared folder itself.
open -n "${1:-$PWD/dist/LinkLog.app}"
for _ in $(seq 1 30); do [ -d "$ROOT/Screenshots" ] && break; sleep 1; done
[ -d "$ROOT/Screenshots" ] || { echo "error: the app did not create its folder"; exit 1; }

# macOS must list the Safari extension once the app has run.
for _ in $(seq 1 15); do
  FOUND="$(pluginkit -mA -p com.apple.Safari.web-extension)"
  [[ "$FOUND" == *com.rajmishra.LinkLog.Extension* ]] && break
  sleep 1
done
[[ "$FOUND" == *com.rajmishra.LinkLog.Extension* ]] || { echo "error: the Safari extension was not registered"; exit 1; }

ID="11111111-2222-3333-4444-555555555555"
mkdir -p "$ROOT/Inbox"
cp Tests/sample-feed.png "$ROOT/Inbox/$ID.png"
cat > "$ROOT/Inbox/tmp" <<JSON
{"id":"$ID","capturedAt":800000000,"url":"https://www.linkedin.com/feed/","pageTitle":"Feed | LinkedIn","note":"Sample","imageFile":"$ID.png"}
JSON
mv "$ROOT/Inbox/tmp" "$ROOT/Inbox/$ID.json"
for _ in $(seq 1 60); do [ -f "$ROOT/library.json" ] && break; sleep 1; done
[ -f "$ROOT/library.json" ] || { echo "error: the capture was not imported"; exit 1; }
sleep 3
mkdir -p dist; screencapture -x dist/app.png || true
python3 - "$ROOT/library.json" <<'PY'
import json, sys
c = json.load(open(sys.argv[1]))[0]
print("TEXT", [l["text"] for l in c["lines"]])
print("ENTRIES", json.dumps(c["entries"], indent=1))
names = [e["name"] for e in c["entries"]]
if c["kind"] != "post" or names != ["Ana Example", "Sample Ltd"]:
    sys.exit(f"error: unexpected result {c['kind']} {names} {c.get('problem')}")
PY
[ -z "$(ls "$ROOT/Inbox")" ] || { echo "error: inbox was not emptied"; exit 1; }
# Reopen on each of the other screens.
for SCREEN in people todo sectors; do
  pkill -x LinkLog; sleep 2
  open -n "${1:-$PWD/dist/LinkLog.app}" --args -section "$SCREEN"
  sleep 5
  pgrep -x LinkLog >/dev/null || { echo "error: the $SCREEN screen did not stay open"; exit 1; }
  screencapture -x "dist/$SCREEN.png" || true
done
echo "Smoke test passed"
