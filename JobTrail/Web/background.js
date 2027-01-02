'use strict';
const api = globalThis.browser ?? globalThis.chrome;
const LIMIT_PAGE = api.runtime.getURL('limit.html');
const KEYS = [...Actions.DATA, 'feedSince', 'lastOp', 'noticeFor', 'pendingSite'];

// Every change goes through one queue, so two tabs can't overwrite each other.
let queue = Promise.resolve();
function change(fn, keys = KEYS) {
  const run = queue.then(async () => {
    const state = await api.storage.local.get(keys);
    const out = await fn(state);
    await api.storage.local.set(Object.fromEntries(keys.filter((k) => state[k] !== undefined).map((k) => [k, state[k]])));
    return out;
  });
  queue = run.catch((e) => console.error('Job Trail', e));
  return run;
}

// ---- LinkedIn feed timer. Only the addresses of LinkedIn tabs are read. ----
// Every tab lookup must name LinkedIn. Reading any other tab makes Safari ask for access to the site it shows.
const LINKEDIN = { url: ['*://*.linkedin.com/*'] };
async function currentTab() {
  const win = await api.windows.getLastFocused().catch(() => null);
  if (!win || !win.focused) return null;
  const [tab] = await api.tabs.query({ active: true, windowId: win.id, ...LINKEDIN });
  return tab || null;
}
// One check at a time: several tab events arrive together, and each check must see the result of the last.
let checking = Promise.resolve();
const checkFeed = () => (checking = checking.then(checkFeedNow).catch((e) => console.error('Job Trail', e)));
async function checkFeedNow() {
  const tab = await currentTab();
  const onFeed = !!tab && Core.isFeed(tab.url);
  const act = await change((s) => {
    const now = Date.now();
    const first = onFeed && !s.feedSince;
    if (!onFeed && !s.feedSince) return null;
    Core.settleFeed(s, onFeed, now);
    const f = Core.feedStatus(s, now);
    if (!onFeed || !f.on) return { f };
    if (!f.over) return { f, first };
    Core.feedDay(s, now).stops++;
    s.feedSince = null;
    // First time over: open the stop page beside the feed, so a half-written post isn't lost.
    const notice = `${Core.dayKey(now)}:${f.allowed}`;
    const seen = s.noticeFor === notice;
    s.noticeFor = notice;
    return { f, stop: seen ? 'replace' : 'beside' };
  }, ['feed', 'feedSince', 'settings', 'noticeFor']);
  if (!act) return;
  const { f, stop } = act;
  if (stop && !Core.isFeed((await api.tabs.query(LINKEDIN)).find((t) => t.id === tab.id)?.url)) return; // already moved on
  if (stop === 'replace') await api.tabs.update(tab.id, { url: LIMIT_PAGE }).catch(() => api.tabs.create({ url: LIMIT_PAGE }));
  if (stop === 'beside') await api.tabs.create({ url: LIMIT_PAGE + '?beside=1', index: tab.index + 1 });
  const badge = onFeed && f.on && !stop ? `${Math.ceil(f.left / 60)}m` : '';
  await api.action.setBadgeText({ text: badge });
  if (onFeed && f.on && !stop && f.left < 60) api.alarms.create('limit', { when: Date.now() + Math.max(1000, f.left * 1000 + 500) });
}

async function checkCompany(tab) {
  if (!tab?.url || !Core.companySlug(tab.url)) return;
  await change((s) => Core.recordCompanyVisit(s, tab.url, tab.title, Date.now()), ['jobs']);
}

api.tabs.onActivated.addListener(async ({ tabId }) => {
  checkFeed();
  checkCompany((await api.tabs.query(LINKEDIN)).find((t) => t.id === tabId));
});
api.tabs.onUpdated.addListener((id, info, tab) => {
  if (info.url || info.status || info.title) { if (tab.active) { checkFeed(); checkCompany(tab); } }
});
api.tabs.onRemoved.addListener(() => checkFeed());
api.windows.onFocusChanged.addListener(() => checkFeed());
api.alarms.onAlarm.addListener(() => { checkFeed(); sync(); });
api.alarms.get('tick').then((a) => { if (!a) api.alarms.create('tick', { periodInMinutes: 1 }); });

