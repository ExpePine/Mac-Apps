'use strict';
const app = $('#app'), PAGES = { home: 'Overview', jobs: 'Jobs and people', chips: 'JD chips', posts: 'Saved posts', focus: 'Feed time', settings: 'Settings' };
const EXPORT = 'https://www.linkedin.com/mypreferences/d/download-my-data';
let S = {}, C = null, mac = null, page = PAGES[location.hash.slice(1)] ? location.hash.slice(1) : location.hash === '#people' ? 'jobs' : 'home', open = null, limit = 200;
const F = { jobs: { q: '', status: '' }, chips: { q: '' } };
let wide = false; // a wide details panel for reading a JD
if (Host.app) document.body.classList.add('in-app');

// ---- Small helpers ----
const day = (t) => (t ? new Date(t).toLocaleDateString(undefined, { day: 'numeric', month: 'short', ...(new Date(t).getFullYear() !== new Date().getFullYear() && { year: 'numeric' }) }) : 'No date');
const when = (t) => { const d = Core.dayKey(t), now = Date.now(); return d === Core.dayKey(now) ? new Date(t).toLocaleTimeString(undefined, { hour: 'numeric', minute: '2-digit' }) : d === Core.dayKey(now - Core.DAY) ? 'Yesterday' : day(t); };
const plural = (n, one, many = one + 's') => `${n.toLocaleString()} ${n === 1 ? one : many}`;
const initials = (s) => (Core.clean(s).split(' ').map((w) => [...w][0]).filter((c) => /[\p{L}\p{N}]/u.test(c || '')).slice(0, 2).join('') || '?').toUpperCase();
const mono = (s, round) => h('span', { className: 'mono' + (round ? ' round' : ''), 'aria-hidden': 'true' }, initials(s));
const link = (u, t) => h('a', { href: u, target: '_blank', rel: 'noreferrer', onclick: (e) => { e.stopPropagation(); if (Host.app) { e.preventDefault(); Host.open(u); } } }, t);
function toast(text, undo) {
  const t = $('#toast'); t.replaceChildren(h('span', {}, text), ...(undo ? [h('button', { onclick: () => { t.hidden = true; undo(); } }, 'Undo')] : []));
  t.hidden = false; clearTimeout(toast.t); toast.t = setTimeout(() => { t.hidden = true; }, undo ? 8000 : 5000);
}
const act = (m, done) => tell(m).then(async (r) => { await load(); done?.(r); return r; }).catch((e) => toast(e.message));
function ask(title, body, yes) {
  return new Promise((ok) => {
    const d = $('#dialog');
    d.replaceChildren(h('form', { method: 'dialog' }, h('h2', {}, title), body.map((b) => h('p', {}, b)), h('div', { className: 'row' }, h('button', { value: 'no' }, 'Cancel'), h('button', { value: 'yes', className: 'primary' }, yes))));
    d.returnValue = ''; d.onclose = () => ok(d.returnValue === 'yes'); d.showModal();
  });
}
const seg = (label, opts, value, pick) => h('div', { className: 'seg', role: 'group', 'aria-label': label }, opts.map(([v, t]) => h('button', { type: 'button', 'aria-pressed': String(v === value), 'data-f': `${label}-${v}`, onclick: () => pick(v) }, t)));
const pill = (label, map, value, set) => h('select', { className: `pill ${value}`, 'aria-label': label, onclick: (e) => e.stopPropagation(), onchange: (e) => set(e.target.value) }, Object.entries(map).filter(([v]) => v !== 'unknown' || value === v).map(([v, t]) => h('option', { value: v, selected: v === value }, t)));
const person = (k) => C.people.find((p) => p.key === k);
const pstatus = (p) => p.invites[0]?.status || '';
const PSTATUS = { pending: 'Pending', accepted: 'Accepted', withdrawn: 'Withdrawn', unknown: 'Unknown', '': 'Not invited' };
const setJob = (j) => (status) => act({ type: 'status', key: j.key, status });
const setInvite = (p) => (status) => act({ type: 'inviteStatus', key: p.invites[0].key, status });
const show = (type, key) => { wide = false; open = open?.key === key && open.type === type ? null : { type, key }; draw(); };
const go = (p) => { page = p; open = null; wide = false; limit = 200; history.replaceState(null, '', '#' + p); draw(); scrollTo(0, 0); };
const emptyState = (title, body, ...more) => h('div', { className: 'empty' }, h('h2', {}, title), h('p', { className: 'dim' }, body), more);

// ---- Rows ----
const nameButton = (key, label, type) => h('button', { 'data-f': key, onclick: (e) => { e.stopPropagation(); show(type, key); } }, label);
const row = (key, type, ...kids) => h('div', { className: `item ${type}` + (open?.key === key ? ' on' : ''), onclick: () => show(type, key) }, kids);
function jobRow(j) {
  return row(j.key, 'job', h('div', { className: 't' }, nameButton(j.key, j.title || 'Untitled job', 'job'), h('small', { className: 'cut' }, [j.location, j.site, `read ${Core.duration(j.seconds)}`, when(j.lastSeen)].filter(Boolean).join(' · '))), pill(`Status of ${j.title}`, Core.STATUSES, j.status, setJob(j)));
}
function personRow(p, title) {
  const i = p.invites[0];
  return row(p.key, 'person', h('div', { className: 't' }, nameButton(p.key, p.name, 'person'), h('small', { className: 'cut', title: i?.note || null }, [title || p.company, i && `invited ${day(i.sentAt)}`, i && (i.note ? `“${Core.clean(i.note)}”` : 'no message')].filter(Boolean).join(' · '))),
    i ? pill(`Status of ${p.name}`, Core.INVITE_STATUSES, i.status, setInvite(p)) : h('span', { className: 'pill' }, 'Not invited'));
}
const hide = (p) => h('button', { className: 'link quiet small', 'aria-label': `Hide ${p.name}`, onclick: (e) => { e.stopPropagation(); act({ type: 'skip', slug: p.slug, on: true }, () => toast(`${p.name} hidden.`, () => act({ type: 'skip', slug: p.slug, on: false }))); } }, 'Hide');
const foundRow = (p) => h('div', { className: 'item person found' }, h('div', { className: 't' }, h('b', { className: 'cut' }, link(Core.profileUrl(p.slug), p.name)), h('small', { className: 'cut', title: p.title }, p.title)), h('span', { className: 'row' }, hide(p), h('span', { className: 'pill connect' }, 'To connect')));
/** One company: its jobs on the left, its people on the right. */
function companyBlock(g) {
  const more = g.people.length - 6, all = grown.has(g.key), j = g.jobs[0];
  return h('section', { className: 'company' }, h('header', {}, mono(g.name || j.site), h('h2', {}, g.name || 'Company not named'), g.jobs.some((x) => x.linkedin) && h('span', { className: 'ok small' }, 'LinkedIn page visited')),
    h('div', { className: 'pair' }, h('div', {}, g.jobs.map(jobRow)),
      h('div', {}, g.people.slice(0, all ? undefined : 6).map((p) => (p.person ? personRow(p.person, p.title) : foundRow(p))), more > 0 && !all && h('button', { className: 'link more', onclick: () => { grown.add(g.key); body(); } }, `${more} more`),
        !g.people.length && nobody(j))));
}
const grown = new Set(); // companies whose whole list of people is showing
function nobody(j) {
  if (!Find.queries(j).length) return h('p', { className: 'dim none' }, 'Add the company’s name to find people there.');
  if (!canSearch()) return h('div', { className: 'none' }, h('p', { className: 'dim' }, 'Nobody yet.'), webLinks(j));
  if (S.finds?.[j.key]) return h('p', { className: 'dim none' }, 'Nobody left to contact.');
  return h('div', { className: 'none' }, h('button', { disabled: searching.has(j.key), onclick: () => findPeople(j).catch((e) => toast(e.message)) }, searching.has(j.key) ? 'Searching…' : 'Find people'));
}
let body = () => {}; // redraws only the list, so typing in the search box is never interrupted
function withList(make) { const box = h('div'); body = () => box.replaceChildren(make()); body(); return box; }

