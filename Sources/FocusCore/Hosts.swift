import Foundation

public enum HostsFile {
    public static let begin = "# >>> FocusLock begin (nicht von Hand ändern)"
    public static let end = "# <<< FocusLock end"

    /// Liefert den neuen Dateiinhalt mit dem FocusLock-Block für `hosts` (ohne alten Block).
    public static func render(existing: String, hosts: [String]) -> String {
        var lines = existing.components(separatedBy: "\n")
        if let b = lines.firstIndex(of: begin), let e = lines.firstIndex(of: end), e >= b {
            lines.removeSubrange(b...e)
        }
        while lines.last == "" { lines.removeLast() }
        if !hosts.isEmpty {
            lines.append(begin)
            for h in hosts { lines.append("0.0.0.0 \(h)"); lines.append("::1 \(h)") }
            lines.append(end)
        }
        return lines.joined(separator: "\n") + "\n"
    }
}
