import SwiftUI
import AppKit
import FocusCore

let dayNames: [(String, Int)] = [("Mo", 1), ("Di", 2), ("Mi", 3), ("Do", 4), ("Fr", 5), ("Sa", 6), ("So", 0)]

// MARK: Menüleiste
struct MenuView: View {
    @EnvironmentObject var store: Store
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("FocusLock").font(.headline)
            if !store.reachable {
                Text("Schutz nicht installiert").foregroundColor(.secondary)
            } else if let s = store.state {
                ForEach(s.rules) { r in
                    HStack {
                        Text(r.name)
                        Spacer()
                        Text(statusText(r, s)).font(.caption).foregroundColor(s.blocked[r.id] != nil ? .red : .secondary)
                    }
                }
                if s.rules.isEmpty { Text("Keine Regeln").foregroundColor(.secondary) }
            }
            Divider()
            Button("Fenster öffnen") {
                NSApp.activate(ignoringOtherApps: true)
                openWindow(id: "main")
            }
            Button("Beenden") { NSApp.terminate(nil) }
        }
        .padding(12)
        .frame(width: 260)
    }

    func statusText(_ r: Rule, _ s: PublicState) -> String {
        if !r.enabled { return "aus" }
        if let b = s.blocked[r.id] {
            switch b.reason { case .schedule: return "Zeitsperre"; case .time: return "Limit erreicht"; case .opens: return "Öffnungen aufgebraucht"; case .appOffline: return "App aus"; case .gate: return "gesperrt (OK nötig)" }
        }
        let u = s.usage.rules[r.id]
        if let dm = r.dailyMinutes { return "\(Int((u?.seconds ?? 0) / 60)) / \(Int(dm)) min" }
        if let mo = r.maxOpens { return "\(u?.opens ?? 0) / \(mo)×" }
        return "frei"
    }
}

// MARK: Hauptfenster
struct MainView: View {
    @EnvironmentObject var store: Store
    var body: some View {
        VStack(spacing: 0) {
            if let b = store.banner {
                HStack {
                    Text(b).foregroundColor(store.bannerIsError ? .red : .green)
                    Spacer()
                    Button("OK") { store.banner = nil }.buttonStyle(.link)
                }
                .padding(10).background(Color.secondary.opacity(0.12))
            }
            if let issue = store.automationIssue {
                HStack {
                    Text(issue).foregroundColor(.orange).font(.callout)
                    Spacer()
                    Button("Einstellungen öffnen") {
                        if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation") { NSWorkspace.shared.open(u) }
                    }
                }
                .padding(10).background(Color.orange.opacity(0.12))
            }
            if !store.reachable {
                InstallView()
            } else {
                TabView {
                    RulesView().tabItem { Label("Regeln", systemImage: "list.bullet") }
                    ProtectionView().tabItem { Label("Schutz", systemImage: "lock.shield") }
                    AboutView().tabItem { Label("Info", systemImage: "info.circle") }
                }
                .padding(.top, 6)
            }
        }
    }
}

struct InstallView: View {
    @EnvironmentObject var store: Store
    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "lock.shield").font(.system(size: 56)).foregroundColor(.accentColor)
            Text("FocusLock einrichten").font(.title)
            Text("Damit Sperren in allen Browsern gelten und nicht einfach beendet werden können, läuft ein kleiner Hintergrunddienst mit Administrator-Rechten. Die Installation fragt einmalig nach deinem Mac-Passwort.")
                .multilineTextAlignment(.center).frame(maxWidth: 480).foregroundColor(.secondary)
            Button("Schutz installieren") { store.install() }.buttonStyle(.borderedProminent).controlSize(.large)
            Text("Wenn du schon installiert hast und das hier siehst, läuft der Dienst gerade nicht.").font(.caption).foregroundColor(.secondary)
        }
        .padding(40).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: Entsperren