// ---- Pages ----
const Views = {
  home() {
    const now = Date.now(), jobs = Object.values(S.jobs || {}), inv = Object.values(S.invites || {});
    const week = (list, at) => [list.filter((x) => at(x) > now - 7 * Core.DAY).length, list.filter((x) => at(x) > now - 14 * Core.DAY && at(x) <= now - 7 * Core.DAY).length];
    const stat = (label, [n, before]) => h('div', {}, h('b', {}, n.toLocaleString()), label, h('small', {}, `${before.toLocaleString()} the week before`));
    const ready = jobs.length + inv.length + (S.posts?.length || 0) > 0;
    const recent = jobs.filter((j) => j.lastSeen > now - 21 * Core.DAY);
    const apply = recent.filter((j) => j.status !== 'applied' && (j.seconds >= 60 || j.visits > 1)).sort((a, b) => b.seconds - a.seconds).slice(0, 5);
    const contact = recent.filter((j) => j.status === 'applied' && !C.jobs.get(j.key).length).sort((a, b) => b.lastSeen - a.lastSeen).slice(0, 5);
    const brief = (j, side) => h('div', { className: 'item brief' + (open?.key === j.key ? ' on' : ''), onclick: () => show('job', j.key) }, mono(j.company || j.site), h('div', { className: 't' }, h('button', { 'data-f': j.key, onclick: (e) => { e.stopPropagation(); show('job', j.key); } }, j.title || 'Untitled job'), h('small', { className: 'cut' }, j.company || j.site)), side);
    return [h('div', { className: 'head' }, h('h1', {}, ready ? 'This week' : 'Welcome to Job Trail')), setup(ready),
      ready && h('div', { className: 'stats' }, stat('jobs read', week(jobs, (j) => j.firstSeen)), stat('applied', week(jobs.filter((j) => j.status === 'applied'), (j) => j.appliedAt || 0)), stat('invitations sent', week(inv.filter((i) => i.status !== 'withdrawn'), (i) => i.sentAt || 0)), stat('accepted', week(inv.filter((i) => i.status === 'accepted'), (i) => i.acceptedAt || 0))),
      ready && h('div', { className: 'split' },
        h('section', {}, h('h2', {}, 'Read closely, not applied yet'), apply.length ? h('div', { className: 'list' }, apply.map((j) => brief(j, h('span', { className: 'dim num' }, Core.duration(j.seconds))))) : h('p', { className: 'dim' }, 'Jobs you spend a minute or more on will wait here until you apply.')),
        h('section', {}, h('h2', {}, 'Applied, nobody contacted'), contact.length ? h('div', { className: 'list' }, contact.map((j) => brief(j, j.company ? link(companySearch(j.company), 'Find people') : ''))) : h('p', { className: 'dim' }, 'Jobs you apply to without inviting anyone at the company will show here.')))];
  },
  jobs() {
    const { groups, others } = Find.companies(S, C), f = F.jobs, jobs = Object.values(S.jobs || {}), sent = Object.values(S.invites || {}).filter((i) => i.status !== 'withdrawn'), yes = sent.filter((i) => i.status === 'accepted').length, known = sent.filter((i) => i.status !== 'unknown').length;
    const head = h('div', { className: 'head' }, h('h1', {}, 'Jobs and people'), groups.length + others.length > 0 && h('button', { onclick: () => save('job-trail.csv', everything(pick()), 'text/csv') }, 'Export'), h('button', { onclick: pickFile }, 'Import from LinkedIn'));
    if (!groups.length && !others.length) return [head, emptyState('Nothing here yet', 'Open a job on Naukri in Safari and it appears here with its description, the time you spend on it, and the people to contact at that company. Import LinkedIn’s data file to add everyone you’ve invited.', link(EXPORT, 'Ask LinkedIn for your data'))];
    // Each filter is about jobs or about people. A company shows when anything in it matches.
    const isJob = { open: (j) => j.status !== 'applied', applied: (j) => j.status === 'applied' }, label = { '': 'All', open: 'Not applied', applied: 'Applied', connect: 'To connect', pending: 'Pending', accepted: 'Accepted' };
    const count = (v) => (!v ? null : isJob[v] ? jobs.filter(isJob[v]).length : v === 'connect' ? Find.toConnect(S).length : C.people.filter((p) => pstatus(p) === v).length);
    const has = (q, ...t) => t.join(' ').toLowerCase().includes(q), notes = (p) => p.invites.map((i) => i.note).join(' ');
    const pick = () => {
      const q = f.q.trim().toLowerCase(), v = f.status;
      return {
        groups: groups.filter((g) => (!v || (isJob[v] ? g.jobs.some(isJob[v]) : g.people.some((p) => p.status === v))) && (!q || has(q, g.name) || g.jobs.some((j) => has(q, j.title, j.location, j.site, j.note, S.jds?.[j.key]?.text)) || g.people.some((p) => has(q, p.name, p.title, p.person ? notes(p.person) : '')))),
        others: isJob[v] || v === 'connect' ? [] : others.filter((p) => (!v || pstatus(p) === v) && (!q || has(q, p.name, p.company, notes(p)))),
      };
    };
    const list = () => {
      const r = pick(), half = Math.ceil(limit / 4), left = Math.max(0, r.groups.length - half) + Math.max(0, r.others.length - limit);
      if (!r.groups.length && !r.others.length) return emptyState('Nothing matches', 'Try a different search or filter.');
      return h('div', {}, r.groups.length > 0 && h('div', { className: 'pair cols' }, h('span', {}, 'Jobs'), h('span', {}, 'People on LinkedIn')), r.groups.slice(0, half).map(companyBlock),
        r.others.length > 0 && h('section', { className: 'company' }, h('header', {}, h('h2', {}, groups.length ? 'Invited, not matched to a job' : 'People you’ve invited')), h('div', { className: 'pair even' }, r.others.slice(0, limit).map((p) => personRow(p)))),
        left > 0 && h('p', { style: 'padding-top:14px' }, h('button', { onclick: () => { limit += 300; body(); } }, `Show more (${left.toLocaleString()} left)`)));
    };
    const stale = S.lastImport && Date.now() - S.lastImport.at > 7 * Core.DAY && h('div', { className: 'note' }, h('div', {}, h('b', {}, `Invitations are up to date as of ${day(S.lastImport.at)}`), h('p', {}, 'For newer ones and who accepted, ask LinkedIn for a fresh file.')), link(EXPORT, 'Ask LinkedIn'));
    const gap = S.lastImport && !S.lastImport.connections && h('div', { className: 'note warn' }, h('div', {}, 'LinkedIn’s file had no Connections.csv, so Job Trail can’t tell who accepted. Import the full archive when LinkedIn sends it.'));
    const need = Host.app && !canSearch() && jobs.length > 0 && h('div', { className: 'note' }, h('div', {}, h('b', {}, 'Let Job Trail find people by itself'), h('p', {}, 'For each job you apply to, it looks up senior managers and HR in Google results. It needs a key from a search service.')), h('button', { className: 'primary', onclick: () => go('settings') }, 'Add a key'));
    return [head, gap || need || stale, h('div', { className: 'stats' }, [[jobs.length, 'jobs read'], [count('applied'), 'applied'], [sent.length, 'people invited'], [known ? yes : '–', known ? `accepted (${Math.round((yes / known) * 100)}%)` : 'accepted']].map(([v, l]) => h('div', {}, h('b', {}, v.toLocaleString()), l))),
      h('div', { className: 'tools' }, h('input', { type: 'search', placeholder: 'Search jobs, people, messages', value: f.q, 'aria-label': 'Search', 'data-f': 'search', oninput: (e) => { f.q = e.target.value; limit = 200; body(); } }),
        seg('Show', Object.keys(label).map((v) => [v, v ? `${label[v]} ${count(v).toLocaleString()}` : label[v]]), f.status, (v) => { f.status = v; limit = 200; draw(); })),
      withList(list)];
  },
  chips() {
    const chips = S.chips || [], box = h('textarea', { rows: 2, placeholder: 'Type or paste a part of a JD', 'aria-label': 'New chip', 'data-f': 'chip' });
    const head = h('div', { className: 'head' }, h('h1', {}, 'JD chips'), chips.length > 0 && h('button', { onclick: () => copy(shownChips().map((c) => c.text).join('\n\n'), 'All copied.') }, 'Copy all'));
    const form = h('form', { className: 'tools', onsubmit: (e) => { e.preventDefault(); if (!box.value.trim()) return; act({ type: 'chip', chip: { text: box.value } }); box.value = ''; } }, h('div', { style: 'flex:1;min-width:200px' }, box), h('button', { className: 'primary' }, 'Save chip'));
    const shownChips = () => { const q = F.chips.q.toLowerCase(); return q ? chips.filter((c) => `${c.text} ${c.title} ${c.company}`.toLowerCase().includes(q)) : chips; };
    if (!chips.length) return [head, form, emptyState('No chips yet', 'Open a job and select the part of its description you like, then choose Save chip. On Naukri itself, select the text, right-click and choose Save to JD chips.')];
    const card = (c) => h('div', { className: 'chip' }, h('p', {}, c.text), h('div', { className: 'line small dim' }, c.job && S.jobs?.[c.job] ? h('button', { className: 'link', onclick: () => show('job', c.job) }, [c.title, c.company].filter(Boolean).join(' · ') || 'Job') : h('span', {}, [c.title, c.company].filter(Boolean).join(' · ') || day(c.savedAt)),
      h('span', { className: 'row' }, h('button', { className: 'link', onclick: () => copy(c.text, 'Copied.') }, 'Copy'), h('button', { className: 'link quiet', onclick: () => act({ type: 'removeChip', id: c.id }, () => toast('Chip removed.', () => act({ type: 'putBack', chip: c, at: chips.indexOf(c) }))) }, 'Remove'))));
    return [head, form, chips.length > 5 && h('div', { className: 'tools' }, h('input', { type: 'search', placeholder: 'Search chips', 'aria-label': 'Search chips', value: F.chips.q, 'data-f': 'search', oninput: (e) => { F.chips.q = e.target.value; body(); } })),
      withList(() => { const l = shownChips(); return l.length ? h('div', { className: 'chips' }, l.map(card)) : emptyState('No chips match', 'Try a different search.'); })];
  },
  posts() {
    const posts = S.posts || [], url = h('input', { type: 'search', placeholder: 'Paste a LinkedIn post link', 'aria-label': 'LinkedIn post link', 'data-f': 'post' });
    const form = h('form', { className: 'tools', onsubmit: (e) => { e.preventDefault(); if (!Core.postUrl(url.value)) return toast('That isn’t a link to a LinkedIn post. On the post, open the ⋯ menu and choose Copy link to post.'); act({ type: 'savePost', post: { url: url.value } }); url.value = ''; } }, url, h('button', { className: 'primary' }, 'Save post'));
    const head = h('div', { className: 'head' }, h('h1', {}, 'Saved posts'));
    if (!posts.length) return [head, form, emptyState('No saved posts yet', mac?.clip ? 'On a LinkedIn post, choose ⋯, then Copy link to post. It appears here by itself.' : 'On a LinkedIn post, choose ⋯, then Copy link to post. Turn on saving copied links and it appears here by itself.', Host.app && !mac?.clip && h('button', { className: 'primary', onclick: () => option('clip', true) }, 'Save posts when I copy their link'))];
    return [head, form, h('div', { className: 'posts' }, posts.map((p, at) => h('div', { className: 'post' }, h('b', {}, p.url ? link(p.url, p.title || p.url.replace(/^https?:\/\/(www\.)?/, '').slice(0, 90)) : 'Saved text'), p.text && h('blockquote', {}, p.text),
      h('textarea', { rows: 1, placeholder: 'Add a note', 'aria-label': 'Note', value: p.note, onchange: (e) => act({ type: 'note', id: p.id, note: e.target.value }) }), h('div', { className: 'line small dim' }, `Saved ${day(p.savedAt)}`, h('button', { className: 'link', onclick: () => act({ type: 'removePost', id: p.id }, () => toast('Post removed.', () => act({ type: 'putBack', post: p, at }))) }, 'Remove')))))];
  },
  focus() {
    const f = Core.feedStatus(S, Date.now()), noon = new Date().setHours(12, 0, 0, 0), days = [];
    for (let i = 13; i >= 0; i--) { const t = noon - i * Core.DAY; days.push({ t, ...(S.feed?.[Core.dayKey(t)] || { seconds: 0, stops: 0 }) }); }
    const total = days.reduce((a, d) => a + d.seconds, 0);
    return [h('div', { className: 'head' }, h('h1', {}, 'Feed time'), h('button', { onclick: () => go('settings') }, 'Change limit')),
      h('div', { className: 'stats' }, [[Core.duration(f.used), 'on the LinkedIn feed today'], [f.on ? Core.duration(f.left) : 'Off', f.on ? 'left today' : 'daily limit'], [Core.duration(total), 'in the last 14 days'], [days.reduce((a, d) => a + (d.stops || 0), 0), 'times stopped']].map(([v, l]) => h('div', {}, h('b', {}, String(v)), l))),
      h('section', {}, h('h2', { style: 'margin-bottom:10px' }, 'Minutes a day'), h('div', { id: 'chart' }, chart(days, f)))];
  },
  settings() {
    const s = { ...Core.DEFAULTS, ...S.settings }, sites = Object.values(S.sites || {}), set = (o) => act({ type: 'settings', settings: o });
    const num = (k, label, max) => h('input', { type: 'number', min: 1, max, value: s[k], 'aria-label': label, onchange: (e) => { const v = Math.round(Number(e.target.value)); if (v >= 1 && v <= max) set({ [k]: v }); else { e.target.value = s[k]; toast(`Choose a number from 1 to ${max}.`); } } });
    const line = (label, ...c) => h('div', { className: 'line' }, h('span', {}, label), ...c), check = (label, on, fn) => h('input', { type: 'checkbox', checked: on, 'aria-label': label, 'data-f': label, onchange: (e) => fn(e.target.checked) });
    return [h('div', { className: 'head' }, h('h1', {}, 'Settings')),
      h('div', { className: 'group' }, h('h2', {}, 'LinkedIn'), line('Stop me when my feed time is up', check('Limit feed time', s.feedOn, (v) => set({ feedOn: v }))), line('Feed minutes a day', num('feedLimitMin', 'Feed minutes a day', 600)), line('Extra minutes when I ask for more', num('snoozeMin', 'Extra minutes', 60))),
      h('div', { className: 'group' }, h('h2', {}, 'Job sites'), line('Naukri', h('span', { className: 'dim' }, 'Built in')), sites.map((x) => h('div', { className: 'line' }, h('span', {}, x.name), h('input', { className: 'pat', value: x.pattern, 'aria-label': `Job page address on ${x.name}`, onchange: (e) => act({ type: 'sitePattern', host: x.host, pattern: '/' + e.target.value.trim().replace(/^\/+/, '') }) }), h('button', { onclick: async () => { if (await ask(`Stop tracking ${x.name}?`, ['Jobs you already read there stay in your list.'], 'Stop tracking')) act({ type: 'removeSite', host: x.host }); } }, 'Remove'))),
        h('p', { className: 'dim small' }, 'To add a site, open one of its jobs in Safari and click Job Trail in the toolbar.', sites.length ? ' The address pattern decides which pages count as a job; * is the part that changes.' : '')),
      Host.app && mac && h('div', { className: 'group' }, h('h2', {}, 'This Mac'), line('Save LinkedIn posts when I copy their link', check('Save copied posts', mac.clip, (v) => option('clip', v))), line('Import LinkedIn’s data file from Downloads', check('Import from Downloads', mac.downloads, (v) => option('downloads', v))), line('Open Job Trail when I log in', check('Open at login', mac.login, (v) => Host.native('login', { on: v }).catch((e) => toast(e.message)).then(load))), line(mac.safari ? 'Safari extension is on' : 'Safari extension is off', h('button', { onclick: () => Host.native('safari') }, 'Open Safari settings'))),
      Host.app && mac && searchSettings(line, check),
      h('div', { className: 'group' }, h('h2', {}, 'Your data'), line('Past invitations from LinkedIn’s data file', h('button', { onclick: pickFile }, 'Import')), line('A copy of everything', h('button', { onclick: () => save(`job-trail-backup-${Core.dayKey(Date.now())}.json`, JSON.stringify({ app: 'job-trail', version: 1, savedAt: Date.now(), ...Object.fromEntries(Actions.DATA.filter((k) => S[k]).map((k) => [k, S[k]])) }), 'application/json') }, 'Save backup'), ),
        h('p', { className: 'dim small' }, 'Everything stays on this Mac. To restore a backup, import it or drop it on this window.'))];
  },
};
function setup(ready) {
  const s = S.settings || {};
  if (Host.app && mac && !mac.safari) return h('div', { className: ready ? 'note warn' : 'steps' }, ready ? [h('div', {}, h('b', {}, 'Job Trail isn’t running in Safari'), h('p', {}, 'Safari switches it off when you quit. In Safari’s Develop menu choose Allow Unsigned Extensions, then tick Job Trail under Extensions.')), h('button', { className: 'primary', onclick: () => Host.native('safari') }, 'Open Safari settings')]
    : [step(false, 1, 'Show the Develop menu', 'In Safari: Settings > Advanced > Show features for web developers.'), step(false, 2, 'Allow Job Trail', 'Develop > Allow Unsigned Extensions. On newer versions it’s in Settings > Developer. Safari asks for this again each time you reopen it.'), step(false, 3, 'Turn it on', 'Settings > Extensions > Job Trail, then allow naukri.com and linkedin.com.', h('button', { className: 'primary', onclick: () => Host.native('safari') }, 'Open Safari settings'))]);
  if (s.setupDone) return null;
  const jobs = Object.keys(S.jobs || {}).length > 0;
  const clip = !Host.app || (mac?.clip && mac.downloads);
  if (jobs && clip && S.lastImport) return null;
  return h('div', { className: 'steps' }, step(jobs, 1, 'Read a job on Naukri', 'It’s tracked by itself, with the time you spend on it.', !jobs && h('button', { onclick: () => Host.open('https://www.naukri.com/') }, 'Open Naukri')),
    Host.app && step(clip, 2, 'Let Job Trail save things by itself', 'LinkedIn posts when you copy their link in Safari, and LinkedIn’s data file when it arrives in Downloads.', !clip && h('button', { onclick: automatic }, 'Turn on')),
    step(!!S.lastImport, Host.app ? 3 : 2, 'Bring in your invitations', S.lastImport ? 'Imported ' + day(S.lastImport.at) + '.' : ['From LinkedIn’s data file. ', link(EXPORT, 'Ask LinkedIn for it'), Host.app && mac?.downloads ? ', then download it. Job Trail does the rest.' : ', then import it here.'], !S.lastImport && h('button', { onclick: pickFile }, 'Import')),
    ready && h('div', {}, h('span'), h('span', { className: 'dim small' }, 'You can do these later from Settings.'), h('button', { className: 'link quiet', onclick: () => act({ type: 'settings', settings: { setupDone: true } }) }, 'Hide')));
}
const step = (done, n, title, text, button) => h('div', {}, h('span', { className: 'tick' + (done ? ' done' : '') }, done ? icon('check') : String(n)), h('div', {}, h('b', {}, title), h('p', { className: 'dim' }, text)), button || h('span'));
function searchSettings(line, check) {
  const service = h('select', { 'aria-label': 'Search service' }, [['serper', 'Serper'], ['serpapi', 'SerpApi']].map(([v, t]) => h('option', { value: v, selected: v === mac.search }, t))), key = h('input', { type: 'password', placeholder: 'Paste your key', 'aria-label': 'Search key', autocomplete: 'off' });
  const set = (name, value) => Host.native('key', { name, key: value }).then(() => { findFailed = false; return load(); }, (e) => toast(e.message));
  return h('div', { className: 'group' }, h('h2', {}, 'Finding people'),
    mac.search ? [line(`Searching with ${mac.search === 'serper' ? 'Serper' : 'SerpApi'}`, h('button', { onclick: () => set(mac.search, '') }, 'Remove key')), line('Find people by itself when I apply to a job', check('Find people by itself', mac.autofind, (v) => option('autofind', v)))]
      : [h('form', { className: 'line', onsubmit: (e) => { e.preventDefault(); if (key.value.trim()) set(service.value, key.value.trim()).then(() => mac.search && toast('Key saved.')); } }, service, h('div', { style: 'flex:1;display:grid' }, key), h('button', { className: 'primary' }, 'Save key')),
        h('p', { className: 'dim small' }, 'Get a key from ', link('https://serper.dev', 'serper.dev'), ' or ', link('https://serpapi.com', 'serpapi.com'), '. Both offer free searches to start; check their current limits.')],
    h('p', { className: 'dim small' }, 'Each job uses two searches. The service sees only the company’s name and the roles searched for. Your key stays in this Mac’s Keychain. LinkedIn is never opened.'));
}
const automatic = async () => { await option('clip', true); await option('downloads', true); };
const option = (name, on) => Host.native('option', { name, on }).catch((e) => toast(e.message)).then(load);
function chart(days, f) {
  const W = 1000, H = 230, L = 34, B = 24, T = 14, top = Math.max(f.limitMin * 1.2, ...days.map((d) => d.seconds / 60), 5);
  const stepM = [1, 2, 5, 10, 15, 30, 60, 120, 240].find((x) => top / x <= 5) || 480, max = Math.ceil(top / stepM) * stepM, y = (m) => T + (H - T - B) * (1 - m / max), bw = (W - L) / 14;
  const g = svg('svg', { viewBox: `0 0 ${W} ${H}`, role: 'group', 'aria-label': 'Minutes on the LinkedIn feed, last 14 days' }), tip = $('#tip');
  for (let m = 0; m <= max; m += stepM) g.append(svg('line', { class: 'grid', x1: L, x2: W, y1: y(m), y2: y(m) }), svg('text', { x: L - 8, y: y(m) + 4, 'text-anchor': 'end' }, String(m)));
  days.forEach((d, i) => {
    const m = d.seconds / 60, x = L + i * bw + bw / 2 - 12, r = Math.min(4, y(0) - y(m));
    if (m > 0) g.append(svg('path', { class: 'bar', d: `M${x} ${y(0)}V${y(m) + r}q0 ${-r} ${r} ${-r}h${24 - 2 * r}q${r} 0 ${r} ${r}V${y(0)}z` }));
    if (i % 2) g.append(svg('text', { x: x + 12, y: H - 6, 'text-anchor': 'middle' }, day(d.t)));
    const label = `${day(d.t)}: ${Core.duration(d.seconds)}${d.stops ? `, stopped ${plural(d.stops, 'time')}` : ''}`, hit = svg('rect', { class: 'hit', x: L + i * bw, y: T, width: bw, height: H - T - B, tabindex: 0, role: 'img', 'aria-label': label });
    for (const e of ['mouseenter', 'focus']) hit.addEventListener(e, () => { const b = hit.getBoundingClientRect(); tip.textContent = label; tip.hidden = false; tip.style.left = Math.min(b.left, innerWidth - tip.offsetWidth - 8) + 'px'; tip.style.top = b.top - 6 + 'px'; });
    for (const e of ['mouseleave', 'blur']) hit.addEventListener(e, () => { tip.hidden = true; });
    g.append(hit);
  });
  if (f.on) g.append(svg('line', { class: 'limit', x1: L, x2: W, y1: y(f.limitMin), y2: y(f.limitMin) }), svg('text', { x: W - 4, y: y(f.limitMin) - 5, 'text-anchor': 'end' }, `Limit: ${f.limitMin} min`));
  return g;
}

