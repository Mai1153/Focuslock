importScripts('common.js');

const DEFAULT_LOCK = { hasPassword: false, hash: '', salt: '', iter: 200000, delayMin: 0, windowMin: 5, commitUntil: 0 };
const PENDING_EXPIRE_MS = 10 * 60 * 1000;

/* ---------- Speicher ---------- */
const get = async (k) => (await chrome.storage.local.get(k))[k];
const set = (o) => chrome.storage.local.set(o);
async function getCfg() {
  const c = (await get('cfg')) || {};
  return { rules: c.rules || [], lock: Object.assign({}, DEFAULT_LOCK, c.lock || {}) };
}
const setCfg = (cfg) => set({ cfg });

// Einfache Warteschlange: alle Zustandsänderungen laufen nacheinander.
let chain = Promise.resolve();
const serial = (fn) => { const p = chain.then(fn); chain = p.catch(() => {}); return p; };

/* ---------- Uhr, die nie rückwärts läuft (Schutz gegen Zurückstellen der Systemzeit) ---------- */
let lastClock = null;
async function now() {
  if (lastClock === null) lastClock = (await get('clock')) || 0;
  const real = Date.now();
  if (real > lastClock) {
    if (real - lastClock >= 5000) await set({ clock: real });
    lastClock = real;
  }
  return lastClock;
}

async function loadUsage(t) {
  let usage = await get('usage');
  const k = FL.dayKey(t);
  if (!usage || usage.day !== k) usage = { day: k, rules: {} };
  return usage;
}
const bump = (usage, id) => (usage.rules[id] = usage.rules[id] || { seconds: 0, opens: 0 });

/* ---------- Passwort ---------- */
const hex = (buf) => [...new Uint8Array(buf)].map(b => b.toString(16).padStart(2, '0')).join('');
const unhex = (s) => new Uint8Array((s.match(/../g) || []).map(h => parseInt(h, 16)));
async function pbkdf2(pw, salt, iter) {
  const key = await crypto.subtle.importKey('raw', new TextEncoder().encode(pw), 'PBKDF2', false, ['deriveBits']);
  return hex(await crypto.subtle.deriveBits({ name: 'PBKDF2', hash: 'SHA-256', salt: unhex(salt), iterations: iter }, key, 256));
}
async function checkPassword(lock, pw) {
  if (!lock.hasPassword) return true;
  return (await pbkdf2(String(pw || ''), lock.salt, lock.iter)) === lock.hash;
}

/* ---------- Entsperr-Status ---------- */
const isConfigured = (lock) => lock.hasPassword || lock.delayMin > 0;
async function getUnlock() { return (await get('unlock')) || { until: 0, pending: null, fails: 0, lockoutUntil: 0 }; }
function publicLock(lock) {
  return { hasPassword: lock.hasPassword, delayMin: lock.delayMin, windowMin: lock.windowMin, commitUntil: lock.commitUntil };
}
async function unlockInfo(cfg, t) {
  const u = await getUnlock();
  const configured = isConfigured(cfg.lock);
  const unlocked = !configured || u.until > t;
  let pending = u.pending;
  if (pending && t > pending.readyAt + PENDING_EXPIRE_MS) pending = null;
  return { configured, unlocked, until: unlocked ? u.until : 0, pending, lockoutUntil: u.lockoutUntil > t ? u.lockoutUntil : 0 };
}

/* ---------- Navigation prüfen ---------- */
// Sitzung = ein bewusst bestätigter Besuch ("OK, entsperren"). Sie bleibt aktiv, solange die Seite sichtbar
// ist (Tick jede Sekunde); wer länger als GRACE weg war, muss erneut bestätigen und zählt eine neue Öffnung.
const GRACE_MS = 60 * 1000;
const blockPage = (p) => chrome.runtime.getURL('block.html') + '?' + new URLSearchParams(p).toString();
const parseUrl = (u) => { try { return new URL(u); } catch { return null; } };
const isGated = (r) => r.dailyMinutes != null || r.maxOpens != null || (r.delaySeconds || 0) > 0;
const sessKey = (tabId, ruleId) => tabId + ':' + ruleId;
async function getSess(t) {
  const s = (await get('sess')) || {};
  for (const k of Object.keys(s)) if (t - s[k] > GRACE_MS * 5) delete s[k];
  return s;
}
const sessActive = (sess, tabId, r, t) => sess[sessKey(tabId, r.id)] !== undefined && t - sess[sessKey(tabId, r.id)] <= GRACE_MS;
function gateInfo(r, usage) {
  const u = usage.rules[r.id] || { seconds: 0, opens: 0 };
  return {
    opensUsed: u.opens, opensMax: r.maxOpens == null ? '' : r.maxOpens,
    minUsed: Math.floor(u.seconds / 60), minMax: r.dailyMinutes == null ? '' : r.dailyMinutes
  };
}

