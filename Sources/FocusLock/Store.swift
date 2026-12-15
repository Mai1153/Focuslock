import AppKit
import SwiftUI
import Combine
import FocusCore

/// Was das schwebende Fenster gerade zeigt.
struct Prompt: Equatable {
    enum Kind { case gate, blocked }
    var kind: Kind
    var ruleId: String
    var ruleName: String
    var bundleID: String
    var lines: [String]
    var delay: Int
    /// Adresse des Tabs vor der Sperre; Tab steht währenddessen auf about:blank, damit nichts im Hintergrund läuft.
    var originalURL: String? = nil
}

@MainActor
final class Store: ObservableObject {
    @Published var state: PublicState?
    @Published var reachable = false
    @Published var banner: String?
    @Published var bannerIsError = false
    @Published var frontHost: String?
    @Published var unmeasurableFront: String?
    @Published var automationIssue: String?
    @Published var prompt: Prompt?
    @Published var promptHidden = false

    private var timer: Timer?
    private var tickBusy = false
    private var lastRefresh: Date = .distantPast
    private var cooldown: [String: Date] = [:]
    private var bag = Set<AnyCancellable>()

    func start() {
        guard timer == nil else { return }
        $prompt.removeDuplicates().sink { p in PanelController.shared.present(p, store: self) }.store(in: &bag)
        $promptHidden.removeDuplicates().sink { h in PanelController.shared.setHidden(h) }.store(in: &bag)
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

    // MARK: Bestätigungsfenster
    /// „OK, entsperren“: zählt eine Öffnung und startet den Besuch.
    func confirmGate() {
        guard let p = prompt, p.kind == .gate else { prompt = nil; return }
        Task {
            var q = Request(cmd: "grant"); q.ruleIds = [p.ruleId]
            let r = await call(q)
            prompt = nil
            if r?.ok == true {
                if let u = p.originalURL, Browsers.canRedirect(p.bundleID) {
                    let b = p.bundleID
                    Task.detached { Browsers.redirectFrontTab(bundleID: b, to: u) }
                }
                await refresh()
            } else { show(r?.error ?? "Nicht möglich.", error: true) }
        }
    }

    /// „Zurück“: Tab verlassen bzw. Browser ausblenden.
    func dismissAndLeave() {
        guard let p = prompt else { return }
        cooldown[p.ruleId] = Date().addingTimeInterval(8)
        prompt = nil
        leave(bundleID: p.bundleID)
    }

    private func leave(bundleID: String) {
        if Browsers.canRedirect(bundleID) {
            Task.detached { Browsers.redirectFrontTab(bundleID: bundleID, to: "about:blank") }
        } else {
            NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first?.hide()
        }
    }

    // MARK: Nutzung messen
    private func onTimer() {
        if Date().timeIntervalSince(lastRefresh) > 3 { Task { await refresh() } }
        guard reachable, !tickBusy else { return }
        let rules = state?.rules ?? []
        tickBusy = true
        Task.detached { [weak self] in
            let front = Browsers.frontmost()
            let frontApp = await MainActor.run { NSWorkspace.shared.frontmostApplication?.bundleIdentifier }
            var ids: [String] = []
            var host: String?
            var bundle: String?
            var issue: String?
            var pageURL: String?
            switch front {
            case .page(let b, let url):
                bundle = b
                pageURL = url
                if let h = Browsers.host(of: url) {
                    host = h
                    ids = rules.filter { r in r.enabled && r.domains.contains { Domains.matches(host: h, domain: $0) } }.map { $0.id }
                }
            case .failed(let b, let name, let code):
                bundle = b
                if code == -1743 {
                    issue = "FocusLock darf \(name) nicht steuern. Systemeinstellungen › Datenschutz & Sicherheit › Automation › FocusLock › \(name) einschalten."
                }
            case .notBrowser: break
            }
            var q = Request(cmd: ids.isEmpty ? "heartbeat" : "tick"); q.ruleIds = ids
            let resp = UnixSocket.send(q)
            await MainActor.run {
                guard let self = self else { return }
                self.tickBusy = false
                self.handleTick(resp, ids: ids, bundle: bundle, host: host, pageURL: pageURL, issue: issue, frontApp: frontApp, rules: rules)
            }
        }
    }

    private func handleTick(_ resp: Response?, ids: [String], bundle: String?, host: String?, pageURL: String?, issue: String?, frontApp: String?, rules: [Rule]) {
        frontHost = host
        automationIssue = issue
        unmeasurableFront = (frontApp.map { Browsers.unmeasurable.contains($0) } ?? false) ? frontApp : nil
        guard let resp = resp else { return }
        let kick = resp.blocked ?? [], gate = resp.gate ?? []

        // Fenster nur zeigen, solange der Browser (oder FocusLock) vorn ist.
        if let p = prompt {
            promptHidden = !(frontApp == p.bundleID || frontApp == Bundle.main.bundleIdentifier)
            if !promptHidden { PanelController.shared.reposition(bundleID: p.bundleID) }
            // Nutzer ist woanders hin navigiert → Fenster schließen. Leere/Sperrseite zählt nicht (steht absichtlich da).
            if frontApp != Bundle.main.bundleIdentifier, let u = pageURL, !u.hasPrefix("about:"), !u.hasPrefix("http://127.0.0.1:\(LocalHTTP.defaultPort)") {
                if !ids.contains(p.ruleId) { prompt = nil; promptHidden = false }
                else if p.kind == .gate && p.originalURL == nil && !gate.contains(p.ruleId) { prompt = nil; promptHidden = false }
            }
        }
        guard prompt == nil, let b = bundle else { return }

        let now = Date()
        func ready(_ id: String) -> Bool { (cooldown[id] ?? .distantPast) < now }

        if let id = kick.first(where: ready), let rule = rules.first(where: { $0.id == id }) {
            cooldown[id] = now.addingTimeInterval(5)
            if Browsers.canRedirect(b) {
                let url = Blocked.url(name: rule.name)
                Task.detached { Browsers.redirectFrontTab(bundleID: b, to: url) }
            } else {
                prompt = Prompt(kind: .blocked, ruleId: id, ruleName: rule.name, bundleID: b, lines: [blockedText(for: id)], delay: 0)
            }
        } else if let id = gate.first(where: ready), let rule = rules.first(where: { $0.id == id }) {
            var p = Prompt(kind: .gate, ruleId: id, ruleName: rule.name, bundleID: b, lines: gateLines(rule), delay: rule.delaySeconds ?? 0)
            // Seite anhalten: Tab auf eine leere Seite setzen (Video/Ton stoppt); OK stellt die Adresse wieder her.
            if Browsers.canRedirect(b), let u = pageURL {
                p.originalURL = u
                Task.detached { Browsers.redirectFrontTab(bundleID: b, to: "about:blank") }
            }
            prompt = p
            promptHidden = false
        }
    }

    private func gateLines(_ r: Rule) -> [String] {
        let u = state?.usage.rules[r.id]
        var out: [String] = []
        if let mo = r.maxOpens { out.append("Öffnung \((u?.opens ?? 0) + 1) von \(mo) heute") }
        if let dm = r.dailyMinutes {
            let left = max(0, Int(dm) - Int((u?.seconds ?? 0) / 60))
            out.append("\(left) von \(Int(dm)) Minuten übrig")
        }
        return out
    }

    private func blockedText(for id: String) -> String {
        guard let b = state?.blocked[id] else { return "Gerade gesperrt." }
        switch b.reason {
        case .schedule: return "Zu dieser Zeit gesperrt" + (b.until.map { " – wieder ab \(Fmt.time($0)) Uhr" } ?? "")
        case .time: return "Tageslimit aufgebraucht – morgen wieder"
        case .opens: return "Alle Öffnungen für heute verbraucht – morgen wieder"
        case .appOffline: return "Gesperrt, weil FocusLock nicht lief"
        }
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

/// Die Hinweisseite liefert der Daemon auf 127.0.0.1 aus (file:// würde Safari an den Finder geben).
enum Blocked {
    static func url(name: String) -> String {
        var c = URLComponents()
        c.scheme = "http"; c.host = "127.0.0.1"; c.port = Int(LocalHTTP.defaultPort); c.path = "/"
        c.queryItems = [URLQueryItem(name: "n", value: name)]
        return c.url?.absoluteString ?? "about:blank"
    }
}