// ---- People to connect with ----
const canSearch = () => Host.app && mac?.search;
const searching = new Set();
async function findPeople(j, quiet) {
  const ask = Find.queries(j), old = Find.known(S, j, Date.now());
  if (!ask.length) return quiet ? null : toast('Add the company’s name first.');
  if (searching.has(j.key)) return null;
  searching.add(j.key); if (!quiet) draw();
  try {
    const hits = old ? null : await Host.native('search', { queries: ask });
    await tell({ type: 'found', key: j.key, people: old ? old.people : Find.people(j, hits), reused: !!old });
  } finally { searching.delete(j.key); await load(); }
}
/** Searches for the jobs you apply to, a few a day, so the list fills itself. */
let finding = false, findFailed = false;
async function findDue() {
  if (finding || findFailed || !canSearch() || !mac.autofind) return;
  finding = true;
  try { for (let j; (j = Find.due(S, Date.now())[0]) && !findFailed;) await findPeople(j, true); } catch (e) { findFailed = true; toast(`People search: ${e.message}`); } finally { finding = false; }
}
const webLinks = (j) => h('div', { className: 'row' }, Find.queries(j).map((q, i) => link(Find.webSearch(q), i ? 'Search Google for HR' : 'Search Google for senior managers')));
/** What's on screen as one table: a line for every job and every person. */
function everything({ groups, others }) {
  const date = (t) => (t ? new Date(t).toISOString() : ''), status = { connect: 'To connect', linked: 'Not invited', ...Core.INVITE_STATUSES };
  const job = (j) => ['Job', j.company, j.title, '', Core.STATUSES[j.status], Math.round(j.seconds), date(j.lastSeen), '', j.url];
  const who = (company, p) => ['Person', company, p.name, p.title, status[p.status], '', date(p.person?.invites[0]?.sentAt), p.person?.invites[0]?.note || '', p.slug ? Core.profileUrl(p.slug) : ''];
  return Core.table([['Type', 'Company', 'Name', 'Role', 'Status', 'Seconds read', 'Last read or invited', 'Your message', 'Link'], ...groups.flatMap((g) => [...g.jobs.map(job), ...g.people.map((p) => who(g.name, p))]), ...others.map((p) => who(p.company, { name: p.name, title: '', status: pstatus(p) || 'linked', slug: p.slug, person: p }))]);
}
function connectSection(j) {
  const find = S.finds?.[j.key], list = Find.toConnect({ ...S, jobs: { [j.key]: j } }), busy = searching.has(j.key);
  const run = (label) => h('button', { disabled: busy, onclick: () => findPeople(j).catch((e) => toast(e.message)) }, busy ? 'Searching…' : label);
  return h('section', {}, h('h3', {}, 'People to connect with'),
    Object.entries(Find.GROUPS).map(([g, t]) => { const l = list.filter((p) => p.group === g); return l.length > 0 && [h('small', {}, t), l.map(foundRow)]; }),
    find && !list.length && h('p', { className: 'dim' }, find.people.length ? 'You’ve invited or hidden everyone found.' : 'The search found nobody at this company.'),
    !Find.queries(j).length ? h('p', { className: 'dim' }, 'Add the company’s name to search.') : canSearch() ? !find && h('div', {}, run('Find people')) : webLinks(j));
}

