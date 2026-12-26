# AnyTLS 一键管理脚本

为 [anytls-zig](https://github.com/qaz69s/anytls-zig) 编写的中文菜单安装 / 管理脚本，支持 Debian / Ubuntu / CentOS / RHEL / Rocky / Alma / Fedora，x86_64（支持 x86-64-v3 的 CPU 自动使用 v3 版本）与 aarch64。

内核为静态链接的单文件二进制，从 anytls-zig 的 GitHub Release 下载并校验 sha256。从旧版（anytls-rs）脚本升级：菜单选「7. 更新内核」即可，配置保留。

## 一键运行

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/qaz69s/bash/anytls/anytls.sh)
```
