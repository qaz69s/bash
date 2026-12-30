#!/usr/bin/env bash
#
# Tidal 一键安装 / 管理脚本
# 内核: https://github.com/qaz69s/Tidal（Go 实现，QUIC 主通道 + TCP/TLS 备用通道，UDP 带 FEC，静态链接无依赖）
# 支持: Debian / Ubuntu / CentOS / RHEL / Rocky / Alma / Fedora，x86_64 / aarch64 / armv7 / i386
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

REPO="qaz69s/Tidal"
BIN_DIR="/usr/local/bin"
SERVER_BIN="$BIN_DIR/tidal-server"
CONF_DIR="/etc/tidal"
CONF_FILE="$CONF_DIR/tidal.conf"
RUN_FILE="$CONF_DIR/run.sh"
SERVICE_FILE="/etc/systemd/system/tidal.service"
SYSCTL_FILE="/etc/sysctl.d/99-tidal.conf"
LOG_DIR="/var/log/tidal"
LOG_FILE="$LOG_DIR/tidal.log"
LOGROTATE_FILE="/etc/logrotate.d/tidal"
CRON_FILE="/etc/cron.d/tidal-logrotate"
CLIENT_DIR="/root/tidal"
SHORTCUT="$BIN_DIR/tidal"
SCRIPT_URL="https://raw.githubusercontent.com/qaz69s/bash/tidal/tidal.sh"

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
    type -P tar >/dev/null || miss+=(tar)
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

arch_asset(){
    case "$(uname -m)" in
        x86_64|amd64) echo "amd64" ;;
        aarch64|arm64) echo "arm64" ;;
        armv7l|armv7) echo "armv7" ;;
        i386|i686) echo "386" ;;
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
    echo "$v"
}

