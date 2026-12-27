#!/usr/bin/env bash
#
# Shadowsocks（ss-zig）一键安装 / 管理脚本
# 内核: https://github.com/qaz69s/ss-zig（Zig 实现，与 shadowsocks-rust 互通，静态链接无依赖）
# 支持: Debian / Ubuntu / CentOS / RHEL / Rocky / Alma / Fedora，x86_64 与 aarch64
#

if locale -a 2>/dev/null | grep -qiE '^c\.utf-?8$'; then
    export LANG=C.UTF-8 LC_ALL=C.UTF-8
elif locale -a 2>/dev/null | grep -qiE '^en_US\.utf-?8$'; then
    export LANG=en_US.UTF-8 LC_ALL=en_US.UTF-8
fi

red(){ echo -e "\033[31m\033[01m$1\033[0m"; }
green(){ echo -e "\033[32m\033[01m$1\033[0m"; }
yellow(){ echo -e "\033[33m\033[01m$1\033[0m"; }
RED="\033[31m"; GREEN="\033[32m"; YELLOW="\033[33m"; PLAIN="\033[0m"

REPO="qaz69s/ss-zig"
BIN_DIR="/usr/local/bin"
# 不用 ss-server 这个名字，避免和 shadowsocks-libev 冲突
SERVER_BIN="$BIN_DIR/ss-zig-server"
CLIENT_BIN="$BIN_DIR/ss-zig-client"
CONF_DIR="/etc/ss-zig"
CONF_FILE="$CONF_DIR/ss-zig.conf"
RUN_FILE="$CONF_DIR/run.sh"
SERVICE_FILE="/etc/systemd/system/ss-zig.service"
LOG_DIR="/var/log/ss-zig"
LOG_FILE="$LOG_DIR/ss-zig.log"
LOGROTATE_FILE="/etc/logrotate.d/ss-zig"
CRON_FILE="/etc/cron.d/ss-zig-logrotate"
CLIENT_DIR="/root/ss-zig"
SHORTCUT="$BIN_DIR/sszig"
SCRIPT_URL="https://raw.githubusercontent.com/qaz69s/bash/ss-zig/ss-zig.sh"

# 日志上限：单个文件超过 LOG_MAX_SIZE 即轮转，最多保留 LOG_KEEP 份压缩旧日志
LOG_MAX_SIZE="10M"
LOG_KEEP=3

[[ $EUID -ne 0 ]] && red "请使用 root 用户运行此脚本" && exit 1

# ---------------- 系统检测 ----------------
SYS=$(grep -i pretty_name /etc/os-release 2>/dev/null | cut -d '"' -f2)
[[ -z $SYS ]] && SYS=$(cat /etc/redhat-release /etc/issue 2>/dev/null | head -n1)
case "$(echo "$SYS" | tr '[:upper:]' '[:lower:]')" in
    *debian*|*ubuntu*) PKG_UPDATE="apt-get update"; PKG_INSTALL="apt-get -y install"; FAMILY=debian ;;
    *centos*|*"red hat"*|*rocky*|*alma*|*oracle*|*amazon*) PKG_UPDATE="true"; PKG_INSTALL="yum -y install"; FAMILY=rhel ;;
    *fedora*) PKG_UPDATE="true"; PKG_INSTALL="dnf -y install"; FAMILY=rhel ;;
    *) red "不支持当前系统：$SYS" && exit 1 ;;
esac

ensure_deps(){
    local miss=()
    type -P curl >/dev/null || miss+=(curl)
    type -P openssl >/dev/null || miss+=(openssl)
    type -P logrotate >/dev/null || miss+=(logrotate)
    type -P ss >/dev/null || { [[ $FAMILY == debian ]] && miss+=(iproute2) || miss+=(iproute); }
    if [[ $FAMILY == debian ]]; then type -P crontab >/dev/null || miss+=(cron); else type -P crontab >/dev/null || miss+=(cronie); fi
    if [[ ${#miss[@]} -gt 0 ]]; then
        yellow "正在安装依赖：${miss[*]}"
        $PKG_UPDATE >/dev/null 2>&1
        $PKG_INSTALL "${miss[@]}" >/dev/null 2>&1
    fi
    systemctl enable --now cron >/dev/null 2>&1 || systemctl enable --now crond >/dev/null 2>&1
}

# x86_64 CPU 支持 x86-64-v3（AVX2/BMI2 等，含 AES-NI）时用 v3 版本，AES-GCM 走硬件加速
x86_64_v3(){
    local f
    f=" $(grep -m1 '^flags' /proc/cpuinfo 2>/dev/null | cut -d: -f2) "
    for x in avx2 bmi1 bmi2 fma movbe f16c aes pclmulqdq; do
        [[ $f == *" $x "* ]] || return 1
    done
    [[ $f == *" abm "* || $f == *" lzcnt "* ]]
}

arch_asset(){
    case "$(uname -m)" in
        x86_64|amd64) x86_64_v3 && echo "x86_64-v3" || echo "x86_64" ;;
        aarch64|arm64) echo "aarch64" ;;
        *) red "不支持的 CPU 架构：$(uname -m)" && exit 1 ;;
    esac
}

