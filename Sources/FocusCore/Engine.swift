import Foundation

/// Die gesamte Entscheidungslogik. Keine Dateien, kein Netz, keine Uhr – alles über `now` (Unix-Sekunden).
public final class Engine {
    public var state: PersistedState
    /// So lange nach dem letzten Tick gilt eine Seite noch als „im selben Besuch".
    public static let sessionGrace: Double = 60
    /// Ohne Meldung der App länger als das → Regeln mit Limits sind gesperrt.
    public static let heartbeatTimeout: Double = 90
    public static let pendingExpire: Double = 600
    /// PBKDF2-Runden für neue Passwörter (Tests unter Linux senken den Wert).
    public static var passwordIterations = 200_000
    public private(set) var lastHeartbeat: Double

    public init(state: PersistedState = PersistedState(), startedAt: Double) {
        self.state = state
        self.lastHeartbeat = startedAt
    }

    // MARK: Uhr (läuft nie rückwärts)
    public func clock(_ real: Double) -> Double {
        if real > state.lastClock { state.lastClock = real }
        return state.lastClock
    }

    public func rollover(_ now: Double) {
        let k = Sched.dayKey(now)
        if state.usage.day != k { state.usage = Usage(); state.usage.day = k }
    }

    public func heartbeat(_ now: Double) { lastHeartbeat = now }
    public func appOnline(_ now: Double) -> Bool { now - lastHeartbeat <= Engine.heartbeatTimeout }

    // MARK: Besuche (Sitzungen)
    /// Regeln mit Limits oder Wartezeit verlangen vor jeder Öffnung eine Bestätigung.
    public static func isGated(_ r: Rule) -> Bool { r.dailyMinutes != nil || r.maxOpens != nil || (r.delaySeconds ?? 0) > 0 }

    public func sessionActive(_ r: Rule, now: Double) -> Bool {
        guard let u = state.usage.rules[r.id] else { return false }
        return u.sessionStart > 0 && now - u.lastSeen <= Engine.sessionGrace
    }

    // MARK: Status
    public func status(_ r: Rule, now: Double) -> BlockInfo? {
        guard r.enabled else { return nil }
        if !r.schedules.isEmpty && Sched.blocked(r.schedules, at: now) {
            return BlockInfo(reason: .schedule, until: Sched.nextFree(r.schedules, after: now))
        }
        let u = state.usage.rules[r.id] ?? RuleUsage()
        if let dm = r.dailyMinutes, u.seconds >= dm * 60 {
            return BlockInfo(reason: .time, until: Sched.nextMidnight(after: now))
        }
        if let mo = r.maxOpens, u.opens >= mo, !sessionActive(r, now: now) {
            return BlockInfo(reason: .opens, until: Sched.nextMidnight(after: now))
        }
        if (r.dailyMinutes != nil || r.maxOpens != nil) && !appOnline(now) {
            return BlockInfo(reason: .appOffline, until: nil)
        }
        // Seiten mit Limit sind im Netz gesperrt, bis der Nutzer auf der Entsperr-Seite bestätigt hat.
        if Engine.isGated(r) && !sessionActive(r, now: now) { return BlockInfo(reason: .gate, until: nil) }
        return nil
    }

    public func blockedRules(now: Double) -> [String: BlockInfo] {
        var out: [String: BlockInfo] = [:]
        for r in state.rules { if let s = status(r, now: now) { out[r.id] = s } }
        return out
    }

    /// Alle Hostnamen, die gerade in /etc/hosts gesperrt sein sollen.
    public func blockedHosts(now: Double) -> [String] {
        let blocked = blockedRules(now: now)
        var seen = Set<String>(); var out = [String]()
        for r in state.rules where blocked[r.id] != nil {
            for d in r.domains { for h in Domains.hostEntries(for: d) where seen.insert(h).inserted { out.append(h) } }
        }
        return out.sorted()
    }

    // MARK: Tick der App: welche Regeln sind gerade im Vordergrund?
    public struct TickResult { public var kick: [String] = []; public var gate: [String] = [] }

