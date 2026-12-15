// Läuft in jeder Seite: fragt, ob die Seite gesperrt ist, und meldet sichtbare Nutzungszeit (1 s-Takt).
(function () {
  if (window.top !== window) return;
  const send = (m) => { try { return chrome.runtime.sendMessage(m).catch(() => null); } catch { return Promise.resolve(null); } };
  let timer = null;
  const stop = () => { if (timer) clearInterval(timer); timer = null; };
  async function onTick() {
    if (document.visibilityState !== 'visible') return;
    const r = await send({ type: 'tick', url: location.href });
    if (!r) return;
    if (r.block) stop(); else if (!r.track) stop();
  }
  (async () => {
    const r = await send({ type: 'hello', url: location.href });
    if (!r) return;
    if (r.block) return;
    if (r.track) timer = setInterval(onTick, 1000);
  })();
})();