latest_version(){
    local v
    v=$(curl -fsSL --max-time 10 "https://api.github.com/repos/$REPO/releases/latest" | grep '"tag_name":' | sed -E 's/.*"([^"]+)".*/\1/')
    if [[ -z $v ]]; then
        # API 受限时，从 latest 跳转地址取版本号
        v=$(curl -fsSIL --max-time 10 -o /dev/null -w '%{url_effective}' "https://github.com/$REPO/releases/latest" | sed -E 's#.*/tag/##')
    fi
    [[ $v == v* ]] && echo "$v"
}

download_core(){
    local version=$1 tmp arch base
    arch=$(arch_asset); tmp=$(mktemp -d)
    base="https://github.com/$REPO/releases/download/$version"
    green "正在下载 ss-zig $version ($arch) ..."
    if ! curl -fL --retry 3 -o "$tmp/ss-server" "$base/ss-server-$arch"; then
        rm -rf "$tmp"; red "下载失败，请检查服务器能否访问 GitHub"; return 1
    fi
    curl -fsSL --retry 3 -o "$tmp/ss-client" "$base/ss-client-$arch" || rm -f "$tmp/ss-client"
    # 校验 sha256（release 里有 sha256sums.txt 时）
    if curl -fsSL --retry 3 -o "$tmp/sums" "$base/sha256sums.txt"; then
        local f want got
        for f in server client; do
            [[ -f $tmp/ss-$f ]] || continue
            want=$(awk -v n="ss-$f-$arch" '$2==n{print $1}' "$tmp/sums")
            got=$(sha256sum "$tmp/ss-$f" | awk '{print $1}')
            if [[ -n $want && $want != "$got" ]]; then
                rm -rf "$tmp"; red "ss-$f 校验失败（sha256 不匹配）"; return 1
            fi
        done
    fi
    chmod 755 "$tmp/ss-server"
    if ! "$tmp/ss-server" -h >/dev/null 2>&1; then
        rm -rf "$tmp"; red "二进制无法在本机运行（CPU 不兼容？）"; return 1
    fi
    install -m 755 "$tmp/ss-server" "$SERVER_BIN"
    [[ -f $tmp/ss-client ]] && install -m 755 "$tmp/ss-client" "$CLIENT_BIN"
    rm -rf "$tmp"
    echo "$version" > "$CONF_DIR/version"
}

