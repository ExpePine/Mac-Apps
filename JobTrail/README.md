# Job Trail

One Mac app for a job search: jobs you read on Naukri and sites you add, people you invite on LinkedIn, parts of job descriptions you keep, posts you save, and a daily limit on the LinkedIn feed. The Safari extension is inside the app.

- **App/**: the Mac app. A window and menu bar item around the dashboard, plus two optional watchers (copied LinkedIn post links, LinkedIn's data file in Downloads).
- **Web/**: the Safari extension. `dashboard.html` is also what the Mac app shows. `core.js`, `shots.js` (screenshots, to-do list), `people.js` and `actions.js` hold all the logic and run in both.
- **Extension/**: answers the extension's messages. **Shared/Store.swift**: the folder both use, `~/Library/Application Support/Job Trail/`.
- **scripts/build-dmg.sh** builds `dist/JobTrail.dmg` for Intel and Apple silicon, macOS 13 or later.

Safari is where data is recorded. It writes a copy to the shared folder. Changes made in the app wait in `ops.json` until Safari applies them; both run the same `Actions.act`, so they end up equal.

## Rule: nothing runs inside LinkedIn's pages

LinkedIn's rules ban browser plugins that scrape or copy its pages. Job Trail registers no script there. It uses the tab's address and title, one screenshot of the visible part when you press Capture, links you copy yourself, and the data file LinkedIn gives you. People to connect with come from a web search service (`App/Search.swift`, `Web/find.js`), never from LinkedIn. `test/actions.test.js` checks this. Don't add anything meant to hide the extension from LinkedIn.

## Tests

`npm install`, then `npm test` (logic), and `CHROME=/path/to/chrome npm run e2e` / `npm run app` (Chromium, made-up pages). GitHub installs the finished .dmg on Intel Macs and runs `scripts/check-on-mac.sh`.