    /// Zählt Nutzungszeit nur in bestätigten Besuchen. Ohne Besuch: Bestätigung verlangen (gate) oder sperren (kick).
    @discardableResult
    public func tick(ruleIds: [String], now: Double) -> TickResult {
        rollover(now)
        heartbeat(now)
        var out = TickResult()
        for id in ruleIds {
            guard let r = state.rules.first(where: { $0.id == id }), r.enabled else { continue }
            if !Engine.isGated(r) {
                if let s = status(r, now: now), s.reason == .schedule { out.kick.append(id) }
                continue
            }
            if sessionActive(r, now: now) {
                var u = state.usage.rules[id] ?? RuleUsage()
                u.seconds += min(1.5, max(0, now - u.lastSeen))
                u.lastSeen = now
                state.usage.rules[id] = u
                if let s = status(r, now: now), s.reason != .gate { out.kick.append(id) }
            } else if let s = status(r, now: now), s.reason != .gate {
                out.kick.append(id)
            } else {
                out.gate.append(id)
            }
        }
        return out
    }

    /// „OK, entsperren“: zählt eine Öffnung und startet den Besuch.
    public func grant(ruleIds: [String], now: Double) -> Response {
        rollover(now); heartbeat(now)
        for id in ruleIds {
            guard let r = state.rules.first(where: { $0.id == id }), r.enabled else { continue }
            if sessionActive(r, now: now) { continue }
            if let s = status(r, now: now), s.reason != .gate {
                let why: String
                switch s.reason {
                case .schedule: why = "zu dieser Zeit gesperrt"
                case .time: why = "Tageslimit aufgebraucht"
                case .opens: why = "alle Öffnungen für heute verbraucht"
                case .appOffline: why = "die FocusLock-App läuft nicht – bitte starten"
                case .gate: why = ""
                }
                return Response(ok: false, error: "\(r.name): \(why).")
            }
            var u = state.usage.rules[id] ?? RuleUsage()
            u.opens += 1; u.sessionStart = now; u.lastSeen = now
            state.usage.rules[id] = u
        }
        return Response(ok: true)
    }

    // MARK: Entsperren
    public func isConfigured() -> Bool { state.lock.hasPassword || state.lock.delayMin > 0 }
    public func isUnlocked(_ now: Double) -> Bool { !isConfigured() || state.unlock.until > now }

    public func unlock(password: String?, now: Double) -> Response {
        let lock = state.lock
        if !isConfigured() { return Response(ok: true) }
        if state.unlock.lockoutUntil > now {
            return Response(ok: false, error: "Zu viele Fehlversuche – vorübergehend gesperrt.")
        }
        if lock.hasPassword {
            let h = PBKDF2.hex(PBKDF2.derive(password: password ?? "", salt: PBKDF2.unhex(lock.salt), iterations: lock.iterations))
            if !PBKDF2.constantTimeEqual(h, lock.hash) {
                state.unlock.fails += 1
                if state.unlock.fails >= 5 {
                    state.unlock.lockoutUntil = now + 900; state.unlock.fails = 0
                    return Response(ok: false, error: "Zu viele Fehlversuche – 15 Minuten gesperrt.")
                }
                return Response(ok: false, error: "Falsches Passwort.")
            }
        }
        state.unlock.fails = 0
        if lock.delayMin > 0 {
            if let p = state.unlock.pendingReadyAt, now >= p, now <= p + Engine.pendingExpire {
                state.unlock.until = now + Double(lock.windowMin) * 60; state.unlock.pendingReadyAt = nil
                return Response(ok: true)
            }
            if let p = state.unlock.pendingReadyAt, now < p {
                var r = Response(ok: false); r.waiting = true; r.readyAt = p; return r
            }
            let ready = now + Double(lock.delayMin) * 60
            state.unlock.pendingReadyAt = ready
            var r = Response(ok: false); r.waiting = true; r.readyAt = ready; return r
        }
        state.unlock.until = now + Double(lock.windowMin) * 60
        return Response(ok: true)
    }

    public func relock() { state.unlock.until = 0; state.unlock.pendingReadyAt = nil }
    public func cancelPending() { state.unlock.pendingReadyAt = nil }

