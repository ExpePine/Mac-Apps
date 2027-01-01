// The Mac app's page and the extension's sync, joined by a stand-in for the Swift side (JobTrail/App and JobTrail/Extension).
import { chromium } from 'playwright-core'; import https from 'node:https'; import fs from 'node:fs'; import assert from 'node:assert';
import { execFileSync } from 'node:child_process';
const R = new URL('..', import.meta.url).pathname, X = '/tmp/jt-ext2', U = '/tmp/jt-user2';
for (const d of [X, U]) fs.rmSync(d, { recursive: true, force: true }); fs.cpSync(R + 'Web', X, { recursive: true });
const m = JSON.parse(fs.readFileSync(X + '/manifest.json')); m.background = { service_worker: 'sw.js' }; m.host_permissions.push('*://native.test/*'); fs.writeFileSync(X + '/manifest.json', JSON.stringify(m));
fs.writeFileSync(X + '/sw.js', "chrome.runtime.sendNativeMessage = async (id, m) => (await fetch('https://native.test/', { method: 'POST', body: JSON.stringify(m) })).json(); importScripts('core.js','people.js','actions.js','background.js')");
const disk = { state: {}, ops: [] }, mac = { safari: true, login: false, clip: false, downloads: false, search: null, autofind: true }, log = [];
const prune = () => { disk.ops = disk.ops.filter((o) => o.id > Number(disk.state.lastOp || 0)); };
execFileSync('openssl', ['req', '-x509', '-newkey', 'rsa:2048', '-nodes', '-days', '1', '-subj', '/CN=test', '-keyout', U + '-k.pem', '-out', U + '-c.pem'], { stdio: 'ignore' });
const tls = { key: fs.readFileSync(U + '-k.pem'), cert: fs.readFileSync(U + '-c.pem') };
const srv = https.createServer({ ...tls }, async (q, s) => {
  if (q.headers.host !== 'native.test') { s.setHeader('content-type', 'text/html'); return s.end('page'); }
  let b = ''; for await (const c of q) b += c; const msg = JSON.parse(b); log.push(msg.type);
  if (msg.type === 'push') Object.assign(disk.state, msg.state);
  s.end(JSON.stringify(msg.type === 'pull' ? { ok: true, ops: JSON.stringify(disk.ops), ...(msg.all && { state: disk.state }) } : { ok: true }));
}).listen(0); await new Promise((r) => srv.once('listening', r)); const port = srv.address().port;
const host = (msg) => {
  if (msg.type === 'load') return { state: disk.state, ops: JSON.stringify(disk.ops) };
  if (msg.type === 'op') { disk.ops.push(JSON.parse(msg.op)); prune(); return true; }
  if (msg.type === 'status') return mac;
  if (msg.type === 'key') { mac.search = msg.key ? msg.name : null; return true; }
  if (msg.type === 'search') { log.push(msg); return [{ title: 'Nina V - Head of Product - Acme | LinkedIn', url: 'https://in.linkedin.com/in/nina-v', snippet: '' }, { title: 'Lena Q - Recruiter - Acme', url: 'https://www.linkedin.com/in/lena-q', snippet: '' }, { title: 'Nobody - CEO - Elsewhere', url: 'https://www.linkedin.com/in/nobody', snippet: '' }]; }
  if (msg.type === 'option') { mac[msg.name] = msg.on; return true; }
  log.push(msg); return true;
};
let n = 0; const ok = (c, t) => { assert(c, t); console.log('ok', ++n, t); }; const until = async (f, t) => { for (let i = 0; i < 60; i++) { if (await f()) return ok(true, t); await new Promise((r) => setTimeout(r, 200)); } console.log(JSON.stringify(disk).slice(0, 2000), log.slice(-5)); ok(false, t); };
const J = (key, o) => ({ key, site: 'Naukri', url: 'https://www.naukri.com/', title: key, company: 'Acme', location: '', firstSeen: Date.now(), lastSeen: Date.now(), seconds: 90, visits: 1, status: 'seen', manual: false, linkedin: null, ...o });
disk.state = { jobs: JSON.stringify({ old: J('old', { title: 'Kept from before' }) }), lastOp: '5' };
const start = async (seed) => { const c = await chromium.launchPersistentContext(U, { headless: false, executablePath: process.env.CHROME, viewport: { width: 1200, height: 800 }, args: ['--headless=new', '--ignore-certificate-errors', `--disable-extensions-except=${X}`, `--load-extension=${X}`, `--host-resolver-rules=MAP * 127.0.0.1:${port}`, '--no-proxy-server', '--allow-file-access-from-files'] }); return [c, c.serviceWorkers()[0] || await c.waitForEvent('serviceworker')]; };
const [ctx, sw] = await start();
try {
  const get = () => sw.evaluate(() => chrome.storage.local.get());
  await until(async () => (await get()).jobs?.old, 'a new install takes its data back from the app'); ok((await get()).linked, 'linked');
  await sw.evaluate((j) => change((s) => { s.jobs.fresh = j; }), J('fresh', { title: 'Fresh job' })); await until(() => disk.state.jobs.includes('Fresh job'), 'a job read in Safari reaches the app');
  const a = await ctx.newPage(), errs = []; a.on('pageerror', (e) => errs.push(e.message)); a.on('dialog', (d) => d.accept());
  await a.exposeFunction('hostCall', host); await a.addInitScript(() => { globalThis.webkit = { messageHandlers: { host: { postMessage: (x) => globalThis.hostCall(x) } } }; });
  await a.goto('file://' + X + '/dashboard.html#jobs'); await a.waitForSelector('text=Fresh job'); ok(await a.locator('.item.job').count() === 2, 'the app shows the same jobs');
  await a.selectOption('[aria-label="Status of Fresh job"]', 'applied'); await until(() => disk.ops.length === 1, 'a change in the app is kept for Safari'); await a.reload(); await a.waitForSelector('text=Fresh job'); ok(await a.locator('select.pill.applied').count() === 1, 'and shown before Safari has it');
  await sw.evaluate(() => sync(true)); await until(async () => (await get()).jobs.fresh.status === 'applied', 'Safari picks it up'); await until(() => Number(disk.state.lastOp) === disk.ops.at(-1).id, 'and says so'); await a.evaluate(() => jobTrailChanged()); await a.waitForTimeout(400); ok(await a.locator('select.pill.applied').count() === 1, 'still applied once');
  ok(await a.evaluate(() => jobTrailCopied('https://www.linkedin.com/posts/jane-doe_hello-there-activity-7-a?utm_source=share')), 'copied post link saved'); ok(!(await a.evaluate(() => jobTrailCopied('https://www.linkedin.com/posts/jane-doe_hello-there-activity-7-a'))), 'not saved twice'); ok(!(await a.evaluate(() => jobTrailCopied('https://www.linkedin.com/in/jane-doe'))), 'other links ignored'); ok(disk.ops.length === 1, 'finished changes are cleared');
  await a.evaluate(() => { location.hash = 'posts'; }); await a.waitForSelector('text=Jane Doe: Hello there'); 
  const zip = fs.readFileSync(R + 'test/export.zip').toString('base64'); await a.evaluate(([b]) => jobTrailFile([{ name: 'Basic_LinkedInDataExport.zip', data: b }]), [zip]); await a.waitForSelector('text=Ravi P'); ok(true, 'LinkedIn’s .zip imported by itself');
  await sw.evaluate(() => sync(true)); await until(async () => { const s = await get(); return s.posts?.length === 1 && Object.keys(s.invites).length === 1; }, 'both reach Safari'); ok(JSON.stringify(Object.keys((await get()).invites)) === JSON.stringify(Object.keys(JSON.parse(disk.state.invites))), 'same data on both sides');
  await a.evaluate(() => { location.hash = 'settings'; }); await a.waitForSelector('text=This Mac'); await a.screenshot({ path: '/tmp/s-app-settings.png' }); await a.click('[aria-label="Save copied posts"]'); await until(() => mac.clip, 'option switched on');
  ok(!log.some((x) => x.type === 'search'), 'no searches without a key'); await a.screenshot({ path: '/tmp/s-app-settings.png' }); await a.fill('[aria-label="Search key"]', 'k'); await a.click('text=Save key'); await until(() => log.filter((x) => x.type === 'search').length === 1, 'with a key, it searches for the job applied to, by itself');
  await a.evaluate(() => { location.hash = 'people'; }); await a.waitForSelector('text=Nina V'); ok(await a.locator('.found').count() === 2, 'the list shows senior managers and HR at that company'); await a.screenshot({ path: '/tmp/s-app-connect.png' });
  await a.evaluate(() => { location.hash = 'jobs'; }); await a.click('.item .t button >> text=Kept from before'); await a.click('text=Find people'); await a.waitForSelector('#drawer .found'); ok(log.filter((x) => x.type === 'search').length === 1, 'same company: the earlier search is used again');
  mac.clip = false; mac.safari = false; await a.evaluate(() => { location.hash = 'home'; }); await a.reload(); await a.waitForSelector('text=isn’t running in Safari'); await a.screenshot({ path: '/tmp/s-app-off.png' });
  disk.state = {}; disk.ops = []; await a.reload(); await a.waitForSelector('text=Allow Job Trail'); await a.screenshot({ path: '/tmp/s-app-first.png' }); mac.safari = true; await a.reload(); await a.click('.steps >> text=Turn on'); await until(() => mac.clip && mac.downloads, 'one click turns on automatic saving'); await a.waitForTimeout(300); await a.screenshot({ path: '/tmp/s-app-first2.png' });
  await a.evaluate(() => { location.hash = 'settings'; }); await a.click('text=Save backup'); await until(() => log.some((x) => x.type === 'save' && JSON.parse(x.content).app === 'job-trail'), 'backup goes through the save panel');
  ok(!errs.length, 'no page errors ' + errs.join('; '));
} finally { await ctx.close(); srv.close(); }
