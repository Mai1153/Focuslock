const $ = (id) => document.getElementById(id);
const send = (m) => chrome.runtime.sendMessage(m);
const DAYS = [['Mo', 1], ['Di', 2], ['Mi', 3], ['Do', 4], ['Fr', 5], ['Sa', 6], ['So', 0]];
let S = null;         // Zustand vom Hintergrund
let rules = [];       // Bearbeitungsstand
let dirty = false;

const esc = (x) => String(x).replace(/[&<>"]/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' }[c]));
const newId = () => 'r' + Math.random().toString(36).slice(2, 10);
const fmtDT = (ms) => new Date(ms).toLocaleString('de-DE', { dateStyle: 'short', timeStyle: 'short' });
const fmtT = (ms) => new Date(ms).toLocaleTimeString('de-DE', { hour: '2-digit', minute: '2-digit' });

function msg(text, kind) {
  $('msg').innerHTML = text ? `<div class="${kind === 'ok' ? 'okmsg' : 'err'}">${esc(text)}</div>` : '';
  if (kind === 'ok') setTimeout(() => { if ($('msg').textContent === text) $('msg').innerHTML = ''; }, 4000);
}
function markDirty(v = true) { dirty = v; $('dirty').textContent = v ? 'Ungespeicherte Änderungen' : ''; }

async function refresh(keepRules) {
  S = await send({ type: 'getState' });
  if (!keepRules) { rules = JSON.parse(JSON.stringify(S.rules)); markDirty(false); renderRules(); }
  renderLock();
}

/* ---------- Sperr-Anzeige ---------- */
function renderLock() {
  const u = S.unlock, now = Date.now();
  const chip = $('chip');
  if (!u.configured) { chip.textContent = 'ungeschützt'; chip.className = 'chip'; }
  else if (u.unlocked) { chip.textContent = '🔓 entsperrt bis ' + fmtT(u.until); chip.className = 'chip open'; }
  else { chip.textContent = '🔒 gesperrt'; chip.className = 'chip lock'; }
  $('unlockCard').hidden = !(u.configured && !u.unlocked);
  const L = S.lock;
  $('pw').hidden = !L.hasPassword;
  $('unlockBtn').textContent = L.delayMin > 0 ? (u.pending && S.now >= u.pending.readyAt ? 'Jetzt entsperren' : 'Wartezeit starten') : 'Entsperren';
  $('cancelPending').hidden = !u.pending;
  let wait = '';
  if (u.lockoutUntil) wait = 'Zu viele Fehlversuche. Bis ' + fmtT(u.lockoutUntil) + ' gesperrt.';
  else if (u.pending && S.now < u.pending.readyAt) wait = 'Wartezeit läuft – entsperren möglich ab ' + fmtT(u.pending.readyAt) + ' Uhr (noch ' + Math.ceil((u.pending.readyAt - S.now) / 60000) + ' min). Danach hast du 10 Minuten Zeit, hier erneut zu bestätigen.';
  else if (u.pending) wait = 'Die Wartezeit ist vorbei – jetzt bestätigen' + (L.hasPassword ? ' (mit Passwort).' : '.');
  else if (L.delayMin > 0) wait = 'Entsperren dauert ' + L.delayMin + ' min Wartezeit.';
  $('waitInfo').textContent = wait;

  $('pwState').textContent = L.hasPassword ? 'Passwort ist gesetzt. Leer lassen, um es zu behalten.' : 'Kein Passwort gesetzt.';
  $('rmPw').hidden = !L.hasPassword;
  if (!renderLock.init) { $('delayMin').value = L.delayMin; $('windowMin').value = L.windowMin; renderLock.init = true; }
  const committed = L.commitUntil > S.now;
  $('commitState').textContent = committed ? 'Läuft bis ' + fmtDT(L.commitUntil) : '';
}

/* ---------- Regeln rendern ---------- */
function renderRules() {
  const host = $('rules'); host.innerHTML = '';
  if (!rules.length) host.innerHTML = '<p class="mute">Noch keine Regeln. Lege eine an – z. B. für youtube.com, reddit.com oder x.com.</p>';
  rules.forEach((r, i) => host.appendChild(ruleCard(r, i)));
}

function ruleCard(r, i) {
  const u = (S.usage.rules[r.id]) || { seconds: 0, opens: 0 };
  const c = document.createElement('div'); c.className = 'card';
  c.innerHTML = `
  <div class="row"><input class="grow n" value="${esc(r.name)}" placeholder="Name"><label class="row"><input type="checkbox" class="en" ${r.enabled ? 'checked' : ''}> aktiv</label><button class="danger del">Löschen</button></div>
  <div class="field"><label>Webseiten <span class="mute small">(eine pro Zeile, Subdomains sind eingeschlossen)</span></label><textarea class="dom" rows="2">${esc(r.domains.join('\n'))}</textarea></div>
  <div class="field"><label>Zeitfenster, in denen gesperrt ist</label><div class="scheds"></div><button class="addS">+ Zeitfenster</button></div>
  <div class="row">
    <label class="row"><input type="checkbox" class="dmOn" ${r.dailyMinutes != null ? 'checked' : ''}> Tageslimit <input type="number" class="dm" min="0" step="1" value="${r.dailyMinutes ?? 10}"> Minuten</label>
    <label class="row"><input type="checkbox" class="moOn" ${r.maxOpens != null ? 'checked' : ''}> max. <input type="number" class="mo" min="0" step="1" value="${r.maxOpens ?? 5}"> Öffnungen/Tag</label>
  </div>
  <div class="field row"><label class="lab" style="margin:0">Bestätigungsseite</label><input type="number" class="dl" min="0" max="300" value="${r.delaySeconds || 0}"> Sekunden Wartezeit auf der Bestätigungsseite <span class="mute small">(0 = Button sofort aktiv). Bei Limits erscheint vor jeder Öffnung eine Seite mit „OK, entsperren“.</span></div>
  <div class="small mute">Heute: ${Math.floor(u.seconds / 60)} min genutzt · ${u.opens}× geöffnet</div>`;
  const q = (s) => c.querySelector(s);
  const upd = () => {
    r.name = q('.n').value; r.enabled = q('.en').checked;
    r.domains = q('.dom').value.split(/[\n,;\s]+/).filter(Boolean);
    r.dailyMinutes = q('.dmOn').checked ? Number(q('.dm').value) : null;
    r.maxOpens = q('.moOn').checked ? Number(q('.mo').value) : null;
    r.delaySeconds = Number(q('.dl').value) || 0;
    markDirty();
  };
  c.querySelectorAll('input,textarea').forEach(e => e.addEventListener('input', upd));
  q('.del').onclick = () => { if (confirm('Regel „' + r.name + '“ löschen?')) { rules.splice(i, 1); markDirty(); renderRules(); } };
  const sc = q('.scheds');
  const drawS = () => {
    sc.innerHTML = '';
    r.schedules.forEach((s, k) => {
      const d = document.createElement('div'); d.className = 'sched';
      d.innerHTML = `<div class="days">${DAYS.map(([l, v]) => `<label><input type="checkbox" value="${v}" ${s.days.includes(v) ? 'checked' : ''}><span>${l}</span></label>`).join('')}</div>
        <input type="time" class="a" value="${s.start}"> bis <input type="time" class="b" value="${s.end}"><button class="x">✕</button>`;
      d.querySelectorAll('.days input').forEach(cb => cb.onchange = () => { s.days = [...d.querySelectorAll('.days input:checked')].map(e => +e.value); markDirty(); });
      d.querySelector('.a').oninput = (e) => { s.start = e.target.value; markDirty(); };
      d.querySelector('.b').oninput = (e) => { s.end = e.target.value; markDirty(); };
      d.querySelector('.x').onclick = () => { r.schedules.splice(k, 1); markDirty(); drawS(); };
      sc.appendChild(d);
    });
    if (!r.schedules.length) sc.innerHTML = '<div class="small mute">Keine – nur Limits.</div>';
  };
  q('.addS').onclick = () => { r.schedules.push({ days: [1, 2, 3, 4, 5, 6, 0], start: '22:00', end: '07:00' }); markDirty(); drawS(); };
  drawS();
  return c;
}

const blank = () => ({ id: newId(), name: 'Neue Regel', enabled: true, domains: [], schedules: [], dailyMinutes: null, maxOpens: null, delaySeconds: 0 });
$('addRule').onclick = () => { rules.push(blank()); markDirty(); renderRules(); };
$('presetNight').onclick = () => { const r = blank(); r.name = 'Nachtsperre'; r.schedules = [{ days: [0, 1, 2, 3, 4, 5, 6], start: '22:00', end: '07:00' }]; rules.push(r); markDirty(); renderRules(); };
$('presetWork').onclick = () => { const r = blank(); r.name = 'Arbeitszeit'; r.schedules = [{ days: [1, 2, 3, 4, 5], start: '09:00', end: '17:00' }]; rules.push(r); markDirty(); renderRules(); };

/* ---------- Aktionen ---------- */
$('save').onclick = async () => {
  const r = await send({ type: 'saveRules', rules });
  if (r.ok) { msg('Regeln gespeichert.', 'ok'); await refresh(); } else { msg(r.error); await refresh(true); }
};
$('unlockBtn').onclick = async () => {
  const r = await send({ type: 'unlock', password: $('pw').value });
  $('pw').value = '';
  if (r.ok) msg('Entsperrt.', 'ok'); else msg(r.error || (r.waiting ? 'Wartezeit gestartet. Komm ab ' + fmtT(r.readyAt) + ' Uhr zurück.' : ''), r.waiting ? 'ok' : 'err');
  await refresh(true);
};
$('pw').addEventListener('keydown', (e) => { if (e.key === 'Enter') $('unlockBtn').click(); });
$('cancelPending').onclick = async () => { await send({ type: 'cancelPending' }); await refresh(true); };

async function saveLock(extra) {
  const np = $('np').value;
  if (np && np !== $('np2').value) return msg('Die Passwörter stimmen nicht überein.');
  const r = await send(Object.assign({ type: 'saveLock', newPassword: np, delayMin: $('delayMin').value, windowMin: $('windowMin').value, commitDays: $('commit').value }, extra));
  if (r.ok) {
    $('np').value = $('np2').value = ''; $('commit').value = '0'; renderLock.init = false;
    msg('Schutz gespeichert. Die Sitzung wurde gesperrt.', 'ok');
  } else msg(r.error);
  await refresh(true);
}
$('saveLock').onclick = () => {
  if (Number($('commit').value) > 0 && !confirm('Verpflichtung für ' + $('commit').value + ' Tag(e): Regeln können in dieser Zeit NICHT mehr gelockert werden – auch nicht mit Passwort. Fortfahren?')) return;
  saveLock();
};
$('rmPw').onclick = () => { if (confirm('Passwort wirklich entfernen?')) saveLock({ removePassword: true }); };

window.addEventListener('beforeunload', (e) => { if (dirty) { e.preventDefault(); e.returnValue = ''; } });
refresh(); setInterval(() => refresh(true), 5000);
