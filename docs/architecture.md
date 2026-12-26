# 软件架构说明（agy-killswitch & OfficeProxyBar）

> 目录位置：`~/Library/Application Support/agy-killswitch`  
> 更新日期：2026-12-21  
> 详细网络拓扑图：[agy-gemini-network-topology.svg](../agy-gemini-network-topology.svg)

---

## 1. 整体架构图

![软件架构图](architecture.svg)

---

## 2. 组件一览（一句话说明）

| 组件 | 位置 | 一句话说明 |
|---|---|---|
| **共享代理配置** | [office-proxy.conf](../office-proxy.conf) | 唯一声明 `PROXY_HOST` 与 `PROXY_PORT` 的纯数据配置文件，供菜单栏、`office-proxy.sh` 与 `agy()` 共同只读解析，换地址无需重编。 |
| **共享直连白名单** | [office-proxy-bypass.txt](../office-proxy-bypass.txt) | 唯一维护免代理直连网站/域名/网段列表，自动转译为 `agy()` 的 `NO_PROXY`/`no_proxy`（Go/curl/Python）与 macOS 系统代理 Bypass。 |
| **菜单栏界面** | [menubar/OfficeProxyBar.swift](../menubar/OfficeProxyBar.swift) | 原生 Swift/AppKit 右上角菜单栏应用，通过 `SCDynamicStore` 零轮询实时展示代理与 kill-switch 状态，支持一键开关与直连列表编辑。 |
| **系统代理执行器** | [office-proxy.sh](../office-proxy.sh) | 唯一驱动 `networksetup` 写入系统代理并管理直连白名单（`bypass list/add/remove/env/macos`）的脚本。 |
| **免密提权安装器** | [menubar/install-passwordless.sh](../menubar/install-passwordless.sh) | 将只读副本（`.sh`/`.conf`/`-bypass.txt`）安装到 `/usr/local/libexec/` 并写入经 `visudo -cf` 校验的受限 sudoers 规则。 |
| **编译与自启脚本** | [menubar/build.sh](../menubar/build.sh)、[menubar/install-agent.sh](../menubar/install-agent.sh) | 编译并 ad-hoc 签名 `OfficeProxyBar.app`，配置 `com.example.office-proxy-bar` 登录自启与异常自恢复。 |
| **Kill-Switch 守护** | [watch.sh](../watch.sh) | 每 2 秒轮询出口安全状态，不安全时对 `agy` / `Antigravity` 发 `SIGSTOP` 内核冻结，恢复安全后自动 `SIGCONT` 解冻。 |
| **出口白名单探测** | [egress-check.sh](../egress-check.sh) | 综合办公代理探活（15s 缓存）与直连公网 IP/CIDR/ASN 白名单（60s 缓存），探测失败默认 fail-closed。 |

---

## 3. 关键设计边界与安全约束

### 3.1 配置解耦与免密安全模型

- **绝不在 root 下 `source` 用户可写文件**：`office-proxy.sh` 以纯文本逐行解析 `office-proxy.conf` 与 `office-proxy-bypass.txt`，强制校验字符集并拒绝 `-` 开头（防参数注入），任何 shell 注入片段都会被拒绝且不会执行。
- **双语法自动转译**：`office-proxy-bypass.txt` 同时支持 `.domain`、`*.domain`、完整 URL（自动去协议与路径）、主机名、IP 与 CIDR；输出给 `agy()` 时自动转为 Go/`curl`/Python 规范（`.example.com`、`10.0.0.0/8` 并同时设置 `NO_PROXY` 与 `no_proxy`），输出给 `networksetup` 时自动转为 macOS 通配规范（`*.example.com`、`10.*`）。
- **三文件只读副本**：启用免密切换时，`install-passwordless.sh` 会同步安装 `/usr/local/libexec/office-proxy.sh`（`0755`）、`office-proxy.conf`（`0644`）和 `office-proxy-bypass.txt`（`0644`），sudoers 仅白名单放行四条无参子命令（`on`、`off`、`auto`、`ping`）。
- **配置热加载与漂移检测**：`OfficeProxyBar` 每次展开菜单或刷新时重读 `office-proxy.conf`（无需重编译 Swift），并比对三份文件是否与 `/usr/local/libexec/` 一致；任一文件有改动时菜单自动提示「同步更新免密脚本与配置…」。

