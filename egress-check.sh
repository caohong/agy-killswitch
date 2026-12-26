#!/bin/bash
# Egress checker + safe-network whitelist for the Antigravity kill-switch.
#
# Concept: the kill-switch freezes Antigravity when the proxy tunnel (utun)
# loses the default route, to avoid leaking the residential IP. But some
# networks are safe to use directly (e.g. the line always egresses via a
# datacenter NAT, never the real home IP). Those networks go on a
# whitelist; the watcher then keeps Antigravity running whenever the
# current public egress matches an entry, tunnel up or not.
#
# Usage:
#   egress-check.sh show               Print egress IP + metadata + verdict
#   egress-check.sh check [--quiet]    Exit 0 if egress is whitelisted
#   egress-check.sh add [--mode M]     Add current egress. M = ip (default),
#                                      cidr:<prefixlen>, asn
#   egress-check.sh remove <pattern>   Delete entries matching <pattern>
#   egress-check.sh list               Show whitelist entries
#
# Whitelist file: ${EGRESS_LIST:-$HOME/.agy-killswitch/safe-networks.txt}
# Entry formats (one per line, '#' comments allowed):
#   198.51.100.42      exact IPv4
#   198.51.100.0/24       IPv4 CIDR
#   as:AS16509          match by origin AS number (broad: all of that ASN)
#   proxy:192.0.2.10:1080  office proxy TCP-reachable -> safe (agy() in ~/.zshrc
#                       routes agy through this proxy whenever it answers, so
#                       the egress is the fixed office IP, not the local line)
#
# The egress lookup is cached for ${EGRESS_TTL:-60}s so the watcher can
# poll "check" every 2 seconds without hammering external services.
# Fail-closed: if the egress IP cannot be determined, "check" exits 1.

LIST="${EGRESS_LIST:-$HOME/.agy-killswitch/safe-networks.txt}"
CACHE_DIR="${EGRESS_CACHE_DIR:-$(dirname "$LIST")}"
CACHE="$CACHE_DIR/egress-cache"
TTL="${EGRESS_TTL:-60}"
PCACHE="$CACHE_DIR/proxy-cache"
PTTL="${PROXY_TTL:-15}"

# proxy_alive <host:port> -> 0 when a TCP connect succeeds.
# Result cached PROXY_TTL seconds per host:port so the 2s watcher loop
# does not hammer the probe; negative results cached the same way.
proxy_alive() {
  local hp="$1" now cached_host hit age
  now="$(date +%s)"
  if [ -f "$PCACHE" ]; then
    read -r cached_host hit age <<<"$(cat "$PCACHE" 2>/dev/null)"
    if [ "$cached_host" = "$hp" ] && [ $(( now - ${age:-0} )) -lt "$PTTL" ]; then
      [ "$hit" = "1" ] && return 0
      return 1
    fi
  fi
  local ph="${hp%%:*}" pp="${hp##*:}"
  if nc -z -G 2 "$ph" "$pp" 2>/dev/null; then
    echo "$hp 1 $now" > "$PCACHE"
    return 0
  fi
  echo "$hp 0 $now" > "$PCACHE"
  return 1
}

mkdir -p "$CACHE_DIR"
CURL=(curl -s --noproxy '*' --max-time 6 -4)

is_ipv4() {
  local ip="$1" o
  case "$ip" in *[!0-9.]*) return 1 ;; esac
  local IFS=.
  set -- $ip
  [ $# -eq 4 ] || return 1
  for o in "$@"; do [ "$o" -ge 0 ] 2>/dev/null && [ "$o" -le 255 ] || return 1; done
  return 0
}

ip2int() { local IFS=.; set -- $1; echo $(( ($1<<24)+($2<<16)+($3<<8)+$4 )); }
int2ip() { echo $(( ($1>>24)&255 )).$(( ($1>>16)&255 )).$(( ($1>>8)&255 )).$(( $1&255 )); }

in_cidr() {
  # in_cidr <ip> <cidr>
  local ip="$1" cidr="$2" net="${2%%/*}" len="${2##*/}" mask
  case "$len" in ''|*[!0-9]*) return 1 ;; esac
  [ "$len" -le 32 ] || return 1
  mask=$(( len == 0 ? 0 : (0xFFFFFFFF << (32 - len)) & 0xFFFFFFFF ))
  [ $(( $(ip2int "$ip") & mask )) -eq $(( $(ip2int "$net") & mask )) ]
}

