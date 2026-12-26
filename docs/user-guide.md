# 使用手册（OfficeProxyBar & agy-killswitch）

> 适用对象：使用办公代理与 `Antigravity` / `agy` / `Gemini.app` 的用户。
> 本文的 `192.0.2.10:1080` 是文档示例，使用前须在 `office-proxy.conf` 配置自己的代理，并按需设置安全出口白名单。
> 相关文档：[软件架构说明](architecture.md) · [全景拓扑图](../agy-gemini-network-topology.svg)

---

## 1. 右上角菜单栏速览（OfficeProxyBar）

登录后菜单栏会自动常驻在 macOS 屏幕右上方（无 Dock 图标）。图标与文字实时反映当前系统代理状态，即使你在终端或「系统设置」里修改了代理，也会瞬间同步。

### 图标状态含义

| 菜单栏显示 | 颜色 | 含义 | 建议操作 |
|---|---|---|---|
| `🌐 ON` | 绿色 | 办公代理（`192.0.2.10:1080`）HTTP + HTTPS 均已开启，且探测可达 | 正常在公司使用 `Gemini.app` 等应用 |
| `⚠ ON!` | 橙色 | 系统代理仍指向办公代理，但 **`192.0.2.10:1080` 当前不可达**（如已离开公司或连上了 VPN） | 立即点菜单切换为 **Off** 或 **Auto**，否则浏览器与 Gemini 无法联网 |
| `🌐 PART` | 橙色 | 仅 HTTP 或仅 HTTPS 开启了办公代理（半开状态） | 点 **On** 补齐或点 **Off** 全部关闭 |
| `🚫 OFF` | 灰色 | 系统代理已关闭（直连） | 在家、VPN 或不需要代理时的正常状态 |
| `🌐 EXT` | 蓝色 | 当前系统代理指向其他服务（例如本地 Clash/Mihomo） | 下拉菜单可查看具体 `host:port` |
| `🔄 …` | 灰色 | 正在执行切换操作 | 等待片刻（通常 < 1 秒） |

---

## 2. 日常操作

### 2.1 切换 On / Off / Auto

- **顶部一键开关（推荐）**：点击右上角图标展开菜单，直接拨动顶部 `Office Proxy` 右侧的原生拨动开关，即可在不关闭菜单的情况下实时看到切换过程与结果。
- **菜单项与快捷键**（菜单展开时可用）：
  - `智能切换 (Auto)`（`⌘A`）：先探测 `192.0.2.10:1080`（2 秒超时），可达则自动开启，不可达则自动关闭。
  - `开启代理 (On)`（`⌘1`）：为当前默认路由网卡开启 HTTP/HTTPS 代理并写入配置的内网 Bypass。
  - `关闭代理 (Off)`（`⌘0`）：关闭当前网卡及任何残留了 `192.0.2.10` 的其他网卡代理。
  - `刷新状态 & 探测代理`（`⌘R`）：立即重新测速并刷新 kill-switch 状态。
- **极速快捷键**：按住 **`Option` 键 + 点击** 右上角图标，不展开菜单直接反转 On ↔ Off。

### 2.2 启用 / 移除「免密一键切换」

修改 macOS 系统代理（`networksetup`）需要管理员权限：

- **默认状态（未配置免密）**：每次切换 On/Off 时，会弹出 macOS 原生管理员授权框，输入密码或 Touch ID 即可生效；点取消则自动回滚。
- **开启免密一键切换（推荐，只需授权一次）**：
  - **方式 A（菜单栏直接操作）**：点击下拉菜单里的 **「启用免密一键切换…（一次授权）」**，输入一次管理员密码即可。成功后该项会显示 `免密一键切换已就绪 ✓`。
  - **方式 B（终端命令）**：
    ```bash
    sudo "$HOME/Library/Application Support/agy-killswitch/menubar/install-passwordless.sh" install
    ```
- **移除免密配置**：
  - 菜单内点击 **「移除免密权限配置…」**，或终端运行：
    ```bash
    sudo "$HOME/Library/Application Support/agy-killswitch/menubar/install-passwordless.sh" uninstall
    ```
- **看到「同步更新免密脚本与配置…」提示时**：说明你修改过仓库里的 `office-proxy.sh` 或 `office-proxy.conf`，而 `/usr/local/libexec/` 下的 root 只读副本还是旧版；点一下该菜单项输入一次密码即可同步。

### 2.3 维护免代理直连列表（`agy` 与系统代理共用）

所有需要**绕过 office proxy 直接访问**的内网网站与网段统一维护在 [office-proxy-bypass.txt](../office-proxy-bypass.txt) 中（默认不启用任何条目，请按自己的网络环境添加）。

