'use strict';
const test = require('node:test'), assert = require('node:assert/strict');
const Core = require('../Web/core.js'), Shots = require('../Web/shots.js'), People = require('../Web/people.js'), Find = require('../Web/find.js'), Actions = require('../Web/actions.js');
// Layouts are made up, not taken from real LinkedIn pages. Most come from LinkLog's own tests.
const L = (t, x, y, h = 0.015) => [t, x, y, 0.2, h], D = Core.DAY, NOW = Date.parse('2026-12-30T10:00');
const shot = (id, url, lines, o = {}) => Shots.parse({ id, at: NOW, url, title: '', width: 1440, height: 900, file: id + '.jpg', lines, ...o }, o.settings);
const FEED = [L('Profile viewers', 0.12, 0.20), L('LinkedIn News', 0.72, 0.18), L('Ana Example • 1st', 0.36, 0.15), L('Head of Testing at Sample Ltd', 0.36, 0.17), L('2d • Edited •', 0.36, 0.19), L('We shipped the new release.', 0.32, 0.24), L('Thanks to the whole team!', 0.32, 0.26), L('...more', 0.33, 0.28), L('1,204', 0.34, 0.40), L('48 comments • 6 reposts', 0.50, 0.40), L('Like', 0.35, 0.44), L('Comment', 0.42, 0.44), L('Sample Ltd', 0.36, 0.52), L('12,345 followers', 0.36, 0.54), L('3W-', 0.36, 0.56), L('We have 20 comments on the draft', 0.32, 0.60), L('Bo Sample and 37 others', 0.34, 0.70), L('Like Comment Repost Send', 0.35, 0.74)];
const LIST = [L('2 connections', 0.2, 0.10), L('Ana Example', 0.25, 0.25), L('Head of Testing at Sample Ltd', 0.25, 0.27), L('Connected on December 20, 2026', 0.25, 0.30), L('Message', 0.6, 0.27), L('Bo Sample', 0.25, 0.37), L('Engineer at Borrowed', 0.25, 0.39), L('and Found', 0.25, 0.41), L('Sent 2 weeks ago', 0.25, 0.43)];
const CHAT = [L('Messaging', 0.1, 0.08), L('Ana Example', 0.14, 0.16), L('10:40 AM', 0.27, 0.161), L('You: Thanks Ana', 0.14, 0.18), L('Cy Other', 0.14, 0.24), L('Dec 2', 0.28, 0.24), L('Ana Example', 0.42, 0.10), L('TODAY', 0.5, 0.2), L('Me Myself • 10:12 AM', 0.42, 0.24), L('Hi Ana, I applied for the role.', 0.42, 0.27), L('Could we talk?', 0.42, 0.29), L('Ana Example (She/Her) • 10:30 AM', 0.42, 0.34), L('Sure, tomorrow works.', 0.42, 0.37), L('Write a message…', 0.42, 0.8)];

