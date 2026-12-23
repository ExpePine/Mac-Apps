'use strict';
const test = require('node:test'), assert = require('node:assert/strict'), zlib = require('node:zlib');
const C = require('../Web/core.js'), P = require('../Web/people.js');
const H = 'From,To,Sent At,Message,Direction,inviterProfileUrl,inviteeProfileUrl\n';
const U = (s) => (s ? `https://www.linkedin.com/in/${s}` : 'https://www.linkedin.com/in');
const out = (to, at, msg = '', slug = '') => `Me,"${to}","${at}","${msg.replace(/"/g, '""')}",OUTGOING,${U('me')},${U(slug)}\n`;
const inc = (from, at, slug) => `${from},Me,"${at}",,INCOMING,${U(slug)},${U('me')}\n`;
const NOTES = 'Notes:\n"When exporting, you may notice, ""see"" help."\n\n', NEW = NOTES + 'First Name,Last Name,URL,Connected On\n', OLD = NOTES + 'First Name,Last Name,URL,Email Address,Company,Position,Connected On\n';
function zip(files) { // small writer: one stored entry, the rest deflated
  const parts = [], dir = []; let at = 0;
  Object.entries(files).forEach(([name, text], n) => {
    const raw = Buffer.from(text), body = n ? zlib.deflateRawSync(raw) : raw, nm = Buffer.from(name), l = Buffer.alloc(30), c = Buffer.alloc(46);
    l.writeUInt32LE(0x04034b50, 0); l.writeUInt16LE(nm.length, 26); c.writeUInt32LE(0x02014b50, 0); c.writeUInt16LE(n ? 8 : 0, 10); c.writeUInt32LE(body.length, 20); c.writeUInt32LE(raw.length, 24); c.writeUInt16LE(nm.length, 28); c.writeUInt32LE(at, 42);
    parts.push(l, nm, body); dir.push(c, nm); at += 30 + nm.length + body.length;
  });
  const d = Buffer.concat(dir), e = Buffer.alloc(22); e.writeUInt32LE(0x06054b50, 0); e.writeUInt16LE(Object.keys(files).length, 10); e.writeUInt32LE(d.length, 12); e.writeUInt32LE(at, 16);
  return new File([Buffer.concat([...parts, d, e])], 'export.zip');
}
const files = (inv, con) => [inv != null && new File([inv], 'Invitations.csv'), con != null && new File([con], 'Connections.csv')].filter(Boolean);
const run = async (inv, con, s = {}) => { const r = P.importHistory(s, await P.readHistory(files(inv, con)), 1); return { s, r, l: Object.values(s.invites) }; };
const st = (l) => Object.fromEntries(l.map((i) => [i.name, i.status]));