async function decide(tabId, url) {
  return serial(async () => {
    const u = parseUrl(url);
    if (!u || !/^https?:$/.test(u.protocol)) return null;
    const cfg = await getCfg();
    const matches = cfg.rules.filter(r => r.enabled && FL.ruleMatchesHost(r, u.hostname));
    const t = await now();
    const sess = await getSess(t);
    // Wer die Seite verlässt, beendet seine Sitzung: die nächste Öffnung zählt neu.
    let changed = false;
    const keep = new Set(matches.map(r => sessKey(tabId, r.id)));
    for (const k of Object.keys(sess)) if (k.startsWith(tabId + ':') && !keep.has(k)) { delete sess[k]; changed = true; }
    if (!matches.length) { if (changed) await set({ sess }); return null; }
    const usage = await loadUsage(t);
    let gate = null;
    for (const r of matches) {
      const active = isGated(r) && sessActive(sess, tabId, r, t);
      const st = FL.ruleStatus(r, usage, t, { forOpen: isGated(r) && !active });
      if (st.blocked) return blockPage({ mode: 'blocked', reason: st.reason, name: r.name, until: st.until || '', target: url });
      if (isGated(r)) {
        if (active) { sess[sessKey(tabId, r.id)] = t; changed = true; }
        else if (!gate) gate = r;
      }
    }
    if (changed) await set({ sess });
    if (gate) return blockPage(Object.assign({ mode: 'gate', name: gate.name, delay: gate.delaySeconds || 0, target: url }, gateInfo(gate, usage)));
    return null;
  });
}

// "OK, entsperren" auf der Bestätigungsseite: zählt eine Öffnung und startet die Sitzung.
async function passGate(tabId, target) {
  return serial(async () => {
    const u = parseUrl(target);
    if (!u) return { ok: false };
    const cfg = await getCfg();
    const matches = cfg.rules.filter(r => r.enabled && isGated(r) && FL.ruleMatchesHost(r, u.hostname));
    const t = await now();
    const usage = await loadUsage(t);
    for (const r of matches) {
      const st = FL.ruleStatus(r, usage, t, { forOpen: true });
      if (st.blocked) return { ok: false, blockUrl: blockPage({ mode: 'blocked', reason: st.reason, name: r.name, until: st.until || '', target }) };
    }
    const sess = await getSess(t);
    for (const r of matches) { bump(usage, r.id).opens++; sess[sessKey(tabId, r.id)] = t; }
    await set({ usage, sess });
    return { ok: true };
  });
}

async function tick(tabId, url) {
  return serial(async () => {
    const u = parseUrl(url);
    if (!u) return { track: false };
    const cfg = await getCfg();
    const matches = cfg.rules.filter(r => r.enabled && isGated(r) && FL.ruleMatchesHost(r, u.hostname));
    if (!matches.length) return { track: false };
    const t = await now();
    const usage = await loadUsage(t);
    const sess = await getSess(t);
    // Sitzung abgelaufen (Tab war länger nicht sichtbar) → neu bestätigen
    for (const r of matches) {
      if (!sessActive(sess, tabId, r, t)) {
        const st = FL.ruleStatus(r, usage, t, { forOpen: true });
        const target = url;
        return { track: true, block: true, blockUrl: st.blocked
          ? blockPage({ mode: 'blocked', reason: st.reason, name: r.name, until: st.until || '', target })
          : blockPage(Object.assign({ mode: 'gate', name: r.name, delay: r.delaySeconds || 0, target }, gateInfo(r, usage))) };
      }
    }
    for (const r of matches) { bump(usage, r.id).seconds += 1; sess[sessKey(tabId, r.id)] = t; }
    await set({ usage, sess });
    for (const r of matches) {
      const st = FL.ruleStatus(r, usage, t, { forOpen: false });
      if (st.blocked) return { track: true, block: true, blockUrl: blockPage({ mode: 'blocked', reason: st.reason, name: r.name, until: st.until || '', target: url }) };
    }
    return { track: true };
  });
}