# ---------------- 工具函数 ----------------
# URL 编码（逐字节，支持中文）
urlencode(){
    local LC_ALL=C s="$1" out="" c i
    for ((i = 0; i < ${#s}; i++)); do
        c="${s:i:1}"
        case "$c" in
            [a-zA-Z0-9._~-]) out+="$c" ;;
            *) out+=$(printf '%%%02X' "'$c") ;;
        esac
    done
    echo "$out"
}

# base64url，不带填充（SIP002 经典方法的用户信息）
b64url(){ printf '%s' "$1" | base64 -w0 | tr '+/' '-_' | tr -d '='; }

bracket_host(){ [[ $1 == *:* ]] && echo "[$1]" || echo "$1"; }

get_ip(){
    local svc
    for svc in https://api.ipify.org https://ipv4.icanhazip.com https://v4.ident.me; do
        ip=$(curl -4 -fsS --max-time 5 "$svc" 2>/dev/null | tr -d '[:space:]')
        [[ $ip =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] && return
    done
    for svc in https://api6.ipify.org https://ipv6.icanhazip.com; do
        ip=$(curl -6 -fsS --max-time 5 "$svc" 2>/dev/null | tr -d '[:space:]')
        [[ $ip == *:* ]] && return
    done
    ip=""
}

port_in_use(){ ss -tulnH 2>/dev/null | awk '{print $5}' | grep -Eq "[:.]$1\$"; }

is_2022(){ [[ $1 == 2022-* ]]; }

# 2022 方法的 PSK 字节数：aes-128 为 16，其余 32
key_len(){ [[ $1 == 2022-blake3-aes-128-gcm ]] && echo 16 || echo 32; }

gen_key(){ openssl rand -base64 "$(key_len "$1")"; }

# 校验 2022 方法的 PSK：必须是 base64，解码后长度等于密钥长度
key_ok(){
    local n
    n=$(printf '%s' "$2" | base64 -d 2>/dev/null | wc -c)
    [[ $n -eq $(key_len "$1") ]]
}

load_conf(){ [[ -f $CONF_FILE ]] && source "$CONF_FILE"; }

save_conf(){
    mkdir -p "$CONF_DIR"
    {
        echo "# ss-zig 配置（由脚本生成，可用菜单修改）"
        printf 'PORT=%q\n' "$PORT"
        printf 'METHOD=%q\n' "$METHOD"
        printf 'PASSWORD=%q\n' "$PASSWORD"
        printf 'UDP=%q\n' "$UDP"
        printf 'LOG_LEVEL=%q\n' "$LOG_LEVEL"
        printf 'NODE_NAME=%q\n' "$NODE_NAME"
        printf 'SHARE_HOST=%q\n' "$SHARE_HOST"
    } > "$CONF_FILE"
    chmod 600 "$CONF_FILE"
}

write_runner(){
    cat > "$RUN_FILE" <<'EOF'
#!/usr/bin/env bash
# 由 systemd 调用：读取配置并启动 ss-zig-server，日志写入文件（大小由 logrotate 限制）
source /etc/ss-zig/ss-zig.conf
LOG_FILE=/var/log/ss-zig/ss-zig.log
mkdir -p /var/log/ss-zig
# 兜底：启动时日志超过 50MB 直接清空
[[ -f $LOG_FILE && $(stat -c %s "$LOG_FILE") -gt 52428800 ]] && : > "$LOG_FILE"
# ss-zig：日志级别用环境变量 LOG_LEVEL（debug/info/warn/error），时间戳用本机时区
export LOG_TZ_OFFSET=$(date +%z)
args=("-l" "[::]:$PORT" "-m" "$METHOD" "-k" "$PASSWORD")
[[ $UDP == off ]] && args+=("-no-udp")
if [[ $LOG_LEVEL == off ]]; then
    export LOG_LEVEL=error
    exec /usr/local/bin/ss-zig-server "${args[@]}" >/dev/null 2>&1
fi
export LOG_LEVEL
exec /usr/local/bin/ss-zig-server "${args[@]}" >> "$LOG_FILE" 2>&1
EOF
    chmod 700 "$RUN_FILE"
}

write_service(){
    cat > "$SERVICE_FILE" <<EOF
[Unit]
Description=Shadowsocks Server (ss-zig)
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
ExecStart=/bin/bash $RUN_FILE
Restart=on-failure
RestartSec=5
LimitNOFILE=1048576

[Install]
WantedBy=multi-user.target
EOF
    systemctl daemon-reload
}

setup_log_limit(){
    mkdir -p "$LOG_DIR"
    cat > "$LOGROTATE_FILE" <<EOF
$LOG_FILE {
    size $LOG_MAX_SIZE
    rotate $LOG_KEEP
    compress
    missingok
    notifempty
    copytruncate
}
EOF
    # logrotate 默认每天才跑一次，这里改为每 10 分钟检查一次大小
    echo "*/10 * * * * root $(type -P logrotate || echo /usr/sbin/logrotate) $LOGROTATE_FILE >/dev/null 2>&1" > "$CRON_FILE"
    chmod 644 "$CRON_FILE"
}

open_firewall(){
    if systemctl is-active --quiet firewalld; then
        firewall-cmd --permanent --add-port="$PORT/tcp" >/dev/null 2>&1
        firewall-cmd --permanent --add-port="$PORT/udp" >/dev/null 2>&1
        firewall-cmd --reload >/dev/null 2>&1
    elif type -P ufw >/dev/null && ufw status 2>/dev/null | grep -q "Status: active"; then
        ufw allow "$PORT/tcp" >/dev/null 2>&1
        ufw allow "$PORT/udp" >/dev/null 2>&1
    fi
}

# ---------------- 交互输入 ----------------
inst_method(){
    green "请选择加密方法："
    echo -e " ${GREEN}1.${PLAIN} 2022-blake3-aes-128-gcm ${YELLOW}（默认，推荐）${PLAIN}"
    echo -e " ${GREEN}2.${PLAIN} 2022-blake3-aes-256-gcm"
    echo -e " ${GREEN}3.${PLAIN} 2022-blake3-chacha20-poly1305（CPU 没有 AES 指令时选它）"
    echo -e " ${GREEN}4.${PLAIN} aes-128-gcm（经典 AEAD，兼容老客户端）"
    echo -e " ${GREEN}5.${PLAIN} aes-256-gcm"
    echo -e " ${GREEN}6.${PLAIN} chacha20-ietf-poly1305"
    read -rp "请输入选项 [1-6]: " c
    case $c in
        2) METHOD=2022-blake3-aes-256-gcm ;;
        3) METHOD=2022-blake3-chacha20-poly1305 ;;
        4) METHOD=aes-128-gcm ;;
        5) METHOD=aes-256-gcm ;;
        6) METHOD=chacha20-ietf-poly1305 ;;
        *) METHOD=2022-blake3-aes-128-gcm ;;
    esac
    yellow "加密方法：$METHOD"
}

