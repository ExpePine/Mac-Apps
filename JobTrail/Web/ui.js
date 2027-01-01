'use strict';
const $ = (s, r = document) => r.querySelector(s);
/** Builds elements; text always goes in as text, never as HTML. */
function h(tag, props = {}, ...kids) {
  const el = document.createElement(tag);
  for (const [k, v] of Object.entries(props)) {
    if (v == null || v === false) continue;
    if (k.startsWith('on')) el.addEventListener(k.slice(2), v);
    else if (k in el && k !== 'list') el[k] = v;
    else el.setAttribute(k, v);
  }
  el.append(...kids.flat(3).filter((x) => x != null && x !== false));
  return el;
}
const svg = (t, a, ...k) => { const e = document.createElementNS('http://www.w3.org/2000/svg', t); for (const x in a) e.setAttribute(x, a[x]); e.append(...k); return e; };
const ICONS = {
  home: 'M3 9.5 10 4l7 5.5V16a1 1 0 0 1-1 1h-3.5v-4.5h-5V17H4a1 1 0 0 1-1-1z', jobs: 'M3.5 6.5h13a1 1 0 0 1 1 1v8a1 1 0 0 1-1 1h-13a1 1 0 0 1-1-1v-8a1 1 0 0 1 1-1zM7 6.5V5a1.5 1.5 0 0 1 1.5-1.5h3A1.5 1.5 0 0 1 13 5v1.5M2.5 11h15',
  people: 'M7.5 9.5a2.75 2.75 0 1 0 0-5.5 2.75 2.75 0 0 0 0 5.5zM2.5 16.5c0-2.8 2.2-4.5 5-4.5s5 1.7 5 4.5M13 4.2a2.75 2.75 0 0 1 0 5.1M14.5 12.2c1.9.50 3 2 3 4.3', posts: 'M5.5 3.5h9a1 1 0 0 1 1 1v12.5L10 13.5 4.5 17V4.5a1 1 0 0 1 1-1z',
  todo: 'M3 5.5l1.5 1.5L7 4.5M3 13l1.5 1.5L7 12M10 6h7M10 13.5h7', shots: 'M3 7V4.5A1.5 1.5 0 0 1 4.5 3H7M13 3h2.5A1.5 1.5 0 0 1 17 4.5V7M17 13v2.5a1.5 1.5 0 0 1-1.5 1.5H13M7 17H4.5A1.5 1.5 0 0 1 3 15.5V13M10 13a3 3 0 1 0 0-6 3 3 0 0 0 0 6z', key: 'm10 3 2.1 4.4 4.9.6-3.6 3.3 1 4.8L10 13.700l-4.400 2.400 1-4.800L3 8l4.900-.6z',
  chips: 'M3.5 5.5h13v4h-13zM3.5 12.5h8v3h-8zM14 12.5h2.5v3H14z', focus: 'M10 17a7 7 0 1 0 0-14 7 7 0 0 0 0 14zM10 6v4l2.7 1.7', settings: 'M3 6h8M15 6h2M3 14h2M9 14h8M13 8a2 2 0 1 0 0-4 2 2 0 0 0 0 4zM7 16a2 2 0 1 0 0-4 2 2 0 0 0 0 4z',
  close: 'M5 5l10 10M15 5 5 15', check: 'm4.5 10.5 3.5 3.5 7.5-8', open: 'M8 4.5H4.5v11h11V12M11.5 4.5h4v4M15.5 4.5 9 11', file: 'M10 3.5v9M6.5 9 10 12.5 13.5 9M4 16.5h12',
};
const icon = (n) => svg('svg', { viewBox: '0 0 20 20', class: 'icon', 'aria-hidden': 'true' }, svg('path', { d: ICONS[n] }));
const safeLink = (u) => (/^https?:\/\//i.test(u || '') ? u : null);
const companySearch = (c) => 'https://www.linkedin.com/search/results/companies/?keywords=' + encodeURIComponent(c);

/** Where the data lives: Safari's own storage, or the Mac app's copy of it. */
const Host = (() => {
  const bridge = globalThis.webkit?.messageHandlers?.host;
  if (!bridge) {
    const api = globalThis.browser ?? globalThis.chrome;
    return {
      app: false, api,
      get: () => api.storage.local.get(Actions.DATA),
      async tell(m) { const r = await api.runtime.sendMessage(m); if (!r?.ok) throw new Error(r?.error || 'Job Trail didn’t answer. Reload this page and try again.'); return r.result; },
      onChange: (fn) => api.storage.onChanged.addListener(fn),
      open: (u) => api.tabs.create({ url: /^https?:/.test(u) ? u : api.runtime.getURL(u) }),
      save(name, content, type) { const url = URL.createObjectURL(new Blob([content], { type })), a = h('a', { href: url, download: name }); document.body.append(a); a.click(); a.remove(); setTimeout(() => URL.revokeObjectURL(url), 60000); return true; },
    };
  }
  // In the Mac app: Safari's last data, plus the changes made here that Safari hasn't picked up yet.
  const listeners = [];
  // The app calls these when you copy a post link in Safari, or LinkedIn's data file lands in Downloads.
  globalThis.jobTrailCopied = async (url) => { const link = Core.postUrl(url), s = await read(); if (!link || s.posts?.some((p) => p.url === link)) return false; await Host.tell({ type: 'savePost', post: { url: link } }); jobTrailChanged(); return true; };
  globalThis.jobTrailChanged = () => listeners.forEach((fn) => fn());
  const read = async () => {
    const { state, ops } = await bridge.postMessage({ type: 'load' });
    const s = Object.fromEntries(Object.entries(state).map(([k, v]) => [k, JSON.parse(v)]));
    const waiting = JSON.parse(ops || '[]').filter((o) => o.id > (s.lastOp || 0));
    for (const o of waiting) { try { Actions.act(s, o.m, o.id); } catch (e) { console.error(e); } }
    return s;
  };
  let last = 0;
  return {
    app: true, get: read, status: () => bridge.postMessage({ type: 'status' }), native: (type, more) => bridge.postMessage({ type, ...more }),
    async tell(m) {
      const s = await read(), id = (last = Math.max(Date.now(), last + 1, (s.lastOp || 0) + 1));
      const result = Actions.act(s, m, id);
      await bridge.postMessage({ type: 'op', op: JSON.stringify({ id, m }) });
      return result ?? null;
    },
    onChange: (fn) => listeners.push(fn), open: (u) => bridge.postMessage({ type: 'open', url: u }),
    save: (name, content) => bridge.postMessage({ type: 'save', name, content }),
  };
})();
const tell = Host.tell;
