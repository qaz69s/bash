# ShadowQUIC 一键管理脚本

为 [shadowquic](https://github.com/spongebob888/shadowquic) 编写的中文菜单安装 / 管理脚本。

## 一键安装

```bash
wget -N --no-check-certificate https://raw.githubusercontent.com/qaz69s/bash/shadowquic/shadowquic.sh && bash shadowquic.sh
```

或：

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/qaz69s/bash/shadowquic/shadowquic.sh)
```

## 功能

- 安装 / 卸载 / 更新 ShadowQUIC 内核（musl 静态版，支持 x86_64 / aarch64 / armv7）
- JLS 伪装域名选择（默认 www.bing.com），自动检测是否支持 HTTP/3
- 端口、用户名、密码可自定义，回车随机生成
- 启动 / 停止 / 重启 / 查看日志
- 生成客户端配置 `/root/shadowquic/client.yaml` 与 Clash 节点 `/root/shadowquic/clash.yaml`

## 路径

| 项目 | 路径 |
|---|---|
| 程序 | `/usr/local/bin/shadowquic` |
| 服务端配置 | `/etc/shadowquic/server.yaml` |
| systemd 服务 | `/etc/systemd/system/shadowquic.service` |
| 客户端配置 | `/root/shadowquic/` |

> ShadowQUIC 官方暂无分享链接格式，v2rayN / nekobox 请导入 client.yaml 作为自定义配置。记得放行 UDP 端口。
