#!/bin/bash
# install-agent.sh — Install and start/reload the OfficeProxyBar LaunchAgent.
#
# Usage:
#   ./menubar/install-agent.sh             # install LaunchAgent and launch app
#   ./menubar/install-agent.sh uninstall   # stop app and remove LaunchAgent

set -euo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SELF_DIR/.." && pwd)"
APP_NAME="OfficeProxyBar"
BIN_PATH="$ROOT_DIR/$APP_NAME.app/Contents/MacOS/$APP_NAME"
LABEL="com.example.office-proxy-bar"
AGENT_PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
LOG_PATH="$HOME/Library/Logs/office-proxy-bar.log"
UID_NUM="$(id -u)"

if [ "${1:-install}" = "uninstall" ]; then
  launchctl bootout "gui/$UID_NUM/$LABEL" 2>/dev/null || true
  pkill -x "$APP_NAME" 2>/dev/null || true
  rm -f "$AGENT_PLIST"
  echo "Uninstalled LaunchAgent $LABEL"
  exit 0
fi

[ -x "$BIN_PATH" ] || {
  echo "error: binary not found at $BIN_PATH (run ./menubar/build.sh first)" >&2
  exit 1
}

mkdir -p "$HOME/Library/LaunchAgents" "$HOME/Library/Logs"
cat > "$AGENT_PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>$LABEL</string>
  <key>ProgramArguments</key>
  <array>
    <string>$BIN_PATH</string>
  </array>
  <key>RunAtLoad</key>
  <true/>
  <key>KeepAlive</key>
  <dict>
    <key>SuccessfulExit</key>
    <false/>
  </dict>
  <key>ProcessType</key>
  <string>Interactive</string>
  <key>StandardErrorPath</key>
  <string>$LOG_PATH</string>
</dict>
</plist>
EOF

launchctl bootout "gui/$UID_NUM/$LABEL" 2>/dev/null || true
pkill -x "$APP_NAME" 2>/dev/null || true
launchctl enable "gui/$UID_NUM/$LABEL" 2>/dev/null || true
launchctl bootstrap "gui/$UID_NUM" "$AGENT_PLIST"

echo "LaunchAgent installed and started: $AGENT_PLIST"