# Public egress IP, never through a system proxy (--noproxy), no cache.
fetch_egress_ip() {
  local u ip
  for u in https://api.ipify.org https://ifconfig.me/ip https://icanhazip.com; do
    ip="$("${CURL[@]}" "$u" 2>/dev/null | tr -d '[:space:]')"
    is_ipv4 "$ip" && { echo "$ip"; return 0; }
  done
  return 1
}

# ASN for an IP, best effort (empty string on failure).
fetch_asn() {
  local js
  js="$("${CURL[@]}" "http://ip-api.com/json/$1?fields=status,as" 2>/dev/null)"
  echo "$js" | sed -n 's/.*"as" *: *"\(AS[0-9]*\).*/\1/p'
}

# Cache file format: "ip<TAB>asn<TAB>epoch", empty asn stored as "-".
# Plain `read` collapses consecutive tabs (IFS whitespace), so fields are
# extracted with awk to preserve empty values.
cache_field() { awk -F'\t' -v n="$1" 'NR==1{v=$n; if(v=="-")v=""; print v}' "$CACHE" 2>/dev/null; }

# Print "ip<TAB>asn-or-minus<TAB>epoch", refreshed only when older than TTL.
cached_egress() {
  local ip asn epoch now
  now="$(date +%s)"
  if [ -f "$CACHE" ]; then
    ip="$(cache_field 1)"; asn="$(cache_field 2)"; epoch="$(cache_field 3)"
    if is_ipv4 "$ip" && [ $(( now - ${epoch:-0} )) -lt "$TTL" ]; then
      printf '%s\t%s\t%s\n' "$ip" "${asn:--}" "$epoch"
      return 0
    fi
  fi
  ip="$(fetch_egress_ip)" || return 1
  # ASN is resolved lazily only by callers that need it (rate limits).
  printf '%s\t-\t%s\n' "$ip" "$now" > "$CACHE"
  printf '%s\t-\t%s\n' "$ip" "$now"
}

# Ensure the cached entry has an ASN (fetches ip-api once per TTL window).
cached_egress_asn() {
  local ip asn now
  now="$(date +%s)"
  ip="$(cache_field 1)"; asn="$(cache_field 2)"
  is_ipv4 "$ip" || return 1
  if [ -z "$asn" ]; then
    asn="$(fetch_asn "$ip")"
    printf '%s\t%s\t%s\n' "$ip" "${asn:--}" "$now" > "$CACHE"
  fi
  printf '%s\t%s\t%s\n' "$ip" "${asn:--}" "$now"
}

