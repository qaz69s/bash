#!/usr/bin/env bash
#
# tsubasa 服务端一键安装 / 管理脚本
# tsubasa-tun 出口（-gateway -streams -fec），内核 https://github.com/AFK-in-RL/tsubasa
# 分享链接可直接作为 dae 节点（tsubasa:// 原生出站），或粘贴到 yamabiko
# 支持: Debian / Ubuntu / CentOS / RHEL / Rocky / Alma / Fedora，x86_64 与 aarch64
# 注意: tsubasa 为 PolyForm Noncommercial 许可，仅限非商业用途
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

BIN_DIR="/usr/local/bin"
CONF_DIR="/etc/tsubasa"
LOG_DIR="/var/log/tsubasa"
SHORTCUT="$BIN_DIR/tsubasa"
SCRIPT_URL="https://raw.githubusercontent.com/qaz69s/bash/tsubasa/tsubasa.sh"
LINK_DIR="/root/tsubasa"

# 服务端
S_REPO="AFK-in-RL/tsubasa"
S_BIN="$BIN_DIR/tsubasa-tun"
S_CONF="$CONF_DIR/server.conf"
S_TOML="$CONF_DIR/exit.toml"
S_RUN="$CONF_DIR/run-server.sh"
S_SVC="tsubasa-server"
S_SERVICE_FILE="/etc/systemd/system/$S_SVC.service"
S_LOG="$LOG_DIR/server.log"

LOGROTATE_FILE="/etc/logrotate.d/tsubasa"
CRON_FILE="/etc/cron.d/tsubasa-logrotate"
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
    type -P tar >/dev/null || miss+=(tar)
    type -P openssl >/dev/null || miss+=(openssl)
    type -P sha256sum >/dev/null || miss+=(coreutils)
    type -P logrotate >/dev/null || miss+=(logrotate)
    type -P sysctl >/dev/null || miss+=(procps)
    type -P iptables >/dev/null || miss+=(iptables)
    type -P ss >/dev/null || { [[ $FAMILY == debian ]] && miss+=(iproute2) || miss+=(iproute); }
    if [[ $FAMILY == debian ]]; then type -P crontab >/dev/null || miss+=(cron); else type -P crontab >/dev/null || miss+=(cronie); fi
    if [[ ${#miss[@]} -gt 0 ]]; then
        yellow "正在安装依赖：${miss[*]}"
        $PKG_UPDATE >/dev/null 2>&1
        $PKG_INSTALL "${miss[@]}" >/dev/null 2>&1
    fi
    systemctl enable --now cron >/dev/null 2>&1 || systemctl enable --now crond >/dev/null 2>&1
    [[ -c /dev/net/tun ]] || { mkdir -p /dev/net; mknod /dev/net/tun c 10 200 2>/dev/null; chmod 600 /dev/net/tun 2>/dev/null; }
    [[ -c /dev/net/tun ]] || { red "缺少 /dev/net/tun，请在 VPS 面板开启 TUN"; exit 1; }
}

arch_name(){
    case "$(uname -m)" in
        x86_64|amd64) echo "amd64" ;;
        aarch64|arm64) echo "arm64" ;;
        *) red "不支持的 CPU 架构：$(uname -m)" && exit 1 ;;
    esac
}

latest_version(){
    local repo=$1 v
    v=$(curl -fsSL --max-time 10 "https://api.github.com/repos/$repo/releases/latest" | grep '"tag_name":' | sed -E 's/.*"([^"]+)".*/\1/')
    if [[ -z $v ]]; then
        v=$(curl -fsSIL --max-time 10 -o /dev/null -w '%{url_effective}' "https://github.com/$repo/releases/latest" | sed -E 's#.*/tag/##')
    fi
    [[ $v == v* ]] && echo "$v"
}

