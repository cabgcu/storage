#!/bin/bash
# Builds faceunlock, installs it as ~/Applications/FaceUnlock.app and starts the
# background agent that unlocks your Mac when it recognizes your face.
set -euo pipefail
cd "$(dirname "$0")"

LABEL="local.faceunlock.agent"
APP="$HOME/Applications/FaceUnlock.app"
BIN="$APP/Contents/MacOS/faceunlock"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
LOG="$HOME/Library/Logs/faceunlock.log"
TEMPLATE="$HOME/Library/Application Support/FaceUnlock/template.json"

echo "==> Building"
swift build -c release

echo "==> Installing $APP"
stop_agent() {
  launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
  for _ in $(seq 1 20); do
    launchctl print "gui/$(id -u)/$LABEL" >/dev/null 2>&1 || return 0
    sleep 0.5
  done
}
stop_agent
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp .build/release/faceunlock "$BIN"
cp Support/App-Info.plist "$APP/Contents/Info.plist"
codesign --force --sign - "$APP"
# The new signature makes any old Accessibility grant stale; clear it so it can be re-granted.
tccutil reset Accessibility local.faceunlock >/dev/null 2>&1 || true
tccutil reset PostEvent local.faceunlock >/dev/null 2>&1 || true

if [ ! -f "$TEMPLATE" ]; then
  echo "==> No face enrolled yet"
  "$BIN" enroll
fi

echo "==> Saving your login password to the Keychain"
echo "    (needed again after every install, because the app's signature changes)"
"$BIN" set-password

echo "==> Starting the background agent"
mkdir -p "$HOME/Library/LaunchAgents" "$HOME/Library/Logs"
cat > "$PLIST" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key><string>$LABEL</string>
    <key>ProgramArguments</key>
    <array><string>$BIN</string><string>agent</string></array>
    <key>RunAtLoad</key><true/>
    <key>KeepAlive</key><true/>
    <key>ProcessType</key><string>Interactive</string>
    <key>StandardOutPath</key><string>$LOG</string>
    <key>StandardErrorPath</key><string>$LOG</string>
</dict>
</plist>
PLIST
stop_agent
for attempt in 1 2 3; do
  if launchctl bootstrap "gui/$(id -u)" "$PLIST" 2>/dev/null; then break; fi
  if [ "$attempt" = 3 ]; then
    echo "Could not start the agent. Try: launchctl bootstrap gui/$(id -u) \"$PLIST\"" >&2
    exit 1
  fi
  sleep 2
done

open "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
cat <<MSG

Installed. One more step (needed after every install):
  1. In the Accessibility settings that just opened, click +, press Command-Shift-G,
     enter ~/Applications/FaceUnlock.app, click Open, and make sure it's switched on.
  2. Restart the agent:
       launchctl kickstart -k gui/$(id -u)/$LABEL
  3. Check it says "accessibility yes":
       tail -5 "$LOG"
MSG
