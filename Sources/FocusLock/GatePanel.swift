import AppKit
import SwiftUI

final class OverlayPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

/// Deckt das Browserfenster komplett ab (auch über Vollbild), ohne den Browser in den Hintergrund zu holen.
@MainActor
final class PanelController {
    static let shared = PanelController()
    private var panel: NSPanel?

    /// Fenster des Browsers (oben links = Ursprung bei CG, unten links bei AppKit).
    private func browserFrame(bundleID: String) -> NSRect {
        let screen = NSScreen.main?.frame ?? NSRect(x: 0, y: 0, width: 1200, height: 800)
        guard let pid = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first?.processIdentifier,
              let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]],
              let primary = NSScreen.screens.first else { return screen }
        for w in list {
            guard (w[kCGWindowOwnerPID as String] as? Int32) == pid, (w[kCGWindowLayer as String] as? Int) == 0,
                  let dict = w[kCGWindowBounds as String] as? NSDictionary,
                  let r = CGRect(dictionaryRepresentation: dict as CFDictionary),
                  r.width > 300, r.height > 200 else { continue }
            return NSRect(x: r.origin.x, y: primary.frame.height - r.origin.y - r.height, width: r.width, height: r.height)
        }
        return screen
    }

    func present(_ p: Prompt?, store: Store) {
        panel?.orderOut(nil)
        panel = nil
        guard let p = p else { return }
        let panel = OverlayPanel(contentRect: browserFrame(bundleID: p.bundleID),
                                 styleMask: [.borderless, .nonactivatingPanel],
                                 backing: .buffered, defer: false)
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.hidesOnDeactivate = false
        panel.isOpaque = true
        panel.backgroundColor = .windowBackgroundColor
        panel.hasShadow = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.contentView = NSHostingView(rootView: GateView(prompt: p, store: store))
        panel.orderFrontRegardless()
        panel.makeKey()
        self.panel = panel
    }

    func reposition(bundleID: String) {
        guard let panel = panel else { return }
        let f = browserFrame(bundleID: bundleID)
        if panel.frame != f { panel.setFrame(f, display: true) }
    }

    func setHidden(_ hidden: Bool) {
        guard let panel = panel else { return }
        if hidden { panel.orderOut(nil) } else { panel.orderFrontRegardless() }
    }
}

struct GateView: View {
    let prompt: Prompt
    @ObservedObject var store: Store
    @State private var remaining: Int
    private let tick = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    init(prompt: Prompt, store: Store) {
        self.prompt = prompt
        self.store = store
        _remaining = State(initialValue: prompt.delay)
    }

    var body: some View {
        VStack(spacing: 14) {
            Text(prompt.kind == .gate ? "🌿" : "🔒").font(.system(size: 44))
            Text(prompt.kind == .gate ? "Kurz durchatmen" : "Gesperrt").font(.title2).bold()
            if prompt.kind == .gate {
                Text("Du möchtest \(prompt.ruleName) öffnen.")
            } else {
                Text("\(prompt.ruleName) ist gerade gesperrt.")
            }
            ForEach(prompt.lines, id: \.self) { Text($0).foregroundColor(.secondary) }
            if prompt.kind == .gate { Text("Nach „OK, entsperren“ die Seite neu laden (⌘R).").font(.caption).foregroundColor(.secondary) }
            if prompt.kind == .gate && remaining > 0 {
                Text("\(remaining)").font(.system(size: 34, weight: .bold, design: .rounded)).monospacedDigit().foregroundColor(.accentColor)
            }
            HStack(spacing: 12) {
                Button(prompt.kind == .gate ? "Zurück" : "OK") { store.dismissAndLeave() }
                    .keyboardShortcut(.defaultAction)
                if prompt.kind == .gate {
                    Button("OK, entsperren") { store.confirmGate() }.disabled(remaining > 0)
                }
            }
            .controlSize(.large)
        }
        .padding(28)
        .frame(maxWidth: 460)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
        .onReceive(tick) { _ in if remaining > 0 { remaining -= 1 } }
    }
}
