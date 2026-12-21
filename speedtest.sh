#!/usr/bin/env bash
# Speedtest 菜单管理脚本 (Ookla 官方 CLI)
# 一键运行: bash <(curl -fsSL https://raw.githubusercontent.com/qaz69s/bash/speedtest/speedtest.sh)
# 安装快捷命令(菜单 9)后直接: st

export PATH=/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:$PATH

VERSION="1.2.0"
BIN="/usr/local/bin/speedtest"
SHORTCUT="/usr/local/bin/st"
RAW_URL="https://raw.githubusercontent.com/qaz69s/bash/speedtest/speedtest.sh"
SELF="$(readlink -f "$0" 2>/dev/null || echo "$0")"
DATA_DIR="/var/log/speedtest"
LOG_CSV="$DATA_DIR/results.csv"
CRON_TAG="# speedtest-auto"
OPTS=(--accept-license --accept-gdpr)

R='\033[31m'; G='\033[32m'; Y='\033[33m'; C='\033[36m'; N='\033[0m'
ok()   { echo -e "${G}$*${N}"; }
err()  { echo -e "${R}$*${N}"; }
warn() { echo -e "${Y}$*${N}"; }
pause(){ echo; read -rp "按回车返回菜单..." _; }

[ "$(id -u)" -eq 0 ] || { err "请用 root 或 sudo 运行"; exit 1; }

installed() { [ -x "$BIN" ]; }
need_bin()  { installed || { err "还没安装 speedtest，先选 1 安装"; return 1; }; }

arch_name() {
  case "$(uname -m)" in
    x86_64|amd64)  echo x86_64 ;;
    aarch64|arm64) echo aarch64 ;;
    armv7*)        echo armhf ;;
    armv6*|armv5*) echo armel ;;
    i386|i686)     echo i386 ;;
    *) echo "" ;;
  esac
}

pkg_install() {
  if   command -v apt-get >/dev/null; then apt-get update -qq && apt-get install -y "$@"
  elif command -v dnf     >/dev/null; then dnf install -y "$@"
  elif command -v yum     >/dev/null; then yum install -y "$@"
  elif command -v apk     >/dev/null; then apk add "$@"
  else return 1; fi
}

# ---------- 安装 / 卸载 ----------
do_install() {
  if installed; then ok "已安装: $("$BIN" --version | head -1)"; return; fi
  local a tmp url
  a=$(arch_name); [ -n "$a" ] || { err "不支持的架构: $(uname -m)"; return 1; }
  command -v curl >/dev/null || pkg_install curl
  tmp=$(mktemp -d)
  url="https://install.speedtest.net/app/cli/ookla-speedtest-${VERSION}-linux-${a}.tgz"
  echo "下载 $url"
  if curl -fL --progress-bar "$url" -o "$tmp/st.tgz" && tar -xzf "$tmp/st.tgz" -C "$tmp"; then
    install -m 755 "$tmp/speedtest" "$BIN"
    ok "安装完成: $("$BIN" --version | head -1)"
  else
    err "下载或解压失败，检查网络后重试"
  fi
  rm -rf "$tmp"
}

do_uninstall() {
  installed || { warn "本来就没安装"; return; }
  read -rp "确认卸载 speedtest? [y/N] " a
  [[ "$a" =~ ^[Yy]$ ]] || return
  auto_off quiet
  rm -f "$BIN"; rm -rf /root/.config/ookla
  read -rp "同时删除测速记录? [y/N] " a
  [[ "$a" =~ ^[Yy]$ ]] && rm -rf "$DATA_DIR"
  ok "已卸载 (自动测速已一并关闭)"
}

# ---------- 测速 ----------
do_test() {
  need_bin || return
  if [ -n "$1" ]; then "$BIN" "${OPTS[@]}" -s "$1"; else "$BIN" "${OPTS[@]}"; fi
}

do_list() {
  need_bin || return
  "$BIN" "${OPTS[@]}" -L
  ask_test_id
}