// ---- Extra job sites ----
const scriptId = (host) => 'site-' + host;
const origins = (host) => [`*://*.${host}/*`];
async function registerSites() {
  const { sites = {} } = await api.storage.local.get('sites');
  const have = new Set((await api.scripting.getRegisteredContentScripts()).map((s) => s.id));
  for (const { host } of Object.values(sites)) {
    if (Core.isLinkedIn(`https://${host}/`)) continue; // never run on LinkedIn, even if a backup lists it
    if (have.has(scriptId(host)) || !(await api.permissions.contains({ origins: origins(host) }))) continue;
    await api.scripting.registerContentScripts([{ id: scriptId(host), matches: origins(host), js: ['core.js', 'jobs.js'], runAt: 'document_idle' }]).catch((e) => { if (!/duplicate/i.test(e.message)) throw e; });
  }
}
/** Finishes adding a site once Safari has granted access. Safe to run twice. */
async function finishSite() {
  const { pendingSite: p } = await api.storage.local.get('pendingSite');
  if (!p || Core.isLinkedIn(`https://${p.host}/`) || !(await api.permissions.contains({ origins: origins(p.host) }))) return false;
  await change((s) => { (s.sites ||= {})[p.host] = { host: p.host, name: p.name, pattern: p.pattern }; s.pendingSite = null; });
  await registerSites(); await makeMenus();
  if (p.tabId != null) await api.scripting.executeScript({ target: { tabId: p.tabId }, files: ['core.js', 'jobs.js'] }).catch(() => {});
  return true;
}
api.permissions.onAdded?.addListener(() => finishSite());
registerSites().catch((e) => console.error('Job Trail', e));

// ---- Nothing runs inside LinkedIn's pages. Version 1.2 could add a script there; make sure it's gone. ----
api.scripting.unregisterContentScripts({ ids: ['linkedin'] }).catch(() => {});
function flash(text) { api.action.setBadgeText({ text }); setTimeout(() => checkFeed().then(() => api.action.getBadgeText({})).then((t) => { if (t === text) api.action.setBadgeText({ text: '' }); }), 2500); }

// ---- Right-click menus ----
async function makeMenus() {
  const { sites = {} } = await api.storage.local.get('sites');
  const jobs = ['*://*.naukri.com/*', ...Object.keys(sites).filter((h) => !Core.isLinkedIn(`https://${h}/`)).flatMap(origins)];
  const quiet = () => void api.runtime.lastError;
  api.contextMenus.removeAll(() => {
    api.contextMenus.create({ id: 'save-post', title: 'Save this LinkedIn post', contexts: ['page', 'link', 'selection'], documentUrlPatterns: ['*://*.linkedin.com/*'] }, quiet);
    api.contextMenus.create({ id: 'save-chip', title: 'Save to JD chips', contexts: ['selection'], documentUrlPatterns: jobs }, quiet);
  });
}
makeMenus().catch((e) => console.error('Job Trail', e));
api.contextMenus.onClicked.addListener(async (info, tab) => {
  let saved = false;
  if (info.menuItemId === 'save-post') {
    const fromPage = Core.postUrl(info.pageUrl), link = Core.postUrl(info.linkUrl || '') || fromPage;
    const title = link && link === fromPage ? Core.linkedInTitle(tab?.title) : '';
    saved = await change((s) => !!Core.savePost(s, { url: link, title, text: info.selectionText || '' }, Date.now()), ['posts']);
  } else if (info.menuItemId === 'save-chip') {
    // Ask the page for the selection, because the menu's own copy loses the line breaks.
    const text = tab?.id != null ? (await api.tabs.sendMessage(tab.id, { type: 'selection' }).catch(() => null)) || info.selectionText : info.selectionText;
    saved = await change((s) => { const u = info.pageUrl || tab?.url || ''; return !!Core.saveChip(s, { text, job: Core.jobKey(u, Core.siteFor(s.sites, u) || { host: 'naukri.com' }) }, Date.now()); }, ['chips', 'jobs', 'sites']);
  }
  flash(saved ? '✓' : '?');
});