inst_port(){
    while :; do
        read -rp "请设置端口 [1-65535]（回车随机）: " PORT
        [[ -z $PORT ]] && PORT=$(shuf -i 20000-60000 -n 1)
        if [[ ! $PORT =~ ^[0-9]+$ ]] || (( PORT < 1 || PORT > 65535 )); then
            yellow "端口无效，请重新输入"; continue
        fi
        if port_in_use "$PORT"; then
            yellow "端口 $PORT 已被占用，请换一个"; continue
        fi
        break
    done
    yellow "端口：$PORT"
}

inst_pwd(){
    if is_2022 "$METHOD"; then
        while :; do
            read -rp "请设置 PSK（$(key_len "$METHOD") 字节的 base64，回车随机生成）: " PASSWORD
            [[ -z $PASSWORD ]] && PASSWORD=$(gen_key "$METHOD")
            key_ok "$METHOD" "$PASSWORD" && break
            yellow "PSK 无效：2022 方法要求 base64 编码、解码后正好 $(key_len "$METHOD") 字节，请重新输入"
        done
    else
        read -rp "请设置密码（支持中文，回车随机）: " PASSWORD
        [[ -z $PASSWORD ]] && PASSWORD=$(openssl rand -base64 18 | tr -dc 'A-Za-z0-9' | head -c 16)
    fi
    yellow "密码：$PASSWORD"
}

inst_udp(){
    read -rp "是否开启 UDP 转发？[Y/n]: " u
    [[ $u == [nN] ]] && UDP=off || UDP=on
    yellow "UDP：$UDP"
}

inst_name(){
    read -rp "请设置节点名称（支持中文，回车默认 SS-Zig）: " NODE_NAME
    [[ -z $NODE_NAME ]] && NODE_NAME="SS-Zig"
}

inst_loglevel(){
    echo -e "日志级别：${GREEN}1.${PLAIN} warn（默认，推荐）  ${GREEN}2.${PLAIN} info  ${GREEN}3.${PLAIN} error  ${GREEN}4.${PLAIN} off  ${GREEN}5.${PLAIN} debug"
    read -rp "请输入选项 [1-5]: " l
    case $l in 2) LOG_LEVEL=info ;; 3) LOG_LEVEL=error ;; 4) LOG_LEVEL=off ;; 5) LOG_LEVEL=debug ;; *) LOG_LEVEL=warn ;; esac
    yellow "日志级别：$LOG_LEVEL"
}

