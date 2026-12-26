#!/bin/bash
# office-proxy.sh — macOS SYSTEM proxy switch & shared bypass manager.
# Reads PROXY_HOST / PROXY_PORT from office-proxy.conf and direct-access rules
# from office-proxy-bypass.txt (both next to this script; never sourced).
#
# Usage:
#   sudo office-proxy.sh {on|off|auto}         # mutate macOS system proxy
#   office-proxy.sh {status|endpoint|ping}     # read-only queries
#   office-proxy.sh bypass {list|env|macos|add <item...>|remove <pattern>}
#
# Bypass translation:
#   - agy() (~/.zshrc) uses `bypass env`   -> Go/curl/Python NO_PROXY (.domain, CIDR)
#   - networksetup uses `bypass macos`     -> macOS wildcards (*.domain, 10.*)

export PATH="/usr/sbin:/sbin:/usr/bin:/bin:${PATH:-}"

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CONFIG_FILE="$SELF_DIR/office-proxy.conf"
BYPASS_FILE="$SELF_DIR/office-proxy-bypass.txt"
PROXY_HOST=""
PROXY_PORT=""

load_config() {
  local line key val
  [ -r "$CONFIG_FILE" ] || { echo "error: config file not found: $CONFIG_FILE" >&2; exit 1; }
  while IFS= read -r line || [ -n "$line" ]; do
    line="${line%%#*}"
    line="${line#"${line%%[![:space:]]*}"}"
    line="${line%"${line##*[![:space:]]}"}"
    [ -n "$line" ] || continue
    case "$line" in
      *=*)
        key="${line%%=*}"
        val="${line#*=}"
        key="${key%"${key##*[![:space:]]}"}"
        val="${val#"${val%%[![:space:]]*}"}"
        val="${val#\"}"; val="${val%\"}"
        val="${val#\'}"; val="${val%\'}"
        case "$key" in
          PROXY_HOST) PROXY_HOST="$val" ;;
          PROXY_PORT) PROXY_PORT="$val" ;;
        esac
        ;;
    esac
  done < "$CONFIG_FILE"

  [[ "$PROXY_HOST" =~ ^[A-Za-z0-9][A-Za-z0-9.-]*$ ]] || {
    echo "error: invalid PROXY_HOST in $CONFIG_FILE" >&2; exit 1
  }
  [[ "$PROXY_PORT" =~ ^[0-9]+$ ]] && [ "$PROXY_PORT" -ge 1 ] && [ "$PROXY_PORT" -le 65535 ] || {
    echo "error: invalid PROXY_PORT in $CONFIG_FILE" >&2; exit 1
  }
}

load_config

# Normalize a single bypass entry (URL, *.domain, .domain, host, IP, CIDR).
# Outputs normalized entry on stdout; exits non-zero on invalid syntax.
normalize_bypass_entry() {
  local raw="$1" s had_scheme=0
  # Trim whitespace
  s="${raw#"${raw%%[![:space:]]*}"}"
  s="${s%"${s##*[![:space:]]}"}"
  [ -n "$s" ] || return 1

  # Strip URL scheme if user pasted a full URL (e.g. https://jenkins.example.com/)
  case "$s" in
    *://*)
      had_scheme=1
      s="${s#*://}"
      ;;
  esac

  # Strip path/query/fragment unless this is a plain IPv4 CIDR (e.g. 10.0.0.0/8)
  if [ "$had_scheme" -eq 1 ] || [[ ! "$s" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+/[0-9]+$ ]]; then
    s="${s%%/*}"
    s="${s%%\?*}"
    s="${s%%#*}"
  fi

  # Strip userinfo@ if pasted from URL
  case "$s" in
    *@*) s="${s#*@}" ;;
  esac

  # Strip :port for URLs or host:port (preserve IPv6 literals like ::1)
  if [[ "$s" != *:*:* && "$s" =~ ^[^:]+:[0-9]+$ ]]; then
    s="${s%:*}"
  fi

  # Lowercase for consistent matching
  s="$(printf '%s' "$s" | tr '[:upper:]' '[:lower:]')"

  # Reject leading '-' (prevents CLI flag injection) and unsafe characters
  [[ "$s" != -* ]] || return 1
  [[ "$s" =~ ^[a-z0-9._*:/-]+$ ]] || return 1
  printf '%s\n' "$s"
}

