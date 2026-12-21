# tsubasa 一键管理脚本（服务端 + 客户端）

为 [tsubasa](https://github.com/AFK-in-RL/tsubasa)（抗丢包 UDP 隧道）和它的客户端 [yamabiko](https://github.com/AFK-in-RL/yamabiko) 编写的中文菜单安装 / 管理脚本，支持 Debian / Ubuntu / CentOS / RHEL / Rocky / Alma / Fedora，x86_64 与 aarch64。

## 一键运行

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/qaz69s/bash/tsubasa/tsubasa.sh)
```

安装后输入 `tsubasa` 打开菜单。也可以直接 `tsubasa server` / `tsubasa client`。

## 服务端（VPS）

`tsubasa-tun` 出口模式：`gateway + streams + fec + multi`，可选混淆和带宽上限（`max-rate`），端口可填单个或端口段（如 `15300-15307`，客户端自动挑丢包最少的线路）。装完输出 `tsubasa://` 分享链接和 yamabiko 配置。

VPS 安全组记得放行 **UDP** 端口。

## 客户端（局域网 Debian 等）

粘贴服务端的分享链接即可，两种模式：

- **局域网代理**：SOCKS5 + HTTP-CONNECT，手机电脑填 `局域网IP:1080`。菜单「添加设备密钥」给每台设备生成密钥（之后没密钥的设备会被拒绝，本机除外）。
  装完和「显示配置」都会输出 `socks5://` 分享链接和 Mihomo / Clash Meta 的 socks5 节点配置（每个设备密钥一条），保存在 `/root/tsubasa/socks5.txt` 和 `/root/tsubasa/mihomo-socks5.yaml`。
- **旁路由**：虚拟网卡，电视 / 游戏机把网关和 DNS 指向本机。需要 root 和 iptables。

每台客户端的隧道地址必须不同（10.9.0.2、10.9.0.3 ……）。默认国内 IP 直连（`domestic = cn`）。

## IPv6

- 服务端安装时自动检测本机公网 IPv6，默认开启「隧道内 IPv6」（隧道网段加 `fd09::/64`，出口做 IPv6 NAT）；有 IPv6 地址时多输出一条用 IPv6 地址连接的分享链接。
- 链接里的 `ipv6=1` 告诉客户端服务端开了隧道 IPv6，客户端默认随之开启（`route.ipv6 = tunnel`，地址 `fd09::X`）；没开则客户端在隧道开着时拦截本机 IPv6，避免绕过隧道。
- 服务端和客户端的菜单「修改配置」里都能单独开关。

## 说明

- 配置在 `/etc/tsubasa/`，日志在 `/var/log/tsubasa/`（单文件 10M，保留 3 份）。
- 下载会校验官方 `SHA256SUMS`。
- 未开启实验性的 `-cc` 节流（300.x 有已知 bug）。
- tsubasa / yamabiko 为 PolyForm Noncommercial 许可，仅限非商业用途。