# ---------------- 分享链接 ----------------
gen_client(){
    load_conf
    [[ -z $SHARE_HOST ]] && { get_ip; SHARE_HOST=$ip; save_conf; }
    local host udp_y="true"
    host=$(bracket_host "$SHARE_HOST")
    [[ $UDP == off ]] && udp_y="false"
    mkdir -p "$CLIENT_DIR"
    # SIP002：2022 方法用明文用户信息（密码百分号编码），经典方法用 base64url(method:password)
    if is_2022 "$METHOD"; then
        echo "ss://$METHOD:$(urlencode "$PASSWORD")@$host:$PORT#$(urlencode "$NODE_NAME")" > "$CLIENT_DIR/url.txt"
    else
        echo "ss://$(b64url "$METHOD:$PASSWORD")@$host:$PORT#$(urlencode "$NODE_NAME")" > "$CLIENT_DIR/url.txt"
    fi
    cat > "$CLIENT_DIR/mihomo.yaml" <<EOF
proxies:
  - name: "$NODE_NAME"
    type: ss
    server: ${host//[\[\]]/}
    port: $PORT
    cipher: $METHOD
    password: "$PASSWORD"
    udp: $udp_y
EOF
}

showconf(){
    [[ ! -f $CONF_FILE ]] && red "ss-zig 尚未安装" && return
    gen_client
    load_conf
    echo ""
    green "========== ss-zig 配置 =========="
    echo -e " 端口：${YELLOW}$PORT${PLAIN}"
    echo -e " 方法：${YELLOW}$METHOD${PLAIN}"
    echo -e " 密码：${YELLOW}$PASSWORD${PLAIN}"
    echo -e " UDP ：${YELLOW}$UDP${PLAIN}"
    echo -e " 日志：${YELLOW}$LOG_LEVEL${PLAIN}（$LOG_FILE，单文件上限 $LOG_MAX_SIZE，保留 $LOG_KEEP 份）"
    echo ""
    yellow "分享链接（$CLIENT_DIR/url.txt）："
    red "$(cat "$CLIENT_DIR/url.txt")"
    echo ""
    yellow "Mihomo / Clash Meta 配置（$CLIENT_DIR/mihomo.yaml）："
    cat "$CLIENT_DIR/mihomo.yaml"
    echo ""
    if [[ -x $CLIENT_BIN ]]; then
        yellow "本机测试客户端（SOCKS5 / HTTP 代理监听 127.0.0.1:1080）："
        echo "ss-zig-client -l 127.0.0.1:1080 -s '$(cat "$CLIENT_DIR/url.txt")'"
        echo ""
    fi
}

# ---------------- 主要功能 ----------------
install_sszig(){
    [[ -f $SERVICE_FILE ]] && red "ss-zig 已安装，请使用菜单管理" && return
    ensure_deps
    mkdir -p "$CONF_DIR" "$LOG_DIR"
    local v
    v=$(latest_version)
    [[ -z $v ]] && red "获取最新版本失败" && exit 1
    green "最新版本：$v"
    download_core "$v" || exit 1

    inst_method
    inst_port
    inst_pwd
    inst_udp
    inst_name
    inst_loglevel
    get_ip; SHARE_HOST=$ip
    save_conf

    write_runner
    write_service
    setup_log_limit
    open_firewall
    install_shortcut

    systemctl enable --now ss-zig >/dev/null 2>&1
    sleep 2
    if systemctl is-active --quiet ss-zig; then
        green "ss-zig 启动成功！以后输入 sszig 即可打开本菜单"
    else
        red "ss-zig 启动失败，最近日志："
        tail -n 20 "$LOG_FILE" 2>/dev/null
        exit 1
    fi
    showconf
}

uninstall_sszig(){
    read -rp "确定卸载 ss-zig？[y/N]: " y
    [[ $y != [yY] ]] && return
    systemctl disable --now ss-zig >/dev/null 2>&1
    rm -f "$SERVICE_FILE" "$LOGROTATE_FILE" "$CRON_FILE" "$SERVER_BIN" "$CLIENT_BIN" "$SHORTCUT"
    systemctl daemon-reload
    rm -rf "$CONF_DIR" "$LOG_DIR" "$CLIENT_DIR"
    green "ss-zig 已彻底卸载"
}

update_sszig(){
    [[ ! -f $SERVICE_FILE ]] && red "ss-zig 尚未安装" && return
    local v cur
    v=$(latest_version); cur=$(cat "$CONF_DIR/version" 2>/dev/null)
    [[ -z $v ]] && red "获取最新版本失败" && return
    if [[ $v == "$cur" ]]; then
        green "已是最新版本 $cur"; return
    fi
    green "当前 ${cur:-未知}，更新到 $v"
    systemctl stop ss-zig
    if download_core "$v"; then
        write_runner; write_service
        systemctl start ss-zig && green "更新完成并已重启"
    else
        systemctl start ss-zig
    fi
}

switch_sszig(){
    echo -e " ${GREEN}1.${PLAIN} 启动  ${GREEN}2.${PLAIN} 停止  ${GREEN}3.${PLAIN} 重启  ${GREEN}4.${PLAIN} 查看状态"
    read -rp "请输入选项 [1-4]: " s
    case $s in
        1) systemctl enable --now ss-zig && green "已启动" ;;
        2) systemctl stop ss-zig && green "已停止" ;;
        3) systemctl restart ss-zig && green "已重启" ;;
        4) systemctl status ss-zig --no-pager ;;
    esac
}

