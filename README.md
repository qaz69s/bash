# tsubasa 一键脚本

[tsubasa](https://github.com/AFK-in-RL/tsubasa) 服务端 + [yamabiko](https://github.com/AFK-in-RL/yamabiko) 客户端。Debian / Ubuntu / RHEL 系，x86_64 / aarch64。

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/qaz69s/bash/tsubasa/tsubasa.sh)
```

装完输入 `tsubasa` 打开菜单。

- **服务端**：输出 IPv4 / IPv6 两条 `tsubasa://` 链接。安全组放行 UDP。
- **客户端**：粘贴链接；局域网代理或旁路由。代理模式输出 SOCKS5 链接和 Mihomo 节点。
- **IPv6**：服务端自动检测；客户端随链接开启。
- 仅限非商业用途（PolyForm Noncommercial）。
