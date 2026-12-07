#!/usr/bin/env bash
# ShadowQUIC 一键安装 / 管理脚本（菜单仿 zuicity-install）
# 项目地址: https://github.com/spongebob888/shadowquic

red(){ echo -e "\033[31m\033[01m$1\033[0m"; }
green(){ echo -e "\033[32m\033[01m$1\033[0m"; }
yellow(){ echo -e "\033[33m\033[01m$1\033[0m"; }

RED="\033[31m"
GREEN="\033[32m"
YELLOW="\033[33m"
PLAIN="\033[0m"

REPO="spongebob888/shadowquic"
BIN="/usr/local/bin/shadowquic"
CONF_DIR="/etc/shadowquic"
STATE="$CONF_DIR/sq.conf"          # 保存端口/用户名/密码/伪装域名
SERVER_YAML="$CONF_DIR/server.yaml"
SERVICE="/etc/systemd/system/shadowquic.service"
OUT_DIR="/root/shadowquic"         # 客户端配置输出目录

[[ $EUID -ne 0 ]] && red "注意：请使用 root 用户运行本脚本" && exit 1
[[ ! $(type -P systemctl) ]] && red "本脚本需要 systemd 系统" && exit 1

# ---------- 依赖 ----------
pkg_install(){
    if type -P apt-get >/dev/null; then
        apt-get update >/dev/null 2>&1; apt-get -y install "$@" >/dev/null 2>&1
    elif type -P dnf >/dev/null; then
        dnf -y install "$@" >/dev/null 2>&1
    elif type -P yum >/dev/null; then
        yum -y install "$@" >/dev/null 2>&1
    fi
}
for c in curl ss; do
    if ! type -P $c >/dev/null; then
        if [[ $c == ss ]]; then pkg_install iproute2 || pkg_install iproute; else pkg_install $c; fi
    fi
done

# ---------- 工具函数 ----------
arch_affix(){
    case "$(uname -m)" in
        x86_64|amd64) echo "x86_64-linux-musl" ;;
        aarch64|arm64) echo "aarch64-linux-musl" ;;
        armv7l) echo "armv7-linux-musl" ;;
        *) red "不支持的 CPU 架构：$(uname -m)" && exit 1 ;;
    esac
}

latest_version(){
    curl -fsSL "https://api.github.com/repos/$REPO/releases/latest" | grep '"tag_name":' | sed -E 's/.*"([^"]+)".*/\1/'
}

download_bin(){
    local ver=$1 tmp
    tmp=$(mktemp)
    local url="https://github.com/$REPO/releases/download/$ver/shadowquic-$(arch_affix)"
    yellow "下载地址：$url"
    if ! curl -fL -o "$tmp" "$url"; then
        red "下载失败" && rm -f "$tmp" && exit 1
    fi
    chmod +x "$tmp" && mv -f "$tmp" "$BIN"
    echo "$ver" > "$CONF_DIR/version"
}

rand_str(){ tr -dc 'a-zA-Z0-9' < /dev/urandom | head -c "$1"; }

bracket_host(){ [[ $1 == *:* ]] && echo "[$1]" || echo "$1"; }

