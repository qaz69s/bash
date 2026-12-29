# Tidal 一键管理脚本

为 [Tidal](https://github.com/qaz69s/Tidal) 编写的中文菜单安装 / 管理脚本，支持 Debian / Ubuntu / CentOS / RHEL / Rocky / Alma / Fedora，x86_64、aarch64、armv7、i386。

内核为静态链接的单文件二进制，从 Tidal 的 GitHub Release 下载并校验 sha256。Tidal 同一端口同时使用 TCP 和 UDP（QUIC 主通道 + TCP/TLS 备用通道），防火墙和云安全组需要两种都放行。

## 一键运行

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/qaz69s/bash/tidal/tidal.sh)
```

安装后输入 `tidal` 即可再次打开菜单。

## 证书方式

1. 自签证书（默认）：无需域名，分享链接自动带上证书指纹 `pin`，客户端只认这张证书。
2. 内核自动申请 Let's Encrypt 证书：域名需已解析到本机，端口固定 443；用 TLS-ALPN-01 验证，不占 80 端口，到期自动续期。
3. 已有证书：填证书和私钥路径；如果是自签证书，链接同样会带 `pin`。

## 分享链接

```
tidal://密码@主机:端口?sni=SNI&pin=证书指纹#节点名
```

使用可信证书时链接直接用域名，不带参数。修改配置后在菜单选「5. 显示配置和分享链接」即可拿到新链接，无需重装。

## 命令行参数

```bash
tidal install | uninstall | update | show | log
```
