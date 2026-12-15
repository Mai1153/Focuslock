(async () => {
  const s = await chrome.runtime.sendMessage({ type: 'getState' });
  const chip = document.getElementById('lock');
  chip.textContent = s.unlock.unlocked && s.unlock.configured ? '🔓 offen' : s.unlock.configured ? '🔒 gesperrt' : 'ungeschützt';
  chip.className = 'chip ' + (s.unlock.configured && !s.unlock.unlocked ? 'lock' : 'open');
  const list = document.getElementById('list');
  const esc = (x) => x.replace(/[&<>]/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;' }[c]));
  if (!s.rules.length) list.innerHTML = '<p class="mute">Noch keine Regeln. Öffne die Einstellungen.</p>';
  for (const r of s.rules) {
    const u = s.usage.rules[r.id] || { seconds: 0, opens: 0 };
    const st = FL.ruleStatus(r, s.usage, s.now, { forOpen: true });
    const parts = [];
    if (r.dailyMinutes != null) parts.push(Math.floor(u.seconds / 60) + ' / ' + r.dailyMinutes + ' min');
    if (r.maxOpens != null) parts.push(u.opens + ' / ' + r.maxOpens + ' Öffnungen');
    if (r.schedules.length) parts.push(FL.blockedAtDate(r.schedules, new Date(s.now)) ? 'Zeitsperre aktiv' : 'Zeitsperre geplant');
    const pct = r.dailyMinutes ? Math.min(100, u.seconds / (r.dailyMinutes * 60) * 100) : (r.maxOpens ? Math.min(100, u.opens / r.maxOpens * 100) : 0);
    const d = document.createElement('div'); d.className = 'item';
    d.innerHTML = `<div class="row"><b class="grow">${esc(r.name)}</b><span class="small ${st.blocked ? '' : 'mute'}" style="${st.blocked ? 'color:var(--bad)' : ''}">${!r.enabled ? 'aus' : st.blocked ? 'gesperrt' : 'frei'}</span></div>
      <div class="bar"><i class="${pct >= 100 ? 'full' : ''}" style="width:${pct}%"></i></div><div class="small mute">${parts.join(' · ') || 'keine Limits'}</div>`;
    list.appendChild(d);
  }
  document.getElementById('opts').onclick = () => { chrome.tabs.create({ url: chrome.runtime.getURL('options.html') }); window.close(); };
})();