do_search() {
  local kw json
  read -rp "输入城市或运营商(如 Shanghai / Telecom / Singapore): " kw
  [ -n "$kw" ] || return
  json=$(curl -fsSG "https://www.speedtest.net/api/js/servers" \
         -d engine=js -d limit=30 --data-urlencode "search=$kw") || { err "查询失败"; return; }
  if command -v python3 >/dev/null; then
    printf '%s' "$json" | python3 -c '
import sys, json
rows = json.load(sys.stdin)
if not rows: print("没找到测速点"); sys.exit()
print("%-7s %-30s %-18s %-14s %s" % ("ID","运营商","城市","国家","距离"))
for s in rows:
    print("%-7s %-30s %-18s %-14s %s km" % (s["id"], s["sponsor"][:30], s["name"][:18], s["country"][:14], s.get("distance","?")))'
  elif command -v jq >/dev/null; then
    printf '%s' "$json" | jq -r '.[] | "\(.id)\t\(.sponsor)\t\(.name)\t\(.country)"'
  else
    printf '%s\n' "$json"
  fi
  ask_test_id
}

ask_test_id() {
  local id
  echo; read -rp "输入测速点 ID 直接测速(回车跳过): " id
  [ -n "$id" ] && do_test "$id"
}

# ---------- 记录 ----------
do_run() {   # 给 cron 调用: 测一次写入 CSV
  need_bin || return 1
  mkdir -p "$DATA_DIR"
  local args=("${OPTS[@]}" -f csv --output-header) ts out
  [ -n "$1" ] && args+=(-s "$1")
  ts=$(date '+%F %T')
  if ! out=$("$BIN" "${args[@]}" 2>/dev/null); then
    echo "\"$ts\",\"ERROR\"" >> "$LOG_CSV"; return 1
  fi
  [ -s "$LOG_CSV" ] || echo "\"time\",$(echo "$out" | sed -n 1p)" > "$LOG_CSV"
  echo "\"$ts\",$(echo "$out" | sed -n 2p)" >> "$LOG_CSV"
}

do_log() {
  [ -s "$LOG_CSV" ] || { warn "暂无记录"; return; }
  local n; read -rp "显示最近几条(默认 20): " n
  n=${n:-20}
  if command -v python3 >/dev/null; then
    python3 - "$LOG_CSV" "$n" <<'PY'
import csv, sys
rows = list(csv.DictReader(open(sys.argv[1], encoding="utf-8")))[-int(sys.argv[2]):]
print("%-19s %-28s %8s %10s %10s" % ("时间","测速点","延迟ms","下载Mbps","上传Mbps"))
for r in rows:
    try:
        lat = r.get("idle latency") or r.get("latency")
        print("%-19s %-28s %8.1f %10.2f %10.2f" % (r["time"], r["server name"][:28], float(lat),
              float(r["download"])*8/1e6, float(r["upload"])*8/1e6))
    except (TypeError, ValueError, KeyError):
        print("%-19s 测速失败" % r.get("time","?"))
PY
  else
    tail -n "$n" "$LOG_CSV"
  fi
}

last_result() {
  [ -s "$LOG_CSV" ] || { echo "无"; return; }
  command -v python3 >/dev/null || { echo "有记录"; return; }
  python3 - "$LOG_CSV" <<'PY'
import csv, sys
rows = list(csv.DictReader(open(sys.argv[1], encoding="utf-8")))
r = rows[-1] if rows else None
try: print("%s  ↓%.1f ↑%.1f Mbps" % (r["time"], float(r["download"])*8/1e6, float(r["upload"])*8/1e6))
except Exception: print((r or {}).get("time","") + "  失败")
PY
}

# ---------- 快捷命令 ----------
do_shortcut() {
  if [ -f "$SELF" ]; then
    [ "$SELF" != "$SHORTCUT" ] && install -m 755 "$SELF" "$SHORTCUT"
  else
    curl -fsSL "$RAW_URL" -o "$SHORTCUT" && chmod 755 "$SHORTCUT" || { err "下载脚本失败"; return 1; }
  fi
  ok "快捷命令已就绪，以后直接输入: st"
}

# ---------- 自动测速 ----------
ensure_cron() {
  command -v crontab >/dev/null && return
  warn "没有 cron，正在安装..."
  pkg_install cron || pkg_install cronie || { err "cron 安装失败"; return 1; }
  systemctl enable --now cron 2>/dev/null || systemctl enable --now crond 2>/dev/null || true
}

