'use strict';
// People worth contacting about a job, worked out from ordinary web search results. LinkedIn itself is never opened or read.
(function (root) {
  const Core = root.Core || require('./core.js'), Shots = root.Shots || require('./shots.js');
  const { clean, companyWords, profileSlug, normName } = Core;
  const GROUPS = { senior: 'Senior management', hr: 'HR and recruiting' };
  const HR = /\b(talent|recruit\w*|hr|hrbp|human resources?|people (partner|operations|team|lead|manager|ops)|chief people|staffing|sourcer|hiring)\b/i;
  const SENIOR = /\b(ceo|cto|coo|cfo|cpo|cmo|cio|chief|co-?founder|founder|owner|partner|president|vp|svp|evp|avp|vice president|director|head|general manager|country manager|managing)\b/i;
  const PAST = /\b(former(ly)?|ex|previously|retired)\b[ -]/i;
  const FIELDS = [[/product/i, 'product'], [/data|analyt|machine learning|\b(ai|ml)\b/i, 'data'], [/design|\bu[xi]\b/i, 'design'], [/market|brand|growth|content|seo/i, 'marketing'], [/sales|business development|account (manager|exec)/i, 'sales'], [/financ|account|audit/i, 'finance'], [/\bhr\b|human resource|talent|recruit/i, 'human resources'], [/program|project|operation|supply|logistic/i, 'operations'], [/engineer|develop|software|devops|architect|\bqa\b|test|java|python/i, 'engineering']];

  const shortName = (c) => { let n = clean(c).replace(/\([^)]*\)/g, ' ').replace(/["“”]/g, ''), last; do { last = n; n = clean(n).replace(/[\s,.]+(pvt|private|ltd|limited|llp|llc|inc|incorporated|corp|corporation|plc|gmbh|co)\.?$/i, ''); } while (n !== last); return n; };
  /** The two searches for a job, or none when the company isn't named. */
  function queries(job) {
    if (!companyWords(job.company).length) return [];
    const at = `site:linkedin.com/in "${shortName(job.company)}"`, field = FIELDS.find(([re]) => re.test(job.title || ''))?.[1];
    return [`${at} (${field ? `"head of ${field}" OR "${field} director" OR "vp ${field}" OR ` : ''}CEO OR founder OR "vice president" OR "managing director")`, `${at} ("talent acquisition" OR recruiter OR "human resources" OR "HR manager")`];
  }
  const webSearch = (q) => 'https://www.google.com/search?q=' + encodeURIComponent(q);

  /** Search results ({title, url, snippet}) to people at this company, each once, in the order found. */
  function people(job, hits) {
    const words = companyWords(job.company), out = new Map();
    if (!words.length) return [];
    for (const hit of hits) {
      const slug = profileSlug(hit.url); // a country address such as in.linkedin.com is the same profile
      if (!slug || out.has(slug)) continue;
      const parts = clean(hit.title).replace(/\s*[|·-]\s*LinkedIn.*$/i, '').split(/\s+[-–—|]\s+/).map(clean).filter(Boolean), name = parts[0] || '';
      if (name.length < 3 || name.length > 60) continue;
      const snippet = clean(hit.snippet), said = [...parts.slice(1), snippet].join(' · ');
      if (!names(said, words)) continue;
      const line = parts.slice(1).filter((p) => !isCompany(p, words)).join(', ').replace(/(\.\.\.|…)$/, '').trim();
      // The title first. The snippet often describes other things, so use only its opening.
      const role = [line, snippet.split(/\s[·|]\s|\. /)[0]].find((t) => t && t.length < 140 && (HR.test(t) || SENIOR.test(t)));
      if (!role || PAST.test(role)) continue;
      out.set(slug, { slug, name, title: role.slice(0, 140), group: HR.test(role) ? 'hr' : 'senior' });
    }
    return [...out.values()];
  }
  const plain = (s) => ' ' + normName(s).normalize('NFKD').replace(/[\u0300-\u036f'’.]/g, '').replace(/[^\p{L}\p{N}]+/gu, ' ').trim() + ' ';
  const names = (text, words) => plain(text).includes(' ' + words.join(' ') + ' ');
  const isCompany = (text, words) => Core.sameWords(companyWords(text), words);

  /** Everyone found who you haven't invited or hidden, one entry each, newest job first. */
  function toConnect(state) {
    const invited = new Set(Object.values(state.invites || {}).filter((i) => i.status !== 'withdrawn').flatMap((i) => [i.slug, 'n:' + normName(i.name)])), out = new Map();
    for (const p of Shots.people(state)) if (p.relation) { if (p.slug) invited.add(p.slug); invited.add('n:' + normName(p.name)); }
    const jobs = Object.values(state.jobs || {}).filter((j) => state.finds?.[j.key]).sort((a, b) => (b.status === 'applied') - (a.status === 'applied') || b.lastSeen - a.lastSeen);
    for (const job of jobs) for (const p of state.finds[job.key].people) {
      if (state.skips?.[p.slug] || invited.has(p.slug) || invited.has('n:' + normName(p.name))) continue;
      if (out.has(p.slug)) out.get(p.slug).jobs.push(job); else out.set(p.slug, { ...p, company: job.company, jobs: [job] });
    }
    return [...out.values()];
  }
  /** A search for the same company in the last 30 days can be used again. */
  function known(state, job, now) {
    return Object.values(state.finds || {}).find((f) => now - f.at < 30 * Core.DAY && f.people.length && Core.sameCompany(f.company, job.company)) || null;
  }
  /** Jobs to search for without being asked: applied to in the last two weeks, at most `max` searches a day. */
  function due(state, now, max = 10) {
    const today = Object.values(state.finds || {}).filter((f) => !f.reused && Core.dayKey(f.at) === Core.dayKey(now)).length;
    return Object.values(state.jobs || {}).filter((j) => j.status === 'applied' && now - (j.appliedAt || 0) < 14 * Core.DAY && !state.finds?.[j.key] && queries(j).length).slice(0, Math.max(0, max - today));
  }
  /** Naukri and LinkedIn side by side: one entry per company with its jobs and everyone there you could contact or invited.
      `links` is People.connect(state). People who match no job come back in `others`. */
  function companies(state, links) {
    const groups = new Map(), of = new Map(), placed = new Set();
    for (const job of Object.values(state.jobs || {}).sort((a, b) => b.lastSeen - a.lastSeen)) {
      const words = companyWords(job.company), key = words.length ? 'c|' + words.join('') : 'j|' + job.key; // an unnamed company can't be shared
      let g = groups.get(key);
      if (!g) groups.set(key, g = { key, name: words.length ? job.company : '', jobs: [], people: new Map(), last: 0 });
      g.jobs.push(job); g.last = Math.max(g.last, job.lastSeen); of.set(job.key, g);
      for (const { person: p } of links.jobs.get(job.key) || []) {
        placed.add(p.key); g.last = Math.max(g.last, p.invites[0]?.sentAt || 0);
        g.people.set(p.key, { key: p.key, slug: p.linkSlug || p.slug, name: p.name, title: p.headline || '', status: p.status || 'linked', person: p });
      }
    }
    for (const p of toConnect(state)) for (const job of p.jobs) {
      const g = of.get(job.key), known = g.people.get('s|' + p.slug);
      if (known) known.title ||= p.title; else g.people.set('s|' + p.slug, { key: 's|' + p.slug, slug: p.slug, name: p.name, title: p.title, group: p.group, status: 'connect' });
    }
    // A title found earlier still helps once you've invited the person.
    for (const [key, f] of Object.entries(state.finds || {})) for (const p of f.people) { const e = of.get(key)?.people.get('s|' + p.slug); if (e) e.title ||= p.title; }
    const ORDER = ['connect', 'accepted', 'pending', 'unknown', 'connected', 'invited', 'linked', 'withdrawn'];
    return {
      groups: [...groups.values()].map((g) => ({ ...g, people: [...g.people.values()].sort((a, b) => ORDER.indexOf(a.status) - ORDER.indexOf(b.status)) })).sort((a, b) => b.last - a.last),
      others: links.people.filter((p) => !placed.has(p.key)),
    };
  }
  root.Find = { companies, GROUPS, queries, webSearch, people, toConnect, known, due, shortName };
  if (typeof module !== 'undefined') module.exports = root.Find;
})(globalThis);
