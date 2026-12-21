# Speedtest 菜单管理脚本

基于 Ookla 官方 Speedtest CLI 的中文菜单脚本，支持 x86_64 / aarch64 / armhf / armel / i386。

## 一键运行

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/qaz69s/bash/speedtest/speedtest.sh)
```

菜单里选 9 安装快捷命令后，以后直接输入 `st`。

## 功能

- 安装 / 卸载 speedtest
- 快速测速（自动选最近节点）
- 查看附近测速点、按城市或运营商搜索测速点
- 指定测速点 ID 测速
- 自动测速（cron 定时，支持 30m / 2h / 自定义 cron 表达式）
- 测速记录保存在 `/var/log/speedtest/results.csv`，菜单里可查看