// ---- Reading a job description ----
const copy = (text, done) => (Host.app ? Host.native('copy', { text }) : navigator.clipboard.writeText(text)).then(() => toast(done), (e) => toast(e.message));
function jdSection(j) {
  const jd = S.jds?.[j.key];
  if (!jd) return h('section', {}, h('h3', {}, 'Job description'), h('p', { className: 'dim' }, 'Not saved yet. Open the job page in Safari for a few seconds and it’s saved by itself.'));
  const mine = (S.chips || []).filter((c) => jd.text.includes(c.text)).map((c) => [jd.text.indexOf(c.text), c.text.length]).sort((a, b) => a[0] - b[0]), parts = [];
  let at = 0;
  for (const [from, n] of mine) if (from >= at) { parts.push(jd.text.slice(at, from), h('mark', {}, jd.text.slice(from, from + n))); at = from + n; }
  parts.push(jd.text.slice(at));
  const long = jd.text.length > 600;
  return h('section', {}, h('div', { className: 'mini' }, h('h3', {}, 'Job description'), h('span', { className: 'row' }, h('button', { className: 'link', onclick: () => copy(jd.text, 'Job description copied.') }, 'Copy'), long && h('button', { className: 'link', 'data-f': 'wide', onclick: () => { wide = !wide; draw(); } }, wide ? 'Show less' : 'Read it all'))),
    h('div', { className: 'jd' + (long && !wide ? ' short' : ''), 'data-job': j.key }, parts), h('p', { className: 'dim small' }, 'Select any part to save it as a chip.'));
}
document.addEventListener('selectionchange', () => {
  const sel = getSelection(), box = sel.rangeCount && !sel.isCollapsed && sel.anchorNode.parentElement?.closest('.jd'), bar = $('#pick');
  if (!box || !box.contains(sel.focusNode) || !String(sel).trim()) { bar.hidden = true; return; }
  const r = sel.getRangeAt(0).getBoundingClientRect(), text = String(sel);
  bar.hidden = false; bar.style.left = Math.min(Math.max(8, r.left + r.width / 2 - 45), innerWidth - 110) + 'px'; bar.style.top = Math.max(8, r.top - 42) + 'px';
  bar.onmousedown = (e) => e.preventDefault(); // keep the selection while clicking
  bar.onclick = () => { sel.removeAllRanges(); bar.hidden = true; act({ type: 'chip', chip: { text, job: box.dataset.job } }, () => toast('Saved to JD chips.')); };
});

