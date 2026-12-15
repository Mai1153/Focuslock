import SwiftUI
import ServiceManagement
import FocusCore

@main
struct FocusLockApp: App {
    @StateObject private var store = Store()

    var body: some Scene {
        WindowGroup("FocusLock", id: "main") {
            MainView()
                .environmentObject(store)
                .frame(minWidth: 760, minHeight: 560)
                .onAppear { store.start(); registerLoginItem() }
        }
        MenuBarExtra("FocusLock", systemImage: "lock.shield") {
            MenuView().environmentObject(store)
        }
        .menuBarExtraStyle(.window)
    }

    /// Beim Anmelden automatisch starten (Messung der Nutzung braucht die App).
    private func registerLoginItem() {
        if SMAppService.mainApp.status != .enabled { try? SMAppService.mainApp.register() }
    }
}
