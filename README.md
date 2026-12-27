# AnyTLS 一键管理脚本

为 [anytls-zig](https://github.com/qaz69s/anytls-zig) 编写的中文菜单安装 / 管理脚本，支持 Debian / Ubuntu / CentOS / RHEL / Rocky / Alma / Fedora，x86_64（支持 x86-64-v3 的 CPU 自动使用 v3 版本）与 aarch64。

内核为静态链接的单文件二进制，从 anytls-zig 的 GitHub Release 下载并校验 sha256。从旧版（anytls-rs）脚本升级：菜单选「7. 更新内核」即可，配置保留。

## 一键运行

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/qaz69s/bash/anytls/anytls.sh)
```

分享链接：自签证书（含「已有证书」里标记为自签的）会带上 `insecure=1&allowInsecure=1`，分别给 sing-box 系客户端（NekoBox / Hiddify / Karing）和 v2rayN / Shadowrocket 识别；Mihomo 配置对应 `skip-cert-verify: true`。修改后在菜单选「5. 显示配置和分享链接」即可拿到新链接，无需重装。
