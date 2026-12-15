import AppKit
import SwiftUI

/// Schwebendes Fenster über dem Browser (auch über Vollbild), das den Browser nicht in den Hintergrund holt.
@MainActor
final class PanelController {
    static let shared = PanelController()
    private var panel: NSPanel?

    func present(_ p: Prompt?, store: Store) {
        panel?.orderOut(nil)
        panel = nil
        guard let p = p else { return }
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 460, height: 320),
                            styleMask: [.titled, .fullSizeContentView, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.standardWindowButton(.closeButton)?.isHidden = true
        panel.standardWindowButton(.miniaturizeButton)?.isHidden = true
        panel.standardWindowButton(.zoomButton)?.isHidden = true
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.contentView = NSHostingView(rootView: GateView(prompt: p, store: store))
        panel.center()
        panel.orderFrontRegardless()
        self.panel = panel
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
        .frame(width: 460, height: 320)
        .background(.regularMaterial)
        .onReceive(tick) { _ in if remaining > 0 { remaining -= 1 } }
    }
}
