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
launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp .build/release/faceunlock "$BIN"
cp Support/App-Info.plist "$APP/Contents/Info.plist"
codesign --force --sign - "$APP"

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
launchctl bootstrap "gui/$(id -u)" "$PLIST"

cat <<MSG

Installed. Now:
  1. Allow FaceUnlock when macOS asks for Camera and Accessibility access.
     (Or: System Settings > Privacy & Security > Accessibility > turn on FaceUnlock.)
  2. Restart the agent so it picks up the permissions:
       launchctl kickstart -k gui/$(id -u)/$LABEL
  3. Watch what it does:
       tail -f "$LOG"
  4. Lock the screen (Control-Command-Q), wait 15 seconds, let the display sleep
     or close and reopen the lid, then look at the camera and blink.
MSG
