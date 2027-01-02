'use strict';
const app = $('#app'), PAGES = { home: 'Overview', todo: 'To do', jobs: 'Jobs and people', shots: 'Screenshots', key: 'Key people', chips: 'JD chips', posts: 'Saved posts', focus: 'Feed time', settings: 'Settings' };
const EXPORT = 'https://www.linkedin.com/mypreferences/d/download-my-data';
let S = {}, C = null, mac = null, page = PAGES[location.hash.slice(1)] ? location.hash.slice(1) : location.hash === '#people' ? 'jobs' : 'home', open = null, limit = 200;
const F = { jobs: { q: '', status: '' }, shots: { q: '', tab: 'people', by: 'company' }, chips: { q: '' } };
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
const pstatus = (p) => p.status || '';
const STATUSES = { ...Core.INVITE_STATUSES, connected: 'Connected', invited: 'Invited you' };
const PSTATUS = { connected: 'Connected', invited: 'Invited you', pending: 'Pending', accepted: 'Accepted', withdrawn: 'Withdrawn', unknown: 'Unknown', '': 'Not invited' };
const setJob = (j) => (status) => act({ type: 'status', key: j.key, status });
const edit = (p, set, done) => act({ type: 'contact', key: p.key, name: p.name, set }, done);
const setInvite = (p) => (status) => (p.invites[0] ? act({ type: 'inviteStatus', key: p.invites[0].key, status }) : edit(p, { status }));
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
  return row(p.key, 'person', h('div', { className: 't' }, nameButton(p.key, p.contact?.key ? p.name + ' ★' : p.name, 'person'), h('small', { className: 'cut', title: i?.note || null }, [title || p.headline || p.company, i && `invited ${day(i.sentAt)}`, i && (i.note ? `“${Core.clean(i.note)}”` : 'no message')].filter(Boolean).join(' · '))),
    p.status ? pill(`Status of ${p.name}`, i ? Core.INVITE_STATUSES : STATUSES, p.status, setInvite(p)) : h('span', { className: 'pill' }, 'Not invited'));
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

