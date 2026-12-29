# tsubasa 服务端一键脚本

[tsubasa](https://github.com/AFK-in-RL/tsubasa) 出口服务端（`tsubasa-tun -gateway -streams -fec`）。Debian / Ubuntu / RHEL 系，x86_64 / aarch64。

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/qaz69s/bash/tsubasa/tsubasa.sh)
```

装完输入 `tsubasa` 打开菜单：安装 / 卸载、启停、修改配置、查看分享链接、日志、更新内核。

- **分享链接**：输出 IPv4 / IPv6 两条 `tsubasa://` 链接（保存在 `/root/tsubasa/url.txt`），可直接作为 [dae](https://github.com/qaz69s/dae/tree/tsubasa) 节点使用（OpenWrt 用 [qaz69s/openwrt-feed](https://github.com/qaz69s/openwrt-feed) 里的 joey），也可粘贴到 [yamabiko](https://github.com/AFK-in-RL/yamabiko)。
- **IPv6**：自动检测本机公网 IPv6，有则默认开启。
- **端口**：记得在云服务商安全组放行对应 UDP 端口。
- 仅限非商业用途（PolyForm Noncommercial）。