realip(){
    ip=$(curl -s4m8 https://api.ipify.org) || true
    [[ -z $ip ]] && ip=$(curl -s6m8 https://api6.ipify.org)
}

load_state(){ [[ -f $STATE ]] && source "$STATE"; }

save_state(){
    cat > "$STATE" <<EOF
PORT="$PORT"
USERNAME="$USERNAME"
PASSWORD="$PASSWORD"
SNI="$SNI"
IP="$IP"
EOF
    chmod 600 "$STATE"
}

port_in_use(){ ss -tunlp | awk '{print $5}' | sed 's/.*://' | grep -qw "$1"; }

# ---------- 交互输入 ----------
inst_port(){
    read -rp "设置 ShadowQUIC 端口 [1-65535]（回车随机）：" PORT
    [[ -z $PORT ]] && PORT=$(shuf -i 2000-65535 -n 1)
    while port_in_use "$PORT" || ! [[ $PORT =~ ^[0-9]+$ && $PORT -ge 1 && $PORT -le 65535 ]]; do
        yellow "端口 $PORT 无效或已被占用，请重新输入"
        read -rp "设置 ShadowQUIC 端口 [1-65535]（回车随机）：" PORT
        [[ -z $PORT ]] && PORT=$(shuf -i 2000-65535 -n 1)
    done
    yellow "ShadowQUIC 端口：$PORT"
}

inst_user(){
    read -rp "设置用户名（回车随机）：" USERNAME
    [[ -z $USERNAME ]] && USERNAME=$(rand_str 8)
    yellow "用户名：$USERNAME"
}

inst_pwd(){
    read -rp "设置密码（回车随机）：" PASSWORD
    [[ -z $PASSWORD ]] && PASSWORD=$(rand_str 16)
    yellow "密码：$PASSWORD"
}

check_h3(){
    # 伪装站最好支持 HTTP/3(QUIC)，否则 QUIC 探测会露馅
    if curl -sI -m6 "https://$1" 2>/dev/null | grep -qi '^alt-svc:.*h3'; then
        green "检测通过：$1 支持 HTTP/3"
    else
        yellow "警告：未检测到 $1 支持 HTTP/3，或本机无法访问它，建议换一个"
    fi
}

inst_sni(){
    green "选择 JLS 伪装域名（SNI，无需证书）："
    echo -e " ${GREEN}1.${PLAIN} www.bing.com ${YELLOW}（默认）${PLAIN}"
    echo -e " ${GREEN}2.${PLAIN} www.amazon.com"
    echo -e " ${GREEN}3.${PLAIN} www.samsung.com"
    echo -e " ${GREEN}4.${PLAIN} www.tesla.com"
    echo -e " ${GREEN}5.${PLAIN} cloudflare.com"
    echo -e " ${GREEN}6.${PLAIN} 自定义域名"
    read -rp "请输入选项 [1-6]：" sniInput
    case $sniInput in
        2) SNI="www.amazon.com" ;;
        3) SNI="www.samsung.com" ;;
        4) SNI="www.tesla.com" ;;
        5) SNI="cloudflare.com" ;;
        6) read -rp "请输入伪装域名（需支持 TLS1.3 与 HTTP/3）：" SNI
           [[ -z $SNI ]] && SNI="www.bing.com" ;;
        *) SNI="www.bing.com" ;;
    esac
    yellow "伪装域名：$SNI"
    check_h3 "$SNI"
}

# ---------- 生成配置 ----------
write_server_conf(){
    mkdir -p "$CONF_DIR"
    cat > "$SERVER_YAML" <<EOF
inbounds:
  - tag: shadowquic-inbound
    type: shadowquic
    bind-addr: "[::]:$PORT"
    users:
      - username: "$USERNAME"
        password: "$PASSWORD"
    jls-upstream:
      addr: "$SNI:443"
    alpn: ["h3"]
    congestion-control: bbr
    zero-rtt: true
outbounds:
  - tag: direct-outbound
    type: direct
    dns-strategy: prefer-ipv4
log-level: "info"
EOF
    chmod 644 "$SERVER_YAML"
}

write_client_conf(){
    mkdir -p "$OUT_DIR"
    local host; host=$(bracket_host "$IP")
    cat > "$OUT_DIR/client.yaml" <<EOF
inbounds:
  - tag: socks-inbound
    type: socks
    bind-addr: "127.0.0.1:1089"
outbounds:
  - tag: shadowquic-outbound
    type: shadowquic
    addr: "$host:$PORT"
    username: "$USERNAME"
    password: "$PASSWORD"
    server-name: "$SNI"
    alpn: ["h3"]
    initial-mtu: 1300
    congestion-control: bbr
    zero-rtt: true
    over-stream: false
log-level: "info"
EOF
    cat > "$OUT_DIR/clash.yaml" <<EOF
proxies:
  - name: "shadowquic-$IP"
    type: shadowquic
    server: "$IP"
    port: $PORT
    username: "$USERNAME"
    password: "$PASSWORD"
    sni: "$SNI"            # mihomo 用 sni
    server-name: "$SNI"    # clash-rs 用 server-name
    alpn: [h3]
EOF
}

