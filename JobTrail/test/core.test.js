'use strict';
const test = require('node:test'), assert = require('node:assert');
const C = require('../Web/core.js');
const T = new Date(2026, 11, 23, 12).getTime();
test('feed addresses', () => {
  for (const u of ['https://www.linkedin.com/feed/', 'https://www.linkedin.com/', 'https://www.linkedin.com/feed/?x=1']) assert(C.isFeed(u), u);
  for (const u of ['https://www.linkedin.com/feed/update/urn:li:activity:1/', 'https://www.linkedin.com/company/x/', 'https://evil-linkedin.com/feed/', 'x', '']) assert(!C.isFeed(u), u);
});
test('post links', () => {
  assert.equal(C.postUrl('https://www.linkedin.com/posts/a-b_c-activity-12-xy?utm_source=share'), 'https://www.linkedin.com/posts/a-b_c-activity-12-xy');
  assert(C.postUrl('https://www.linkedin.com/feed/update/urn%3Ali%3Aactivity%3A12/'));
  assert.equal(C.postUrl('https://www.linkedin.com/feed/'), null);
  assert.equal(C.postUrl('javascript:alert(1)'), null);
});
test('company matching', () => {
  const yes = [['Tata Consultancy Services (TCS)', 'tata consultancy services'], ['Tata Consultancy Services', 'tcs'], ['Infosys Limited', 'infosys'], ['Capgemini Technology Services India Limited', 'capgemini'], ["Byju's", 'byjus'], ['Zoho Corp', 'zoho'], ['Larsen & Toubro', 'larsen toubro']];
  const no = [['Tata Motors', 'tata consultancy services'], ['Infosys', 'wipro'], ['Confidential', 'confidential'], ['', 'infosys'], ['Pvt Ltd', 'private limited'], ['HCL', 'hdfc']];
  for (const [a, b] of yes) assert(C.sameCompany(a, b), a + ' / ' + b);
  for (const [a, b] of no) assert(!C.sameCompany(a, b), a + ' / ' + b);
});
test('job addresses', () => {
  const u = 'https://www.naukri.com/job-listings-java-developer-infosys-pune-3-to-5-years-231226501234?src=x';
  assert.equal(C.jobKey(u), 'naukri:231226501234');
  assert.equal(C.naukriId('https://www.naukri.com/java-jobs'), null);
  const p = C.patternFrom('https://in.indeed.com/viewjob?jk=abc123&from=serp');
  assert.equal(p, '/viewjob?jk=*');
  assert(C.matchesPattern(p, 'https://in.indeed.com/viewjob?jk=zzz')); assert(!C.matchesPattern(p, 'https://in.indeed.com/viewjob'));
  const g = C.patternFrom('https://x.com/jobs/senior-dev-1234'); assert.equal(g, '/jobs/*');
  assert(C.matchesPattern(g, 'https://x.com/jobs/other')); assert(!C.matchesPattern(g, 'https://x.com/jobs')); assert(!C.matchesPattern(g, 'https://x.com/jobs/a/b'));
  assert.equal(C.jobKey('https://x.com/j?utm=1&jobId=7', { host: 'x.com' }), 'x.com:/j?jobId=7');
});
test('status only moves forward unless set by hand', () => {
  const s = {}, info = { key: 'a', site: 'N', url: 'https://x', company: 'Infosys' };
  const j = C.recordJob(s, { ...info, newVisit: true, status: 'applied' }, 5, T);
  C.applyStatus(j, 'company_site', T); assert.equal(j.status, 'applied');
  C.applyStatus(j, 'seen', T, true); C.applyStatus(j, 'applied', T); assert.equal(j.status, 'seen'); assert.equal(j.appliedAt, undefined);
  C.recordJob(s, info, 9999, T); assert.equal(j.seconds, 65); assert.equal(j.visits, 1);
});
test('LinkedIn visit within 24 hours links to the job', () => {
  const s = {}; C.recordJob(s, { key: 'a', site: 'N', url: 'u', company: 'Infosys' }, 1, T);
  assert.deepEqual(C.recordCompanyVisit(s, 'https://www.linkedin.com/company/wipro/', 'Wipro | LinkedIn', T), []);
  assert.deepEqual(C.recordCompanyVisit(s, 'https://www.linkedin.com/company/infosys/', '', T + 25 * 3600e3), []);
  assert.deepEqual(C.recordCompanyVisit(s, 'https://www.linkedin.com/company/1283/', '(2) Infosys: Overview | LinkedIn', T + 1), ['a']);
});
test('people linked to jobs', () => {
  assert.equal(C.profileSlug('https://in.linkedin.com/in/Jos%C3%A9-Diaz/?x=1'), 'jos\u00e9-diaz'); assert.equal(C.profileSlug('https://www.linkedin.com/in/jose%CC%81/details/skills/'), 'jos\u00e9');
  for (const u of ['https://www.linkedin.com/company/x/', 'https://www.linkedin.com/in/', 'https://www.linkedin.com/in/me/', 'https://x.com/in/a']) assert.equal(C.profileSlug(u), null);
  const s = { jobs: { a: {}, b: {} } }, url = 'https://www.linkedin.com/in/Asha/?m=1';
  C.linkPerson(s, { url, name: 'Asha R', jobKeys: ['a', 'b', 'gone'] }, T);
  assert.deepEqual(s.people, { asha: { slug: 'asha', name: 'Asha R', url: 'https://www.linkedin.com/in/asha/', jobKeys: ['a', 'b'], linkedAt: T } });
  C.removeJob(s, 'a'); assert.deepEqual(s.people.asha.jobKeys, ['b']);
  C.linkPerson(s, { url, jobKeys: [] }, T); assert.deepEqual(s.people, {});
});
test('invitations', () => {
  const s = {}, r = (p, t) => C.recordInvite(s, p, t);
  r({ name: 'Asha R', slug: null, note: 'Hello', confirmed: false }, T); r({ name: 'asha r', slug: 'asha-r', confirmed: true }, T + 5000);
  let l = Object.values(s.invites); assert.equal(l.length, 1); assert.deepEqual([l[0].note, l[0].slug, l[0].confirmed, l[0].sentAt], ['Hello', 'asha-r', true, T]);
  r({ name: 'Asha R', slug: 'asha-other', confirmed: true }, T); assert.equal(Object.keys(s.invites).length, 2); // same name, different person
  const k = l[0].key; assert(k); C.setInvite(s, k, 'accepted', T + 9); assert.equal(s.invites[k].acceptedAt, T + 9); C.setInvite(s, k, 'withdrawn', T); assert.equal(s.invites[k].acceptedAt, undefined);
  C.setInvite(s, 'nope', 'accepted', T); assert.equal(r({ name: ' ' }, T), null);
  assert(C.invitesCsv(Object.values(s.invites)).includes('"Hello"'));
});
test('feed timer', () => {
  const s = {}; C.settleFeed(s, true, T); C.settleFeed(s, true, T + 60e3); C.settleFeed(s, true, T + 3600e3);
  assert.equal(C.feedStatus(s, T).used, 150); // 60s, then a long sleep capped at 90s
  C.settleFeed(s, false, T + 3610e3); C.settleFeed(s, false, T + 3700e3); assert.equal(C.feedStatus(s, T).used, 160);
  C.feedDay(s, T).seconds = 900; assert(C.feedStatus(s, T).over); C.feedDay(s, T).extra = 5; assert(!C.feedStatus(s, T).over);
});
test('CSV neutralises formulas', () => assert(C.csv([{ title: '=1+1', company: 'a"b', seconds: 1, status: 'seen' }]).includes(`"'=1+1","a""b"`)));
