# QT — Quick Thinker (macOS menu-bar app)

A ⚡ icon in the menu bar. Click it, press **Start**, and QT flashes **10 short cards**
(15 words or fewer each). You have **3 seconds** per card to type the first thing that
comes to mind — 30 seconds in total. A three-segment progress bar fills one segment per
second (green → orange → red), and the card moves on by itself when time runs out.

- On the start screen, set the number of cards (5–20, default 10) and seconds per
  card (1–10, default 3). QT remembers your choice.
- Press Return to move to the next card early.
- Closing the popup mid-round cancels the round.
- At the end you see all 10 answers and can copy them. Each round is appended to
  `~/Library/Application Support/QT/history.jsonl`.

## Download
GitHub Releases → **qt-latest** → `QT.dmg`. Drag QT to Applications, then on first launch
System Settings › Privacy & Security › Open Anyway (the app is ad-hoc signed).

## Build locally
```bash
cd QT && ./scripts/build-dmg.sh   # → QT/dist/QT.dmg
```
