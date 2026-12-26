#!/bin/bash
# build.sh — Compile OfficeProxyBar.app (native Swift macOS menu bar app).
#
# Usage:
#   ./menubar/build.sh              # compile & sign OfficeProxyBar.app
#   ./menubar/build.sh --install    # also install LaunchAgent & launch/reload app

set -euo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SELF_DIR/.." && pwd)"
APP_NAME="OfficeProxyBar"
APP_BUNDLE="$ROOT_DIR/$APP_NAME.app"
BIN_PATH="$APP_BUNDLE/Contents/MacOS/$APP_NAME"
PLIST_SRC="$SELF_DIR/Info.plist"
SWIFT_SRC="$SELF_DIR/OfficeProxyBar.swift"

LABEL="com.example.office-proxy-bar"
AGENT_PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
LOG_PATH="$HOME/Library/Logs/office-proxy-bar.log"

echo "==> Building $APP_NAME.app ..."
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"
cp "$PLIST_SRC" "$APP_BUNDLE/Contents/Info.plist"

TMPDIR=/tmp swiftc \
  -O \
  -parse-as-library \
  -module-cache-path /tmp/office-proxy-bar-modcache \
  -framework AppKit \
  -framework SystemConfiguration \
  -o "$BIN_PATH" \
  "$SWIFT_SRC"

chmod +x "$BIN_PATH"
chmod +x "$SELF_DIR/install-passwordless.sh" "$SELF_DIR/install-agent.sh" "$ROOT_DIR/office-proxy.sh"

# Ad-hoc sign so macOS treats the bundle cleanly
codesign --force --deep --sign - "$APP_BUNDLE" >/dev/null 2>&1 || true

echo "==> Built: $APP_BUNDLE"

if [ "${1:-}" = "--install" ]; then
  exec "$SELF_DIR/install-agent.sh"
fi