read_raw_bypass_entries() {
  local line norm
  [ -r "$BYPASS_FILE" ] || { echo "error: bypass file not found: $BYPASS_FILE" >&2; return 1; }
  while IFS= read -r line || [ -n "$line" ]; do
    line="${line%%#*}"
    line="${line#"${line%%[![:space:]]*}"}"
    line="${line%"${line##*[![:space:]]}"}"
    [ -n "$line" ] || continue
    norm="$(normalize_bypass_entry "$line")" || {
      echo "error: invalid bypass entry '$line' in $BYPASS_FILE" >&2
      return 1
    }
    printf '%s\n' "$norm"
  done < "$BYPASS_FILE"
}

# Translate canonical entries -> Go/curl/Python NO_PROXY comma-separated string.
emit_bypass_env() {
  local entries
  entries="$(read_raw_bypass_entries)" || return 1
  printf '%s\n' "$entries" | awk '
    function emit(v) { if (v != "" && !seen[v]++) out = (out == "" ? v : out "," v) }
    {
      e = $0
      if (e ~ /^\*\./) {
        emit(substr(e, 2))
      } else if (e ~ /^[0-9]+\.\*$/) {
        sub(/\.\*$/, ".0.0.0/8", e); emit(e)
      } else if (e ~ /^[0-9]+\.[0-9]+\.\*$/) {
        sub(/\.\*$/, ".0.0/16", e); emit(e)
      } else if (e ~ /^[0-9]+\.[0-9]+\.[0-9]+\.\*$/) {
        sub(/\.\*$/, ".0/24", e); emit(e)
      } else {
        emit(e)
      }
    }
    END { print out }
  '
}

# Translate canonical entries -> macOS networksetup bypass list (one per line).
emit_bypass_macos() {
  local entries
  entries="$(read_raw_bypass_entries)" || return 1
  printf '%s\n' "$entries" | awk '
    function emit(v) { if (v != "" && !seen[v]++) print v }
    {
      e = $0
      if (e ~ /^\./) {
        emit("*" e)
      } else if (e ~ /^[0-9]+\.0\.0\.0\/8$/) {
        sub(/\.0\.0\.0\/8$/, ".*", e); emit(e)
      } else if (e ~ /^[0-9]+\.[0-9]+\.0\.0\/16$/) {
        sub(/\.0\.0\/16$/, ".*", e); emit(e)
      } else if (e ~ /^[0-9]+\.[0-9]+\.[0-9]+\.0\/24$/) {
        sub(/\.0\/24$/, ".*", e); emit(e)
      } else {
        emit(e)
      }
    }
  '
}

load_macos_bypass_array() {
  BYPASS=()
  local line
  while IFS= read -r line; do
    [ -n "$line" ] && BYPASS+=("$line")
  done < <(emit_bypass_macos)
  [ "${#BYPASS[@]}" -gt 0 ] || { echo "error: bypass list is empty: $BYPASS_FILE" >&2; return 1; }
}

cmd_bypass() {
  local sub="${1:-list}"
  shift || true
  case "$sub" in
    list)
      echo "file: $BYPASS_FILE"
      if [ -f "$BYPASS_FILE" ]; then
        echo "--- raw entries ---"
        read_raw_bypass_entries | nl -ba
        echo "--- NO_PROXY (agy / curl / git / Python) ---"
        emit_bypass_env
        echo "--- macOS system proxy bypass (networksetup) ---"
        emit_bypass_macos | paste -sd' ' -
      else
        echo "(not found)"
        return 1
      fi
      ;;
    env)
      emit_bypass_env
      ;;
    macos)
      emit_bypass_macos
      ;;
    add)
      [ $# -ge 1 ] || { echo "usage: $0 bypass add <host|domain|url|cidr> [...]" >&2; return 64; }
      [ -f "$BYPASS_FILE" ] || : > "$BYPASS_FILE"
      local item norm existing
      existing="$(read_raw_bypass_entries 2>/dev/null || true)"
      for item in "$@"; do
        norm="$(normalize_bypass_entry "$item")" || {
          echo "error: invalid bypass entry: $item" >&2
          return 1
        }
        # Canonicalize *.domain -> .domain when saving to the shared file
        case "$norm" in
          \*.*) norm="${norm#\*}" ;;
        esac
        if printf '%s\n' "$existing" | grep -qxF "$norm"; then
          echo "already listed: $norm"
        else
          printf '%s\n' "$norm" >> "$BYPASS_FILE"
          existing="${existing}"$'\n'"${norm}"
          echo "added: $norm"
        fi
      done
      echo "note: new agy sessions use the updated list automatically."
      echo "      for macOS system proxy (Gemini/browsers), re-run 'on' or toggle via OfficeProxyBar."
      ;;
    remove|rm)
      local pat="${1:-}"
      [ -n "$pat" ] || { echo "usage: $0 bypass remove <pattern>" >&2; return 64; }
      [ -f "$BYPASS_FILE" ] || { echo "error: bypass file not found: $BYPASS_FILE" >&2; return 1; }
      local tmp
      tmp="$(mktemp "$SELF_DIR/.bypass.tmp.XXXXXX")"
      # Keep comments/blank lines untouched; remove active lines whose normalized token matches
      local removed=0 line stripped norm
      while IFS= read -r line || [ -n "$line" ]; do
        stripped="${line%%#*}"
        stripped="${stripped#"${stripped%%[![:space:]]*}"}"
        stripped="${stripped%"${stripped##*[![:space:]]}"}"
        if [ -n "$stripped" ]; then
          norm="$(normalize_bypass_entry "$stripped" 2>/dev/null || printf '%s' "$stripped")"
          if [ "$norm" = "$pat" ] || [ "$stripped" = "$pat" ] || [[ "$norm" == *"$pat"* ]]; then
            echo "removed: $stripped"
            removed=$((removed + 1))
            continue
          fi
        fi
        printf '%s\n' "$line" >> "$tmp"
      done < "$BYPASS_FILE"
      mv "$tmp" "$BYPASS_FILE"
      if [ "$removed" -eq 0 ]; then
        echo "no entries matched: $pat"
        return 1
      fi
      ;;
    *)
      echo "usage: $0 bypass {list|env|macos|add <item...>|remove <pattern>}" >&2
      return 64
      ;;
  esac
}