entry_matches() {
  # entry_matches <entry> <ip> <asn>
  local entry="$1" ip="$2" asn="$3"
  case "$entry" in
    as:*)   [ -n "$asn" ] && [ "$entry" = "as:$asn" ] ;;
    */*)    in_cidr "$ip" "$entry" ;;
    *)      [ "$entry" = "$ip" ] ;;
  esac
}

# Scan the whitelist against the (optionally ASN-enriched) cache.
match_whitelist() {
  local need_asn="$1" ip asn entry rc=1
  [ -f "$LIST" ] || return 1
  if [ "$need_asn" = "1" ]; then
    IFS="$(printf '\t')" read -r ip asn _ < <(cached_egress_asn) || return 1
    [ "$asn" = "-" ] && asn=""
  else
    IFS="$(printf '\t')" read -r ip _ _ < <(cached_egress) || return 1
  fi
  [ -n "$ip" ] || return 1
  while IFS= read -r entry; do
    entry="${entry%%#*}"
    entry="$(printf '%s' "$entry" | tr -d '[:space:]')"
    [ -z "$entry" ] && continue
    case "$entry" in as:*)
      if [ -z "$asn" ]; then
        IFS="$(printf '\t')" read -r ip asn _ < <(cached_egress_asn) || true
        [ "$asn" = "-" ] && asn=""
      fi ;;
    esac
    if entry_matches "$entry" "$ip" "$asn"; then
      echo "EGRESS $ip MATCH $entry"
      rc=0
    fi
  done < <(grep -vE '^[[:space:]]*(#|$)' "$LIST" 2>/dev/null)
  [ $rc -ne 0 ] && echo "EGRESS $ip NOT-WHITELISTED"
  return $rc
}

has_asn_entry() { [ -f "$LIST" ] && grep -q '^[[:space:]]*as:' "$LIST"; }

cmd_check() {
  local quiet="$1" out rc
  # proxy:<host:port> entries short-circuit: if the office proxy answers,
  # agy() is provably routing through it -> egress is the office IP -> safe.
  if [ -f "$LIST" ]; then
    while IFS= read -r entry; do
      entry="${entry%%#*}"
      entry="$(printf '%s' "$entry" | tr -d '[:space:]')"
      case "$entry" in
        proxy:*)
          if proxy_alive "${entry#proxy:}"; then
            [ -z "$quiet" ] && echo "PROXY ${entry#proxy:} REACHABLE"
            return 0
          fi ;;
      esac
    done < <(grep '^[[:space:]]*proxy:' "$LIST" 2>/dev/null)
  fi
  if has_asn_entry; then
    out="$(match_whitelist 1)"; rc=$?
  else
    out="$(match_whitelist 0)"; rc=$?
  fi
  [ -z "$quiet" ] && echo "$out"
  return $rc
}

cmd_show() {
  local ip asn epoch meta
  ip="$(fetch_egress_ip)" || { echo "ERROR: cannot reach any egress probe (network down?)" >&2; return 2; }
  asn="$(fetch_asn "$ip")"
  meta="$("${CURL[@]}" "http://ip-api.com/json/$ip?fields=status,country,city,isp,proxy,hosting" 2>/dev/null)"
  echo "egress IP : $ip"
  echo "asn       : ${asn:-unknown}"
  echo "geo/isp   : $(echo "$meta" | tr -d '{}' | sed 's/","/  /g; s/"//g')"
  echo "route     : $(route -n get default 2>/dev/null | grep -E 'interface|gateway' | tr -s ' ' | paste -sd' ' - || echo 'no default route')"
  if grep -q 'interface: utun' <<<"$(route -n get default 2>/dev/null)"; then
    echo "tunnel    : UP (whitelist not required)"
  else
    echo "tunnel    : DOWN -> checking whitelist"
    cmd_check && echo "verdict   : SAFE (whitelisted egress)" || echo "verdict   : UNSAFE (not on whitelist)"
  fi
}

cmd_add() {
  local mode="$1" ip net len mask
  ip="$(fetch_egress_ip)" || { echo "ERROR: cannot determine egress IP" >&2; return 1; }
  mkdir -p "$(dirname "$LIST")"
  case "$mode" in
    ip)
      grep -qxF "$ip" "$LIST" 2>/dev/null && { echo "already listed: $ip"; return 0; }
      echo "$ip" >> "$LIST"; echo "added: $ip" ;;
    cidr:*)
      len="${mode#cidr:}"; case "$len" in ''|*[!0-9]*) echo "bad prefix length" >&2; return 1 ;; esac
      mask=$(( len == 0 ? 0 : (0xFFFFFFFF << (32 - len)) & 0xFFFFFFFF ))
      net="$(int2ip $(( $(ip2int "$ip") & mask )))"
      grep -qxF "$net/$len" "$LIST" 2>/dev/null && { echo "already listed: $net/$len"; return 0; }
      echo "$net/$len" >> "$LIST"; echo "added: $net/$len (covers $ip)" ;;
    asn)
      local asn; asn="$(fetch_asn "$ip")"
      [ -n "$asn" ] || { echo "ERROR: could not resolve ASN for $ip" >&2; return 1; }
      grep -qxF "as:$asn" "$LIST" 2>/dev/null && { echo "already listed: as:$asn"; return 0; }
      echo "as:$asn" >> "$LIST"; echo "added: as:$asn  (WARNING: matches ANY exit in this ASN)" ;;
    *) echo "bad --mode: $mode" >&2; return 1 ;;
  esac
  echo "list: $LIST"
}

cmd_remove() {
  local pat="$1"
  [ -f "$LIST" ] || { echo "no whitelist file"; return 1; }
  grep -vF "$pat" "$LIST" > "$LIST.tmp" && mv "$LIST.tmp" "$LIST"
  echo "removed entries matching: $pat"
}

MODE="ip"
case "${1:-}" in
  show)   cmd_show ;;
  check)  shift; cmd_check "${1:-}" ;;
  add)    shift; [ "${1:-}" = "--mode" ] && MODE="${2:-ip}"; cmd_add "$MODE" ;;
  remove) shift; [ -n "$1" ] || { echo "usage: $0 remove <pattern>" >&2; exit 1; }; cmd_remove "$1" ;;
  list)   [ -f "$LIST" ] && cat -n "$LIST" || echo "(empty whitelist: $LIST)" ;;
  *) echo "usage: $0 {show|check [--quiet]|add [--mode ip|cidr:N|asn]|remove <pattern>|list}" >&2; exit 64 ;;
esac