write_service(){
    cat > "$SERVICE" <<EOF
[Unit]
Description=ShadowQUIC Server
Documentation=https://github.com/$REPO
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
DynamicUser=yes
ExecStart=$BIN -c $SERVER_YAML
Restart=always
RestartSec=3
LimitNOFILE=1048576
AmbientCapabilities=CAP_NET_BIND_SERVICE
CapabilityBoundingSet=CAP_NET_BIND_SERVICE
NoNewPrivileges=true

[Install]
WantedBy=multi-user.target
EOF
    systemctl daemon-reload
}

restart_check(){
    systemctl restart shadowquic
    sleep 1
    if systemctl is-active --quiet shadowquic; then
        green "ShadowQUIC 运行正常"
    else
        red "ShadowQUIC 启动失败，请查看日志：journalctl -u shadowquic -e"
    fi
}

# ---------- 菜单功能 ----------
inst_sq(){
    [[ -f $SERVICE ]] && red "ShadowQUIC 已安装，请使用管理菜单" && exit 1
    mkdir -p "$CONF_DIR"
    inst_port; inst_user; inst_pwd; inst_sni

    local ver; ver=$(latest_version)
    [[ -z $ver ]] && red "获取最新版本失败" && exit 1
    green "检测到最新版本：$ver"
    download_bin "$ver"

    realip
    [[ -z $ip ]] && read -rp "无法获取公网 IP，请手动输入：" ip
    IP=$ip
    save_state
    write_server_conf
    write_client_conf
    write_service
    systemctl enable shadowquic >/dev/null 2>&1
    restart_check
    showconf
}

unst_sq(){
    read -rp "确认卸载 ShadowQUIC？[y/N]：" yn
    [[ ! $yn =~ ^[Yy]$ ]] && exit 0
    systemctl stop shadowquic >/dev/null 2>&1
    systemctl disable shadowquic >/dev/null 2>&1
    rm -f "$SERVICE" "$BIN"
    systemctl daemon-reload
    rm -rf "$CONF_DIR" "$OUT_DIR"
    green "ShadowQUIC 已彻底卸载"
}

sq_switch(){
    yellow "请选择操作："
    echo -e " ${GREEN}1.${PLAIN} 启动 ShadowQUIC"
    echo -e " ${GREEN}2.${PLAIN} 停止 ShadowQUIC"
    echo -e " ${GREEN}3.${PLAIN} 重启 ShadowQUIC"
    echo -e " ${GREEN}4.${PLAIN} 查看运行日志"
    echo ""
    read -rp "请输入选项 [1-4]：" switchInput
    case $switchInput in
        1) systemctl enable --now shadowquic >/dev/null 2>&1; restart_check ;;
        2) systemctl stop shadowquic && green "ShadowQUIC 已停止" ;;
        3) restart_check ;;
        4) journalctl -u shadowquic -n 50 --no-pager ;;
        *) exit 1 ;;
    esac
}

change_conf(){
    [[ ! -f $STATE ]] && red "未找到安装记录，请先安装" && exit 1
    load_state
    green "ShadowQUIC 配置修改："
    echo -e " ${GREEN}1.${PLAIN} 修改端口"
    echo -e " ${GREEN}2.${PLAIN} 修改用户名"
    echo -e " ${GREEN}3.${PLAIN} 修改密码"
    echo -e " ${GREEN}4.${PLAIN} 修改伪装域名"
    echo -e " ${GREEN}5.${PLAIN} 修改客户端连接 IP / 域名"
    echo ""
    read -rp "请输入选项 [1-5]：" confAnswer
    case $confAnswer in
        1) inst_port ;;
        2) inst_user ;;
        3) inst_pwd ;;
        4) inst_sni ;;
        5) read -rp "请输入新的服务器地址（当前 $IP）：" newip; [[ -n $newip ]] && IP=$newip ;;
        *) exit 1 ;;
    esac
    save_state
    write_server_conf
    write_client_conf
    restart_check
    green "配置已更新，客户端配置已同步刷新"
    showconf
}