default_interface() {
  route -n get default 2>/dev/null | awk '/interface:/{print $2; exit}'
}

service_for_device() {
  local dev="$1" svc
  # Prefer networkserviceorder (exact Service Name, skipping disabled (*) services)
  svc="$(networksetup -listnetworkserviceorder 2>/dev/null | awk -v d="$dev" '
    /^\([0-9]+\) / { sub(/^\([0-9]+\) /, ""); cur=$0; next }
    /^\(\*\) /     { cur=""; next }
    cur != "" && index($0, "Device: " d ")") > 0 { print cur; exit }
  ')"
  if [ -z "$svc" ]; then
    svc="$(networksetup -listallhardwareports 2>/dev/null | awk -v d="$dev" '
      /Hardware Port:/ { hp=$0; sub(/^Hardware Port: /, "", hp) }
      $1 == "Device:" && $2 == d { print hp; exit }
    ')"
  fi
  [ -n "$svc" ] || return 1
  printf '%s\n' "$svc"
}

active_service() {
  local dev
  dev="$(default_interface)"
  [ -n "$dev" ] || return 1
  service_for_device "$dev"
}

service_has_office_proxy() {
  local svc="$1"
  networksetup -getwebproxy "$svc" 2>/dev/null | awk -v h="$PROXY_HOST" '
    /^Enabled: Yes/ { en=1 }
    /^Server: /     { if ($2 == h) match_h=1 }
    END { exit !(en && match_h) }
  ' && return 0
  networksetup -getsecurewebproxy "$svc" 2>/dev/null | awk -v h="$PROXY_HOST" '
    /^Enabled: Yes/ { en=1 }
    /^Server: /     { if ($2 == h) match_h=1 }
    END { exit !(en && match_h) }
  '
}

