# agy-killswitch & OfficeProxyBar

macOS 菜单栏办公代理管理工具，以及用于暂停和恢复 Antigravity / `agy` 进程的网络出口监控脚本。

## 使用前

- `office-proxy.conf` 中的 `192.0.2.10` 是仅供文档使用的示例地址；请改成自己的 HTTP CONNECT 代理地址和端口。
- `office-proxy-bypass.txt` 初始没有启用的条目，请按需添加直连域名或网段。
- 出口安全规则保存在 `~/.agy-killswitch/safe-networks.txt`，根据自己的网络环境谨慎配置。`watch.sh` 会将默认路由使用 `utun` 接口视为安全；请先确认这符合你的环境。
- `agy` 的 shell 包装函数和 kill-switch 的 LaunchAgent 配置属于仓库外的本地配置，本仓库不提供其自动安装。

构建菜单栏应用：`./menubar/build.sh`。使用方法与安全边界见 [使用手册](docs/user-guide.md) 和 [架构说明](docs/architecture.md)。
