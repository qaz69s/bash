# Shadowsocks（ss-zig）一键管理脚本

为 [ss-zig](https://github.com/qaz69s/ss-zig) 编写的中文菜单安装 / 管理脚本，支持 Debian / Ubuntu / CentOS / RHEL / Rocky / Alma / Fedora，x86_64（支持 x86-64-v3 的 CPU 自动使用 v3 版本）与 aarch64。

内核为静态链接的单文件二进制，从 ss-zig 的 GitHub Release 下载并校验 sha256。支持 SIP022（2022-blake3-*）与经典 AEAD 共 6 种加密方法，TCP + UDP，与 shadowsocks-rust / sing-box / mihomo 等客户端互通。

## 一键运行

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/qaz69s/bash/ss-zig/ss-zig.sh)
```

安装完成后输入 `sszig` 即可再次打开菜单。也可以直接带参数运行：`sszig install | uninstall | update | show | log`。

## 菜单

| 选项 | 功能 |
|---|---|
| 1 | 安装：选择加密方法、端口、密码 / PSK、是否开启 UDP、节点名称、日志级别 |
| 2 | 卸载（删除内核、配置、日志、服务） |
| 3 | 启动 / 停止 / 重启 / 查看状态 |
| 4 | 修改配置（端口、加密方法、密码、UDP、节点名、日志级别、分享链接 IP） |
| 5 | 显示配置、分享链接和 Mihomo 配置 |
| 6 | 查看 / 实时跟踪 / 清空日志 |
| 7 | 更新内核到最新 Release |

## 加密方法

| 方法 | 密码 | 说明 |
|---|---|---|
| 2022-blake3-aes-128-gcm（默认） | 16 字节 base64 PSK | 推荐，CPU 有 AES 指令时最快 |
| 2022-blake3-aes-256-gcm | 32 字节 base64 PSK | |
| 2022-blake3-chacha20-poly1305 | 32 字节 base64 PSK | CPU 没有 AES 指令时选它 |
| aes-128-gcm / aes-256-gcm / chacha20-ietf-poly1305 | 任意字符串 | 经典 AEAD，兼容老客户端 |

2022 方法回车会自动生成合法 PSK；自己输入时会校验 base64 解码后的长度。

## 文件位置

| 路径 | 内容 |
|---|---|
| `/usr/local/bin/ss-zig-server`、`ss-zig-client` | 内核（不用 `ss-server` 这个名字，避免和 shadowsocks-libev 冲突） |
| `/etc/ss-zig/ss-zig.conf` | 配置 |
| `/etc/systemd/system/ss-zig.service` | systemd 服务（`LimitNOFILE=1048576`） |
| `/var/log/ss-zig/ss-zig.log` | 日志，单文件超过 10M 轮转，保留 3 份，每 10 分钟检查一次 |
| `/root/ss-zig/url.txt`、`mihomo.yaml` | 分享链接与 Mihomo / Clash Meta 配置 |

分享链接按 SIP002 生成：2022 方法用明文用户信息 `ss://方法:百分号编码的PSK@主机:端口#名称`，经典方法用 `ss://base64url(方法:密码)@主机:端口#名称`。

防火墙：检测到 firewalld 或 ufw 时自动放行端口的 TCP 和 UDP；云服务器的安全组需要自己放行。
