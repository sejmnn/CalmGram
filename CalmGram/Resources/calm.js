// CalmGram content script. Runs in instagram.com at document end.
// Set by the app before this runs:
//   window.__calmMode   'main' | 'reel'
//   window.__calmTab    'home' | 'search' | 'messages' | 'profile' | null
//   window.__calmReelId the only reel allowed in 'reel' mode
//   window.__calmDebug  true in debug builds (logs go to the Xcode console)
//
// Rules of thumb learned the hard way:
// - Instagram's feed is a virtual list that measures its items. Never remove
//   items or set display:none in it: mask them (visibility) so heights stay.
// - Never insert our own nodes into React-managed lists: overlays only.
// - The MutationObserver looks only at added nodes and runs before paint.
(() => {
  if (window.__calmLoaded) return;
  window.__calmLoaded = true;

  const MODE = window.__calmMode || 'main';
  const TAB = window.__calmTab || null;
  const REEL_ID = window.__calmReelId || null;
  const FEED_DAYS = window.__calmFeedDays || 3; // the feed ends at posts older than this
  const html = document.documentElement;
  if (MODE === 'reel') html.classList.add('calm-reel');
  if (MODE === 'comments') html.classList.add('calm-comments');

  const post = (msg) => {
    try { window.webkit.messageHandlers.calm.postMessage(msg); } catch (e) {}
  };
  const dbg = (m) => { if (window.__calmDebug) post({ type: 'log', m }); };

  // ---- URL rules (mirror of NavigationGuard.swift) -------------------------
  const RESERVED = new Set(['direct', 'explore', 'accounts', 'stories', 'p', 'reel', 'reels', 'tv',
    'about', 'legal', 'challenge', 'emails', 'notifications', 'web', 'api', 'graphql', 'ajax',
    'static', 'oauth', 'session', 'privacy', 'help', 'press', 'developer', 'directory', 'create',
    'your_activity', 'lite', 'locations', 'topics', 'nametag', 'qr', 'threads', 'ar',
    'auth_platform', 'account_verification', 'archive', 'bloks', 'data', 'download', 'i',
    'invites', 'm', 'meta-verified', 'signup', 'terms', 'logout', 'saved', 'popular', 'share']);
  const TABS = new Set(['tagged', 'reposts', 'followers', 'following', 'saved', 'guides', 'feed']);
  const comps = (p) => {
    const c = p.split('/').filter(Boolean);
    if (c[0] && RESERVED.has(c[0].toLowerCase())) c[0] = c[0].toLowerCase();
    return c;
  };
  const isProfile = (c) => c.length >= 1 && !RESERVED.has(c[0].toLowerCase()) &&
    (c.length === 1 || TABS.has(c[1].toLowerCase()));
  const reelId = (c) => {
    if (c.length >= 2 && (c[0] === 'reel' || (c[0] === 'reels' && c[1] !== 'audio'))) return c[1];
    if (c.length >= 3 && !RESERVED.has(c[0].toLowerCase()) && c[1] === 'reel') return c[2];
    return null;
  };
  const REELS_OFF = 'Reels jsou vypnuté 🙂';
  const EXPLORE_OFF = 'Explore je vypnuté 🙂';

  if (window.__calmDebug) {
    document.addEventListener('click', (e) => {
      if (comps(location.pathname)[0] !== 'direct') return;
      const chain = [];
      for (let el = e.target, i = 0; el && el !== document.body && i < 10; el = el.parentElement, i++) {
        chain.push(el.tagName.toLowerCase() + (el.getAttribute('role') ? '[role=' + el.getAttribute('role') + ']' : '') +
          (el.getAttribute('href') ? '[href=' + el.getAttribute('href') + ']' : '') +
          (el.getAttribute('aria-label') ? '[aria=' + el.getAttribute('aria-label') + ']' : '') +
          (el.querySelector && el.querySelector(':scope > video') ? '[VIDEO]' : ''));
      }
      dbg('DM TAP: ' + chain.join(' < '));
      setTimeout(() => {
        for (const d of document.querySelectorAll('[role="dialog"]')) {
          const links = [...d.querySelectorAll('a[href]')].map((a) => a.getAttribute('href')).slice(0, 12);
          const v = d.querySelector('video');
          dbg('DM DIALOG: videos=' + d.querySelectorAll('video').length + ' links=' + links.join(' ') +
            (v ? ' src=' + (v.currentSrc || v.src || '').slice(0, 60) + ' ready=' + v.readyState + ' paused=' + v.paused : ''));
        }
        dbg('DM URL after tap: ' + location.pathname + location.search);
      }, 1500);
    }, true);
  }

  // Debug: which server calls Instagram makes (names only, no content).
  if (window.__calmDebug) {
    const name = (url, body) => {
      let n = '';
      try {
        const b = typeof body === 'string' ? body : (body instanceof URLSearchParams ? body.toString() : '');
        const m = /fb_api_req_friendly_name=([^&]+)/.exec(b); if (m) n = decodeURIComponent(m[1]);
      } catch (_) {}
      return String(url).replace(location.origin, '').split('?')[0] + (n ? ' ' + n : '');
    };
    const interesting = (s) => !/\/(logging|ajax\/bz|ajax\/qm|bulk-route-definitions|web\/fxcal|ajax\/bootloader)/.test(s);
    const of = window.fetch;
    window.fetch = function (input, init) {
      try { const s = name(input && input.url || input, init && init.body); if (interesting(s)) dbg('NET fetch ' + s); } catch (_) {}
      return of.apply(this, arguments);
    };
    const oo = XMLHttpRequest.prototype.open, os = XMLHttpRequest.prototype.send;
    XMLHttpRequest.prototype.open = function (m, u) { this.__calmUrl = u; return oo.apply(this, arguments); };
    XMLHttpRequest.prototype.send = function (body) {
      try { const s = name(this.__calmUrl, body); if (interesting(s)) dbg('NET xhr ' + s); } catch (_) {}
      return os.apply(this, arguments);
    };
    if (navigator.sendBeacon) {
      const ob = navigator.sendBeacon.bind(navigator);
      navigator.sendBeacon = (u, d) => { try { const s = name(u, d); if (interesting(s)) dbg('NET beacon ' + s); } catch (_) {} return ob(u, d); };
    }
  }

  // ---- Comments open in the app's own sheet ----------------------------------
  const postId = (p) => {
    const c = comps(p), i = c.indexOf('p');
    return i >= 0 && i <= 1 && c[i + 1] ? c[i + 1] : null;
  };
  if (MODE === 'main') document.addEventListener('click', (e) => {
    const t = e.target && e.target.closest ? e.target.closest('a[href], button, [role="button"]') : null;
    if (!t || /^(direct|stories|accounts)$/.test(comps(location.pathname)[0] || '')) return;
    let id = null;
    const href = t.getAttribute('href');
    if (href) {
      if (/\/comments\/?(\?|$)/.test(href)) id = postId(new URL(href, location.href).pathname);
    } else {
      const icon = t.querySelector('svg[aria-label]');
      const label = ((icon && icon.getAttribute('aria-label')) || t.textContent || '').trim();
      if (!(icon ? /^(o?koment|comment)/i : /^(zobrazit|view).{0,30}(koment|comment)/i).test(label)) return;
      const art = t.closest('article');
      const link = art && [...art.querySelectorAll('a[href*="/p/"]')].map((a) => postId(new URL(a.href).pathname)).find(Boolean);
      id = link || postId(location.pathname);
    }
    if (!id) return;
    e.preventDefault(); e.stopPropagation(); e.stopImmediatePropagation();
    post({ type: 'openComments', id });
  }, true);
  // Instagram's web rows, rearranged like the app: name and time on top, the
  // text below, the heart with its count on the right. Only classes and data
  // attributes are added; React's own nodes stay where they are.
  const setData = (el, k, v) => { if (el.getAttribute(k) !== v) el.setAttribute(k, v); };
  function styleComments() {
    const main = document.querySelector('main, [role="main"]');
    const form = main && main.querySelector('form');
    if (!form) return false;
    // The column that holds the scrolling list and the composer.
    const isList = (el) => el && (el.classList.contains('calm-c-list') || !!el.querySelector('time') || /auto|scroll/.test(getComputedStyle(el).overflowY));
    let composer = form;
    while (composer.parentElement && composer.parentElement !== main && !isList(composer.previousElementSibling)) composer = composer.parentElement;
    const list = composer.previousElementSibling;
    if (!list || composer.parentElement === main) return false;
    composer.classList.add('calm-c-composer');
    list.classList.add('calm-c-list');
    for (let el = composer.parentElement; el && el !== main; el = el.parentElement) el.classList.add('calm-c-fill');
    // The post's own caption and the line below it: already on the post itself.
    const kids = list.children;
    if (kids.length > 1 && kids[1].offsetHeight <= 14 && !kids[1].querySelector('time')) {
      kids[0].classList.add('calm-hidden'); kids[1].classList.add('calm-hidden');
    }
    for (const time of list.querySelectorAll('time')) {
      if (time.closest('.calm-hidden')) continue;
      let foot = time;
      while (foot.parentElement !== list && foot.parentElement && !foot.previousElementSibling) foot = foot.parentElement;
      const head = foot.previousElementSibling;
      if (!head || foot.parentElement === list) continue;
      let row = foot.parentElement;
      for (let i = 0; i < 5 && row !== list && !(row.children.length >= 2 && row.children[0].querySelector('img') && !row.children[0].contains(foot)); i++) row = row.parentElement;
      if (row === list || !row.children[0].querySelector('img')) continue;
      row.classList.add('calm-c-row');
      row.children[0].classList.add('calm-c-avatar');
      foot.classList.add('calm-c-foot');
      let stamp = time; while (stamp.parentElement !== foot) stamp = stamp.parentElement;
      stamp.classList.add('calm-hidden');
      const name = [...head.querySelectorAll('a[href]')].find((x) => x.textContent.trim());
      if (name) {
        name.classList.add('calm-c-name');
        const line = name.parentElement, text = line.lastElementChild;
        if (text !== name) {
          text.classList.add('calm-c-text');
          const gap = text.previousElementSibling;
          gap.classList.add('calm-c-time');
          setData(gap, 'data-calm-time', time.textContent.trim());
        }
      }
      const heart = row.children[row.children.length - 1];
      if (heart !== row.children[0] && heart.querySelector('svg') && !heart.contains(foot)) {
        heart.classList.add('calm-c-heart');
        let count = '';
        for (const x of foot.children) {
          if (x === stamp || !/\d/.test(x.textContent) || !/líbí|like/i.test(x.textContent)) continue;
          count = (/[\d][\d\s\u00a0.,]*(tis\.|mil\.|[KM]\b)?/i.exec(x.textContent) || [''])[0].trim();
          x.classList.add('calm-hidden');
        }
        setData(heart, 'data-calm-likes', count);
      }
    }
    for (const x of list.querySelectorAll('span:not(.calm-c-note)')) {
      if (!x.firstElementChild && /^(Komentáře jsou skryté|These comments)/.test(x.textContent)) x.classList.add('calm-c-note');
    }
    emojiBar(composer, form);
    return !!list.querySelector('.calm-c-row');
  }
  let emojis = null;
  function emojiBar(composer, form) {
    if (!emojis) {
      emojis = document.createElement('div');
      emojis.className = 'calm-c-emojis';
      for (const e of ['❤️', '🙌', '🔥', '👏', '😢', '😍', '😮', '😂']) {
        const b = document.createElement('button');
        b.type = 'button'; b.textContent = e;
        b.addEventListener('click', () => {
          const t = document.querySelector('.calm-c-composer textarea');
          if (!t) return;
          t.focus();
          document.execCommand('insertText', false, e); // only fills the field; sending stays up to you
        });
        emojis.appendChild(b);
      }
      document.body.appendChild(emojis);
    }
    const h = composer.offsetHeight + 'px';
    if (emojis.style.bottom !== h) emojis.style.bottom = h;
  }
  if (MODE === 'comments') {
    let queued = false, first = Date.now(), done = false, shown = 0;
    const run = () => {
      queued = false;
      const rows = styleComments();
      if (!shown && document.querySelector('.calm-c-list')) { shown = Date.now(); setTimeout(run, 1600); }
      // Ready with the first comments, or once it is clear there are none.
      const none = !rows && shown && Date.now() - shown > 1500;
      html.classList.toggle('calm-c-none', !!none);
      if (!done && (rows || none)) {
        done = true;
        dbg('comments shown after ' + Math.round(performance.now()) + ' ms');
        requestAnimationFrame(() => post({ type: 'ready' }));
      }
    };
    new MutationObserver(() => { if (!queued) { queued = true; requestAnimationFrame(run); } })
      .observe(html, { childList: true, subtree: true, characterData: true });
    run();
  }

  document.addEventListener('click', (e) => {
    const a = e.target && e.target.closest ? e.target.closest('a[href]') : null;
    if (!a) return;
    let u;
    try { u = new URL(a.getAttribute('href'), location.href); } catch (_) { return; }
    if (!/(^|\.)instagram\.com$/i.test(u.hostname)) return;
    const c = comps(u.pathname);
    const from = comps(location.pathname);
    const stop = () => { e.preventDefault(); e.stopPropagation(); e.stopImmediatePropagation(); dbg('click intercepted: ' + u.pathname); };

    if (MODE === 'comments') {
      if (postId(u.pathname) !== REEL_ID) { stop(); post({ type: 'leaveSheet', href: u.href }); }
      return;
    }
    if (MODE === 'reel') {
      if (reelId(c) !== REEL_ID) { stop(); post({ type: 'blocked', reason: 'Tady je jen tenhle jeden reel' }); }
      return;
    }

    const id = reelId(c);
    if (id) {
      stop();
      if (from[0] === 'direct' || isProfile(from)) post({ type: 'openReel', id });
      else post({ type: 'blocked', reason: REELS_OFF });
      return;
    }
    if (c[0] === 'reels' ||
        (c.length >= 2 && !RESERVED.has(c[0].toLowerCase()) && (c[1] === 'reels' || c[1] === 'clips'))) {
      stop(); post({ type: 'blocked', reason: REELS_OFF }); return;
    }
    if (c[0] === 'popular' || (c[0] === 'explore' && !(c[1] === 'search' && c.length === 2))) {
      stop();
      if (c[0] === 'explore' && c.length === 1) post({ type: 'switchTab', tab: 'search' });
      else post({ type: 'blocked', reason: EXPLORE_OFF });
      return;
    }
    // Chat links from other tabs open in the Messages tab (like the real app).
    if (c[0] === 'direct' && TAB && TAB !== 'messages') {
      stop();
      if (from[0] === 'direct') history.back(); // don't leave a chat open in this tab
      post({ type: 'switchTab', tab: 'messages', href: u.pathname + u.search });
    }
  }, true);

  // ---- Profile tabs: swipe between Posts / Reposts / Tagged ------------------
  // The grid follows your finger; let go past a third and it slides on to the
  // next tab, which slides in from the other side. Empty tiles shimmer until
  // the new pictures are there.
  const tabState = { dir: 0, timer: 0 };
  function profileUser() {
    const c = comps(location.pathname);
    return MODE === 'main' && isProfile(c) && (c.length === 1 || c[1] === 'reposts' || c[1] === 'tagged' || c[1] === 'saved') ? c[0] : null;
  }
  function profileTabs() {
    const user = profileUser();
    if (!user) return [];
    const re = new RegExp('^/' + user.replace(/[.*+?^${}()|[\]\\]/g, '\\$&') + '/(reposts/|tagged/|saved/)?$');
    return [...document.querySelectorAll('a[href]')].filter((a) => a.querySelector('svg')) // not the picture or the name
      .filter((a) => re.test(a.getAttribute('href')) && a.getBoundingClientRect().width > 0 && a.getBoundingClientRect().top > 60)
      .sort((x, y) => x.getBoundingClientRect().left - y.getBoundingClientRect().left);
  }
  function currentTabIndex(tabs) {
    const path = location.pathname.replace(/\/?$/, '/');
    return tabs.findIndex((a) => a.getAttribute('href') === path);
  }
  // The block under the tab row that holds the grid (it doesn't contain the tabs).
  function profilePanel(tabs) {
    if (tabs.length < 2) return null;
    // The row = the smallest element holding every tab link.
    let row = tabs[0];
    while (row && !row.contains(tabs[tabs.length - 1])) row = row.parentElement;
    if (!row) return null;
    const rowBottom = row.getBoundingClientRect().bottom;
    // Walk up until there is a block below the row: that's the grid.
    for (let el = row; el && el !== document.body; el = el.parentElement) {
      for (let next = el.nextElementSibling; next; next = next.nextElementSibling) {
        const r = next.getBoundingClientRect();
        if (r.height > 60 && r.top >= rowBottom - 2) return next;
      }
      if (el.tagName === 'MAIN') break;
    }
    return null;
  }
  function showSkeleton(panel) {
    hideSkeleton();
    const r = panel ? panel.getBoundingClientRect() : null;
    const top = (r ? r.top : 360) + window.scrollY;
    const sk = document.createElement('div');
    sk.className = 'calm-skeleton';
    sk.style.top = top + 'px';
    const w = window.innerWidth, gap = 2, tw = (w - 2 * gap) / 3;
    for (let i = 0; i < 9; i++) {
      const t = document.createElement('div');
      t.style.width = tw + 'px'; t.style.height = (tw * 4 / 3) + 'px';
      t.style.animationDelay = (i % 3) * 0.08 + Math.floor(i / 3) * 0.08 + 's';
      sk.appendChild(t);
    }
    document.body.appendChild(sk);
    requestAnimationFrame(() => sk.classList.add('on'));
  }
  function hideSkeleton() {
    for (const sk of document.querySelectorAll('.calm-skeleton')) {
      sk.classList.remove('on');
      setTimeout(() => sk.remove(), 250);
    }
  }
  function panelLoaded(panel) {
    if (!panel) return false;
    const imgs = [...panel.querySelectorAll('img')].filter((i) => i.getBoundingClientRect().width > 60);
    if (imgs.length) return imgs.slice(0, 3).every((i) => i.complete && i.naturalWidth > 0);
    // An empty tab ("no posts yet") has text and no pictures.
    return panel.textContent.trim().length > 0 && !panel.querySelector('[role="progressbar"], svg[aria-label*="Načít"], svg[aria-label*="Load"]');
  }
  // The old grid is moving out. If the new tab doesn't come (slow network, a
  // tab link that no longer reacts), bring the page back: never leave it empty.
  const firstTile = (panel) => {
    const a = panel && panel.querySelector('a[href*="/p/"], a[href*="/reel/"]');
    return a ? a.getAttribute('href') : '';
  };
  function startSwitch(dir, panel) {
    tabState.dir = dir;
    tabState.panel = panel;
    tabState.oldTile = firstTile(panel);
    clearTimeout(tabState.timer);
    tabState.timer = setTimeout(() => endSwitch(panel), 6000);
  }
  function endSwitch(panel) {
    clearTimeout(tabState.timer);
    tabState.dir = 0;
    hideSkeleton();
    for (const el of new Set([panel, tabState.panel, profilePanel(profileTabs())])) {
      if (el) { el.style.transition = 'opacity 0.2s'; el.style.transform = ''; el.style.opacity = ''; }
    }
  }
  function goToTab(tabs, from, to) {
    const target = tabs[to];
    if (!target) return;
    const dir = to > from ? 1 : -1;
    const panel = profilePanel(tabs);
    startSwitch(dir, panel);
    if (panel) {
      panel.style.transition = 'transform 0.22s cubic-bezier(.3,.7,.4,1), opacity 0.22s';
      panel.style.transform = 'translateX(' + (-dir * 30) + '%)';
      panel.style.opacity = '0';
    }
    showSkeleton(panel);
    setTimeout(() => { target.__calmTabNav = true; target.click(); }, 120);
  }
  // After the route changed: slide the new tab's content in.
  function enterTab() {
    if (!tabState.dir) return;
    if (!profileUser()) { endSwitch(null); return; } // went somewhere else meanwhile
    const dir = tabState.dir;
    let tries = 0;
    const tick = () => {
      const tabs = profileTabs(), panel = profilePanel(tabs);
      // Right after the route change the old grid can still be there.
      const stale = tries < 20 && tabState.oldTile && firstTile(panel) === tabState.oldTile;
      if (panel && !stale && panelLoaded(panel)) {
        clearTimeout(tabState.timer);
        tabState.dir = 0;
        panel.style.transition = 'none';
        panel.style.transform = 'translateX(' + (dir * 30) + '%)';
        panel.style.opacity = '0';
        panel.getBoundingClientRect();
        panel.style.transition = 'transform 0.32s cubic-bezier(.2,.8,.3,1), opacity 0.25s';
        panel.style.transform = '';
        panel.style.opacity = '';
        hideSkeleton();
        return;
      }
      if (!tabState.dir) return;
      // Instagram may have redrawn the grid without our styles: keep it out of sight.
      if (panel) { panel.style.transition = 'none'; panel.style.opacity = '0'; tabState.panel = panel; }
      if (++tries < 60) setTimeout(tick, 80); else endSwitch(panel);
    };
    setTimeout(tick, 60);
  }
  // Tapping a tab: same slide.
  document.addEventListener('click', (e) => {
    const a = e.target && e.target.closest ? e.target.closest('a[href]') : null;
    if (!a || a.__calmTabNav) { if (a) a.__calmTabNav = false; return; }
    const tabs = profileTabs(), to = tabs.indexOf(a), from = currentTabIndex(tabs);
    if (profileUser()) dbg('TABS click to=' + to + ' from=' + from + ' n=' + tabs.length + ' panel=' + !!profilePanel(tabs));
    if (to < 0 || from < 0 || to === from) return;
    e.preventDefault(); e.stopPropagation(); e.stopImmediatePropagation();
    goToTab(tabs, from, to);
  }, true);
  // Swiping the grid.
  const swipe = { on: false };
  document.addEventListener('touchstart', (e) => {
    swipe.on = false;
    if (e.touches.length !== 1 || !profileUser()) return;
    const t = e.touches[0];
    if (t.clientX < 24 || t.clientX > window.innerWidth - 8) return; // edge = back swipe
    const tabs = profileTabs(), panel = profilePanel(tabs);
    dbg('TABS touchstart n=' + tabs.length + ' panel=' + !!panel + ' inside=' + !!(panel && panel.contains(e.target)) +
      (panel ? ' panelTop=' + Math.round(panel.getBoundingClientRect().top) + ' h=' + Math.round(panel.getBoundingClientRect().height) : ''));
    if (!panel || !panel.contains(e.target)) return;
    if (e.target.closest && e.target.closest('[role="dialog"]')) return;
    const from = currentTabIndex(tabs);
    if (from < 0 || tabState.dir) return;
    Object.assign(swipe, { on: true, x: t.clientX, y: t.clientY, t: Date.now(), mode: '', tabs, panel, from, dx: 0 });
  }, { passive: true, capture: true });
  document.addEventListener('touchmove', (e) => {
    if (!swipe.on) return;
    const t = e.touches[0], dx = t.clientX - swipe.x, dy = t.clientY - swipe.y;
    if (!swipe.mode) {
      if (Math.abs(dx) < 8 && Math.abs(dy) < 8) return;
      swipe.mode = Math.abs(dx) > Math.abs(dy) * 1.2 ? 'h' : 'v';
      dbg('TABS swipe mode=' + swipe.mode);
      if (swipe.mode === 'h') swipe.panel.style.transition = 'none';
    }
    if (swipe.mode !== 'h') return;
    const hasNext = dx < 0 ? swipe.from < swipe.tabs.length - 1 : swipe.from > 0;
    swipe.dx = hasNext ? dx : dx / 4; // rubber band at the ends
    swipe.panel.style.transform = 'translateX(' + swipe.dx + 'px)';
    swipe.panel.style.opacity = String(1 - Math.min(Math.abs(swipe.dx) / window.innerWidth, 1) * 0.5);
  }, { passive: true, capture: true });
  const endSwipe = (e) => {
    if (!swipe.on) return;
    swipe.on = false;
    if (swipe.mode !== 'h') return;
    const v = swipe.dx / Math.max(1, Date.now() - swipe.t);
    const dir = swipe.dx < 0 ? 1 : -1, to = swipe.from + dir;
    const go = e.type === 'touchend' && to >= 0 && to < swipe.tabs.length && (Math.abs(swipe.dx) > window.innerWidth / 3 || Math.abs(v) > 0.5);
    if (go) {
      startSwitch(dir, swipe.panel);
      swipe.panel.style.transition = 'transform 0.18s ease-out, opacity 0.18s';
      swipe.panel.style.transform = 'translateX(' + (-dir * window.innerWidth) + 'px)';
      swipe.panel.style.opacity = '0';
      showSkeleton(swipe.panel);
      const target = swipe.tabs[to];
      setTimeout(() => { target.__calmTabNav = true; target.click(); }, 140);
    } else {
      swipe.panel.style.transition = 'transform 0.3s cubic-bezier(.2,.8,.3,1.2), opacity 0.3s';
      swipe.panel.style.transform = '';
      swipe.panel.style.opacity = '';
    }
  };
  document.addEventListener('touchend', endSwipe, { passive: true, capture: true });
  document.addEventListener('touchcancel', endSwipe, { passive: true, capture: true });

  // ---- Text patterns (English + Czech UI) ----------------------------------
  const P = {
    caughtUp: [/caught up/i, /všechno jste (už )?(viděl|zhlédl)/i, /jste v obraze/i,
      /viděli jste všechn/i, /máte přehled/i, /všechny nové příspěvky/i],
    suggestedPosts: [/^suggested posts$/i, /^navrhované příspěvky$/i, /^navržené příspěvky$/i,
      /^doporučené příspěvky$/i],
    suggested: [/^suggested for you$/i, /^navrhované pro vás$/i, /^návrhy pro vás$/i,
      /^navrženo pro vás$/i, /^doporučeno pro vás$/i, /^suggested$/i, /^navrhované$/i],
    sponsored: [/^sponsored$/i, /^sponzorováno$/i, /^reklama$/i],
    morePosts: [/^more posts from/i, /^další příspěvky/i, /^more reels/i, /^další reels/i],
    // Accounts are switched from CalmGram's own menu (long-press Profile).
    accounts: [/^přepnout účty?$/i, /^switch accounts?$/i, /^přidat účet$/i, /^add account$/i,
      /^odhlásit se ze všech účtů$/i, /^log out of all accounts$/i],
    appearance: [/^přepnout vzhled$/i, /^switch appearance$/i, /^vzhled$/i, /^appearance$/i],
    openApp: [/^open app$/i, /^otevřít aplikaci$/i, /^use the app$/i, /^použít aplikaci$/i,
      /^get the app$/i, /^stáhnout aplikaci$/i, /^open instagram$/i, /^otevřít instagram$/i],
  };
  const matches = (list, text) => list.some((re) => re.test(text));

  /// Outside the feed: really remove from layout.
  const hide = (el) => {
    if (el && el !== document.body && el !== html && el.tagName !== 'MAIN') el.classList.add('calm-hidden');
  };
  /// Inside the feed: keep the size, hide the content, show a small label.
  const mask = (el, label) => {
    if (!el || el.classList.contains('calm-masked')) return;
    el.classList.add('calm-masked');
    el.setAttribute('data-calm-label', label);
  };

  // ---- Route ----------------------------------------------------------------
  let path = null;
  let route = 'other';
  function updateRoute() {
    if (location.pathname === path) return false;
    path = location.pathname;
    const c = comps(path);
    route = c.length === 0 ? 'feed'
      : c[0] === 'direct' ? (c[1] === 't' ? 'thread' : 'direct')
      : c[0] === 'explore' ? 'explore'
      : c[0] === 'stories' ? 'stories' : 'other';
    html.classList.toggle('calm-feed', route === 'feed');
    // In a chat the tab bar is hidden: no room kept for it under the composer.
    html.classList.toggle('calm-thread', route === 'thread');
    // Things hidden only on a tab's first page (see hideRootBack).
    // Off a moment later: the old header is still on screen when the route changes.
    const isRoot = () => route === 'feed' || path === '/direct/inbox/' || path === '/direct/';
    if (isRoot()) html.classList.add('calm-root');
    else setTimeout(() => { if (!isRoot()) html.classList.remove('calm-root'); }, 300);
    resetFeedEnd();
    container = null;
    return true;
  }

  // ---- Feed -----------------------------------------------------------------
  let container = null;
  function feedContainer() {
    if (container && container.isConnected) return container;
    const first = document.querySelector('main article');
    if (!first) return null;
    let el = first.parentElement;
    while (el && el.tagName !== 'MAIN') {
      if (el.querySelectorAll('article').length >= 2) return (container = el);
      el = el.parentElement;
    }
    return (container = first.parentElement);
  }
  const itemIn = (cont, node) => {
    let el = node;
    while (el && el.parentElement !== cont) el = el.parentElement;
    return el;
  };

  // End of the feed: an overlay card at the first post that is too old (or at
  // Instagram's own "caught up" block). Posts below are masked and the page
  // cannot be scrolled past the card, so nothing more gets loaded.
  let feedEnded = false, cutoffEl = null, endCard = null, endTop = 0;

  function resetFeedEnd() {
    feedEnded = false; cutoffEl = null; endTop = 0;
    if (endCard) { endCard.remove(); endCard = null; }
    html.classList.remove('calm-ended');
    for (const el of document.querySelectorAll('.calm-after')) el.classList.remove('calm-after');
  }
  // The post the feed ended at left the page (Instagram's list unmounts far
  // posts, or it was the previous page's post): find the end again.
  function recheckFeedEnd() {
    if (route !== 'feed' || !feedEnded || (cutoffEl && cutoffEl.isConnected) || !document.querySelector('main article')) return;
    dbg('feed end lost, looking again');
    resetFeedEnd();
    container = null;
    processNode(document.body);
  }

  function endFeedAt(el, why) {
    if (feedEnded || !el) return;
    feedEnded = true;
    cutoffEl = el;
    dbg('feed ended: ' + why);
    endCard = document.createElement('div');
    endCard.className = 'calm-end';
    endCard.innerHTML = '<div class="calm-end-emoji">👋</div>' +
      '<div class="calm-end-title">Nic dalšího tu není</div>' +
      '<div class="calm-end-sub">To jsou všechny nové příspěvky od lidí, které sleduješ.</div>';
    document.body.appendChild(endCard);
    html.classList.add('calm-ended');
    maskAfterCutoff();
    placeEndCard();
  }

  function maskAfterCutoff() {
    const cont = feedContainer();
    if (!feedEnded || !cont || !cutoffEl || !cutoffEl.isConnected) return;
    const start = itemIn(cont, cutoffEl) || cutoffEl;
    for (let el = start; el; el = el.nextElementSibling) el.classList.add('calm-after');
  }

  function placeEndCard() {
    if (!endCard) return;
    if (cutoffEl && cutoffEl.isConnected) endTop = cutoffEl.getBoundingClientRect().top + window.scrollY;
    endCard.style.top = Math.max(0, endTop) + 'px';
  }

  // The page never stays scrolled past the end card.
  function clampFeed() {
    if (!feedEnded || !endCard) return;
    const max = Math.max(0, endTop + endCard.offsetHeight + 110 - window.innerHeight); // + floating bar
    if (window.scrollY > max) window.scrollTo(0, max);
  }
  let clampQueued = false;
  window.addEventListener('scroll', () => {
    if (!feedEnded || clampQueued) return;
    clampQueued = true;
    requestAnimationFrame(() => {
      clampQueued = false;
      placeEndCard();
      clampFeed();
    });
  }, { passive: true });

  const tooOld = (art) => {
    const t = art.querySelector('time[datetime]');
    if (!t) return false;
    const ts = Date.parse(t.getAttribute('datetime'));
    return ts && Date.now() - ts > FEED_DAYS * 86400000;
  };

  function processFeedArticle(cont, art) {
    const item = (cont && itemIn(cont, art)) || art;
    if (feedEnded) {
      if (cutoffEl && cutoffEl.isConnected &&
          (cutoffEl.compareDocumentPosition(item) & Node.DOCUMENT_POSITION_FOLLOWING)) item.classList.add('calm-after');
      return;
    }
    if (tooOld(art)) { endFeedAt(item, 'post older than ' + FEED_DAYS + ' days'); return; }
    if (art.querySelector('a[href*="/reel/"], a[href*="/reels/"]:not([href*="/reels/audio/"])')) mask(item, 'Reel skrytý 🙂');
  }

  // Hide a "more posts / suggestions" block: the smallest ancestor that holds
  // several post links and is not the post or profile being viewed.
  // Hides the block that a "Suggested for you" / "More posts" heading starts.
  // The block must begin with that heading: otherwise we've climbed into a
  // parent that also holds real content (e.g. the whole notifications list).
  function hideSection(fromEl, heading) {
    let el = fromEl;
    for (let i = 0; i < 10 && el && el.tagName !== 'MAIN' && el !== document.body; i++) {
      const text = (el.textContent || '').trim();
      if (!text.startsWith(heading)) return;
      const links = el.querySelectorAll('a[href*="/p/"], a[href*="/reel/"]').length;
      const accounts = el.querySelectorAll('a[href^="/"] img').length;
      if ((links >= 3 || accounts >= 3) && !el.querySelector('header, article')) {
        dbg('section hidden: "' + heading + '" in ' + location.pathname);
        hide(el); return;
      }
      el = el.parentElement;
    }
  }

  // ---- Profile counts ----------------------------------------------------------
  // Instagram renders "Sledující (<block>269</block>)" in ~63px columns, which
  // breaks into three lines. Restyle as in the app: number on top, label below.
  function fixProfileCounts(root) {
    if (route !== 'other') return;
    for (const sp of root.querySelectorAll('section span[dir="auto"]:not(.calm-count)')) {
      const first = sp.firstChild, last = sp.lastChild, num = sp.querySelector(':scope > span');
      if (!num || !first || first.nodeType !== 3 || !/\(\s*$/.test(first.nodeValue)) continue;
      if (!/^[\d\s.,]+[\p{L}.]*$/u.test(num.textContent.trim())) continue;
      first.nodeValue = first.nodeValue.replace(/\s*\(\s*$/, '');
      if (last && last.nodeType === 3) last.nodeValue = last.nodeValue.replace(/^\s*\)\s*/, '');
      sp.classList.add('calm-count');
    }
  }

  // The top of a profile, laid out like in the app: the person's name beside
  // the picture (the username is in the title already), counts under it.
  let lastProfile = null, wentBack = 0;
  window.addEventListener('popstate', () => { wentBack = Date.now(); });
  function styleProfile() {
    const user = profileUser();
    html.classList.toggle('calm-profile', !!user);
    if (!user) { lastProfile = null; return; }
    const head = document.querySelector('main header');
    if (!head) return;
    const counts = [...head.querySelectorAll('.calm-count')];
    if (counts.length === 3) {
      let box = counts[0]; while (box !== head && !box.contains(counts[2])) box = box.parentElement;
      if (box !== head) box.setAttribute('data-calm-counts', '');
      for (const c of counts) {
        const t = c.firstChild, n = c.querySelector(':scope > span');
        if (!t || t.nodeType !== 3 || !n) continue;
        const num = n.textContent.trim(), v = t.nodeValue.trim();
        const one = num === '1', few = /^[234]$/.test(num);
        const want = /^příspěv/i.test(v) ? (one ? 'příspěvek' : few ? 'příspěvky' : 'příspěvků') : /^sleduji$/i.test(v) ? 'sledovaní' : v.toLowerCase();
        if (v !== want) t.nodeValue = want;
      }
    }
    const h2 = head.querySelector('h2');
    const title = document.querySelector('nav header');
    let first = null;
    for (const sec of head.querySelectorAll('section')) {
      if (sec.querySelector('h2, .calm-count')) continue;
      const sp = [...sec.querySelectorAll('span')].find((x) => x.textContent.trim());
      if (sp && !sp.closest('a, button, [role="button"]')) { first = sp; break; }
    }
    // Only a bold first line is a name; without one the username stays.
    if (h2 && title && first && title.textContent.includes(user) && h2.textContent.trim().startsWith(user) &&
        parseInt(getComputedStyle(first).fontWeight, 10) >= 600 && !first.closest('a, [role="button"]') && first.textContent.trim()) {
      const name = first.textContent.trim();
      if (h2.getAttribute('data-calm-name') !== name) h2.setAttribute('data-calm-name', name);
      first.classList.add('calm-hidden');
    }
    if (counts.length === 3 && !head.hasAttribute('data-calm-ready')) {
      head.setAttribute('data-calm-ready', '');
      // Opened from further down another page, it may start a little scrolled.
      if (user !== lastProfile && scrollY > 0 && scrollY < 150 && Date.now() - wentBack > 3000) scrollTo(0, 0);
      lastProfile = user;
    }
    // Threads advertises itself in the title bar with a red badge.
    for (const x of document.querySelectorAll('nav header a[href*="threads"]')) hide(x);
  }

  // ---- Instagram's own bottom chrome (the app has a native tab bar) ---------
  // Whatever is pinned to the bottom edge (tab bar, "open the app" banner,
  // their spacers) is hidden, except anything you type into.
  let usernameSent = false;
  function hideBottomChrome() {
    if (MODE !== 'main' || route === 'thread' || route === 'stories' || immersive) return;
    const w = window.innerWidth, h = window.innerHeight;
    const points = [[w / 2, h - 4], [w / 2, h - 28], [w / 2, h - 56], [20, h - 40], [w - 20, h - 40], [w - 20, h - 70]];
    for (const [x, y] of points) {
      for (const hit of document.elementsFromPoint(x, y)) {
        let fixed = null;
        for (let el = hit; el && el !== document.body && el !== html; el = el.parentElement) {
          const pos = getComputedStyle(el).position;
          if (pos === 'fixed' || pos === 'sticky') { fixed = el; break; }
        }
        if (!fixed || fixed.classList.contains('calm-end')) continue;
        const r = fixed.getBoundingClientRect();
        if (r.height > 140 || r.bottom < h - 90) continue;
        if (fixed.closest('[role="dialog"]') ||
            fixed.querySelector('input, textarea, [contenteditable="true"], video')) continue;
        // Only Instagram's tab bar, "open the app" banners and empty spacers:
        // its toasts ("Undo") and action bars must stay.
        const nav = !!fixed.querySelector('a[href="/direct/inbox/"], a[href="/explore/"]');
        const text = (fixed.textContent || '').trim();
        const banner = /(použít|otevřít|stáhnout|open|use|get)\s+(the\s+)?(aplikaci|app|instagram)/i.test(text);
        if (!nav && !banner && (text || fixed.querySelector('button, [role="button"], img, a'))) continue;
        if (nav) learnUsername(fixed);
        hide(fixed);
        dbg('bottom chrome hidden: h=' + Math.round(r.height) + ' text="' + fixed.innerText.slice(0, 40).replace(/\s+/g, ' ') + '"');
      }
    }
  }
  function learnUsername(scope) {
    if (usernameSent) return;
    for (const a of scope.querySelectorAll('a[href]')) {
      const c = comps(a.getAttribute('href') || '');
      if (c.length === 1 && !RESERVED.has(c[0].toLowerCase()) && a.querySelector('img')) {
        usernameSent = true; post({ type: 'username', name: c[0], avatar: a.querySelector('img').src }); return;
      }
    }
  }

  // ---- Reel pager lock -------------------------------------------------------
  // Instagram shows a reel sent in chat in its own swipeable viewer (often
  // without changing the URL). Any vertical, scroll-snapping scroller that
  // holds videos is such a pager: it stays locked on the reel you opened.
  // Only touchstart listens on the whole page (passive); the blocking
  // touchmove listener sits on the pager element alone.
  const notPager = new WeakMap(); // element -> time of last negative check
  const pagers = new Set();
  function isReelPager(el) {
    if (!el || el.nodeType !== 1) return false;
    if (el.__calmPager) return true;
    const checked = notPager.get(el);
    if (checked && Date.now() - checked < 1500) return false;
    let res = false;
    if (el.scrollHeight > el.clientHeight + 20) {
      const cs = getComputedStyle(el);
      const snap = /^(y|block|both)/.test(cs.scrollSnapType || ''); // not sideways carousels
      const scrollsY = /(auto|scroll)/.test(cs.overflowY) || el === document.scrollingElement;
      res = !!(snap && scrollsY && el.querySelector('video'));
    }
    if (!res) { notPager.set(el, Date.now()); return false; }
    el.__calmPager = true;
    pagers.add(el);
    // The position is remembered when your finger lands, not when the viewer
    // opens: Instagram scrolls to the right reel by itself first.
    el.__calmTouchEnd = 0;
    el.addEventListener('touchstart', (e) => {
      const t = e.touches[0]; el.__calmY = t.clientY; el.__calmX = t.clientX;
      el.__calmTop = el.scrollTop; el.__calmTouching = true;
    }, { passive: true });
    const endTouch = () => { el.__calmTouching = false; el.__calmTouchEnd = Date.now(); };
    el.addEventListener('touchend', endTouch, { passive: true });
    el.addEventListener('touchcancel', endTouch, { passive: true });
    el.addEventListener('touchmove', (e) => {
      const t = e.touches[0];
      // Comments opened over the reel scroll normally.
      for (let n = e.target; n && n !== el; n = n.parentElement) {
        if (n.scrollHeight > n.clientHeight + 4 && /(auto|scroll)/.test(getComputedStyle(n).overflowY)) return;
      }
      if (Math.abs(t.clientY - el.__calmY) > Math.abs(t.clientX - el.__calmX)) { e.preventDefault(); pagerToast(); }
    }, { passive: false });
    el.addEventListener('scroll', () => {
      const byFinger = el.__calmTouching || Date.now() - el.__calmTouchEnd < 1200;
      if (byFinger && el.__calmTop !== undefined && Math.abs(el.scrollTop - el.__calmTop) > 4) {
        el.scrollTop = el.__calmTop; pagerToast();
      }
    }, { passive: true });
    dbg('reel pager locked: ' + el.tagName + ' videos=' + el.querySelectorAll('video').length);
    reportChrome();
    return true;
  }
  let lastPagerToast = 0;
  function pagerToast() {
    const now = Date.now();
    if (now - lastPagerToast > 2500) {
      lastPagerToast = now;
      post({ type: 'blocked', reason: MODE === 'reel' ? 'Tady je jen tenhle jeden reel' : 'Další reels jsou vypnuté 🙂' });
    }
  }
  document.addEventListener('touchstart', (e) => {
    if (route === 'feed' && MODE === 'main') return;
    for (let el = e.target && e.target.nodeType === 1 ? e.target : null; el; el = el.parentElement) {
      if (isReelPager(el)) return;
    }
  }, { capture: true, passive: true });

  // ---- Chat keyboard: a quick swipe down just above it closes it ------------
  (() => {
    let sx = 0, sy = 0, st = 0, armed = false;
    const typing = () => {
      const a = document.activeElement;
      return a && a !== document.body && (a.isContentEditable || /^(INPUT|TEXTAREA)$/.test(a.tagName));
    };
    document.addEventListener('touchstart', (e) => {
      armed = false;
      if (route !== 'thread' || e.touches.length !== 1 || !typing()) return;
      const t = e.touches[0];
      if (document.activeElement.contains(e.target) || (e.target.closest && e.target.closest('form, [role="textbox"]'))) return;
      // Only the strip just above the keyboard (the keyboard itself never
      // reaches the page); higher up, scrolling the chat works as usual.
      const vv = window.visualViewport, visible = vv ? vv.height + vv.offsetTop : window.innerHeight;
      if (t.clientY < visible - Math.max(160, visible * 0.3)) return;
      sx = t.clientX; sy = t.clientY; st = Date.now(); armed = true;
    }, { passive: true, capture: true });
    document.addEventListener('touchmove', (e) => {
      if (!armed) return;
      const t = e.touches[0], dy = t.clientY - sy, dx = t.clientX - sx;
      if (dy > 24 && dy > Math.abs(dx) && Date.now() - st < 600) {
        armed = false;
        document.activeElement.blur();
        post({ type: 'dismissKeyboard' }); // the keyboard itself belongs to the app
        dbg('keyboard closed by swipe');
      }
    }, { passive: true, capture: true });
  })();

  // ---- Sound: never keep playing what you can't see ---------------------------
  const playing = new Set();
  // Debug: describe the full-screen viewer around a big video (reel in chat, stories).
  const described = new WeakSet();
  function describeViewer(v) {
    if (!window.__calmDebug || described.has(v)) return;
    const r = v.getBoundingClientRect();
    if (r.height < window.innerHeight * 0.5) return;
    described.add(v);
    const vs = getComputedStyle(v);
    const chain = [];
    for (let el = v, i = 0; el && el !== document.body && i < 14; el = el.parentElement, i++) {
      const cs = getComputedStyle(el), rr = el.getBoundingClientRect();
      chain.push(el.tagName.toLowerCase() + '{' + cs.position + ' ' + Math.round(rr.width) + 'x' + Math.round(rr.height) + '@' +
        Math.round(rr.left) + ',' + Math.round(rr.top) +
        (cs.transform !== 'none' ? ' tf' : '') + (cs.transitionDuration !== '0s' ? ' tr=' + cs.transitionProperty + '/' + cs.transitionDuration : '') +
        (cs.animationName !== 'none' ? ' an=' + cs.animationName + '/' + cs.animationDuration : '') +
        (cs.backgroundColor !== 'rgba(0, 0, 0, 0)' ? ' bg=' + cs.backgroundColor : '') +
        (cs.zIndex !== 'auto' ? ' z=' + cs.zIndex : '') + (el.getAttribute('role') ? ' role=' + el.getAttribute('role') : '') + '}');
    }
    dbg('VIEWER ' + route + ' video ' + Math.round(r.width) + 'x' + Math.round(r.height) + '@' + Math.round(r.top) +
      ' fit=' + vs.objectFit + ' natural=' + v.videoWidth + 'x' + v.videoHeight + ' vp=' + window.innerWidth + 'x' + window.innerHeight);
    dbg('VIEWER chain: ' + chain.join(' < '));
  }
  if (window.__calmDebug) {
    document.addEventListener('playing', (e) => { if (e.target instanceof HTMLVideoElement) setTimeout(() => describeViewer(e.target), 600); }, true);
  }
  if (window.__calmDebug) {
    document.addEventListener('error', (e) => {
      const v = e.target;
      if (v instanceof HTMLMediaElement) dbg('VIDEO ERROR ' + (v.error ? v.error.code + ':' + v.error.message : '?') + ' src=' + (v.currentSrc || '').slice(0, 50));
    }, true);
    document.addEventListener('stalled', (e) => { if (e.target instanceof HTMLMediaElement) dbg('VIDEO stalled'); }, true);
  }
  document.addEventListener('play', (e) => { if (e.target instanceof HTMLMediaElement) playing.add(e.target); }, true);

  // ---- Volume up = sound on ----------------------------------------------------
  // The app calls __calmSoundOn when a volume button is pressed. Unmute what is
  // playing on screen, and keep later videos unmuted until the app is left.
  let soundOn = false;
  const onScreen = (v) => {
    const r = v.getBoundingClientRect();
    return r.width > 40 && r.height > 40 && r.bottom > 0 && r.top < innerHeight && !v.closest('.calm-hidden, .calm-masked, .calm-after');
  };
  // Only mute wording: never "audio call", "original audio" or voice messages.
  const MUTE_LABEL = /(\bmute|unmute|audio is|toggle audio|ztlum|přepnout zvuk|zvuk (je )?(vyp|zap)|(vypn|zapn)\S* zvuk)/i;
  function unmute(v) {
    if (!v.muted) return;
    // Prefer Instagram's own speaker button, so its icon and state stay right.
    let box = v.parentElement;
    for (let i = 0; route !== 'thread' && i < 6 && box && v.muted; i++, box = box.parentElement) {
      const btn = [...box.querySelectorAll('button, [role="button"]')].find((b) => {
        const svg = b.querySelector('svg[aria-label]');
        return (svg && MUTE_LABEL.test(svg.getAttribute('aria-label'))) || MUTE_LABEL.test(b.getAttribute('aria-label') || '');
      });
      if (btn) { btn.click(); break; }
    }
    // Instagram may answer asynchronously; force it if it did not.
    setTimeout(() => { if (v.muted && soundOn) { v.muted = false; v.volume = 1; } }, 150);
  }
  window.__calmSoundOn = () => {
    soundOn = true;
    for (const v of document.querySelectorAll('video')) if (!v.paused && onScreen(v)) unmute(v);
    dbg('sound on (volume button)');
  };
  window.__calmSoundOff = () => { soundOn = false; };
  // Muted by hand again: respect it for the next videos too.
  let lastTouch = 0;
  document.addEventListener('touchend', () => { lastTouch = Date.now(); }, { passive: true, capture: true });
  document.addEventListener('volumechange', (e) => {
    if (soundOn && e.target.muted && Date.now() - lastTouch < 800) { soundOn = false; post({ type: 'soundOff' }); }
  }, true);
  document.addEventListener('play', (e) => {
    const v = e.target;
    if (soundOn && v instanceof HTMLVideoElement) setTimeout(() => { if (!v.paused && onScreen(v)) unmute(v); }, 200);
  }, true);
  document.addEventListener('pause', (e) => playing.delete(e.target), true);
  // Only stops what you could hear but no longer see. Never touches:
  //  - <audio> (voice messages have no size at all),
  //  - muted videos (stories/reels preload the next one silently, sometimes
  //    with no size yet; pausing those left them black when they came up).
  const shownOnce = new WeakSet(), hiddenTicks = new WeakMap();
  // Back in the app: forget stale "playing" state so nothing is wrongly paused,
  // and reload media that got stuck while iOS had the audio off.
  // Then goes on with the video that was on screen (not voice messages).
  let marked = [];
  window.__calmMarkPlaying = () => {
    const now = [...document.querySelectorAll('video')].filter((v) => !v.paused && !v.ended && onScreen(v));
    if (now.length) marked = now;
  };
  window.__calmResumeMedia = () => {
    for (const v of playing) if (v.paused) playing.delete(v);
    for (const v of document.querySelectorAll('video, audio')) {
      if (v.error) { try { v.load(); } catch (_) {} }
    }
    const again = marked;
    marked = [];
    // iOS may refuse at first, or say it plays while the picture stands still.
    const tryPlay = (left) => {
      for (const v of again) {
        if (!v.isConnected || v.ended || !onScreen(v)) continue;
        const at = v.currentTime;
        if (v.paused) { const p = v.play(); if (p) p.catch((e) => dbg('resume refused: ' + e.name)); }
        if (left) setTimeout(() => {
          if (v.isConnected && !v.paused && v.currentTime === at) { v.pause(); }
        }, 600);
      }
      if (left && again.length) setTimeout(() => tryPlay(left - 1), 700);
    };
    tryPlay(2);
    dbg('media resumed: ' + again.length);
  };
  function pauseOrphans() {
    for (const v of playing) {
      let gone = !v.isConnected;
      // In a chat, voice messages play through an invisible <video>: never
      // treat it as forgotten; leaving the chat removes it anyway.
      if (!gone && v instanceof HTMLVideoElement && !v.muted && route !== 'thread' && route !== 'direct') {
        if (v.closest('.calm-hidden, .calm-masked, .calm-after')) gone = true;
        else {
          const r = v.getBoundingClientRect();
          if (r.width > 0 && r.height > 0) { shownOnce.add(v); hiddenTicks.delete(v); }
          else if (shownOnce.has(v)) {
            const n = (hiddenTicks.get(v) || 0) + 1;
            hiddenTicks.set(v, n);
            gone = n >= 2;
          }
        }
      }
      if (gone) { try { v.pause(); } catch (_) {} playing.delete(v); dbg('paused orphan media'); }
    }
  }

  // ---- App chrome: full-screen viewers and chat threads -----------------------
  // immersive: stories / reel viewer -> black, no tab bar, no status bar.
  // bar: whether the app's tab bar should show (hidden inside a chat too).
  let immersive = false, lastChrome = '';
  function computeImmersive() {
    if (MODE !== 'main') return false;
    if (route === 'stories') return true;
    // Instagram's own full-screen video viewer (a reel opened in a chat).
    for (const d of document.querySelectorAll('[role="dialog"]')) {
      if (d.getBoundingClientRect().height > window.innerHeight * 0.8 && d.querySelector('video')) {
        // The chat's composer underneath sometimes keeps focus (keyboard over the reel).
        const a = document.activeElement;
        if (a && a !== document.body && !d.contains(a) && (a.isContentEditable || /INPUT|TEXTAREA/.test(a.tagName))) a.blur();
        return true;
      }
    }
    return false;
  }
  // ---- Share dialog as a bottom sheet (looks in calm.css) -----------------------
  const SHARE = '[role="dialog"][aria-label="Sdílet"], [role="dialog"][aria-label="Share"], [role="dialog"][aria-label="Přeposlat"], [role="dialog"][aria-label="Forward"]';
  const shareDialog = () => (MODE === 'main' ? document.querySelector(SHARE) : null);
  const sharePanel = () => {
    const d = shareDialog();
    return d && [...d.querySelectorAll('div')].slice(0, 6).find((x) => getComputedStyle(x).position === 'fixed');
  };
  let shareOn = false;
  function watchShare() {
    const on = !!shareDialog();
    if (on || ghost) clearDim(); // before it is ever painted
    if (on) {
      const p = sharePanel();
      if (p && !p.hasAttribute('data-calm-share')) p.setAttribute('data-calm-share', '');
      // Instagram left this one untranslated in the forward panel.
      for (const b of p ? buttonsOf(p) : []) if (b.textContent.trim() === 'Send' && !b.hasAttribute('data-calm-label')) b.setAttribute('data-calm-label', 'Odeslat');
      settle();
    }
    if (on !== shareOn) { shareOn = on; reportChrome(); }
  }
  // The sheet answers the tap at once, with grey circles until people load.
  let ghost = null, ghostSince = 0, settling = false;
  // Instagram blows its panel up from nothing and dims the page itself. Both
  // happen out of sight: ours covers it until the real one stands still.
  function clearDim() {
    for (const el of document.elementsFromPoint(innerWidth / 2, 8)) {
      if (el === html || el === document.body || el === ghost || el.hasAttribute('data-calm-clear') || el.offsetHeight < innerHeight * 0.9) continue;
      const m = /^rgba\(\d+, \d+, \d+, (0?\.\d+)\)$/.exec(getComputedStyle(el).backgroundColor);
      if (m) el.setAttribute('data-calm-clear', '');
    }
  }
  function settle() {
    if (settling) return;
    settling = true;
    const from = Date.now();
    const step = () => {
      clearDim();
      const p = sharePanel();
      const still = p && p.getBoundingClientRect().width > innerWidth * 0.95 && p.querySelector('img');
      if (ghost && still && Date.now() - ghostSince > 380) dropGhost();
      if ((ghost || (shareDialog() && !still)) && Date.now() - from < 6000) requestAnimationFrame(step);
      else settling = false;
    };
    step();
  }
  function dropGhost() { if (ghost) { ghost.remove(); ghost = null; html.classList.remove('calm-ghosting'); reportChrome(); } }
  function showGhost() {
    if (ghost || shareDialog()) return;
    ghost = document.createElement('div');
    ghostSince = Date.now();
    html.classList.add('calm-ghosting');
    ghost.className = 'calm-ghost';
    const sheet = document.createElement('div');
    for (let i = 0; i < 13; i++) sheet.appendChild(document.createElement('i'));
    ghost.appendChild(sheet);
    document.body.appendChild(ghost);
    const mine = ghost;
    setTimeout(() => { if (ghost === mine) dropGhost(); }, 5000);
    settle();
    reportChrome();
  }
  if (MODE === 'main') document.addEventListener('click', (e) => {
    if (route === 'thread' || route === 'direct' || route === 'stories' || !e.target.closest) return;
    const b = e.target.closest('button, [role="button"]'), s = b && b.querySelector('svg[aria-label]');
    if (s && b.closest('main') && /^(sdílet|share)$/i.test(s.getAttribute('aria-label'))) {
      if (!e.isTrusted) return; // our own click below
      e.preventDefault(); e.stopPropagation(); e.stopImmediatePropagation();
      if (ghost || shareDialog()) return;
      showGhost();
      // Let the sheet start sliding before Instagram gets busy.
      requestAnimationFrame(() => setTimeout(() => b.click(), 40));
    }
  }, true);
  function closeShare() {
    const p = sharePanel(), d = shareDialog();
    const x = d && [...d.querySelectorAll('[role="button"], button')].find((b) => /^(zavřít|close)$/i.test(b.getAttribute('aria-label') || (b.querySelector('svg') && b.querySelector('svg').getAttribute('aria-label')) || ''));
    if (!p || !x) return;
    p.style.transition = 'transform 0.22s ease-in';
    p.style.transform = 'translateY(100%)';
    p.classList.add('calm-closing');
    setTimeout(() => x.click(), 200);
  }
  if (MODE === 'main') {
    let y0 = null, dy = 0, t0 = 0;
    // A tap on the dimmed page above closes it, like any sheet.
    document.addEventListener('click', (e) => {
      const p = shareOn && sharePanel();
      if (!p || !e.isTrusted || e.clientY >= p.getBoundingClientRect().top) return;
      e.preventDefault(); e.stopPropagation(); e.stopImmediatePropagation();
      closeShare();
    }, true);
    document.addEventListener('touchstart', (e) => {
      const p = shareOn && sharePanel(); y0 = null;
      if (!p || e.touches.length !== 1) return;
      const y = e.touches[0].clientY - p.getBoundingClientRect().top;
      if (y >= 0 && y < 74) { y0 = e.touches[0].clientY; dy = 0; t0 = Date.now(); }
    }, { passive: true, capture: true });
    document.addEventListener('touchmove', (e) => {
      if (y0 === null) return;
      dy = Math.max(0, e.touches[0].clientY - y0);
      const p = sharePanel(); if (p) { p.style.transition = 'none'; p.style.animation = 'none'; p.style.transform = 'translateY(' + dy + 'px)'; }
    }, { passive: true, capture: true });
    const end = (e) => {
      if (y0 === null) return;
      y0 = null;
      if (e.type === 'touchend' && (dy > 120 || (dy > 30 && dy / (Date.now() - t0) > 0.5))) return closeShare();
      const p = sharePanel(); if (p && dy) { p.style.transition = 'transform 0.25s ease-out'; p.style.transform = 'none'; }
    };
    document.addEventListener('touchend', end, { passive: true, capture: true });
    document.addEventListener('touchcancel', end, { passive: true, capture: true });
  }

  // ---- Chat bubbles: mine or theirs, voice messages (looks in calm.css) --------
  function styleChat() {
    if (route !== 'thread') return;
    for (const b of document.querySelectorAll('[role="article"] [role="presentation"]:not([data-calm-b])')) {
      const r = b.getBoundingClientRect();
      if (!r.width) continue;
      const row = b.closest('[role="article"]').getBoundingClientRect();
      // Text runs wider before it wraps, like in the app: Instagram keeps an
      // empty strip for mouse buttons beside every message.
      if (b.querySelector(':scope > span')) {
        const art = b.closest('[role="article"]');
        for (const side of art.parentElement.children) {
          if (side !== art && !side.contains(art) && Math.abs(side.offsetWidth - 96) < 12) side.setAttribute('data-calm-side', '');
        }
      }
      b.setAttribute('data-calm-b', innerWidth - Math.max(r.right, row.right) < 30 && r.left > 60 ? 'out' : 'in');
    }
    for (const t of document.querySelectorAll('[role="article"] [role="timer"]:not([data-calm-voice])')) {
      t.setAttribute('data-calm-voice', '');
      const bubble = t.closest('[role="presentation"]');
      if (!bubble) continue;
      bubble.setAttribute('data-calm-v', '');
      // Playing = the wave moves. Instagram's button doesn't say so itself.
      const wave = bubble.querySelector('[role="slider"]');
      if (!wave) continue;
      let timer = 0, quietUntil = 0;
      const stop = () => { clearTimeout(timer); bubble.removeAttribute('data-calm-playing'); };
      new MutationObserver(() => {
        if (Date.now() < quietUntil) return;
        bubble.setAttribute('data-calm-playing', '');
        clearTimeout(timer); timer = setTimeout(stop, 700);
      }).observe(wave, { attributes: true, subtree: true, attributeFilter: ['style'] });
      bubble.addEventListener('click', (e) => {
        const b = e.target.closest('[role="button"][aria-label]');
        if (b && bubble.hasAttribute('data-calm-playing')) { quietUntil = Date.now() + 400; stop(); }
      }, true);
    }
  }

  // ---- Messages: hold for the menu, pull sideways to reply ---------------------
  // Instagram's web hides tiny mouse buttons beside every message. We draw the
  // app's menu ourselves and press those buttons, so Instagram does the work.
  const nap = (ms) => new Promise((r) => setTimeout(r, ms));
  const buttonsOf = (root) => [...root.querySelectorAll('[role="button"], button')];
  function messageButton(art, re) {
    const group = art.parentElement && art.parentElement.querySelector('[role="group"]');
    return group ? buttonsOf(group).find((b) => re.test(b.getAttribute('aria-label') || '')) : null;
  }
  const REACT = /^(reakc|react)/i, REPLY = /^(odpov|reply)/i, MORE = /^(další možnosti|more)/i;
  const buzz = () => post({ type: 'haptic' });

  /// Presses `button` and returns the popover it opens (kept out of sight).
  async function popover(button, isIt) {
    const old = new Set(document.querySelectorAll('[role="dialog"], [role="menu"]'));
    button.click();
    for (let i = 0; i < 160; i++) { // photos and voice messages take a while
      await nap(30);
      const p = [...document.querySelectorAll('[role="dialog"], [role="menu"]')].find((d) => !old.has(d) && isIt(d));
      if (p) return p;
    }
    return null;
  }
  async function closePopover(p, button) {
    document.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', code: 'Escape', keyCode: 27, bubbles: true }));
    await nap(60);
    if (p && p.isConnected && button) button.click();
    for (let i = 0; i < 20 && p && p.isConnected; i++) await nap(30);
  }

  const RED = /zrušit odesl|odstranit|nahlásit|unsend|remove|delete|report/i;
  const labelOf = (b) => { const s = [...b.querySelectorAll('span')].find((x) => x.textContent.trim() && !x.querySelector('svg')); return (s || b).textContent.trim(); };
  const readItems = (p) => buttonsOf(p).map((b) => ({ label: labelOf(b), icon: (b.querySelector('svg') || {}).outerHTML || '' })).filter((x) => x.label);
  const knownItems = { in: null, out: null };
  const loaded = (p) => { const l = readItems(p); return l.length > 0 && !l.some((x) => /^(načítá|loading)/i.test(x.label)); };
  const ARROW = '<svg viewBox="0 0 24 24"><path d="M9.500 5 3.500 11l6 6M4 11h10.500a6 6 0 0 1 6 6v2" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"/></svg>';

  let menu = null;
  function closeMenu(fast) {
    if (!menu) return;
    const m = menu; menu = null;
    m.classList.add('calm-out');
    setTimeout(() => m.remove(), fast ? 120 : 200);
  }
  function openMenu(art) {
    if (menu) return;
    const react = messageButton(art, REACT), reply = messageButton(art, REPLY), more = messageButton(art, MORE);
    if (!react && !reply && !more) return;
    buzz();
    if (document.activeElement && document.activeElement !== document.body) document.activeElement.blur();
    const r = art.getBoundingClientRect();
    const mine = innerWidth - r.right < r.left;
    const side = mine ? 'out' : 'in';
    const el = document.createElement('div');
    el.className = 'calm-menu ' + (mine ? 'calm-mine' : 'calm-theirs');
    const copy = document.createElement('div'); copy.className = 'calm-menu-msg';
    const twin = art.cloneNode(true);
    copy.appendChild(twin);
    // The wave of a voice message is an SVG mask: the copy needs its own ids.
    for (const n of twin.querySelectorAll('[id]')) {
      const id = n.id; n.id = id + '-calm';
      for (const u of twin.querySelectorAll('*')) for (const at of [...u.attributes]) {
        if (at.value === '#' + id) u.setAttribute(at.name, '#' + id + '-calm');
        else if (at.value.includes('#' + id + ')') || at.value.includes('#' + id + '"')) u.setAttribute(at.name, at.value.split('#' + id).join('#' + id + '-calm'));
      }
    }
    // Instagram rounds bubbles by their place in the list, which the copy left.
    const from = art.querySelectorAll('*'), to = twin.querySelectorAll('*');
    for (let i = 0; i < from.length && i < 200; i++) {
      const c = getComputedStyle(from[i]);
      if (c.borderRadius === '0px') continue;
      to[i].style.setProperty('border-radius', c.borderRadius, 'important');
      // WebKit paints the copy with square corners unless it is cut out.
      if (c.overflowY === 'hidden') to[i].style.setProperty('clip-path', 'inset(0 round ' + c.borderRadius + ')', 'important');
    }
    const pill = document.createElement('div'); pill.className = 'calm-menu-pill';
    const list = document.createElement('div'); list.className = 'calm-menu-list';
    el.append(copy, pill, list);
    menu = el;

    // Everything has to fit: a tall photo shrinks, the message moves if needed.
    const H = (window.visualViewport ? visualViewport.height : innerHeight), top = 12, bottom = 40;
    const place = () => {
      const listH = list.scrollHeight + 2, free = H - top - bottom - 54 - 20 - listH;
      const k = Math.min(1, Math.max(0.3, free / r.height)), h = r.height * k;
      const y = Math.min(Math.max(r.top, top + 64), H - bottom - listH - 10 - h);
      copy.style.transform = 'translateY(' + (y - r.top) + 'px) scale(' + k + ')';
      pill.style.top = (y - 64) + 'px';
      list.style.top = (y + h + 10) + 'px';
    };
    Object.assign(copy.style, { left: r.left + 'px', top: r.top + 'px', width: r.width + 'px', height: r.height + 'px', transformOrigin: mine ? '100% 0' : '0 0' });

    const run = async (work) => {
      closeMenu(true);
      html.classList.add('calm-busy');
      try { await work(); } finally { html.classList.remove('calm-busy'); }
    };
    if (react) {
      for (const e of ['❤️', '😂', '😮', '😢', '😡', '👍']) {
        const b = document.createElement('button'); b.textContent = e;
        b.onclick = () => run(async () => {
          const p = await popover(react, (d) => buttonsOf(d).some((x) => x.textContent.trim() === '😂'));
          const hit = p && buttonsOf(p).find((x) => x.textContent.trim().replace(/\ufe0f/g, '') === e.replace(/\ufe0f/g, ''));
          if (hit) hit.click(); else { await closePopover(p, react); post({ type: 'blocked', reason: 'Reakci se nepodařilo přidat' }); }
          await nap(250);
        });
        pill.appendChild(b);
      }
      const plus = document.createElement('button'); plus.className = 'calm-plus'; plus.textContent = '+';
      plus.setAttribute('aria-label', 'Další emoji');
      plus.onclick = () => run(async () => {
        const p = await popover(react, (d) => buttonsOf(d).some((x) => x.textContent.trim() === '😂'));
        const all = p && buttonsOf(p).find((x) => /emoji/i.test(x.getAttribute('aria-label') || (x.querySelector('svg') && x.querySelector('svg').getAttribute('aria-label')) || ''));
        if (all) all.click();
      });
      pill.appendChild(plus);
    } else pill.remove();

    let filledAt = 0;
    const add = (label, icon, act) => {
      const b = document.createElement('button');
      if (RED.test(label)) b.className = 'calm-red';
      const i = document.createElement('i'); i.innerHTML = icon; // Instagram's own icon markup
      const t = document.createElement('span'); t.textContent = label === 'Translate' ? 'Přeložit' : label;
      b.append(i, t); b.onclick = act; list.appendChild(b);
    };
    const fill = (items) => {
      list.textContent = ''; filledAt = Date.now();
      if (reply) add('Odpovědět', ARROW, () => { closeMenu(true); startReply(reply); });
      list.classList.toggle('calm-wait', !items); // keeps its place, shown once we know what this message allows
      for (const it of items || knownItems[side] || Array(5).fill({ label: '\u00a0', icon: '' })) add(it.label, it.icon, () => run(async () => {
        const p = await popover(more, (d) => readItems(d).some((x) => x.label === it.label));
        const hit = p && buttonsOf(p).find((x) => labelOf(x) === it.label);
        if (hit) hit.click(); else await closePopover(p, more);
      }));
      place();
    };
    document.body.appendChild(el);
    fill(null);
    // The finger that opened the menu is still down, and lifting it may count as
    // a click on whatever row is under it by now. Only a touch that began on the
    // open menu may press anything, and only the very button it began on.
    let pressed = null; // nor one that lands just as the rows change
    el.addEventListener('touchstart', (e) => { pressed = e.touches.length === 1 && Date.now() - filledAt > 300 ? (e.target.closest('button') || el) : null; }, { passive: true, capture: true });
    el.addEventListener('click', (e) => {
      const hit = e.target.closest('button') || el, ok = pressed === hit && hit.isConnected;
      pressed = null;
      if (ok && hit !== el) return;
      e.preventDefault(); e.stopImmediatePropagation();
      if (ok) closeMenu();
    }, true);
    el.addEventListener('touchmove', (e) => e.preventDefault(), { passive: false });

    // What can be done with this very message: ask Instagram, out of sight.
    if (more) (async () => {
      html.classList.add('calm-busy');
      setTimeout(() => { if (menu === el && list.classList.contains('calm-wait')) fill([]); }, 900); // at least the reply
      const p = await popover(more, loaded);
      const items = p ? readItems(p) : null;
      await closePopover(p, more);
      html.classList.remove('calm-busy');
      if (items) knownItems[side] = items;
      if (menu === el) fill(items || []);
    })(); else fill([]);
  }

  function startReply(reply) {
    reply.click();
    // Right here, while iOS still counts it as your touch: brings up the keyboard.
    const field = [...document.querySelectorAll('[role="textbox"][contenteditable="true"], textarea')].pop();
    if (field) field.focus();
  }

  if (MODE === 'main') {
    let g = null, swallow = 0;
    const THRESHOLD = 52;
    const drop = () => { if (g) { clearTimeout(g.timer); g = null; } };
    document.addEventListener('touchstart', (e) => {
      drop();
      if (route !== 'thread' || menu || e.touches.length !== 1 || !e.target.closest) return;
      const art = e.target.closest('[role="article"]');
      if (!art || !art.parentElement || !art.parentElement.querySelector('[role="group"]')) return;
      const t = e.touches[0];
      g = { art, x: t.clientX, y: t.clientY, dx: 0, mode: null, armed: false, slider: !!e.target.closest('[role="slider"]') };
      const mine = g;
      g.timer = setTimeout(() => { if (g === mine && !g.mode) { swallow = Date.now() + 1500; g = null; openMenu(art); } }, 380);
    }, { passive: true, capture: true });
    document.addEventListener('touchmove', (e) => {
      if (!g) return;
      const t = e.touches[0], dx = t.clientX - g.x, dy = t.clientY - g.y;
      if (!g.mode) {
        if (Math.hypot(dx, dy) < 9) return;
        clearTimeout(g.timer);
        if (g.slider || g.x < 24 || Math.abs(dx) < Math.abs(dy) * 1.4) return drop();
        const r = g.art.getBoundingClientRect();
        g.sign = Math.sign(dx);
        // To the right for everyone; your own messages also to the left.
        if (g.sign < 0 && innerWidth - r.right > r.left) return drop();
        g.mode = 'reply';
        g.icon = document.createElement('div'); g.icon.className = 'calm-reply-icon'; g.icon.innerHTML = ARROW;
        g.icon.style.top = (r.top + r.height / 2 - 15) + 'px';
        g.icon.style.left = (g.sign > 0 ? Math.max(8, r.left + 4) : innerWidth - 42) + 'px';
        document.body.appendChild(g.icon);
        g.art.style.transition = 'none';
      }
      const d = Math.max(0, dx * g.sign), pull = d < 70 ? d : 70 + (d - 70) * 0.2;
      g.art.style.transform = 'translateX(' + pull * g.sign + 'px)';
      const armed = pull >= THRESHOLD;
      if (armed && !g.armed) buzz();
      g.armed = armed;
      g.icon.style.opacity = Math.min(1, pull / THRESHOLD);
      g.icon.style.transform = 'scale(' + (armed ? 1 : 0.6 + 0.3 * pull / THRESHOLD) + ')';
    }, { passive: true, capture: true });
    const end = (e) => {
      if (Date.now() < swallow && menu) { if (e.cancelable) e.preventDefault(); swallow = 0; return; }
      if (!g) return;
      const s = g; drop();
      if (s.mode !== 'reply') return;
      if (e.cancelable) e.preventDefault(); // not a tap
      s.art.style.transition = 'transform 0.25s cubic-bezier(0.2, 0.9, 0.3, 1.2)';
      s.art.style.transform = '';
      setTimeout(() => { s.art.style.transition = ''; }, 260);
      s.icon.style.opacity = 0; setTimeout(() => s.icon.remove(), 200);
      const reply = e.type === 'touchend' && s.armed && messageButton(s.art, REPLY);
      if (reply) startReply(reply);
    };
    document.addEventListener('touchend', end, { passive: false, capture: true });
    document.addEventListener('touchcancel', end, { passive: false, capture: true });
  }

  // Stickers and GIFs: Instagram's floating card becomes a sheet. An empty one
  // slides up at once; the real one takes its place when it is ready.
  let stkGhost = null;
  function endStickerWait() {
    html.classList.remove('calm-stk-wait');
    if (stkGhost) { stkGhost.remove(); stkGhost = null; }
  }
  document.addEventListener('click', (e) => {
    if (MODE !== 'main' || route !== 'thread' || !e.target.closest) return;
    const b = e.target.closest('[role="button"], button');
    if (!b || !b.querySelector('svg[aria-label*="GIF"]') || b.closest('[role="dialog"]')) return;
    if (stkGhost || document.querySelector('[data-calm-stk]')) return;
    html.classList.add('calm-stk-wait');
    stkGhost = document.createElement('div'); stkGhost.className = 'calm-stk-ghost';
    document.body.appendChild(stkGhost);
    const mine = stkGhost;
    setTimeout(() => { if (stkGhost === mine) endStickerWait(); }, 4000);
  }, true);
  function styleStickers() {
    if (route !== 'thread') return;
    for (const d of document.querySelectorAll('[role="dialog"]:not([data-calm-stk])')) {
      if (!d.querySelector('input[placeholder*="amolep"], input[placeholder*="GIPHY"], input[placeholder*="ticker"], input[placeholder*="GIF"]')) continue;
      d.setAttribute('data-calm-stk', '');
      let box = d; while (box.parentElement && box.parentElement !== document.body && getComputedStyle(box).position !== 'fixed') box = box.parentElement;
      if (getComputedStyle(box).position === 'fixed') box.setAttribute('data-calm-stickers', '');
      const g = stkGhost; // let the slide finish first
      if (g) setTimeout(() => { if (stkGhost === g) endStickerWait(); }, 320);
    }
  }

  function reportChrome(force) {
    if (MODE !== 'main') return;
    immersive = computeImmersive();
    const dim = !!shareDialog() || !!ghost;
    const bar = !immersive && route !== 'thread' && !dim;
    const key = immersive + '/' + bar + '/' + dim;
    if (key !== lastChrome || force) { lastChrome = key; post({ type: 'chrome', immersive, bar, dim }); }
  }
  window.__calmReportChrome = reportChrome;

  // ---- Processing ------------------------------------------------------------
  function scanText(root) {
    // Messages are people's own words ("Vzhled", "Přidat účet"...): never hidden.
    if (route === 'thread' || route === 'direct') return;
    const w = document.createTreeWalker(root, NodeFilter.SHOW_TEXT);
    const cont = route === 'feed' ? feedContainer() : null;
    let n;
    while ((n = w.nextNode())) {
      const t = n.nodeValue.trim();
      if (t.length < 2 || t.length > 90) continue;
      const el = n.parentElement;
      if (!el) continue;

      if (matches(P.appearance, t) && !el.closest('h1, h2, header')) {
        hide(el.closest('a, button, [role="button"], [role="link"], [role="menuitem"]') || el); continue;
      }
      if (matches(P.accounts, t) && !el.closest('h1, h2') && !location.pathname.startsWith('/accounts/login')) {
        hide(el.closest('a, button, [role="button"], [role="link"], [role="menuitem"]') || el); continue;
      }
      if (matches(P.openApp, t)) { hide(el.closest('a, button, [role="button"]') || el); continue; }

      if (route === 'feed' && cont) {
        const art = el.closest('article');
        // Inside a post these words can be somebody's caption.
        if (!art && !feedEnded && (matches(P.caughtUp, t) || matches(P.suggestedPosts, t))) {
          endFeedAt(cont.contains(el) ? itemIn(cont, el) : el, '"' + t + '"'); continue;
        }
        // The "Sponsored" label sits in the post's header, right at its top.
        if ((matches(P.sponsored, t) || matches(P.suggested, t)) &&
            (!art || el.getBoundingClientRect().top - art.getBoundingClientRect().top < 90)) {
          const item = cont.contains(el) ? itemIn(cont, el) : el.closest('article');
          if (item) mask(item, 'Skryto 🙂');
        }
      } else if (route === 'other' && (matches(P.morePosts, t) || matches(P.suggested, t))) {
        hideSection(el, t);
      }
    }
  }

  function processNode(node) {
    if (node.nodeType === 3 && node.parentElement) { scanText(node.parentElement); return; }
    if (node.nodeType !== 1 || node.classList.contains('calm-end')) return;
    if (route === 'feed') {
      const cont = feedContainer();
      const arts = node.tagName === 'ARTICLE' ? [node] : node.querySelectorAll('article');
      for (const art of arts) processFeedArticle(cont, art);
      // The date or reel link can arrive after its post did.
      const host = arts.length ? null : node.closest('article');
      if (host) processFeedArticle(cont, host);
      if (feedEnded && cont && cont.contains(node) && cutoffEl && cutoffEl.isConnected &&
          (cutoffEl.compareDocumentPosition(node) & Node.DOCUMENT_POSITION_FOLLOWING)) {
        (itemIn(cont, node) || node).classList.add('calm-after');
      }
    }
    scanText(node);
    fixProfileCounts(node);
  }

  // The page's own "<" at the top of a tab's main page (feed, inbox) leads
  // nowhere useful: the app's tab bar does the navigating. Inside a chat or
  // a profile it stays, it's the only way back there.
  function hideRootBack() {
    const p = location.pathname;
    if (!(route === 'feed' || p === '/direct/inbox/' || p === '/direct/')) return;
    for (const svg of document.querySelectorAll('svg[aria-label]')) {
      if (!/^(zpět|back|předchozí)$/i.test(svg.getAttribute('aria-label') || '')) continue;
      const r = svg.getBoundingClientRect();
      if (r.top > 140 || r.left > 120 || r.width === 0) continue;
      if (svg.closest('.calm-root-only')) continue;
      const btn = svg.closest('a, button, [role="button"], [role="link"]');
      // Just the arrow: the feed's "< Sledují" is one button with the title.
      (btn && !btn.textContent.trim() ? btn : svg).classList.add('calm-root-only');
      dbg('root back arrow hidden');
    }
  }

  // Own profile and inbox: the "username ˅" title opens Instagram's account
  // switcher. CalmGram switches accounts itself, so the title is plain text.
  function hideAccountSwitcher() {
    const c = comps(location.pathname);
    const inbox = location.pathname === '/direct/inbox/' || location.pathname === '/direct/';
    if (!inbox && !(c.length === 1 && isProfile(c))) return;
    for (const svg of document.querySelectorAll('svg[aria-label]')) {
      if (!/(šip\w* dolů|chevron|down)/i.test(svg.getAttribute('aria-label') || '')) continue;
      const r = svg.getBoundingClientRect();
      if (r.top > 130 || r.width === 0 || svg.classList.contains('calm-hidden')) continue;
      const btn = svg.closest('button, [role="button"], a');
      if (!btn) continue;
      // Only the title. Other profiles' "Following ˅" button scrolls up here too.
      if (!inbox && !(btn.textContent || '').trim().toLowerCase().startsWith(c[0].toLowerCase())) continue;
      svg.classList.add('calm-hidden');
      btn.style.pointerEvents = 'none';
      // Same title size as in the chats.
      if (!inbox) {
        for (const t of btn.querySelectorAll('span, h1, h2, div')) {
          if (t.children.length === 0 && t.textContent.trim()) { t.style.fontSize = '20px'; t.style.fontWeight = '700'; t.style.whiteSpace = 'nowrap'; btn.style.whiteSpace = 'nowrap'; btn.style.maxWidth = 'none'; }
        }
      }
      dbg('account switcher title disabled');
    }
  }

  function fullPass() {
    processNode(document.body);
    hideRootBack();
    hideAccountSwitcher();
    maskAfterCutoff();
    placeEndCard();
    hideBottomChrome();
    if (window.__calmDebug) setTimeout(summary, 2500);
  }

  // Debug: what the page looks like, to tune selectors without seeing it.
  function summary() {
    const q = (s) => document.querySelectorAll(s).length;
    if (isProfile(comps(location.pathname))) {
      const user = comps(location.pathname)[0];
      const tabs = [...document.querySelectorAll('a[href]')].filter((a) => new RegExp('^/' + user + '/(reposts/|tagged/)?$').test(a.getAttribute('href')));
      dbg('PROFILE tabs: ' + tabs.map((a) => { const r = a.getBoundingClientRect(); return a.getAttribute('href') + ' role=' + a.getAttribute('role') + ' sel=' + a.getAttribute('aria-selected') + ' @' + Math.round(r.left) + ',' + Math.round(r.top) + ' ' + Math.round(r.width) + 'x' + Math.round(r.height); }).join(' | '));
      const tile = document.querySelector('main a[href*="/p/"], main a[href*="/reel/"]');
      const chain = [];
      for (let el = tile, i = 0; el && el.tagName !== 'MAIN' && i < 8; el = el.parentElement, i++) {
        const r = el.getBoundingClientRect(), cs = getComputedStyle(el);
        chain.push(el.tagName.toLowerCase() + '{' + cs.display + ' ' + Math.round(r.width) + 'x' + Math.round(r.height) + '@' + Math.round(r.top) + ' kids=' + el.children.length + '}');
      }
      dbg('PROFILE grid chain: ' + chain.join(' < '));
      const tl = tabs[0] && tabs[0].parentElement;
      dbg('PROFILE tablist: ' + (tl ? tl.tagName + ' role=' + tl.getAttribute('role') + ' parentRole=' + (tl.parentElement && tl.parentElement.getAttribute('role')) : '-'));
    }
    const vids = [...document.querySelectorAll('video')].filter((v) => v.getBoundingClientRect().height > 100);
    for (const v of vids.slice(0, 2)) {
      dbg('VIDEO src=' + (v.currentSrc || v.src || '(none)').slice(0, 50) + ' sources=' + v.querySelectorAll('source').length +
        ' ready=' + v.readyState + ' net=' + v.networkState + ' err=' + (v.error ? v.error.code + ':' + v.error.message : '-') +
        ' paused=' + v.paused + ' muted=' + v.muted + ' t=' + v.currentTime.toFixed(1) +
        ' MSE=' + (typeof MediaSource) + ' MMS=' + (typeof ManagedMediaSource) + ' remote=' + v.disableRemotePlayback);
    }
    dbg('page ' + location.pathname + location.search + ' route=' + route + ' articles=' + q('article') +
      ' masked=' + q('.calm-masked') + ' hidden=' + q('.calm-hidden') + ' after=' + q('.calm-after') +
      ' videos=' + q('video') + ' dialogs=' + q('[role="dialog"]') + ' feedEnded=' + feedEnded +
      ' immersive=' + immersive + ' height=' + document.documentElement.scrollHeight);
  }

  // Tell the app when real content is on screen (it hides the loading cover).
  let readySent = false, mainSince = 0;
  function checkReady() {
    if (readySent || MODE === 'comments') return; // the sheet reports itself
    const splash = document.getElementById('splash-screen');
    const splashVisible = splash && splash.getBoundingClientRect().height > 0 &&
      getComputedStyle(splash).display !== 'none';
    if (!splashVisible && document.querySelector('main, [role="main"], form, article')) {
      // The feed counts once it has posts (or after a while without any).
      if (!mainSince) { mainSince = Date.now(); setTimeout(checkReady, 1600); }
      if (route === 'feed' && !document.querySelector('main article') && Date.now() - mainSince < 1500) return;
      readySent = true;
      hideBottomChrome(); hideRootBack(); hideAccountSwitcher();
      requestAnimationFrame(() => post({ type: 'ready' }));
    }
  }

  // SPA route changes.
  // Sideways drags on the grid belong to us, up and down to the page. Declared
  // up front, so the touch listeners can be passive and scrolling stays smooth.
  function prepareProfile() {
    styleProfile();
    const panel = profileUser() && profilePanel(profileTabs());
    if (panel && panel.style.touchAction !== 'pan-y') panel.style.touchAction = 'pan-y';
    // No empty slot in the tab row where the Reels tab was.
    hideReelsSlot();
  }
  // Both run before the page is painted, so neither is ever seen.
  function hideWebBar() {
    if (MODE !== 'main' || route === 'thread') return;
    for (const a of document.querySelectorAll('a[href="/direct/inbox/"]')) {
      if (a.closest('.calm-hidden')) continue;
      if (a.getBoundingClientRect().top > innerHeight - 120) { hideBottomChrome(); return; }
    }
  }
  function hideReelsSlot() {
    const user = profileUser();
    if (!user) return;
    const others = 'a[href$="/tagged/"], a[href$="/reposts/"]';
    for (const a of document.querySelectorAll('a[href="/' + user + '/reels/"]')) {
      if (a.parentElement && a.parentElement.closest('.calm-hidden')) continue;
      let slot = a;
      for (let i = 0; i < 4 && slot.parentElement && !slot.parentElement.querySelector(others); i++) slot = slot.parentElement;
      if (slot !== a && slot.parentElement && slot.parentElement.querySelector(others)) hide(slot);
    }
  }
  const afterRoute = () => { fullPass(); pauseOrphans(); reportChrome(); enterTab(); };
  const onRoute = () => { if (updateRoute()) requestAnimationFrame(afterRoute); };
  for (const k of ['pushState', 'replaceState']) {
    const orig = history[k];
    history[k] = function () { const r = orig.apply(this, arguments); onRoute(); return r; };
  }
  window.addEventListener('popstate', onRoute);

  let chromeQueued = false;
  new MutationObserver((records) => {
    watchShare(); styleChat(); styleStickers(); styleProfile(); hideReelsSlot(); hideWebBar();
    if (updateRoute()) { afterRoute(); checkReady(); return; }
    let removed = false;
    for (const r of records) {
      for (const n of r.addedNodes) processNode(n);
      if (r.removedNodes.length) removed = true;
    }
    if (removed) { pauseOrphans(); recheckFeedEnd(); }
    checkReady();
    if (!chromeQueued) {
      // Layout-reading work, at most a few times per second.
      chromeQueued = true;
      setTimeout(() => { chromeQueued = false; reportChrome(); hideBottomChrome(); hideRootBack(); hideAccountSwitcher(); }, 250);
    }
  }).observe(html, { childList: true, subtree: true });

  // The app paints its own surfaces (status bar area, loading screen) in
  // exactly Instagram's background color, so there is no visible seam.
  let lastBg = '';
  function reportBg() {
    for (const el of [document.body, html]) {
      const c = el && getComputedStyle(el).backgroundColor;
      if (c && c !== 'rgba(0, 0, 0, 0)' && c !== 'transparent') {
        const key = c + '/' + !!window.__calmDark;
        if (key !== lastBg) { lastBg = key; post({ type: 'bg', color: c, dark: !!window.__calmDark }); }
        return;
      }
    }
  }
  if (window.__calmSetDark) {
    const set = window.__calmSetDark;
    window.__calmSetDark = (on) => { set(on); requestAnimationFrame(reportBg); };
  }
  setTimeout(reportBg, 300);
  let ticks = 0;
  setInterval(() => {
    for (const el of pagers) if (!el.isConnected) pagers.delete(el);
    prepareProfile(); recheckFeedEnd();
    if (feedEnded) { placeEndCard(); clampFeed(); }
    if (playing.size) pauseOrphans(); if (pagers.size || immersive) reportChrome();
    if (ticks++ % 5 === 0) reportBg();
  }, 1000);

  updateRoute();
  fullPass();
  reportChrome(true);
  checkReady();
})();
