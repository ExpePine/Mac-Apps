'use strict';
const app = $('#app');
/** The Mac app when it's installed, otherwise the same pages in a tab. */
const home = async (at) => { if (at || !(await tell({ type: 'openApp' }).catch(() => false))) await Host.open('dashboard.html' + at); window.close(); };
const plural = (n, w) => `${n} ${w}${n === 1 ? '' : 's'}`;
const fail = (e) => { $('#err')?.remove(); app.prepend(h('p', { id: 'err', role: 'alert' }, e.message || String(e))); };

function jobView(j, jd) {
  const set = (status) => tell({ type: 'status', key: j.key, status }).then(draw, fail);
  return h('section', {},
    h('div', {}, h('h2', {}, j.title || 'This job'), h('p', { className: 'dim' }, j.company || 'Company not found on the page')),
    h('p', {}, `${Core.duration(j.seconds)} over ${j.visits} ${j.visits === 1 ? 'visit' : 'visits'}`),
    h('div', { className: 'seg' }, Object.entries({ seen: 'Not applied', company_site: 'Company site', applied: 'Applied' }).map(([k, label]) => h('button', { 'aria-pressed': String(j.status === k), onclick: () => set(k) }, label))),
    jd && h('p', { className: 'dim small' }, 'Job description saved. To keep a part of it, select the text, right-click and choose Save to JD chips.'),
    j.linkedin ? h('p', { className: 'ok' }, "✓ You visited this company's LinkedIn page")
      : j.company && h('button', { onclick: () => { Host.open(companySearch(j.company)); window.close(); } }, 'Find company on LinkedIn'));
}
function postView(tab, posts, app) {
  const here = Core.postUrl(tab.url), old = here && posts.find((p) => p.url === here);
  if (here) {
    const note = h('textarea', { rows: 2, value: old?.note || '', placeholder: 'Add a note', 'aria-label': 'Note' });
    const btn = h('button', { className: 'primary', onclick: () => tell({ type: 'savePost', post: { url: here, note: note.value, title: Core.linkedInTitle(tab.title) } }).then(() => { btn.textContent = 'Saved'; btn.disabled = true; }, fail) }, old ? 'Update note' : 'Save post');
    return h('section', {}, h('h2', {}, old ? 'You saved this post' : 'Save this post'), note, btn);
  }
  return h('section', {}, h('h2', {}, 'Save a post'), h('p', {}, 'On the post, choose ⋯, then Copy link to post.'),
    h('p', { className: 'dim small' }, app ? 'The Job Trail app saves it as soon as you copy it, if you’ve turned that on in Settings.' : 'With the Job Trail app installed, it’s saved as soon as you copy it.'));
}
function personView(tab, s) {
  const slug = Core.profileSlug(tab.url), old = Object.hasOwn(s.people || {}, slug) ? s.people[slug] : null, inv = Core.findInvite(s, { slug });
  const name = h('input', { value: old?.name || inv?.name || Core.linkedInTitle(tab.title).split(/ [-–|] /)[0], 'aria-label': 'Name', onchange: () => { if (picked.size) link(); } });
  const live = inv && ['pending', 'accepted', 'unknown'].includes(inv.status);
  const note = h('textarea', { rows: 4, placeholder: 'Your message (optional)', 'aria-label': 'Your message' }), count = h('span', { className: 'dim small num' }, '0 characters');
  note.addEventListener('input', () => { count.textContent = plural(note.value.length, 'character'); btn.textContent = note.value.trim() ? 'Copy message and save' : 'Save as invited'; });
  const invite = async () => {
    if (!name.value.trim()) throw new Error('Add this person’s name first.');
    if (note.value.trim()) await navigator.clipboard.writeText(note.value.trim());
    await tell({ type: 'invite', person: { slug, name: name.value, note: note.value } });
    draw();
  };
  const btn = h('button', { className: 'primary', onclick: () => invite().catch(fail) }, 'Save as invited');
  const status = (v) => tell({ type: 'inviteStatus', key: inv.key, status: v }).then(draw, fail);

  const picked = new Set(old?.jobKeys);
  const jobs = Object.values(s.jobs || {}).sort((a, b) => picked.has(b.key) - picked.has(a.key) || b.lastSeen - a.lastSeen).slice(0, 30);
  const link = () => tell({ type: 'person', person: { url: tab.url, name: name.value, jobKeys: [...picked] } }).catch(fail);
  return [h('section', {}, name,
    live ? [h('p', {}, `Invited ${new Date(inv.sentAt).toLocaleDateString()}`), h('div', { className: 'seg' }, ['pending', 'accepted', 'withdrawn'].map((k) => h('button', { 'aria-pressed': String(inv.status === k), onclick: () => status(k) }, Core.INVITE_STATUSES[k]))), inv.note && h('p', { className: 'said' }, inv.note)]
      : [note, h('div', { className: 'line' }, count, btn), h('p', { className: 'dim small' }, 'Then send the invitation on LinkedIn yourself, and paste your message there.')]),
  jobs.length > 0 && h('section', {}, h('h2', {}, 'Linked jobs'), h('div', { className: 'picks' }, jobs.map((j) => h('label', {}, h('input', { type: 'checkbox', checked: picked.has(j.key), onchange: (e) => { picked[e.target.checked ? 'add' : 'delete'](j.key); link(); } }), h('span', {}, j.title || 'Untitled job', h('small', { className: 'dim' }, j.company || j.site))))))];
}
/** One screenshot of the part of the page you can see, only when you press the button. The page itself is never read or changed. */
function captureView(tab) {
  const note = h('input', { placeholder: 'Note (optional)', 'aria-label': 'Note for this capture', maxLength: 500 });
  const kind = h('select', { 'aria-label': 'What this page is' }, [['', 'Detect from page'], ...Object.entries(Shots.KINDS)].map(([v, t]) => h('option', { value: v }, t)));
  const go = async () => {
    btn.disabled = true;
    try {
      const image = await Host.api.tabs.captureVisibleTab(tab.windowId, { format: 'jpeg', quality: 92 });
      const r = await Host.api.runtime.sendNativeMessage('com.raj.JobTrail', { type: 'capture', url: tab.url, title: tab.title || '', kind: kind.value, note: note.value.trim(), image }).catch(() => null);
      if (!r?.ok) throw new Error(r?.error || 'The Job Trail app didn’t answer. Open it once, then try again.');
      btn.textContent = 'Captured'; note.value = '';
      setTimeout(() => { btn.textContent = 'Capture'; btn.disabled = false; }, 1500);
    } catch (e) { btn.disabled = false; throw e; }
  };
  const btn = h('button', { className: 'primary', onclick: () => go().catch(fail) }, 'Capture');
  return h('section', {}, h('div', { className: 'line' }, h('h2', {}, 'Capture this page'), btn), h('div', { className: 'capture' }, kind, note), h('p', { className: 'dim small' }, 'Takes a screenshot of the part you can see. Job Trail lists the people, messages and posts in it.'));
}
function addSiteView(tab) {
  const host = new URL(tab.url).hostname.replace(/^www\./, '');
  const add = async () => {
    const site = { host, name: host, pattern: Core.patternFrom(tab.url), tabId: tab.id };
    // Save first: Safari may close this popup when it asks for permission.
    tell({ type: 'pendingSite', site });
    const granted = await Host.api.permissions.request({ origins: [`*://*.${host}/*`] });
    if (!granted) return fail(new Error(`Job Trail needs access to ${host} to track jobs there.`));
    await tell({ type: 'pendingSite', site });
    if (!(await tell({ type: 'finishSite' }))) throw new Error('Access wasn’t granted. Check Safari Settings > Extensions > Job Trail.');
    btn.replaceWith(h('p', { className: 'ok' }, `✓ Tracking jobs on ${host}`));
  };
  const btn = h('button', { className: 'primary', onclick: () => add().catch(fail) }, `Track jobs on ${host}`);
  return h('section', {}, h('h2', {}, 'Is this a job page?'), h('p', { className: 'dim' }, 'Add this site while a single job is open, so Job Trail learns what its job pages look like.'), btn);
}
function feedView(f) {
  return h('section', {}, h('div', { className: 'line' }, h('span', {}, 'LinkedIn feed today'), h('b', {}, f.on ? `${Math.floor(f.used / 60)} of ${Math.round(f.allowed / 60)} min` : Core.duration(f.used))),
    f.on && h('div', { className: 'meter' }, h('i', { style: `width:${Math.min(100, (f.used / f.allowed) * 100)}%` })));
}
async function draw() {
  const [tab] = await Host.api.tabs.query({ active: true, currentWindow: true });
  const s = await Host.api.storage.local.get(['jobs', 'posts', 'feed', 'settings', 'sites', 'people', 'invites', 'linked', 'jds']);
  const u = tab?.url || '';
  const linkedin = /^https?:\/\/([^/]+\.)?linkedin\.com\//.test(u);
  const site = Core.siteFor(s.sites, u);
  let main = null;
  if (Core.profileSlug(u)) main = personView(tab, s);
  else if (linkedin) main = postView(tab, s.posts || [], s.linked);
  else if (/^https?:\/\/([^/]+\.)?naukri\.com\//.test(u) || site) {
    const j = s.jobs?.[Core.jobKey(u, site || { host: 'naukri.com' })];
    main = j ? jobView(j, s.jds?.[j.key]) : h('section', {}, h('p', {}, 'Open a job to start tracking it.'), site && h('p', { className: 'dim small' }, 'If this is a job, fix this site’s address pattern in Settings.'));
  } else if (/^https?:/.test(u)) main = addSiteView(tab);
  app.replaceChildren(...[linkedin && captureView(tab), main, feedView(Core.feedStatus(s, Date.now())),
    h('div', { className: 'foot' }, h('button', { onclick: () => home('') }, 'Open Job Trail'), h('button', { className: 'link', onclick: () => home('#settings') }, 'Settings'))].flat().filter(Boolean));
}
draw().catch(fail);