    // MARK: Regeln speichern
    public func saveRules(_ raw: [Rule], now: Double) -> Response {
        let rules: [Rule]
        do { rules = try Engine.sanitize(raw) } catch { return Response(ok: false, error: "\(error)") }
        if let why = Engine.looseningReason(old: state.rules, new: rules) {
            if state.lock.commitUntil > now {
                let d = Date(timeIntervalSince1970: state.lock.commitUntil)
                let f = DateFormatter(); f.dateStyle = .short; f.timeStyle = .short; f.locale = Locale(identifier: "de_DE")
                return Response(ok: false, error: "Verpflichtung aktiv bis \(f.string(from: d)) – nur Verschärfungen erlaubt. (\(why))")
            }
            if !isUnlocked(now) {
                var r = Response(ok: false, error: "Gesperrt: Lockerungen brauchen Entsperren. (\(why))"); r.locked = true; return r
            }
        }
        state.rules = rules
        return Response(ok: true)
    }

    public func saveLock(newPassword: String?, removePassword: Bool, delayMin: Int, windowMin: Int, commitDays: Int, now: Double) -> Response {
        if isConfigured() && !isUnlocked(now) {
            var r = Response(ok: false, error: "Zum Ändern der Schutz-Einstellungen erst entsperren."); r.locked = true; return r
        }
        var next = state.lock
        let committed = next.commitUntil > now
        let d = min(1440, max(0, delayMin)), w = min(60, max(1, windowMin))
        if let pw = newPassword, !pw.isEmpty {
            if pw.count < 4 { return Response(ok: false, error: "Passwort: mindestens 4 Zeichen.") }
            next.salt = PBKDF2.randomSalt(); next.iterations = Engine.passwordIterations
            next.hash = PBKDF2.hex(PBKDF2.derive(password: pw, salt: PBKDF2.unhex(next.salt), iterations: next.iterations))
            next.hasPassword = true
        } else if removePassword {
            if committed { return Response(ok: false, error: "Verpflichtung aktiv – das Passwort kann nicht entfernt werden.") }
            next.hasPassword = false; next.hash = ""; next.salt = ""
        }
        if committed && (d < next.delayMin || w > next.windowMin) {
            return Response(ok: false, error: "Verpflichtung aktiv – Wartezeit darf nicht kürzer, Entsperrfenster nicht länger werden.")
        }
        next.delayMin = d; next.windowMin = w
        if commitDays > 0 { next.commitUntil = max(next.commitUntil, now + Double(commitDays) * 86400) }
        state.lock = next
        state.unlock = UnlockState()
        return Response(ok: true)
    }

    /// Daemon deinstallieren: nur entsperrt und ohne Verpflichtung.
    public func mayUninstall(now: Double) -> Response {
        if state.lock.commitUntil > now { return Response(ok: false, error: "Verpflichtung aktiv – Deinstallation nicht möglich.") }
        if !isUnlocked(now) { var r = Response(ok: false, error: "Zum Deinstallieren erst entsperren."); r.locked = true; return r }
        return Response(ok: true)
    }

    // MARK: Hilfsfunktionen
    public struct RuleInfo: Codable {
        public var id: String; public var name: String
        public var state: String          // "gate" | "blocked" | "open"
        public var reason: String?
        public var until: Double?
        public var opensUsed: Int; public var opensMax: Int?
        public var minUsed: Int; public var minMax: Double?
        public var delay: Int
    }

    public func info(_ r: Rule, now: Double) -> RuleInfo {
        let u = state.usage.rules[r.id]
        let st = r.enabled ? status(r, now: now) : nil
        let stateName = !r.enabled ? "open" : (st == nil ? "open" : (st!.reason == .gate ? "gate" : "blocked"))
        return RuleInfo(id: r.id, name: r.name, state: stateName, reason: st?.reason.rawValue, until: st?.until,
                        opensUsed: u?.opens ?? 0, opensMax: r.maxOpens, minUsed: Int((u?.seconds ?? 0) / 60),
                        minMax: r.dailyMinutes, delay: r.delaySeconds ?? 0)
    }