struct UnlockBar: View {
    @EnvironmentObject var store: Store
    @State private var pw = ""
    var body: some View {
        if let s = store.state {
            if s.configured && !s.unlocked {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Label("Gesperrt – Lockern und Löschen brauchen Entsperren. Verschärfen geht immer.", systemImage: "lock.fill").foregroundColor(.red)
                        Spacer()
                    }
                    HStack {
                        if s.hasPassword { SecureField("Passwort", text: $pw).frame(width: 200).onSubmit { go() } }
                        Button(buttonTitle(s)) { go() }.buttonStyle(.borderedProminent)
                        if s.pendingReadyAt != nil { Button("Wartezeit abbrechen") { Task { await store.simple("cancelPending") } } }
                    }
                    if s.lockoutUntil > 0 { Text("Zu viele Fehlversuche – bis \(Fmt.time(s.lockoutUntil)) gesperrt.").font(.caption).foregroundColor(.red) }
                    else if let p = s.pendingReadyAt {
                        Text(s.now < p ? "Wartezeit läuft – entsperren möglich ab \(Fmt.time(p)) Uhr. Danach 10 Minuten Zeit zum Bestätigen."
                                       : "Wartezeit vorbei – jetzt bestätigen.").font(.caption).foregroundColor(.secondary)
                    } else if s.delayMin > 0 { Text("Entsperren dauert \(s.delayMin) Minuten Wartezeit.").font(.caption).foregroundColor(.secondary) }
                }
                .padding(10).background(Color.red.opacity(0.08)).cornerRadius(10)
            } else if s.configured {
                HStack {
                    Label("Entsperrt bis \(Fmt.time(s.unlockedUntil))", systemImage: "lock.open.fill").foregroundColor(.green)
                    Spacer()
                    Button("Jetzt sperren") { Task { await store.simple("relock") } }
                }
                .padding(10).background(Color.green.opacity(0.08)).cornerRadius(10)
            }
        }
    }
    func buttonTitle(_ s: PublicState) -> String {
        if s.delayMin > 0 { return (s.pendingReadyAt.map { s.now >= $0 } ?? false) ? "Jetzt entsperren" : "Wartezeit starten" }
        return "Entsperren"
    }
    func go() { let p = pw; pw = ""; Task { await store.unlock(p) } }
}

// MARK: Regeln
struct RulesView: View {
    @EnvironmentObject var store: Store
    @State private var rules: [Rule] = []
    @State private var loaded = false
    @State private var dirty = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            UnlockBar()
            if let s = store.state, s.commitUntil > s.now {
                Label("Verpflichtung aktiv bis \(Fmt.dateTime(s.commitUntil)) – Regeln nur verschärfbar.", systemImage: "hand.raised.fill").foregroundColor(.orange)
            }
            ScrollView {
                VStack(spacing: 12) {
                    if rules.isEmpty { Text("Noch keine Regeln. Lege eine an – z. B. für youtube.com, reddit.com oder x.com.").foregroundColor(.secondary).padding() }
                    ForEach($rules) { $r in
                        RuleCard(rule: $r, state: store.state, onDelete: { rules.removeAll { $0.id == r.id }; dirty = true }, onChange: { dirty = true })
                    }
                }
            }
            HStack {
                Button("+ Neue Regel") { rules.append(Rule(name: "Neue Regel", domains: [])); dirty = true }
                Button("+ Nachtsperre 22–07") {
                    rules.append(Rule(name: "Nachtsperre", domains: [], schedules: [Schedule(days: [0, 1, 2, 3, 4, 5, 6], start: "22:00", end: "07:00")])); dirty = true
                }
                Spacer()
                if dirty { Text("Ungespeichert").font(.caption).foregroundColor(.secondary) }
                Button("Speichern") {
                    Task { if await store.saveRules(rules) { dirty = false; sync(force: true) } }
                }.buttonStyle(.borderedProminent)
            }
        }
        .padding(16)
        .onAppear { sync(force: false) }
        .onChange(of: store.state?.rules) { _ in sync(force: false) }
    }

    func sync(force: Bool) {
        guard let s = store.state else { return }
        if !loaded || force || !dirty { rules = s.rules; loaded = true }
    }
}

