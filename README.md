# FocusLock für macOS

Eine ScreenZen-artige App für den Mac, die **in allen Browsern** Webseiten sperrt – nach Uhrzeit, Tageslimit und Anzahl der Öffnungen – und schwer zu umgehen ist.

## Download
Jeder Push auf `main` baut die App auf GitHub (macOS, universal: Apple Silicon + Intel) und veröffentlicht ein **neues Release** `v1.0.N`:
**[Neuestes Release](../../releases/latest)** → `FocusLock-macOS.zip` · [alle Versionen](../../releases)

1. ZIP entpacken, `FocusLock.app` nach *Programme* ziehen.
2. Erster Start: **Rechtsklick › Öffnen** (die App ist ad-hoc signiert, nicht notarisiert).
   Falls macOS sie trotzdem blockiert: `xattr -dr com.apple.quarantine /Applications/FocusLock.app`
3. „Schutz installieren" klicken (einmalig Mac-Passwort) – installiert den Hintergrunddienst.
4. Beim ersten Messen fragt macOS nach **Automation** (Browser steuern) – erlauben.

## Funktionen
- **Netzwerk-Sperre + Entsperr-Seite:** Seiten mit Limit sind per Hosts-Datei gesperrt – die echte Seite lädt nie. Safari/Chromium-Tabs werden automatisch auf `http://127.0.0.1:47373/?r=…` umgeleitet; dort gibt es „OK, entsperren“. In anderen Browsern (Search, Firefox …) öffnest du diese Adresse selbst oder nutzt das Fenster der App. Entsperren startet einen Besuch: die Hosts-Sperre fällt, und nach 60 s ohne Nutzung wird wieder gesperrt.
- **Bestätigungsfenster:** Bei Seiten mit Limit erscheint vor jeder Öffnung ein Fenster („Öffnung 2 von 5 · 3 von 5 Minuten übrig“) mit **OK, entsperren** (optional mit Wartezeit-Countdown). Erst dann zählen Öffnung und Nutzungszeit. Wer länger als 60 s weg war, bestätigt neu.
- **Zeitfenster** pro Wochentag (auch über Mitternacht), z. B. Mo–Fr 22–07 Uhr.
- **Tageslimit** (z. B. 10 min), danach bis Mitternacht gesperrt.
- **Max. Öffnungen/Tag**: die (n+1)-te Öffnung wird blockiert.
- Menüleisten-Anzeige mit Verbrauch; startet automatisch beim Anmelden.

## Problemlösung
- **Search/Browser wird nicht erkannt:** Systemeinstellungen › Datenschutz & Sicherheit › **Automation** › FocusLock › Browser einschalten. Nach einem App-Update kann macOS die Erlaubnis zurücksetzen: `tccutil reset AppleEvents de.focuslock.app`, App neu starten, erneut erlauben. Die App zeigt dazu einen orangen Hinweis.
- Private Fenster von Search sind für Skripte unsichtbar → dort wirkt nur die Hosts-Sperre.

## Chrome/Search-Erweiterung (optional, `extension/`)
Zusätzlich als Erweiterung nutzbar (gleiche Logik, Bestätigungsseite im Browser). In Search: Einstellungen › Erweiterungen › entpackte Erweiterung laden › Ordner `extension`.

## Schutz gegen Umgehen
| Mechanismus | Wirkung |
|---|---|
| Root-Daemon (LaunchDaemon, `KeepAlive`) | Läuft als root; Regeln & Passwort-Hash liegen in `/Library/Application Support/FocusLock` (nur root). Ein normaler Benutzer kann ihn nicht beenden. |
| Hosts-Sperre alle 5 s erzwungen | Manuelle Änderungen an `/etc/hosts` werden zurückgesetzt. Wirkt in jedem Browser. |
| **Verschärfen immer, Lockern nur nach Entsperren** | Neue Regeln/kleinere Limits sofort; Löschen, Deaktivieren, größere Limits, weniger Sperrzeit brauchen Entsperren. |
| Passwort (PBKDF2-SHA256) | 5 Fehlversuche → 15 min Sperre. |
| Wartezeit | z. B. 30 min zwischen „Entsperren" und tatsächlichem Zugriff. |
| Verpflichtung (1–30 Tage) | Regeln nur verschärfbar, auch mit Passwort; verhindert auch das Deinstallieren über die App. |
| Fail-closed | Regeln mit Limits sperren, wenn die App >90 s nichts meldet (App beenden hilft nicht). |
| Uhr läuft nie rückwärts | Zurückstellen der Systemzeit bringt nichts. |

## Grenzen (ehrlich)
- **Admin-Konto = Hintergrunddienst entfernbar** (`sudo`). Wirklich fest wird es mit einem Standard-Benutzerkonto, dessen Admin-Passwort jemand anderes kennt.
- Hosts-Dateien kennen **keine Wildcards**: Subdomains außer den üblichen (`www.`, `m.`, … plus eine kleine Liste für YouTube, X, Reddit, …) trägst du bei Bedarf als eigene Zeile ein (z. B. `old.reddit.com`).
- **DNS-über-HTTPS / iCloud Privat-Relay / VPN** im Browser umgehen die Hosts-Datei → ausschalten.
- **Zeit und Öffnungen** werden über den vordersten Tab gemessen (AppleScript): Safari, Chrome, Brave, Edge, Arc, Vivaldi, Opera, Chromium, [Search](https://github.com/driceroland/Search). **Firefox/Tor/Zen** haben keinen Tab-Zugriff → dort nur Zeitpläne. Private Fenster von Search sind für Skripte unsichtbar (die Hosts-Sperre greift trotzdem).
- Umleitung auf eine Hinweisseite geht in Safari/Chromium-Browsern; in Search und anderen gibt es nur Benachrichtigung + Hosts-Sperre (Seite lädt nicht neu).

## Entwickeln
```bash
swift test        # Kernlogik (läuft auch unter Linux)
./build.sh        # baut build/FocusLock.app + ZIP (macOS)
```
- `Sources/FocusCore` – Regeln, Zeitpläne, Limits, Passwort/Entsperren, Hosts, Socket-Protokoll
- `Sources/focuslockd` – Root-Daemon (Unix-Socket `/var/run/focuslock.sock`)
- `Sources/FocusLock` – SwiftUI-App (Menüleiste + Fenster), Tab-Messung, Installer
