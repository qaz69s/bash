#!/usr/bin/env bash
#
# tsubasa 一键安装 / 管理脚本（服务端 + 客户端）
# 服务端：tsubasa-tun 出口（-gateway -streams -fec），内核 https://github.com/AFK-in-RL/tsubasa
# 客户端：yamabiko（局域网代理 或 旁路由），内核 https://github.com/AFK-in-RL/yamabiko
# 支持: Debian / Ubuntu / CentOS / RHEL / Rocky / Alma / Fedora，x86_64 与 aarch64
# 注意: tsubasa / yamabiko 为 PolyForm Noncommercial 许可，仅限非商业用途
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
CLIENT_OUT="/root/tsubasa"

# 服务端
S_REPO="AFK-in-RL/tsubasa"
S_BIN="$BIN_DIR/tsubasa-tun"
S_CONF="$CONF_DIR/server.conf"
S_TOML="$CONF_DIR/exit.toml"
S_RUN="$CONF_DIR/run-server.sh"
S_SVC="tsubasa-server"
S_SERVICE_FILE="/etc/systemd/system/$S_SVC.service"
S_LOG="$LOG_DIR/server.log"

# 客户端
C_REPO="AFK-in-RL/yamabiko"
C_BIN="$BIN_DIR/yamabiko"
C_CONF="$CONF_DIR/client.conf"
C_TOML="$CONF_DIR/yamabiko.toml"
C_RUN="$CONF_DIR/run-client.sh"
C_SVC="yamabiko"
C_SERVICE_FILE="/etc/systemd/system/$C_SVC.service"
C_LOG="$LOG_DIR/client.log"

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
    [[ -c /dev/net/tun ]] || { red "本机没有 /dev/net/tun（OpenVZ/LXC 需在面板开启 TUN）"; exit 1; }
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

