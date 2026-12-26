#!/bin/bash
# Antigravity kill-switch: SIGSTOP all Antigravity/CLI processes whenever the
# egress is NOT safe, so no connection can leak out via the home line.
# Safe = VPN tunnel (utun*) owns the default route, OR the current
# public egress IP matches the safe-networks whitelist (egress-check.sh).
# Auto-resumes (SIGCONT) + macOS notifications.
# Disable: launchctl bootout gui/$(id -u)/com.example.agy-killswitch
# Uninstall: bootout, then delete this dir, the plist, state files, logs.
# Test hooks (self-test mode): ACCTL_STATE_DIR / ACCTL_LOG / ACCTL_TUNNEL_CMD

DIR="${ACCTL_STATE_DIR:-$HOME/.agy-killswitch}"
LOG="${ACCTL_LOG:-$HOME/Library/Logs/agy-killswitch.log}"
SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
EGRESS_CHECK="$SELF_DIR/egress-check.sh"   # optional whitelist helper
STATE="$DIR/state"           # 0=live 1=frozen (survives watcher restart)
NPID="$DIR/notifier.pid"     # persistent-reminder child
mkdir -p "$DIR"

log() { echo "$(date '+%Y-%m-%d %H:%M:%S') $1" >> "$LOG"; }
notify() {
  if [ -n "$ACCTL_NOTIFY_CMD" ]; then eval "$ACCTL_NOTIFY_CMD" title="'$1'" body="'$2'"; else /usr/bin/osascript -e "display notification \"$2\" with title \"$1\" sound name \"$3\"" 2>/dev/null; fi
}

tunnel_up() {
  if [ -n "$ACCTL_TUNNEL_CMD" ]; then eval "$ACCTL_TUNNEL_CMD"; else route -n get default 2>/dev/null | grep -q 'interface: utun'; fi
}

# Safe to run = tunnel owns the default route, OR the public egress is on
# the safe-networks whitelist managed by egress-check.sh (cached, cheap).
safe_now() {
  tunnel_up && return 0
  [ -x "$EGRESS_CHECK" ] && "$EGRESS_CHECK" check --quiet >/dev/null 2>&1 && return 0
  return 1
}

agy_pids() {
  if [ -n "$ACCTL_PIDS_CMD" ]; then eval "$ACCTL_PIDS_CMD" 2>/dev/null; return; fi
  pgrep -f '/Applications/Antigravity.app/Contents' 2>/dev/null
  pgrep -x agy 2>/dev/null
}

# --- persistent reminder: re-notify every 10 min while the tunnel stays down,
# --- exits by itself the moment the tunnel is back
start_notifier() {
  EGC="$EGRESS_CHECK" bash -c '
    up=0
    while [ "$up" -eq 0 ]; do
      for i in $(seq 60); do
        sleep 10
        route -n get default 2>/dev/null | grep -q "interface: utun" && { up=1; break; }
        [ -n "$EGC" ] && [ -x "$EGC" ] && "$EGC" check --quiet >/dev/null 2>&1 && { up=1; break; }
      done
      [ "$up" -eq 0 ] && /usr/bin/osascript -e "display notification \"代理隧道仍未恢复（每10分钟提醒一次）。\" with title \"Antigravity 仍在冻结中\" sound name \"Basso\"" 2>/dev/null
    done
  ' &
  echo $! > "$NPID"
}

stop_notifier() {
  if [ -f "$NPID" ]; then
    kill "$(cat "$NPID")" 2>/dev/null
    rm -f "$NPID"
  fi
}

frozen_desc() {
  local p names
  for p in $(agy_pids); do
    names=$(ps -o comm= -p "$p" 2>/dev/null | sed 's|.*/||')
    [ -n "$names" ] && printf '%s(%s) ' "$p" "$names"
  done
}

pause_agy() {
  # Signal EVERY current pid on every tick, not only on the 0->1 transition:
  # a process that appeared (or slipped through) while we were already frozen
  # is caught by the next pass.
  for p in $(agy_pids); do kill -SIGSTOP "$p" 2>/dev/null; done
  if [ "$(cat "$STATE" 2>/dev/null || echo 0)" = "0" ]; then
    log "unsafe egress (tunnel down + not whitelisted) -> frozen: $(frozen_desc)"
    notify "Antigravity 已冻结（代理隧道断开）" \
           "隧道掉线，为避免 IP 泄漏，Antigravity/agy 已暂停。重连代理后自动恢复。" "Basso"
    start_notifier
    echo 1 > "$STATE"
  fi
}

resume_agy() {
  # SIGCONT every current pid unconditionally (idempotent for already-running
  # procs). This is what repairs stragglers stuck in T from an earlier freeze.
  for p in $(agy_pids); do kill -SIGCONT "$p" 2>/dev/null; done
  if [ "$(cat "$STATE" 2>/dev/null || echo 0)" = "1" ]; then
    stop_notifier
    log "safe egress -> resumed (pids: $(frozen_desc))"
    notify "代理已恢复，工具解冻" "Antigravity 等已恢复运行。" "Glass"
    echo 0 > "$STATE"
  fi
}

# kill notifier left by OUR previous instance (before we overwrite NPID below)
stop_notifier

log "watcher started (pid $$)"
while true; do
  if safe_now; then resume_agy; else pause_agy; fi
  sleep 2
done
