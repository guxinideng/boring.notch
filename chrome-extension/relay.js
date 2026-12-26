// 在网页和扩展之间传话。只有真的在播放的网页才会建立连接。
(() => {
  let port = null;
  let latest = null;

  const alive = () => Boolean(chrome.runtime?.id);
  function connect() {
    if (port || !alive()) return;
    port = chrome.runtime.connect({ name: 'media' });
    port.onMessage.addListener((command) => {
      document.dispatchEvent(new CustomEvent('boring-notch-command', { detail: JSON.stringify(command) }));
    });
    port.onDisconnect.addListener(() => {
      port = null;
      if (latest) setTimeout(() => { if (latest) send(); }, 1000);
    });
  }
  function send() {
    connect();
    port?.postMessage({ state: latest });
  }

  document.addEventListener('boring-notch-state', (event) => {
    try { latest = JSON.parse(event.detail); } catch { return; }
    if (latest) latest.at = Date.now();
    if (latest || port) send();
  });
  document.dispatchEvent(new CustomEvent('boring-notch-hello'));
  // 浏览器会让闲着的扩展休眠，播放期间定时叫醒它。
  setInterval(() => { if (latest) { connect(); port?.postMessage({ ping: true }); } }, 20000);
  // 返回上一页时浏览器可能把整页存起来，先当作已经关闭。
  addEventListener('pagehide', () => { port?.disconnect(); port = null; latest = null; });
})();
