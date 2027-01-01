'use strict';
const test = require('node:test'), assert = require('node:assert/strict');
const Core = require('../Web/core.js'); require('../Web/people.js'); const Find = require('../Web/find.js'), Actions = require('../Web/actions.js');
const hit = (title, url, snippet = '') => ({ title, url, snippet });
const job = { key: 'a', title: 'Senior Product Manager', company: 'Example Payments Pvt. Ltd.', status: 'applied', appliedAt: 1000, lastSeen: 1000 };

test('searches name the company and the roles', () => {
  const [senior, hr] = Find.queries(job);
  assert.ok(senior.startsWith('site:linkedin.com/in "Example Payments" ("head of product" OR')); assert.match(hr, /talent acquisition/);
  assert.deepEqual(Find.queries({ company: 'Confidential' }), []); assert.deepEqual(Find.queries({ company: '' }), []);
});
test('only senior managers and HR at this company are kept', () => {
  const got = Find.people(job, [
    hit('Asha Rao - Head of Product - Example Payments | LinkedIn', 'https://in.linkedin.com/in/asha-rao?trk=x'),
    hit('Asha Rao - Head of Product - Example Payments | LinkedIn', 'https://www.linkedin.com/in/asha-rao'),
    hit('Dev Kumar – Talent Acquisition Lead – Example Payments', 'https://www.linkedin.com/in/dev-k'),
    hit('Mira Sen - Example Payments | LinkedIn', 'https://www.linkedin.com/in/mira', 'HR Business Partner at Example Payments · Experience: Example Payments · Pune'),
    hit('Tom Old - Former Director - Example Payments', 'https://www.linkedin.com/in/tom-old'),
    hit('Sam Dev - Software Engineer - Example Payments', 'https://www.linkedin.com/in/sam'),
    hit('Else Where - CEO - Another Firm', 'https://www.linkedin.com/in/else', 'Founder of Another Firm'),
    hit('Example Payments: Jobs', 'https://www.linkedin.com/company/example-payments'), hit('Bad', 'javascript:alert(1)'),
  ]);
  assert.deepEqual(got.map((p) => [p.slug, p.group, p.title]), [['asha-rao', 'senior', 'Head of Product'], ['dev-k', 'hr', 'Talent Acquisition Lead'], ['mira', 'hr', 'HR Business Partner at Example Payments']]);
});
test('the list leaves out people invited or hidden, and joins jobs at one company', () => {
  const s = { jobs: { a: job, b: { ...job, key: 'b', status: 'seen' } } }, p = [{ slug: 'x', name: 'X One', title: 'CEO', group: 'senior' }, { slug: 'y', name: 'Y Two', title: 'HR', group: 'hr' }, { slug: 'z', name: 'Z Three', title: 'HR', group: 'hr' }];
  for (const key of ['a', 'b']) Actions.act(s, { type: 'found', key, people: p }, 2000);
  Actions.act(s, { type: 'invite', person: { slug: 'x', name: 'X One' } }, 3000); Actions.act(s, { type: 'skip', slug: 'y', on: true }, 3000);
  const l = Find.toConnect(s); assert.deepEqual(l.map((x) => x.slug), ['z']); assert.equal(l[0].jobs.length, 2);
  Actions.act(s, { type: 'skip', slug: 'y', on: false }, 1); assert.equal(Find.toConnect(s).length, 2);
  assert.ok(Find.known(s, { company: 'Example Payments' }, 3000)); assert.equal(Find.known(s, { company: 'Example Payments' }, 2000 + 31 * Core.DAY), null);
});
test('automatic searches: applied jobs only, once each, a few a day', () => {
  const now = 20 * Core.DAY, jobs = {}; for (let i = 0; i < 15; i++) jobs[i] = { ...job, key: '' + i, appliedAt: now - Core.DAY };
  jobs.old = { ...job, key: 'old', appliedAt: now - 15 * Core.DAY }; jobs.seen = { ...job, key: 'seen', status: 'seen' };
  const s = { jobs, finds: { 0: { at: now, people: [], company: 'E' } } }; const d = Find.due(s, now); assert.equal(d.length, 9); assert.ok(!d.some((j) => ['0', 'old', 'seen'].includes(j.key)));
});
test('job descriptions and chips', () => {
  const s = { jobs: { a: job } }, jd = 'About the role\n\nYou will own   payments.\r\n' + 'Work with teams. '.repeat(10);
  assert.ok(Core.saveJd(s, 'a', jd, 1)); assert.match(s.jds.a.text, /^About the role\n\nYou will own payments\.\nWork/); assert.equal(Core.saveJd(s, 'a', jd, 2), false); assert.equal(Core.saveJd(s, 'a', 'short', 2), false); assert.equal(Core.saveJd(s, 'none', jd, 2), false);
  const c = Actions.act(s, { type: 'chip', chip: { text: ' own payments. ', job: 'a' } }, 5); assert.equal(c.text, 'own payments.'); assert.equal(c.company, job.company); Actions.act(s, { type: 'chip', chip: { text: 'own payments.', job: 'a' } }, 6); assert.equal(s.chips.length, 1);
  const undo = { jobs: { a: s.jobs.a }, jds: { a: s.jds.a } }; Actions.act(s, { type: 'removeJob', key: 'a' }, 7); assert.ok(!s.jds.a); assert.equal(s.chips.length, 1); Actions.act(s, { type: 'putBack', ...undo }, 8); assert.ok(s.jds.a && s.jobs.a);
  const back = Actions.fromBackup(JSON.parse(JSON.stringify({ app: 'job-trail', ...s }))); assert.equal(back.chips.length, 1); assert.ok(back.jds.a); assert.equal(Actions.merge({ chips: [] }, s).chips.length, 1);
});
test('jobs and people meet under one company', () => {
  const People = require('../Web/people.js'), D = Core.DAY, J = (key, o) => ({ key, title: key, company: 'Example Payments', lastSeen: 5 * D, status: 'seen', ...o }), I = (slug, note, status = 'pending') => ({ key: slug + '@1', slug, name: slug.toUpperCase(), note, sentAt: 6 * D, status });
  const s = { jobs: { a: J('a'), b: J('b', { company: 'Example Payments Pvt Ltd' }), c: J('c', { company: '', lastSeen: 9 * D }), d: J('d', { company: '' }) }, invites: { 1: I('ann', 'I saw the role at Example Payments'), 2: I('bob', 'Hello') },
    finds: { a: { at: 1, company: 'Example Payments', people: [{ slug: 'ann', name: 'ANN', title: 'Head of Product', group: 'senior' }, { slug: 'zed', name: 'Zed', title: 'Recruiter', group: 'hr' }] } } };
  const { groups, others } = Find.companies(s, People.connect(s));
  assert.deepEqual(groups.map((g) => [g.name, g.jobs.map((j) => j.key)]), [['', ['c']], ['Example Payments', ['a', 'b']], ['', ['d']]]);
  assert.deepEqual(groups[1].people.map((p) => [p.name, p.title, p.status]), [['Zed', 'Recruiter', 'connect'], ['ANN', 'Head of Product', 'pending']]); assert.deepEqual(others.map((p) => p.name), ['BOB']);
  const big = { jobs: {}, invites: {} }; for (let i = 0; i < 1500; i++) big.jobs[i] = J('' + i, { company: `Company${i % 900} Labs` }); for (let i = 0; i < 5000; i++) big.invites[i] = { ...I('p' + i, `Saw Company${i % 900} Labs`), key: 'p' + i };
  const links = People.connect(big), t = Date.now(); assert.equal(Find.companies(big, links).groups.length, 900); assert.ok(Date.now() - t < 1000, `${Date.now() - t} ms`);
});
