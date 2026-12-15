import Foundation

public enum Sched {
    /// Für Tests austauschbar.
    public static var calendar: Calendar = Calendar.current

    public static func parseHM(_ s: String) -> Int? {
        let p = s.split(separator: ":")
        guard p.count == 2, let h = Int(p[0]), let m = Int(p[1]), (0...23).contains(h), (0...59).contains(m) else { return nil }
        return h * 60 + m
    }

    /// dow: 0 = Sonntag … 6 = Samstag, m = Minute des Tages
    public static func blocked(_ schedules: [Schedule], dow: Int, minute m: Int) -> Bool {
        for s in schedules {
            guard let a = parseHM(s.start), let b = parseHM(s.end) else { continue }
            if a == b { if s.days.contains(dow) { return true } }
            else if a < b { if s.days.contains(dow) && m >= a && m < b { return true } }
            else {
                if s.days.contains(dow) && m >= a { return true }
                if s.days.contains((dow + 6) % 7) && m < b { return true }
            }
        }
        return false
    }

    public static func blocked(_ schedules: [Schedule], at t: Double) -> Bool {
        let c = calendar.dateComponents([.weekday, .hour, .minute], from: Date(timeIntervalSince1970: t))
        return blocked(schedules, dow: (c.weekday ?? 1) - 1, minute: (c.hour ?? 0) * 60 + (c.minute ?? 0))
    }

    /// Nächster Zeitpunkt (volle Minute), an dem nicht mehr gesperrt ist. nil = dauerhaft.
    public static func nextFree(_ schedules: [Schedule], after t: Double) -> Double? {
        let start = (t / 60).rounded(.down) * 60
        for i in 1...(10080 + 1440) {
            let x = start + Double(i) * 60
            if !blocked(schedules, at: x) { return x }
        }
        return nil
    }

    public static func nextMidnight(after t: Double) -> Double {
        let d = Date(timeIntervalSince1970: t)
        let next = calendar.nextDate(after: d, matching: DateComponents(hour: 0, minute: 0, second: 0), matchingPolicy: .nextTime) ?? d.addingTimeInterval(86400)
        return next.timeIntervalSince1970
    }

    public static func dayKey(_ t: Double) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: Date(timeIntervalSince1970: t))
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    public static func weekMask(_ schedules: [Schedule]) -> [Bool] {
        (0..<10080).map { blocked(schedules, dow: $0 / 1440, minute: $0 % 1440) }
    }
}

public enum Domains {
    public static func normalize(_ input: String) -> String {
        var s = input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let r = s.range(of: "://") { s = String(s[r.upperBound...]) }
        if let i = s.firstIndex(where: { "/?#".contains($0) }) { s = String(s[..<i]) }
        if let i = s.lastIndex(of: ":"), s[s.index(after: i)...].allSatisfy({ $0.isNumber }) { s = String(s[..<i]) }
        if s.hasPrefix("www.") { s.removeFirst(4) }
        while s.hasSuffix(".") { s.removeLast() }
        let ok = !s.isEmpty && s.first != "." && s.first != "-" && s.last != "-" &&
            s.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-") }
        return ok ? s : ""
    }

    public static func matches(host: String, domain: String) -> Bool {
        let h = host.lowercased()
        return h == domain || h.hasSuffix("." + domain)
    }

    /// Hosts-Dateien kennen keine Wildcards – deshalb die üblichen Namen mit eintragen.
    static let extras: [String: [String]] = [
        "youtube.com": ["youtu.be", "m.youtube.com", "music.youtube.com", "youtube-nocookie.com"],
        "twitter.com": ["x.com", "mobile.twitter.com", "t.co"],
        "x.com": ["twitter.com", "mobile.twitter.com"],
        "facebook.com": ["m.facebook.com", "web.facebook.com", "fb.com"],
        "instagram.com": ["i.instagram.com"],
        "reddit.com": ["old.reddit.com", "new.reddit.com", "np.reddit.com", "i.reddit.com", "redd.it"],
        "tiktok.com": ["m.tiktok.com", "vm.tiktok.com"],
        "twitch.tv": ["m.twitch.tv"],
    ]

    public static func hostEntries(for domain: String) -> [String] {
        var out = [domain, "www." + domain, "m." + domain, "mobile." + domain]
        for e in extras[domain] ?? [] { out.append(e); if e.split(separator: ".").count == 2 { out.append("www." + e) } }
        var seen = Set<String>()
        return out.filter { seen.insert($0).inserted }
    }
}