# download_core REPO NAME TAG BIN...
download_core(){
    local repo=$1 name=$2 tag=$3; shift 3
    local ver=${tag#v} tmp asset base
    asset="$name-$ver-linux-$(arch_name).tar.gz"
    base="https://github.com/$repo/releases/download/$tag"
    tmp=$(mktemp -d)
    green "正在下载 $name $tag ($asset) ..."
    if ! curl -fL --retry 3 -o "$tmp/$asset" "$base/$asset"; then
        rm -rf "$tmp"; red "下载失败"; return 1
    fi
    if curl -fsSL --retry 3 -o "$tmp/SUMS" "$base/SHA256SUMS-$ver"; then
        (cd "$tmp" && grep " \*\?$asset\$" SUMS | sha256sum -c --status) || { rm -rf "$tmp"; red "SHA256 校验失败"; return 1; }
        green "SHA256 校验通过"
    else
        yellow "未取到校验文件，跳过校验"
    fi
    tar xzf "$tmp/$asset" -C "$tmp" || { rm -rf "$tmp"; red "解压失败"; return 1; }
    local b
    for b in "$@"; do
        install -m 755 "$tmp/$name-$ver-linux-$(arch_name)/$b" "$BIN_DIR/$b" || { rm -rf "$tmp"; red "安装 $b 失败"; return 1; }
    done
    rm -rf "$tmp"
    mkdir -p "$CONF_DIR"
    echo "$tag" > "$CONF_DIR/$name.version"
}

# ---------------- 工具函数 ----------------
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

# 本机是否有可用的公网 IPv6（有默认路由且有全局地址）
has_ipv6(){ ip -6 addr show scope global 2>/dev/null | grep -v -E 'inet6 f[cd]' | grep -q inet6; }
get_ip6(){
    ip6=$(curl -6 -fsS --max-time 5 https://api6.ipify.org 2>/dev/null | tr -d '[:space:]')
    [[ $ip6 == *:* ]] && return
    ip6=$(ip -6 addr show scope global 2>/dev/null | awk '/inet6/ && !/temporary|deprecated|tentative/ {print $2}' | cut -d/ -f1 | grep -viE '^(fd|fc)' | head -n1)
}

udp_in_use(){ ss -ulnH 2>/dev/null | awk '{print $4}' | grep -Eq "[:.]$1\$"; }

setup_log_limit(){
    mkdir -p "$LOG_DIR"
    cat > "$LOGROTATE_FILE" <<EOF
$LOG_DIR/*.log {
    size $LOG_MAX_SIZE
    rotate $LOG_KEEP
    compress
    missingok
    notifempty
    copytruncate
}
EOF
    echo "*/10 * * * * root $(type -P logrotate || echo /usr/sbin/logrotate) $LOGROTATE_FILE >/dev/null 2>&1" > "$CRON_FILE"
    chmod 644 "$CRON_FILE"
}

# open_port PROTO PORT_OR_RANGE(a-b)
open_port(){
    local proto=$1 p=$2
    if systemctl is-active --quiet firewalld; then
        firewall-cmd --permanent --add-port="$p/$proto" >/dev/null 2>&1 && firewall-cmd --reload >/dev/null 2>&1
    elif type -P ufw >/dev/null && ufw status 2>/dev/null | grep -q "Status: active"; then
        ufw allow "${p/-/:}/$proto" >/dev/null 2>&1
    fi
}

# write_unit NAME DESC RUNFILE
write_unit(){
    cat > "/etc/systemd/system/$1.service" <<EOF
[Unit]
Description=$2
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
ExecStart=/bin/bash $3
Restart=on-failure
RestartSec=5
KillSignal=SIGTERM
TimeoutStopSec=20
LimitNOFILE=1048576

[Install]
WantedBy=multi-user.target
EOF
    systemctl daemon-reload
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

start_and_check(){ # SVC LOG
    systemctl enable "$1" >/dev/null 2>&1
    systemctl restart "$1" >/dev/null 2>&1
    sleep 3
    if systemctl is-active --quiet "$1"; then return 0; fi
    red "$1 启动失败，最近日志："
    tail -n 20 "$2" 2>/dev/null
    return 1
}

ask_pwd(){
    read -rp "密码（回车随机）: " PASSWORD
    [[ -z $PASSWORD ]] && PASSWORD=$(openssl rand -base64 33 | tr -dc 'A-Za-z0-9' | head -c 24)
    yellow "密码：$PASSWORD"
}

# ================= 服务端 =================
# shellcheck source=/dev/null
s_load(){ [[ -f $S_CONF ]] && source "$S_CONF"; }
s_save(){
    mkdir -p "$CONF_DIR"
    {
        echo "# tsubasa 服务端配置（由脚本生成，可用菜单修改）"
        printf 'PORT=%q\n' "$PORT"
        printf 'PORT_END=%q\n' "$PORT_END"
        printf 'PASSWORD=%q\n' "$PASSWORD"
        printf 'OBFS=%q\n' "$OBFS"
        printf 'MAX_RATE=%q\n' "$MAX_RATE"
        printf 'NODE_NAME=%q\n' "$NODE_NAME"
        printf 'SHARE_HOST=%q\n' "$SHARE_HOST"
        printf 'SHARE_HOST6=%q\n' "$SHARE_HOST6"
        printf 'IPV6=%q\n' "$IPV6"
    } > "$S_CONF"
    chmod 600 "$S_CONF"
}

s_listen(){ [[ -n $PORT_END ]] && echo ":$PORT-$PORT_END" || echo ":$PORT"; }

s_write(){
    {
        echo "# 由 tsubasa.sh 生成；修改请用菜单。密码在 $S_CONF，经环境变量传入"
        echo "mode     = \"server\""
        echo "listen   = \"$(s_listen)\""
        echo "tun      = \"tsubasa0\""
        if [[ $IPV6 == true ]]; then echo "tun-addr = \"10.9.0.1/24,fd09::1/64\""; else echo "tun-addr = \"10.9.0.1/24\""; fi
        echo "gateway  = true"
        echo "streams  = true"
        echo "fec      = true"
        echo "obfs     = $OBFS"
        echo "multi    = true"
        [[ -n $MAX_RATE ]] && echo "max-rate = \"$MAX_RATE\""
    } > "$S_TOML"
    chmod 600 "$S_TOML"
    cat > "$S_RUN" <<EOF
#!/usr/bin/env bash
source $S_CONF
export TSUBASA_PASSWORD="\$PASSWORD"
mkdir -p $LOG_DIR
[[ -f $S_LOG && \$(stat -c %s $S_LOG) -gt 52428800 ]] && : > $S_LOG
exec $S_BIN -config $S_TOML >> $S_LOG 2>&1
EOF
    chmod 700 "$S_RUN"
}

s_ask_port(){
    while :; do
        read -rp "UDP 端口（回车随机，可填端口段 a-b）: " p
        [[ -z $p ]] && p=$(shuf -i 20000-60000 -n 1)
        PORT_END=""
        if [[ $p =~ ^([0-9]+)-([0-9]+)$ ]]; then
            PORT=${BASH_REMATCH[1]}; PORT_END=${BASH_REMATCH[2]}
            if (( PORT < 1 || PORT_END > 65535 || PORT_END <= PORT || PORT_END - PORT > 63 )); then
                yellow "端口段无效"; continue
            fi
        elif [[ $p =~ ^[0-9]+$ ]] && (( p >= 1 && p <= 65535 )); then
            PORT=$p
        else
            yellow "端口无效"; continue
        fi
        local q busy=""
        for ((q = PORT; q <= ${PORT_END:-$PORT}; q++)); do udp_in_use "$q" && busy=$q && break; done
        [[ -n $busy ]] && { yellow "端口 $busy 已占用"; continue; }
        break
    done
    yellow "端口：$(s_listen | tr -d :)"
}

s_ask_obfs(){
    read -rp "开启混淆？[Y/n]: " o
    [[ $o == [nN] ]] && OBFS=false || OBFS=true
    yellow "混淆：$OBFS"
}

s_ask_rate(){
    read -rp "带宽上限（如 100M，回车不限）: " MAX_RATE
    [[ -n $MAX_RATE && ! $MAX_RATE =~ ^[0-9]+[kKmMgG]?$ ]] && { yellow "格式无效，不限"; MAX_RATE=""; }
    yellow "带宽上限：${MAX_RATE:-不限}"
}

s_ask_ipv6(){
    local d=n
    has_ipv6 && d=y
    read -rp "开启 IPv6（本机$([[ $d == y ]] && echo 有 || echo 无) IPv6）？[$([[ $d == y ]] && echo Y/n || echo y/N)]: " v
    [[ -z $v ]] && v=$d
    [[ $v == [yY] ]] && IPV6=true || IPV6=false
    yellow "IPv6：$IPV6"
}

s_ask_name(){
    read -rp "节点名称（回车默认 tsubasa）: " NODE_NAME
    [[ -z $NODE_NAME ]] && NODE_NAME="tsubasa"
}

# s_link [HOST]：ipv6=1 表示服务端隧道内有 IPv6；dae 与 yamabiko 都会忽略它，FEC 两边默认开启
s_link(){
    local host q=() qs=""
    host=$(bracket_host "${1:-$SHARE_HOST}")
    [[ $OBFS == true ]] && q+=("obfs=tls")
    [[ $IPV6 == true ]] && q+=("ipv6=1")
    (( ${#q[@]} )) && qs="?$(IFS='&'; echo "${q[*]}")"
    echo "tsubasa://$(urlencode "$PASSWORD")@$host:$PORT$qs#$(urlencode "$NODE_NAME")"
}

s_show(){
    [[ ! -f $S_CONF ]] && red "服务端尚未安装" && return
    s_load
    [[ -z $SHARE_HOST ]] && { get_ip; SHARE_HOST=$ip; s_save; }
    if [[ -z $SHARE_HOST6 ]] && has_ipv6; then get_ip6; [[ -n $ip6 && $ip6 != "$SHARE_HOST" ]] && { SHARE_HOST6=$ip6; s_save; }; fi
    mkdir -p "$LINK_DIR"
    s_link > "$LINK_DIR/url.txt"
    [[ -n $SHARE_HOST6 && $SHARE_HOST6 != "$SHARE_HOST" ]] && s_link "$SHARE_HOST6" >> "$LINK_DIR/url.txt"
    echo ""
    green "========== tsubasa 服务端 =========="
    echo -e " 端口：${YELLOW}UDP $(s_listen | tr -d :)${PLAIN}"
    echo -e " 密码：${YELLOW}$PASSWORD${PLAIN}"
    echo -e " 混淆：${YELLOW}$OBFS${PLAIN}  IPv6：${YELLOW}$IPV6${PLAIN}  限速：${YELLOW}${MAX_RATE:-无}${PLAIN}"
    echo ""
    yellow "分享链接（IPv4）："
    red "$(sed -n 1p "$LINK_DIR/url.txt")"
    if [[ -n $SHARE_HOST6 && $SHARE_HOST6 != "$SHARE_HOST" ]]; then
        yellow "分享链接（IPv6）："
        red "$(sed -n 2p "$LINK_DIR/url.txt")"
    fi
    echo ""
    yellow "链接已保存到 $LINK_DIR/url.txt，可直接作为 dae 节点或粘贴到 yamabiko"
    yellow "记得在云服务商安全组放行 UDP $(s_listen | tr -d :)"
    echo ""
}

s_install(){
    [[ -f $S_SERVICE_FILE ]] && red "服务端已安装" && return
    ensure_deps
    local v; v=$(latest_version "$S_REPO")
    [[ -z $v ]] && red "获取最新版本失败" && exit 1
    green "最新版本：$v"
    download_core "$S_REPO" tsubasa "$v" tsubasa-tun || exit 1
    s_ask_port; ask_pwd; s_ask_obfs; s_ask_rate; s_ask_ipv6; s_ask_name
    get_ip; SHARE_HOST=$ip; SHARE_HOST6=""
    has_ipv6 && { get_ip6; [[ $ip6 != "$SHARE_HOST" ]] && SHARE_HOST6=$ip6; }
    s_save; s_write
    write_unit "$S_SVC" "tsubasa exit server (tsubasa-tun)" "$S_RUN"
    setup_log_limit
    open_port udp "$(s_listen | tr -d :)"
    install_shortcut
    if start_and_check "$S_SVC" "$S_LOG"; then
        green "服务端已启动，输入 tsubasa 打开菜单"
        s_show
    fi
}

s_uninstall(){
    read -rp "确定卸载服务端？[y/N]: " y
    [[ $y != [yY] ]] && return 1
    systemctl disable --now "$S_SVC" >/dev/null 2>&1
    rm -f "$S_SERVICE_FILE" "$S_BIN" "$S_CONF" "$S_TOML" "$S_RUN" "$S_LOG"* "$CONF_DIR/tsubasa.version"
    rm -f "$LINK_DIR/url.txt" "$LINK_DIR/yamabiko.toml"; rmdir "$LINK_DIR" 2>/dev/null
    systemctl daemon-reload
    green "服务端已卸载"
}

s_change(){
    [[ ! -f $S_CONF ]] && red "服务端尚未安装" && return
    s_load
    echo -e " ${GREEN}1.${PLAIN} 修改端口  ${GREEN}2.${PLAIN} 修改密码  ${GREEN}3.${PLAIN} 开关混淆  ${GREEN}4.${PLAIN} 带宽上限"
    echo -e " ${GREEN}5.${PLAIN} 节点名称  ${GREEN}6.${PLAIN} 链接地址  ${GREEN}7.${PLAIN} IPv6"
    read -rp "请输入选项 [1-7]: " a
    case $a in
        1) systemctl stop "$S_SVC"; s_ask_port; open_port udp "$(s_listen | tr -d :)" ;;
        2) ask_pwd ;;
        3) s_ask_obfs ;;
        4) s_ask_rate ;;
        5) s_ask_name ;;
        6) read -rp "IPv4 地址或域名（当前 $SHARE_HOST）: " h; [[ -n $h ]] && SHARE_HOST=$h
           read -rp "IPv6 地址（当前 ${SHARE_HOST6:-无}，填 - 清空）: " h; if [[ $h == - ]]; then SHARE_HOST6=""; elif [[ -n $h ]]; then SHARE_HOST6=$h; fi ;;
        7) s_ask_ipv6 ;;
        *) return ;;
    esac
    s_save; s_write
    start_and_check "$S_SVC" "$S_LOG" && green "配置已更新并重启" && s_show
}