proxy_reachable() { nc -z -G 2 "$PROXY_HOST" "$PROXY_PORT" 2>/dev/null; }

do_on() {
  local dev svc
  load_macos_bypass_array || return 1
  dev="$(default_interface)"
  [ -n "$dev" ] || { echo "no default route" >&2; return 1; }
  svc="$(service_for_device "$dev")" || {
    echo "no network service for default interface '$dev' (VPN active?)" >&2
    return 1
  }
  networksetup -setwebproxy "$svc" "$PROXY_HOST" "$PROXY_PORT"
  networksetup -setsecurewebproxy "$svc" "$PROXY_HOST" "$PROXY_PORT"
  networksetup -setproxybypassdomains "$svc" "${BYPASS[@]}"
  networksetup -setwebproxystate "$svc" on
  networksetup -setsecurewebproxystate "$svc" on
  echo "ON  service='$svc' via $PROXY_HOST:$PROXY_PORT (bypass: ${BYPASS[*]})"
}

do_off() {
  local active_svc="" disabled=() svc
  active_svc="$(active_service 2>/dev/null || true)"
  if [ -n "$active_svc" ]; then
    networksetup -setwebproxystate "$active_svc" off
    networksetup -setsecurewebproxystate "$active_svc" off
    disabled+=("$active_svc")
  fi
  # Also clear office proxy from any other enabled service (e.g. after switching Wi-Fi/LAN/VPN)
  while IFS= read -r svc; do
    [ -n "$svc" ] || continue
    [ "$svc" = "$active_svc" ] && continue
    if service_has_office_proxy "$svc"; then
      networksetup -setwebproxystate "$svc" off
      networksetup -setsecurewebproxystate "$svc" off
      disabled+=("$svc")
    fi
  done < <(networksetup -listallnetworkservices 2>/dev/null | tail -n +2 | grep -v '^\*')

  if [ "${#disabled[@]}" -eq 0 ]; then
    echo "OFF no active network service found (nothing to disable)"
    return 0
  fi
  echo "OFF service='${disabled[*]}' (direct)"
}

do_status() {
  local dev svc
  dev="$(default_interface)"
  [ -n "$dev" ] || { echo "no default route"; return 1; }
  svc="$(service_for_device "$dev")" || {
    echo "interface: $dev (no matching macOS network service, e.g. VPN tunnel)"
    return 1
  }
  echo "service: $svc ($dev)"
  networksetup -getwebproxy "$svc" | sed 's/^/  http: /'
  networksetup -getsecurewebproxy "$svc" | sed 's/^/  https: /'
  echo "  bypass: $(networksetup -getproxybypassdomains "$svc" | tr '\n' ' ')"
}

case "${1:-}" in
  on)       do_on ;;
  off)      do_off ;;
  auto)     if proxy_reachable; then do_on; else echo "proxy $PROXY_HOST:$PROXY_PORT unreachable -> forcing off"; do_off; fi ;;
  status)   do_status ;;
  endpoint) echo "$PROXY_HOST $PROXY_PORT" ;;
  bypass)   shift; cmd_bypass "$@" ;;
  ping)     load_macos_bypass_array >/dev/null && echo "ok" ;;
  *) echo "usage: $0 {on|off|auto|status|endpoint|bypass ...|ping}" >&2; exit 64 ;;
esac