# download_core REPO NAME(tsubasa|yamabiko) TAG BIN...
download_core(){
    local repo=$1 name=$2 tag=$3; shift 3
    local ver=${tag#v} tmp asset base
    asset="$name-$ver-linux-$(arch_name).tar.gz"
    base="https://github.com/$repo/releases/download/$tag"
    tmp=$(mktemp -d)
    green "正在下载 $name $tag ($asset) ..."
    if ! curl -fL --retry 3 -o "$tmp/$asset" "$base/$asset"; then
        rm -rf "$tmp"; red "下载失败，请检查本机能否访问 GitHub"; return 1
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
urldecode(){ local s="${1//+/ }"; printf '%b' "${s//%/\\x}"; }
bracket_host(){ [[ $1 == *:* ]] && echo "[$1]" || echo "$1"; }
toml_str(){ local s=${1//\\/\\\\}; s=${s//\"/\\\"}; echo "\"$s\""; }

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
has_ipv6(){ ip -6 route show default 2>/dev/null | grep -q . && ip -6 addr show scope global 2>/dev/null | grep -q inet6; }
get_ip6(){ ip6=$(curl -6 -fsS --max-time 5 https://api6.ipify.org 2>/dev/null | tr -d '[:space:]'); [[ $ip6 == *:* ]] || ip6=""; }

udp_in_use(){ ss -ulnH 2>/dev/null | awk '{print $4}' | grep -Eq "[:.]$1\$"; }
tcp_in_use(){ ss -tlnH 2>/dev/null | awk '{print $4}' | grep -Eq "[:.]$1\$"; }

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
    read -rp "请设置密码（回车随机）: " PASSWORD
    [[ -z $PASSWORD ]] && PASSWORD=$(openssl rand -base64 33 | tr -dc 'A-Za-z0-9' | head -c 24)
    yellow "密码：$PASSWORD"
}

# ================= 服务端 =================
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
        read -rp "请设置 UDP 端口 [1-65535]（回车随机；填 a-b 为端口段，最多 64 个）: " p
        [[ -z $p ]] && p=$(shuf -i 20000-60000 -n 1)
        PORT_END=""
        if [[ $p =~ ^([0-9]+)-([0-9]+)$ ]]; then
            PORT=${BASH_REMATCH[1]}; PORT_END=${BASH_REMATCH[2]}
            if (( PORT < 1 || PORT_END > 65535 || PORT_END <= PORT || PORT_END - PORT > 63 )); then
                yellow "端口段无效，请重新输入"; continue
            fi
        elif [[ $p =~ ^[0-9]+$ ]] && (( p >= 1 && p <= 65535 )); then
            PORT=$p
        else
            yellow "端口无效，请重新输入"; continue
        fi
        local q busy=""
        for ((q = PORT; q <= ${PORT_END:-$PORT}; q++)); do udp_in_use "$q" && busy=$q && break; done
        [[ -n $busy ]] && { yellow "UDP 端口 $busy 已被占用，请换一个"; continue; }
        break
    done
    yellow "端口：$(s_listen | tr -d :)"
}

s_ask_obfs(){
    read -rp "开启混淆 obfs（去掉固定特征）？[Y/n]: " o
    [[ $o == [nN] ]] && OBFS=false || OBFS=true
    yellow "混淆：$OBFS"
}

s_ask_rate(){
    read -rp "VPS 端口带宽上限（如 100M、1G，回车不限）: " MAX_RATE
    [[ -n $MAX_RATE && ! $MAX_RATE =~ ^[0-9]+[kKmMgG]?$ ]] && { yellow "格式无效，已设为不限"; MAX_RATE=""; }
    yellow "带宽上限：${MAX_RATE:-不限}"
}

s_ask_ipv6(){
    local d=n
    if has_ipv6; then d=y; green "检测到本机有公网 IPv6"; else yellow "未检测到本机公网 IPv6"; fi
    read -rp "隧道内转发 IPv6（客户端可访问 IPv6 网站）？[$([[ $d == y ]] && echo Y/n || echo y/N)]: " v
    [[ -z $v ]] && v=$d
    [[ $v == [yY] ]] && IPV6=true || IPV6=false
    [[ $IPV6 == true ]] && ! has_ipv6 && yellow "本机没有 IPv6 出口，客户端的 IPv6 流量会无法访问"
    yellow "隧道 IPv6：$IPV6"
}

s_ask_name(){
    read -rp "请设置节点名称（回车默认 tsubasa）: " NODE_NAME
    [[ -z $NODE_NAME ]] && NODE_NAME="tsubasa"
}

# s_link [HOST]：ipv6=1 是本脚本自用参数（告诉客户端服务端隧道内有 IPv6），yamabiko 会忽略它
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
    mkdir -p "$CLIENT_OUT"
    s_link > "$CLIENT_OUT/url.txt"
    [[ -n $SHARE_HOST6 && $SHARE_HOST6 != "$SHARE_HOST" ]] && s_link "$SHARE_HOST6" >> "$CLIENT_OUT/url.txt"
    cat > "$CLIENT_OUT/yamabiko.toml" <<EOF
# 客户端 yamabiko 配置示例（客户端也可直接用本脚本「安装客户端」粘贴链接）
password = $(toml_str "$PASSWORD")
exits    = ["vps=$(bracket_host "$SHARE_HOST"):$PORT"]
tun-addr = "10.9.0.2/24$([[ $IPV6 == true ]] && echo ',fd09::2/64')"      # 每台客户端不同：.2、.3 ...
# socks-listen = "0.0.0.0:1080"  # 不要网卡、只做代理时，打开这行

[fec]
enabled = true

[obfs]
enabled = $OBFS

[streams]
tcp = true

[route]
ipv6 = "$([[ $IPV6 == true ]] && echo tunnel || echo block)"
EOF
    echo ""
    green "========== tsubasa 服务端 =========="
    echo -e " 端口：${YELLOW}UDP $(s_listen | tr -d :)${PLAIN}"
    echo -e " 密码：${YELLOW}$PASSWORD${PLAIN}"
    echo -e " 混淆：${YELLOW}$OBFS${PLAIN}    纠错：${YELLOW}开${PLAIN}    streams：${YELLOW}开${PLAIN}    多客户端：${YELLOW}开${PLAIN}"
    echo -e " 带宽上限：${YELLOW}${MAX_RATE:-不限}${PLAIN}"
    echo -e " 隧道网段：${YELLOW}10.9.0.0/24$([[ $IPV6 == true ]] && echo ' + fd09::/64')${PLAIN}（服务端 .1，每台客户端用不同地址 .2 .3 ...）"
    echo -e " 隧道 IPv6：${YELLOW}$IPV6${PLAIN}"
    echo -e " 日志：${YELLOW}$S_LOG${PLAIN}"
    echo ""
    yellow "分享链接（$CLIENT_OUT/url.txt，yamabiko / TsuXray 可导入；有两条时第二条为 IPv6 地址）："
    red "$(cat "$CLIENT_OUT/url.txt")"
    echo ""
    yellow "yamabiko 配置（$CLIENT_OUT/yamabiko.toml）："
    cat "$CLIENT_OUT/yamabiko.toml"
    echo ""
}

s_install(){
    [[ -f $S_SERVICE_FILE ]] && red "服务端已安装，请使用菜单管理" && return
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
        green "服务端启动成功！以后输入 tsubasa 即可打开本菜单"
        s_show
    fi
}

s_uninstall(){
    read -rp "确定卸载服务端？[y/N]: " y
    [[ $y != [yY] ]] && return
    systemctl disable --now "$S_SVC" >/dev/null 2>&1
    rm -f "$S_SERVICE_FILE" "$S_BIN" "$S_CONF" "$S_TOML" "$S_RUN" "$S_LOG"* "$CONF_DIR/tsubasa.version"
    rm -f "$CLIENT_OUT/url.txt" "$CLIENT_OUT/yamabiko.toml"; rmdir "$CLIENT_OUT" 2>/dev/null
    systemctl daemon-reload
    green "服务端已卸载"
}

s_change(){
    [[ ! -f $S_CONF ]] && red "服务端尚未安装" && return
    s_load
    echo -e " ${GREEN}1.${PLAIN} 修改端口  ${GREEN}2.${PLAIN} 修改密码  ${GREEN}3.${PLAIN} 开关混淆  ${GREEN}4.${PLAIN} 带宽上限"
    echo -e " ${GREEN}5.${PLAIN} 节点名称  ${GREEN}6.${PLAIN} 分享链接用的 IP / 域名（当前：$SHARE_HOST）  ${GREEN}7.${PLAIN} 隧道 IPv6（当前：$IPV6）"
    read -rp "请输入选项 [1-7]: " a
    case $a in
        1) systemctl stop "$S_SVC"; s_ask_port; open_port udp "$(s_listen | tr -d :)" ;;
        2) ask_pwd ;;
        3) s_ask_obfs ;;
        4) s_ask_rate ;;
        5) s_ask_name ;;
        6) read -rp "请输入 IP 或域名: " SHARE_HOST ;;
        7) s_ask_ipv6; yellow "改了 IPv6 后，客户端也要在菜单里同步修改（或重新导入链接）" ;;
        *) return ;;
    esac
    s_save; s_write
    start_and_check "$S_SVC" "$S_LOG" && green "配置已更新并重启" && s_show
}

