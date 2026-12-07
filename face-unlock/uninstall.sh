#!/bin/bash
# Stops the agent, removes the app and the saved password. Keeps your enrolled face
# unless you pass --all.
set -uo pipefail
LABEL="local.faceunlock.agent"
APP="$HOME/Applications/FaceUnlock.app"

launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null
rm -f "$HOME/Library/LaunchAgents/$LABEL.plist"
[ -x "$APP/Contents/MacOS/faceunlock" ] && "$APP/Contents/MacOS/faceunlock" forget-password
rm -rf "$APP"
if [ "${1:-}" = "--all" ]; then
  rm -rf "$HOME/Library/Application Support/FaceUnlock"
  echo "Removed enrolled face."
fi
echo "Uninstalled FaceUnlock. Also remove it from System Settings > Privacy & Security > Accessibility and Camera."
