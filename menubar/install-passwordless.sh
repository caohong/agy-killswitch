#!/bin/bash
# install-passwordless.sh — Install or remove a hardened, scoped sudoers rule
# enabling one-click passwordless toggle for office-proxy.sh.
#
# Security model:
#   - Copies office-proxy.sh (0755), office-proxy.conf (0644), and
#     office-proxy-bypass.txt (0644) to /usr/local/libexec/ owned by root:wheel
#     so unprivileged processes cannot modify anything executed as root.
#   - Allows NOPASSWD strictly for exact subcommands: on, off, auto, ping.
#   - Validates the sudoers drop-in with `visudo -cf` before installing it.
#
# Usage:
#   sudo ./menubar/install-passwordless.sh install [username] [source_script]
#   sudo ./menubar/install-passwordless.sh uninstall

set -euo pipefail

export PATH="/usr/sbin:/sbin:/usr/bin:/bin"

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DEFAULT_SRC="$(cd "$SELF_DIR/.." && pwd)/office-proxy.sh"
DST_DIR="/usr/local/libexec"
DST_SCRIPT="$DST_DIR/office-proxy.sh"
DST_CONFIG="$DST_DIR/office-proxy.conf"
DST_BYPASS="$DST_DIR/office-proxy-bypass.txt"
SUDOERS_FILE="/etc/sudoers.d/office-proxy"

die() {
  echo "error: $*" >&2
  exit 1
}

require_root() {
  [ "$(id -u)" -eq 0 ] || die "must be run as root (use sudo)"
}

cmd_install() {
  require_root
  local target_user="${1:-${SUDO_USER:-}}"
  local src_script="${2:-$DEFAULT_SRC}"
  local src_dir="$(dirname "$src_script")"
  local src_config="$src_dir/office-proxy.conf"
  local src_bypass="$src_dir/office-proxy-bypass.txt"

  [ -n "$target_user" ] || die "target username required (pass username or run via sudo)"
  [[ "$target_user" =~ ^[a-zA-Z0-9._-]+$ ]] || die "invalid username: $target_user"
  id "$target_user" >/dev/null 2>&1 || die "unknown user: $target_user"
  [ -f "$src_script" ] || die "source script not found: $src_script"
  [ -f "$src_config" ] || die "source config not found: $src_config"
  [ -f "$src_bypass" ] || die "source bypass file not found: $src_bypass"

  # Ensure /usr/local/libexec exists and is owned by root:wheel, mode 0755
  install -d -o root -g wheel -m 0755 "$DST_DIR"
  install -o root -g wheel -m 0755 "$src_script" "$DST_SCRIPT"
  install -o root -g wheel -m 0644 "$src_config" "$DST_CONFIG"
  install -o root -g wheel -m 0644 "$src_bypass" "$DST_BYPASS"

  local tmp_sudoers
  tmp_sudoers="$(mktemp /tmp/office-proxy-sudoers.XXXXXX)"
  trap 'rm -f "${tmp_sudoers:-}"' EXIT

  cat > "$tmp_sudoers" <<EOF
# Managed by agy-killswitch/menubar/install-passwordless.sh
# Allows $target_user to toggle macOS office proxy without a password prompt.
$target_user ALL=(root) NOPASSWD: $DST_SCRIPT on, $DST_SCRIPT off, $DST_SCRIPT auto, $DST_SCRIPT ping
EOF

  chmod 0440 "$tmp_sudoers"
  chown root:wheel "$tmp_sudoers"

  visudo -cf "$tmp_sudoers" >/dev/null || die "visudo validation failed"

  install -d -o root -g wheel -m 0750 /etc/sudoers.d
  mv -f "$tmp_sudoers" "$SUDOERS_FILE"
  chmod 0440 "$SUDOERS_FILE"
  chown root:wheel "$SUDOERS_FILE"
  trap - EXIT

  echo "Installed passwordless helper:"
  echo "  script:  $DST_SCRIPT (root:wheel 0755)"
  echo "  config:  $DST_CONFIG (root:wheel 0644)"
  echo "  bypass:  $DST_BYPASS (root:wheel 0644)"
  echo "  sudoers: $SUDOERS_FILE (root:wheel 0440, user=$target_user)"
}

cmd_uninstall() {
  require_root
  rm -f "$SUDOERS_FILE" "$DST_SCRIPT" "$DST_CONFIG" "$DST_BYPASS"
  echo "Removed $SUDOERS_FILE, $DST_SCRIPT, $DST_CONFIG, and $DST_BYPASS"
}

case "${1:-install}" in
  install)
    shift || true
    cmd_install "${1:-}" "${2:-}"
    ;;
  uninstall|remove)
    cmd_uninstall
    ;;
  *)
    echo "usage: sudo $0 {install [username] [source_script] | uninstall}" >&2
    exit 64
    ;;
esac
