'use strict';
const test = require('node:test'), assert = require('node:assert');
const Core = require('../Web/core.js'); require('../Web/people.js'); const Actions = require('../Web/actions.js');
const J = (key, o) => ({ key, site: 'Naukri', url: 'https://www.naukri.com/', title: key, company: '', firstSeen: 1, lastSeen: 1, seconds: 1, visits: 1, status: 'seen', ...o });

test('a post link gives its own title', () => {
  assert.equal(Core.postTitle('https://www.linkedin.com/posts/jane-doe-1a2b3c_great-news-about-hiring-activity-7123-ab_C'), 'Jane Doe: Great news about hiring');
  assert.equal(Core.postTitle('https://www.linkedin.com/posts/acme_activity-7123-ab'), 'Acme');
  assert.equal(Core.postTitle('https://www.linkedin.com/feed/update/urn:li:activity:7123'), '');
  const s = {}; Actions.act(s, { type: 'savePost', post: { url: 'https://www.linkedin.com/posts/acme_we-are-hiring-ugcPost-7-x?utm_source=share&rcm=abc' } }, 5);
  assert.equal(s.posts[0].url, 'https://www.linkedin.com/posts/acme_we-are-hiring-ugcPost-7-x'); assert.equal(s.posts[0].title, 'Acme: We are hiring');
  Actions.act(s, { type: 'savePost', post: { url: s.posts[0].url, title: 'Real title' } }, 6); Actions.act(s, { type: 'savePost', post: { url: s.posts[0].url } }, 7);
  assert.equal(s.posts.length, 1); assert.equal(s.posts[0].title, 'Real title');
});
test('invited, then undone', () => {
  const s = {}; const key = Actions.act(s, { type: 'invite', person: { slug: 'jane', name: 'Jane', note: ' Hi ' } }, 1000);
  assert.equal(s.invites[key].note, 'Hi'); assert.equal(s.invites[key].status, 'pending'); assert.equal(s.invites[key].sentAt, 1000);
});
test('the app and the extension end up the same after replaying changes', () => {
  const start = { jobs: { a: J('a'), b: J('b') }, people: { p: { slug: 'p', name: 'P', url: 'https://www.linkedin.com/in/p/', jobKeys: ['a'], linkedAt: 1 } } };
  const ops = [[10, { type: 'status', key: 'a', status: 'applied' }], [11, { type: 'company', key: 'b', company: 'Acme' }], [12, { type: 'removeJob', key: 'a' }], [13, { type: 'savePost', post: { url: 'https://www.linkedin.com/posts/x_y-activity-1-a' } }], [14, { type: 'status', key: '__proto__', status: 'applied' }]];
  const run = () => { const s = structuredClone(start); for (const [t, m] of ops) Actions.act(s, m, t); return s; };
  assert.deepEqual(run(), run()); assert.deepEqual(Object.keys(run().jobs), ['b']); assert.deepEqual(run().people, {});
});
test('merging two copies keeps everything', () => {
  const out = Actions.merge({ jobs: { a: J('a', { status: 'applied' }) }, posts: [{ id: '2', savedAt: 2 }] }, { jobs: { a: J('a'), b: J('b') }, posts: [{ id: '2', savedAt: 2 }, { id: '3', savedAt: 3 }], settings: { feedLimitMin: 20 } });
  assert.equal(out.jobs.a.status, 'applied'); assert.ok(out.jobs.b); assert.deepEqual(out.posts.map((p) => p.id), ['3', '2']); assert.equal(out.settings.feedLimitMin, 20);
});
test('backups from every version load, and others are refused', () => {
  assert.throws(() => Actions.fromBackup({ jobs: {} })); assert.throws(() => Actions.fromBackup([])); assert.throws(() => Actions.fromBackup({ app: 'job-trail', posts: {} }));
  const old = Actions.fromBackup({ app: 'job-trail', version: 1, jobs: { a: J('a') }, posts: [], feed: {} }); assert.ok(old.jobs.a); assert.deepEqual(old.invites, {});
  const s = { settings: { invitesOn: true } }; Actions.act(s, { type: 'settings', settings: { feedOn: true } }, 1); assert.ok(!('invitesOn' in s.settings));
});
test('nothing in the extension runs on LinkedIn', () => {
  const fs = require('node:fs'), dir = __dirname + '/../Web/', m = JSON.parse(fs.readFileSync(dir + 'manifest.json'));
  assert.ok(m.content_scripts.every((c) => c.matches.every((x) => !/linkedin|\*:\/\/\*\/|all_urls/.test(x))));
  assert.ok(!m.web_accessible_resources);
  const bg = fs.readFileSync(dir + 'background.js', 'utf8'); assert.equal((bg.match(/registerContentScripts\(\[/g) || []).length, 1); assert.match(bg, /Core\.isLinkedIn/);
  assert.ok(Core.isLinkedIn('https://in.linkedin.com/x')); assert.ok(!Core.isLinkedIn('https://notlinkedin.com/'));
});
test('Safari has no reason to ask about other websites', () => {
  const fs = require('node:fs'), dir = __dirname + '/../Web/', m = JSON.parse(fs.readFileSync(dir + 'manifest.json'));
  assert.ok(!m.permissions.includes('tabs')); assert.deepEqual(m.host_permissions, ['*://*.naukri.com/*', '*://*.linkedin.com/*']);
  const bg = fs.readFileSync(dir + 'background.js', 'utf8'); assert.ok(!/tabs\.get\(/.test(bg));
  for (const [call] of bg.matchAll(/tabs\.query\([^)]*\)/g)) assert.match(call, /LINKEDIN/);
});
