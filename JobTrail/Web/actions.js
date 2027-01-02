'use strict';
// Every change you can make. The Safari extension and the Mac app run the same code, so both always agree.
(function (root) {
  const Core = root.Core || require('./core.js'), People = root.People || require('./people.js'), Shots = root.Shots || require('./shots.js');
  const own = (o, k) => (o && Object.hasOwn(o, k) ? o[k] : null);
  const Actions = {
    ...Shots.changes,
    status: (s, m, now) => { const j = own(s.jobs, m.key); if (j) Core.applyStatus(j, m.status, now, true); },
    company: (s, m) => { const j = own(s.jobs, m.key); if (j) { j.company = Core.clean(m.company).slice(0, 200); j.companyEdited = true; } },
    linkedin: (s, m, now) => { const j = own(s.jobs, m.key); if (j) j.linkedin = m.on ? { at: now, url: null } : null; },
    jobNote: (s, m) => { const j = own(s.jobs, m.key); if (j) j.note = String(m.note).slice(0, 4000); },
    removeJob: (s, m) => Core.removeJob(s, m.key),
    person: (s, m, now) => Core.linkPerson(s, m.person, now),
    personCompany: (s, m) => { (s.companies ||= {})[m.person] = Core.clean(m.company).slice(0, 200); },
    invite: (s, m, now) => Core.recordInvite(s, { ...m.person, confirmed: true }, now)?.key,
    inviteNote: (s, m) => { const i = own(s.invites, m.key); if (i) { i.note = String(m.note).trim().slice(0, 1000); i.noteEdited = true; } },
    inviteStatus: (s, m, now) => Core.setInvite(s, m.key, m.status, now, true),
    removeInvites: (s, m) => { for (const k of m.keys) delete s.invites?.[k]; },
    savePost: (s, m, now) => Core.savePost(s, m.post, now),
    note: (s, m) => { const p = s.posts?.find((x) => x.id === m.id); if (p) p.note = String(m.note).slice(0, 2000); },
    removePost: (s, m) => { s.posts = (s.posts || []).filter((x) => x.id !== m.id); },
    chip: (s, m, now) => Core.saveChip(s, m.chip, now),
    removeChip: (s, m) => { s.chips = (s.chips || []).filter((x) => x.id !== m.id); },
    jd: (s, m, now) => Core.saveJd(s, m.key, m.text, now),
    found: (s, m, now) => { const j = own(s.jobs, m.key); if (j) (s.finds ||= {})[m.key] = { at: now, company: j.company, people: m.people, ...(m.reused && { reused: true }) }; },
    skip: (s, m) => { if (m.on) (s.skips ||= {})[m.slug] = true; else delete s.skips?.[m.slug]; },
    settings: (s, m) => { s.settings = { ...s.settings, ...m.settings }; delete s.settings.invitesOn; },
    sitePattern: (s, m) => { const x = own(s.sites, m.host); if (x) x.pattern = m.pattern; },
    removeSite: (s, m) => { delete s.sites?.[m.host]; },
    import: (s, m, now) => People.importHistory(s, m.data, now),
    putBack: (s, m) => { for (const k of ['jobs', 'people', 'invites', 'jds', 'finds']) if (m[k]) s[k] = { ...s[k], ...m[k] }; if (m.post) (s.posts ||= []).splice(m.at || 0, 0, m.post); if (m.chip) (s.chips ||= []).splice(m.at || 0, 0, m.chip); },
    restore: (s, m) => { for (const k of DATA) if (m.data[k] !== undefined) s[k] = m.data[k]; else delete s[k]; s.feedSince = null; },
  };
  const DATA = ['jobs', 'posts', 'feed', 'settings', 'sites', 'people', 'invites', 'companies', 'lastImport', 'jds', 'chips', 'finds', 'skips', 'shots', 'contacts', 'sectors'], LISTS = ['posts', 'chips'];
  const act = (state, m, now) => (Object.hasOwn(Actions, m?.type) ? Actions[m.type](state, m, now) : null);
  /** Two copies of the data, for example after reinstalling: keep everything, and `mine` wins where both have an entry. */
  function merge(mine, other) {
    const out = { ...mine };
    for (const k of DATA) {
      if (other[k] == null) continue;
      if (LISTS.includes(k)) { const have = new Set((mine[k] || []).map((p) => p.id)); out[k] = [...(mine[k] || []), ...other[k].filter((p) => !have.has(p.id))].sort((a, b) => b.savedAt - a.savedAt); }
      else out[k] = { ...other[k], ...mine[k] };
    }
    return out;
  }
  /** Checks a backup file and returns only the parts Job Trail uses. */
  function fromBackup(d) {
    const obj = (x) => !!x && typeof x === 'object' && !Array.isArray(x);
    if (!obj(d) || d.app !== 'job-trail' || !obj(d.jobs ?? {}) || !Array.isArray(d.posts ?? [])) throw new Error('That file isn’t a Job Trail backup.');
    const out = { jobs: {}, posts: [], feed: {}, settings: {}, sites: {} };
    for (const k of DATA) if (LISTS.includes(k) ? Array.isArray(d[k]) : obj(d[k])) out[k] = d[k];
    out.people = Object.fromEntries(Object.values(out.people || {}).filter((p) => obj(p) && Core.profileSlug(p.url) === p.slug && Array.isArray(p.jobKeys)).map((p) => [p.slug, p]));
    out.invites = Object.fromEntries(Object.entries(out.invites || {}).filter(([k, i]) => obj(i) && i.key === k && typeof i.name === 'string'));
    return out;
  }
  root.Actions = { act, merge, fromBackup, DATA, names: Object.keys(Actions) };
  if (typeof module !== 'undefined') module.exports = root.Actions;
})(globalThis);