download_core(){
    local version=$1 tmp arch base name want got
    arch=$(arch_asset); tmp=$(mktemp -d)
    name="tidal-linux-$arch"
    base="https://github.com/$REPO/releases/download/$version"
    green "正在下载 Tidal $version ($arch) ..."
    if ! curl -fL --retry 3 -o "$tmp/$name.tar.gz" "$base/$name.tar.gz"; then
        rm -rf "$tmp"; red "下载失败，请检查服务器能否访问 GitHub"; return 1
    fi
    # 校验 sha256（release 里的 SHA256SUMS）
    if curl -fsSL --retry 3 -o "$tmp/sums" "$base/SHA256SUMS"; then
        want=$(awk -v n="$name.tar.gz" '$2==n{print $1}' "$tmp/sums")
        got=$(sha256sum "$tmp/$name.tar.gz" | awk '{print $1}')
        if [[ -n $want && $want != "$got" ]]; then
            rm -rf "$tmp"; red "$name.tar.gz 校验失败（sha256 不匹配）"; return 1
        fi
    fi
    tar xzf "$tmp/$name.tar.gz" -C "$tmp" || { rm -rf "$tmp"; red "解压失败"; return 1; }
    if ! "$tmp/$name/tidal-server" -version >/dev/null 2>&1; then
        rm -rf "$tmp"; red "二进制无法在本机运行（CPU 不兼容？）"; return 1
    fi
    install -m 755 "$tmp/$name/tidal-server" "$SERVER_BIN"
    install -m 755 "$tmp/$name/tidal-client" "$BIN_DIR/tidal-client"
    rm -rf "$tmp"
    mkdir -p "$CONF_DIR"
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

bracket_host(){ [[ $1 == *:* ]] && echo "[$1]" || echo "$1"; }

get_ip4(){
    local svc
    for svc in https://api.ipify.org https://ipv4.icanhazip.com https://v4.ident.me; do
        ip4=$(curl -4 -fsS --max-time 5 "$svc" 2>/dev/null | tr -d '[:space:]')
        [[ $ip4 =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] && return
    done
    ip4=""
}

get_ip6(){
    local svc
    # 本机没有全局 IPv6 地址就不必去查
    ip -6 addr show scope global 2>/dev/null | grep -q inet6 || { ip6=""; return; }
    for svc in https://api6.ipify.org https://ipv6.icanhazip.com https://v6.ident.me; do
        ip6=$(curl -6 -fsS --max-time 5 "$svc" 2>/dev/null | tr -d '[:space:]')
        [[ $ip6 == *:* ]] && return
    done
    ip6=""
}

# ip：主分享地址（优先 IPv4，没有则用 IPv6）
get_ip(){
    get_ip4
    if [[ -n $ip4 ]]; then
        ip=$ip4
    else
        get_ip6
        ip=$ip6
    fi
}

# 检测 IPv6 分享地址（与主地址相同则不重复输出）；"-" 表示手动关闭
detect_share6(){
    [[ $SHARE_HOST6 == "-" ]] && return
    get_ip6
    if [[ -n $ip6 && $ip6 != "$SHARE_HOST" ]]; then SHARE_HOST6=$ip6; else SHARE_HOST6=""; fi
}

# Tidal 同一端口同时用 TCP（备用通道）和 UDP（QUIC）
port_in_use(){
    ss -tlnH 2>/dev/null | awk '{print $4}' | grep -Eq "[:.]$1\$" && return 0
    ss -ulnH 2>/dev/null | awk '{print $4}' | grep -Eq "[:.]$1\$"
}

# 证书指纹（DER 的 sha256），客户端用 pin 校验自签证书
cert_pin(){ openssl x509 -in "$1" -outform der 2>/dev/null | sha256sum | awk '{print $1}'; }

load_conf(){ [[ -f $CONF_FILE ]] && source "$CONF_FILE"; }

save_conf(){
    mkdir -p "$CONF_DIR"
    {
        echo "# Tidal 配置（由脚本生成，可用菜单修改）"
        printf 'PORT=%q\n' "$PORT"
        printf 'PASSWORD=%q\n' "$PASSWORD"
        printf 'SNI=%q\n' "$SNI"
        printf 'CERT_MODE=%q\n' "$CERT_MODE"
        printf 'INSECURE=%q\n' "$INSECURE"
        printf 'CERT_PATH=%q\n' "$CERT_PATH"
        printf 'KEY_PATH=%q\n' "$KEY_PATH"
        printf 'FALLBACK=%q\n' "$FALLBACK"
        printf 'NODE_NAME=%q\n' "$NODE_NAME"
        printf 'SHARE_HOST=%q\n' "$SHARE_HOST"
        printf 'SHARE_HOST6=%q\n' "$SHARE_HOST6"
        printf 'SHARE6_CHECKED=%q\n' "$SHARE6_CHECKED"
    } > "$CONF_FILE"
    chmod 600 "$CONF_FILE"
}

write_runner(){
    cat > "$RUN_FILE" <<'EOF'
#!/usr/bin/env bash
# 由 systemd 调用：读取配置并启动 tidal-server，日志写入文件（大小由 logrotate 限制）
source /etc/tidal/tidal.conf
LOG_FILE=/var/log/tidal/tidal.log
mkdir -p /var/log/tidal
# 兜底：启动时日志超过 50MB 直接清空
[[ -f $LOG_FILE && $(stat -c %s "$LOG_FILE") -gt 52428800 ]] && : > "$LOG_FILE"
# 密码写入只有 root 可读的文件，避免出现在进程列表里
umask 077
printf '%s' "$PASSWORD" > /etc/tidal/.password
args=("-listen=[::]:$PORT" "-password-file=/etc/tidal/.password" "-data-dir=/etc/tidal")
if [[ $CERT_MODE == acme ]]; then
    args+=("-acme=$SNI")
else
    args+=("-cert=$CERT_PATH" "-key=$KEY_PATH")
fi
[[ -n $FALLBACK ]] && args+=("-fallback=$FALLBACK")
exec /usr/local/bin/tidal-server "${args[@]}" >> "$LOG_FILE" 2>&1
EOF
    chmod 700 "$RUN_FILE"
}

write_service(){
    cat > "$SERVICE_FILE" <<EOF
[Unit]
Description=Tidal Server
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

# QUIC 需要较大的 UDP 收发缓冲
setup_sysctl(){
    cat > "$SYSCTL_FILE" <<EOF
net.core.rmem_max=16777216
net.core.wmem_max=16777216
EOF
    sysctl -q -p "$SYSCTL_FILE" >/dev/null 2>&1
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
inst_cert(){
    green "请选择证书方式："
    echo -e " ${GREEN}1.${PLAIN} 自签证书（无需域名，客户端用证书指纹校验）${YELLOW}（默认）${PLAIN}"
    echo -e " ${GREEN}2.${PLAIN} 内核自动申请 Let's Encrypt 证书（需域名已解析到本机，端口必须是 443）"
    echo -e " ${GREEN}3.${PLAIN} 使用服务器上已有证书"
    read -rp "请输入选项 [1-3]: " c
    case $c in
        2)
            get_ip
            read -rp "请输入已解析到本机的域名: " domain
            [[ -z $domain ]] && red "未输入域名" && exit 1
            local resolved
            resolved=$(getent ahosts "$domain" 2>/dev/null | awk '{print $1}' | sort -u)
            if ! grep -Fxq "$ip" <<< "$resolved"; then
                red "域名 $domain 未解析到本机 IP（$ip），请检查 DNS 后重试" && exit 1
            fi
            # 内核用 TLS-ALPN-01 验证，只需 TCP 443，不占 80 端口，到期自动续期
            CERT_MODE=acme; INSECURE=0; CERT_PATH=""; KEY_PATH=""; SNI="$domain"
            green "将由内核自动申请证书（首次连接前完成，到期自动续期）"
            ;;
        3)
            read -rp "请输入证书（.crt/.pem）路径: " CERT_PATH
            read -rp "请输入私钥（.key）路径: " KEY_PATH
            [[ ! -s $CERT_PATH || ! -s $KEY_PATH ]] && red "证书或私钥文件不存在" && exit 1
            read -rp "请输入证书对应的域名: " SNI
            [[ -z $SNI ]] && red "未输入域名" && exit 1
            CERT_MODE=custom
            read -rp "该证书是自签证书吗（客户端需用证书指纹校验）？[y/N]: " y
            [[ $y == [yY] ]] && INSECURE=1 || INSECURE=0
            ;;
        *)
            read -rp "请输入自签证书伪装域名（回车默认 www.bing.com）: " SNI
            [[ -z $SNI ]] && SNI="www.bing.com"
            mkdir -p "$CONF_DIR"
            CERT_MODE=self; INSECURE=1; CERT_PATH="$CONF_DIR/self.crt"; KEY_PATH="$CONF_DIR/self.key"
            openssl ecparam -genkey -name prime256v1 -out "$KEY_PATH" >/dev/null 2>&1
            openssl req -new -x509 -days 36500 -key "$KEY_PATH" -out "$CERT_PATH" \
                -subj "/CN=$SNI" -addext "subjectAltName=DNS:$SNI" >/dev/null 2>&1
            chmod 600 "$KEY_PATH"
            ;;
    esac
    yellow "SNI：$SNI"
}

inst_port(){
    if [[ $CERT_MODE == acme ]]; then
        PORT=443
        if port_in_use 443 && ! systemctl is-active --quiet tidal; then
            red "443 端口已被占用，自动申请证书必须使用 443（TCP+UDP）" && exit 1
        fi
        yellow "端口：$PORT（自动申请证书固定使用 443）"
        return
    fi
    while :; do
        read -rp "请设置端口 [1-65535]（回车默认 443）: " PORT
        [[ -z $PORT ]] && PORT=443
        if [[ ! $PORT =~ ^[0-9]+$ ]] || (( PORT < 1 || PORT > 65535 )); then
            yellow "端口无效，请重新输入"; continue
        fi
        if port_in_use "$PORT"; then
            yellow "端口 $PORT 已被占用（TCP 或 UDP），请换一个"; continue
        fi
        break
    done
    yellow "端口：$PORT"
}

inst_pwd(){
    read -rp "请设置密码（支持中文，回车随机）: " PASSWORD
    [[ -z $PASSWORD ]] && PASSWORD=$(openssl rand -base64 18 | tr -dc 'A-Za-z0-9' | head -c 16)
    yellow "密码：$PASSWORD"
}

inst_name(){
    read -rp "请设置节点名称（支持中文，回车默认 Tidal）: " NODE_NAME
    [[ -z $NODE_NAME ]] && NODE_NAME="Tidal"
}

inst_fallback(){
    echo -e "回落网站：认证失败的连接（探测、浏览器）会被转给这个 HTTP/1.1 网站，看起来就是普通 HTTPS 站点"
    read -rp "请输入回落地址 host:port（如 127.0.0.1:80，回车不启用）: " FALLBACK
    if [[ -n $FALLBACK && ! $FALLBACK =~ ^[^:]+:[0-9]+$ ]]; then
        yellow "格式不对，已不启用回落"; FALLBACK=""
    fi
    yellow "回落：${FALLBACK:-未启用}"
}

# ---------------- 分享链接 ----------------
# 是否需要客户端用指纹校验：自签证书，或已有证书被标记为自签
need_pin(){ [[ $CERT_MODE == self || $INSECURE == 1 ]]; }

gen_client(){
    load_conf
    [[ -z $SHARE_HOST ]] && { get_ip; SHARE_HOST=$ip; save_conf; }
    # 旧版本安装的没有 IPv6 地址记录：检测一次
    [[ -z $SHARE6_CHECKED ]] && { detect_share6; SHARE6_CHECKED=1; save_conf; }
    local host query="" pin="" pw
    pw=$(urlencode "$PASSWORD")
    host=$(bracket_host "$SHARE_HOST")
    mkdir -p "$CLIENT_DIR"
    rm -f "$CLIENT_DIR/url6.txt"
    if need_pin; then
        pin=$(cert_pin "$CERT_PATH")
        query="?sni=$(urlencode "$SNI")&pin=$pin"
        if [[ -n $SHARE_HOST6 && $SHARE_HOST6 != "-" ]]; then
            echo "tidal://$pw@$(bracket_host "$SHARE_HOST6"):$PORT$query#$(urlencode "$NODE_NAME-IPv6")" > "$CLIENT_DIR/url6.txt"
        fi
    else
        # 证书可信时链接直接用域名连接（域名有 AAAA 记录时 IPv6 也能连）
        host="$SNI"
    fi
    echo "tidal://$pw@$host:$PORT$query#$(urlencode "$NODE_NAME")" > "$CLIENT_DIR/url.txt"
    echo "tidal-client -server '$(cat "$CLIENT_DIR/url.txt")' -socks 127.0.0.1:1080" > "$CLIENT_DIR/client.txt"
}

showconf(){
    [[ ! -f $CONF_FILE ]] && red "Tidal 尚未安装" && return
    gen_client
    load_conf
    echo ""
    green "========== Tidal 配置 =========="
    echo -e " 端口：${YELLOW}$PORT${PLAIN}（TCP + UDP）"
    echo -e " 密码：${YELLOW}$PASSWORD${PLAIN}"
    echo -e " SNI ：${YELLOW}$SNI${PLAIN}"
    echo -e " 证书：${YELLOW}$(case $CERT_MODE in
        acme) echo "Let's Encrypt（内核自动申请、自动续期）" ;;
        self) echo "自签（链接已带证书指纹 pin）" ;;
        *) need_pin && echo "$CERT_PATH（自签，链接已带证书指纹 pin）" || echo "$CERT_PATH" ;;
    esac)${PLAIN}"
    echo -e " 回落：${YELLOW}${FALLBACK:-未启用}${PLAIN}"
    echo -e " 日志：${YELLOW}$LOG_FILE${PLAIN}（单文件上限 $LOG_MAX_SIZE，保留 $LOG_KEEP 份）"
    echo ""
    yellow "分享链接（$CLIENT_DIR/url.txt）："
    red "$(cat "$CLIENT_DIR/url.txt")"
    if [[ -f $CLIENT_DIR/url6.txt ]]; then
        echo ""
        yellow "IPv6 分享链接（$CLIENT_DIR/url6.txt）："
        red "$(cat "$CLIENT_DIR/url6.txt")"
    fi
    echo ""
    yellow "命令行客户端（$CLIENT_DIR/client.txt）："
    cat "$CLIENT_DIR/client.txt"
    echo ""
    yellow "提示：云服务器安全组需同时放行 TCP 和 UDP $PORT"
    echo ""
}