**维护方式（任选其一，无需 sudo）：**
- **菜单栏一键编辑**：点击右上角图标 → **「编辑直连白名单 (office-proxy-bypass.txt)…」** 直接编辑保存。
- **命令行增删查**（支持直接粘贴完整 URL，自动提取域名并归一化）：
  ```bash
  cd "$HOME/Library/Application Support/agy-killswitch"
  ./office-proxy.sh bypass list                              # 查看原始条目、NO_PROXY 与 macOS Bypass 预览
  ./office-proxy.sh bypass add https://jenkins.example.com/ .example.com
  ./office-proxy.sh bypass remove example.com
  ```

**生效说明：**
- **`agy` CLI**：`~/.zshrc` 中的 `agy()` 每次启动都会动态读取该列表并自动注入 `NO_PROXY` 与 `no_proxy`（对 `agy` 自身及其子进程 `curl` / `git` / Python / MCP 均生效）。首次更新 `~/.zshrc` 后执行一次 `source ~/.zshrc`，之后只需增删列表再新开 `agy` 即可，无需再改 `~/.zshrc`。
- **macOS 系统代理（`Gemini.app` / 浏览器）**：改完列表后，如启用了免密模式先点菜单栏「同步更新免密脚本与配置…」，再点一次 **开启代理 (On)** 即可把新白名单刷入系统网络设置。

### 2.4 修改代理地址或端口

代理地址与端口使用前必须将示例地址替换为自己的代理地址，配置位于 [office-proxy.conf](../office-proxy.conf)：

```ini
PROXY_HOST=192.0.2.10
PROXY_PORT=1080
```

修改保存后：
1. `OfficeProxyBar` 下次展开菜单或点「刷新状态」自动生效，**无需重编**；`agy()` 下次启动也会自动读取。
2. 如果启用了「免密一键切换」，点菜单栏 **「同步更新免密脚本与配置…」**（或运行 `sudo ./menubar/install-passwordless.sh install`）同步 `/usr/local/libexec/`。
3. 如 `~/.agy-killswitch/safe-networks.txt` 中的 `proxy:` 条目也需更换，记得一并更新。

### 2.5 查看 Kill-Switch 状态

下拉菜单中段会**只读**展示 `watch.sh` 状态（不会影响其运行）：
- 绿色盾牌 `运行中 (PID ...) · 出口安全（已放行）`：`agy` / `Antigravity` 正常运行。
- 红色雪花 `运行中 (PID ...) · 已冻结 Antigravity`：出口不安全，进程已被内核暂停（`STAT T`）。
- 灰色斜线盾牌 `未运行`：watcher 未启动。
- 点击下方 **「查看 kill-switch 日志…」** 可直接打开 `~/Library/Logs/agy-killswitch.log`。

### 2.6 开机自启动开关

- 在下拉菜单勾选 / 取消勾选 **「登录时自动启动」**（取消后不会立即关闭当前图标，仅下次登录不再自启）。
- 点 **「退出 OfficeProxyBar」**（`⌘Q`）可彻底退出（`launchd` 不会在主动退出后强行重启）。

---

## 3. 命令行速查

进入仓库目录：
```bash
cd "$HOME/Library/Application Support/agy-killswitch"
```

### 3.1 系统代理（`office-proxy.sh`）

```bash
./office-proxy.sh status                   # 查看当前网卡、HTTP/HTTPS 代理及 bypass（无需 sudo）
./office-proxy.sh endpoint                 # 打印当前配置的 PROXY_HOST PROXY_PORT
./office-proxy.sh bypass list              # 查看直连白名单及 NO_PROXY / macOS 转译结果
./office-proxy.sh bypass add <url|domain>  # 新增免代理直连站点（支持直接贴 URL）
./office-proxy.sh bypass remove <pattern>  # 移除匹配的免代理条目
sudo ./office-proxy.sh on                  # 开启办公系统代理
sudo ./office-proxy.sh off                 # 关闭系统代理（含清理其他网卡上的残留办公代理）
sudo ./office-proxy.sh auto                # 探测代理可达则开，否则关
```

> 若已启用免密切换，在终端也可直接免密运行：`sudo /usr/local/libexec/office-proxy.sh on|off|auto`。

### 3.2 安全出口白名单（`egress-check.sh`）

```bash
./egress-check.sh show                  # 查看当前真实直连出口 IP、ASN、地理信息与判定结果
./egress-check.sh list                  # 列出 ~/.agy-killswitch/safe-networks.txt 全部规则
./egress-check.sh add                   # 将当前精确 IP 加入白名单
./egress-check.sh add --mode cidr:16    # 将当前 /16 网段加入白名单（推荐机房 NAT）
./egress-check.sh add --mode asn        # 按 ASN 收录（范围广，慎用）
./egress-check.sh remove <匹配片段>      # 删除匹配条目
```

白名单文件 `~/.agy-killswitch/safe-networks.txt` 同时支持 `proxy:192.0.2.10:1080` 条目：当办公代理 TCP 可达时，`watch.sh` 直接判定为安全放行。