test('posts, with side panels left out', () => {
  const s = shot('p', 'https://www.linkedin.com/feed/', FEED);
  assert.equal(s.kind, 'post'); assert.deepEqual(s.entries.map((e) => [e.name, e.headline, e.when, e.degree, e.reactions, e.comments, e.reposts]), [['Ana Example', 'Head of Testing at Sample Ltd', '2d', '1st', 1204, 48, 6], ['Sample Ltd', '', '3w', '', 38, undefined, undefined]]);
  assert.deepEqual(s.entries.map((e) => e.detail), ['We shipped the new release.\nThanks to the whole team!', 'We have 20 comments on the draft']);
  const crop = FEED.slice(2).map(([t, x, y, w, h]) => [t, (x - 0.3) / 0.4, (y - 0.1) / 0.7, w / 0.4, h / 0.7]); // cut out with Shift-Command-4
  assert.deepEqual(Shots.parse({ id: 'c', at: 1, width: 576, height: 630, lines: crop }).entries, s.entries);
});
test('profile, connections and a conversation', () => {
  const p = [L('Home', 0.4, 0.01), L('Ana Example', 0.2, 0.40, 0.03), L('(She/Her) · 2nd', 0.34, 0.402), L('Head of Testing at Sample Ltd', 0.2, 0.44), L('Lisbon, Portugal · Contact info', 0.2, 0.48), L('500+ connections', 0.2, 0.51)];
  for (const s of [shot('p', 'https://www.linkedin.com/in/ana-example/', p, { title: '(1) Ana Example | LinkedIn' }), shot('p', undefined, p)]) { assert.equal(s.kind, 'profile'); assert.deepEqual([s.entries[0].name, s.entries[0].headline, s.entries[0].detail, s.entries[0].degree], ['Ana Example', 'Head of Testing at Sample Ltd', 'Lisbon, Portugal', '2nd']); }
  assert.deepEqual(shot('c', undefined, LIST).entries.map((e) => [e.name, e.headline, e.relation, e.when]), [['Ana Example', 'Head of Testing at Sample Ltd', 'connected', 'December 20, 2026'], ['Bo Sample', 'Engineer at Borrowed and Found', 'requested', '2 weeks ago']]);
  const m = shot('m', undefined, CHAT); assert.equal(m.kind, 'message'); assert.equal(m.entries.length, 1);
  assert.deepEqual([m.entries[0].name, m.entries[0].talk], ['Ana Example', [{ me: true, text: 'Hi Ana, I applied for the role.\nCould we talk?', when: 'TODAY 10:12 AM' }, { me: false, text: 'Sure, tomorrow works.', when: 'TODAY 10:30 AM' }]]);
  assert.deepEqual(shot('l', 'https://www.linkedin.com/messaging/', CHAT.slice(0, 6)).entries, []); // only the list of chats
  assert.equal(shot('o', undefined, [L('Quarterly budget', 0.1, 0.1), L('Rent 1,200', 0.1, 0.2)]).kind, 'other');
});
test('captured people join invitations and jobs, and newer screenshots win', () => {
  const s = { jobs: { a: { key: 'a', title: 'PM', company: 'Sample Ltd', lastSeen: NOW, seconds: 90, visits: 1, status: 'applied', appliedAt: NOW - 8 * D }, z: { key: 'z', title: 'Dev', company: 'Zeta', lastSeen: NOW, seconds: 90, visits: 1, status: 'seen' } }, invites: { 1: { key: '1', slug: 'bo', name: 'Bo Sample', note: '', sentAt: NOW - 20 * D, status: 'pending' } } };
  Actions.act(s, { type: 'shot', shot: shot('c', undefined, LIST) }, NOW); assert.equal(Actions.act(s, { type: 'shot', shot: shot('c', undefined, []) }, NOW), false);
  let c = People.connect(s), by = (n) => c.people.find((p) => p.name === n);
  assert.deepEqual([c.people.length, by('Ana Example').status, by('Ana Example').company, by('Bo Sample').status], [2, 'connected', 'Sample Ltd', 'pending']);
  assert.deepEqual(Find.companies(s, c).groups.find((g) => g.name === 'Sample Ltd').people.map((p) => [p.name, p.title, p.status]), [['Ana Example', 'Head of Testing at Sample Ltd', 'connected']]);
  let todo = Shots.todo(s, c, NOW).map((x) => [x.goal, x.step.text, (x.p || x.j).key]);
  assert.deepEqual(todo, [['job', 'Say hello and ask for a meeting', 'n|ana example'], ['job', 'Follow up on your application', 'a'], ['job', 'Apply, or drop it', 'z'], ['other', 'Check whether they accepted', 's|bo']]);
  Actions.act(s, { type: 'jobDone', key: 'a', step: 'follow' }, NOW); Actions.act(s, { type: 'contact', key: 'n|ana example', name: 'Ana Example', set: { key: true } }, NOW);
  Actions.act(s, { type: 'shot', shot: { ...shot('m', undefined, CHAT), at: NOW + D } }, NOW); Actions.act(s, { type: 'shot', shot: { ...shot('b', undefined, [L('Bo Sample', 0.25, 0.25), L('Connected on December 29, 2026', 0.25, 0.3)]), at: NOW + D } }, NOW);
  c = People.connect(s); assert.equal(by('Bo Sample').status, 'accepted');
  todo = Shots.todo(s, c, NOW + 2 * D).map((x) => [x.goal, x.step.text]); assert.deepEqual(todo, [['other', 'Say hello and ask for a meeting'], ['job', 'Apply, or drop it'], ['key', 'Reply to them']]);
  Actions.act(s, { type: 'removeShot', id: 'b' }, NOW); c = People.connect(s); assert.equal(by('Bo Sample').status, 'pending');
  Actions.act(s, { type: 'contactNote', key: 'n|ana example', name: 'Ana Example', text: 'Hiring is slow', sector: 'Technology' }, NOW); c = People.connect(s); assert.deepEqual(Shots.insights(s, c.people).map((i) => [i.sector, i.point, i.who]), [['Technology', 'Hiring is slow', 'Ana Example']]);
});
test('notes stay when LinkedIn’s file later adds the person’s address', () => {
  const s = { shots: {} }; Actions.act(s, { type: 'contact', key: 'n|ana example', name: 'Ana Example', set: { label: 'Referral' } }, 1); s.invites = { 1: { key: '1', slug: 'ana', name: 'Ana Example', sentAt: 1, status: 'pending', note: '' } };
  assert.equal(People.connect(s).people[0].label, 'Referral'); Actions.act(s, { type: 'contact', key: 's|ana', name: 'Ana Example', set: { key: true } }, 1); assert.deepEqual([People.connect(s).people[0].label, People.connect(s).people[0].contact.key], ['Referral', true]);
});
test('Groq: request, answers and odd replies', () => {
  const s = shot('p', 'https://www.linkedin.com/feed/?x=secret', FEED), r = Shots.readRequest(s, { myName: 'Me' }); assert.ok(!JSON.stringify(r).includes('secret')); assert.ok(r.response_format.json_schema.strict);
  const entry = { name: 'Ana Example • 1st', headline: 'CEO at Sample', is_person: true, relation: 'unknown', industry: 'Nonsense', role: 'Founder or CEO', messages: [{ from: 'user', text: 'Hi' }], insights: [{ sector: 'Energy', point: 'Prices fell 10%.' }], reactions: '5' };
  const ok = Shots.reading(Shots.answer({ status: 200, body: JSON.stringify({ choices: [{ finish_reason: 'stop', message: { content: JSON.stringify({ type: 'post', summary: 'x', entries: [entry] }) } }] }) }));
  assert.deepEqual([ok.entries[0].name, ok.entries[0].industry, ok.entries[0].role, ok.entries[0].relation, ok.entries[0].reactions, ok.entries[0].talk[0].me], ['Ana Example', '', 'Founder or CEO', null, null, true]);
  assert.throws(() => Shots.answer({ status: 429, retryAfter: '12', body: '' }), { wait: 12 }); assert.throws(() => Shots.answer({ status: 401, body: '' }), { key: true }); assert.throws(() => Shots.reading('nope'), /couldn’t be read/);
  const t = { shots: { p: { ...s, wait: true } } }; Actions.act(t, { type: 'shotRead', id: 'p', by: 'groq', auto: true, reading: ok }, 1); assert.deepEqual([t.shots.p.by, t.shots.p.wait, t.shots.p.file], ['groq', false, 'p.jpg']);
});
test('LinkLog’s library comes over once, with dates, edits and summaries', () => {
  const at = (ms) => ms / 1000 - 978307200, id = '11111111-2222-3333-4444-555555555555';
  const data = Shots.fromLinkLog({ library: JSON.stringify([{ id, capturedAt: at(NOW), url: 'https://www.linkedin.com/messaging/', pageTitle: '(2) Messaging | LinkedIn', kind: 'message', note: 'n', imageFile: id + '.jpg', entries: [{ id, name: 'Ána Example', headline: 'CEO at Sample', detail: 'Hello', when: '', degree: '', myMessages: ['Hi'], theyWroteLast: true, relation: 'connected', groups: { title: 'Founder or CEO' } }], lines: [{ text: 'Hello', x: 0, y: 0, width: 1, height: 1 }], summary: 's', topics: [], text: '' }]), people: JSON.stringify({ 'ana example': { groups: { label: 'Priority' }, messages: ['By hand'], meetingAt: at(NOW + D), notes: [{ text: 'N', sector: 'Energy', date: at(NOW) }] } }), sectors: JSON.stringify({ Energy: { text: 'T', sources: ['a'], madeAt: at(NOW) } }) });
  const s = {}; assert.equal(Actions.act(s, { type: 'linklog', data }, 1), 1); assert.equal(Actions.act(s, { type: 'linklog', data }, 2), 0);
  const p = People.connect(s).people[0]; assert.deepEqual([p.name, p.status, p.label, p.role, p.contact.meetingAt, p.contact.notes[0].at, p.seen.talk.length, p.seen.theirs, s.shots[id].at, s.sectors.Energy.at], ['Ána Example', 'connected', 'Priority', 'Founder or CEO', NOW + D, NOW, 2, true, NOW, NOW]);
});
test('only your own posts take responses, and 1,000 screenshots stay quick', () => {
  const s = { posts: [{ id: '1' }] }; Actions.act(s, { type: 'postInfo', id: '1', mine: true }, 1); Actions.act(s, { type: 'postInfo', id: '1', replied: 'k', on: true }, 1); assert.deepEqual(s.posts[0].replied, ['k']);
  s.shots = {}; for (let i = 0; i < 1000; i++) s.shots[i] = { id: '' + i, at: i, kind: 'connections', entries: Array.from({ length: 8 }, (_, n) => ({ name: `Person ${i} ${n}`, headline: `Lead at Company${i % 300}`, relation: 'connected' })), topics: [], text: '' };
  const t = Date.now(); assert.equal(People.connect(s).people.length, 8000); assert.ok(Date.now() - t < 1500, `${Date.now() - t} ms`);
});
// The "Add a note" box, the sent list and the chat after a request. Made-up layouts, in LinkedIn's usual order.
const BOX = [L('Ana Example', 0.1, 0.30, 0.03), L('Head of Testing at Sample Ltd', 0.1, 0.34), L('Add a note to your invitation', 0.35, 0.20, 0.02), L('Personalize your invitation to Bo Sample by adding a note. LinkedIn', 0.35, 0.24), L('members are more likely to accept invitations that include a note.', 0.35, 0.26), L('Hi Bo, I applied for the PM role at Zeta', 0.36, 0.31), L('and would value a short chat.', 0.36, 0.33), L('70/300', 0.62, 0.42), L('Cancel', 0.5, 0.47), L('Send', 0.6, 0.47), L('About', 0.35, 0.6)];
const NOTE = 'Hi Bo, I applied for the PM role at Zeta\nand would value a short chat.';
test('the message sent with an invitation is kept with the person and their job', () => {
  for (const [url, kind] of [['https://www.linkedin.com/search/results/people/', 'connections'], [undefined, 'connections'], ['https://www.linkedin.com/in/bo-sample/', 'profile']]) {
    const s = { jobs: { z: { key: 'z', title: 'PM', company: 'Zeta', lastSeen: NOW, seconds: 90, visits: 1, status: 'seen' } } }, x = shot('n', url, BOX, { title: url?.includes('/in/') ? 'Bo Sample | LinkedIn' : '' });
    if (url?.includes('/in/')) assert.equal(x.kind, kind); assert.deepEqual([x.entries.length, x.entries[0].name, x.entries[0].relation, x.entries[0].talk[0].text], [1, 'Bo Sample', 'requested', NOTE]);
    Actions.act(s, { type: 'shot', shot: x }, NOW); const [i] = Object.values(s.invites), c = People.connect(s); assert.deepEqual([i.name, i.note, i.status, i.sentAt, i.confirmed], ['Bo Sample', NOTE, 'pending', NOW, false]);
    assert.equal(c.people.length, 1); assert.equal(c.jobs.get('z')[0].person.name, 'Bo Sample'); assert.equal(Shots.nextStep(c.people[0], NOW, true).text, 'Check whether they accepted');
    Actions.act(s, { type: 'shotRead', id: 'n', by: 'mac', reading: x }, NOW); assert.equal(Object.keys(s.invites).length, 1);
    People.importHistory(s, { invitations: [{ direction: 'OUTGOING', name: 'Bo Sample', slug: 'bo-sample', sentAt: '2026-12-30T09:58', message: NOTE }], connections: [], hadConnections: false }, NOW); assert.equal(Object.keys(s.invites).length, 1);
    Actions.act(s, { type: 'removeShot', id: 'n' }, NOW); assert.equal(Object.keys(s.invites).length, 1);
  }
  const plain = shot('e', 'https://www.linkedin.com/in/bo-sample/', BOX.filter((l) => !/^(Hi Bo|and would)/.test(l[0])), { title: 'Bo Sample | LinkedIn' }); assert.equal(plain.entries[0].talk, undefined);
  const s = {}; Actions.act(s, { type: 'shot', shot: shot('q', undefined, BOX.map((l) => (/Personalize|members are/.test(l[0]) ? [' ', ...l.slice(1)] : l))) }, NOW); assert.equal(s.invites, undefined); // no name in view
  Actions.act(s, { type: 'shotEdit', id: 'q', at: 0, set: { name: 'Bo Sample' } }, NOW); assert.equal(Object.values(s.invites)[0].note, NOTE);
  Actions.act(s, { type: 'removeShot', id: 'q' }, NOW); assert.deepEqual(s.invites, {});
});
test('notes in the sent list, without mixing up people', () => {
  const sent = [L('Ana Example', 0.25, 0.20), L('Head of Testing at Sample Ltd', 0.25, 0.22), L('Sent today', 0.25, 0.24), L('Withdraw', 0.7, 0.22), L('Hi Ana, thanks for the talk', 0.25, 0.27), L('on testing. Could we speak? ...see more', 0.25, 0.29), L('Cy Other', 0.25, 0.36), L('Engineer', 0.25, 0.38), L('Sent 2 weeks ago', 0.25, 0.40), L('Bo Sample', 0.25, 0.47), L('Lead at Zeta', 0.25, 0.49), L('Sent 3 weeks ago', 0.25, 0.51), L('Hello Bo', 0.25, 0.54), L('About', 0.25, 0.7)];
  const x = shot('l', 'https://www.linkedin.com/mynetwork/invitation-manager/sent/', sent); assert.deepEqual(x.entries.map((e) => [e.name, e.headline, e.talk?.[0].text]), [['Ana Example', 'Head of Testing at Sample Ltd', 'Hi Ana, thanks for the talk\non testing. Could we speak?'], ['Cy Other', 'Engineer', undefined], ['Bo Sample', 'Lead at Zeta', 'Hello Bo']]);
  const s = {}; Actions.act(s, { type: 'shot', shot: x }, NOW); assert.deepEqual(Object.values(s.invites).map((i) => [i.name, i.note, i.confirmed, Math.round((NOW - i.sentAt) / D)]), [['Ana Example', 'Hi Ana, thanks for the talk\non testing. Could we speak?', true, 0], ['Bo Sample', 'Hello Bo', true, 21]]);
  People.importHistory(s, { invitations: [{ direction: 'OUTGOING', name: 'Bo Sample', slug: 'bo', sentAt: '2026-12-05T09:58', message: 'Hello Bo' }], connections: [], hadConnections: false }, NOW); assert.equal(Object.keys(s.invites).length, 2);
});
test('a chat where only you have written, on its own or over a profile', () => {
  const chat = [L('Ana Example', 0.42, 0.10), L('Active now', 0.42, 0.12), L('TODAY', 0.5, 0.2), L('Me Myself • 10:12 AM', 0.42, 0.24), L('Hi Ana, I applied for the role.', 0.42, 0.27), L('Write a message…', 0.42, 0.8)];
  for (const settings of [{}, { myName: 'Me Myself' }]) { const x = shot('m', 'https://www.linkedin.com/messaging/thread/1/', chat, { settings }); assert.deepEqual(x.entries.map((e) => [e.name, e.talk]), [['Ana Example', [{ me: true, text: 'Hi Ana, I applied for the role.', when: 'TODAY 10:12 AM' }]]]); }
  const over = [L('Ana Example', 0.1, 0.30, 0.03), L('Head of Testing at Sample Ltd', 0.1, 0.34), ...chat.map((l) => [l[0], l[1] + 0.25, ...l.slice(2)])], s = {};
  Actions.act(s, { type: 'shot', shot: shot('p', 'https://www.linkedin.com/in/ana-example/', over, { title: 'Ana Example | LinkedIn' }) }, NOW); const [p] = People.connect(s).people; assert.deepEqual([p.headline, p.seen.messaged, p.seen.talk[0].text], ['Head of Testing at Sample Ltd', true, 'Hi Ana, I applied for the role.']);
  assert.equal(s.invites, undefined);
});