/* ---------- Verwaltung (nur von Erweiterungsseiten) ---------- */
async function adminGetState() {
  const cfg = await getCfg(); const t = await now();
  return { rules: cfg.rules, lock: publicLock(cfg.lock), unlock: await unlockInfo(cfg, t), usage: await loadUsage(t), now: t };
}

async function adminUnlock(pw) {
  const cfg = await getCfg(); const t = await now(); const lock = cfg.lock;
  if (!isConfigured(lock)) return { ok: true };
  const u = await getUnlock();
  if (u.lockoutUntil > t) return { ok: false, error: 'Zu viele Fehlversuche. Gesperrt bis ' + new Date(u.lockoutUntil).toLocaleTimeString('de-DE') + '.' };
  if (!(await checkPassword(lock, pw))) {
    u.fails = (u.fails || 0) + 1;
    let msg = 'Falsches Passwort.';
    if (u.fails >= 5) { u.lockoutUntil = t + 15 * 60000; u.fails = 0; msg = 'Zu viele Fehlversuche – 15 Minuten gesperrt.'; }
    await set({ unlock: u });
    return { ok: false, error: msg };
  }
  u.fails = 0;
  if (lock.delayMin > 0) {
    const p = u.pending;
    if (p && t >= p.readyAt && t <= p.readyAt + PENDING_EXPIRE_MS) {
      u.until = t + lock.windowMin * 60000; u.pending = null; await set({ unlock: u });
      return { ok: true };
    }
    if (p && t < p.readyAt) { await set({ unlock: u }); return { ok: false, waiting: true, readyAt: p.readyAt }; }
    u.pending = { readyAt: t + lock.delayMin * 60000 };
    await set({ unlock: u });
    return { ok: false, waiting: true, readyAt: u.pending.readyAt };
  }
  u.until = t + lock.windowMin * 60000; await set({ unlock: u });
  return { ok: true };
}

async function adminSaveRules(newRulesRaw) {
  const cfg = await getCfg(); const t = await now();
  let rules;
  try { rules = FL.sanitizeRules(newRulesRaw); } catch (e) { return { ok: false, error: e.message }; }
  const info = await unlockInfo(cfg, t);
  const loosening = FL.isLoosening(cfg.rules, rules);
  if (loosening) {
    if (cfg.lock.commitUntil > t)
      return { ok: false, error: 'Verpflichtung aktiv bis ' + new Date(cfg.lock.commitUntil).toLocaleString('de-DE') + ' – nur Verschärfungen erlaubt. (' + loosening + ')' };
    if (!info.unlocked) return { ok: false, locked: true, error: 'Gesperrt: Lockerungen brauchen Entsperren. (' + loosening + ')' };
  }
  cfg.rules = rules;
  await setCfg(cfg);
  return { ok: true, rules };
}

async function adminSaveLock(p) {
  const cfg = await getCfg(); const t = await now(); const old = cfg.lock;
  const info = await unlockInfo(cfg, t);
  if (info.configured && !info.unlocked) return { ok: false, locked: true, error: 'Zum Ändern der Schutz-Einstellungen erst entsperren.' };
  const committed = old.commitUntil > t;
  const next = Object.assign({}, old);
  const delayMin = Math.min(1440, Math.max(0, Math.floor(Number(p.delayMin) || 0)));
  const windowMin = Math.min(60, Math.max(1, Math.floor(Number(p.windowMin) || 5)));
  if (p.newPassword) {
    if (p.newPassword.length < 4) return { ok: false, error: 'Passwort: mindestens 4 Zeichen.' };
    const salt = hex(crypto.getRandomValues(new Uint8Array(16)));
    next.salt = salt; next.iter = 200000; next.hash = await pbkdf2(p.newPassword, salt, next.iter); next.hasPassword = true;
  } else if (p.removePassword) {
    if (committed) return { ok: false, error: 'Verpflichtung aktiv – das Passwort kann nicht entfernt werden.' };
    next.hasPassword = false; next.hash = ''; next.salt = '';
  }
  if (committed && (delayMin < old.delayMin || windowMin > old.windowMin))
    return { ok: false, error: 'Verpflichtung aktiv – Wartezeit darf nicht kürzer, Entsperrfenster nicht länger werden.' };
  next.delayMin = delayMin; next.windowMin = windowMin;
  const days = Math.max(0, Math.floor(Number(p.commitDays) || 0));
  if (days > 0) next.commitUntil = Math.max(old.commitUntil, t + days * 86400000);
  cfg.lock = next; await setCfg(cfg);
  // Nach Änderung des Schutzes gilt: Sitzung beenden
  await set({ unlock: { until: 0, pending: null, fails: 0, lockoutUntil: 0 } });
  return { ok: true };
}