showconf(){
    [[ ! -f $STATE ]] && red "未找到安装记录，请先安装" && exit 1
    load_state
    [[ ! -f $OUT_DIR/client.yaml ]] && write_client_conf
    echo ""
    yellow "========== ShadowQUIC 节点信息 =========="
    echo -e " 地址：    ${GREEN}$IP${PLAIN}"
    echo -e " 端口：    ${GREEN}$PORT${PLAIN}（UDP）"
    echo -e " 用户名：  ${GREEN}$USERNAME${PLAIN}"
    echo -e " 密码：    ${GREEN}$PASSWORD${PLAIN}"
    echo -e " 伪装域名：${GREEN}$SNI${PLAIN}"
    echo -e " 版本：    ${GREEN}$(cat $CONF_DIR/version 2>/dev/null)${PLAIN}"
    yellow "========================================="
    echo ""
    yellow "ShadowQUIC 客户端配置（$OUT_DIR/client.yaml）："
    cat "$OUT_DIR/client.yaml"
    echo ""
    yellow "mihomo / Clash-rs 节点（$OUT_DIR/clash.yaml，已同时带 sni 和 server-name）："
    red "$(cat "$OUT_DIR/clash.yaml")"
    echo ""
    yellow "提示：ShadowQUIC 官方暂无分享链接格式，v2rayN / nekobox 请导入 client.yaml 作为自定义配置"
    yellow "记得在防火墙 / 安全组放行 UDP $PORT 端口"
}

update_sq(){
    [[ ! -f $SERVICE ]] && red "ShadowQUIC 未安装" && exit 1
    local ver cur; ver=$(latest_version); cur=$(cat "$CONF_DIR/version" 2>/dev/null)
    [[ -z $ver ]] && red "获取最新版本失败" && exit 1
    if [[ $ver == "$cur" ]]; then
        green "当前已是最新版本 $cur"
        return
    fi
    green "正在从 ${cur:-未知} 更新到 $ver ..."
    systemctl stop shadowquic
    download_bin "$ver"
    restart_check
    green "ShadowQUIC 已更新到 $ver"
}

status_line(){
    if [[ ! -f $SERVICE ]]; then
        echo -e "状态：${RED}未安装${PLAIN}"
    elif systemctl is-active --quiet shadowquic; then
        echo -e "状态：${GREEN}运行中${PLAIN}  版本：$(cat $CONF_DIR/version 2>/dev/null)"
    else
        echo -e "状态：${YELLOW}已安装，未运行${PLAIN}"
    fi
}

menu(){
    clear
    echo "#############################################################"
    echo -e "#               ${RED}ShadowQUIC 一键安装管理脚本${PLAIN}                 #"
    echo -e "#  ${GREEN}项目：${PLAIN}shadowquic（0-RTT QUIC 代理 + SNI 伪装）           #"
    echo "#############################################################"
    echo ""
    status_line
    echo ""
    echo -e " ${GREEN}1.${PLAIN} 安装 ShadowQUIC"
    echo -e " ${GREEN}2.${PLAIN} ${RED}卸载 ShadowQUIC${PLAIN}"
    echo " -------------"
    echo -e " ${GREEN}3.${PLAIN} 启动 / 停止 / 重启 ShadowQUIC"
    echo -e " ${GREEN}4.${PLAIN} 修改 ShadowQUIC 配置"
    echo -e " ${GREEN}5.${PLAIN} 查看 ShadowQUIC 配置与节点信息"
    echo " -------------"
    echo -e " ${GREEN}6.${PLAIN} 更新 ShadowQUIC 内核"
    echo " -------------"
    echo -e " ${GREEN}0.${PLAIN} 退出脚本"
    echo ""
    read -rp "请输入选项 [0-6]：" menuInput
    case $menuInput in
        1) inst_sq ;;
        2) unst_sq ;;
        3) sq_switch ;;
        4) change_conf ;;
        5) showconf ;;
        6) update_sq ;;
        *) exit 0 ;;
    esac
}

menu
