#!/bin/bash
# Wird von der App mit Administrator-Rechten ausgeführt: installiert/aktualisiert den Hintergrunddienst.
set -e
RES="$1"
LABEL="de.focuslock.daemon"
BIN="/Library/PrivilegedHelperTools/$LABEL"
PLIST="/Library/LaunchDaemons/$LABEL.plist"

mkdir -p /Library/PrivilegedHelperTools
/bin/launchctl bootout "system/$LABEL" 2>/dev/null || true
cp "$RES/focuslockd" "$BIN"
chown root:wheel "$BIN"; chmod 755 "$BIN"
cat > "$PLIST" <<PL
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>$LABEL</string>
  <key>ProgramArguments</key><array><string>$BIN</string></array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>ProcessType</key><string>Background</string>
</dict></plist>
PL
chown root:wheel "$PLIST"; chmod 644 "$PLIST"
/bin/launchctl bootstrap system "$PLIST"
/bin/launchctl kickstart -k "system/$LABEL"
