import AppKit

/// Installiert/aktualisiert den Root-Daemon einmalig per Admin-Abfrage des Systems.
enum Installer {
    static func install() -> String? {
        guard let res = Bundle.main.resourcePath else { return "Resources nicht gefunden." }
        let script = res + "/install.sh"
        guard FileManager.default.fileExists(atPath: script) else { return "install.sh fehlt im App-Paket." }
        func q(_ s: String) -> String { s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") }
        let apple = "do shell script \"/bin/bash \" & quoted form of \"\(q(script))\" & \" \" & quoted form of \"\(q(res))\" with administrator privileges"
        var err: NSDictionary?
        _ = NSAppleScript(source: apple)?.executeAndReturnError(&err)
        if let e = err { return (e["NSAppleScriptErrorMessage"] as? String) ?? "Installation abgebrochen." }
        return nil
    }
}