struct RuleCard: View {
    @Binding var rule: Rule
    let state: PublicState?
    let onDelete: () -> Void
    let onChange: () -> Void
    @State private var domainText = ""
    @State private var textLoaded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                TextField("Name", text: $rule.name).textFieldStyle(.roundedBorder)
                Toggle("aktiv", isOn: $rule.enabled)
                Button("Löschen", role: .destructive, action: onDelete)
            }
            Text("Webseiten (eine pro Zeile; Subdomains werden mitgesperrt)").font(.caption).foregroundColor(.secondary)
            TextEditor(text: $domainText).font(.body.monospaced()).frame(height: 54)
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.3)))
                .onChange(of: domainText) { t in
                    rule.domains = t.split(whereSeparator: { "\n,; ".contains($0) }).map(String.init); onChange()
                }
            Text("Zeitfenster, in denen gesperrt ist").font(.caption).foregroundColor(.secondary)
            ForEach(rule.schedules.indices, id: \.self) { i in
                ScheduleRow(schedule: $rule.schedules[i], onDelete: { rule.schedules.remove(at: i); onChange() }, onChange: onChange)
            }
            Button("+ Zeitfenster") {
                rule.schedules.append(Schedule(days: [1, 2, 3, 4, 5, 6, 0], start: "22:00", end: "07:00")); onChange()
            }
            HStack(spacing: 18) {
                Toggle("Tageslimit", isOn: Binding(get: { rule.dailyMinutes != nil }, set: { rule.dailyMinutes = $0 ? 10 : nil; onChange() }))
                if rule.dailyMinutes != nil {
                    TextField("", value: Binding(get: { rule.dailyMinutes ?? 10 }, set: { rule.dailyMinutes = max(0, $0); onChange() }), format: .number).frame(width: 60)
                    Text("Minuten")
                }
                Toggle("Max. Öffnungen/Tag", isOn: Binding(get: { rule.maxOpens != nil }, set: { rule.maxOpens = $0 ? 5 : nil; onChange() }))
                if rule.maxOpens != nil {
                    TextField("", value: Binding(get: { rule.maxOpens ?? 5 }, set: { rule.maxOpens = max(0, $0); onChange() }), format: .number).frame(width: 60)
                }
            }
            HStack(spacing: 10) {
                Toggle("Wartezeit auf Bestätigung", isOn: Binding(get: { (rule.delaySeconds ?? 0) > 0 }, set: { rule.delaySeconds = $0 ? 10 : nil; onChange() }))
                if (rule.delaySeconds ?? 0) > 0 {
                    TextField("", value: Binding(get: { rule.delaySeconds ?? 10 }, set: { rule.delaySeconds = min(300, max(1, $0)); onChange() }), format: .number).frame(width: 60)
                    Text("Sekunden")
                }
            }
            if rule.dailyMinutes != nil || rule.maxOpens != nil || (rule.delaySeconds ?? 0) > 0 {
                Text("Bei Limits erscheint vor jeder Öffnung ein Fenster mit „OK, entsperren“. Erst dann zählt die Öffnung und die Zeit.").font(.caption).foregroundColor(.secondary)
            }
            if let s = state, let u = s.usage.rules[rule.id] {
                Text("Heute: \(Int(u.seconds / 60)) min genutzt · \(u.opens)× geöffnet").font(.caption).foregroundColor(.secondary)
            }
            if let b = state?.blocked[rule.id] {
                Text("Gerade gesperrt" + (b.until.map { " bis \(Fmt.dateTime($0))" } ?? "")).font(.caption).foregroundColor(.red)
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.secondary.opacity(0.08)))
        .onAppear { if !textLoaded { domainText = rule.domains.joined(separator: "\n"); textLoaded = true } }
    }
}

struct ScheduleRow: View {
    @Binding var schedule: Schedule
    let onDelete: () -> Void
    let onChange: () -> Void

    var body: some View {
        HStack {
            ForEach(dayNames, id: \.1) { name, d in
                Toggle(name, isOn: Binding(get: { schedule.days.contains(d) }, set: { on in
                    if on { if !schedule.days.contains(d) { schedule.days.append(d) } } else { schedule.days.removeAll { $0 == d } }
                    onChange()
                })).toggleStyle(.button)
            }
            DatePicker("", selection: timeBinding(\.start), displayedComponents: .hourAndMinute).labelsHidden()
            Text("bis")
            DatePicker("", selection: timeBinding(\.end), displayedComponents: .hourAndMinute).labelsHidden()
            Button { onDelete() } label: { Image(systemName: "xmark") }.buttonStyle(.borderless)
        }
    }

    func timeBinding(_ kp: WritableKeyPath<Schedule, String>) -> Binding<Date> {
        Binding(get: {
            let m = Sched.parseHM(schedule[keyPath: kp]) ?? 0
            return Calendar.current.date(bySettingHour: m / 60, minute: m % 60, second: 0, of: Date()) ?? Date()
        }, set: { d in
            let c = Calendar.current.dateComponents([.hour, .minute], from: d)
            schedule[keyPath: kp] = String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0); onChange()
        })
    }
}