# ================= 客户端 =================
c_load(){ [[ -f $C_CONF ]] && source "$C_CONF"; }
c_save(){
    mkdir -p "$CONF_DIR"
    {
        echo "# yamabiko 客户端配置（由脚本生成，可用菜单修改）"
        printf 'SERVER=%q\n' "$SERVER"
        printf 'PASSWORD=%q\n' "$PASSWORD"
        printf 'OBFS=%q\n' "$OBFS"
        printf 'MODE=%q\n' "$MODE"
        printf 'TUN_ADDR=%q\n' "$TUN_ADDR"
        printf 'SOCKS_PORT=%q\n' "$SOCKS_PORT"
        printf 'DOMESTIC=%q\n' "$DOMESTIC"
        printf 'IPV6=%q\n' "$IPV6"
    } > "$C_CONF"
    chmod 600 "$C_CONF"
}

c_write(){
    local keys=""
    # 保留 yamabiko -new-key 写入的设备密钥
    [[ -f $C_TOML ]] && keys=$(awk '/^\[socks-keys\]/{f=1} /^\[/&&!/^\[socks-keys\]/{f=0} f' "$C_TOML")
    {
        echo "# 由 tsubasa.sh 生成；修改请用菜单。密码在 $C_CONF，经环境变量传入"
        echo "exits    = [\"vps=$SERVER\"]"
        local n=${TUN_ADDR#10.9.0.}; n=${n%%/*}
        if [[ $IPV6 == true ]]; then echo "tun-addr = \"$TUN_ADDR,fd09::$n/64\""; else echo "tun-addr = \"$TUN_ADDR\""; fi
        [[ $MODE == proxy ]] && echo "socks-listen = \"0.0.0.0:$SOCKS_PORT\""
        echo "control  = \"127.0.0.1:9301\""
        echo ""
        echo "[fec]"
        echo "enabled = true"
        echo ""
        echo "[obfs]"
        echo "enabled = $OBFS"
        echo "prefix  = \"tls\""
        echo ""
        echo "[streams]"
        echo "tcp = true"
        echo ""
        echo "[route]"
        echo "domestic = \"$DOMESTIC\""
        echo "ipv6     = \"$([[ $IPV6 == true ]] && echo tunnel || echo block)\""
        if [[ $MODE == gateway ]]; then
            echo ""
            echo "[gateway]"
            echo "enabled = true"
        fi
        if [[ -n $keys ]]; then echo ""; echo "$keys"; fi
    } > "$C_TOML"
    chmod 600 "$C_TOML"
    cat > "$C_RUN" <<EOF
#!/usr/bin/env bash
source $C_CONF
export TSUBASA_PASSWORD="\$PASSWORD"
mkdir -p $LOG_DIR
[[ -f $C_LOG && \$(stat -c %s $C_LOG) -gt 52428800 ]] && : > $C_LOG
exec $C_BIN -config $C_TOML >> $C_LOG 2>&1
EOF
    chmod 700 "$C_RUN"
}

# 解析 tsubasa://PASSWORD@host:port?obfs=tls#name
c_parse_link(){
    local l=$1 rest q
    [[ $l != tsubasa://* ]] && return 1
    rest=${l#tsubasa://}; rest=${rest%%#*}
    q=""; [[ $rest == *\?* ]] && q=${rest#*\?}; rest=${rest%%\?*}
    [[ $rest != *@* ]] && return 1
    PASSWORD=$(urldecode "${rest%@*}")
    SERVER=${rest##*@}; SERVER=${SERVER%/}
    [[ $SERVER =~ :[0-9]+$ ]] || return 1
    OBFS=false; IPV6=false
    [[ $q =~ (^|&)obfs=tls ]] && OBFS=true
    [[ $q =~ (^|&)ipv6=1 ]] && IPV6=true
    [[ $q =~ (^|&)transport=([a-z-]+) && ${BASH_REMATCH[2]} != udp ]] && yellow "提示：链接里的 transport=${BASH_REMATCH[2]} 本脚本未使用，按 UDP 连接"
    return 0
}

c_ask_server(){
    echo -e " ${GREEN}1.${PLAIN} 粘贴服务端的 tsubasa:// 分享链接${YELLOW}（默认）${PLAIN}"
    echo -e " ${GREEN}2.${PLAIN} 手动输入地址、端口、密码"
    read -rp "请输入选项 [1-2]: " c
    if [[ $c == 2 ]]; then
        local h p
        read -rp "服务端 IP 或域名: " h; [[ -z $h ]] && red "未输入地址" && exit 1
        read -rp "服务端 UDP 端口（端口段填第一个）: " p; [[ ! $p =~ ^[0-9]+$ ]] && red "端口无效" && exit 1
        SERVER="$(bracket_host "$h"):$p"
        read -rp "密码: " PASSWORD; [[ -z $PASSWORD ]] && red "未输入密码" && exit 1
        read -rp "服务端开了混淆 obfs 吗？[Y/n]: " o; [[ $o == [nN] ]] && OBFS=false || OBFS=true
        read -rp "服务端开了隧道 IPv6 吗？[y/N]: " o; [[ $o == [yY] ]] && IPV6=true || IPV6=false
    else
        local link
        read -rp "粘贴链接: " link
        c_parse_link "$link" || { red "链接格式不对，应为 tsubasa://密码@地址:端口?obfs=tls#名称"; exit 1; }
    fi
    yellow "服务端：$SERVER    混淆：$OBFS    隧道 IPv6：$IPV6"
}

c_ask_mode(){
    green "请选择客户端模式："
    echo -e " ${GREEN}1.${PLAIN} 局域网代理：SOCKS5 + HTTP，手机/电脑填代理即可${YELLOW}（默认）${PLAIN}"
    echo -e " ${GREEN}2.${PLAIN} 旁路由：虚拟网卡，电视/游戏机把网关和 DNS 指向本机"
    read -rp "请输入选项 [1-2]: " m
    if [[ $m == 2 ]]; then MODE=gateway; SOCKS_PORT=""; else MODE=proxy; fi
    if [[ $MODE == proxy ]]; then
        while :; do
            read -rp "代理端口（回车默认 1080）: " SOCKS_PORT
            [[ -z $SOCKS_PORT ]] && SOCKS_PORT=1080
            [[ $SOCKS_PORT =~ ^[0-9]+$ ]] && (( SOCKS_PORT >= 1 && SOCKS_PORT <= 65535 )) || { yellow "端口无效"; continue; }
            tcp_in_use "$SOCKS_PORT" && { yellow "端口 $SOCKS_PORT 已被占用"; continue; }
            break
        done
    fi
    yellow "模式：$([[ $MODE == proxy ]] && echo "局域网代理（端口 $SOCKS_PORT）" || echo 旁路由)"
}

c_ask_addr(){
    local n
    read -rp "本客户端的隧道地址 10.9.0.X，X 填 2-254，每台客户端不同（回车默认 2）: " n
    [[ -z $n ]] && n=2
    [[ $n =~ ^[0-9]+$ ]] && (( n >= 2 && n <= 254 )) || { yellow "无效，用 2"; n=2; }
    TUN_ADDR="10.9.0.$n/24"
    yellow "隧道地址：$TUN_ADDR"
}

c_ask_ipv6(){
    read -rp "IPv6 走隧道？（服务端需开启隧道 IPv6；否则本机 IPv6 在隧道开着时被拦截）[$([[ $IPV6 == true ]] && echo Y/n || echo y/N)]: " v
    [[ $v == [yY] ]] && IPV6=true
    [[ $v == [nN] ]] && IPV6=false
    yellow "IPv6：$([[ $IPV6 == true ]] && echo 走隧道 || echo 拦截)"
}

c_ask_domestic(){
    read -rp "直连的国家代码（cn=国内直连，none=全部走隧道，回车默认 cn）: " DOMESTIC
    [[ -z $DOMESTIC ]] && DOMESTIC=cn
    DOMESTIC=$(echo "$DOMESTIC" | tr '[:upper:]' '[:lower:]')
    [[ $DOMESTIC == none || $DOMESTIC =~ ^[a-z]{2}$ ]] || DOMESTIC=cn
    yellow "直连：$DOMESTIC"
}

c_lan_ips(){ ip -4 -o addr show scope global 2>/dev/null | awk '{print $4}' | cut -d/ -f1 | grep -E '^(10\.|172\.(1[6-9]|2[0-9]|3[01])\.|192\.168\.)' | grep -v '^10\.9\.0\.'; }

# 生成局域网代理的 socks5 分享链接和 mihomo 配置（每个设备密钥一条；没有密钥则不带认证）
c_gen_share(){
    load_lan_ip(){ LAN_IP=$(c_lan_ips | head -n1); [[ -z $LAN_IP ]] && LAN_IP=$(hostname -I 2>/dev/null | awk '{print $1}'); }
    load_lan_ip
    mkdir -p "$CLIENT_OUT"
    local keys name key links="" yaml="proxies:"
    keys=$(awk '/^\[socks-keys\]/{f=1;next} /^\[/{f=0} f && /=/' "$C_TOML" 2>/dev/null)
    if [[ -z $keys ]]; then
        links="socks5://$LAN_IP:$SOCKS_PORT#$(urlencode "tsubasa-$LAN_IP")"
        yaml+=$'\n'"  - name: \"tsubasa-$LAN_IP\""$'\n'"    type: socks5"$'\n'"    server: $LAN_IP"$'\n'"    port: $SOCKS_PORT"$'\n'"    udp: true"
    else
        while IFS= read -r line; do
            name=$(echo "${line%%=*}" | tr -d ' "')
            key=$(echo "${line#*=}" | tr -d ' "')
            [[ -z $name || -z $key ]] && continue
            links+="socks5://$(urlencode "$name"):$(urlencode "$key")@$LAN_IP:$SOCKS_PORT#$(urlencode "tsubasa-$name")"$'\n'
            yaml+=$'\n'"  - name: \"tsubasa-$name\""$'\n'"    type: socks5"$'\n'"    server: $LAN_IP"$'\n'"    port: $SOCKS_PORT"$'\n'"    username: \"$name\""$'\n'"    password: \"$key\""$'\n'"    udp: true"
        done <<< "$keys"
        links=${links%$'\n'}
    fi
    echo "$links" > "$CLIENT_OUT/socks5.txt"
    echo "$yaml" > "$CLIENT_OUT/mihomo-socks5.yaml"
}

c_show(){
    [[ ! -f $C_CONF ]] && red "客户端尚未安装" && return
    c_load
    echo ""
    green "========== yamabiko 客户端 =========="
    echo -e " 服务端：${YELLOW}$SERVER${PLAIN}    混淆：${YELLOW}$OBFS${PLAIN}"
    echo -e " 隧道地址：${YELLOW}$TUN_ADDR${PLAIN}    直连：${YELLOW}$DOMESTIC${PLAIN}    IPv6：${YELLOW}$([[ $IPV6 == true ]] && echo 走隧道 || echo 拦截)${PLAIN}"
    echo -e " 日志：${YELLOW}$C_LOG${PLAIN}"
    local lip
    if [[ $MODE == proxy ]]; then
        echo -e " 模式：${YELLOW}局域网代理${PLAIN}"
        for lip in $(c_lan_ips); do
            echo -e "   SOCKS5 / HTTP：${RED}$lip:$SOCKS_PORT${PLAIN}"
        done
        if grep -q '^\[socks-keys\]' "$C_TOML" 2>/dev/null; then
            yellow " 已有设备密钥，其他设备需用密钥连接（菜单「添加设备密钥」可再生成）"
        else
            yellow " 还没有设备密钥：局域网内任何设备都能直接用。建议菜单里给每台设备生成一个"
        fi
        c_gen_share
        echo ""
        yellow "SOCKS5 分享链接（$CLIENT_OUT/socks5.txt）："
        red "$(cat "$CLIENT_OUT/socks5.txt")"
        echo ""
        yellow "Mihomo / Clash Meta 配置（$CLIENT_OUT/mihomo-socks5.yaml）："
        cat "$CLIENT_OUT/mihomo-socks5.yaml"
    else
        echo -e " 模式：${YELLOW}旁路由${PLAIN}"
        for lip in $(c_lan_ips); do
            echo -e "   其他设备把 网关 和 DNS 都设为：${RED}$lip${PLAIN}"
        done
    fi
    echo ""
}

c_check_tunnel(){
    local i st
    for i in $(seq 1 10); do
        st=$(curl -fsS --max-time 3 http://127.0.0.1:9301/status 2>/dev/null)
        if [[ -n $st ]]; then
            grep -q '"secured": *true' <<< "$st" && { green "隧道已连通（握手成功）"; return 0; }
        fi
        sleep 1
    done
    yellow "10 秒内未确认握手成功，请检查服务端地址、端口、密码、混淆是否一致，以及 VPS 防火墙/安全组是否放行 UDP。最近日志："
    tail -n 10 "$C_LOG" 2>/dev/null
}

c_install(){
    [[ -f $C_SERVICE_FILE ]] && red "客户端已安装，请使用菜单管理" && return
    ensure_deps
    local v; v=$(latest_version "$C_REPO")
    [[ -z $v ]] && red "获取最新版本失败" && exit 1
    green "最新版本：$v"
    download_core "$C_REPO" yamabiko "$v" yamabiko || exit 1
    c_ask_server; c_ask_mode; c_ask_addr; c_ask_ipv6; c_ask_domestic
    c_save; c_write
    write_unit "$C_SVC" "yamabiko (tsubasa client)" "$C_RUN"
    setup_log_limit
    [[ $MODE == proxy ]] && { open_port tcp "$SOCKS_PORT"; open_port udp "$SOCKS_PORT"; }
    install_shortcut
    if start_and_check "$C_SVC" "$C_LOG"; then
        green "客户端启动成功！以后输入 tsubasa 即可打开本菜单"
        c_check_tunnel
        c_show
    fi
}

c_uninstall(){
    read -rp "确定卸载客户端？[y/N]: " y
    [[ $y != [yY] ]] && return
    systemctl disable --now "$C_SVC" >/dev/null 2>&1
    rm -f "$C_SERVICE_FILE" "$C_BIN" "$C_CONF" "$C_TOML" "$C_RUN" "$C_LOG"* "$CONF_DIR/yamabiko.version" "$CLIENT_OUT/socks5.txt" "$CLIENT_OUT/mihomo-socks5.yaml"; rmdir "$CLIENT_OUT" 2>/dev/null
    systemctl daemon-reload
    green "客户端已卸载"
}

c_change(){
    [[ ! -f $C_CONF ]] && red "客户端尚未安装" && return
    c_load
    echo -e " ${GREEN}1.${PLAIN} 更换服务端  ${GREEN}2.${PLAIN} 切换模式（代理 / 旁路由）  ${GREEN}3.${PLAIN} 隧道地址  ${GREEN}4.${PLAIN} 直连国家  ${GREEN}5.${PLAIN} IPv6"
    read -rp "请输入选项 [1-5]: " a
    case $a in
        1) c_ask_server ;;
        2) systemctl stop "$C_SVC"; c_ask_mode; [[ $MODE == proxy ]] && { open_port tcp "$SOCKS_PORT"; open_port udp "$SOCKS_PORT"; } ;;
        3) c_ask_addr ;;
        4) c_ask_domestic ;;
        5) c_ask_ipv6 ;;
        *) return ;;
    esac
    c_save; c_write
    start_and_check "$C_SVC" "$C_LOG" && green "配置已更新并重启" && c_show
}

c_newkey(){
    [[ ! -f $C_CONF ]] && red "客户端尚未安装" && return
    c_load
    [[ $MODE != proxy ]] && red "旁路由模式不需要设备密钥" && return
    local n
    read -rp "设备名（字母数字，如 phone）: " n
    [[ ! $n =~ ^[A-Za-z0-9_-]{1,64}$ ]] && red "设备名无效" && return
    TSUBASA_PASSWORD="$PASSWORD" "$C_BIN" -config "$C_TOML" -new-key "$n"
    echo ""
    yellow "代理 App 里填：用户名任意，密码为上面的密钥。撤销：菜单里修改配置或删除 $C_TOML 中 [socks-keys] 下对应一行"
    c_show
}

# ================= 通用 =================
which_role(){ # 只装了一个就直接用它，两个都装了才问
    local hs=0 hc=0
    [[ -f $S_SERVICE_FILE ]] && hs=1
    [[ -f $C_SERVICE_FILE ]] && hc=1
    if (( hs && !hc )); then ROLE=s; elif (( hc && !hs )); then ROLE=c
    elif (( hs && hc )); then
        read -rp "操作哪个？1. 服务端  2. 客户端 [1-2]: " r; [[ $r == 2 ]] && ROLE=c || ROLE=s
    else red "尚未安装服务端或客户端"; return 1; fi
}

switch_svc(){
    which_role || return
    local svc; [[ $ROLE == s ]] && svc=$S_SVC || svc=$C_SVC
    echo -e " ${GREEN}1.${PLAIN} 启动  ${GREEN}2.${PLAIN} 停止  ${GREEN}3.${PLAIN} 重启  ${GREEN}4.${PLAIN} 查看状态"
    read -rp "请输入选项 [1-4]: " s
    case $s in
        1) systemctl enable --now "$svc" && green "已启动" ;;
        2) systemctl stop "$svc" && green "已停止" ;;
        3) systemctl restart "$svc" && green "已重启" ;;
        4) systemctl status "$svc" --no-pager ;;
    esac
}