# ================= 通用 =================
switch_svc(){
    [[ ! -f $S_SERVICE_FILE ]] && red "服务端尚未安装" && return
    echo -e " ${GREEN}1.${PLAIN} 启动  ${GREEN}2.${PLAIN} 停止  ${GREEN}3.${PLAIN} 重启  ${GREEN}4.${PLAIN} 查看状态"
    read -rp "请输入选项 [1-4]: " s
    case $s in
        1) systemctl enable --now "$S_SVC" && green "已启动" ;;
        2) systemctl stop "$S_SVC" && green "已停止" ;;
        3) systemctl restart "$S_SVC" && green "已重启" ;;
        4) systemctl status "$S_SVC" --no-pager ;;
    esac
}

view_log(){
    [[ ! -f $S_SERVICE_FILE ]] && red "服务端尚未安装" && return
    echo -e " ${GREEN}1.${PLAIN} 最近 50 行  ${GREEN}2.${PLAIN} 实时  ${GREEN}3.${PLAIN} 清空"
    read -rp "请输入选项 [1-3]: " g
    case $g in
        1) tail -n 50 "$S_LOG" 2>/dev/null ;;
        2) tail -f "$S_LOG" ;;
        3) : > "$S_LOG"; rm -f "$S_LOG".*; green "日志已清空" ;;
    esac
    echo -e "\n日志占用：$(du -sh "$LOG_DIR" 2>/dev/null | awk '{print $1}')"
}