// ---- To do, screenshots and key people ----
const GOALS = ['job', 'key', 'other'];
function todoRow({ p, j, step }) {
  const late = step.due <= Date.now(), key = (p || j).key, type = p ? 'person' : 'job';
  const done = () => (p ? edit(p, { doneAt: Date.now(), followUpAt: null }, () => toast('Done.', () => edit(p, { doneAt: p.contact?.doneAt || null, followUpAt: p.contact?.followUpAt || null }))) : act({ type: 'jobDone', key, step: step.id }, () => toast('Done.', () => act({ type: 'jobDone', key, step: step.id, undo: true }))));
  return row(key, type, h('div', { className: 't' }, nameButton(key, step.text + (p ? `: ${p.name}` : ''), type), h('small', { className: 'cut' }, (p ? [p.headline || p.company, p.contact?.key && 'Key person'] : [j.title, j.company]).filter(Boolean).join(' · '))),
    h('span', { className: 'row' }, !late && h('span', { className: 'dim small' }, day(step.due)), h('button', { onclick: (e) => { e.stopPropagation(); done(); } }, 'Done')));
}
const groq = () => Host.app && mac?.groq;
const personLink = (name, key) => h('button', { className: 'link', onclick: (e) => { e.stopPropagation(); show('person', key); } }, name);
/** A person in the list who matches a name in a screenshot. */
const seenAs = (id, name) => C.people.find((p) => p.seen?.shots.includes(id) && Shots.nameKey(p.name) === Shots.nameKey(name));
const ShotTabs = {
  people(q) {
    const l = C.people.filter((p) => p.seen && q(p.name, p.headline, p.label, ...p.seen.talk.map((t) => t.text))), by = F.shots.by, groups = new Map();
    for (const p of l) { const k = (by === 'status' ? PSTATUS[pstatus(p)] : p[by]) || 'Not known'; groups.set(k, [...(groups.get(k) || []), p]); }
    return [h('label', { className: 'row small dim' }, 'Group by', h('select', { onchange: (e) => { F.shots.by = e.target.value; body(); } }, Object.entries({ company: 'Company', industry: 'Industry', role: 'Role', reason: 'Why connected', label: 'My label', status: 'Status' }).map(([v, t]) => h('option', { value: v, selected: v === by }, t)))),
      [...groups].sort(([a], [b]) => (a === 'Not known') - (b === 'Not known') || a.localeCompare(b)).map(([k, ps]) => h('section', { className: 'company' }, h('header', {}, h('h2', {}, k), h('span', { className: 'dim small' }, String(ps.length))), h('div', { className: 'pair even' }, ps.map((p) => personRow(p)))))];
  },
  messages(q) {
    const l = C.people.filter((p) => p.seen?.talk.length && q(p.name, p.headline, ...p.seen.talk.map((t) => t.text))).sort((a, b) => b.seen.talk.at(-1).at - a.seen.talk.at(-1).at);
    return l.length > 0 && h('div', { className: 'list' }, l.map((p) => { const t = p.seen.talk.at(-1); return row(p.key, 'person', h('div', { className: 't' }, nameButton(p.key, p.name, 'person'), h('small', { className: 'cut' }, `${t.me ? 'You: ' : ''}${Core.clean(t.text)}`)), h('span', { className: 'row' }, p.seen.theirs && h('span', { className: 'pill pending' }, 'Reply'), h('span', { className: 'dim small' }, `${plural(p.seen.talk.length, 'message')} · ${day(t.at)}`))); }));
  },
  posts(q) {
    const l = shotList().filter((s) => s.kind === 'post').flatMap((s) => s.entries.map((e) => ({ s, e }))).filter(({ e }) => q(e.name, e.headline, e.detail));
    return l.length > 0 && h('div', { className: 'posts' }, l.map(({ s, e }) => { const p = seenAs(s.id, e.name), n = [[e.reactions, 'reaction'], [e.comments, 'comment'], [e.reposts, 'repost']].filter(([v]) => v).map(([v, t]) => plural(v, t));
      return h('div', { className: 'post' }, h('div', {}, h('b', {}, p ? personLink(e.name, p.key) : e.name || 'Post'), h('small', { className: 'dim', style: 'display:block' }, e.headline)), h('p', { className: 'jd' }, e.detail), h('div', { className: 'line small dim' }, [e.when && `${e.when} old when captured ${day(s.at)}`, ...n].filter(Boolean).join(' · ') || day(s.at), h('button', { className: 'link', onclick: () => show('shot', s.id) }, 'Screenshot'))); }));
  },
  sectors(q) {
    const all = Shots.insights(S, C.people).filter((i) => q(i.sector, i.point, i.who)), by = new Map(); for (const i of all) by.set(i.sector, [...(by.get(i.sector) || []), i]);
    return all.length ? [...by].map(([k, l]) => { const sum = S.sectors?.[k];
      return h('section', { className: 'company' }, h('header', {}, h('h2', {}, k), groq() && h('button', { disabled: busy.has(k), onclick: () => summarize(k, l) }, busy.has(k) ? 'Summarizing…' : 'Summarize')), h('div', { className: 'points' },
        sum && h('details', {}, h('summary', {}, `Summary by Groq, ${day(sum.at)}`), h('p', { className: 'jd' }, sum.text), h('ol', { className: 'small dim' }, sum.sources.map((t) => h('li', {}, t)))),
        l.map((i) => h('div', {}, h('p', {}, i.point), h('small', {}, `${i.who} · ${i.source} · ${day(i.at)}`))))); })
      : emptyState('No sector points yet', groq() ? 'Capture posts and conversations. What people say about their sector is collected here, and so are notes you add to a person.' : 'Notes you add to a person with a sector show here. Groq can also pick out what people say in posts and messages, if you add a key in Settings.');
  },
  all(q) {
    const l = shotList().filter((s) => q(Shots.titleOf(s), s.title, s.note, s.summary, s.text, ...s.topics));
    return l.length > 0 && h('div', { className: 'list' }, l.slice(0, limit).map((s) => row(s.id, 'person shot', h('div', { className: 't' }, nameButton(s.id, Shots.titleOf(s), 'shot'), h('small', { className: 'cut' }, [s.note, s.summary || Core.clean(s.text).slice(0, 140)].filter(Boolean).join(' · '))), h('span', { className: 'dim small' }, `${s.problem ? 'Problem · ' : s.wait ? 'Waiting for Groq · ' : ''}${Shots.KINDS[s.kind]} · ${day(s.at)}`))), l.length > limit && h('button', { className: 'more', onclick: () => { limit += 300; body(); } }, 'Show more'));
  },
};
const shotList = () => Object.values(S.shots || {}).sort((a, b) => b.at - a.at);
const busy = new Set();
async function addShot(raw) {
  const shot = Shots.parse(raw, S.settings); if (groq()) shot.wait = true;
  const s = await Host.get(); // the same capture can arrive twice if the app was interrupted
  if (!s.shots?.[shot.id]) await tell({ type: 'shot', shot });
  await load(); return shot;
}
async function addPictures(files) {
  page = 'shots'; draw(); toast('Reading…');
  let last; for (const f of files) { const b = new Uint8Array(await f.arrayBuffer()); let t = ''; for (let i = 0; i < b.length; i += 32768) t += String.fromCharCode(...b.subarray(i, i + 32768)); last = await addShot(await Host.native('shot', { data: btoa(t) })); }
  toast(files.length > 1 ? `${files.length} screenshots added.` : `Added: ${Shots.titleOf(last)}.`);
}
const pasteShot = async () => { toast('Reading…'); const r = await Host.native('pasteShot'); if (!r) return toast('There’s no picture on the clipboard. Control-Shift-Command-4 copies a screenshot.'); page = 'shots'; toast(`Added: ${Shots.titleOf(await addShot(r))}.`); };
const askGroq = async (request, file) => Shots.answer(await Host.native('groq', { request: JSON.stringify(request), ...(file && { file }) }));
/** Sends waiting captures to Groq one at a time, and waits when its limit is reached. Nothing is sent unless it's switched on. */
let groqOn = false, groqPause = 0, groqNote = '';
async function readWaiting() {
  const next = groq() && !groqOn && Date.now() >= groqPause && shotList().filter((s) => s.wait).at(-1);
  if (!next) return;
  groqOn = true;
  try {
    await tell({ type: 'shotRead', id: next.id, by: 'groq', auto: true, reading: Shots.reading(await askGroq(Shots.readRequest(next, S.settings), next.file)) }); groqNote = '';
  } catch (e) {
    if (e.key) { groqPause = Infinity; groqNote = e.message; }
    else if (e.wait) { groqPause = Date.now() + e.wait * 1000; groqNote = `${e.message} Trying again at ${new Date(groqPause).toLocaleTimeString(undefined, { hour: 'numeric', minute: '2-digit' })}.`; setTimeout(readWaiting, e.wait * 1000 + 500); }
    else await tell({ type: 'shotRead', id: next.id, problem: e.message + ' The details were read on this Mac.' });
  } finally { groqOn = false; }
  if (!typing()) await load(); else jobTrailChanged?.();
}
async function summarize(sector, points) {
  busy.add(sector); draw(); const from = Shots.sources(points);
  try { await tell({ type: 'sector', sector, text: await askGroq(Shots.sectorRequest(sector, from)), sources: from }); } catch (e) { toast(e.message); } finally { busy.delete(sector); await load(); }
}
const drafts = {};
async function draftFor(p) {
  busy.add(p.key); draw();
  try { drafts[p.key] = await askGroq(Shots.draftRequest({ ...p, jobs: (C.of.get(p.key) || []).slice(0, 3).map((x) => x.job.title) }, S.settings, Shots.insights(S, C.people).filter((i) => Shots.nameKey(i.who) === Shots.nameKey(p.name)))); } catch (e) { toast(e.message); } finally { busy.delete(p.key); draw(); }
}
async function linkLog() {
  toast('Bringing in LinkLog…');
  try { const n = await tell({ type: 'linklog', data: Shots.fromLinkLog(await Host.native('linklog')) }); await load(); toast(n ? `${plural(n, 'capture')} brought in from LinkLog.` : 'Nothing new in LinkLog.'); } catch (e) { toast(e.message); }
}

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
    const due = Shots.todo(S, C, now).filter((x) => x.step.due <= now).sort((a, b) => GOALS.indexOf(a.goal) - GOALS.indexOf(b.goal));
    const brief = (j, side) => h('div', { className: 'item brief' + (open?.key === j.key ? ' on' : ''), onclick: () => show('job', j.key) }, mono(j.company || j.site), h('div', { className: 't' }, h('button', { 'data-f': j.key, onclick: (e) => { e.stopPropagation(); show('job', j.key); } }, j.title || 'Untitled job'), h('small', { className: 'cut' }, j.company || j.site)), side);
    return [h('div', { className: 'head' }, h('h1', {}, ready ? 'This week' : 'Welcome to Job Trail')), setup(ready),
      ready && h('div', { className: 'stats' }, stat('jobs read', week(jobs, (j) => j.firstSeen)), stat('applied', week(jobs.filter((j) => j.status === 'applied'), (j) => j.appliedAt || 0)), stat('invitations sent', week(inv.filter((i) => i.status !== 'withdrawn'), (i) => i.sentAt || 0)), stat('accepted', week(inv.filter((i) => i.status === 'accepted'), (i) => i.acceptedAt || 0))),
      due.length > 0 && h('section', {}, h('div', { className: 'line' }, h('h2', {}, 'Do next'), h('button', { className: 'link', onclick: () => go('todo') }, `All ${due.length.toLocaleString()}`)), h('div', { className: 'list', style: 'margin-top:10px' }, due.slice(0, 5).map(todoRow))),
      ready && h('div', { className: 'split' },
        h('section', {}, h('h2', {}, 'Read closely, not applied yet'), apply.length ? h('div', { className: 'list' }, apply.map((j) => brief(j, h('span', { className: 'dim num' }, Core.duration(j.seconds))))) : h('p', { className: 'dim' }, 'Jobs you spend a minute or more on will wait here until you apply.')),
        h('section', {}, h('h2', {}, 'Applied, nobody contacted'), contact.length ? h('div', { className: 'list' }, contact.map((j) => brief(j, j.company ? link(companySearch(j.company), 'Find people') : ''))) : h('p', { className: 'dim' }, 'Jobs you apply to without inviting anyone at the company will show here.')))];
  },
  jobs() {
    const { groups, others } = Find.companies(S, C), f = F.jobs, jobs = Object.values(S.jobs || {}), sent = Object.values(S.invites || {}).filter((i) => i.status !== 'withdrawn'), asked = C.people.filter((p) => !p.invites.length && p.status === 'pending').length, now = C.people.filter((p) => p.invites.length), yes = now.filter((p) => p.status === 'accepted').length, known = now.filter((p) => !['unknown', 'withdrawn'].includes(p.status)).length + asked;
    const head = h('div', { className: 'head' }, h('h1', {}, 'Jobs and people'), groups.length + others.length > 0 && h('button', { onclick: () => save('job-trail.csv', everything(pick()), 'text/csv') }, 'Export'), h('button', { onclick: pickFile }, 'Import from LinkedIn'));
    if (!groups.length && !others.length) return [head, emptyState('Nothing here yet', 'Open a job on Naukri in Safari and it appears here with its description, the time you spend on it, and the people to contact at that company. Import LinkedIn’s data file to add everyone you’ve invited.', link(EXPORT, 'Ask LinkedIn for your data'))];
    // Each filter is about jobs or about people. A company shows when anything in it matches.
    const isJob = { open: (j) => j.status !== 'applied', applied: (j) => j.status === 'applied' }, label = { '': 'All', open: 'Not applied', applied: 'Applied', connect: 'To connect', pending: 'Pending', accepted: 'Accepted' };
    const count = (v) => (!v ? null : isJob[v] ? jobs.filter(isJob[v]).length : v === 'connect' ? Find.toConnect(S).length : C.people.filter((p) => pstatus(p) === v).length);
    const has = (q, ...t) => t.join(' ').toLowerCase().includes(q), notes = (p) => [p.headline, ...p.invites.map((i) => i.note), ...(p.seen?.talk || []).map((t) => t.text), ...(p.contact?.notes || []).map((n) => n.text)].join(' ');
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
        r.others.length > 0 && h('section', { className: 'company' }, h('header', {}, h('h2', {}, groups.length ? 'Not matched to a job' : 'People')), h('div', { className: 'pair even' }, r.others.slice(0, limit).map((p) => personRow(p)))),
        left > 0 && h('p', { style: 'padding-top:14px' }, h('button', { onclick: () => { limit += 300; body(); } }, `Show more (${left.toLocaleString()} left)`)));
    };
    const stale = S.lastImport && Date.now() - S.lastImport.at > 7 * Core.DAY && h('div', { className: 'note' }, h('div', {}, h('b', {}, `Invitations are up to date as of ${day(S.lastImport.at)}`), h('p', {}, 'For newer ones and who accepted, ask LinkedIn for a fresh file.')), link(EXPORT, 'Ask LinkedIn'));
    const gap = S.lastImport && !S.lastImport.connections && h('div', { className: 'note warn' }, h('div', {}, 'LinkedIn’s file had no Connections.csv, so Job Trail can’t tell who accepted. Import the full archive when LinkedIn sends it.'));
    const need = Host.app && !canSearch() && jobs.length > 0 && h('div', { className: 'note' }, h('div', {}, h('b', {}, 'Let Job Trail find people by itself'), h('p', {}, 'For each job you apply to, it looks up senior managers and HR in Google results. It needs a key from a search service.')), h('button', { className: 'primary', onclick: () => go('settings') }, 'Add a key'));
    return [head, gap || need || stale, h('div', { className: 'stats' }, [[jobs.length, 'jobs read'], [count('applied'), 'applied'], [sent.length + asked, 'people invited'], [known ? yes : '–', known ? `accepted (${Math.round((yes / known) * 100)}%)` : 'accepted']].map(([v, l]) => h('div', {}, h('b', {}, v.toLocaleString()), l))),
      h('div', { className: 'tools' }, h('input', { type: 'search', placeholder: 'Search jobs, people, messages', value: f.q, 'aria-label': 'Search', 'data-f': 'search', oninput: (e) => { f.q = e.target.value; limit = 200; body(); } }),
        seg('Show', Object.keys(label).map((v) => [v, v ? `${label[v]} ${count(v).toLocaleString()}` : label[v]]), f.status, (v) => { f.status = v; limit = 200; draw(); })),
      withList(list)];
  },
  todo() {
    const now = Date.now(), all = Shots.todo(S, C, now), head = h('div', { className: 'head' }, h('h1', {}, 'To do'));
    if (!all.length) return [head, emptyState('Nothing to do', 'Next steps appear here by themselves: jobs to apply to, people to contact and follow-ups, from what you read on Naukri and capture on LinkedIn.')];
    const names = { job: 'Get a job', key: 'Key people', other: 'Other people' };
    return [head, GOALS.map((g) => { const l = all.filter((x) => x.goal === g), due = l.filter((x) => x.step.due <= now), next = l.filter((x) => x.step.due > now);
      return l.length > 0 && h('section', { className: 'todo' }, h('div', { className: 'line' }, h('h2', {}, names[g]), h('span', { className: 'dim small' }, `${due.length} due`)), h('div', { className: 'list' }, due.slice(0, limit).map(todoRow)), next.length > 0 && h('details', { open: !due.length }, h('summary', {}, `Coming up (${next.length})`), h('div', { className: 'list' }, next.slice(0, limit).map(todoRow)))); })];
  },
  shots() {
    const f = F.shots, n = shotList(), head = h('div', { className: 'head' }, h('h1', {}, 'Screenshots'), n.length > 0 && f.tab === 'people' && h('button', { onclick: () => save('job-trail-people.csv', peopleCsv(), 'text/csv') }, 'Export'), Host.app && h('button', { onclick: () => pasteShot().catch((e) => toast(e.message)) }, 'Paste'), Host.app && h('button', { onclick: pickFile }, 'Add picture'));
    const old = Host.app && mac?.linklog && !S.settings?.linklogDone && h('div', { className: 'note' }, h('div', {}, h('b', {}, 'Bring in what LinkLog already has'), h('p', {}, 'Your captures, people, notes and sector summaries are copied here. LinkLog keeps its own copy.')), h('button', { className: 'primary', onclick: linkLog }, 'Bring in'));
    if (!n.length) return [head, old, emptyState('No screenshots yet', 'On a LinkedIn page, click Job Trail in Safari’s toolbar and press Capture. The people, messages and posts in view are listed here. You can also drop or paste a screenshot.')];
    const talk = C.people.filter((p) => p.seen?.talk.length), mine = talk.some((p) => p.seen.talk.some((t) => t.me == null)) && !S.settings?.myName && h('div', { className: 'note' }, h('div', {}, 'Add your name as it appears on LinkedIn, so your messages and theirs can be told apart.'), h('button', { onclick: () => go('settings') }, 'Add name'));
    const counts = { people: C.people.filter((p) => p.seen).length, messages: talk.length, posts: n.filter((s) => s.kind === 'post').reduce((a, s) => a + s.entries.length, 0), sectors: null, all: n.length }, names = { people: 'People', messages: 'Messages', posts: 'Posts', sectors: 'Sectors', all: 'All' };
    return [head, old, mine, groqNote && groq() && h('p', { className: 'dim' }, groqNote), h('div', { className: 'tools' }, h('input', { type: 'search', placeholder: 'Search names, messages and text', 'aria-label': 'Search', value: f.q, 'data-f': 'search', oninput: (e) => { f.q = e.target.value; body(); } }), seg('Show', Object.entries(names).map(([k, t]) => [k, counts[k] == null ? t : `${t} ${counts[k].toLocaleString()}`]), f.tab, (v) => { f.tab = v; draw(); })),
      withList(() => { const q = f.q.trim().toLowerCase(), got = [ShotTabs[f.tab]((...t) => !q || t.join(' ').toLowerCase().includes(q))].flat(3).filter(Boolean); return h('div', { className: 'stack' }, got.length ? got : emptyState(q ? 'Nothing matches' : `No ${f.tab} yet`, q ? 'Try a different search.' : f.tab === 'messages' ? 'Capture an open conversation on LinkedIn.' : 'Capture a page that shows some.')); })];
  },
  key() {
    const keys = C.people.filter((p) => p.contact?.key), now = Date.now(), mine = (S.posts || []).filter((p) => p.mine);
    const pick = C.people.filter((p) => !p.contact?.key).slice(0, 3000), box = h('input', { list: 'everyone', placeholder: 'Add someone you’ve invited or captured', 'aria-label': 'Add a key person', 'data-f': 'addkey' });
    const add = (e) => { e.preventDefault(); const p = pick.find((x) => Core.normName(x.name) === Core.normName(box.value)); if (!p) return toast('Nobody by that name yet. Capture their profile on LinkedIn first.'); box.value = ''; edit(p, { key: true }); };
    const url = h('input', { type: 'search', placeholder: 'Paste the link of a post you wrote', 'aria-label': 'Link to your post', 'data-f': 'mypost' });
    const card = (p) => { const talk = p.seen?.talk || [], step = Shots.nextStep(p, now, C.of.has(p.key)), replied = mine.filter((x) => x.replied?.includes(p.key)).length, last = Math.max(0, ...talk.map((t) => t.at), ...(p.contact.notes || []).map((n) => n.at), p.contact.messagedAt || 0);
      return h('div', { className: 'chip', onclick: () => show('person', p.key), style: 'cursor:pointer' }, h('div', {}, nameButtonBig(p), h('small', {}, p.headline || p.company)), h('div', { className: 'small dim' }, h('div', {}, PSTATUS[pstatus(p)]), h('div', {}, last ? `Last in touch ${day(last)}` : 'No contact recorded'), replied > 0 && h('div', {}, `Responded to ${plural(replied, 'post')}`), step && h('div', { style: 'color:var(--text)' }, step.text + (step.due > now ? `, ${day(step.due)}` : '')))); };
    return [h('div', { className: 'head' }, h('h1', {}, 'Key people')), h('p', { className: 'dim' }, 'The few people you want to know well over time.'),
      h('form', { className: 'tools', onsubmit: add }, h('div', { style: 'flex:1;min-width:200px;display:grid' }, box), h('datalist', { id: 'everyone' }, pick.map((p) => h('option', { value: p.name }, p.headline || p.company))), h('button', { className: 'primary' }, 'Add')),
      keys.length > 0 && h('div', { className: 'chips' }, keys.map(card)),
      h('section', { className: 'stack' }, h('h2', {}, 'My posts'), h('form', { className: 'tools', onsubmit: (e) => { e.preventDefault(); const link = Core.postUrl(url.value); if (!link) return toast('That isn’t a link to a LinkedIn post.'); url.value = ''; act({ type: 'savePost', post: { url: link } }).then(() => { const p = S.posts.find((x) => x.url === link); if (p) act({ type: 'postInfo', id: p.id, mine: true }); }); } }, h('div', { style: 'flex:1;min-width:200px;display:grid' }, url), h('button', {}, 'Add post')),
        mine.length ? h('div', { className: 'posts' }, mine.map((p) => h('div', { className: 'post' }, h('b', {}, link(p.url, p.title || 'Post')), keys.length > 0 && h('div', { className: 'row', style: 'flex-wrap:wrap' }, h('span', { className: 'dim small' }, 'Responded:'), keys.map((k) => h('button', { type: 'button', className: 'pill' + (p.replied?.includes(k.key) ? ' accepted' : ''), 'aria-pressed': String(!!p.replied?.includes(k.key)), onclick: () => act({ type: 'postInfo', id: p.id, replied: k.key, on: !p.replied?.includes(k.key) }) }, k.name))), h('small', {}, `Added ${day(p.savedAt)}`)))) : h('p', { className: 'dim' }, 'Posts you write go here, with which key people responded. Under Saved posts, tick I wrote this to move one here.'))];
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
      h('textarea', { rows: 1, placeholder: 'Add a note', 'aria-label': 'Note', value: p.note, onchange: (e) => act({ type: 'note', id: p.id, note: e.target.value }) }), h('div', { className: 'line small dim' }, `Saved ${day(p.savedAt)}`, p.url && h('label', { className: 'row' }, h('input', { type: 'checkbox', checked: !!p.mine, onchange: (e) => act({ type: 'postInfo', id: p.id, mine: e.target.checked }) }), 'I wrote this'), h('button', { className: 'link', onclick: () => act({ type: 'removePost', id: p.id }, () => toast('Post removed.', () => act({ type: 'putBack', post: p, at }))) }, 'Remove')))))];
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
      Host.app && mac && shotSettings(line, check, s, set),
      h('div', { className: 'group' }, h('h2', {}, 'Your data'), line('Past invitations from LinkedIn’s data file', h('button', { onclick: pickFile }, 'Import')), line('A copy of everything', h('button', { onclick: () => save(`job-trail-backup-${Core.dayKey(Date.now())}.json`, JSON.stringify({ app: 'job-trail', version: 1, savedAt: Date.now(), ...Object.fromEntries(Actions.DATA.filter((k) => S[k]).map((k) => [k, S[k]])) }), 'application/json') }, 'Save backup'), ),
        h('p', { className: 'dim small' }, 'Your data is kept on this Mac. Only searches for people, and screenshots if you turn Groq on, go to those services. A backup leaves out the screenshots’ pictures. To restore a backup, import it or drop it on this window.'))];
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
function shotSettings(line, check, s, set) {
  const key = h('input', { type: 'password', placeholder: mac.groqKey ? 'Saved in Keychain' : 'Paste your Groq key', 'aria-label': 'Groq key', autocomplete: 'off' }), name = h('input', { value: s.myName || '', placeholder: 'As it appears there', 'aria-label': 'Your name on LinkedIn', onchange: (e) => set({ myName: e.target.value.trim() }) });
  const setKey = (v) => Host.native('key', { name: 'groq', key: v }).then(load, (e) => toast(e.message));
  return h('div', { className: 'group' }, h('h2', {}, 'Screenshots'), line('Your name on LinkedIn', name),
    mac.groqKey ? [line('Send screenshots to Groq for a fuller reading', check('Send screenshots to Groq', mac.groq, (v) => { groqPause = 0; groqNote = ''; option('groq', v); })), line('Groq key', h('button', { onclick: () => setKey('') }, 'Remove key')), line('Your aim, for message drafts', h('input', { value: s.goal || '', placeholder: 'Learn about their team and open roles', 'aria-label': 'Your aim', style: 'flex:1;max-width:360px', onchange: (e) => set({ goal: e.target.value.trim() }) }))]
      : h('form', { className: 'line', onsubmit: (e) => { e.preventDefault(); if (key.value.trim()) setKey(key.value.trim()); } }, h('div', { style: 'flex:1;display:grid' }, key), h('button', { className: 'primary' }, 'Save key')),
    mac.linklog && line('Captures from LinkLog', h('button', { onclick: linkLog }, 'Bring in')),
    h('p', { className: 'dim small' }, mac.groq ? 'On: each new screenshot goes to Groq, including any private messages in it. Older ones are sent only if you press Read again.' : 'Off: screenshots are read on this Mac only and never leave it. Groq also sorts people by industry and role, drafts messages and picks out sector news. ', !mac.groqKey && link('https://console.groq.com/keys', 'Get a key')));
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
  const date = (t) => (t ? new Date(t).toISOString() : ''), status = { connect: 'To connect', linked: 'Not invited', ...STATUSES };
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
    const c = p.contact || {}, talk = (p.seen?.talk || []).filter((t) => !(t.me && p.invites.some((x) => Core.clean(x.note) === Core.clean(t.text)))), step = Shots.nextStep(p, Date.now(), C.of.has(key)), note = h('textarea', { rows: 2, placeholder: 'What did you learn?', 'aria-label': 'New note' }), sector = h('select', { 'aria-label': 'Sector of the note' }, ['', ...Shots.INDUSTRIES].map((v) => h('option', { value: v }, v || 'No sector')));
    const date = (label, k) => h('label', { className: 'field' }, label, h('input', { type: 'date', value: c[k] ? Core.dayKey(c[k]) : '', onchange: (e) => edit(p, { [k]: e.target.value ? new Date(e.target.value + 'T09:00').getTime() : null }) }));
    return [heading(mono(p.name, true), p.name, p.headline || p.company), h('div', { className: 'mini' }, step ? h('span', {}, `Next: ${step.text}${step.due > Date.now() ? `, ${day(step.due)}` : ''}`) : h('span'), h('button', { className: 'link', 'aria-pressed': String(!!c.key), onclick: () => edit(p, { key: !c.key }) }, c.key ? '★ Key person' : '☆ Make key person')), p.url && h('p', {}, link(p.url, 'Open LinkedIn profile')),
      i ? h('section', {}, h('h3', {}, 'Invitation'), seg('Invitation status', Object.entries({ pending: 'Pending', accepted: 'Accepted', withdrawn: 'Withdrawn' }), p.status, setInvite(p))) : h('section', {}, h('h3', {}, 'Connection'), seg('Connection status', Object.entries({ '': 'None', pending: 'Pending', invited: 'Invited you', connected: 'Connected' }), p.status, setInvite(p))),
      p.invites.map((x) => h('section', {}, h('h3', {}, `Sent ${day(x.sentAt)}${x.acceptedAt ? ` · ${x.acceptedInFile ? 'connected' : 'acceptance seen'} ${day(x.acceptedAt)}` : ''}${x.confirmed ? '' : ' · not confirmed'}`), h('textarea', { rows: x.note ? Math.min(8, 1 + Math.ceil(x.note.length / 42)) : 1, value: x.note, placeholder: 'No message. Add the one you sent.', 'aria-label': 'Message sent with the invitation', onchange: (e) => act({ type: 'inviteNote', key: x.key, note: e.target.value }) }))),
      talk.length > 0 && h('section', {}, h('h3', {}, 'Messages in your screenshots'), h('div', { className: 'talk' }, talk.map((t) => h('div', { className: t.me ? 'me' : '' }, t.text, h('small', {}, [t.me == null && 'Sender not known', t.when || day(t.at)].filter(Boolean).join(' · ')))))),
      c.sent?.length > 0 && h('section', {}, h('h3', {}, 'Messages you added'), c.sent.map((t) => h('p', { className: 'said' }, t))),
      groq() && h('section', {}, h('h3', {}, 'Message draft'), drafts[key] && [h('textarea', { rows: 6, value: drafts[key], 'aria-label': 'Draft', oninput: (e) => { drafts[key] = e.target.value; } }), h('button', { onclick: () => copy(drafts[key], 'Copied. Paste it on LinkedIn yourself.') }, 'Copy')], h('button', { disabled: busy.has(key), onclick: () => draftFor(p) }, busy.has(key) ? 'Writing…' : drafts[key] ? 'Write another' : 'Draft a message')),
      h('label', { className: 'field' }, 'Works at', h('input', { value: p.company, placeholder: 'Add company to match their jobs', onchange: (e) => act({ type: 'personCompany', person: key, company: e.target.value }) })),
      h('section', {}, h('h3', {}, 'Jobs'), jobs.map(({ job: j, how }) => h('div', { className: 'mini' }, h('div', {}, h('button', { className: 'link', style: 'white-space:normal;text-align:left', onclick: () => show('job', j.key) }, j.title || 'Untitled job'), h('small', { style: 'display:block' }, `${j.company} · ${People.HOW[how]}`)), how === 'linked' && h('button', { className: 'link quiet', onclick: () => linkTo(p.linked.filter((k) => k !== j.key)) }, 'Unlink'))),
        slug && others.length ? h('select', { 'aria-label': 'Link to a job', onchange: (e) => e.target.value && linkTo([...p.linked, e.target.value]) }, h('option', { value: '' }, 'Link to a job…'), others.map((j) => h('option', { value: j.key }, [j.title || 'Untitled job', j.company].filter(Boolean).join(' · ').slice(0, 70)))) : !jobs.length && h('p', { className: 'dim' }, 'No matching jobs.')),
      h('section', {}, h('h3', {}, 'Follow up'), h('div', { className: 'two' }, date('Remind me on', 'followUpAt'), date('Meeting on', 'meetingAt')), h('div', { className: 'mini' }, h('label', { className: 'row' }, h('input', { type: 'checkbox', checked: !!c.met, onchange: (e) => edit(p, { met: e.target.checked }) }), 'We met'), h('button', { className: 'link', onclick: () => edit(p, { messagedAt: Date.now() }, () => toast('Noted. You’ll be reminded in a week if there’s no reply.')) }, 'I messaged them today'))),
      h('section', {}, h('h3', {}, 'Notes'), (c.notes || []).map((n) => h('div', { className: 'mini' }, h('div', {}, n.text, h('small', { style: 'display:block' }, [n.sector, day(n.at)].filter(Boolean).join(' · '))), h('button', { className: 'link quiet', onclick: () => act({ type: 'contactNote', key, name: p.name, remove: n.at }) }, 'Remove'))), note, h('div', { className: 'mini' }, sector, h('button', { onclick: () => note.value.trim() && act({ type: 'contactNote', key, name: p.name, text: note.value, sector: sector.value }) }, 'Add note'))),
      h('label', { className: 'field' }, 'My label', h('input', { value: p.label, placeholder: 'For example: Referral', onchange: (e) => edit(p, { label: e.target.value.trim() }) })),
      p.seen && h('section', {}, h('h3', {}, 'Screenshots'), p.seen.shots.map((id) => h('div', { className: 'mini' }, h('button', { className: 'link', onclick: () => show('shot', id) }, `${Shots.KINDS[S.shots[id].kind]}, ${day(S.shots[id].at)}`)))),
      i && h('div', {}, h('button', { className: 'link quiet', onclick: () => { open = null; const back = Object.fromEntries(p.invites.map((x) => [x.key, x])); act({ type: 'removeInvites', keys: Object.keys(back) }, () => toast('Invitation removed.', () => act({ type: 'putBack', invites: back }))); } }, p.invites.length > 1 ? 'Remove invitations' : 'Remove invitation'))];
  },
  shot(id) {
    const s = S.shots?.[id]; if (!s) return null;
    const img = h('img', { alt: `Screenshot: ${Shots.titleOf(s)}`, className: 'picture' });
    if (Host.app && s.file) picture(s.file).then((u) => { img.src = u; }, () => img.replaceWith(h('p', { className: 'dim' }, 'The picture is missing.')));
    const change = (at, k) => (e) => act({ type: 'shotEdit', id, at, set: { [k]: e.target.value } });
    return [heading(mono(Shots.titleOf(s)), Shots.titleOf(s), `${day(s.at)} · read by ${s.by === 'groq' ? 'Groq' : 'this Mac'}${s.wait ? ' · waiting for Groq' : ''}`), s.problem && h('p', { className: 'note warn' }, s.problem), Host.app && s.file && img, s.url && h('p', {}, link(s.url, 'Open on LinkedIn')),
      h('label', { className: 'field' }, 'Kind of page', h('select', { onchange: (e) => act({ type: 'shotEdit', id, kind: e.target.value }) }, Object.entries(Shots.KINDS).map(([v, t]) => h('option', { value: v, selected: v === s.kind }, t)))), h('label', { className: 'field' }, 'Note', h('input', { value: s.note, onchange: (e) => act({ type: 'shotEdit', id, note: e.target.value }) })), s.summary && h('p', {}, s.summary),
      s.entries.map((e, at) => { const p = seenAs(id, e.name); return h('section', { className: 'entry' }, h('div', { className: 'mini' }, h('h3', {}, `${at + 1} of ${s.entries.length}`), p && personLink('Open person', p.key)), h('input', { value: e.name, placeholder: 'Name', 'aria-label': 'Name', onchange: change(at, 'name') }), h('input', { value: e.headline || '', placeholder: 'Headline', 'aria-label': 'Headline', onchange: change(at, 'headline') }), (e.detail || s.kind === 'post') && h('textarea', { rows: 4, value: e.detail, 'aria-label': 'Text', onchange: change(at, 'detail') }), h('small', {}, [e.degree, e.when, e.relation && { connected: 'Connected', requested: 'Invitation sent', invited_you: 'Invited you' }[e.relation], ].filter(Boolean).join(' · ')), e.talk?.map((t) => h('p', { className: 'said' }, t.me ? `You: ${t.text}` : t.text)), e.talk?.length > 0 && !e.name && h('p', { className: 'note' }, 'Type who this was to, and the message is saved with them.')); }),
      s.text && h('details', {}, h('summary', {}, 'All text in the picture'), h('p', { className: 'jd small' }, s.text)),
      Host.app && h('div', { className: 'mini' }, s.file ? h('button', { onclick: () => readAgain(s).catch((e) => toast(e.message)) }, groq() ? 'Read again with Groq' : 'Read again') : h('span'), h('button', { className: 'link quiet', onclick: async () => { if (!(await ask('Remove this screenshot?', ['Its picture is deleted, and so is anything known only from it.'], 'Remove'))) return; open = null; await act({ type: 'removeShot', id }); if (s.file) Host.native('removePicture', { file: s.file }); } }, 'Remove'))];
  },
};
const pictures = new Map(); // the last one shown, so redrawing doesn't fetch it again
const picture = (file) => { if (!pictures.has(file)) { pictures.clear(); pictures.set(file, Host.native('picture', { file })); } return pictures.get(file); };
const macReading = async (s) => (({ entries, text, kind, v }) => ({ entries, text, kind, v, summary: '', topics: [] }))(Shots.parse({ ...(await Host.native('readShot', { file: s.file })), id: s.id, at: s.at, url: s.url, title: s.title, kind: s.chosen ? s.kind : undefined }, S.settings));
/** Screenshots from before Job Trail kept the message sent with an invitation are read once more, on this Mac. */
async function readOld() {
  if (!S.settings?.notesKept) await tell({ type: 'sentNotes' });
  const old = shotList().filter((s) => !s.v && s.by === 'mac' && s.file && !s.edited && !['company', 'job'].includes(s.kind) && (s.kind !== 'post' || /add a note to your invit|personali[sz]e your invitation/i.test(s.text)));
  for (const s of old) { const reading = await macReading(s).catch(() => null); if (reading) await tell({ type: 'shotRead', id: s.id, by: 'mac', auto: true, reading }); }
  await load();
}
async function readAgain(s) {
  toast('Reading…');
  const reading = groq() ? Shots.reading(await askGroq(Shots.readRequest(s, S.settings), s.file)) : await macReading(s);
  await act({ type: 'shotRead', id: s.id, by: groq() ? 'groq' : 'mac', reading }); toast('Read again.');
}
function peopleCsv() {
  const date = (t) => (t ? new Date(t).toISOString() : '');
  return Core.table([['Name', 'Headline', 'Company', 'Industry', 'Role', 'Why connected', 'My label', 'Status', 'Last checked', 'Next step', 'Due', 'What I wrote', 'Notes', 'Profile'], ...C.people.filter((p) => p.seen).map((p) => { const step = Shots.nextStep(p, Date.now(), C.of.has(p.key)); return [p.name, p.headline, p.company, p.industry, p.role, p.reason, p.label, PSTATUS[pstatus(p)], date(p.seen.checkedAt), step?.text, date(step?.due), p.seen.talk.filter((t) => t.me).map((t) => t.text).join('\n\n'), (p.contact?.notes || []).map((n) => n.text).join('\n\n'), p.url]; })]);
}
const nameButtonBig = (p) => h('button', { className: 'link', 'data-f': p.key, onclick: (e) => { e.stopPropagation(); show('person', p.key); } }, p.name);
const heading = (m, title, sub) => h('header', {}, m, h('div', {}, h('h2', {}, title), h('small', {}, sub)), h('button', { className: 'icon-only', 'aria-label': 'Close', onclick: () => { open = null; draw(); } }, icon('close')));