change_conf(){ which_role || return; [[ $ROLE == s ]] && s_change || c_change; }
show_conf(){ which_role || return; [[ $ROLE == s ]] && s_show || c_show; }

view_log(){
    which_role || return
    local f; [[ $ROLE == s ]] && f=$S_LOG || f=$C_LOG
    echo -e " ${GREEN}1.${PLAIN} 查看最近 50 行  ${GREEN}2.${PLAIN} 实时跟踪（Ctrl+C 退出）  ${GREEN}3.${PLAIN} 清空日志"
    read -rp "请输入选项 [1-3]: " g
    case $g in
        1) tail -n 50 "$f" 2>/dev/null ;;
        2) tail -f "$f" ;;
        3) : > "$f"; rm -f "$f".*; green "日志已清空" ;;
    esac
    echo -e "\n当前日志占用：$(du -sh "$LOG_DIR" 2>/dev/null | awk '{print $1}')"
}

update_core(){
    which_role || return
    local repo name svc bin
    if [[ $ROLE == s ]]; then repo=$S_REPO; name=tsubasa; svc=$S_SVC; bin=tsubasa-tun
    else repo=$C_REPO; name=yamabiko; svc=$C_SVC; bin=yamabiko; fi
    local v cur
    v=$(latest_version "$repo"); cur=$(cat "$CONF_DIR/$name.version" 2>/dev/null)
    [[ -z $v ]] && red "获取最新版本失败" && return
    [[ $v == "$cur" ]] && green "已是最新版本 $cur" && return
    green "当前 ${cur:-未知}，更新到 $v"
    systemctl stop "$svc"
    download_core "$repo" "$name" "$v" "$bin" && systemctl start "$svc" && green "更新完成并已重启"
}