# ---------------- 主要功能 ----------------
install_tidal(){
    [[ -f $SERVICE_FILE ]] && red "Tidal 已安装，请使用菜单管理" && return
    ensure_deps
    mkdir -p "$CONF_DIR" "$LOG_DIR"
    local v
    v=$(latest_version)
    [[ -z $v ]] && red "获取最新版本失败" && exit 1
    green "最新版本：$v"
    download_core "$v" || exit 1

    inst_cert
    inst_port
    inst_pwd
    inst_name
    inst_fallback
    get_ip; SHARE_HOST=$ip
    detect_share6; SHARE6_CHECKED=1
    save_conf

    write_runner
    write_service
    setup_sysctl
    setup_log_limit
    open_firewall
    install_shortcut

    systemctl enable --now tidal >/dev/null 2>&1
    sleep 2
    if systemctl is-active --quiet tidal; then
        green "Tidal 启动成功！以后输入 tidal 即可打开本菜单"
        [[ $CERT_MODE == acme ]] && wait_acme
    else
        red "Tidal 启动失败，最近日志："
        tail -n 20 "$LOG_FILE" 2>/dev/null
        exit 1
    fi
    showconf
}

# 等待内核申请证书（最多 60 秒）
wait_acme(){
    local i
    yellow "正在申请证书 ..."
    for ((i = 0; i < 30; i++)); do
        if grep -q "acme: certificate for .* ready" "$LOG_FILE" 2>/dev/null; then
            green "证书申请成功"; return
        fi
        sleep 2
    done
    red "60 秒内未完成证书申请，请检查域名解析和 TCP 443 是否放行，最近日志："
    grep "acme" "$LOG_FILE" 2>/dev/null | tail -n 5
}