### 3.3 Kill-Switch 服务管理（`watch.sh`）

```bash
# 查看是否运行
pgrep -fl agy-killswitch
launchctl print "gui/$(id -u)/com.example.agy-killswitch" | grep -E 'state|pid'

# 查看运行日志
tail -n 30 ~/Library/Logs/agy-killswitch.log

# 临时停用（同时手动解冻可能处于 T 态的进程）
launchctl bootout "gui/$(id -u)/com.example.agy-killswitch"
pgrep -f '/Applications/Antigravity.app/Contents' | xargs kill -SIGCONT 2>/dev/null || true
pgrep -x agy | xargs kill -SIGCONT 2>/dev/null || true

# 重新启用
launchctl bootstrap "gui/$(id -u)" ~/Library/LaunchAgents/com.example.agy-killswitch.plist
```

---

## 4. 典型网络场景操作指南

| 你所在的网络 | 推荐操作 | 实际效果 |
|---|---|---|
| **公司有线网（office network）** | 菜单栏切 **ON**（或 **Auto**） | `Gemini.app` 与浏览器走 `192.0.2.10:1080`（示例出口 `198.51.100.10`）；已加入直连列表的内网服务直连；`agy` 走 `~/.zshrc` 代理；kill-switch 放行 |
| **连上 VPN（utun6）** | 若菜单栏变橙色 `ON!`，点 **OFF** | VPN 可能接管默认路由并阻断办公代理；点 OFF 会清理物理网卡上的残留代理，所有流量走 VPN；kill-switch 放行 |
| **回家 / 公共 Wi-Fi（未开 VPN）** | 菜单栏切 **OFF**（或 **Auto**），然后打开安全 VPN | 若忘了开 VPN，`watch.sh` 会在 2 秒内冻结 `agy` / `Antigravity` 防止住宅 IP 泄漏；连上 VPN 后自动解冻（注意：`Gemini.app` 不在冻结名单中，请手动确认） |
| **可信机房网络** | 先 `./egress-check.sh show` 确认非住宅 IP，再 `add --mode cidr:16` | 代理保持 **OFF**，kill-switch 识别白名单后正常放行 |

---

## 5. 常见故障排查

### Q1：浏览器或 Gemini 突然上不了网，菜单栏显示橙色 `ON!`
**原因**：离开办公室或连上 VPN 后，系统代理还开着 `192.0.2.10:1080`，但代理已不可达。
**解决**：按住 `Option` 点击菜单栏图标（或展开菜单点 **关闭代理 (Off)** / **智能切换 (Auto)**）。

### Q2：连着 VPN 时点「开启代理 (On)」报错 `no network service for default interface 'utun6'`
**原因**：VPN（`utun6`）接管了默认路由且不在 macOS 物理网络服务列表里，同时办公代理可能不可达。
**解决**：VPN 期间无需开启办公代理，保持 **OFF** 即可；需要用办公代理时请先断开 VPN。

### Q3：下拉菜单出现 `⚠ 其他网卡仍配置了办公代理: ...`
**原因**：你在有线网开了代理后直接拔线切到了 Wi-Fi（或反之），原网卡的代理设置尚未关闭。
**解决**：点一次 **关闭代理 (Off)**，`office-proxy.sh` 会自动扫描并清掉所有网卡上残留的 `192.0.2.10` 代理。

### Q4：`Antigravity` 或 `agy` 突然卡死没反应
**原因**：大概率是出口不安全触发了 `watch.sh` 冻结（并非软件崩溃）。
**排查**：点右上角菜单栏看 **Kill-Switch** 状态是否显示红色雪花「已冻结」，或看 `tail ~/Library/Logs/agy-killswitch.log`。
**恢复**：连上 VPN 或回到可信网络后 2 秒内自动满血恢复，无需重启软件。

### Q5：右上角找不到 `OfficeProxyBar` 图标
1. 检查是否被 MacBook 刘海屏挤到隐藏区（可暂时关闭几个不常用菜单栏图标确认）。
2. 检查进程与日志：
   ```bash
   pgrep -fl OfficeProxyBar
   cat ~/Library/Logs/office-proxy-bar.log
   ```
3. 重新启动：
   ```bash
   "$HOME/Library/Application Support/agy-killswitch/menubar/install-agent.sh"
   ```

---

## 6. 重编译与卸载

### 重新编译并热重启菜单栏 App
```bash
cd "$HOME/Library/Application Support/agy-killswitch"
./menubar/build.sh --install
```

### 仅卸载菜单栏 App（保留 `office-proxy.sh` 与 `watch.sh`）
```bash
cd "$HOME/Library/Application Support/agy-killswitch"
./menubar/install-agent.sh uninstall
sudo ./menubar/install-passwordless.sh uninstall   # 如曾启用免密切换
rm -rf OfficeProxyBar.app ~/Library/Logs/office-proxy-bar.log
```