// ---- Messages from job pages, the popup and the dashboard ----
const fromPages = { // the only messages a web page's script may send
  site: (m, sender) => api.storage.local.get('sites').then(({ sites }) => Core.siteFor(sites, sender.tab?.url || sender.url)),
  job: (m) => change((s) => { Core.recordJob(s, m.job, m.seconds, Date.now()); }, ['jobs']),
  jd: (m) => change((s) => Core.saveJd(s, m.key, m.text, Date.now()), ['jobs', 'jds']),
  naukriApplied: (m) => change((s) => { const j = s.jobs?.['naukri:' + m.id]; if (j) Core.applyStatus(j, 'applied', Date.now()); }),
};
/** Things that must follow a change, whether it was made here or in the Mac app. */
async function after(m) {
  if (m.type === 'settings') checkFeed();
  if (m.type === 'restore') { await registerSites(); await makeMenus(); }
  if (m.type === 'removeSite') {
    await api.scripting.unregisterContentScripts({ ids: [scriptId(m.host)] }).catch(() => {});
    await api.permissions.remove({ origins: origins(m.host) }).catch(() => {});
    await makeMenus();
  }
}
const fromExtension = {
  snooze: () => change((s) => { const f = Core.feedStatus(s, Date.now()); Core.feedDay(s, Date.now()).extra += f.snoozeMin + Math.max(0, f.used - f.allowed) / 60; }, ['feed', 'settings']),
  pendingSite: (m) => change((s) => { s.pendingSite = m.site; }, ['pendingSite']),
  finishSite: () => finishSite(),
  openApp: () => native({ type: 'open', page: '' }).then((r) => !!r),
};
for (const type of Actions.names) if (!Object.hasOwn(fromPages, type)) fromExtension[type] = (m) => change((s) => Actions.act(s, m, Date.now())).then(async (r) => { await after(m); return r; });

// ---- The Mac app. It shows this data and sends back what you change there. ----
const native = (m) => (api.runtime.sendNativeMessage ? Promise.resolve().then(() => api.runtime.sendNativeMessage('com.raj.JobTrail', m)).catch(() => null) : Promise.resolve(null));
const sent = {}; // what the app already has, so only changes are sent
let syncing = null, lastSync = 0, later = null;
function sync(now = false) {
  if (syncing) return syncing;
  const wait = now ? 0 : lastSync + 8000 - Date.now();
  if (wait > 0) { later ??= setTimeout(() => { later = null; sync(true); }, wait); return Promise.resolve(); }
  return (syncing = syncNow().catch((e) => console.error('Job Trail', e)).finally(() => { syncing = null; lastSync = Date.now(); }));
}
async function syncNow() {
  const { linked } = await api.storage.local.get('linked');
  const hello = await native({ type: 'pull', all: !linked });
  if (!hello?.ok) return; // no Mac app here: everything still works in Safari
  if (!linked) {
    const theirs = Object.fromEntries(Object.entries(hello.state || {}).map(([k, v]) => [k, JSON.parse(v)]));
    await change((s) => { Object.assign(s, Actions.merge(s, theirs)); s.lastOp = Math.max(s.lastOp || 0, theirs.lastOp || 0); });
    await api.storage.local.set({ linked: true });
    await registerSites();
  }
  for (const op of JSON.parse(hello.ops || '[]')) {
    const fresh = await change((s) => { if (op.id <= (s.lastOp || 0)) return false; s.lastOp = op.id; try { Actions.act(s, op.m, op.id); } catch (e) { console.error('Job Trail', e); } return true; });
    if (fresh) await after(op.m).catch((e) => console.error('Job Trail', e));
  }
  const state = await api.storage.local.get([...Actions.DATA, 'lastOp']), out = {};
  for (const [k, v] of Object.entries(state)) { const t = JSON.stringify(v); if (t !== sent[k]) out[k] = t; }
  if (!Object.keys(out).length) return;
  if ((await native({ type: 'push', state: out }))?.ok) Object.assign(sent, out);
}
api.storage.onChanged.addListener(() => sync());
sync(true);

api.runtime.onMessage.addListener((m, sender, reply) => {
  const own = (sender.url || '').startsWith(api.runtime.getURL(''));
  const fn = (Object.hasOwn(fromPages, m?.type) && fromPages[m.type]) || (own && Object.hasOwn(fromExtension, m?.type) && fromExtension[m.type]);
  if (!fn) return false;
  Promise.resolve(fn(m, sender)).then((r) => reply({ ok: true, result: r ?? null }), (e) => reply({ ok: false, error: String(e?.message || e) }));
  return true;
});
