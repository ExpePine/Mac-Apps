'use strict';
(async () => {
  const f = Core.feedStatus(await Host.api.storage.local.get(['feed', 'settings']), Date.now());
  const beside = new URLSearchParams(location.search).has('beside');
  const go = (url) => () => { location.href = url; };
  const more = h('button', { onclick: async () => {
    await tell({ type: 'snooze' });
    if (beside) { const me = await Host.api.tabs.getCurrent(); await Host.api.tabs.remove(me.id); } else location.href = 'https://www.linkedin.com/feed/';
  } });
  $('#app').append(h('h1', {}, `That’s ${Math.round(f.used / 60)} minutes on the LinkedIn feed today`),
    h('p', {}, `Your limit is ${f.limitMin} minutes a day. Messages, company pages and jobs on LinkedIn still work.`),
    beside && h('p', { className: 'dim' }, `Your feed tab is still open. If you were writing something there, take ${f.snoozeMin} more minutes first, or the draft will close.`),
    h('div', { className: 'row' }, h('button', { className: 'primary', onclick: go('https://www.naukri.com/mnjuser/recommendedjobs') }, 'Go to Naukri jobs'), h('button', { onclick: go('https://www.linkedin.com/messaging/') }, 'LinkedIn messages'), more));
  // A short wait makes "just a bit more" a decision instead of a reflex.
  let n = 10;
  const step = () => { more.disabled = n > 0; more.textContent = `${f.snoozeMin} more minutes` + (n > 0 ? ` (${n})` : ''); if (n-- > 0) setTimeout(step, 1000); };
  step();
})();