uninstall_tidal(){
    read -rp "确定卸载 Tidal？[y/N]: " y
    [[ $y != [yY] ]] && return
    systemctl disable --now tidal >/dev/null 2>&1
    rm -f "$SERVICE_FILE" "$LOGROTATE_FILE" "$CRON_FILE" "$SYSCTL_FILE" "$SERVER_BIN" "$BIN_DIR/tidal-client" "$SHORTCUT"
    systemctl daemon-reload
    rm -rf "$CONF_DIR" "$LOG_DIR" "$CLIENT_DIR"
    green "Tidal 已彻底卸载"
}

update_tidal(){
    [[ ! -f $SERVICE_FILE ]] && red "Tidal 尚未安装" && return
    local v cur
    v=$(latest_version); cur=$(cat "$CONF_DIR/version" 2>/dev/null)
    [[ -z $v ]] && red "获取最新版本失败" && return
    if [[ $v == "$cur" ]]; then
        green "已是最新版本 $cur"; return
    fi
    green "当前 ${cur:-未知}，更新到 $v"
    systemctl stop tidal
    if download_core "$v"; then
        write_runner; write_service
        systemctl start tidal && green "更新完成并已重启"
    else
        systemctl start tidal
    fi
}

switch_tidal(){
    echo -e " ${GREEN}1.${PLAIN} 启动  ${GREEN}2.${PLAIN} 停止  ${GREEN}3.${PLAIN} 重启  ${GREEN}4.${PLAIN} 查看状态"
    read -rp "请输入选项 [1-4]: " s
    case $s in
        1) systemctl enable --now tidal && green "已启动" ;;
        2) systemctl stop tidal && green "已停止" ;;
        3) systemctl restart tidal && green "已重启" ;;
        4) systemctl status tidal --no-pager ;;
    esac
}

