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
  const FEED_DAYS = 3; // the feed ends at posts older than this
  const html = document.documentElement;
  if (MODE === 'reel') html.classList.add('calm-reel');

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
    'invites', 'm', 'meta-verified', 'signup', 'terms', 'logout', 'saved']);
  const TABS = new Set(['tagged', 'followers', 'following', 'saved', 'guides', 'feed']);
  const comps = (p) => p.split('/').filter(Boolean);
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

  document.addEventListener('click', (e) => {
    const a = e.target && e.target.closest ? e.target.closest('a[href]') : null;
    if (!a) return;
    let u;
    try { u = new URL(a.getAttribute('href'), location.href); } catch (_) { return; }
    if (!/(^|\.)instagram\.com$/i.test(u.hostname)) return;
    const c = comps(u.pathname);
    const from = comps(location.pathname);
    const stop = () => { e.preventDefault(); e.stopPropagation(); e.stopImmediatePropagation(); dbg('click intercepted: ' + u.pathname); };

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
    if (c[0] === 'explore' && c[1] !== 'search') {
      stop();
      if (c.length === 1) post({ type: 'switchTab', tab: 'search' });
      else post({ type: 'blocked', reason: EXPLORE_OFF });
      return;
    }
    // Chat links from other tabs open in the Messages tab (like the real app).
    if (c[0] === 'direct' && TAB && TAB !== 'messages') {
      stop(); post({ type: 'switchTab', tab: 'messages', href: u.pathname + u.search });
    }
  }, true);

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
      '<div class="calm-end-sub">Viděl jsi všechny nové příspěvky od lidí, které sleduješ.</div>';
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

  let clampQueued = false;
  window.addEventListener('scroll', () => {
    if (!feedEnded || clampQueued) return;
    clampQueued = true;
    requestAnimationFrame(() => {
      clampQueued = false;
      placeEndCard();
      const max = endTop + endCard.offsetHeight + 110 - window.innerHeight; // + floating bar
      if (max > 0 && window.scrollY > max) window.scrollTo(0, max);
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
    if (art.querySelector('a[href*="/reel/"], a[href*="/reels/"]')) mask(item, 'Reel skrytý 🙂');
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
        learnUsername(fixed);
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
        usernameSent = true; post({ type: 'username', name: c[0] }); return;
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
      const snap = cs.scrollSnapType && cs.scrollSnapType !== 'none';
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
  document.addEventListener('pause', (e) => playing.delete(e.target), true);
  // Only stops what you could hear but no longer see. Never touches:
  //  - <audio> (voice messages have no size at all),
  //  - muted videos (stories/reels preload the next one silently, sometimes
  //    with no size yet; pausing those left them black when they came up).
  const shownOnce = new WeakSet(), hiddenTicks = new WeakMap();
  function pauseOrphans() {
    for (const v of playing) {
      let gone = !v.isConnected;
      if (!gone && v instanceof HTMLVideoElement && !v.muted) {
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
  function reportChrome(force) {
    if (MODE !== 'main') return;
    immersive = computeImmersive();
    const bar = !immersive && route !== 'thread';
    const key = immersive + '/' + bar;
    if (key !== lastChrome || force) { lastChrome = key; post({ type: 'chrome', immersive, bar }); }
  }
  window.__calmReportChrome = reportChrome;

  // ---- Processing ------------------------------------------------------------
  function scanText(root) {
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
      if (matches(P.openApp, t)) { hide(el.closest('a, button, [role="button"]') || el); continue; }

      if (route === 'feed' && cont) {
        if (!feedEnded && (matches(P.caughtUp, t) || matches(P.suggestedPosts, t))) {
          endFeedAt(cont.contains(el) ? itemIn(cont, el) : el, '"' + t + '"'); continue;
        }
        if (matches(P.sponsored, t) || matches(P.suggested, t)) {
          const item = cont.contains(el) ? itemIn(cont, el) : el.closest('article');
          if (item) mask(item, 'Skryto 🙂');
        }
      } else if (route === 'other' && (matches(P.morePosts, t) || matches(P.suggested, t))) {
        hideSection(el, t);
      }
    }
  }

  function processNode(node) {
    if (node.nodeType !== 1 || node.classList.contains('calm-end')) return;
    if (route === 'feed') {
      const cont = feedContainer();
      const arts = node.tagName === 'ARTICLE' ? [node] : node.querySelectorAll('article');
      for (const art of arts) processFeedArticle(cont, art);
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
      if (svg.classList.contains('calm-hidden')) continue;
      const btn = svg.closest('a, button, [role="button"], [role="link"]');
      // Just the arrow: the feed's "< Sledují" is one button with the title.
      if (btn && !btn.textContent.trim()) hide(btn); else hide(svg);
      dbg('root back arrow hidden');
    }
  }

  function fullPass() {
    processNode(document.body);
    hideRootBack();
    maskAfterCutoff();
    placeEndCard();
    hideBottomChrome();
    if (window.__calmDebug) setTimeout(summary, 2500);
  }

  // Debug: what the page looks like, to tune selectors without seeing it.
  function summary() {
    const q = (s) => document.querySelectorAll(s).length;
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
  let readySent = false;
  function checkReady() {
    if (readySent) return;
    const splash = document.getElementById('splash-screen');
    const splashVisible = splash && splash.getBoundingClientRect().height > 0 &&
      getComputedStyle(splash).display !== 'none';
    if (!splashVisible && document.querySelector('main, [role="main"], form, article')) {
      readySent = true;
      requestAnimationFrame(() => post({ type: 'ready' }));
    }
  }

  // SPA route changes.
  const afterRoute = () => { fullPass(); pauseOrphans(); reportChrome(); };
  const onRoute = () => { if (updateRoute()) requestAnimationFrame(afterRoute); };
  for (const k of ['pushState', 'replaceState']) {
    const orig = history[k];
    history[k] = function () { const r = orig.apply(this, arguments); onRoute(); return r; };
  }
  window.addEventListener('popstate', onRoute);

  let chromeQueued = false;
  new MutationObserver((records) => {
    if (updateRoute()) { afterRoute(); checkReady(); return; }
    let removed = false;
    for (const r of records) {
      for (const n of r.addedNodes) processNode(n);
      if (r.removedNodes.length) removed = true;
    }
    if (removed) pauseOrphans();
    checkReady();
    if (!chromeQueued) {
      // Layout-reading work, at most a few times per second.
      chromeQueued = true;
      setTimeout(() => { chromeQueued = false; reportChrome(); hideBottomChrome(); hideRootBack(); }, 250);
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
  setInterval(() => { if (playing.size) pauseOrphans(); if (pagers.size || immersive) reportChrome(); reportBg(); }, 1000);

  updateRoute();
  fullPass();
  reportChrome(true);
  checkReady();
})();