### 3.2 关键实现细节

- **事件驱动同步**：`OfficeProxyBar` 将 `SCDynamicStore` RunLoop Source 挂在 `.commonModes` 上，并做 150ms 去抖，菜单展开态下也能即时刷新；仅在代理为 ON 时每 30 秒做一次 POSIX 非阻塞 TCP 探活（支持 IP 与域名），离开办公室忘关代理时菜单栏自动变橙色 `ON!`。
- **两级提权回退**：点击开关优先走 `sudo -n /usr/local/libexec/office-proxy.sh <action>`；若未配置免密自动回退到 macOS 管理员弹窗（`osascript`）；若免密脚本已执行但返回真实业务错误（如 VPN `utun6` 接管默认路由），直接报错而不误弹密码框。
- **LaunchAgent 退出语义**：`com.example.office-proxy-bar.plist` 使用 `KeepAlive.SuccessfulExit = false`，异常崩溃自动拉起，用户主动退出（exit 0）不被复活；在菜单里取消开机自启只做 `launchctl disable` + 删除 plist，不自杀。
- **Kill-Switch 收敛语义**：`watch.sh` 每轮对全部 `agy_pids()` 无条件发信号，避免状态跳变时漏网进程卡死在 `STAT T`；同时提供 `ACCTL_*` 环境变量钩子供离线替身测试。

---

## 4. 外部运行时资产

| 路径 | 归属 | 说明 |
|---|---|---|
| `~/Library/LaunchAgents/com.example.office-proxy-bar.plist` | 当前用户 | 菜单栏 App 开机自启配置 |
| `~/Library/LaunchAgents/com.example.agy-killswitch.plist` | 当前用户 | Kill-Switch watcher 开机自启配置 |
| `~/Library/Logs/{office-proxy-bar.log,agy-killswitch.log}` | 当前用户 | 菜单栏错误日志与 kill-switch 冻结审计日志 |
| `~/.agy-killswitch/{state,safe-networks.txt,proxy-cache,egress-cache}` | 当前用户 | 冻结状态、安全网络白名单及探测缓存 |
| `/usr/local/libexec/{office-proxy.sh,office-proxy.conf,office-proxy-bypass.txt}` | `root:wheel` | 免密模式只读副本（可选） |
| `/etc/sudoers.d/office-proxy` | `root:wheel 0440` | 受限免密 sudoers 规则（可选） |

---

## 5. 已知边界

1. **`Gemini.app` 未纳入 `watch.sh` 冻结名单**；若需同时冻结，向 `watch.sh` 的 `agy_pids()` 追加 `pgrep -f '/Applications/Gemini.app/Contents'` 并重启 `com.example.agy-killswitch`。
2. **手动 `Ctrl+Z` 挂起的 `agy` 会话**在安全出口下会在 2 秒内被 `SIGCONT` 唤醒。
3. **系统代理 ON 为全局生效**（Chrome / Safari / `curl` / `Gemini.app` 共享，按配置的 Bypass 直连）；Go 编写的 `agy` 仍依赖 `~/.zshrc` 中的 `agy()` 环境变量。
4. **协议限制**：办公代理仅支持 **HTTP CONNECT**，不支持 SOCKS5。

---

## 6. 维护与发版命令

```bash
cd "$HOME/Library/Application Support/agy-killswitch"

# 1. 仅修改代理地址/端口（编辑 office-proxy.conf，无需重编 App）
# 若启用了免密模式，同步副本（或在菜单栏一键点「同步更新免密脚本与配置…」）：
sudo ./menubar/install-passwordless.sh install

# 2. 修改菜单栏源码（menubar/OfficeProxyBar.swift）后重新编译并热重启：
./menubar/build.sh --install

# 3. 修改 kill-switch（watch.sh / egress-check.sh）后校验并重载：
bash -n watch.sh egress-check.sh
launchctl kickstart -k "gui/$(id -u)/com.example.agy-killswitch"
```