    public func publicState(now: Double) -> PublicState {
        rollover(now)
        let u = state.unlock
        return PublicState(rules: state.rules, hasPassword: state.lock.hasPassword, delayMin: state.lock.delayMin,
                           windowMin: state.lock.windowMin, commitUntil: state.lock.commitUntil,
                           configured: isConfigured(), unlocked: isUnlocked(now), unlockedUntil: isUnlocked(now) ? u.until : 0,
                           pendingReadyAt: (u.pendingReadyAt.map { now > $0 + Engine.pendingExpire ? nil : $0 } ?? nil),
                           lockoutUntil: u.lockoutUntil > now ? u.lockoutUntil : 0,
                           usage: state.usage, blocked: blockedRules(now: now), now: now)
    }

    public struct ValidationError: Error, CustomStringConvertible { public let description: String }

    public static func sanitize(_ rules: [Rule]) throws -> [Rule] {
        try rules.map { r in
            var x = r
            var seen = Set<String>()
            x.domains = r.domains.map(Domains.normalize).filter { !$0.isEmpty && seen.insert($0).inserted }
            if x.domains.isEmpty { throw ValidationError(description: "Regel „\(r.name)“ braucht mindestens eine gültige Domain") }
            x.schedules = r.schedules.compactMap { s in
                guard Sched.parseHM(s.start) != nil, Sched.parseHM(s.end) != nil else { return nil }
                let days = Array(Set(s.days.filter { (0...6).contains($0) })).sorted()
                return days.isEmpty ? nil : Schedule(days: days, start: s.start, end: s.end)
            }
            if let d = x.dailyMinutes { if d.isNaN || d < 0 { throw ValidationError(description: "Ungültiges Tageslimit") } }
            if let m = x.maxOpens, m < 0 { throw ValidationError(description: "Ungültige Anzahl Öffnungen") }
            if let d = x.delaySeconds { x.delaySeconds = min(300, max(0, d)) }
            x.name = String((r.name.isEmpty ? x.domains[0] : r.name).prefix(60))
            return x
        }
    }

    /// Lockert `new` etwas gegenüber `old`? Liefert den Grund.
    public static func looseningReason(old: [Rule], new: [Rule]) -> String? {
        let byId = Dictionary(new.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for o in old {
            guard let n = byId[o.id] else { return "Regel „\(o.name)“ würde gelöscht" }
            if o.enabled && !n.enabled { return "Regel „\(o.name)“ würde deaktiviert" }
            for d in o.domains where !n.domains.contains(d) { return "Domain „\(d)“ würde entfernt" }
            if let od = o.dailyMinutes, n.dailyMinutes == nil || n.dailyMinutes! > od { return "Tageslimit von „\(o.name)“ würde erhöht" }
            if let om = o.maxOpens, n.maxOpens == nil || n.maxOpens! > om { return "Öffnungs-Limit von „\(o.name)“ würde erhöht" }
            if !o.schedules.isEmpty {
                let mo = Sched.weekMask(o.schedules), mn = Sched.weekMask(n.schedules)
                for i in 0..<10080 where mo[i] && !mn[i] { return "Sperrzeiten von „\(o.name)“ würden verkleinert" }
            }
        }
        return nil
    }

    /// Anfrage bearbeiten (vom Daemon aufgerufen). Der Aufrufer speichert danach den Zustand.
    public func handle(_ q: Request, realNow: Double) -> Response {
        let now = clock(realNow)
        rollover(now)
        switch q.cmd {
        case "getState":
            var r = Response(ok: true); r.state = publicState(now: now); return r
        case "tick":
            let res = tick(ruleIds: q.ruleIds ?? [], now: now)
            var r = Response(ok: true); r.blocked = res.kick; r.gate = res.gate; return r
        case "grant": return grant(ruleIds: q.ruleIds ?? [], now: now)
        case "heartbeat":
            heartbeat(now); return Response(ok: true)
        case "unlock": return unlock(password: q.password, now: now)
        case "cancelPending": cancelPending(); return Response(ok: true)
        case "relock": relock(); return Response(ok: true)
        case "saveRules": return saveRules(q.rules ?? [], now: now)
        case "saveLock":
            return saveLock(newPassword: q.newPassword, removePassword: q.removePassword ?? false,
                            delayMin: q.delayMin ?? state.lock.delayMin, windowMin: q.windowMin ?? state.lock.windowMin,
                            commitDays: q.commitDays ?? 0, now: now)
        default: return Response(ok: false, error: "Unbekannter Befehl")
        }
    }
}
