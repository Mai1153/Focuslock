import Foundation

/// Die Seite, auf die gesperrte Adressen führen (http://127.0.0.1:47373/?r=<Regel>&t=<Ziel>).
public enum GatePage {
    public static let html = #"""
    <!doctype html><html lang="de"><head><meta charset="utf-8"><title>FocusLock</title>
    <meta name="viewport" content="width=device-width,initial-scale=1">
    <style>
    :root{--bg:#f6f6fb;--card:#fff;--fg:#1b1b2f;--mute:#6b6b85;--line:#e3e3ee;--acc:#4f46e5}
    @media(prefers-color-scheme:dark){:root{--bg:#0f0f1a;--card:#191927;--fg:#ececf7;--mute:#9a9ab5;--line:#2a2a3e;--acc:#818cf8}}
    body{font:16px -apple-system,system-ui,sans-serif;margin:0;min-height:100vh;display:grid;place-items:center;background:var(--bg);color:var(--fg);text-align:center}
    .box{max-width:460px;padding:32px}.i{font-size:60px}h1{font-size:28px;margin:.3em 0}p{margin:.5em 0}.m{color:var(--mute)}
    .count{font-size:56px;font-weight:700;color:var(--acc);font-variant-numeric:tabular-nums}
    button{font:inherit;padding:10px 18px;border-radius:10px;border:1px solid var(--line);background:var(--card);color:var(--fg);cursor:pointer;margin:6px}
    button.p{background:var(--acc);border-color:var(--acc);color:#fff}button:disabled{opacity:.4;cursor:not-allowed}
    .err{color:#dc2626}.row{margin-top:20px}ul{list-style:none;padding:0;text-align:left}li{padding:12px;border:1px solid var(--line);border-radius:10px;margin:8px 0;background:var(--card)}
    a{color:var(--acc)}
    </style></head><body><div class="box" id="root"><p class="m">Lädt …</p></div>
    <script>
    const q = new URLSearchParams(location.search), r = q.get('r'), t = q.get('t') || '';
    const root = document.getElementById('root');
    const esc = s => String(s).replace(/[&<>"]/g, c => ({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;'}[c]));
    const api = async (p, o) => (await fetch(p, Object.assign({headers: {'X-FocusLock': '1'}}, o))).json();
    const okTarget = /^https?:\/\//i.test(t) && !/^https?:\/\/(127\.0\.0\.1|localhost)/i.test(t);
    const hm = ms => new Date(ms).toLocaleTimeString('de-DE', {hour: '2-digit', minute: '2-digit'});
    function leave() { if (history.length > 1) history.back(); else location.href = 'about:blank'; }
    function lines(i) {
      const a = [];
      if (i.opensMax != null) a.push('Öffnung <b>' + (i.opensUsed + 1) + ' von ' + i.opensMax + '</b> heute');
      if (i.minMax != null) a.push('<b>' + Math.max(0, Math.floor(i.minMax) - i.minUsed) + ' min</b> von ' + Math.floor(i.minMax) + ' min übrig');
      return a.join('<br>');
    }
    const why = i => ({schedule: 'Zu dieser Zeit ist ' + esc(i.name) + ' gesperrt.', time: 'Dein Tageslimit für ' + esc(i.name) + ' ist aufgebraucht.',
      opens: 'Alle Öffnungen für ' + esc(i.name) + ' sind heute verbraucht.', appOffline: 'Die FocusLock-App läuft nicht – bitte starten.'}[i.reason] || esc(i.name) + ' ist gesperrt.');
    const until = i => i.until ? (new Date(i.until).getHours() === 0 && new Date(i.until).getMinutes() === 0 ? 'Wieder verfügbar ab morgen früh.' : 'Wieder verfügbar um ' + hm(i.until) + ' Uhr.') : '';
    async function gate() {
      const i = await api('/api/info?r=' + encodeURIComponent(r));
      if (i.error) { root.innerHTML = '<p class="i">❓</p><h1>Regel nicht gefunden</h1>'; return; }
      if (i.state === 'blocked') {
        root.innerHTML = '<p class="i">🔒</p><h1>Gesperrt</h1><p>' + why(i) + '</p><p class="m">' + until(i) + '</p><div class="row"><button class="p" id="b">Zurück</button></div>';
        document.getElementById('b').onclick = leave; return;
      }
      if (i.state === 'open') {
        root.innerHTML = '<p class="i">✅</p><h1>Bereits entsperrt</h1><p class="m">' + (okTarget ? '<a href="' + esc(t) + '">Weiter zur Seite</a>' : 'Du kannst die Seite jetzt öffnen.') + '</p>'; return;
      }
      let s = i.delay || 0;
      root.innerHTML = '<p class="i">🌿</p><h1>Kurz durchatmen</h1><p>Du möchtest <b>' + esc(i.name) + '</b> öffnen.</p><p class="m">' + lines(i) + '</p>' +
        '<div class="count" id="c"' + (s > 0 ? '' : ' hidden') + '>' + s + '</div>' +
        '<div class="row"><button class="p" id="no">Zurück</button><button id="go"' + (s > 0 ? ' disabled' : '') + '>OK, entsperren</button></div><p class="err" id="e"></p>';
      document.getElementById('no').onclick = leave;
      const go = document.getElementById('go'), c = document.getElementById('c');
      if (s > 0) { const iv = setInterval(() => { s--; c.textContent = Math.max(s, 0); if (s <= 0) { clearInterval(iv); go.disabled = false; } }, 1000); }
      go.onclick = async () => {
        go.disabled = true;
        const x = await api('/api/grant?r=' + encodeURIComponent(r), {method: 'POST'}).catch(() => ({ok: false, error: 'Keine Antwort von FocusLock'}));
        if (x.ok) {
          root.innerHTML = '<p class="i">✅</p><h1>Entsperrt</h1><p class="m">Seite wird geladen …</p>';
          if (okTarget) setTimeout(() => { location.href = t; }, 1500);
          else root.innerHTML += '<p class="m">Du kannst die Seite jetzt öffnen.</p>';
        } else { go.disabled = false; document.getElementById('e').textContent = x.error || 'Fehlgeschlagen'; }
      };
    }
    async function overview() {
      const list = await api('/api/rules');
      let h = '<p class="i">🔒</p><h1>FocusLock</h1>';
      if (!list.length) h += '<p class="m">Keine Regeln.</p>';
      h += '<ul>' + list.map(i => '<li><b>' + esc(i.name) + '</b><br><span class="m">' + (i.state === 'open' ? 'frei' : i.state === 'gate' ? 'gesperrt – ' : 'gesperrt – ' + why(i)) + '</span> ' +
        (i.state === 'gate' ? '<a href="/?r=' + encodeURIComponent(i.id) + '">Entsperren …</a>' : '') + '</li>').join('') + '</ul>';
      root.innerHTML = h;
    }
    (r ? gate() : overview()).catch(() => { root.innerHTML = '<p class="i">⚠️</p><h1>FocusLock antwortet nicht</h1>'; });
    </script></body></html>
    """#
}