async function adminRelock() {
  const u = await getUnlock(); u.until = 0; u.pending = null; await set({ unlock: u }); return { ok: true };
}

/* ---------- Nachrichten ---------- */
chrome.runtime.onMessage.addListener((msg, sender, respond) => {
  const fromExtensionPage = sender.url && sender.url.startsWith(chrome.runtime.getURL(''));
  (async () => {
    switch (msg && msg.type) {
      case 'hello': {
        if (!sender.tab) return { track: false };
        const blockUrl = await decide(sender.tab.id, msg.url);
        if (blockUrl) { chrome.tabs.update(sender.tab.id, { url: blockUrl }).catch(() => {}); return { block: true }; }
        return { track: true };
      }
      case 'tick': {
        if (!sender.tab) return { track: false };
        const r = await tick(sender.tab.id, msg.url);
        if (r.blockUrl) { chrome.tabs.update(sender.tab.id, { url: r.blockUrl }).catch(() => {}); delete r.blockUrl; }
        return r;
      }
      case 'passGate': {
        // Nur unser eigener Code sendet das (Webseiten können keine Nachrichten senden). Tab notfalls anhand der Sperrseite suchen.
        let tabId = sender.tab && sender.tab.id;
        if (tabId === undefined) {
          const tabs = await chrome.tabs.query({});
          const base = chrome.runtime.getURL('block.html');
          const hit = tabs.filter(t => t.url && t.url.startsWith(base) && t.url.includes(encodeURIComponent(msg.target || '')))
            .sort((a, b) => (b.active ? 1 : 0) - (a.active ? 1 : 0))[0];
          tabId = hit && hit.id;
        }
        if (tabId === undefined) return { ok: false, error: 'Tab nicht gefunden' };
        return passGate(tabId, msg.target);
      }
      case 'closeTab': if (sender.tab) chrome.tabs.remove(sender.tab.id); return { ok: true };
      default: break;
    }
    if (!fromExtensionPage) return { ok: false, error: 'Nicht erlaubt' };
    switch (msg.type) {
      case 'getState': return serial(adminGetState);
      case 'unlock': return serial(() => adminUnlock(msg.password));
      case 'cancelPending': return serial(async () => { const u = await getUnlock(); u.pending = null; await set({ unlock: u }); return { ok: true }; });
      case 'relock': return serial(adminRelock);
      case 'saveRules': return serial(() => adminSaveRules(msg.rules));
      case 'saveLock': return serial(() => adminSaveLock(msg));
    }
    return { ok: false, error: 'Unbekannt' };
  })().then(respond, (e) => respond({ ok: false, error: String(e && e.message || e) }));
  return true;
});

/* ---------- Navigation abfangen ---------- */
chrome.webNavigation.onBeforeNavigate.addListener(async (d) => {
  if (d.frameId !== 0) return;
  const blockUrl = await decide(d.tabId, d.url);
  if (blockUrl) chrome.tabs.update(d.tabId, { url: blockUrl }).catch(() => {});
});
chrome.tabs.onRemoved.addListener((tabId) => serial(async () => {
  const sess = (await get('sess')) || {};
  let ch = false;
  for (const k of Object.keys(sess)) if (k.startsWith(tabId + ':')) { delete sess[k]; ch = true; }
  if (ch) await set({ sess });
}));
chrome.runtime.onStartup.addListener(() => set({ sess: {} }));
chrome.runtime.onInstalled.addListener(async () => {
  await set({ sess: {} });
  if (!(await get('cfg'))) await setCfg({ rules: [], lock: DEFAULT_LOCK });
});