// ---- Files ----
const save = async (name, content, type) => { if ((await Host.save(name, content, type)) !== false && Host.app) toast(`${name} saved.`); };
const pickFile = () => $('#file').click();
const isPicture = (f) => /\.(png|jpe?g|heic|tiff?|webp)$/i.test(f.name) || /^image\//.test(f.type || '');
async function take(files) {
  try {
    const pics = files.filter(isPicture);
    if (pics.length) { if (!Host.app) throw new Error('Add screenshots in the Job Trail app.'); await addPictures(pics); files = files.filter((f) => !isPicture(f)); if (!files.length) return true; }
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
  return out.filter((f) => isPicture(f) || /(\.zip|\.json|(invitations|connections)\.csv)$/i.test(f.name));
}
let over = 0;
addEventListener('dragenter', (e) => { if ([...e.dataTransfer.types].includes('Files')) { over++; $('#drop').hidden = false; } });
addEventListener('dragleave', () => { if (over && !--over) $('#drop').hidden = true; });
addEventListener('dragover', (e) => e.preventDefault());
addEventListener('drop', async (e) => { e.preventDefault(); over = 0; $('#drop').hidden = true; const many = e.dataTransfer.files.length, f = await dropped(e.dataTransfer.items); if (f.length) take(f); else if (many) toast('Drop a screenshot, LinkedIn’s .zip file or a Job Trail backup.'); });
addEventListener('keydown', (e) => { if (e.key === 'Escape' && open && !$('#dialog').open) { open = null; draw(); } });

// ---- Drawing ----
function draw() {
  const focus = document.activeElement?.dataset?.f, caret = document.activeElement?.selectionStart, sy = scrollY, dy = $('#drawer').scrollTop;
  const counts = { todo: Shots.todo(S, C, Date.now()).filter((x) => x.step.due <= Date.now()).length, shots: Object.keys(S.shots || {}).length, key: C.people.filter((p) => p.contact?.key).length, jobs: Object.keys(S.jobs || {}).length, chips: S.chips?.length, posts: S.posts?.length };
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
async function load() { [S, mac] = await Promise.all([Host.get(), Host.app ? Host.status() : null]); C = People.connect(S); draw(); findDue(); readWaiting(); }
const typing = () => /^(INPUT|TEXTAREA|SELECT)$/.test(document.activeElement?.tagName) && document.activeElement.type !== 'checkbox';
Host.onChange(() => { clearTimeout(load.t); load.t = setTimeout(() => { if (!typing() && !$('#dialog').open) load(); else load.t = setTimeout(load.again, 3000); }, 150); });
load.again = () => { if (!typing() && !$('#dialog').open) load(); else load.t = setTimeout(load.again, 3000); };
addEventListener('paste', (e) => { const pics = [...(e.clipboardData?.files || [])].filter(isPicture); if (pics.length && Host.app) { e.preventDefault(); take(pics); } });
/** You pressed Capture in Safari. Answers true once it's saved. */
globalThis.jobTrailShot = async (raw) => { await loaded; await addShot(raw); return true; };
/** The Mac app found LinkedIn's data file in Downloads: a .zip, or the .csv files if Safari already unzipped it. */
globalThis.jobTrailFile = async (files) => { await loaded; return (await take(files.map((f) => new File([Uint8Array.from(atob(f.data), (c) => c.charCodeAt(0))], f.name)))) === true; };
/** Shown in the menu bar. */
globalThis.jobTrailSummary = async () => { await loaded; const s = await Host.get(), f = Core.feedStatus(s, Date.now()), today = Core.dayKey(Date.now()), n = Object.values(s.jobs || {}).filter((j) => Core.dayKey(j.lastSeen) === today).length; const todo = Shots.todo(s, People.connect(s), Date.now()).filter((x) => x.step.due <= Date.now()).length; return [`${plural(n, 'job')} read today`, ...(todo ? [`${todo} to do`] : []), f.on ? `Feed today: ${Math.floor(f.used / 60)} of ${Math.round(f.allowed / 60)} min` : `Feed today: ${Core.duration(f.used)}`]; };
addEventListener('hashchange', () => { const p = location.hash.slice(1); if (PAGES[p] && p !== page) go(p); });
const loaded = load();
if (Host.app) loaded.then(readOld).catch((e) => console.error('Job Trail', e));