test('LinkedIn zip: names, quotes, notes, acceptances', async () => {
  const z = zip({ 'x/messages.csv': 'junk', 'x/Invitations.csv': '\ufeff' + H + out('Ann Lee, PhD', '9/16/26, 12:19 PM', 'Hi "Ann",\nlet\'s connect', 'ann') + out('Bob', '9/17/26, 9:00\u202fAM', '', 'bob') + inc('Cy', '9/1/26, 1:00 PM', 'cy'), 'x/Connections.csv': NEW + `Ann,Lee,${U('ann')},18 Sep 2026\nCy,X,${U('cy')},02 Sep 2026\n` });
  const s = {}; const r = P.importHistory(s, await P.readHistory([z]), 1), l = Object.values(s.invites), a = l.find((i) => i.slug === 'ann');
  assert.equal(l.length, 2); assert.equal(r.accepted, 1);
  assert.deepEqual([a.name, a.status, a.note, a.sentAt, C.dayKey(a.acceptedAt)], ['Ann Lee, PhD', 'accepted', 'Hi "Ann",\nlet\'s connect', new Date(2026, 8, 16, 12, 19).getTime(), '2026-09-18']);
  assert.equal(l.find((i) => i.slug === 'bob').status, 'pending');
  await assert.rejects(P.readHistory([new File(['nope'], 'x.zip')]), /couldn’t be opened/); await assert.rejects(P.readHistory([zip({ 'a.csv': 'x' })]), /No Invitations/); await assert.rejects(P.readHistory(files('a,b\n1,2', null)), /columns/);
});
test('dates', () => { assert.equal(P.sentAt('1/2/26, 12:05 AM'), '2026-01-02T00:05'); assert.equal(P.sentAt('1/2/26, 12:05 PM'), '2026-01-02T12:05'); assert.equal(P.sentAt('13/2/26, 1:05 PM'), null); assert.equal(P.connectedOn('31 Feb 2026'), null); });
test('names only stand in for a missing address', async () => {
  const inv = H + out('Una Q', '1/2/26, 1:00 PM') + out('Dup D', '1/2/26, 1:00 PM') + out('Raj S', '1/2/26, 1:00 PM', '', 'raj-1');
  const { l } = await run(inv, NEW + `Una,Q,${U('una')},03 Jan 2026\nDup,D,${U('d1')},03 Jan 2026\nDup,D,${U('d2')},04 Jan 2026\nRaj,S,${U('raj-2')},03 Jan 2026\n`);
  assert.deepEqual(st(l), { 'Una Q': 'accepted', 'Dup D': 'pending', 'Raj S': 'pending' });
});
test('repeats, older connections and people who invited you', async () => {
  const { l } = await run(H + out('A', '1/2/26, 1:00 PM', 'one', 'a') + out('A', '3/2/26, 1:00 PM', 'two', 'a') + out('B', '5/2/26, 1:00 PM', '', 'b') + out('E', '1/2/26, 1:00 PM', '', 'e') + inc('E', '2/2/26, 1:00 PM', 'e'), NEW + `A,,${U('a')},03 Mar 2026\nB,,${U('b')},01 Jan 2020\nE,,${U('e')},03 Feb 2026\n`);
  assert.deepEqual(l.filter((i) => i.status === 'accepted').map((i) => i.note), ['two']);
});
test('importing again adds nothing; newer files keep older rows', async () => {
  const one = H + out('A', '1/2/26, 1:00 PM', 'hi', 'a') + out('B', '6/2/26, 1:00 PM', '', 'b'), a = await run(one, NEW);
  assert.equal((await run(one, NEW, a.s)).r.added, 0);
  const b = await run(H + out('B', '6/2/26, 1:00 PM', '', 'b-new') + out('C', '7/2/26, 1:00 PM', '', 'c'), NEW + `B,,${U('b-new')},03 Jun 2026\n`, a.s);
  assert.equal(b.l.length, 3); assert.equal(st(b.l).B, 'accepted');
  assert.equal((await run(H + out('A B', '1/2/26, 1:00 PM', '', 'x') + out('A B', '1/2/26, 1:00 PM', '', 'y'), NEW)).l.length, 2);
});
test('an invitation recorded live is not counted twice', async () => {
  const s = {}, t = new Date(2026, 8, 16, 18).getTime();
  C.recordInvite(s, { name: 'Ann', slug: 'ann', note: '', confirmed: false }, t); C.recordInvite(s, { name: 'Bob K', slug: null, note: 'yo', confirmed: true }, t); C.recordInvite(s, { name: 'Dee', slug: 'dee', confirmed: true }, t);
  C.setInvite(s, Object.keys(s.invites).find((k) => k.startsWith('dee')), 'withdrawn', t, true);
  const { l, r } = await run(H + out('Ann', '9/16/26, 12:30 PM', 'Hello', 'ann') + out('Bob K', '9/16/26, 12:31 PM', '', 'bob') + out('Dee', '9/16/26, 12:31 PM', '', 'dee'), NEW + `Bob,K,${U('bob')},17 Sep 2026\nDee,,${U('dee')},17 Sep 2026\n`, s);
  assert.equal(l.length, 3); assert.equal(r.added, 0); assert.deepEqual(st(l), { Ann: 'pending', 'Bob K': 'accepted', Dee: 'withdrawn' });
  assert.deepEqual([l[0].note, l[0].confirmed, l[1].note, l[1].slug], ['Hello', true, 'yo', 'bob']);
  C.recordInvite(s, { name: 'Ann', slug: 'ann', confirmed: true }, t + 40 * C.DAY); const ann = Object.values(s.invites).filter((i) => i.slug === 'ann'); assert.deepEqual(ann.map((i) => i.status), ['withdrawn', 'pending']);
});
test('without Connections.csv, acceptances are unknown until it arrives', async () => {
  const a = await run(H + out('A', '1/2/26, 1:00 PM', '', 'a') + out('B', '1/2/26, 1:00 PM', '', 'b'), null); assert.deepEqual(st(a.l), { A: 'unknown', B: 'unknown' });
  const b = await run(null, NEW + `A,,${U('a')},03 Jan 2026\n`, a.s); assert.deepEqual(st(b.l), { A: 'accepted', B: 'pending' });
});
test('Invite Tracker history file', async () => {
  const json = { version: 1, invitations: [{ direction: 'OUTGOING', name: 'Ann', slug: 'ann', sentAt: '2026-09-16T12:19', message: 'Hi' }], connections: [{ name: 'Ann', slug: 'ann', connectedOn: '2026-09-18' }], imports: [{ connections: true }], companies: { 's|ann': 'Acme' } };
  const s = {}; P.importHistory(s, await P.readHistory([{ name: 'history.json', json }]), 1); assert.equal(Object.values(s.invites)[0].status, 'accepted'); assert.equal(s.companies['s|ann'], 'Acme');
});
test('people joined to jobs', async () => {
  const { s } = await run(H + out('Ann', '9/16/26, 1:00 PM', 'Saw the role at Infosys, keen', 'ann') + out('Bob', '9/16/26, 1:00 PM', 'my target is a new job', 'bob') + out('Cat', '9/16/26, 1:00 PM', 'Hi', 'cat') + out('Dev', '9/16/26, 1:00 PM', '', 'dev'), OLD + `Cat,,${U('cat')},,Tata Consultancy Services,Dev,17 Sep 2026\n`);
  s.jobs = { i: { key: 'i', company: 'Infosys Limited' }, t: { key: 't', company: 'Target' }, c: { key: 'c', company: 'TCS' } }; C.linkPerson(s, { url: U('dev'), name: 'Dev', jobKeys: ['t'] }, 1); C.linkPerson(s, { url: U('new'), name: 'New Person', jobKeys: ['t'] }, 1);
  const c = P.connect(s), who = (k) => c.jobs.get(k).map((x) => x.person.name + ':' + x.how);
  assert.deepEqual([who('i'), who('t'), who('c')], [['Ann:message'], ['Dev:linked', 'New Person:linked'], ['Cat:company']]); assert.equal(c.people.length, 5); assert.equal(c.of.get('s|ann')[0].job.key, 'i');
});
test('fast with 5,000 invitations and 1,500 jobs', () => {
  const s = { invites: {}, jobs: {} }; for (let i = 0; i < 5000; i++) s.invites[i] = { key: '' + i, name: 'P' + i, slug: 'p' + i, sentAt: i, note: `Hi, I saw the opening at Company${i % 900} Labs and would love to connect about the role`, status: 'pending' };
  for (let i = 0; i < 1500; i++) s.jobs[i] = { key: '' + i, company: `Company${i} Labs Pvt Ltd` };
  const t = Date.now(), c = P.connect(s); assert(c.jobs.get('5').length >= 5); assert(Date.now() - t < 1500, `${Date.now() - t} ms`); console.log('# connect took', Date.now() - t, 'ms');
});
