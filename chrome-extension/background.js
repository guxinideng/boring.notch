// 从所有网页里挑出当前在播的那一个，交给本机的 Boring Notch，并把控制命令送回那个网页。
const ADDRESS = 'ws://127.0.0.1:47653';
const sources = new Map();
let counter = 0;
let socket = null;
let retry = null;
let revision = 0;
let sentArtwork = null;
const artwork = new Map();

const isOpen = () => socket?.readyState === WebSocket.OPEN;

// 正在播的优先；都在播或都停了，就取最后开始播的。
function current() {
  return [...sources.values()].filter((s) => s.state)
    .sort((a, b) => Number(b.state.playing) - Number(a.state.playing) || b.started - a.started)[0] ?? null;
}

const cleanTitle = (title) => title.replace(/^\(\d+\+?\)\s*/, '')
  .replace(/\s*[-–|_]\s*(YouTube|哔哩哔哩.*|bilibili.*)$/i, '').trim();

function browserName() {
  const brands = navigator.userAgentData?.brands.map((b) => b.brand) ?? [];
  return ['Microsoft Edge', 'Brave', 'Opera', 'Vivaldi'].find((name) => brands.includes(name)) ?? 'Google Chrome';
}

async function loadArtwork(url) {
  let data = null;
  try {
    const response = await fetch(url, { signal: AbortSignal.timeout(8000) });
    const bitmap = await createImageBitmap(await response.blob());
    const scale = Math.min(1, 480 / Math.max(bitmap.width, bitmap.height));
    const canvas = new OffscreenCanvas(Math.max(1, Math.round(bitmap.width * scale)), Math.max(1, Math.round(bitmap.height * scale)));
    canvas.getContext('2d').drawImage(bitmap, 0, 0, canvas.width, canvas.height);
    const bytes = new Uint8Array(await (await canvas.convertToBlob({ type: 'image/jpeg', quality: 0.9 })).arrayBuffer());
    let binary = '';
    for (let i = 0; i < bytes.length; i += 8192) binary += String.fromCharCode(...bytes.subarray(i, i + 8192));
    data = btoa(binary);
  } catch { /* 没有封面也能用 */ }
  artwork.set(url, data);
  if (artwork.size > 20) artwork.delete(artwork.keys().next().value);
}

async function publish() {
  updateBadge();
  if (!isOpen()) return connect();
  const mine = ++revision;
  const source = current();
  if (!source) {
    sentArtwork = null;
    return socket.send(JSON.stringify({ state: null, browser: browserName() }));
  }
  const url = source.state.artworkURL;
  if (url && !artwork.has(url)) {
    const loading = loadArtwork(url);
    // 稍等封面，让标题和封面一起换；太慢就先换标题。
    const ready = await Promise.race([loading.then(() => true), new Promise((r) => setTimeout(() => r(false), 700))]);
    if (!ready) loading.then(publish);
    if (mine !== revision || !isOpen()) return;
  }
  const { at, ...state } = source.state;
  if (state.playing) state.time += (Date.now() - at) / 1000 * state.rate;
  state.title = cleanTitle(state.title || (await chrome.tabs.get(source.tabId).catch(() => null))?.title || '');
  if (mine !== revision || !isOpen()) return;
  const data = artwork.get(url) ?? null;
  const key = data && url;
  const message = { state, browser: browserName(), artworkKey: key };
  if (key && key !== sentArtwork) message.artwork = data;
  sentArtwork = key;
  socket.send(JSON.stringify(message));
}

function updateBadge() {
  const lost = sources.size > 0 && !isOpen();
  chrome.action.setBadgeText({ text: lost ? '!' : '' });
  chrome.action.setTitle({ title: lost ? '没有连上 Boring Notch，请确认它在运行' : 'Boring Notch' });
}

function connect() {
  if (socket && socket.readyState <= WebSocket.OPEN) return;
  clearTimeout(retry);
  const opened = new WebSocket(ADDRESS);
  socket = opened;
  opened.onopen = () => { sentArtwork = null; publish(); };
  opened.onmessage = (event) => { try { perform(JSON.parse(event.data)); } catch { /* 不认识的命令 */ } };
  opened.onclose = () => {
    if (socket !== opened) return;
    socket = null;
    updateBadge();
    if (sources.size > 0) retry = setTimeout(connect, 3000);
  };
}

async function perform(command) {
  const source = current();
  if (!source) return;
  if (command.name === 'focus') {
    const tab = await chrome.tabs.update(source.tabId, { active: true });
    await chrome.windows.update(tab.windowId, { focused: true });
  } else {
    source.port.postMessage(command);
  }
}

chrome.runtime.onConnect.addListener((port) => {
  if (port.name !== 'media' || !port.sender?.tab) return;
  const source = { port, tabId: port.sender.tab.id, state: null, started: 0, stopped: 0 };
  sources.set(port, source);
  port.onMessage.addListener((message) => {
    if (message.ping) { if (!isOpen()) connect(); else socket.send('{"ping":true}'); return; }
    const was = Boolean(source.state?.playing);
    const is = Boolean(message.state?.playing);
    // 自动跳下一条时会停一两秒，不算重新点开，否则会把正在看的另一个网页挤掉。
    if (is && !was && Date.now() - source.stopped > 4000) source.started = ++counter;
    if (was && !is) source.stopped = Date.now();
    source.state = message.state;
    publish();
  });
  port.onDisconnect.addListener(() => { sources.delete(port); publish(); });
});

// 装上扩展时已经打开的网页，不用刷新也能用。
chrome.runtime.onInstalled.addListener(async () => {
  for (const tab of await chrome.tabs.query({ url: ['http://*/*', 'https://*/*'] })) {
    if (tab.discarded) continue;
    const target = { tabId: tab.id, allFrames: true };
    chrome.scripting.executeScript({ target, files: ['relay.js'] })
      .then(() => chrome.scripting.executeScript({ target, files: ['page.js'], world: 'MAIN' }))
      .catch(() => {});
  }
});

connect();
