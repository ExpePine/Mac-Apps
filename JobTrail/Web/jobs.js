'use strict';
// Runs on Naukri and on job sites you add. Never on LinkedIn. It only reads the page.
(() => {
  if (globalThis.__jobTrail) return;
  globalThis.__jobTrail = true;
  const api = globalThis.browser ?? globalThis.chrome;
  const IDLE = 120000, FLUSH = 5;
  const onNaukri = /(^|\.)naukri\.com$/.test(location.hostname);
  const text = (el) => Core.clean(el?.textContent);
  const shown = (el) => !!el && el.getClientRects().length > 0 && getComputedStyle(el).visibility !== 'hidden';
  const send = (m) => { try { return api.runtime.sendMessage(m).catch(() => null); } catch { stop(); return Promise.resolve(null); } };

  let site = null, job = null, href = '', firstLd = null, moved = false;
  let seconds = 0, last = Date.now(), active = Date.now(), sent = '', clicked = null;

  function postings() {
    const out = [];
    const walk = (x) => {
      if (Array.isArray(x)) return x.forEach(walk);
      if (!x || typeof x !== 'object') return;
      if ([].concat(x['@type']).includes('JobPosting')) out.push(x);
      if (x['@graph']) walk(x['@graph']);
    };
    for (const s of document.querySelectorAll('script[type="application/ld+json"]')) { try { walk(JSON.parse(s.textContent)); } catch { /* not valid JSON */ } }
    return out;
  }
  function details() {
    const found = postings();
    let ld = found.length === 1 ? found[0] : null;
    // Pages that change without reloading can leave the previous job's data behind.
    if (moved && ld && ld.title === firstLd) ld = null;
    if (!moved) firstLd = ld?.title ?? null;
    const place = [].concat(ld?.jobLocation || [])[0]?.address;
    const org = ld?.hiringOrganization;
    const fromLd = { title: ld?.title, company: typeof org === 'string' ? org : org?.name, location: Core.clean([].concat(place?.addressLocality || [])[0] || '') };
    const h1 = text([...document.querySelectorAll('h1')].find(shown));
    if (!onNaukri) return { ...fromLd, title: fromLd.title || h1, isJob: !!ld };
    const c = document.querySelector('a[class*="jd-header-comp-name"], [class*="jd-header-comp-name"] a, [class*="jd-header-comp-name"]');
    const company = text(c).replace(/\s*\d\.\d\s*(\(?[\d.]+[KkLl]?\+?\s*Reviews?\)?)?.*$/, '');
    return { title: h1 || fromLd.title, company: company || fromLd.company, location: text(document.querySelector('[class*="jhc__location"]')) || fromLd.location, isJob: true };
  }
  const DONE = /^(you have |you've )?(already |successfully )?applied( successfully| on .{1,30}| .{1,20} ago)?[.!]?$|^(your )?application (was |has been )?(successfully )?(submitted|sent)( successfully)?[.!]?$|^(you have )?successfully applied\b/i;
  function detectStatus() {
    if (onNaukri) {
      if ([...document.querySelectorAll('#already-applied, .already-applied')].some(shown)) return 'applied';
      if (/successfully applied|applied successfully/i.test(text(document.querySelector('.apply-status-header.green, .apply-message')))) return 'applied';
    } else {
      // Labels inside links and lists usually belong to other jobs on the page.
      const hit = [...document.querySelectorAll('button, [role="button"], [role="status"], [role="alert"], h1, h2, h3')].some((el) => !el.closest('a, li, article, aside, nav') && DONE.test(text(el)) && shown(el));
      if (hit) return 'applied';
    }
    return clicked;
  }

  /** Text of a piece of HTML, one line per paragraph or bullet. */
  function htmlText(html) {
    const doc = new DOMParser().parseFromString(html, 'text/html');
    if (!doc.body.firstElementChild && /&lt;|<\w/.test(html)) return htmlText(doc.body.textContent);
    for (const li of doc.querySelectorAll('li')) li.prepend('• ');
    for (const el of doc.querySelectorAll('p, div, li, br, h1, h2, h3, h4, h5, h6, ul, ol, tr')) el.after('\n');
    return Core.tidy(doc.body.textContent);
  }
  const JD_NAUKRI = '[class*="job-desc-container"], [class*="dang-inner-html"], [class*="job-desc"]';
  const JD_OTHER = '[id*="job-description" i], [class*="job-description" i], [id*="jobdescription" i], [class*="jobdescription" i], [itemprop="description"]';
  /** The whole job description, as shown on the page or as the page describes itself to search engines. */
  function description() {
    const onPage = [...document.querySelectorAll(onNaukri ? JD_NAUKRI : JD_OTHER)].filter(shown).map((el) => Core.tidy(el.innerText)).sort((a, b) => b.length - a.length)[0] || '';
    const found = postings(), ld = found.length === 1 && !(moved && found[0].title === firstLd) ? found[0] : null;
    const fromLd = typeof ld?.description === 'string' ? htmlText(ld.description) : '';
    return onPage.length >= fromLd.length * 0.7 ? onPage : fromLd;
  }
  let jdSent = '';
  function sendJd() {
    // Wait until this job has been recorded, and until an in-page move has replaced the old job's text.
    if (!job || job.newVisit || Date.now() - job.opened < (moved ? 3000 : 1500)) return;
    const text = description();
    if (text.length >= 80 && text !== jdSent) { jdSent = text; send({ type: 'jd', key: job.key, text }); }
  }
  api.runtime.onMessage.addListener((m, sender, reply) => { if (m?.type !== 'selection') return false; reply(String(getSelection())); return false; });

  function jobNow() {
    const u = location.href;
    if (onNaukri) return Core.naukriId(u) ? { key: Core.jobKey(u), site: 'Naukri' } : null;
    if (!site) return null;
    if (!Core.matchesPattern(site.pattern, u) && !details().isJob) return null;
    return { key: Core.jobKey(u, site), site: site.name };
  }
  function flush(force) {
    if (!job) return;
    const d = details();
    // Just after an in-page move the old job's labels may still be showing.
    const status = moved && Date.now() - job.opened < 3000 ? null : detectStatus();
    const now = JSON.stringify([d.title, d.company, status]);
    if (!force && seconds < FLUSH && now === sent) return;
    if (!seconds && now === sent && !job.newVisit) return;
    send({ type: 'job', seconds, job: { key: job.key, site: job.site, url: location.origin === job.origin ? job.url : location.href, title: d.title, company: d.company, location: d.location, status, newVisit: job.newVisit } });
    seconds = 0; sent = now; job.newVisit = false;
  }
  function closeJob() {
    if (job && seconds) send({ type: 'job', seconds, job: { key: job.key, site: job.site, url: job.url, newVisit: job.newVisit } });
    job = null; seconds = 0; sent = ''; clicked = null; jdSent = '';
  }
  function naukriConfirmation() {
    if (!onNaukri || !/^\/myapply\//i.test(location.pathname)) return;
    const ids = [...new Set(decodeURIComponent(location.search).match(/\d{9,}/g) || [])];
    const msg = text(document.querySelector('.apply-status-header')) + ' ' + text(document.querySelector('.apply-message'));
    // With several jobs in one go the page doesn't say which succeeded, so leave those alone.
    if (ids.length === 1 && /successfully applied|applied successfully/i.test(msg)) send({ type: 'naukriApplied', id: ids[0] });
  }

  let confirmed = '', ticks = 0;
  function tick() {
    const now = Date.now(), gap = Math.min(now - last, 2000) / 1000;
    last = now;
    if (location.href !== href) {
      closeJob();
      if (href) moved = true;
      href = location.href;
    }
    if (!job) {
      const j = jobNow();
      if (j) job = { ...j, url: location.href, origin: location.origin, opened: now, newVisit: true };
    }
    if (job && document.visibilityState === 'visible' && document.hasFocus() && now - active < IDLE) seconds += gap;
    if (confirmed !== href && document.querySelector('.apply-message, .apply-status-header')) { confirmed = href; naukriConfirmation(); }
    flush(false);
    if (++ticks % 3 === 0) sendJd();
  }
  const seen = () => { active = Date.now(); };
  for (const e of ['mousemove', 'scroll', 'keydown', 'pointerdown', 'wheel', 'focus']) addEventListener(e, seen, { passive: true, capture: true });
  addEventListener('click', (e) => {
    const b = e.target.closest?.('button, a, [role="button"]');
    if (b && job && /apply (on|at|via) (the )?(company|employer)|^apply externally/i.test(text(b))) { clicked = 'company_site'; flush(true); }
  }, true);
  document.addEventListener('visibilitychange', () => { if (document.hidden) flush(true); });
  addEventListener('pagehide', () => flush(true));
  let timer = null;
  function stop() { clearInterval(timer); }

  (async () => {
    if (!onNaukri) { site = (await send({ type: 'site' }))?.result; if (!site) { globalThis.__jobTrail = false; return; } }
    tick();
    timer = setInterval(tick, 1000);
  })();
})();
