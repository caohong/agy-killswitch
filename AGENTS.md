# AGENTS.md — Repository Guide for Coding Agents

This repository lives at `~/Library/Application Support/agy-killswitch` and is **the live runtime directory** for two active macOS user `LaunchAgents`:

1. `com.example.agy-killswitch` (`watch.sh` + `egress-check.sh`) — 2-second egress safety kill-switch that freezes (`SIGSTOP`) and resumes (`SIGCONT`) `Antigravity.app` and `agy` CLI processes.
2. `com.example.office-proxy-bar` (`OfficeProxyBar.app`) — native Swift/AppKit macOS top-right menu bar app that monitors system proxies (`SCDynamicStore`) and toggles the office HTTP CONNECT proxy (configured in `office-proxy.conf`; the supplied address is an example) via `office-proxy.sh`.

Read [docs/architecture.md](docs/architecture.md), [docs/user-guide.md](docs/user-guide.md), and [agy-gemini-network-topology.svg](agy-gemini-network-topology.svg) for full system context before making non-trivial changes.

---

## Live-System Safety Rules (Read First)

- **Edits take effect live**: `watch.sh`, `egress-check.sh`, and `office-proxy.sh` are executed directly from this workspace path. Validate shell syntax (`bash -n`) before finishing any edit.
- **Do not toggle live system proxy or stop kill-switch unprompted**: Never run `office-proxy.sh on|off|auto` or `launchctl bootout gui/$(id -u)/com.example.agy-killswitch` unless the user explicitly asks — it mutates live host networking or risks leaking residential IP / leaving processes in `STAT T`.
- **Never test `watch.sh` against real processes**: Always test `watch.sh` by copying it into a temp directory (without `egress-check.sh` if testing freeze) and using its built-in test hooks: `ACCTL_STATE_DIR`, `ACCTL_LOG`, `ACCTL_TUNNEL_CMD`, `ACCTL_PIDS_CMD`, `ACCTL_NOTIFY_CMD=true`, with dummy processes (e.g. `bash -c 'exec -a KS-TEST-PROC sleep 600'`).
- **Hardened sudoers & config invariant**: NEVER add a `NOPASSWD` sudoers rule pointing directly to a user-writable script in this workspace, and NEVER `source`/`eval` `office-proxy.conf` or `office-proxy-bypass.txt` in shell. Passwordless execution MUST go through the root-owned copies `/usr/local/libexec/office-proxy.sh` (`root:wheel`, `0755`), `/usr/local/libexec/office-proxy.conf` (`root:wheel`, `0644`), and `/usr/local/libexec/office-proxy-bypass.txt` (`root:wheel`, `0644`) installed by `menubar/install-passwordless.sh`, restricted strictly to exact subcommands (`on`, `off`, `auto`, `ping`), and validated with `visudo -cf`.
- **Sync reminder after editing `office-proxy.{sh,conf}` or `office-proxy-bypass.txt`**: If `/usr/local/libexec/office-proxy.sh` exists on the machine, edits to workspace `office-proxy.sh`, `office-proxy.conf`, or `office-proxy-bypass.txt` create drift (`OfficeProxyBar` detects byte mismatch across all three files and surfaces "同步更新免密脚本与配置…"). Remind the user to re-sync via menu or `sudo ./menubar/install-passwordless.sh install`.

---

## Repository Map

| Path | Role |
|---|---|
| `office-proxy.conf` | Shared data-only config (`PROXY_HOST`, `PROXY_PORT`) read by `office-proxy.sh`, `OfficeProxyBar.app`, and `~/.zshrc` `agy()` (never `source`d). |
| `office-proxy-bypass.txt` | Single source of truth for direct-access domains/hosts/CIDRs; auto-translated to `NO_PROXY`/`no_proxy` (Go/curl/Python) and macOS `networksetup` bypass wildcards. |
| `office-proxy.sh` | macOS system proxy executor & bypass CLI (`on\|off\|auto\|status\|endpoint\|bypass\|ping`). |
| `watch.sh` | 2s poll kill-switch loop (`SIGSTOP`/`SIGCONT` to every `agy_pids()` process on each tick; fail-closed). |
| `egress-check.sh` | Whitelist & probe helper (`proxy:` 15s cache, public IP/CIDR/ASN 60s cache via `--noproxy '*' -4`). |
| `menubar/OfficeProxyBar.swift` | Native macOS menu bar app (Swift 6, AppKit + SystemConfiguration + POSIX TCP prober, single-instance guard). |
| `menubar/Info.plist` | Bundle metadata (`com.example.office-proxy-bar`, `LSUIElement = true`). |
| `menubar/build.sh` | Compiles & ad-hoc signs `OfficeProxyBar.app` (supports `--install` to also reload LaunchAgent). |
| `menubar/install-agent.sh` | Installs/reloads/uninstalls `~/Library/LaunchAgents/com.example.office-proxy-bar.plist`. |
| `menubar/install-passwordless.sh` | Root installer/uninstaller for `/usr/local/libexec/office-proxy.sh` + `/etc/sudoers.d/office-proxy`. |
| `OfficeProxyBar.app/` | Compiled local `.app` bundle (build artifact; avoid committing binary diffs unless explicitly requested). |
| `agy-gemini-network-topology.svg` | End-to-end visual topology (data plane, menu bar control plane, freeze plane, scenarios, caveats). |
| `docs/architecture.md` | Software architecture, one-sentence component summary, security boundary, and asset inventory. |
| `docs/architecture.svg` | 3-plane + shared-config software architecture SVG embedded by `docs/architecture.md`. |
| `docs/user-guide.md` | Daily usage manual, CLI cheatsheet, and troubleshooting guide. |