// MARK: Schutz
struct ProtectionView: View {
    @EnvironmentObject var store: Store
    @State private var np = ""
    @State private var np2 = ""
    @State private var delay = 0
    @State private var window = 5
    @State private var commit = 0
    @State private var loaded = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                UnlockBar()
                GroupBox("Passwort") {
                    VStack(alignment: .leading, spacing: 8) {
                        SecureField("Neues Passwort", text: $np)
                        SecureField("Wiederholen", text: $np2)
                        Text((store.state?.hasPassword ?? false) ? "Ein Passwort ist gesetzt. Leer lassen, um es zu behalten." : "Noch kein Passwort gesetzt.").font(.caption).foregroundColor(.secondary)
                        if store.state?.hasPassword ?? false {
                            Button("Passwort entfernen", role: .destructive) { Task { await store.saveLock(newPassword: "", remove: true, delay: delay, window: window, commitDays: 0) } }
                        }
                    }.padding(6)
                }
                GroupBox("Wartezeit vor dem Entsperren") {
                    VStack(alignment: .leading, spacing: 6) {
                        Stepper("\(delay) Minuten (0 = sofort)", value: $delay, in: 0...1440, step: 5)
                        Text("Mit z. B. 30 Minuten wartest du erst eine halbe Stunde – meist ist der Impuls dann vorbei.").font(.caption).foregroundColor(.secondary)
                        Stepper("Entsperrt bleibt für \(window) Minuten", value: $window, in: 1...60)
                    }.padding(6)
                }
                GroupBox("Verpflichtung (stärkster Schutz)") {
                    VStack(alignment: .leading, spacing: 6) {
                        Picker("Dauer", selection: $commit) {
                            Text("Keine").tag(0); Text("1 Tag").tag(1); Text("3 Tage").tag(3); Text("7 Tage").tag(7); Text("14 Tage").tag(14); Text("30 Tage").tag(30)
                        }.frame(width: 220)
                        if let s = store.state, s.commitUntil > s.now { Text("Läuft bis \(Fmt.dateTime(s.commitUntil))").foregroundColor(.orange) }
                        Text("Solange die Verpflichtung läuft, sind Regeln nur verschärfbar – auch mit Passwort. Sie kann nicht verkürzt werden und verhindert auch das Entfernen des Schutzes.").font(.caption).foregroundColor(.secondary)
                    }.padding(6)
                }
                Button("Schutz speichern") {
                    if !np.isEmpty && np != np2 { store.show("Die Passwörter stimmen nicht überein.", error: true); return }
                    Task {
                        await store.saveLock(newPassword: np, remove: false, delay: delay, window: window, commitDays: commit)
                        np = ""; np2 = ""; commit = 0
                    }
                }.buttonStyle(.borderedProminent)
                Divider()
                Button("Schutz-Dienst deinstallieren…", role: .destructive) { Task { await store.uninstall() } }
                Text("Geht nur entsperrt und ohne laufende Verpflichtung.").font(.caption).foregroundColor(.secondary)
            }.padding(16)
        }
        .onAppear {
            if !loaded, let s = store.state { delay = s.delayMin; window = s.windowMin; loaded = true }
        }
    }
}

struct AboutView: View {
    @EnvironmentObject var store: Store
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("So funktioniert FocusLock").font(.headline)
            Text("• Sperren gelten systemweit für alle Browser (über die Hosts-Datei; ein Hintergrunddienst stellt sie alle 5 Sekunden wieder her).")
            Text("• Zeit-Limits und Öffnungen misst diese App über den vordersten Tab von Safari, Chrome, Brave, Edge, Arc, Vivaldi, Opera und Search. Beim ersten Mal fragt macOS nach der Automations-Erlaubnis.")
            Text("• Seiten mit Limit sind im Netzwerk gesperrt – die echte Seite lädt gar nicht. Du landest auf einer Entsperr-Seite (http://127.0.0.1:47373) mit „OK, entsperren“; erst dann zählen Öffnung und Zeit. Wer länger als 60 Sekunden weg war, bestätigt erneut. Die Entsperr-Seite funktioniert in jedem Browser, auch Firefox.")
            Text("• Läuft die App nicht, sind Regeln mit Limits nach ca. 90 Sekunden gesperrt.")
            Text("• Firefox & Co. haben keinen Tab-Zugriff: dort wirken Zeitpläne, aber keine Limits.")
            Text("• DNS-über-HTTPS im Browser („Sicheres DNS”) umgeht die Hosts-Datei – bitte ausschalten.")
            if let f = store.unmeasurableFront { Text("Vorne: \(f) – Nutzung kann nicht gemessen werden.").foregroundColor(.orange) }
            if let h = store.frontHost { Text("Aktueller Tab: \(h)").foregroundColor(.secondary) }
            Spacer()
        }.padding(20).frame(maxWidth: .infinity, alignment: .leading)
    }
}
