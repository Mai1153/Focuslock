import Foundation
import FocusCore

// Root-Daemon. Pfade lassen sich für Tests per Umgebungsvariable ändern.
let env = ProcessInfo.processInfo.environment
let dir = env["FOCUSLOCK_DIR"] ?? "/Library/Application Support/FocusLock"
let sockPath = env["FOCUSLOCK_SOCK"] ?? UnixSocket.defaultPath
let hostsPath = env["FOCUSLOCK_HOSTS"] ?? "/etc/hosts"
let isRealSystem = env["FOCUSLOCK_HOSTS"] == nil
let statePath = dir + "/state.json"

try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])

func loadState() -> PersistedState {
    guard let d = FileManager.default.contents(atPath: statePath),
          let s = try? JSONDecoder().decode(PersistedState.self, from: d) else { return PersistedState() }
    return s
}

let engine = Engine(state: loadState(), startedAt: Date().timeIntervalSince1970)
let lock = NSLock()
var lastHostsApplied: [String]? = nil
var lastSaved = Data()

func saveIfChanged() {
    guard let d = try? JSONEncoder().encode(engine.state), d != lastSaved else { return }
    let tmp = statePath + ".tmp"
    if FileManager.default.createFile(atPath: tmp, contents: d, attributes: [.posixPermissions: 0o600]) {
        if rename(tmp, statePath) == 0 { lastSaved = d }
    }
}

func flushDNS() {
    guard isRealSystem else { return }
    for (exe, args) in [("/usr/bin/dscacheutil", ["-flushcache"]), ("/usr/bin/killall", ["-HUP", "mDNSResponder"])] {
        let p = Process(); p.executableURL = URL(fileURLWithPath: exe); p.arguments = args
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        try? p.run(); p.waitUntilExit()
    }
}

/// Hosts-Datei an den gewünschten Zustand angleichen (auch wenn jemand sie von Hand zurückgesetzt hat).
func applyHosts(force: Bool = false) {
    let now = engine.clock(Date().timeIntervalSince1970)
    let wanted = engine.blockedHosts(now: now)
    let current = (try? String(contentsOfFile: hostsPath, encoding: .utf8)) ?? ""
    let next = HostsFile.render(existing: current, hosts: wanted)
    if next != current {
        try? next.write(toFile: hostsPath, atomically: true, encoding: .utf8)
        flushDNS()
    } else if force || lastHostsApplied != wanted {
        flushDNS()
    }
    lastHostsApplied = wanted
}

func selfUninstall() {
    lock.lock(); engine.state.rules = []; applyHosts(force: true); lock.unlock()
    guard isRealSystem else { exit(0) }
    let script = "sleep 1; /bin/launchctl bootout system/de.focuslock.daemon; rm -f /Library/LaunchDaemons/de.focuslock.daemon.plist /Library/PrivilegedHelperTools/de.focuslock.daemon; rm -rf '\(dir)'"
    let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/sh"); p.arguments = ["-c", script]
    try? p.run()
    exit(0)
}

// Hintergrundschleife: alle 5 s Hosts prüfen/durchsetzen, Zustand sichern.
Thread.detachNewThread {
    while true {
        lock.lock()
        let now = engine.clock(Date().timeIntervalSince1970)
        engine.rollover(now)
        applyHosts()
        saveIfChanged()
        lock.unlock()
        Thread.sleep(forTimeInterval: 5)
    }
}

lock.lock(); applyHosts(force: true); lock.unlock()

// Entsperr-Seite für gesperrte Tabs (http://127.0.0.1:47373/?n=Name)
let httpPort = UInt16(env["FOCUSLOCK_PORT"] ?? "") ?? LocalHTTP.defaultPort
func handleHTTP(_ q: HTTPRequest) -> HTTPResponse {
    // Nur Anfragen an 127.0.0.1:Port (Schutz vor DNS-Rebinding) und – bei POST – nur aus unserer eigenen Seite.
    let host = q.headers["host"] ?? ""
    guard host == "127.0.0.1:\(httpPort)" || host == "localhost:\(httpPort)" else { return HTTPResponse(status: 403, html: "Forbidden") }
    lock.lock(); defer { lock.unlock() }
    let now = engine.clock(Date().timeIntervalSince1970)
    engine.rollover(now)
    func rule(_ id: String?) -> Rule? { engine.state.rules.first { $0.id == id } }
    switch (q.method, q.path) {
    case ("GET", "/"):
        return HTTPResponse(html: GatePage.html)
    case ("GET", "/api/rules"):
        return .json(engine.state.rules.filter { $0.enabled }.map { engine.info($0, now: now) })
    case ("GET", "/api/info"):
        guard let r = rule(q.query["r"]) else { return .json(["error": AnyCodable("not found")], status: 404) }
        return .json(engine.info(r, now: now))
    case ("POST", "/api/grant"):
        guard q.headers["x-focuslock"] == "1" else { return .json(["error": AnyCodable("forbidden")], status: 403) }
        if let o = q.headers["origin"], o != "http://127.0.0.1:\(httpPort)" { return .json(["error": AnyCodable("forbidden")], status: 403) }
        guard let r = rule(q.query["r"]) else { return .json(["error": AnyCodable("not found")], status: 404) }
        let res = engine.grant(ruleIds: [r.id], now: now)
        applyHosts(); saveIfChanged()
        return .json(["ok": AnyCodable(res.ok), "error": AnyCodable(res.error ?? "")])
    default:
        return HTTPResponse(status: 404, html: "Not found")
    }
}
Thread.detachNewThread { LocalHTTP.serve(port: httpPort, handler: handleHTTP) }

UnixSocket.serve(path: sockPath) { req in
    lock.lock(); defer { lock.unlock() }
    if req.cmd == "uninstall" {
        let now = engine.clock(Date().timeIntervalSince1970)
        let r = engine.mayUninstall(now: now)
        if r.ok { DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { selfUninstall() } }
        return r
    }
    let resp = engine.handle(req, realNow: Date().timeIntervalSince1970)
    if req.cmd != "getState" && req.cmd != "tick" && req.cmd != "heartbeat" { applyHosts(); saveIfChanged() }
    else if req.cmd == "tick" { applyHosts() }
    return resp
}