// ---- Details panel ----
const Details = {
  job(key) {
    const j = S.jobs?.[key]; if (!j) return null;
    const people = C.jobs.get(key), undo = { jobs: { [key]: j }, ...(S.jds?.[key] && { jds: { [key]: S.jds[key] } }), ...(S.finds?.[key] && { finds: { [key]: S.finds[key] } }), people: Object.fromEntries(Object.entries(S.people || {}).filter(([, p]) => p.jobKeys.includes(key)).map(([k, p]) => [k, structuredClone(p)])) };
    return [heading(mono(j.company || j.site), j.title || 'Untitled job', [j.location, j.site].filter(Boolean).join(' · ')),
      safeLink(j.url) && h('p', {}, link(j.url, 'Open job page')),
      h('div', { className: 'facts' }, [[Core.duration(j.seconds), 'reading'], [j.visits, j.visits === 1 ? 'visit' : 'visits'], [day(j.firstSeen), 'first read']].map(([v, l]) => h('div', {}, h('b', { className: 'num' }, String(v)), h('small', {}, l)))),
      h('section', {}, h('h3', {}, j.appliedAt ? `Applied ${day(j.appliedAt)}` : 'Status'), seg('Job status', Object.entries({ seen: 'Not applied', company_site: 'Company site', applied: 'Applied' }), j.status, setJob(j))),
      h('label', { className: 'field' }, 'Company', h('input', { value: j.company, placeholder: 'Add company', onchange: (e) => act({ type: 'company', key, company: e.target.value }) })),
      h('section', {}, h('h3', {}, 'Company on LinkedIn'), j.linkedin ? h('div', { className: 'mini' }, h('span', { className: 'ok' }, `Visited ${day(j.linkedin.at)}`), h('button', { className: 'link quiet', onclick: () => act({ type: 'linkedin', key, on: false }) }, 'Undo')) : h('div', { className: 'mini' }, j.company ? link(companySearch(j.company), 'Find on LinkedIn') : h('span', { className: 'dim' }, 'Add the company first'), h('button', { className: 'link quiet', onclick: () => act({ type: 'linkedin', key, on: true }) }, 'Mark visited'))),
      jdSection(j), connectSection(j),
      h('section', {}, h('h3', {}, 'People you’ve invited'), people.length ? people.map(({ person: p, how }) => h('div', { className: 'mini' }, h('div', {}, h('button', { className: 'link', onclick: () => show('person', p.key) }, p.name), h('small', { style: 'display:block' }, People.HOW[how])), h('span', { className: `pill ${pstatus(p)}` }, PSTATUS[pstatus(p)]))) : h('p', { className: 'dim' }, 'Nobody yet. People you invite are matched by company or by your message.')),
      h('label', { className: 'field' }, 'Notes', h('textarea', { rows: 3, value: j.note || '', onchange: (e) => act({ type: 'jobNote', key, note: e.target.value }) })),
      h('div', {}, h('button', { className: 'link quiet', onclick: () => { open = null; act({ type: 'removeJob', key }, () => toast('Job removed.', () => act({ type: 'putBack', ...undo }))); } }, 'Remove job'))];
  },
  person(key) {
    const p = person(key); if (!p) return null;
    const jobs = C.of.get(key) || [], i = p.invites[0], slug = p.linkSlug || p.slug, linkTo = (keys) => act({ type: 'person', person: { url: `https://www.linkedin.com/in/${encodeURIComponent(slug)}/`, name: p.name, jobKeys: keys } });
    const others = Object.values(S.jobs || {}).filter((j) => !jobs.some((x) => x.job.key === j.key)).sort((a, b) => b.lastSeen - a.lastSeen).slice(0, 100);
    return [heading(mono(p.name, true), p.name, p.company), p.url && h('p', {}, link(p.url, 'Open LinkedIn profile')),
      i && h('section', {}, h('h3', {}, 'Invitation'), seg('Invitation status', Object.entries({ pending: 'Pending', accepted: 'Accepted', withdrawn: 'Withdrawn' }), i.status, setInvite(p))),
      p.invites.map((x) => h('section', {}, h('h3', {}, `Sent ${day(x.sentAt)}${x.acceptedAt ? ` · ${x.acceptedInFile ? 'connected' : 'acceptance seen'} ${day(x.acceptedAt)}` : ''}${x.confirmed ? '' : ' · not confirmed'}`), h('p', { className: x.note ? 'said' : 'dim' }, x.note || 'No message'))),
      h('label', { className: 'field' }, 'Works at', h('input', { value: p.company, placeholder: 'Add company to match their jobs', onchange: (e) => act({ type: 'personCompany', person: key, company: e.target.value }) })),
      h('section', {}, h('h3', {}, 'Jobs'), jobs.map(({ job: j, how }) => h('div', { className: 'mini' }, h('div', {}, h('button', { className: 'link', style: 'white-space:normal;text-align:left', onclick: () => show('job', j.key) }, j.title || 'Untitled job'), h('small', { style: 'display:block' }, `${j.company} · ${People.HOW[how]}`)), how === 'linked' && h('button', { className: 'link quiet', onclick: () => linkTo(p.linked.filter((k) => k !== j.key)) }, 'Unlink'))),
        slug && others.length ? h('select', { 'aria-label': 'Link to a job', onchange: (e) => e.target.value && linkTo([...p.linked, e.target.value]) }, h('option', { value: '' }, 'Link to a job…'), others.map((j) => h('option', { value: j.key }, [j.title || 'Untitled job', j.company].filter(Boolean).join(' · ').slice(0, 70)))) : !jobs.length && h('p', { className: 'dim' }, 'No matching jobs.')),
      i && h('div', {}, h('button', { className: 'link quiet', onclick: () => { open = null; const back = Object.fromEntries(p.invites.map((x) => [x.key, x])); act({ type: 'removeInvites', keys: Object.keys(back) }, () => toast('Invitation removed.', () => act({ type: 'putBack', invites: back }))); } }, p.invites.length > 1 ? 'Remove invitations' : 'Remove invitation'))];
  },
};
const heading = (m, title, sub) => h('header', {}, m, h('div', {}, h('h2', {}, title), h('small', {}, sub)), h('button', { className: 'icon-only', 'aria-label': 'Close', onclick: () => { open = null; draw(); } }, icon('close')));