change_conf(){
    [[ ! -f $CONF_FILE ]] && red "ss-zig 尚未安装" && return
    load_conf
    echo -e " ${GREEN}1.${PLAIN} 修改端口"
    echo -e " ${GREEN}2.${PLAIN} 修改加密方法（会同时重设密码）"
    echo -e " ${GREEN}3.${PLAIN} 修改密码 / PSK"
    echo -e " ${GREEN}4.${PLAIN} 开关 UDP（当前：$UDP）"
    echo -e " ${GREEN}5.${PLAIN} 修改节点名称"
    echo -e " ${GREEN}6.${PLAIN} 修改日志级别"
    echo -e " ${GREEN}7.${PLAIN} 修改分享链接使用的 IP（当前：$SHARE_HOST）"
    read -rp "请输入选项 [1-7]: " a
    case $a in
        1) inst_port; open_firewall ;;
        2) inst_method; inst_pwd ;;
        3) inst_pwd ;;
        4) inst_udp ;;
        5) inst_name ;;
        6) inst_loglevel ;;
        7) read -rp "请输入 IP 或域名: " SHARE_HOST ;;
        *) return ;;
    esac
    save_conf
    systemctl restart ss-zig
    green "配置已更新并重启"
    showconf
}

view_log(){
    echo -e " ${GREEN}1.${PLAIN} 查看最近 50 行  ${GREEN}2.${PLAIN} 实时跟踪（Ctrl+C 退出）  ${GREEN}3.${PLAIN} 清空日志"
    read -rp "请输入选项 [1-3]: " g
    case $g in
        1) tail -n 50 "$LOG_FILE" 2>/dev/null ;;
        2) tail -f "$LOG_FILE" ;;
        3) : > "$LOG_FILE"; rm -f "$LOG_FILE".*; green "日志已清空" ;;
    esac
    echo -e "\n当前日志占用：$(du -sh "$LOG_DIR" 2>/dev/null | awk '{print $1}')"
}

install_shortcut(){
    local self
    self=$(readlink -f "$0")
    if [[ -f $self && $self != "$SHORTCUT" ]]; then
        install -m 755 "$self" "$SHORTCUT"
    else
        curl -fsSL "$SCRIPT_URL" -o "$SHORTCUT" && chmod 755 "$SHORTCUT"
    fi
}

status_line(){
    if [[ ! -f $SERVICE_FILE ]]; then
        echo -e "状态：${RED}未安装${PLAIN}"
    elif systemctl is-active --quiet ss-zig; then
        echo -e "状态：${GREEN}运行中${PLAIN}  版本：$(cat "$CONF_DIR/version" 2>/dev/null)"
    else
        echo -e "状态：${YELLOW}已安装，未运行${PLAIN}"
    fi
}

menu(){
    clear
    echo "#############################################################"
    echo -e "#             ${RED}Shadowsocks 一键安装管理脚本${PLAIN}                  #"
    echo -e "#  ${GREEN}内核${PLAIN}：github.com/qaz69s/ss-zig                           #"
    echo "#############################################################"
    status_line
    echo ""
    echo -e " ${GREEN}1.${PLAIN} 安装 ss-zig"
    echo -e " ${GREEN}2.${PLAIN} ${RED}卸载 ss-zig${PLAIN}"
    echo " -------------"
    echo -e " ${GREEN}3.${PLAIN} 启动 / 停止 / 重启"
    echo -e " ${GREEN}4.${PLAIN} 修改配置"
    echo -e " ${GREEN}5.${PLAIN} 显示配置和分享链接"
    echo -e " ${GREEN}6.${PLAIN} 查看 / 清空日志"
    echo " -------------"
    echo -e " ${GREEN}7.${PLAIN} 更新内核"
    echo -e " ${GREEN}0.${PLAIN} 退出"
    echo ""
    read -rp "请输入选项 [0-7]: " m
    case $m in
        1) install_sszig ;;
        2) uninstall_sszig ;;
        3) switch_sszig ;;
        4) change_conf ;;
        5) showconf ;;
        6) view_log ;;
        7) update_sszig ;;
        *) exit 0 ;;
    esac
}

case "$1" in
    install) install_sszig ;;
    uninstall) uninstall_sszig ;;
    update) update_sszig ;;
    show) showconf ;;
    log) view_log ;;
    *) menu ;;
esac
