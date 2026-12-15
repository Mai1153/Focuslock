const q = new URLSearchParams(location.search);
const root = document.getElementById('root');
const name = q.get('name') || 'Diese Seite';
const target = q.get('target') || '';
const until = Number(q.get('until')) || 0;
const el = (h) => { root.innerHTML = h; };
const esc = (s) => s.replace(/[&<>"]/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' }[c]));
function leave() {
  if (history.length > 1) history.back();
  else chrome.runtime.sendMessage({ type: 'closeTab' });
}
function whenText() {
  if (!until) return 'Diese Sperre gilt dauerhaft.';
  const d = new Date(until), n = new Date();
  const same = d.toDateString() === n.toDateString();
  const t = d.toLocaleTimeString('de-DE', { hour: '2-digit', minute: '2-digit' });
  if (d.getHours() === 0 && d.getMinutes() === 0) return 'Wieder verfügbar ab morgen früh.';
  return 'Wieder verfügbar ' + (same ? 'um ' : 'am ' + d.toLocaleDateString('de-DE', { weekday: 'long' }) + ' um ') + t + ' Uhr.';
}
if (q.get('mode') === 'gate') {
  let s = Number(q.get('delay')) || 0;
  const om = q.get('opensMax'), mm = q.get('minMax');
  const lines = [];
  if (om !== '' && om !== null) lines.push('Öffnung <b>' + (Number(q.get('opensUsed')) + 1) + ' von ' + om + '</b> heute');
  if (mm !== '' && mm !== null) lines.push('<b>' + Math.max(0, Number(mm) - Number(q.get('minUsed'))) + ' min</b> von ' + mm + ' min übrig');
  el(`<p class="big">🌿</p><h1>Kurz durchatmen</h1><p>Du möchtest <b>${esc(name)}</b> öffnen.</p>
  <p class="mute">${lines.join('<br>')}</p>
  <div class="count" id="c" ${s > 0 ? '' : 'hidden'}>${s}</div>
  <div class="row" style="justify-content:center;margin-top:20px"><button id="no" class="primary">Zurück</button><button id="go" ${s > 0 ? 'disabled' : ''}>OK, entsperren</button></div>`);
  const c = document.getElementById('c'), go = document.getElementById('go');
  document.getElementById('no').onclick = leave;
  if (s > 0) {
    const iv = setInterval(() => { s--; c.textContent = Math.max(s, 0); if (s <= 0) { clearInterval(iv); go.disabled = false; } }, 1000);
  }
  go.onclick = async () => {
    go.disabled = true;
    let r = null, err = '';
    try { r = await chrome.runtime.sendMessage({ type: 'passGate', target }); } catch (e) { err = String(e && e.message || e); }
    if (r && r.ok) { try { location.replace(target); } catch (e) { location.href = target; } return; }
    if (r && r.blockUrl) { location.replace(r.blockUrl); return; }
    go.disabled = false;
    let m = document.getElementById('err');
    if (!m) { m = document.createElement('p'); m.id = 'err'; m.className = 'err'; root.appendChild(m); }
    m.textContent = 'Entsperren fehlgeschlagen: ' + ((r && r.error) || err || 'keine Antwort der Erweiterung') + '. Bitte Erweiterung neu laden.';
  };
} else {
  const reason = q.get('reason');
  const msg = { schedule: 'Zu dieser Zeit ist <b>' + esc(name) + '</b> gesperrt.',
    time: 'Dein Tageslimit für <b>' + esc(name) + '</b> ist aufgebraucht.',
    opens: 'Du hast <b>' + esc(name) + '</b> heute schon so oft geöffnet, wie du erlaubt hast.' }[reason] || '<b>' + esc(name) + '</b> ist gesperrt.';
  el(`<p class="big">🔒</p><h1>Gesperrt</h1><p>${msg}</p><p class="mute">${whenText()}</p>
  <div class="row" style="justify-content:center;margin-top:20px"><button class="primary" id="back">Zurück</button></div>`);
  document.getElementById('back').onclick = leave;
}