// ---- Files ----
const save = async (name, content, type) => { if ((await Host.save(name, content, type)) !== false && Host.app) toast(`${name} saved.`); };
const pickFile = () => $('#file').click();
async function take(files) {
  try {
    const list = [];
    for (const f of files) {
      if (!/\.json$/i.test(f.name)) { list.push(f); continue; }
      let json; try { json = JSON.parse(await f.text()); } catch { throw new Error(`${f.name} couldn’t be read.`); }
      if (Array.isArray(json?.invitations) && Array.isArray(json?.connections)) list.push({ name: f.name, json });
      else {
        const data = Actions.fromBackup(json);
        if ((Object.keys(S.jobs || {}).length || Object.keys(S.invites || {}).length || S.posts?.length) && !(await ask('Replace everything with this backup?', [`It has ${plural(Object.keys(data.jobs).length, 'job')} and ${plural(Object.keys(data.invites).length, 'invitation')}. What’s in Job Trail now will be replaced.`], 'Replace'))) return;
        await act({ type: 'restore', data }); return toast('Backup restored.');
      }
    }
    if (!list.length) return;
    toast('Importing…');
    const data = await People.readHistory(list);
    // Only connections that could match an invitation are needed. The rest of your network isn't kept.
    const slugs = new Set(), names = new Set();
    for (const i of [...Object.values(S.invites || {}), ...data.invitations]) { if (i.slug) slugs.add(i.slug); names.add(Core.normName(i.name)); }
    data.connections = data.connections.filter((c) => slugs.has(c.slug) || names.has(Core.normName(c.name)));
    const r = await tell({ type: 'import', data }); await load(); page = 'jobs'; draw();
    toast(r.hadInvitations ? `${plural(r.added, 'new invitation')}, ${plural(r.accepted, 'new acceptance')}.` : `${plural(r.accepted, 'new acceptance')}. That file had no invitations in it.`);
    return true;
  } catch (e) { toast(e.message); }
}
$('#file').addEventListener('change', (e) => { const f = [...e.target.files]; e.target.value = ''; take(f); });
async function dropped(items) {
  const out = [], walk = async (e) => { if (e.isFile) out.push(await new Promise((a, b) => e.file(a, b))); else { const r = e.createReader(); for (let l; (l = await new Promise((a, b) => r.readEntries(a, b))).length;) for (const x of l) await walk(x); } };
  for (const e of [...items].map((i) => i.webkitGetAsEntry?.()).filter(Boolean)) await walk(e);
  return out.filter((f) => /(\.zip|\.json|(invitations|connections)\.csv)$/i.test(f.name));
}
let over = 0;
addEventListener('dragenter', (e) => { if ([...e.dataTransfer.types].includes('Files')) { over++; $('#drop').hidden = false; } });
addEventListener('dragleave', () => { if (over && !--over) $('#drop').hidden = true; });
addEventListener('dragover', (e) => e.preventDefault());
addEventListener('drop', async (e) => { e.preventDefault(); over = 0; $('#drop').hidden = true; const many = e.dataTransfer.files.length, f = await dropped(e.dataTransfer.items); if (f.length) take(f); else if (many) toast('Drop LinkedIn’s .zip file or a Job Trail backup.'); });
addEventListener('keydown', (e) => { if (e.key === 'Escape' && open && !$('#dialog').open) { open = null; draw(); } });