### External Runtime Paths (Outside Workspace)

- LaunchAgents: `~/Library/LaunchAgents/com.example.agy-killswitch.plist`, `~/Library/LaunchAgents/com.example.office-proxy-bar.plist`
- Logs: `~/Library/Logs/agy-killswitch.log`, `~/Library/Logs/office-proxy-bar.log`
- Kill-switch state & caches: `~/.agy-killswitch/{state,notifier.pid,safe-networks.txt,proxy-cache,egress-cache}`
- Optional passwordless helper: `/usr/local/libexec/office-proxy.sh`, `/usr/local/libexec/office-proxy.conf`, `/usr/local/libexec/office-proxy-bypass.txt`, `/etc/sudoers.d/office-proxy`
- Shell wrapper (not in this repo): `~/.zshrc` (`agy()` dynamically reads `office-proxy.sh endpoint` & `bypass env` to set `HTTP_PROXY`/`HTTPS_PROXY`/`NO_PROXY`/`no_proxy`)

---

## Build, Verification & Reload Commands

### 1. Shell Script Validation (Safe, Sandboxed)
```bash
bash -n office-proxy.sh watch.sh egress-check.sh \
  menubar/build.sh menubar/install-agent.sh menubar/install-passwordless.sh
./office-proxy.sh ping
./office-proxy.sh bypass list
```

### 2. Build `OfficeProxyBar.app` (Safe, Sandboxed)
```bash
./menubar/build.sh
plutil -lint OfficeProxyBar.app/Contents/Info.plist
codesign -dv OfficeProxyBar.app
```
- **Compiler requirements**: Must compile with **zero warnings** under Swift 6 (`swiftc -O -parse-as-library`).
- **Sandboxed builds**: `build.sh` passes `TMPDIR=/tmp` and `-module-cache-path /tmp/office-proxy-bar-modcache` so `swiftc` never fails trying to write to `/var/folders/.../C/clang/ModuleCache`. Preserve this flag when modifying `build.sh`.

### 3. Reload Live Menu Bar App (Outside Sandbox / Real Host)
```bash
./menubar/install-agent.sh        # or ./menubar/build.sh --install
pgrep -fl OfficeProxyBar
cat ~/Library/Logs/office-proxy-bar.log
```
- Note: `com.example.office-proxy-bar.plist` sets `KeepAlive -> SuccessfulExit = false` so intentional Quit (`exit 0`) is respected while crashes auto-recover.
- In `LaunchAgentManager.setEnabled(false)`, NEVER call `launchctl bootout` on self (would immediately kill the running menu bar app); use `launchctl disable` + remove plist instead.

### 4. Read-Only Host Diagnostics
```bash
./office-proxy.sh status
./egress-check.sh show
tail -n 20 ~/Library/Logs/agy-killswitch.log
```

---

## Engineering Conventions & Gotchas

- **Proxy protocol**: The configured proxy must support **HTTP CONNECT** (`socks5h` fails with curl 97 and breaks Go `http.Transport`).
- **Keep `office-proxy.sh` minimal & explicit**: Always keep `export PATH="/usr/sbin:/sbin:/usr/bin:/bin:${PATH:-}"` because `LaunchAgent` / `sudo` / `osascript` run with minimal environments. Always preserve the `ping` subcommand (used by `OfficeProxyBar` for deterministic passwordless detection).
- **AppKit RunLoop modes**: Any real-time callback (`SCDynamicStoreCreateRunLoopSource`) that updates the dropdown menu MUST attach to `.commonModes` so updates render while the menu is open (`.eventTracking` mode).
- **Keep docs in sync**: Whenever proxy host/port, bypass domains, freeze scope (`agy_pids`), LaunchAgent labels, or privilege scripts change, update:
  1. [agy-gemini-network-topology.svg](agy-gemini-network-topology.svg)
  2. [docs/architecture.svg](docs/architecture.svg) and [docs/architecture.md](docs/architecture.md)
  3. [docs/user-guide.md](docs/user-guide.md)
  4. `AGENTS.md` (if paths, invariants, or build/test commands changed)