change_conf(){
    [[ ! -f $CONF_FILE ]] && red "Tidal 尚未安装" && return
    load_conf
    echo -e " ${GREEN}1.${PLAIN} 修改端口"
    echo -e " ${GREEN}2.${PLAIN} 修改密码"
    echo -e " ${GREEN}3.${PLAIN} 修改 SNI / 证书"
    echo -e " ${GREEN}4.${PLAIN} 修改节点名称"
    echo -e " ${GREEN}5.${PLAIN} 修改回落网站（当前：${FALLBACK:-未启用}）"
    echo -e " ${GREEN}6.${PLAIN} 修改分享链接使用的 IP（当前：$SHARE_HOST${SHARE_HOST6:+ / IPv6 $SHARE_HOST6}）"
    read -rp "请输入选项 [1-6]: " a
    case $a in
        1) inst_port; open_firewall ;;
        2) inst_pwd ;;
        3) inst_cert; [[ $CERT_MODE == acme ]] && { inst_port; open_firewall; } ;;
        4) inst_name ;;
        5) inst_fallback ;;
        6) read -rp "请输入主链接的 IP 或域名（回车不改）: " a; [[ -n $a ]] && SHARE_HOST=$a
           read -rp "请输入 IPv6 链接的地址（回车自动检测，- 不输出 IPv6 链接）: " a
           if [[ -z $a ]]; then SHARE_HOST6=""; detect_share6; else SHARE_HOST6=$a; fi
           SHARE6_CHECKED=1 ;;
        *) return ;;
    esac
    save_conf
    systemctl restart tidal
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
    elif systemctl is-active --quiet tidal; then
        echo -e "状态：${GREEN}运行中${PLAIN}  版本：$(cat "$CONF_DIR/version" 2>/dev/null)"
    else
        echo -e "状态：${YELLOW}已安装，未运行${PLAIN}"
    fi
}

menu(){
    clear
    echo "#############################################################"
    echo -e "#               ${RED}Tidal 一键安装管理脚本${PLAIN}                      #"
    echo -e "#  ${GREEN}内核${PLAIN}：github.com/qaz69s/Tidal                            #"
    echo "#############################################################"
    status_line
    echo ""
    echo -e " ${GREEN}1.${PLAIN} 安装 Tidal"
    echo -e " ${GREEN}2.${PLAIN} ${RED}卸载 Tidal${PLAIN}"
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
        1) install_tidal ;;
        2) uninstall_tidal ;;
        3) switch_tidal ;;
        4) change_conf ;;
        5) showconf ;;
        6) view_log ;;
        7) update_tidal ;;
        *) exit 0 ;;
    esac
}

case "$1" in
    install) install_tidal ;;
    uninstall) uninstall_tidal ;;
    update) update_tidal ;;
    show) showconf ;;
    log) view_log ;;
    *) menu ;;
esac
