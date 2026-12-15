import Foundation

public struct Schedule: Codable, Equatable {
    public var days: [Int]      // 0 = Sonntag … 6 = Samstag
    public var start: String    // "HH:mm"
    public var end: String
    public init(days: [Int], start: String, end: String) { self.days = days; self.start = start; self.end = end }
}

public struct Rule: Codable, Equatable, Identifiable {
    public var id: String
    public var name: String
    public var enabled: Bool
    public var domains: [String]
    public var schedules: [Schedule]
    public var dailyMinutes: Double?
    public var maxOpens: Int?
    /// Wartezeit (Sekunden) auf der Bestätigungsseite, bevor „OK, entsperren“ aktiv wird.
    public var delaySeconds: Int?
    public init(id: String = UUID().uuidString, name: String, enabled: Bool = true, domains: [String],
                schedules: [Schedule] = [], dailyMinutes: Double? = nil, maxOpens: Int? = nil, delaySeconds: Int? = nil) {
        self.id = id; self.name = name; self.enabled = enabled; self.domains = domains
        self.schedules = schedules; self.dailyMinutes = dailyMinutes; self.maxOpens = maxOpens; self.delaySeconds = delaySeconds
    }
}

public struct LockConfig: Codable, Equatable {
    public var hasPassword = false
    public var hash = ""
    public var salt = ""
    public var iterations = 200_000
    public var delayMin = 0
    public var windowMin = 5
    public var commitUntil: Double = 0
    public init() {}
}

public struct RuleUsage: Codable, Equatable {
    public var seconds: Double = 0
    public var opens: Int = 0
    public var lastSeen: Double = 0
    /// Beginn des bestätigten Besuchs (0 = keiner).
    public var sessionStart: Double = 0
    public init() {}
}

public struct Usage: Codable, Equatable {
    public var day: String = ""
    public var rules: [String: RuleUsage] = [:]
    public init() {}
}

public struct UnlockState: Codable, Equatable {
    public var until: Double = 0
    public var pendingReadyAt: Double? = nil
    public var fails = 0
    public var lockoutUntil: Double = 0
    public init() {}
}

public enum BlockReason: String, Codable { case schedule, time, opens, appOffline, gate }

public struct BlockInfo: Codable, Equatable {
    public var reason: BlockReason
    public var until: Double?
}

/// Alles, was der Daemon speichert.
public struct PersistedState: Codable {
    public var rules: [Rule] = []
    public var lock = LockConfig()
    public var unlock = UnlockState()
    public var usage = Usage()
    public var lastClock: Double = 0
    public init() {}
}

/// Was die App sehen darf (ohne Passwort-Hash).
public struct PublicState: Codable {
    public var rules: [Rule]
    public var hasPassword: Bool
    public var delayMin: Int
    public var windowMin: Int
    public var commitUntil: Double
    public var configured: Bool
    public var unlocked: Bool
    public var unlockedUntil: Double
    public var pendingReadyAt: Double?
    public var lockoutUntil: Double
    public var usage: Usage
    public var blocked: [String: BlockInfo]
    public var now: Double
}

public struct Request: Codable {
    public var cmd: String
    public var password: String?
    public var rules: [Rule]?
    public var ruleIds: [String]?
    public var newPassword: String?
    public var removePassword: Bool?
    public var delayMin: Int?
    public var windowMin: Int?
    public var commitDays: Int?
    public init(cmd: String) { self.cmd = cmd }
}

public struct Response: Codable {
    public var ok: Bool
    public var error: String?
    public var waiting: Bool?
    public var readyAt: Double?
    public var locked: Bool?
    public var state: PublicState?
    public var blocked: [String]?       // Antwort auf "tick": Regeln, die jetzt gesperrt sind
    public var gate: [String]?          // Antwort auf "tick": Regeln, die erst bestätigt werden müssen
    public init(ok: Bool, error: String? = nil) { self.ok = ok; self.error = error }
}

/// Kleiner Helfer, um gemischte JSON-Antworten zu schreiben.
public struct AnyCodable: Encodable, ExpressibleByStringLiteral, ExpressibleByBooleanLiteral {
    private let value: Encodable
    public init(_ v: Encodable) { value = v }
    public init(stringLiteral s: String) { value = s }
    public init(booleanLiteral b: Bool) { value = b }
    public func encode(to encoder: Encoder) throws { try value.encode(to: encoder) }
}
