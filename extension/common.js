// Gemeinsame Logik (Service Worker, Optionen, Popup, Tests). Keine Abhängigkeiten.
(function (root) {
  const FL = {};

  FL.normalizeDomain = function (s) {
    s = String(s || '').trim().toLowerCase();
    s = s.replace(/^[a-z][a-z0-9+.-]*:\/\//, '');
    s = s.split(/[\/?#]/)[0].replace(/:\d+$/, '').replace(/^www\./, '').replace(/\.$/, '');
    return /^[a-z0-9]([a-z0-9.-]*[a-z0-9])?$/.test(s) ? s : '';
  };
  FL.hostMatches = (host, domain) => host === domain || host.endsWith('.' + domain);
  FL.ruleMatchesHost = (rule, host) => (rule.domains || []).some(d => FL.hostMatches(host, d));

  FL.parseHM = function (s) {
    const m = /^(\d{1,2}):(\d{2})$/.exec(String(s));
    if (!m) return null;
    const h = +m[1], mi = +m[2];
    return h > 23 || mi > 59 ? null : h * 60 + mi;
  };
  FL.fmtHM = (min) => String(Math.floor(min / 60) % 24).padStart(2, '0') + ':' + String(min % 60).padStart(2, '0');

  // Ist zu (Wochentag dow 0=So..6=Sa, Minute m des Tages) ein Zeitfenster aktiv?
  FL.blockedAtDM = function (schedules, dow, m) {
    for (const s of schedules || []) {
      const a = FL.parseHM(s.start), b = FL.parseHM(s.end);
      if (a === null || b === null) continue;
      const days = s.days || [];
      if (a === b) { if (days.includes(dow)) return true; }             // ganztägig
      else if (a < b) { if (days.includes(dow) && m >= a && m < b) return true; }
      else {                                                             // über Mitternacht
        if (days.includes(dow) && m >= a) return true;
        if (days.includes((dow + 6) % 7) && m < b) return true;
      }
    }
    return false;
  };
  FL.blockedAtDate = (schedules, d) => FL.blockedAtDM(schedules, d.getDay(), d.getHours() * 60 + d.getMinutes());

  FL.nextFree = function (schedules, ms) {
    const start = Math.floor(ms / 60000) * 60000;
    for (let i = 1; i <= 10080 + 1440; i++) {
      const t = start + i * 60000;
      if (!FL.blockedAtDate(schedules, new Date(t))) return t;
    }
    return null; // dauerhaft
  };
  FL.nextMidnight = function (ms) {
    const d = new Date(ms); d.setHours(24, 0, 0, 0); return d.getTime();
  };
  FL.dayKey = function (ms) {
    const d = new Date(ms);
    return d.getFullYear() + '-' + String(d.getMonth() + 1).padStart(2, '0') + '-' + String(d.getDate()).padStart(2, '0');
  };

  // forOpen: true, wenn gerade eine NEUE Öffnung geprüft wird (zählt Öffnungs-Limit mit)
  FL.ruleStatus = function (rule, usage, nowMs, opts) {
    if (!rule.enabled) return { blocked: false };
    if ((rule.schedules || []).length && FL.blockedAtDate(rule.schedules, new Date(nowMs)))
      return { blocked: true, reason: 'schedule', until: FL.nextFree(rule.schedules, nowMs) };
    const u = (usage && usage.rules && usage.rules[rule.id]) || { seconds: 0, opens: 0 };
    if (rule.dailyMinutes != null && u.seconds >= rule.dailyMinutes * 60)
      return { blocked: true, reason: 'time', until: FL.nextMidnight(nowMs) };
    if (opts && opts.forOpen && rule.maxOpens != null && u.opens >= rule.maxOpens)
      return { blocked: true, reason: 'opens', until: FL.nextMidnight(nowMs) };
    return { blocked: false };
  };

  FL.weekMask = function (schedules) {
    const a = new Uint8Array(10080);
    for (let i = 0; i < 10080; i++) a[i] = FL.blockedAtDM(schedules, Math.floor(i / 1440), i % 1440) ? 1 : 0;
    return a;
  };

  // Lockert 'next' irgendetwas gegenüber 'old'? (gelöscht, deaktiviert, Domain entfernt,
  // höheres Limit, kürzere Bedenkzeit, weniger gesperrte Zeit)
  FL.isLoosening = function (oldRules, newRules) {
    const byId = new Map(newRules.map(r => [r.id, r]));
    for (const o of oldRules) {
      const n = byId.get(o.id);
      if (!n) return 'Regel „' + o.name + '“ würde gelöscht';
      if (o.enabled && !n.enabled) return 'Regel „' + o.name + '“ würde deaktiviert';
      for (const d of o.domains) if (!n.domains.includes(d)) return 'Domain „' + d + '“ würde entfernt';
      if (o.dailyMinutes != null && (n.dailyMinutes == null || n.dailyMinutes > o.dailyMinutes)) return 'Tageslimit von „' + o.name + '“ würde erhöht';
      if (o.maxOpens != null && (n.maxOpens == null || n.maxOpens > o.maxOpens)) return 'Öffnungs-Limit von „' + o.name + '“ würde erhöht';
      if ((n.delaySeconds || 0) < (o.delaySeconds || 0)) return 'Bedenkzeit von „' + o.name + '“ würde verkürzt';
      if ((o.schedules || []).length) {
        const mo = FL.weekMask(o.schedules), mn = FL.weekMask(n.schedules || []);
        for (let i = 0; i < 10080; i++) if (mo[i] && !mn[i]) return 'Sperrzeiten von „' + o.name + '“ würden verkleinert';
      }
    }
    return null;
  };

  FL.sanitizeRules = function (rules) {
    if (!Array.isArray(rules)) throw new Error('Ungültige Regeln');
    const num = (v) => (v === null || v === undefined || v === '' ? null : Math.max(0, Number(v)));
    return rules.map((r) => {
      const domains = [...new Set((r.domains || []).map(FL.normalizeDomain).filter(Boolean))];
      if (!domains.length) throw new Error('Regel „' + (r.name || '?') + '“ braucht mindestens eine gültige Domain');
      const schedules = (r.schedules || []).filter(s => FL.parseHM(s.start) !== null && FL.parseHM(s.end) !== null)
        .map(s => ({ days: [...new Set((s.days || []).map(Number).filter(d => d >= 0 && d <= 6))], start: s.start, end: s.end }))
        .filter(s => s.days.length);
      const dm = num(r.dailyMinutes), mo = num(r.maxOpens);
      if ((dm !== null && isNaN(dm)) || (mo !== null && isNaN(mo))) throw new Error('Ungültige Zahl in Regel „' + r.name + '“');
      return {
        id: String(r.id || ('r' + Math.random().toString(36).slice(2, 10))),
        name: String(r.name || domains[0]).slice(0, 60),
        enabled: r.enabled !== false,
        domains, schedules,
        dailyMinutes: dm,
        maxOpens: mo === null ? null : Math.floor(mo),
        delaySeconds: Math.min(300, Math.max(0, Math.floor(Number(r.delaySeconds) || 0)))
      };
    });
  };

  if (typeof module !== 'undefined' && module.exports) module.exports = FL; else root.FL = FL;
})(typeof self !== 'undefined' ? self : this);
