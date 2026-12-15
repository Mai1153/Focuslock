import AppKit
import FocusCore

/// Liest die Adresse des vordersten Tabs per AppleScript – für alle gängigen Browser mit Skript-Unterstützung.
enum Browsers {
    enum Kind { case safari, chromium, search }
    struct Info { let name: String; let kind: Kind }

    static let known: [String: Info] = [
        "com.apple.Safari": Info(name: "Safari", kind: .safari),
        "com.apple.SafariTechnologyPreview": Info(name: "Safari Technology Preview", kind: .safari),
        "com.google.Chrome": Info(name: "Google Chrome", kind: .chromium),
        "com.google.Chrome.beta": Info(name: "Google Chrome Beta", kind: .chromium),
        "com.brave.Browser": Info(name: "Brave Browser", kind: .chromium),
        "com.microsoft.edgemac": Info(name: "Microsoft Edge", kind: .chromium),
        "com.vivaldi.Vivaldi": Info(name: "Vivaldi", kind: .chromium),
        "com.operasoftware.Opera": Info(name: "Opera", kind: .chromium),
        "company.thebrowser.Browser": Info(name: "Arc", kind: .chromium),
        "org.chromium.Chromium": Info(name: "Chromium", kind: .chromium),
        "com.officecommun.search": Info(name: "Search", kind: .search),
    ]

    /// Browser ohne AppleScript-Tabzugriff (Firefox, Tor …): Zeit/Öffnungen können nicht gemessen werden.
    static let unmeasurable: Set<String> = ["org.mozilla.firefox", "org.mozilla.firefoxdeveloperedition", "org.torproject.torbrowser", "app.zen-browser.zen"]

    private static let queue = DispatchQueue(label: "focuslock.applescript")

    /// Ergebnis eines Skriptlaufs: Text oder Fehlernummer (-1743 = keine Automation-Erlaubnis).
    private static func run(_ source: String) -> (text: String?, error: Int?) {
        var result: (String?, Int?) = (nil, nil)
        queue.sync {
            var err: NSDictionary?
            guard let script = NSAppleScript(source: source) else { return }
            let out = script.executeAndReturnError(&err)
            if let e = err { result = (nil, (e["NSAppleScriptErrorNumber"] as? NSNumber)?.intValue ?? -1) }
            else { result = (out.stringValue, nil) }
        }
        return result
    }

    enum Front {
        case notBrowser
        case page(bundleID: String, url: String)
        case failed(bundleID: String, name: String, code: Int?)   // z. B. Automation nicht erlaubt, privates Fenster
    }

    /// Der vorderste Browser und die Adresse seines vordersten Tabs.
    static func frontmost() -> Front {
        guard let app = NSWorkspace.shared.frontmostApplication, let id = app.bundleIdentifier,
              let info = known[id] else { return .notBrowser }
        let src: String
        switch info.kind {
        case .safari:
            src = "tell application id \"\(id)\" to return URL of current tab of front window"
        case .chromium:
            src = "tell application id \"\(id)\" to return URL of active tab of front window"
        case .search:
            // Search: erstes Fenster mit sichtbarem (nicht privatem) Tab; kleine Fenster/Einstellungen überspringen.
            src = """
            tell application id "\(id)"
              repeat with w in windows
                try
                  set t to current tab of w
                  if t is not missing value then return URL of t
                end try
              end repeat
            end tell
            return ""
            """
        }
        let r = run(src)
        if let u = r.text, !u.isEmpty { return .page(bundleID: id, url: u) }
        return .failed(bundleID: id, name: info.name, code: r.error)
    }

    static func canRedirect(_ bundleID: String) -> Bool {
        guard let k = known[bundleID]?.kind else { return false }
        return k == .safari || k == .chromium
    }

    /// Tab auf eine Adresse umleiten (nur wo der Browser das per Skript erlaubt). Nie file:// verwenden – Safari reicht das an den Finder weiter.
    static func redirectFrontTab(bundleID: String, to url: String) {
        guard let info = known[bundleID] else { return }
        let u = url.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        switch info.kind {
        case .safari: _ = run("tell application id \"\(bundleID)\" to set URL of current tab of front window to \"\(u)\"")
        case .chromium: _ = run("tell application id \"\(bundleID)\" to set URL of active tab of front window to \"\(u)\"")
        case .search: break
        }
    }

    static func host(of urlString: String) -> String? {
        guard let u = URL(string: urlString), let h = u.host, u.scheme == "http" || u.scheme == "https" else { return nil }
        return h.lowercased()
    }
}
