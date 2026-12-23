// Runs the extension in Chromium against made-up pages. Safari itself can't be automated from Linux.
import { chromium } from 'playwright-core'; import https from 'node:https'; import fs from 'node:fs'; import assert from 'node:assert';
import { execFileSync } from 'node:child_process';
const R = new URL('..', import.meta.url).pathname, X = '/tmp/jt-ext', U = '/tmp/jt-user';
for (const d of [X, U]) fs.rmSync(d, { recursive: true, force: true }); fs.cpSync(R + 'Web', X, { recursive: true });
const m = JSON.parse(fs.readFileSync(X + '/manifest.json')); // Chromium needs a worker; optional sites are pre-granted because no one can click its prompt
m.background = { service_worker: 'sw.js' }; m.host_permissions.push('*://*.jobs.example/*'); fs.writeFileSync(X + '/manifest.json', JSON.stringify(m)); fs.writeFileSync(X + '/sw.js', "importScripts('core.js','people.js','actions.js','background.js')");
const naukri = (t, c) => `<title>x</title><div id="r"></div><script>setTimeout(()=>{r.innerHTML='<h1 class="styles_jd-header-title__rZwM1">${t}</h1><div class="styles_jd-header-comp-name__MvqAI"><a href="#">${c}</a><span>3.6</span></div><span id="already-applied" style="display:none">Applied</span><button id="company-site-button">Apply on company site</button>'},400)</script>`;
const ld = (t, c) => `<title>x</title><h1>${t}</h1><script type="application/ld+json">${JSON.stringify({ '@type': 'JobPosting', title: t, hiringOrganization: { name: c }, jobLocation: { address: { addressLocality: 'Pune' } } })}</script><ul><li><button>Applied</button></li></ul><div id="z"></div>`;
execFileSync('openssl', ['req', '-x509', '-newkey', 'rsa:2048', '-nodes', '-days', '1', '-subj', '/CN=test', '-keyout', U + '-k.pem', '-out', U + '-c.pem'], { stdio: 'ignore' });
const tls = { key: fs.readFileSync(U + '-k.pem'), cert: fs.readFileSync(U + '-c.pem') };
const srv = https.createServer({ ...tls }, (q, s) => {
  const h = q.headers.host, p = q.url; s.setHeader('content-type', 'text/html');
  if (h.includes('naukri')) return s.end(p.startsWith('/myapply') ? '<div class="apply-status-header green"><span class="apply-message">You have successfully applied to Java Dev</span></div>' : p.includes('111111111') ? naukri('Java Developer', 'Infosys') : p.includes('222222222') ? naukri('Data Analyst', 'Tata Consultancy Services') : 'list');
  if (h.includes('jobs.example')) return s.end(p.includes('/job/') ? ld('Product Manager', 'Acme Labs Pvt Ltd') : 'search');
  if (h.includes('linkedin')) return s.end(`<title>${p.includes('company') ? '(2) Infosys: Overview | LinkedIn' : p.includes('/in/') ? '(3) Asha R - Recruiter - Infosys | LinkedIn' : p.includes('posts') ? 'Asha R on LinkedIn: Hiring tips | LinkedIn' : 'Feed | LinkedIn'}</title>page`);
  s.end('');
}).listen(0); await new Promise((r) => srv.once('listening', r)); const port = srv.address().port;
const ctx = await chromium.launchPersistentContext(U, { headless: false, executablePath: process.env.CHROME, viewport: { width: 1200, height: 800 }, args: ['--headless=new', '--ignore-certificate-errors', `--disable-extensions-except=${X}`, `--load-extension=${X}`, `--host-resolver-rules=MAP * 127.0.0.1:${port}`, '--no-proxy-server'] });
const sw = ctx.serviceWorkers()[0] || await ctx.waitForEvent('serviceworker'); const id = sw.url().split('/')[2];
const get = () => sw.evaluate(() => chrome.storage.local.get()); const put = (o) => sw.evaluate((o) => chrome.storage.local.set(o), o);
const wait = (ms) => new Promise((r) => setTimeout(r, ms)); let n = 0; const ok = (c, t) => { assert(c, t); console.log('ok', ++n, t); };
const until = async (f, t) => { for (let i = 0; i < 40; i++) { if (await f()) return ok(true, t); await wait(250); } console.log(JSON.stringify(await get(), null, 1)); ok(false, t); };
try {
  const p = await ctx.newPage();
  await p.goto('https://www.naukri.com/job-listings-java-developer-infosys-pune-111111111?src=a'); await p.mouse.move(50, 50); await wait(7000);
  let j = (await get()).jobs['naukri:111111111'];
  ok(j.title === 'Java Developer' && j.company === 'Infosys' && j.visits === 1, 'Naukri job details'); ok(j.seconds >= 4 && j.seconds <= 8, `time counted (${j.seconds.toFixed(1)}s)`); ok(j.status === 'seen', 'hidden "Applied" label ignored');
  await p.click('#company-site-button'); await until(async () => (await get()).jobs['naukri:111111111'].status === 'company_site', 'company site click');
  await p.goto('https://www.naukri.com/myapply/saveApply?strJobsarr=[111111111]'); await until(async () => (await get()).jobs['naukri:111111111'].status === 'applied', 'apply confirmation');
  await p.goto('https://www.naukri.com/java-jobs'); await wait(1200); ok(Object.keys((await get()).jobs).length === 1, 'search page is not a job');
  await p.evaluate(() => history.pushState({}, '', '/job-listings-data-analyst-tcs-222222222')); await wait(1500); await p.goto('https://www.naukri.com/job-listings-data-analyst-tcs-222222222'); await p.evaluate(() => 0); await wait(1200);
  await p.evaluate(() => { document.querySelector('#already-applied').style.display = ''; }); await until(async () => (await get()).jobs['naukri:222222222'].status === 'applied', 'visible "Applied" label');
  await p.goto('https://www.linkedin.com/company/infosys/'); await until(async () => (await get()).jobs['naukri:111111111'].linkedin, 'reached same company on LinkedIn'); ok(!(await get()).jobs['naukri:222222222'].linkedin, 'other company not marked');
  // another site, added through the same messages as the popup
  const d = await ctx.newPage(); const errs = []; d.on('pageerror', (e) => { console.log('PAGE ERROR', e.message); errs.push(e.message); }); d.on('console', (c) => c.type() === 'error' && errs.push(c.text()));
  await p.goto('https://www.jobs.example/job/pm-1234'); await wait(500); ok(!Object.keys((await get()).jobs).some((k) => k.startsWith('jobs.example')), 'new site untouched before it is added');
  await d.goto(`chrome-extension://${id}/dashboard.html`);
  ok(await d.evaluate(async () => { const [t] = await Host.api.tabs.query({ url: '*://*.jobs.example/*' }); await tell({ type: 'pendingSite', site: { host: 'jobs.example', name: 'jobs.example', pattern: Core.patternFrom(t.url), tabId: t.id } }); return tell({ type: 'finishSite' }); }), 'site added');
  await p.bringToFront(); await p.mouse.move(9, 9); await until(async () => (await get()).jobs['jobs.example:/job/pm-1234']?.company === 'Acme Labs Pvt Ltd', 'job on added site tracked'); ok((await get()).jobs['jobs.example:/job/pm-1234'].status === 'seen', '"Applied" in a list ignored');
  await p.goto('https://www.jobs.example/job/other-99'); await until(async () => (await get()).jobs['jobs.example:/job/other-99'], 'still tracked after navigation');
  await p.evaluate(() => { z.innerHTML = '<h2>Application submitted</h2>'; }); await until(async () => (await get()).jobs['jobs.example:/job/other-99'].status === 'applied', 'applied on added site');
  // feed
  const focus = await sw.evaluate(async () => (await chrome.windows.getLastFocused()).focused); console.log('# window focused:', focus);
  if (!focus) await sw.evaluate(() => { const o = chrome.windows.getLastFocused.bind(chrome.windows); chrome.windows.getLastFocused = async () => ({ ...(await o()), focused: true }); });
  const today = await d.evaluate(() => Core.dayKey(Date.now()));
  await p.goto('https://www.linkedin.com/feed/'); await wait(3000); await sw.evaluate(() => checkFeed()); let s = await get(); ok(s.feed[today].seconds >= 2 && s.feed[today].seconds < 6, 'feed time counted');
  ok(await sw.evaluate(() => chrome.action.getBadgeText({})) === '15m', 'badge shows time left');
  s.feed[today].seconds = 899; await put({ feed: s.feed }); const np = ctx.waitForEvent('page'); await wait(1200); await sw.evaluate(() => checkFeed()); const lim = await np; await lim.waitForSelector('h1'); await lim.setViewportSize({ width: 1000, height: 640 });
  ok(lim.url().includes('limit.html?beside=1') && p.url().includes('/feed/'), 'first stop opens beside the feed'); await lim.screenshot({ path: '/tmp/s-limit.png' });
  await p.bringToFront(); await p.goto('https://www.linkedin.com/feed/').catch(() => {}); await sw.evaluate(() => checkFeed()); await until(() => p.url().includes('limit.html'), 'going back to the feed is stopped');
  await p.goto('https://www.linkedin.com/messaging/'); await wait(800); ok(p.url().includes('messaging'), 'messages still open');
  await lim.bringToFront(); await lim.waitForFunction(() => /^5 more minutes$/.test([...document.querySelectorAll('button')].at(-1).textContent), null, { timeout: 15000 }); await lim.click('button:last-child'); await wait(700);
  await p.bringToFront(); await p.goto('https://www.linkedin.com/feed/'); await wait(1000); ok(p.url().includes('/feed/'), 'five more minutes works');
  // posts
  await p.goto('https://www.linkedin.com/posts/asha-r_hiring-activity-7123-ab'); const pop = await ctx.newPage(); await pop.setViewportSize({ width: 328, height: 560 });
  await pop.addInitScript(() => { const o = chrome.tabs.query.bind(chrome.tabs); chrome.tabs.query = async (q) => (q.currentWindow ? (await o({})).filter((t) => t.url.includes(window.name || 'linkedin.com/posts')) : o(q)); });
  await pop.goto(`chrome-extension://${id}/popup.html`); await pop.waitForSelector('button.primary'); await pop.fill('textarea', 'Use for interview prep'); await pop.screenshot({ path: '/tmp/s-pop-post.png' }); await pop.click('button.primary'); await until(async () => (await get()).posts?.[0]?.note === 'Use for interview prep', 'post saved from popup'); ok((await get()).posts[0].title === 'Asha R on LinkedIn: Hiring tips', 'post title');
  await p.goto('https://www.naukri.com/job-listings-java-developer-infosys-pune-111111111'); await wait(1500); await pop.evaluate(() => { window.name = 'naukri.com'; }); await pop.reload(); await pop.waitForSelector('.seg'); await pop.screenshot({ path: '/tmp/s-pop-job.png' });
  await p.goto('https://www.linkedin.com/in/Asha-R/?x=1'); await pop.evaluate(() => { window.name = 'linkedin.com/in/'; }); await pop.reload(); await pop.waitForSelector('.picks');
  ok(await pop.inputValue('[aria-label=Name]') === 'Asha R', 'person name from tab title'); await pop.screenshot({ path: '/tmp/s-pop-person.png' }); await pop.locator('.picks input').nth(0).check(); await until(async () => (await get()).people?.['asha-r']?.jobKeys.length === 1, 'person linked to a job');
  await pop.locator('.picks input').nth(0).uncheck(); await until(async () => !(await get()).people['asha-r'], 'person unlinked');
  await ctx.grantPermissions(['clipboard-read', 'clipboard-write']); await pop.fill('[aria-label="Your message"]', 'Hi Asha, I applied for the Java role.'); await pop.click('text=Copy message and save'); await until(async () => Object.values((await get()).invites || {})[0]?.note.startsWith('Hi Asha'), 'invitation and message saved'); ok(await pop.evaluate(() => navigator.clipboard.readText()) === 'Hi Asha, I applied for the Java role.', 'message copied for pasting');
  await pop.waitForSelector('text=Invited'); await pop.screenshot({ path: '/tmp/s-pop-invited.png' }); await pop.click('text=Accepted'); await until(async () => Object.values((await get()).invites)[0].status === 'accepted', 'accepted by hand');
  await p.goto('https://www.linkedin.com/feed/'); await pop.evaluate(() => { window.name = 'linkedin.com/feed'; }); await pop.reload(); await pop.waitForSelector('text=Copy link to post'); await pop.screenshot({ path: '/tmp/s-pop-feed.png' });
  ok((await sw.evaluate(() => chrome.scripting.getRegisteredContentScripts())).every((x) => !JSON.stringify(x).includes('linkedin')), 'no script registered on LinkedIn');
  // page scripts can't send extension-only messages
  ok(await d.evaluate(() => tell({ type: 'nope' }).then(() => false, () => true)), 'unknown message refused');
  // sample data for the screenshots
  const now = Date.now(), H = 3600e3; const J = (i, t, c, l, site, sec, v, st, li, ago) => ['s' + i, { key: 's' + i, site, url: 'https://www.naukri.com/', title: t, company: c, location: l, firstSeen: now - ago * H, lastSeen: now - ago * H, seconds: sec, visits: v, status: st, appliedAt: st === 'applied' ? now - ago * H : undefined, linkedin: li ? { at: now - ago * H + 6e5, url: 'https://www.linkedin.com/company/x/' } : null }];
  const feed = {}; [9, 22, 15, 6, 0, 18, 15, 12, 20, 15, 4, 15, 11, 8].forEach((x, i) => { feed[new Date(now - (13 - i) * 24 * H).toLocaleDateString('en-CA')] = { seconds: x * 60, extra: 0, stops: x >= 15 ? 1 : 0 }; });
  await put({ jobs: Object.fromEntries([J(1, 'Senior Product Manager', 'Example Payments Pvt Ltd', 'Bengaluru', 'Naukri', 412, 3, 'applied', 1, 1), J(2, 'Product Manager, Growth', 'Sample Retail Limited', 'Pune', 'Naukri', 188, 1, 'company_site', 1, 3), J(3, 'Associate Product Manager', 'Demo Health', 'Remote', 'jobs.example', 95, 2, 'seen', 0, 5), J(4, 'Program Manager', 'Placeholder Logistics', 'Mumbai', 'Naukri', 37, 1, 'seen', 0, 26)]), feed });
  const I = (slug, name, st, ago, note) => { const key = slug + '@' + (now - ago * 24 * H); return [key, { key, slug, name, url: `https://www.linkedin.com/in/${slug}/`, note, sentAt: now - ago * 24 * H, status: st, confirmed: true, ...(st === 'accepted' && { acceptedAt: now - ago * 12 * H }) }]; };
  await put({ invites: Object.fromEntries([I('asha-r', 'Asha R', 'accepted', 2, 'Hi Asha, I just applied for the Senior Product Manager role at Example Payments and would love to connect.'), I('dev-k', 'Dev K', 'pending', 1, 'Hi Dev, I came across Demo Health and liked what your team is building.'), I('mira-s', 'Mira S', 'pending', 4, ''), I('tom-b', 'Tom B', 'withdrawn', 30, '')]), people: { 'asha-r': { slug: 'asha-r', name: 'Asha R', url: 'https://www.linkedin.com/in/asha-r/', jobKeys: ['s1', 's2'], linkedAt: 5 } } });
  const go = async (v) => { await d.goto(`chrome-extension://${id}/dashboard.html#${v}`); await d.reload(); await d.waitForTimeout(400); };
  await d.setViewportSize({ width: 1200, height: 800 });
  for (const v of ['home', 'jobs', 'people', 'posts', 'focus', 'settings']) { await go(v); await d.screenshot({ path: `/tmp/s-${v}.png` }); }
  await d.bringToFront(); await go('jobs'); await d.selectOption('[aria-label="Status of Program Manager"]', 'applied'); await until(async () => (await get()).jobs.s4.status === 'applied', 'status changed by hand');
  await d.click('.item .t button >> text=Senior Product Manager'); await d.waitForSelector('#drawer h2'); ok((await d.textContent('#drawer')).includes('Asha R'), 'job shows the person linked to it'); await d.waitForTimeout(400); ok(await d.isVisible('#drawer'), 'details stay open'); await d.screenshot({ path: '/tmp/s-drawer.png' });
  await d.fill('#drawer textarea', 'Second round on Friday'); await d.keyboard.press('Tab'); await until(async () => (await get()).jobs.s1.note === 'Second round on Friday', 'job note saved');
  await d.click('#drawer >> text=Remove job'); await until(async () => !(await get()).jobs.s1 && (await get()).people['asha-r'].jobKeys.length === 1, 'job removed'); await d.click('#toast button'); await until(async () => (await get()).jobs.s1 && (await get()).people['asha-r'].jobKeys.length === 2, 'job put back with its people');
  await d.fill('[type=search]', 'retail'); ok(await d.locator('.item.job').count() === 1, 'search'); await d.fill('[type=search]', '');
  const [dl] = await Promise.all([d.waitForEvent('download'), d.click('text=Export')]); ok(fs.readFileSync(await dl.path(), 'utf8').includes('Senior Product Manager'), 'CSV export');
  await go('people'); await d.click('.item.person .t button >> text=Dev K'); await d.waitForTimeout(250); await d.screenshot({ path: '/tmp/s-person.png' }); await d.keyboard.press('Escape'); ok(await d.isHidden('#drawer'), 'escape closes details');
  await d.setInputFiles('#file', [{ name: 'Invitations.csv', mimeType: 'text/csv', buffer: Buffer.from('From,To,Sent At,Message,Direction,inviterProfileUrl,inviteeProfileUrl\nMe,Ravi P,"12/1/25, 9:00 AM",Hello Ravi,OUTGOING,https://www.linkedin.com/in/me-x,https://www.linkedin.com/in/ravi-p\n') }, { name: 'Connections.csv', mimeType: 'text/csv', buffer: Buffer.from('Notes:\n"x"\n\nFirst Name,Last Name,URL,Email Address,Company,Position,Connected On\nRavi,P,https://www.linkedin.com/in/ravi-p,,,,03 Dec 2025\nSome,Stranger,https://www.linkedin.com/in/some-stranger,,,,04 Dec 2025\n') }]);
  await until(async () => Object.values((await get()).invites).find((i) => i.slug === 'ravi-p')?.status === 'accepted', 'LinkedIn data file imported'); ok(!JSON.stringify(await get()).includes('tranger'), 'other connections not kept');
  await go('settings'); const [b] = await Promise.all([d.waitForEvent('download'), d.click('text=Save backup')]); const bp = await b.path(), saved = JSON.parse(fs.readFileSync(bp)); ok(saved.app === 'job-trail' && saved.people['asha-r'].jobKeys.length === 2 && Object.keys(saved.invites).length === 5, 'backup has everything');
  await p.goto('https://www.naukri.com/java-jobs'); await d.bringToFront(); await put({ jobs: {}, posts: [], people: {}, invites: {} }); await d.reload(); await d.setInputFiles('#file', { name: 'b.json', mimeType: 'application/json', buffer: fs.readFileSync(bp) }); await until(async () => { const s = await get(); return s.jobs.s4 && Object.keys(s.invites).length === 5; }, 'backup restored');
  delete saved.people; delete saved.invites; await d.setInputFiles('#file', { name: 'old.json', mimeType: 'application/json', buffer: Buffer.from(JSON.stringify(saved)) }); await d.click('dialog .primary'); await until(async () => { const s = await get(); return !Object.keys(s.people).length && s.jobs.s1; }, '1.0 backup still restores after asking');
  await d.emulateMedia({ colorScheme: 'dark' }); for (const v of ['focus', 'home']) { await go(v); await d.screenshot({ path: `/tmp/s-dark-${v}.png` }); }
  await d.emulateMedia({ colorScheme: 'light' }); await d.setViewportSize({ width: 760, height: 700 }); await go('jobs'); await d.screenshot({ path: '/tmp/s-narrow.png' });
  await put({ jobs: {}, posts: [], people: {}, invites: {}, settings: {}, lastImport: null }); await d.setViewportSize({ width: 1200, height: 800 }); await go('home'); await d.screenshot({ path: '/tmp/s-first.png' });
  ok(!errs.length, 'no page errors ' + errs.join('; '));
} finally { await ctx.close(); srv.close(); }
