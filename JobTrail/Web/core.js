'use strict';
// Pure logic shared by the background script, the job-page script, the pages and the tests.
(function (root) {
  const DAY = 86400000;
  const DEFAULTS = { feedOn: true, feedLimitMin: 15, snoozeMin: 5, hopHours: 24 };
  const STATUSES = { seen: 'Not applied', company_site: 'Went to company site', applied: 'Applied' };

  const clean = (s) => String(s ?? '').replace(/\s+/g, ' ').trim();
  const url = (u) => { try { return new URL(u); } catch { return null; } };
  const onHost = (u, host) => !!u && /^https?:$/.test(u.protocol) && (u.hostname === host || u.hostname.endsWith('.' + host));

  /** Local calendar day, "2026-12-23". */
  function dayKey(ms) {
    const d = new Date(ms), p = (n) => String(n).padStart(2, '0');
    return `${d.getFullYear()}-${p(d.getMonth() + 1)}-${p(d.getDate())}`;
  }
  function duration(sec) {
    sec = Math.round(sec || 0);
    if (sec < 60) return `${sec}s`;
    const m = Math.floor(sec / 60);
    return m < 60 ? `${m}m ${sec % 60}s` : `${Math.floor(m / 60)}h ${m % 60}m`;
  }

  // ---- LinkedIn addresses ----
  const isLinkedIn = (u) => onHost(url(u), 'linkedin.com');
  function isFeed(u) {
    u = url(u);
    return onHost(u, 'linkedin.com') && /^\/(feed\/?)?$/.test(u.pathname);
  }
  /** A clean link if the address is one LinkedIn post, else null. */
  function postUrl(u) {
    u = url(clean(u));
    if (!onHost(u, 'linkedin.com')) return null;
    return /^\/(posts\/[^/]+|feed\/update\/urn:li:[^/]+|pulse\/[^/]+)\/?$/.test(decodeSafe(u.pathname)) ? u.origin + u.pathname.replace(/\/$/, '') : null;
  }
  /** The author and first words that LinkedIn puts in a post's own link, e.g. /posts/jane-doe_great-news-activity-7-x. */
  function postTitle(u) {
    const m = /\/posts\/([^/_]+)_(.*?)-?(?:activity|share|ugcPost)-\d+/.exec(decodeSafe(url(u)?.pathname || ''));
    if (!m) return '';
    const cap = (s) => s.charAt(0).toUpperCase() + s.slice(1);
    const author = m[1].split('-').filter((w) => w && !/\d/.test(w)).map(cap).join(' '), about = cap(m[2].replace(/-+/g, ' ').trim());
    return [author, about].filter(Boolean).join(': ');
  }
  function decodeSafe(s) { try { return decodeURIComponent(s); } catch { return s; } }
  function companySlug(u) {
    u = url(u);
    if (!onHost(u, 'linkedin.com')) return null;
    const m = /^\/(?:company|showcase|school)\/([^/]+)/.exec(u.pathname);
    return m ? decodeSafe(m[1]).toLowerCase() : null;
  }
  /** Profile id from linkedin.com/in/<id>. Invite Tracker matches on this exact form, so keep the two in step. */
  function profileSlug(u) {
    u = url(u);
    if (!onHost(u, 'linkedin.com')) return null;
    const m = /^\/in\/([^/]+)/.exec(u.pathname);
    const s = m && decodeSafe(m[1]).normalize('NFC').toLowerCase();
    return s && s !== 'me' ? s : null;
  }
  const slugFrom = (u) => profileSlug(/^https?:/i.test(clean(u)) ? clean(u) : 'https://' + clean(u));
  const linkedInTitle = (t) => clean(t).replace(/^\(\d+\+?\)\s*/, '').replace(/\s*\|\s*LinkedIn$/i, '').replace(/^LinkedIn$/i, '');

  // ---- Company matching ----
  const LEGAL = new Set(['pvt', 'private', 'ltd', 'limited', 'llp', 'llc', 'inc', 'incorporated', 'corp', 'corporation', 'co', 'company', 'plc', 'gmbh', 'the', 'and', 'p', 'l']);
  const ANONYMOUS = /^(company (name )?)?confidential\b|^hiring for\b|^client of\b|^leading (company|client|mnc)\b|^(a |an )?(mnc|startup|start-up)( company| client)?$/i;
  const words = (s) => clean(s).normalize('NFKD').replace(/[\u0300-\u036f]/g, '').toLowerCase().replace(/\([^)]*\)/g, ' ').replace(/['’.]/g, '').replace(/[^\p{L}\p{N}]+/gu, ' ').trim().split(' ').filter((w) => w && !LEGAL.has(w));
  const companyWords = (name) => (ANONYMOUS.test(clean(name)) ? [] : words(name));
  /** Same company? Exact, joined ("capgemini-india"), leading words, or initials ("tcs"). */
  function sameCompany(name, other) {
    return sameWords(companyWords(name), companyWords(other));
  }
  function sameWords(a, b) {
    if (!a.length || !b.length) return false;
    const ja = a.join(''), jb = b.join('');
    if (ja === jb) return true;
    const [s, l] = a.length <= b.length ? [a, b] : [b, a];
    if (s.join('').length >= 4 && s.every((w, i) => l[i] === w)) return true;
    return s.length === 1 && l.length >= 3 && s[0] === l.map((w) => w[0]).join('');
  }

  // ---- Job pages ----
  const ID_PARAMS = ['jk', 'vjk', 'jobid', 'job_id', 'job', 'id', 'jid', 'gh_jid', 'jl', 'joblistingid', 'reqid', 'requisitionid', 'positionid', 'currentjobid'];
  const siteFor = (sites, u) => { u = url(u); return Object.values(sites || {}).find((s) => onHost(u, s.host)) || null; };
  /** Turn one example job address into a pattern: "/jobs/senior-dev-1234" becomes "/jobs/*". */
  function patternFrom(u) {
    u = url(u);
    const parts = u.pathname.split('/').filter(Boolean);
    const path = parts.map((p, i) => (/\d/.test(p) || p.length > 24 || (i > 0 && i === parts.length - 1) ? '*' : p));
    let pat = '/' + path.join('/');
    const id = [...u.searchParams.keys()].find((k) => ID_PARAMS.includes(k.toLowerCase()));
    if (id) pat = u.pathname + `?${id}=*`;
    return pat;
  }
  function matchesPattern(pattern, u) {
    u = url(u);
    if (!pattern || !u) return false;
    const [path, query] = pattern.split('?');
    const re = new RegExp('^' + path.replace(/\/$/, '').replace(/[.+^${}()|[\]\\]/g, '\\$&').replace(/\*/g, '[^/]+') + '/?$');
    if (!re.test(u.pathname)) return false;
    return !query || !!u.searchParams.get(query.split('=')[0]);
  }
  const naukriId = (u) => { u = url(u); const m = onHost(u, 'naukri.com') && /^\/job-listings-(?:.*-)?(\d{6,})\/?$/.exec(u.pathname); return m ? m[1] : null; };
  function jobKey(u, site) {
    const n = naukriId(u);
    if (n) return 'naukri:' + n;
    u = url(u);
    if (!u) return null;
    const ids = [...u.searchParams].filter(([k, v]) => v && ID_PARAMS.includes(k.toLowerCase())).sort().map(([k, v]) => `${k}=${v}`).join('&');
    return `${site.host}:${u.pathname.replace(/\/$/, '')}${ids ? '?' + ids : ''}`;
  }

  // ---- State changes (each mutates the state it is given) ----
  const RANK = { seen: 0, company_site: 1, applied: 2 };
  function recordJob(state, info, seconds, now) {
    const jobs = (state.jobs ||= {});
    let j = jobs[info.key];
    if (!j) j = jobs[info.key] = { key: info.key, site: info.site, url: info.url, title: '', company: '', location: '', firstSeen: now, lastSeen: now, seconds: 0, visits: 0, status: 'seen', manual: false, linkedin: null };
    for (const f of ['title', 'location']) if (info[f]) j[f] = clean(info[f]).slice(0, 200);
    if (info.company && !j.companyEdited) j.company = clean(info.company).slice(0, 200);
    if (info.newVisit) j.visits++;
    j.seconds += Math.max(0, Math.min(Number(seconds) || 0, 60));
    j.lastSeen = now;
    if (info.status) applyStatus(j, info.status, now);
    return j;
  }
  /** Automatic detection only ever moves forward, and never overrides a choice made by hand. */
  function applyStatus(j, status, now, manual = false) {
    if (!(status in RANK)) return;
    if (!manual && (j.manual || RANK[status] <= RANK[j.status])) return;
    if (status === 'applied' && j.status !== 'applied') j.appliedAt = now;
    if (status !== 'applied') delete j.appliedAt;
    j.status = status;
    if (manual) j.manual = true;
  }
  /** Mark jobs read in the last `hours` whose company matches this LinkedIn page. */
  function recordCompanyVisit(state, pageUrl, title, now, hours = DEFAULTS.hopHours) {
    const slug = companySlug(pageUrl);
    if (!slug) return [];
    const name = linkedInTitle(title).split(/:| \| /)[0];
    const hit = [];
    for (const j of Object.values(state.jobs || {})) {
      if (j.linkedin || now - j.lastSeen > hours * 3600000) continue;
      if (sameCompany(j.company, slug.replace(/-/g, ' ')) || sameCompany(j.company, name)) {
        j.linkedin = { at: now, url: `https://www.linkedin.com/company/${encodeURIComponent(slug)}/` };
        hit.push(j.key);
      }
    }
    return hit;
  }
  /** Set which jobs a LinkedIn profile belongs to. No jobs left means the link is undone. */
  function linkPerson(state, p, now) {
    const slug = profileSlug(p.url);
    if (!slug) return null;
    const people = (state.people ||= {}), old = Object.hasOwn(people, slug) ? people[slug] : null;
    const jobKeys = [...new Set(p.jobKeys)].filter((k) => Object.hasOwn(state.jobs || {}, k));
    if (!jobKeys.length) { delete people[slug]; return null; }
    return (people[slug] = { slug, name: clean(p.name).slice(0, 200) || old?.name || slug, url: `https://www.linkedin.com/in/${encodeURIComponent(slug)}/`, jobKeys, linkedAt: old?.linkedAt || now });
  }
  const sameName = (a, b) => { const n = (s) => clean(s).normalize('NFKC').toLowerCase(); return !!a && !!b && n(a) === n(b); };
  const INVITE_STATUSES = { pending: 'Pending', accepted: 'Accepted', withdrawn: 'Withdrawn', unknown: 'Unknown' };
  const INTERNAL_ID = /^aco[a-z]a/; // LinkedIn sometimes shows this in place of a person's own address
  const normName = (s) => clean(s).normalize('NFKC').toLowerCase();
  const personKey = (p) => (p.slug ? `s|${p.slug}` : `n|${normName(p.name)}`);
  /** The latest invitation to this person. */
  const findInvite = (state, p) => {
    const list = Object.values(state.invites || {}).sort((a, b) => (b.sentAt || 0) - (a.sentAt || 0));
    return (p.slug && list.find((i) => i.slug === p.slug)) || list.find((i) => sameName(i.name, p.name) && (!i.slug || !p.slug)) || null;
  };
  function recordInvite(state, p, now) {
    const name = clean(p.name).slice(0, 200);
    if (!name) return null;
    const slug = p.slug ? clean(p.slug).slice(0, 200) : null, note = String(p.note || '').trim().slice(0, 1000);
    const invites = (state.invites ||= {});
    const old = findInvite(state, { slug, name });
    // The same invitation can be noticed twice, for example by a page and a frame inside it.
    if (old && old.status === 'pending' && now - old.sentAt < 600000) {
      old.note ||= note; old.confirmed ||= !!p.confirmed;
      if (slug && !old.slug) { old.slug = slug; old.url = profileUrl(slug); }
      return old;
    }
    // LinkedIn only lets you invite someone again once the earlier invitation is gone.
    if (old && (old.status === 'pending' || old.status === 'unknown')) old.status = 'withdrawn';
    const key = `${slug || old?.slug || 'name:' + name.toLowerCase()}@${now}`;
    return (invites[key] = { key, slug: slug || old?.slug || null, name, url: slug || old?.slug ? profileUrl(slug || old.slug) : null, note, sentAt: now, status: 'pending', confirmed: !!p.confirmed });
  }
  const profileUrl = (slug) => `https://www.linkedin.com/in/${encodeURIComponent(slug)}/`;
  function setInvite(state, key, status, now, manual = false) {
    const i = Object.hasOwn(state.invites || {}, key) ? state.invites[key] : null;
    if (!i || !(status in INVITE_STATUSES)) return;
    i.status = status;
    if (manual) i.manual = true;
    if (status === 'accepted') i.acceptedAt ||= now; else delete i.acceptedAt;
  }
  function invitesCsv(list) {
    const day = (t) => (t ? new Date(t).toISOString() : '');
    return table([['Name', 'Profile', 'Sent at', 'Message', 'Status', 'Acceptance seen at', 'Confirmed by LinkedIn'], ...list.map((i) => [i.name, i.url, day(i.sentAt), i.note, INVITE_STATUSES[i.status], day(i.acceptedAt), i.confirmed ? 'Yes' : 'No'])]);
  }
  function removeJob(state, key) {
    delete state.jobs?.[key]; delete state.jds?.[key]; delete state.finds?.[key];
    for (const [slug, p] of Object.entries(state.people || {})) {
      p.jobKeys = p.jobKeys.filter((k) => k !== key);
      if (!p.jobKeys.length) delete state.people[slug];
    }
  }
  function savePost(state, p, now) {
    const link = p.url ? postUrl(p.url) : null;
    if (!link && !clean(p.text)) return null;
    const posts = (state.posts ||= []);
    let old = link && posts.find((x) => x.url === link);
    if (!old) posts.unshift(old = { id: `${now}-${posts.length}`, url: link, title: '', text: '', note: '', savedAt: now });
    const title = clean(p.title) || old.title || postTitle(link || '');
    if (title) old.title = title.slice(0, 300);
    if (clean(p.text)) old.text = String(p.text).trim().slice(0, 5000);
    if (p.note !== undefined) old.note = String(p.note).trim().slice(0, 2000);
    return old;
  }

  /** Keeps a job's description. Returns false when there's nothing new, so nothing is written. */
  function saveJd(state, key, text, now) {
    text = tidy(text).slice(0, 40000);
    const old = state.jds?.[key];
    if (text.length < 80 || !Object.hasOwn(state.jobs || {}, key) || (old && (old.text === text || text.length < old.text.length * 0.8))) return false;
    (state.jds ||= {})[key] = { text, at: now };
    return true;
  }
  /** Keeps line breaks, unlike `clean`. */
  const tidy = (s) => String(s || '').replace(/\r/g, '').replace(/[^\S\n]+/g, ' ').replace(/ ?\n ?/g, '\n').replace(/\n{3,}/g, '\n\n').trim();
  /** A part of a job description you want to keep. It stays if the job is removed. */
  function saveChip(state, c, now) {
    const text = tidy(c.text).slice(0, 4000), job = Object.hasOwn(state.jobs || {}, c.job) ? state.jobs[c.job] : null;
    if (!text) return null;
    const chips = (state.chips ||= []), old = chips.find((x) => x.text === text);
    if (old) return old;
    const chip = { id: `${now}-${chips.length}`, text, job: job ? job.key : null, title: job?.title || '', company: job?.company || '', url: job?.url || null, savedAt: now };
    chips.unshift(chip);
    return chip;
  }

  // ---- Feed timer ----
  const feedDay = (state, now) => ((state.feed ||= {})[dayKey(now)] ||= { seconds: 0, extra: 0, stops: 0 });
  /** Count time since the last check. Gaps are capped so a sleeping Mac adds almost nothing. */
  function settleFeed(state, onFeed, now) {
    const since = state.feedSince;
    if (since && now > since) feedDay(state, since).seconds += Math.min((now - since) / 1000, 90);
    state.feedSince = onFeed ? now : null;
  }
  function feedStatus(state, now) {
    const s = { ...DEFAULTS, ...state.settings }, d = (state.feed || {})[dayKey(now)] || { seconds: 0, extra: 0, stops: 0 };
    const allowed = (s.feedLimitMin + d.extra) * 60;
    return { on: s.feedOn, used: d.seconds, allowed, left: Math.max(0, allowed - d.seconds), over: s.feedOn && d.seconds >= allowed, stops: d.stops, snoozeMin: s.snoozeMin, limitMin: s.feedLimitMin };
  }

  function table(rows) {
    // A leading = + - @ would run as a formula in a spreadsheet, so those cells get a quote mark.
    const cell = (v) => { v = String(v ?? ''); if (/^[=+\-@\t\r]/.test(v)) v = "'" + v; return `"${v.replace(/"/g, '""')}"`; };
    return '\ufeff' + rows.map((r) => r.map(cell).join(',')).join('\r\n');
  }
  function csv(jobs) {
    const day = (t) => (t ? new Date(t).toISOString() : '');
    const head = ['Job', 'Company', 'Location', 'Site', 'Seconds spent', 'Visits', 'Status', 'Applied at', 'LinkedIn company page visited at', 'First seen', 'Last seen', 'Link'];
    return table([head, ...jobs.map((j) => [j.title, j.company, j.location, j.site, Math.round(j.seconds), j.visits, STATUSES[j.status], day(j.appliedAt), day(j.linkedin?.at), day(j.firstSeen), day(j.lastSeen), j.url])]);
  }

  root.Core = { DAY, DEFAULTS, STATUSES, clean, dayKey, duration, companyWords, sameWords, INTERNAL_ID, normName, personKey, profileUrl, slugFrom, table, isLinkedIn, isFeed, postUrl, postTitle, companySlug, profileSlug, linkedInTitle, linkPerson, removeJob, sameName, INVITE_STATUSES, findInvite, recordInvite, setInvite, invitesCsv, sameCompany, siteFor, patternFrom, matchesPattern, naukriId, jobKey, recordJob, applyStatus, recordCompanyVisit, savePost, saveJd, saveChip, tidy, feedDay, settleFeed, feedStatus, csv };
  if (typeof module !== 'undefined') module.exports = root.Core;
})(globalThis);