cleanup_common(){
    [[ -f $S_SERVICE_FILE || -f $C_SERVICE_FILE ]] && return
    rm -f "$LOGROTATE_FILE" "$CRON_FILE" "$SHORTCUT"
    rm -rf "$LOG_DIR"
    rmdir "$CONF_DIR" 2>/dev/null
}

uninstall(){
    echo -e " ${GREEN}1.${PLAIN} 卸载服务端  ${GREEN}2.${PLAIN} 卸载客户端"
    read -rp "请输入选项 [1-2]: " u
    case $u in 1) s_uninstall ;; 2) c_uninstall ;; *) return ;; esac
    cleanup_common
}

status_line(){
    local name svc file ver
    for name in 服务端 客户端; do
        if [[ $name == 服务端 ]]; then svc=$S_SVC; file=$S_SERVICE_FILE; ver=$(cat "$CONF_DIR/tsubasa.version" 2>/dev/null)
        else svc=$C_SVC; file=$C_SERVICE_FILE; ver=$(cat "$CONF_DIR/yamabiko.version" 2>/dev/null); fi
        if [[ ! -f $file ]]; then echo -e "$name：${RED}未安装${PLAIN}"
        elif systemctl is-active --quiet "$svc"; then echo -e "$name：${GREEN}运行中${PLAIN}  版本：$ver"
        else echo -e "$name：${YELLOW}已安装，未运行${PLAIN}"; fi
    done
}

