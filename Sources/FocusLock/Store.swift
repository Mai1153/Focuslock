import AppKit
import SwiftUI
import UserNotifications
import FocusCore

@MainActor
final class Store: ObservableObject {
    @Published var state: PublicState?
    @Published var reachable = false
    @Published var banner: String?
    @Published var bannerIsError = false
    @Published var frontHost: String?
    @Published var unmeasurableFront: String?

    private var timer: Timer?
    private var tickBusy = false
    private var lastNotify: Date = .distantPast
    private var lastRefresh: Date = .distantPast

    func start() {
        guard timer == nil else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert]) { _, _ in }
        Blocked.writePage()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.onTimer() }
        }
        Task { await refresh() }
    }

    // MARK: Daemon
    func call(_ req: Request) async -> Response? {
        await Task.detached { UnixSocket.send(req) }.value
    }

    func refresh() async {
        let r = await call(Request(cmd: "getState"))
        reachable = r?.ok == true
        if let s = r?.state { state = s }
        lastRefresh = Date()
    }

    func show(_ text: String?, error: Bool = false) { banner = text; bannerIsError = error }

    func saveRules(_ rules: [Rule]) async -> Bool {
        var q = Request(cmd: "saveRules"); q.rules = rules
        let r = await call(q)
        await refresh()
        if r?.ok == true { show("Regeln gespeichert."); return true }
        show(r?.error ?? "Daemon nicht erreichbar.", error: true); return false
    }

    func unlock(_ password: String) async {
        var q = Request(cmd: "unlock"); q.password = password
        let r = await call(q)
        await refresh()
        if r?.ok == true { show("Entsperrt.") }
        else if r?.waiting == true, let t = r?.readyAt {
            show("Wartezeit läuft. Komm ab \(Fmt.time(t)) Uhr zurück und bestätige erneut.")
        } else { show(r?.error ?? "Daemon nicht erreichbar.", error: true) }
    }

    func simple(_ cmd: String) async { _ = await call(Request(cmd: cmd)); await refresh() }

    func saveLock(newPassword: String, remove: Bool, delay: Int, window: Int, commitDays: Int) async {
        var q = Request(cmd: "saveLock")
        q.newPassword = newPassword; q.removePassword = remove; q.delayMin = delay; q.windowMin = window; q.commitDays = commitDays
        let r = await call(q)
        await refresh()
        if r?.ok == true { show("Schutz gespeichert. Die Sitzung wurde gesperrt.") }
        else { show(r?.error ?? "Daemon nicht erreichbar.", error: true) }
    }

    func uninstall() async {
        let r = await call(Request(cmd: "uninstall"))
        if r?.ok == true { show("Schutz wird entfernt."); reachable = false } else { show(r?.error ?? "Nicht möglich.", error: true) }
    }

    func install() {
        if let err = Installer.install() { show(err, error: true) } else { show("Schutz installiert.") }
        Task {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            await refresh()
        }
    }

    // MARK: Nutzung messen
    private func onTimer() {
        if Date().timeIntervalSince(lastRefresh) > 3 { Task { await refresh() } }
        guard reachable, let rules = state?.rules, !tickBusy else { return }
        tickBusy = true
        Task.detached { [weak self] in
            let front = Browsers.frontmost()
            let frontApp = await MainActor.run { NSWorkspace.shared.frontmostApplication?.bundleIdentifier }
            var ids: [String] = []
            var host: String?
            if let f = front, let h = Browsers.host(of: f.url) {
                host = h
                ids = rules.filter { r in r.enabled && r.domains.contains { Domains.matches(host: h, domain: $0) } }.map { $0.id }
            }
            var q = Request(cmd: ids.isEmpty ? "heartbeat" : "tick"); q.ruleIds = ids
            let resp = UnixSocket.send(q)
            let kicked = resp?.blocked ?? []
            if !kicked.isEmpty, let f = front {
                Browsers.redirectFrontTab(bundleID: f.bundleID, to: Blocked.pageURL(for: kicked.first!, rules: rules))
            }
            await MainActor.run {
                guard let self = self else { return }
                self.frontHost = host
                self.unmeasurableFront = (frontApp.map { Browsers.unmeasurable.contains($0) } ?? false) ? frontApp : nil
                if !kicked.isEmpty { self.notifyBlocked(rules.first { $0.id == kicked.first! }?.name ?? "Seite") }
                self.tickBusy = false
            }
        }
    }

    private func notifyBlocked(_ name: String) {
        guard Date().timeIntervalSince(lastNotify) > 10 else { return }
        lastNotify = Date()
        let c = UNMutableNotificationContent()
        c.title = "FocusLock"; c.body = "\(name) ist gerade gesperrt."
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
    }
}

enum Fmt {
    static func time(_ t: Double) -> String {
        let f = DateFormatter(); f.dateStyle = .none; f.timeStyle = .short; f.locale = Locale(identifier: "de_DE")
        return f.string(from: Date(timeIntervalSince1970: t))
    }
    static func dateTime(_ t: Double) -> String {
        let f = DateFormatter(); f.dateStyle = .short; f.timeStyle = .short; f.locale = Locale(identifier: "de_DE")
        return f.string(from: Date(timeIntervalSince1970: t))
    }
}

/// Lokale Hinweisseite, auf die gesperrte Tabs umgeleitet werden.
enum Blocked {
    static var dir: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("FocusLock")
    }
    static var file: URL { dir.appendingPathComponent("blocked.html") }

    static func writePage() {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let html = """
        <!doctype html><meta charset="utf-8"><title>Gesperrt – FocusLock</title>
        <style>body{font:16px -apple-system,system-ui;display:grid;place-items:center;height:100vh;margin:0;background:#f6f6fb;color:#1b1b2f;text-align:center}
        @media(prefers-color-scheme:dark){body{background:#0f0f1a;color:#ececf7}}h1{font-size:28px}p{opacity:.7}</style>
        <div><div style="font-size:56px">🔒</div><h1>Gesperrt</h1><p id="t"></p></div>
        <script>const q=new URLSearchParams(location.search);document.getElementById('t').textContent=(q.get('n')||'Diese Seite')+' ist gerade gesperrt.'</script>
        """
        try? html.write(to: file, atomically: true, encoding: .utf8)
    }

    static func pageURL(for ruleId: String, rules: [Rule]) -> String {
        let name = rules.first { $0.id == ruleId }?.name ?? ""
        var c = URLComponents(url: file, resolvingAgainstBaseURL: false)!
        c.queryItems = [URLQueryItem(name: "n", value: name)]
        return c.url?.absoluteString ?? file.absoluteString
    }
}
