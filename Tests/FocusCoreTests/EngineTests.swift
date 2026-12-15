import XCTest
@testable import FocusCore

final class EngineTests: XCTestCase {
    var cal = Calendar(identifier: .gregorian)
    override func setUp() {
        cal.timeZone = TimeZone(identifier: "UTC")!
        Sched.calendar = cal
        Engine.passwordIterations = 50
    }
    // Montag 2026-12-14 um h:m (UTC)
    func t(_ day: Int, _ h: Int, _ m: Int = 0) -> Double {
        cal.date(from: DateComponents(year: 2026, month: 12, day: day, hour: h, minute: m))!.timeIntervalSince1970
    }
    func engine(_ rules: [Rule], now: Double? = nil) -> Engine {
        var s = PersistedState(); s.rules = rules
        let e = Engine(state: s, startedAt: now ?? t(14, 12)); return e
    }
    let night = [Schedule(days: [1, 2, 3, 4, 5], start: "22:00", end: "07:00")]

    func testSHA256AndPBKDF2Vectors() {
        XCTAssertEqual(PBKDF2.hex(SHA256.hash(Array("abc".utf8))), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        // RFC 7914 / bekannte Vektoren für PBKDF2-HMAC-SHA256
        XCTAssertEqual(PBKDF2.hex(PBKDF2.portable(password: Array("password".utf8), salt: Array("salt".utf8), iterations: 1)).prefix(32), "120fb6cffcf8b32c43e7225256c4f837")
        XCTAssertEqual(PBKDF2.hex(PBKDF2.derive(password: "password", salt: Array("salt".utf8), iterations: 2)).prefix(32), "ae4d0c95af6b46d32d0adff928f06dd0")
        XCTAssertEqual(PBKDF2.hex(PBKDF2.derive(password: "password", salt: Array("salt".utf8), iterations: 1)).prefix(32), "120fb6cffcf8b32c43e7225256c4f837")
    }

    func testDomains() {
        XCTAssertEqual(Domains.normalize("https://www.Reddit.com/r/x?y"), "reddit.com")
        XCTAssertEqual(Domains.normalize("localhost:8000"), "localhost")
        XCTAssertEqual(Domains.normalize("not a domain"), "")
        XCTAssertTrue(Domains.matches(host: "old.reddit.com", domain: "reddit.com"))
        XCTAssertFalse(Domains.matches(host: "notreddit.com", domain: "reddit.com"))
        XCTAssertTrue(Domains.hostEntries(for: "youtube.com").contains("youtu.be"))
    }

    func testScheduleOvernight() {
        XCTAssertTrue(Sched.blocked(night, dow: 1, minute: 23 * 60))
        XCTAssertTrue(Sched.blocked(night, dow: 6, minute: 3 * 60))   // Fr-Nacht
        XCTAssertFalse(Sched.blocked(night, dow: 6, minute: 23 * 60))
        XCTAssertFalse(Sched.blocked(night, dow: 1, minute: 3 * 60))
        XCTAssertFalse(Sched.blocked(night, dow: 3, minute: 12 * 60))
        // 2026-12-14 ist Montag
        XCTAssertTrue(Sched.blocked(night, at: t(14, 23)))
        let nf = Sched.nextFree(night, after: t(14, 23))!
        XCTAssertEqual(nf, t(15, 7))
    }

    func testScheduleBlocksHosts() {
        let e = engine([Rule(id: "a", name: "YT", domains: ["youtube.com"], schedules: night)])
        XCTAssertTrue(e.blockedHosts(now: t(14, 12)).isEmpty)
        let h = e.blockedHosts(now: t(14, 23))
        XCTAssertTrue(h.contains("youtube.com") && h.contains("www.youtube.com") && h.contains("youtu.be"))
    }

    func testTimeLimitOnlyCountsInGrantedSession() {
        let e = engine([Rule(id: "a", name: "R", domains: ["reddit.com"], dailyMinutes: 1)])
        var now = t(14, 12)
        let r0 = e.tick(ruleIds: ["a"], now: now)
        XCTAssertEqual(r0.gate, ["a"], "ohne Bestätigung: Bestätigungsseite")
        XCTAssertNil(e.state.usage.rules["a"], "ohne Bestätigung keine Zeit gezählt")
        XCTAssertTrue(e.grant(ruleIds: ["a"], now: now).ok)
        for _ in 0..<59 { now += 1; let r = e.tick(ruleIds: ["a"], now: now); XCTAssertTrue(r.kick.isEmpty && r.gate.isEmpty) }
        XCTAssertNil(e.status(e.state.rules[0], now: now))
        now += 1; XCTAssertEqual(e.tick(ruleIds: ["a"], now: now).kick, ["a"], "Limit erreicht → raus")
        XCTAssertEqual(e.status(e.state.rules[0], now: now)?.reason, .time)
        e.heartbeat(now + 100)
        XCTAssertFalse(e.grant(ruleIds: ["a"], now: now + 100).ok, "kein neuer Besuch nach Limit")
        e.rollover(t(15, 8)); e.heartbeat(t(15, 8))
        XCTAssertEqual(e.status(e.state.rules[0], now: t(15, 8))?.reason, .gate, "neuer Tag: wieder bestätigen")
    }

    func testOpensNeedConfirmation() {
        let e = engine([Rule(id: "a", name: "R", domains: ["reddit.com"], maxOpens: 2)])
        var now = t(14, 12)
        XCTAssertEqual(e.tick(ruleIds: ["a"], now: now).gate, ["a"])
        XCTAssertTrue(e.grant(ruleIds: ["a"], now: now).ok)                       // Öffnung 1
        for _ in 0..<10 { now += 1; XCTAssertTrue(e.tick(ruleIds: ["a"], now: now).gate.isEmpty) }
        XCTAssertEqual(e.state.usage.rules["a"]?.opens, 1)
        now += 120                                                                   // weg gewesen
        XCTAssertEqual(e.tick(ruleIds: ["a"], now: now).gate, ["a"], "nach Pause neue Bestätigung")
        XCTAssertTrue(e.grant(ruleIds: ["a"], now: now).ok)                       // Öffnung 2
        XCTAssertEqual(e.state.usage.rules["a"]?.opens, 2)
        XCTAssertTrue(e.grant(ruleIds: ["a"], now: now + 1).ok, "im laufenden Besuch kein Doppelzählen")
        XCTAssertEqual(e.state.usage.rules["a"]?.opens, 2)
        e.heartbeat(now + 100)
        XCTAssertEqual(e.status(e.state.rules[0], now: now + 100)?.reason, .opens, "nach dem Besuch gesperrt")
        XCTAssertEqual(e.tick(ruleIds: ["a"], now: now + 100).kick, ["a"], "Öffnung 3 wird gesperrt")
        XCTAssertFalse(e.grant(ruleIds: ["a"], now: now + 100).ok)
        XCTAssertTrue(e.blockedHosts(now: now + 100).contains("reddit.com"))
    }

    func testGatedRuleIsBlockedInNetworkUntilGranted() {
        let e = engine([Rule(id: "a", name: "YT", domains: ["youtube.com"], dailyMinutes: 5, maxOpens: 5)])
        let now = t(14, 12)
        XCTAssertTrue(e.blockedHosts(now: now).contains("youtube.com"), "ohne Bestätigung im Netz gesperrt")
        XCTAssertEqual(e.info(e.state.rules[0], now: now).state, "gate")
        XCTAssertTrue(e.grant(ruleIds: ["a"], now: now).ok)
        XCTAssertTrue(e.blockedHosts(now: now + 1).isEmpty, "nach OK frei")
        XCTAssertEqual(e.info(e.state.rules[0], now: now + 1).state, "open")
        e.heartbeat(now + 100)
        XCTAssertTrue(e.blockedHosts(now: now + 100).contains("youtube.com"), "nach dem Besuch wieder gesperrt")
    }

    func testScheduleOnlyRuleHasNoGate() {
        let e = engine([Rule(id: "a", name: "N", domains: ["x.com"], schedules: night)])
        XCTAssertTrue(e.tick(ruleIds: ["a"], now: t(14, 12)).gate.isEmpty)
        XCTAssertEqual(e.tick(ruleIds: ["a"], now: t(14, 23)).kick, ["a"])
    }

    func testAppOfflineFailClosed() {
        let e = engine([Rule(id: "a", name: "R", domains: ["reddit.com"], dailyMinutes: 10),
                        Rule(id: "b", name: "Nur Zeitplan", domains: ["x.com"], schedules: night)], now: t(14, 12))
        XCTAssertEqual(e.status(e.state.rules[0], now: t(14, 12, 1))?.reason, .gate)
        XCTAssertEqual(e.status(e.state.rules[0], now: t(14, 12, 3))?.reason, .appOffline)
        XCTAssertNil(e.status(e.state.rules[1], now: t(14, 12, 3)), "ohne Limits keine App nötig")
    }

    func testLooseningRules() {
        let base = [Rule(id: "a", name: "A", domains: ["x.com"], schedules: night, dailyMinutes: 10, maxOpens: 3)]
        func mod(_ f: (inout Rule) -> Void) -> [Rule] { var r = base; f(&r[0]); return r }
        XCTAssertNil(Engine.looseningReason(old: base, new: base))
        XCTAssertNil(Engine.looseningReason(old: base, new: mod { $0.dailyMinutes = 5; $0.maxOpens = 2; $0.domains.append("y.com"); $0.schedules.append(Schedule(days: [0, 6], start: "00:00", end: "00:00")) }))
        XCTAssertNotNil(Engine.looseningReason(old: base, new: mod { $0.dailyMinutes = 11 }))
        XCTAssertNotNil(Engine.looseningReason(old: base, new: mod { $0.dailyMinutes = nil }))
        XCTAssertNotNil(Engine.looseningReason(old: base, new: mod { $0.maxOpens = 4 }))
        XCTAssertNotNil(Engine.looseningReason(old: base, new: mod { $0.enabled = false }))
        XCTAssertNotNil(Engine.looseningReason(old: base, new: mod { $0.domains = [] }))
        XCTAssertNotNil(Engine.looseningReason(old: base, new: mod { $0.schedules[0].end = "06:00" }))
        XCTAssertNotNil(Engine.looseningReason(old: base, new: mod { $0.schedules[0].days = [1, 2, 3, 4] }))
        XCTAssertNotNil(Engine.looseningReason(old: base, new: []))
        XCTAssertNil(Engine.looseningReason(old: base, new: mod { $0.schedules[0].start = "21:00" }))
    }

    func testLockFlow() {
        let e = engine([])
        var now = t(14, 12)
        XCTAssertTrue(e.unlock(password: nil, now: now).ok, "ohne Schutz offen")
        XCTAssertTrue(e.saveLock(newPassword: "geheim", removePassword: false, delayMin: 0, windowMin: 5, commitDays: 0, now: now).ok)
        let rules = [Rule(id: "a", name: "A", domains: ["x.com"], dailyMinutes: 10)]
        XCTAssertTrue(e.saveRules(rules, now: now).ok, "Hinzufügen immer erlaubt")
        var loose = rules; loose[0].dailyMinutes = 60
        let r = e.saveRules(loose, now: now); XCTAssertFalse(r.ok); XCTAssertEqual(r.locked, true)
        XCTAssertFalse(e.saveRules([], now: now).ok)
        XCTAssertFalse(e.unlock(password: "falsch", now: now).ok)
        XCTAssertFalse(e.saveLock(newPassword: "neu123", removePassword: false, delayMin: 0, windowMin: 5, commitDays: 0, now: now).ok, "Passwort ändern braucht Entsperren")
        for _ in 0..<4 { _ = e.unlock(password: "falsch", now: now) }
        XCTAssertTrue(e.unlock(password: "geheim", now: now).error?.contains("gesperrt") ?? false, "Lockout")
        now += 901
        XCTAssertTrue(e.unlock(password: "geheim", now: now).ok)
        XCTAssertTrue(e.saveRules(loose, now: now).ok, "Lockern nach Entsperren")
        // Wartezeit + Verpflichtung
        XCTAssertTrue(e.saveLock(newPassword: nil, removePassword: false, delayMin: 30, windowMin: 5, commitDays: 7, now: now).ok)
        XCTAssertFalse(e.isUnlocked(now))
        let w = e.unlock(password: "geheim", now: now); XCTAssertEqual(w.waiting, true)
        XCTAssertEqual(e.unlock(password: "geheim", now: now + 60).waiting, true)
        now += 31 * 60
        XCTAssertTrue(e.unlock(password: "geheim", now: now).ok)
        var tight = loose; tight[0].dailyMinutes = 30
        XCTAssertTrue(e.saveRules(tight, now: now).ok, "Verschärfen unter Verpflichtung")
        let c = e.saveRules(loose, now: now); XCTAssertFalse(c.ok); XCTAssertTrue(c.error!.contains("Verpflichtung"))
        XCTAssertFalse(e.saveLock(newPassword: nil, removePassword: true, delayMin: 0, windowMin: 5, commitDays: 0, now: now).ok)
        XCTAssertFalse(e.mayUninstall(now: now).ok)
        // nach Ablauf der Verpflichtung
        now += 8 * 86400
        XCTAssertTrue(e.unlock(password: "geheim", now: now).waiting ?? false)
    }

    func testClockNeverGoesBack() {
        let e = engine([])
        XCTAssertEqual(e.clock(1000), 1000)
        XCTAssertEqual(e.clock(500), 1000)
        XCTAssertEqual(e.clock(1500), 1500)
    }

    func testHostsRender() {
        let orig = "127.0.0.1 localhost\n"
        let a = HostsFile.render(existing: orig, hosts: ["x.com"])
        XCTAssertTrue(a.contains("0.0.0.0 x.com"))
        let b = HostsFile.render(existing: a, hosts: ["y.com"])
        XCTAssertFalse(b.contains("x.com")); XCTAssertTrue(b.contains("y.com"))
        XCTAssertEqual(HostsFile.render(existing: b, hosts: []), orig)
        XCTAssertEqual(HostsFile.render(existing: a, hosts: ["x.com"]), a, "idempotent")
    }
}