menu(){
    clear
    echo "#############################################################"
    echo -e "#           ${RED}tsubasa 一键安装管理脚本（服务端+客户端）${PLAIN}       #"
    echo -e "#  ${GREEN}服务端${PLAIN}：github.com/AFK-in-RL/tsubasa                   #"
    echo -e "#  ${GREEN}客户端${PLAIN}：github.com/AFK-in-RL/yamabiko                  #"
    echo "#############################################################"
    status_line
    echo ""
    echo -e " ${GREEN}1.${PLAIN} 安装服务端（VPS 出口）"
    echo -e " ${GREEN}2.${PLAIN} 安装客户端（局域网代理 / 旁路由）"
    echo -e " ${GREEN}3.${PLAIN} ${RED}卸载${PLAIN}"
    echo " -------------"
    echo -e " ${GREEN}4.${PLAIN} 启动 / 停止 / 重启"
    echo -e " ${GREEN}5.${PLAIN} 修改配置"
    echo -e " ${GREEN}6.${PLAIN} 显示配置和分享链接"
    echo -e " ${GREEN}7.${PLAIN} 查看 / 清空日志"
    echo -e " ${GREEN}8.${PLAIN} 客户端：添加设备密钥"
    echo " -------------"
    echo -e " ${GREEN}9.${PLAIN} 更新内核"
    echo -e " ${GREEN}0.${PLAIN} 退出"
    echo ""
    read -rp "请输入选项 [0-9]: " m
    case $m in
        1) s_install ;;
        2) c_install ;;
        3) uninstall ;;
        4) switch_svc ;;
        5) change_conf ;;
        6) show_conf ;;
        7) view_log ;;
        8) c_newkey ;;
        9) update_core ;;
        *) exit 0 ;;
    esac
}

case "$1" in
    server) s_install ;;
    client) c_install ;;
    uninstall) uninstall ;;
    update) update_core ;;
    show) show_conf ;;
    log) view_log ;;
    *) menu ;;
esac
