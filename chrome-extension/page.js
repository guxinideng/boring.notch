// 在网页自己的环境里运行：找到正在出声的视频或音频，读出标题、封面、进度，并执行播放控制。
(() => {
  const MARK = Symbol.for('boring-notch');
  if (window[MARK]) return;
  Object.defineProperty(window, MARK, { value: true });

  const known = new WeakSet();
  const actions = new Map();
  let active = null;
  let last = '';
  let lastTime = 0;
  let lastAt = 0;

  // ---- 找到正在出声的播放器 ----
  const audible = (el) => !el.paused && !el.ended && !el.muted && el.volume > 0
    // 几秒的提示音不算
    && !(Number.isFinite(el.duration) && el.duration < 5);

  const EVENTS = ['play', 'playing', 'pause', 'ended', 'seeked', 'ratechange', 'durationchange', 'volumechange', 'emptied'];
  function watch(el) {
    if (!(el instanceof HTMLMediaElement) || known.has(el)) return;
    known.add(el);
    for (const name of EVENTS) el.addEventListener(name, () => consider(el));
    consider(el);
  }
  function consider(el) {
    if (audible(el)) active = el;
    if (el === active) report();
  }
  for (const name of ['play', 'playing', 'volumechange']) document.addEventListener(name, (e) => watch(e.target), true);

  // 有些网站的播放器不在页面里（只放声音），只能在它开始播放时认出来。
  const wrap = (object, name, before) => {
    if (!object || typeof object[name] !== 'function') return;
    object[name] = new Proxy(object[name], {
      apply(target, self, args) {
        try { before(self, args); } catch { /* 不能影响网页本身 */ }
        return Reflect.apply(target, self, args);
      },
    });
  };
  wrap(HTMLMediaElement.prototype, 'play', (el) => watch(el));
  if ('mediaSession' in navigator) {
    wrap(MediaSession.prototype, 'setActionHandler', (_, [action, handler]) => {
      if (handler) actions.set(action, handler); else actions.delete(action);
    });
  }

  // ---- 读出正在播放的内容 ----
  const text = (root, selector) => root?.querySelector(selector)?.textContent.trim() ?? '';
  const host = location.hostname;
  const isYouTube = /(^|\.)youtube(-nocookie)?\.com$/.test(host) && host !== 'music.youtube.com';
  const isDouyin = /(^|\.)douyin\.com$/.test(host);

  const youTubePlayer = () => {
    const player = active?.closest('.html5-video-player');
    return typeof player?.getVideoData === 'function' ? player : null;
  };

  function fromYouTube() {
    const data = youTubePlayer()?.getVideoData();
    if (!data?.title) return null;
    return {
      title: data.title, artist: data.author ?? '',
      artworkURL: data.video_id ? `https://i.ytimg.com/vi/${encodeURIComponent(data.video_id)}/mqdefault.jpg` : '',
    };
  }

  const douyinItem = () => active?.closest('[data-e2e="feed-active-video"], [data-e2e="feed-item"], [data-e2e="feed-live"]')
    ?? document.querySelector('[data-e2e="feed-active-video"]');

  function fromDouyin() {
    const item = douyinItem();
    const desc = item?.querySelector('[data-e2e="video-desc"]');
    const artist = text(item, '[data-e2e="feed-video-nickname"], [data-e2e="live-room-nickname"]').replace(/^@/, '');
    if (!desc && !artist) return null;
    const copy = desc?.cloneNode(true);
    copy?.querySelectorAll('button').forEach((b) => b.remove());
    const full = copy?.textContent.trim() ?? '';
    // 话题标签放在标题里没有用，除非整条只有话题。
    const title = full.replace(/#[^\s#]+/g, '').trim() || full || `${artist} 的视频`;
    const cover = [...item.querySelectorAll('img')].find((i) => i.naturalWidth >= 200 && /^https?:/.test(i.src));
    return { title, artist, artworkURL: active.poster || cover?.src || '' };
  }

  function fromPage() {
    const meta = navigator.mediaSession?.metadata;
    const size = (a) => Math.max(0, ...(a.sizes ?? '').split(/\s+/).map((s) => parseInt(s, 10) || 0));
    const art = [...(meta?.artwork ?? [])].sort((a, b) => size(b) - size(a))[0]?.src;
    // 分享用的封面可能还是上一页的，网址对得上才用。
    const property = (name) => document.querySelector(`meta[property="${name}"]`)?.content ?? '';
    let shared = '';
    try {
      if (new URL(property('og:url'), location.href).pathname === location.pathname && property('og:url')) shared = property('og:image');
    } catch { /* 网址写错就不用 */ }
    // 嵌在别的网页里时，用外层网页的标题更准，由 background.js 补上。
    const pageTitle = window === window.top ? document.title : '';
    return {
      title: meta?.title || pageTitle, artist: meta?.artist ?? '', album: meta?.album ?? '',
      artworkURL: art || active.poster || shared,
    };
  }

  const seconds = (s) => s.split(':').reduce((total, part) => total * 60 + Number(part), 0);
  function duration() {
    if (Number.isFinite(active.duration)) return active.duration;
    // 播放器不给总时长时，找它旁边写着的“00:02 / 02:39”。
    let node = active.parentElement;
    for (let depth = 0; node && depth < 8; depth += 1, node = node.parentElement) {
      if (node.textContent.length > 20000) break;
      const match = node.textContent.match(/\d{1,2}(?::\d{2}){1,2}\s*\/\s*(\d{1,2}(?::\d{2}){1,2})/);
      if (match) return seconds(match[1]);
    }
    return 0;
  }

  const youTubeNext = () => {
    const button = youTubePlayer()?.querySelector('.ytp-next-button');
    return button && getComputedStyle(button).display !== 'none' ? button : null;
  };

  function snapshot() {
    // 离开播放页后播放器会被清空或移除
    if (!active || active.readyState === 0 && active.paused) return null;
    const info = (isYouTube && fromYouTube()) || (isDouyin && fromDouyin()) || fromPage();
    const total = duration();
    const url = (() => { try { return info.artworkURL ? new URL(info.artworkURL, document.baseURI).href : ''; } catch { return ''; } })();
    return {
      title: info.title.slice(0, 500), artist: info.artist.slice(0, 200), album: (info.album ?? '').slice(0, 200),
      artworkURL: url, duration: total, rate: active.playbackRate, playing: audible(active),
      canNext: actions.has('nexttrack') || isDouyin || Boolean(youTubeNext()),
      canPrevious: actions.has('previoustrack') || isDouyin || total > 0,
    };
  }

  function report() {
    const state = snapshot();
    const now = performance.now();
    const key = JSON.stringify(state);
    if (!state) {
      active = null;
      if (last === key) return;
    }
    const time = active?.currentTime ?? 0;
    const expected = lastTime + (state?.playing ? (now - lastAt) / 1000 * state.rate : 0);
    if (key === last && Math.abs(time - expected) < 1.5) return;
    last = key; lastTime = time; lastAt = now;
    document.dispatchEvent(new CustomEvent('boring-notch-state', { detail: JSON.stringify(state && { ...state, time }) }));
  }

  // ---- 执行刘海发来的控制 ----
  const pressKey = (key, keyCode) => document.dispatchEvent(
    new KeyboardEvent('keydown', { key, code: key, keyCode, which: keyCode, bubbles: true }));

  document.addEventListener('boring-notch-command', (event) => {
    let command;
    try { command = JSON.parse(event.detail); } catch { return; }
    if (!active) return;
    switch (command.name) {
      case 'play': active.play()?.catch(() => {}); break;
      case 'pause': active.pause(); break;
      case 'toggle': if (active.paused) active.play()?.catch(() => {}); else active.pause(); break;
      case 'seek': if (Number.isFinite(command.time)) active.currentTime = command.time; break;
      case 'next':
        if (actions.has('nexttrack')) actions.get('nexttrack')({ action: 'nexttrack' });
        else if (isDouyin) pressKey('ArrowDown', 40);
        else youTubeNext()?.click();
        break;
      case 'previous':
        if (actions.has('previoustrack')) actions.get('previoustrack')({ action: 'previoustrack' });
        else if (isDouyin) pressKey('ArrowUp', 38);
        else active.currentTime = 0;
        break;
    }
    setTimeout(report, 100);
  });

  // 扩展重新加载，或从上一页返回时，重新报一次。
  const resend = () => { last = ''; if (active) report(); };
  document.addEventListener('boring-notch-hello', resend);
  addEventListener('pageshow', (event) => { if (event.persisted) resend(); });

  // 扩展装上时网页可能已经在播放
  const scan = () => document.querySelectorAll('video, audio').forEach(watch);
  if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', scan); else scan();
  // 标题常常比播放晚一点更新，换视频时也不一定有播放事件。
  setInterval(() => { if (active) report(); }, 1000);
})();