auto_line() { crontab -l 2>/dev/null | grep -F "$CRON_TAG"; }
auto_off()  {
  command -v crontab >/dev/null || return
  { crontab -l 2>/dev/null | grep -vF "$CRON_TAG"; } | crontab -
  [ "$1" = quiet ] || ok "已关闭自动测速"
}

auto_on() {
  need_bin || return
  ensure_cron || return
  do_shortcut >/dev/null || return
  local spec sid cron n
  echo "间隔示例: 30m = 每30分钟, 2h = 每2小时, 也可直接写 cron 表达式如 '0 8 * * *'"
  read -rp "间隔(默认 1h): " spec; spec=${spec:-1h}
  read -rp "测速点 ID(回车自动选): " sid
  case "$spec" in
    *' '*) cron="$spec" ;;
    *m) n=${spec%m}; [[ $n =~ ^[0-9]+$ ]] && ((n>=1 && n<=59)) || { err "分钟需 1-59"; return; }; cron="*/$n * * * *" ;;
    *h) n=${spec%h}; [[ $n =~ ^[0-9]+$ ]] && ((n>=1 && n<=23)) || { err "小时需 1-23"; return; }; cron="0 */$n * * *" ;;
    *) err "格式不对"; return ;;
  esac
  auto_off quiet
  ( crontab -l 2>/dev/null; echo "$cron $SHORTCUT run $sid >/dev/null 2>&1 $CRON_TAG" ) | crontab -
  ok "已开启自动测速: $cron ${sid:+(测速点 $sid)}"
  echo "记录保存在: $LOG_CSV"
}

auto_menu() {
  while true; do
    clear
    echo -e "${C}======= 自动测速设置 =======${N}"
    if auto_line >/dev/null; then echo -e "状态: ${G}已开启${N}  $(auto_line | awk '{print $1,$2,$3,$4,$5}')"
    else echo -e "状态: ${Y}未开启${N}"; fi
    cat <<EOF

 1) 开启 / 修改自动测速
 2) 关闭自动测速
 3) 立即测一次并记录
 4) 查看测速记录
 5) 清空测速记录
 0) 返回主菜单
EOF
    read -rp "选择: " c
    case "$c" in
      1) auto_on; pause ;;
      2) auto_off; pause ;;
      3) echo "测速中..."; do_run "" && ok "完成: $(last_result)" || err "测速失败"; pause ;;
      4) do_log; pause ;;
      5) read -rp "确认清空? [y/N] " a; [[ "$a" =~ ^[Yy]$ ]] && rm -f "$LOG_CSV" && ok "已清空"; pause ;;
      0) return ;;
    esac
  done
}

# ---------- 主菜单 ----------
main_menu() {
  while true; do
    clear
    echo -e "${C}=========== Speedtest 管理 ===========${N}"
    if installed; then echo -e "程序: ${G}已安装${N} $("$BIN" --version 2>/dev/null | head -1 | awk '{print $4}')"
    else echo -e "程序: ${R}未安装${N}"; fi
    if auto_line >/dev/null 2>&1; then echo -e "自动测速: ${G}已开启${N}"; else echo -e "自动测速: ${Y}未开启${N}"; fi
    echo "上次记录: $(last_result)"
    cat <<EOF
--------------------------------------
 1) 安装 speedtest
 2) 卸载 speedtest
 3) 快速测速 (自动选最近节点)
 4) 查看附近测速点
 5) 搜索测速点 (城市/运营商)
 6) 指定测速点测速
 7) 自动测速设置
 8) 查看测速记录
 9) 安装快捷命令 st
 0) 退出
--------------------------------------
EOF
    read -rp "选择: " c
    case "$c" in
      1) do_install; pause ;;
      2) do_uninstall; pause ;;
      3) do_test ""; pause ;;
      4) do_list; pause ;;
      5) do_search; pause ;;
      6) read -rp "测速点 ID: " i; [ -n "$i" ] && do_test "$i"; pause ;;
      7) auto_menu ;;
      8) do_log; pause ;;
      9) do_shortcut; pause ;;
      0) exit 0 ;;
      *) err "无效选项"; sleep 1 ;;
    esac
  done
}

# cron 调用入口: st run [ID]
if [ "$1" = run ]; then do_run "$2"; exit; fi
main_menu
