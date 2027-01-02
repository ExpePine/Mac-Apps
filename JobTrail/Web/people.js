'use strict';
// Your invitation history from LinkedIn's data file, and which people belong to which job.
(function (root) {
  const Core = root.Core || require('./core.js'), Shots = root.Shots || require('./shots.js');
  const { clean, normName, personKey, INTERNAL_ID, companyWords, sameWords } = Core;
  const DAY = 864e5, MAX = 300 * 1024 * 1024;
  const WANTED = /(?:^|[\\/])(invitations|connections)\.csv$/i;

  // ---- Reading files ----
  /** Reads only the wanted files from a .zip, however large the rest of it is. */
  async function unzip(file) {
    const bad = () => new Error(`${file.name} couldn’t be opened. Try downloading it again.`);
    const view = async (from, to) => new DataView(await file.slice(from, to).arrayBuffer());
    const tail = await view(Math.max(0, file.size - 65557), file.size);
    let e = tail.byteLength - 22;
    while (e >= 0 && tail.getUint32(e, true) !== 0x06054b50) e--;
    if (e < 0) throw bad();
    const count = tail.getUint16(e + 10, true), size = tail.getUint32(e + 12, true), start = tail.getUint32(e + 16, true);
    if (start === 0xffffffff || start + size > file.size) throw bad();
    const dir = await view(start, start + size), out = [];
    for (let p = 0, i = 0; i < count && p + 46 <= dir.byteLength; i++) {
      if (dir.getUint32(p, true) !== 0x02014b50) throw bad();
      const method = dir.getUint16(p + 10, true), packed = dir.getUint32(p + 20, true), full = dir.getUint32(p + 24, true), nameLen = dir.getUint16(p + 28, true), at = dir.getUint32(p + 42, true);
      const name = new TextDecoder().decode(new Uint8Array(dir.buffer, dir.byteOffset + p + 46, nameLen));
      p += 46 + nameLen + dir.getUint16(p + 30, true) + dir.getUint16(p + 32, true);
      if (!WANTED.test(name) || /__MACOSX/.test(name) || full > MAX) continue;
      const head = await view(at, at + 30), from = at + 30 + head.getUint16(26, true) + head.getUint16(28, true);
      const body = file.slice(from, from + packed);
      if (method !== 0 && method !== 8) throw bad();
      try { out.push({ name, text: await (method ? new Response(body.stream().pipeThrough(new DecompressionStream('deflate-raw'))) : body).text() }); } catch { throw bad(); }
    }
    return out;
  }
  function parseCsv(text) {
    const rows = []; let row = [], cell = '', quoted = false, i = 0;
    const end = () => { row.push(cell); cell = ''; };
    for (; i < text.length; i++) {
      const c = text[i];
      if (quoted) { if (c !== '"') cell += c; else if (text[i + 1] === '"') { cell += '"'; i++; } else quoted = false; }
      else if (c === '"' && cell === '') quoted = true;
      else if (c === ',') end();
      else if (c === '\n' || c === '\r') { if (c === '\r' && text[i + 1] === '\n') i++; end(); rows.push(row); row = []; }
      else cell += c;
    }
    if (cell || row.length) { end(); rows.push(row); }
    return rows.filter((r) => r.some((x) => x.trim()));
  }
  /** Rows as objects, skipping the notes LinkedIn puts above the headings. */
  function rowsFrom(text, first, required, label) {
    text = text.replace(/^\ufeff/, '');
    const at = text.search(new RegExp(`^"?${first}"?,`, 'mi'));
    const rows = at < 0 ? [] : parseCsv(text.slice(at)), head = (rows.shift() || []).map(clean);
    const missing = required.filter((f) => !head.includes(f));
    if (missing.length) throw new Error(`${label} doesn’t have the columns Job Trail expects (${missing.join(', ')}). LinkedIn may have changed its format.`);
    return rows.map((r) => Object.fromEntries(head.map((k, i) => [k, r[i] ?? ''])));
  }
  const pad = (n) => String(n).padStart(2, '0');
  function iso(y, m, d) {
    y = +y; if (y < 100) y += 2000;
    const t = new Date(Date.UTC(y, m - 1, d));
    return t.getUTCFullYear() === y && t.getUTCMonth() === m - 1 && t.getUTCDate() === +d ? `${y}-${pad(m)}-${pad(d)}` : null;
  }
  const MONTHS = ['jan', 'feb', 'mar', 'apr', 'may', 'jun', 'jul', 'aug', 'sep', 'oct', 'nov', 'dec'];
  function connectedOn(s) {
    s = clean(s);
    let m = /^(\d{1,2})[ -]([A-Za-z]{3,})\.?[ -](\d{4})$/.exec(s);
    if (m) { const i = MONTHS.indexOf(m[2].slice(0, 3).toLowerCase()); return i < 0 ? null : iso(m[3], i + 1, m[1]); }
    m = /^(\d{4})-(\d{2})-(\d{2})/.exec(s);
    return m ? iso(m[1], m[2], m[3]) : null;
  }
  const SLASH = /^(\d{1,2})\/(\d{1,2})\/(\d{2}|\d{4}),?\s+(\d{1,2}):(\d{2})(?::\d{2})?\s*([AaPp])?\.?[Mm]?\.?$/;
  /** "9/16/26, 12:19 PM" -> "2026-09-16T12:19". The file gives no time zone, so it is read as local time. */
  function sentAt(s, dayFirst) {
    s = clean(s);
    let m = SLASH.exec(s);
    if (m) {
      const day = dayFirst ? iso(m[3], m[2], m[1]) : iso(m[3], m[1], m[2]);
      let h = +m[4]; if (m[6]) h = (h % 12) + (/p/i.test(m[6]) ? 12 : 0);
      return day && h < 24 && +m[5] < 60 ? `${day}T${pad(h)}:${m[5]}` : null;
    }
    m = /^(\d{4})-(\d{2})-(\d{2})[T ](\d{2}):(\d{2})/.exec(s);
    const day = m && iso(m[1], m[2], m[3]);
    return day ? `${day}T${m[4]}:${m[5]}` : null;
  }
  function parseInvitations(text) {
    const rows = rowsFrom(text, 'From', ['From', 'To', 'Sent At', 'Message', 'Direction'], 'Invitations.csv');
    // Known files write month/day. Switch only if the file itself proves otherwise.
    const parts = rows.map((r) => SLASH.exec(clean(r['Sent At']))).filter(Boolean);
    const dayFirst = parts.some((m) => +m[1] > 12) && !parts.some((m) => +m[2] > 12);
    return rows.map((r) => {
      const direction = clean(r.Direction).toUpperCase(), out = direction === 'OUTGOING';
      return { direction, name: clean(out ? r.To : r.From), slug: Core.slugFrom(out ? r.inviteeProfileUrl : r.inviterProfileUrl), sentAt: sentAt(r['Sent At'], dayFirst), sentRaw: clean(r['Sent At']), message: String(r.Message ?? '').trim() };
    }).filter((r) => /^(OUTGOING|INCOMING)$/.test(r.direction) && (r.name || r.slug));
  }
  const parseConnections = (text) => rowsFrom(text, 'First Name', ['First Name', 'Last Name', 'Connected On'], 'Connections.csv')
    .map((r) => ({ name: clean(`${r['First Name']} ${r['Last Name']}`), slug: Core.slugFrom(r.URL), connectedOn: connectedOn(r['Connected On']), company: clean(r.Company) })).filter((c) => c.name || c.slug);

  /** Any mix of LinkedIn's .zip, its loose .csv files, or Invite Tracker's saved history. */
  async function readHistory(files) {
    const found = [];
    const data = { invitations: [], connections: [], hadConnections: false, companies: {} };
    let known = false;
    for (const f of files) {
      if (/\.zip$/i.test(f.name)) found.push(...await unzip(f));
      else if (/\.csv$/i.test(f.name) && WANTED.test(f.name)) found.push({ name: f.name, text: await f.text() });
      else if (f.json) {
        known = true;
        data.invitations.push(...f.json.invitations); data.connections.push(...f.json.connections);
        data.hadConnections ||= (f.json.imports || []).some((i) => i.connections); Object.assign(data.companies, f.json.companies);
      }
    }
    for (const { name, text } of found) {
      known = true;
      if (/invitations/i.test(WANTED.exec(name)[1])) data.invitations.push(...parseInvitations(text));
      else { data.connections.push(...parseConnections(text)); data.hadConnections = true; }
    }
    if (!known) throw new Error('No Invitations.csv or Connections.csv in there. Ask LinkedIn for its larger data archive, then import that.');
    return data;
  }

  // ---- Joining it to what Job Trail recorded ----
  const local = (s) => { const m = /^(\d+)-(\d+)-(\d+)T(\d+):(\d+)/.exec(s || ''); return m ? new Date(+m[1], m[2] - 1, +m[3], +m[4], +m[5]).getTime() : null; };
  const vague = (slug) => !slug || INTERNAL_ID.test(slug);
  const push = (m, k, v) => { const l = m.get(k); if (l) l.push(v); else m.set(k, [v]); };
  function importHistory(state, data, now) {
    const invites = (state.invites ||= {}), companies = (state.companies ||= {});
    const bySlug = new Map(), byName = new Map(), fresh = new Set();
    const index = (i) => { if (i.slug) push(bySlug, i.slug, i); push(byName, normName(i.name), i); };
    Object.values(invites).forEach(index);
    let added = 0, accepted = 0;
    for (const r of data.invitations) {
      if (r.direction !== 'OUTGOING') continue;
      const when = r.sentAt || r.sentRaw || '', at = local(r.sentAt), name = r.name || r.slug;
      const own = (r.slug && bySlug.get(r.slug)) || [], named = byName.get(normName(name)) || [];
      // 1. The same row from an earlier file. The name covers someone whose address changed since; two rows of one file are two people.
      let hit = own.find((i) => i.fileAt === when) || named.find((i) => i.fileAt === when && (!fresh.has(i) || !r.slug));
      // 2. The invitation Job Trail recorded itself, sent within a day of this row.
      if (!hit && at) {
        const near = (own.length ? own : named.filter((i) => vague(r.slug) || vague(i.slug))).filter((i) => !i.fileAt && i.sentAt && Math.abs(i.sentAt - at) <= Math.max(DAY, i.about || 0)).sort((a, b) => Math.abs(a.sentAt - at) - Math.abs(b.sentAt - at));
        if (near.length && new Set(near.map((i) => i.slug)).size === 1) hit = near[0];
      }
      if (hit) {
        hit.fileAt = when; hit.confirmed = true; if (hit.about && at) { hit.sentAt = at; delete hit.about; }
        if (r.message) hit.note = r.message;
        if (r.slug && hit.slug !== r.slug) { hit.slug = r.slug; hit.url = Core.profileUrl(r.slug); push(bySlug, r.slug, hit); }
        continue;
      }
      let key = `${r.slug || 'name:' + normName(name)}@${when}`; while (invites[key]) key += '+';
      const row = invites[key] = { key, slug: r.slug || null, name, url: r.slug ? Core.profileUrl(r.slug) : null, note: r.message || '', sentAt: at, fileAt: when, status: data.hadConnections ? 'pending' : 'unknown', confirmed: true };
      fresh.add(row); index(row); added++;
    }
    if (data.hadConnections) {
      for (const i of Object.values(invites)) if (i.status === 'unknown') i.status = 'pending';
      accepted = creditConnections(data, bySlug, byName);
    }
    const names = new Map();
    for (const c of data.connections) if (c.company) { const k = personKey(c); if (!names.has(k)) names.set(k, c.company); }
    for (const i of Object.values(invites)) { const k = personKey(i); if (!companies[k] && names.has(k)) companies[k] = names.get(k); }
    for (const [k, v] of Object.entries(data.companies || {})) if (typeof v === 'string' && /^[sn]\|/.test(k)) companies[k] = v;
    state.lastImport = { at: now, connections: !!data.hadConnections || !!state.lastImport?.connections };
    return { added, accepted, total: Object.keys(invites).length, hadConnections: !!data.hadConnections, hadInvitations: data.invitations.length > 0 };
  }
  /** A connection counts for the latest invitation, in either direction, sent on or before it (a day of slack for time zones). */
  function creditConnections(data, bySlug, byName) {
    for (const r of data.invitations) if (r.direction === 'INCOMING') { const i = { incoming: true, slug: r.slug, name: r.name, sentAt: local(r.sentAt) }; if (i.slug) push(bySlug, i.slug, i); push(byName, normName(i.name), i); }
    const shared = new Map();
    for (const c of data.connections) shared.set(normName(c.name), (shared.get(normName(c.name)) || 0) + 1);
    let n = 0;
    for (const c of data.connections) {
      let pool = c.slug && bySlug.get(c.slug);
      if (!pool) { // use a name only where an address is missing and nobody else has that name
        if (!c.name || shared.get(normName(c.name)) !== 1) continue;
        pool = (byName.get(normName(c.name)) || []).filter((i) => !i.slug || !c.slug);
        if (new Set(pool.map((i) => i.slug)).size > 1) continue;
      }
      const on = local(c.connectedOn && c.connectedOn + 'T12:00');
      const ok = pool.filter((i) => !on || !i.sentAt || Core.dayKey(i.sentAt) <= Core.dayKey(on + DAY));
      if (!ok.length) continue;
      const best = ok.reduce((a, b) => ((b.sentAt || 0) > (a.sentAt || 0) ? b : a));
      if (best.incoming || best.manual) continue;
      if (best.status !== 'accepted') n++;
      best.status = 'accepted'; if (on) best.acceptedAt = on; best.acceptedInFile = true;
    }
    return n;
  }

  // ---- Which people belong to which job ----
  const fold = (s) => s.normalize('NFKD').replace(/[\u0300-\u036f]/g, '');
  const LETTER_END = /[\p{L}\p{N}]$/u, WORD_OVER = /^(?:['’]?s)?(?![\p{L}\p{N}])/iu, GAP = /[^\p{L}\p{N}]+(?:(?:and|the)[^\p{L}\p{N}]+)?/uy;
  /** Where these words end if they start at `at`, else -1. "T.C.S" matches "tcs". Written out because building a pattern per company is slow. */
  function wordsAt(text, at, w) {
    for (let n = 0; n < w.length; n++) {
      if (n) { GAP.lastIndex = at; const gap = GAP.exec(text); if (!gap) return -1; at += gap[0].length; }
      for (let i = 0; i < w[n].length; i++) { if (i && /['’.]/.test(text[at] || '')) at++; if (text[at++] !== w[n][i]) return -1; }
    }
    return at;
  }
  /** Finds a company's name in a message. It must start with a capital, so "target" isn't Target. */
  function mentions(w) {
    if (w.join('').length < 2) return () => false;
    const short = w.join('').length < 4;
    return (message) => {
      const text = fold(message), lower = text.toLowerCase(), first = [...w[0]][0];
      // Try only where a word starts with the right letter.
      for (let at = lower.indexOf(first); at >= 0; at = lower.indexOf(first, at + 1)) {
        if (LETTER_END.test(text.slice(Math.max(0, at - 2), at))) continue;
        const end = wordsAt(lower, at, w);
        if (end < 0) continue;
        const seen = text.slice(at, end);
        if (!WORD_OVER.test(text.slice(end, end + 4))) continue;
        if (short ? seen === seen.toUpperCase() : seen[0] === seen[0].toUpperCase()) return true;
      }
      return false;
    };
  }
  const HOW = { linked: 'Linked by you', company: 'Works there', message: 'Named in your message' }, RANK = { linked: 0, company: 1, message: 2 };
  /** Everyone you invited or linked, newest first, one entry per person. */
  function everyone(state) {
    const map = new Map();
    for (const i of Object.values(state.invites || {}).sort((a, b) => (b.sentAt || 0) - (a.sentAt || 0))) {
      const k = personKey(i), p = map.get(k);
      if (p) { p.invites.push(i); continue; }
      map.set(k, { key: k, name: i.name, slug: i.slug, url: i.url, invites: [i], company: state.companies?.[k] || '', linked: [] });
    }
    const names = new Map();
    for (const p of map.values()) push(names, normName(p.name), p);
    for (const l of Object.values(state.people || {})) {
      const same = names.get(normName(l.name)) || [];
      let p = map.get('s|' + l.slug) || (INTERNAL_ID.test(l.slug) && same.length === 1 ? same[0] : null);
      if (!p) map.set('s|' + l.slug, p = { key: 's|' + l.slug, name: l.name, slug: l.slug, url: l.url, invites: [], company: state.companies?.['s|' + l.slug] || '', linked: [], since: l.linkedAt });
      p.linked = l.jobKeys; p.linkSlug = l.slug;
    }
    return Shots.join(state, [...map.values()]).sort((a, b) => (b.invites[0]?.sentAt || b.since || 0) - (a.invites[0]?.sentAt || a.since || 0));
  }
  /** Returns { people, jobs: job key -> [{person, how}], of: person key -> [{job, how}] }. */
  function connect(state) {
    const people = everyone(state), known = new Map(), words = new Map(), jobs = new Map(), of = new Map(), cache = new Map();
    const put = (k, e) => push(known, k, e), initials = (w) => w.map((x) => x[0]).join('');
    for (const p of people) {
      if (p.company) { const w = companyWords(p.company); if (w.length) for (const k of new Set(['j ' + w.join(''), 'f ' + w[0], 'i ' + initials(w)])) put(k, { w, p }); }
      if (!p.stated && p.invites.length) {
        const t = fold(p.invites.map((i) => i.note).join(' \n ')).toLowerCase();
        const seen = [t, t.replace(/['’]/g, ''), t.replace(/\./g, ''), t.replace(/['’.]/g, '')].join(' ').match(/[\p{L}\p{N}]+/gu) || [];
        for (const x of new Set(seen.flatMap((x) => (x.endsWith('s') ? [x, x.slice(0, -1)] : [x])))) push(words, x, p);
      }
    }
    const forCompany = (name) => {
      if (cache.has(name)) return cache.get(name);
      const w = companyWords(name), out = [];
      if (w.length) {
        const near = new Set(['j ' + w.join(''), 'f ' + w[0], 'i ' + w.join(''), 'j ' + initials(w)].flatMap((k) => known.get(k) || []));
        for (const e of near) if (sameWords(w, e.w)) out.push([e.p, 'company']);
        // Every word must appear, so start from the one in the fewest messages.
        const few = w.map((x) => words.get(x) || []).reduce((a, b) => (a.length <= b.length ? a : b)), named = mentions(w);
        for (const p of few) if (p.invites.some((i) => named(i.note))) out.push([p, 'message']);
      }
      cache.set(name, out); return out;
    };
    const linked = new Map();
    for (const p of people) for (const k of p.linked) push(linked, k, p);
    for (const j of Object.values(state.jobs || {})) {
      const got = new Map((linked.get(j.key) || []).map((p) => [p, 'linked']));
      if (j.company) for (const [p, how] of forCompany(j.company)) if (!got.has(p) || RANK[how] < RANK[got.get(p)]) got.set(p, how);
      jobs.set(j.key, [...got].map(([person, how]) => ({ person, how })).sort((a, b) => RANK[a.how] - RANK[b.how]));
      for (const [p, how] of got) push(of, p.key, { job: j, how });
    }
    return { people, jobs, of };
  }

  root.People = { unzip, parseCsv, parseInvitations, parseConnections, sentAt, connectedOn, readHistory, importHistory, everyone, connect, HOW };
  if (typeof module !== 'undefined') module.exports = root.People;
})(globalThis);