// ---- Drawing ----
function draw() {
  const focus = document.activeElement?.dataset?.f, caret = document.activeElement?.selectionStart, sy = scrollY, dy = $('#drawer').scrollTop;
  const counts = { jobs: Object.keys(S.jobs || {}).length, chips: S.chips?.length, posts: S.posts?.length };
  $('#nav').replaceChildren(...Object.entries(PAGES).map(([k, t]) => h('button', { 'aria-current': k === page ? 'page' : null, 'data-f': 'nav-' + k, onclick: () => go(k) }, icon(k), h('span', {}, t), h('span', {}, counts[k] ? counts[k].toLocaleString() : ''))));
  const f = Core.feedStatus(S, Date.now());
  $('#meter').replaceChildren(h('div', {}, h('span', { className: 'dim' }, 'Feed today'), h('span', { className: 'num' }, f.on ? `${Math.floor(f.used / 60)} / ${Math.round(f.allowed / 60)} min` : Core.duration(f.used))), ...(f.on ? [h('div', { className: 'meter' }, h('i', { style: `width:${Math.min(100, (f.used / f.allowed) * 100)}%` }))] : []));
  $('#tip').hidden = true; body = () => {};
  app.replaceChildren(...Views[page]().flat().filter(Boolean));
  const d = open && Details[open.type](open.key), box = $('#drawer');
  if (!d) open = null;
  box.hidden = !d; box.classList.toggle('wide', wide); if (d) box.replaceChildren(...d.flat().filter(Boolean));
  if (focus) { const el = document.querySelector(`[data-f="${CSS.escape(focus)}"]`); el?.focus({ preventScroll: true }); if (caret != null && el?.setSelectionRange) try { el.setSelectionRange(caret, caret); } catch { /* not a text box */ } }
  scrollTo(0, sy); box.scrollTop = dy;
}
async function load() { [S, mac] = await Promise.all([Host.get(), Host.app ? Host.status() : null]); C = People.connect(S); draw(); findDue(); }
const typing = () => /^(INPUT|TEXTAREA|SELECT)$/.test(document.activeElement?.tagName) && document.activeElement.type !== 'checkbox';
Host.onChange(() => { clearTimeout(load.t); load.t = setTimeout(() => { if (!typing() && !$('#dialog').open) load(); else load.t = setTimeout(load.again, 3000); }, 150); });
load.again = () => { if (!typing() && !$('#dialog').open) load(); else load.t = setTimeout(load.again, 3000); };
/** The Mac app found LinkedIn's data file in Downloads: a .zip, or the .csv files if Safari already unzipped it. */
globalThis.jobTrailFile = async (files) => { await loaded; return (await take(files.map((f) => new File([Uint8Array.from(atob(f.data), (c) => c.charCodeAt(0))], f.name)))) === true; };
/** Shown in the menu bar. */
globalThis.jobTrailSummary = async () => { await loaded; const s = await Host.get(), f = Core.feedStatus(s, Date.now()), today = Core.dayKey(Date.now()), n = Object.values(s.jobs || {}).filter((j) => Core.dayKey(j.lastSeen) === today).length; return [`${plural(n, 'job')} read today`, f.on ? `Feed today: ${Math.floor(f.used / 60)} of ${Math.round(f.allowed / 60)} min` : `Feed today: ${Core.duration(f.used)}`]; };
addEventListener('hashchange', () => { const p = location.hash.slice(1); if (PAGES[p] && p !== page) go(p); });
const loaded = load();