update_core(){
    [[ ! -f $S_SERVICE_FILE ]] && red "服务端尚未安装" && return
    local v cur
    v=$(latest_version "$S_REPO"); cur=$(cat "$CONF_DIR/tsubasa.version" 2>/dev/null)
    [[ -z $v ]] && red "获取最新版本失败" && return
    [[ $v == "$cur" ]] && green "已是最新版本 $cur" && return
    green "当前 ${cur:-未知}，更新到 $v"
    systemctl stop "$S_SVC"
    download_core "$S_REPO" tsubasa "$v" tsubasa-tun && systemctl start "$S_SVC" && green "已更新并重启"
}

uninstall(){
    [[ ! -f $S_SERVICE_FILE ]] && red "服务端尚未安装" && return
    s_uninstall || return
    rm -f "$LOGROTATE_FILE" "$CRON_FILE" "$SHORTCUT"
    rm -rf "$LOG_DIR"
    rmdir "$CONF_DIR" 2>/dev/null
}

status_line(){
    local ver
    ver=$(cat "$CONF_DIR/tsubasa.version" 2>/dev/null)
    if [[ ! -f $S_SERVICE_FILE ]]; then echo -e "服务端：${RED}未安装${PLAIN}"
    elif systemctl is-active --quiet "$S_SVC"; then echo -e "服务端：${GREEN}运行中${PLAIN}  版本：$ver"
    else echo -e "服务端：${YELLOW}已安装，未运行${PLAIN}"; fi
}

menu(){
    clear
    echo "#############################################################"
    echo -e "#              ${RED}tsubasa 服务端一键安装管理脚本${PLAIN}               #"
    echo -e "#  ${GREEN}内核${PLAIN}：github.com/AFK-in-RL/tsubasa                     #"
    echo "#############################################################"
    status_line
    echo ""
    echo -e " ${GREEN}1.${PLAIN} 安装服务端"
    echo -e " ${GREEN}2.${PLAIN} ${RED}卸载服务端${PLAIN}"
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
        1) s_install ;;
        2) uninstall ;;
        3) switch_svc ;;
        4) s_change ;;
        5) s_show ;;
        6) view_log ;;
        7) update_core ;;
        *) exit 0 ;;
    esac
}

case "$1" in
    install|server) s_install ;;
    uninstall) uninstall ;;
    update) update_core ;;
    show) s_show ;;
    log) view_log ;;
    *) menu ;;
esac
