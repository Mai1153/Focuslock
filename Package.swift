// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "FocusLock",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "FocusLock", targets: ["FocusLock"]),
        .executable(name: "focuslockd", targets: ["focuslockd"]),
    ],
    targets: [
        // Reine Logik (Regeln, Zeitpläne, Limits, Passwort, Entsperren, Protokoll). Läuft auch unter Linux (Tests).
        .target(name: "FocusCore"),
        // Root-Daemon: setzt Sperren durch (/etc/hosts), hält Passwort/Verpflichtung.
        .executableTarget(name: "focuslockd", dependencies: ["FocusCore"]),
        // Menüleisten-App + Fenster (SwiftUI)
        .executableTarget(name: "FocusLock", dependencies: ["FocusCore"]),
        .testTarget(name: "FocusCoreTests", dependencies: ["FocusCore"]),
    ]
)
