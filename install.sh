#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# VLESS + Reality、Hysteria 2、TUIC 和 AnyTLS 一键部署脚本
# 用法: sudo bash install.sh
set -euo pipefail
umask 077

PORT="${PORT:-443}"
TUIC_PORT="${TUIC_PORT:-8443}"
ANYTLS_PORT="${ANYTLS_PORT:-8443}"
SING_BOX_VERSION="${SING_BOX_VERSION:-}"
DEST="${DEST:-www.microsoft.com:443}"
SNI="${SNI:-www.microsoft.com}"
NAME="${NODE_NAME:-vps-reality}"
XRAY_VERSION="${XRAY_VERSION:-}"
HY2_VERSION="${HY2_VERSION:-}"
HY2_NAME="${NAME}-hy2"
HY2_SNI="${HY2_SNI:-hy2.local}"
SERVER_IP="${SERVER_IP:-}"

log() { printf '\033[1;32m[+]\033[0m %s\n' "$*"; }
err() { printf '\033[1;31m[!]\033[0m %s\n' "$*" >&2; }

usage() {
  printf '%s\n' \
    '用法: bash install.sh [--help | --plan | --dry-run | --status | --install]' \
    '  --help             显示帮助。' \
    '  --plan, --dry-run  仅预览此次部署，不联网、不写入、不加锁、不要求 root。' \
    '  --status          仅检查本机组件、监听、BBR、UDP 缓冲及证书到期时间。' \
    '  --install         安装或更新（默认），需 root。强制覆盖同名服务并重新生成全部凭据。' \
    '可用环境变量：PORT TUIC_PORT ANYTLS_PORT SERVER_IP NODE_NAME DEST SNI HY2_SNI XRAY_VERSION HY2_VERSION SING_BOX_VERSION'
}

# Status reads non-secret deployment metadata only; never read private keys,
# client configuration, or current credentials to infer these values.
DEPLOYMENT_DIR=/var/lib/vps-install
DEPLOYMENT_MANIFEST=$DEPLOYMENT_DIR/deployment.tsv
HY2_DIR=/usr/local/etc/xray/hy2

validate_ports() {
  [[ "$PORT" =~ ^[0-9]{1,5}$ ]] && (( 10#$PORT >= 1 && 10#$PORT <= 65535 )) || { err "PORT 必须是 1-65535 的端口号"; return 1; }
  PORT=$((10#$PORT))
  [[ "$TUIC_PORT" =~ ^[0-9]{1,5}$ ]] && (( 10#$TUIC_PORT >= 1 && 10#$TUIC_PORT <= 65535 )) || { err "TUIC_PORT 必须是 1-65535 的端口号"; return 1; }
  TUIC_PORT=$((10#$TUIC_PORT))
  [[ "$ANYTLS_PORT" =~ ^[0-9]{1,5}$ ]] && (( 10#$ANYTLS_PORT >= 1 && 10#$ANYTLS_PORT <= 65535 )) || { err "ANYTLS_PORT 必须是 1-65535 的端口号"; return 1; }
  ANYTLS_PORT=$((10#$ANYTLS_PORT))
  (( ANYTLS_PORT != PORT )) || { err "ANYTLS_PORT 与 VLESS TCP 端口冲突"; return 1; }
  (( TUIC_PORT != PORT )) || { err "TUIC_PORT 与 HY2 UDP 端口冲突"; return 1; }
}

validate_inputs() {
  validate_ports || return 1
  [[ -z "$SING_BOX_VERSION" || "${SING_BOX_VERSION#v}" =~ ^[0-9][A-Za-z0-9._-]*$ ]] || { err "SING_BOX_VERSION 格式无效"; return 1; }
  [[ "$DEST" =~ ^[A-Za-z0-9.-]+:[0-9]+$ ]] || { err "DEST 格式应为域名:端口"; return 1; }
  [[ "$SNI" =~ ^[A-Za-z0-9.-]+$ ]] || { err "SNI 格式无效"; return 1; }
  [[ "$NAME" =~ ^[A-Za-z0-9._-]+$ ]] || { err "NODE_NAME 仅支持字母、数字、点、下划线和连字符"; return 1; }
  [[ "$NAME" != PROXY && "$NAME" != DIRECT && "$NAME" != REJECT ]] || { err "NODE_NAME 与策略名冲突"; return 1; }
  [[ "$HY2_SNI" =~ ^[A-Za-z0-9.-]+$ ]] || { err "HY2_SNI 格式无效"; return 1; }
  [[ -z "$HY2_VERSION" || "${HY2_VERSION#v}" =~ ^[0-9][A-Za-z0-9._-]*$ ]] || { err "HY2_VERSION 格式无效"; return 1; }
  [[ -z "$XRAY_VERSION" || "${XRAY_VERSION#v}" =~ ^[0-9][A-Za-z0-9._-]*$ ]] || { err "XRAY_VERSION 格式无效"; return 1; }
  if [[ -n "$SERVER_IP" ]]; then
    local ip octet
    local -a octets
    ip=${SERVER_IP#"${SERVER_IP%%[![:space:]]*}"}
    ip=${ip%"${ip##*[![:space:]]}"}
    if [[ "$ip" =~ ^([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})$ ]]; then
      octets=("${BASH_REMATCH[@]:1}")
      for octet in "${octets[@]}"; do
        if [[ "$octet" != 0 && "$octet" == 0* ]] || (( 10#$octet > 255 )); then
          err "SERVER_IP 必须是有效的 IPv4 地址"; return 1
        fi
      done
      SERVER_IP=$ip
    else
      err "SERVER_IP 必须是有效的 IPv4 地址"; return 1
    fi
  fi
}

show_plan() {
  printf '%s\n' \
    '仅预览：未联网、未写入、未检查主机现状。' \
    "协议与本机 IPv4 端口：VLESS ${PORT}/tcp，HY2 ${PORT}/udp，TUIC ${TUIC_PORT}/udp，AnyTLS ${ANYTLS_PORT}/tcp。" \
    "客户端地址：${SERVER_IP:-安装时自动检测 IPv4}；节点名：$NAME。" \
    "Reality 目标：$DEST；Reality SNI：$SNI；HY2 证书名：$HY2_SNI。" \
    "计划下载：Xray ${XRAY_VERSION:-最新}，Hysteria 2 ${HY2_VERSION:-最新}，sing-box ${SING_BOX_VERSION:-最新}，并检查发行包哈希。" \
    '计划强制覆盖 xray、hysteria、tuic-sing-box 同名服务并重启，重新生成全部凭据和证书；旧客户端配置将失效。' \
    '计划启用系统 TCP BBR，UDP 缓冲上限至少 32 MiB；HY2 单流/单连接接收窗口为 32/128 MiB。' \
    '计划尝试放行列出的主机防火墙端口；云安全组需另行确认。新客户端文件将写入 /root/vpn/。'
}

load_deployment_manifest() {
  local file=$1 owner_mode size row pattern
  local -a rows
  [[ -f "$file" && ! -L "$file" && -r "$file" && ! -L "${file%/*}" ]] || return 1
  [[ $(stat -c '%u:%a' -- "${file%/*}" 2>/dev/null) == 0:700 ]] || return 1
  owner_mode=$(stat -c '%u:%a:%s' -- "$file" 2>/dev/null) || return 1
  [[ "$owner_mode" =~ ^0:600:([0-9]{1,4})$ ]] || return 1
  size=${BASH_REMATCH[1]}
  (( size <= 512 )) || return 1
  mapfile -t rows < "$file" || return 1
  (( ${#rows[@]} == 1 )) || return 1
  row=${rows[0]}
  pattern=$'^vps-install-1\t([1-9][0-9]{0,4})\t([1-9][0-9]{0,4})\t([1-9][0-9]{0,4})\t(v[0-9][A-Za-z0-9._-]*)\t(app/v[0-9][A-Za-z0-9._-]*)\t(v[0-9][A-Za-z0-9._-]*)$'
  [[ "$row" =~ $pattern ]] || return 1
  local -a fields=("${BASH_REMATCH[@]}")
  (( fields[1] <= 65535 && fields[2] <= 65535 && fields[3] <= 65535 &&
     fields[1] != fields[2] && fields[1] != fields[3] )) || return 1
  PORT=${fields[1]} TUIC_PORT=${fields[2]} ANYTLS_PORT=${fields[3]}
  installed_xray=${fields[4]} installed_hy2=${fields[5]} installed_sing_box=${fields[6]}
}

show_service_status() {
  local unit=$1 properties key value state=unavailable load='' pid=''
  shift
  if properties=$(LC_ALL=C systemctl show -p LoadState -p ActiveState -p MainPID -- "$unit" 2>/dev/null); then
    while IFS='=' read -r key value; do
      case "$key:$value" in
        LoadState:not-found|LoadState:masked) load=$value ;;
        ActiveState:active|ActiveState:inactive|ActiveState:failed|ActiveState:activating|ActiveState:deactivating|ActiveState:reloading|ActiveState:maintenance|ActiveState:refreshing) state=$value ;;
        MainPID:*) pid=$value ;;
      esac
    done <<< "$properties"
  fi
  case "${load:-$state}" in
    not-found) printf '  %s：未安装服务单元\n' "$unit" ;;
    unavailable) printf '  %s：服务状态不可用\n' "$unit" ;;
    *) printf '  %s：%s\n' "$unit" "${load:-$state}" ;;
  esac

  local name flag port proto listeners ipv6_listeners result
  while (( $# >= 4 )); do
    name=$1 flag=$2 port=$3 proto=$4
    shift 4
    if [[ -z "$port" ]]; then
      result='端口未知'
    elif ! listeners=$(LC_ALL=C ss -4 -Hlnp "-$flag" "sport = :$port" 2>/dev/null); then
      result='监听信息不可用'
    else
      # Dual-stack sockets appear only in the IPv6 socket list.
      if ipv6_listeners=$(LC_ALL=C ss -6 -Hlnpe "-$flag" "sport = :$port" 2>/dev/null); then
        listeners+=$(awk '$4 ~ /^(\*|\[::\]|\[::ffff:[0-9.]+\]):[0-9]+$/ &&
          /[[:space:]]v6only:0([[:space:]]|$)/' <<< "$ipv6_listeners")
      elif [[ -z "$listeners" ]]; then
        printf '    %s %s/%s：监听信息不可用\n' "$name" "$port" "$proto"
        continue
      fi
      if [[ -z "$listeners" ]]; then
        result='没有 IPv4 监听'
      elif [[ "$state" == active && "$pid" =~ ^[1-9][0-9]*$ && "$listeners" == *"pid=$pid,"* ]]; then
        result='IPv4 监听已核对（由服务主进程持有）'
      else
        result='有 IPv4 监听，但归属未核对'
      fi
    fi
    printf '    %s %s/%s：%s\n' "$name" "${port:-?}" "$proto" "$result"
  done
}

show_kernel_setting() {
  local key=$1 value
  if ! value=$(LC_ALL=C sysctl -n "$key" 2>/dev/null) || [[ ! "$value" =~ ^[A-Za-z0-9_-]+$ ]]; then
    value='不可用'
  fi
  printf '  %s = %s\n' "$key" "$value"
}

show_certificate_status() {
  local cert=$1 expiry
  if [[ -f "$cert" && -r "$cert" ]] &&
     expiry=$(LC_ALL=C openssl x509 -in "$cert" -noout -enddate 2>/dev/null) &&
     [[ "$expiry" =~ ^notAfter=[A-Za-z0-9:[:space:]]+$ ]]; then
    printf '  HY2 / TUIC / AnyTLS 共享证书到期：%s\n' "${expiry#notAfter=}"
  else
    printf '  HY2 / TUIC / AnyTLS 共享证书到期：不可用（证书不存在、无法读取或 openssl 不可用）\n'
  fi
}

show_installed_component() {
  local name=$1 binary=$2 version=$3
  if [[ -f "$binary" && -x "$binary" ]]; then
    printf '  %s：程序已安装；上次部署版本：%s\n' "$name" "$version"
  else
    printf '  %s：可执行文件缺失或不可用\n' "$name"
  fi
}

show_status() {
  local installed_xray='未知' installed_hy2='未知' installed_sing_box='未知'
  printf '%s\n' '本机状态（只读）：未探测公网、云安全组或客户端认证，不输出凭据。'
  if load_deployment_manifest "$DEPLOYMENT_MANIFEST"; then
    printf '%s\n' '端口来源：上次部署清单。'
  elif validate_ports 2>/dev/null; then
    printf '%s\n' '上次部署清单不可用，按环境变量或默认端口检查。若曾自定义端口，请显式传入。'
  else
    printf '%s\n' '上次部署清单不可用且端口变量无效，跳过监听检查。'
    PORT='' TUIC_PORT='' ANYTLS_PORT=''
  fi
  printf '%s\n' '组件：'
  show_installed_component Xray /usr/local/bin/xray "$installed_xray"
  show_installed_component 'Hysteria 2' /usr/local/bin/hysteria "$installed_hy2"
  show_installed_component sing-box /usr/local/bin/tuic-sing-box "$installed_sing_box"
  printf '%s\n' '服务和监听：'
  show_service_status xray.service VLESS t "$PORT" tcp
  show_service_status hysteria.service HY2 u "$PORT" udp
  show_service_status tuic-sing-box.service TUIC u "$TUIC_PORT" udp AnyTLS t "$ANYTLS_PORT" tcp
  printf '%s\n' '内核设置（当前值，缓冲区单位为字节）：'
  show_kernel_setting net.ipv4.tcp_congestion_control
  show_kernel_setting net.core.rmem_max
  show_kernel_setting net.core.wmem_max
  show_certificate_status "$HY2_DIR/server.crt"
}

if (( $# > 1 )); then
  err "参数过多，请查看 --help"; exit 64
fi
case "${1---install}" in
  --help|-h) usage; exit 0 ;;
  --plan|--dry-run) validate_inputs || exit 1; show_plan; exit 0 ;;
  --status) show_status; exit 0 ;;
  --install) ;;
  *) err "未知参数，请查看 --help"; exit 64 ;;
esac

(( EUID == 0 )) || { err "安装请用 root 运行；可先使用 --plan 预览"; exit 1; }
validate_inputs || exit 1

for cmd in systemctl ss flock sysctl; do
  command -v "$cmd" >/dev/null || { err "需要 $cmd"; exit 1; }
done
[[ -d /run/systemd/system ]] || { err "需要运行中的 systemd"; exit 1; }
exec 9>/run/lock/vps-install.lock
flock -n 9 || { err "已有安装或更新正在运行"; exit 1; }
if [[ -e "$DEPLOYMENT_DIR" || -L "$DEPLOYMENT_DIR" ]]; then
  [[ -d "$DEPLOYMENT_DIR" && ! -L "$DEPLOYMENT_DIR" &&
     $(stat -c '%u:%a' -- "$DEPLOYMENT_DIR") == 0:700 ]] ||
    { err "部署清单目录必须是 root 所有的 0700 目录：$DEPLOYMENT_DIR"; exit 1; }
fi

check_port() {
  local protocol=$1 unit=$2 port=${3:-$PORT} pid listeners line
  listeners=$(ss -Hlnp "-$protocol" "sport = :${port}")
  [[ -n "$listeners" ]] || return 0
  pid=$(systemctl show -p MainPID --value "$unit" || true)
  while IFS= read -r line; do
    if [[ ! "$pid" =~ ^[1-9][0-9]*$ || "$line" != *"pid=$pid,"* ]]; then
      err "${port} 端口（-$protocol）已被 $unit 之外的进程占用"
      return 1
    fi
  done <<< "$listeners"
}
check_port t xray.service
check_port u hysteria.service
check_port u tuic-sing-box.service "$TUIC_PORT"
check_port t tuic-sing-box.service "$ANYTLS_PORT"

# BBR can be built into the kernel or provided by a loadable module.
if [[ " $(sysctl -n net.ipv4.tcp_available_congestion_control) " != *" bbr "* ]]; then
  command -v modprobe >/dev/null && modprobe tcp_bbr \
    || { err "无法加载 TCP BBR，请检查内核及 tcp_bbr 模块"; exit 1; }
fi
[[ " $(sysctl -n net.ipv4.tcp_available_congestion_control) " == *" bbr "* ]] \
  || { err "当前内核不支持 TCP BBR"; exit 1; }

# ---------- arch ----------
case "$(uname -m)" in
  x86_64)  XRAY_ARCH=64; HY2_ARCH=amd64 ;;
  aarch64) XRAY_ARCH=arm64-v8a; HY2_ARCH=arm64 ;;
  armv7l)  XRAY_ARCH=armv7; HY2_ARCH=arm ;;
  *) err "不支持的架构: $(uname -m)"; exit 1 ;;
esac

# ---------- dependencies ----------
missing=()
for cmd in curl unzip qrencode openssl python3 tar; do
  command -v "$cmd" >/dev/null || missing+=("$cmd")
done
if ((${#missing[@]})); then
  if command -v apt-get >/dev/null 2>&1; then
    apt-get update -qq && apt-get install -y -qq "${missing[@]}" >/dev/null
  elif command -v dnf >/dev/null 2>&1; then
    dnf install -y "${missing[@]}" >/dev/null
  elif command -v yum >/dev/null 2>&1; then
    yum install -y "${missing[@]}" >/dev/null
  else
    err "请先安装依赖：${missing[*]}"; exit 1
  fi
fi
for cmd in "${missing[@]}"; do
  command -v "$cmd" >/dev/null || { err "需要 $cmd"; exit 1; }
done

# ---------- public IPv4 and verified downloads ----------
if [[ -z "$SERVER_IP" ]]; then
  SERVER_IP=$(curl -4 -fsS --max-time 10 https://api.ipify.org \
    || curl -4 -fsS --max-time 10 https://api.ip.sb/ip \
    || curl -4 -fsS --max-time 10 https://ipinfo.io/ip \
    || true)
fi
SERVER_IP=$(python3 -c 'import ipaddress, sys; print(ipaddress.IPv4Address(sys.argv[1].strip()))' "$SERVER_IP" 2>/dev/null) \
  || { err "无法获取有效 IPv4 地址，可以显式设置 SERVER_IP"; exit 1; }

TMP=$(mktemp -d)
trap 'rm -rf -- "$TMP"' EXIT
cd "$TMP"

download_release() {
  local repo=$1 tag=$2 asset=$3 out=$4 endpoint=latest metadata version digest url
  if [[ -n "$tag" ]]; then endpoint="tags/${tag//\//%2F}"; fi
  metadata=$(curl -fsSL --max-time 30 "https://api.github.com/repos/$repo/releases/$endpoint" | python3 -c '
import json, sys
release = json.load(sys.stdin)
asset = next((item for item in release["assets"] if item["name"] == sys.argv[1]), {})
print(release["tag_name"], asset.get("digest") or "-", asset.get("browser_download_url") or "-")
' "$asset") || { err "读取 $repo 发布信息失败"; return 1; }
  read -r version digest url <<< "$metadata"
  local tag_pattern='^v[0-9][A-Za-z0-9._-]{0,120}$'
  if [[ "$repo" == apernet/hysteria ]]; then tag_pattern='^app/v[0-9][A-Za-z0-9._-]{0,120}$'; fi
  [[ "$version" =~ $tag_pattern ]] || { err "$repo 发布标签格式无效"; return 1; }
  [[ "$digest" =~ ^sha256:[a-fA-F0-9]{64}$ && "$url" == https://github.com/* ]] \
    || { err "找不到 $repo $version 的 $asset 或 SHA-256 摘要"; return 1; }
  curl -fsSL --retry 3 --max-time 120 -o "$out" "$url" || return 1
  printf '%s  %s\n' "${digest#sha256:}" "$out" | sha256sum -c - >/dev/null \
    || { err "$asset SHA-256 校验失败"; return 1; }
  download_version=$version
  log "$repo $version 下载并校验完成"
}

download_release XTLS/Xray-core "${XRAY_VERSION:+v${XRAY_VERSION#v}}" "Xray-linux-${XRAY_ARCH}.zip" xray.zip
xray_release=$download_version
unzip -q xray.zip -d xray-release
chmod 755 xray-release/xray
download_release apernet/hysteria "${HY2_VERSION:+app/v${HY2_VERSION#v}}" "hysteria-linux-${HY2_ARCH}" hysteria
hy2_release=$download_version
SING_TAG=${SING_BOX_VERSION:+v${SING_BOX_VERSION#v}}
if [[ -z "$SING_TAG" ]]; then
  SING_TAG=$(curl -fsSL --max-time 30 https://api.github.com/repos/SagerNet/sing-box/releases/latest | python3 -c 'import json,sys; print(json.load(sys.stdin)["tag_name"])')
fi
[[ "$SING_TAG" =~ ^v[0-9][A-Za-z0-9._-]*$ ]] || { err "sing-box 版本格式无效"; exit 1; }
SING_ARCH=$HY2_ARCH
[[ "$SING_ARCH" != arm ]] || SING_ARCH=armv7
SING_ASSET="sing-box-${SING_TAG#v}-linux-${SING_ARCH}"
download_release SagerNet/sing-box "$SING_TAG" "$SING_ASSET.tar.gz" sing-box.tar.gz
sing_release=$download_version
mkdir sing-box-release
tar -xzf sing-box.tar.gz -C sing-box-release --strip-components=1 "$SING_ASSET/sing-box"
chmod 755 sing-box-release/sing-box

# ---------- keys ----------
UUID=$(xray-release/xray uuid 2>/dev/null || cat /proc/sys/kernel/random/uuid)
KEYS=$(xray-release/xray x25519)
PRIVATE_KEY=$(printf '%s\n' "$KEYS" | sed -nE 's/^Private(Key| key):[[:space:]]*([^[:space:]]+).*/\2/p')
PUBLIC_KEY=$(printf '%s\n' "$KEYS" | sed -nE 's/^(PublicKey|Public key|Password|Password \(PublicKey\)):[[:space:]]*([^[:space:]]+).*/\2/p')
[ -n "$PRIVATE_KEY" ] && [ -n "$PUBLIC_KEY" ] || { err "生成 Reality 密钥失败"; exit 1; }
SHORT_ID=$(head -c 8 /dev/urandom | od -An -tx1 | tr -d ' \n')
log "密钥已生成"

# ---------- config ----------
XRAY_GROUP=$(id -gn nobody)
cat > config.json <<EOF
{
  "log": { "loglevel": "warning" },
  "inbounds": [
    {
      "listen": "0.0.0.0",
      "port": ${PORT},
      "protocol": "vless",
      "settings": {
        "clients": [ { "id": "${UUID}", "flow": "xtls-rprx-vision" } ],
        "decryption": "none"
      },
      "streamSettings": {
        "network": "tcp",
        "security": "reality",
        "realitySettings": {
          "minClientVer": "1.8.2",
          "dest": "${DEST}",
          "serverNames": ["${SNI}"],
          "privateKey": "${PRIVATE_KEY}",
          "shortIds": ["${SHORT_ID}"]
        }
      },
      "sniffing": {
        "enabled": true,
        "destOverride": ["http", "tls"]
      }
    }
  ],
  "outbounds": [ { "protocol": "freedom", "tag": "direct" } ]
}
EOF
xray-release/xray run -test -config config.json > xray-check.log 2>&1 \
  || { err "Xray 新配置校验失败，请检查版本、端口和 Reality 参数"; exit 1; }

# ---------- systemd ----------
cat > xray.service <<'EOF'
[Unit]
Description=Xray Service
After=network.target nss-lookup.target

[Service]
User=nobody
CapabilityBoundingSet=CAP_NET_ADMIN CAP_NET_BIND_SERVICE
AmbientCapabilities=CAP_NET_ADMIN CAP_NET_BIND_SERVICE
NoNewPrivileges=true
ExecStart=/usr/local/bin/xray run -config /usr/local/etc/xray/config.json
Restart=on-failure
RestartPreventExitStatus=23

[Install]
WantedBy=multi-user.target
EOF

# ---------- Hysteria 2 config and service ----------
HY2_PASSWORD=$(openssl rand -hex 32)
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -days 3650 \
  -subj "/CN=${HY2_SNI}" -addext "subjectAltName=DNS:${HY2_SNI}" \
  -keyout server.key -out server.crt >/dev/null 2>&1 \
  || { err "HY2 证书生成失败"; exit 1; }
HY2_FINGERPRINT=$(openssl x509 -noout -fingerprint -sha256 -in server.crt | sed 's/^[^=]*=//; s/://g' | tr 'A-F' 'a-f')
cat > hy2.yaml <<EOF
listen: 0.0.0.0:${PORT}
tls:
  cert: ${HY2_DIR}/server.crt
  key: ${HY2_DIR}/server.key
auth:
  type: password
  password: "${HY2_PASSWORD}"
quic:
  initStreamReceiveWindow: 33554432
  maxStreamReceiveWindow: 33554432
  initConnReceiveWindow: 134217728
  maxConnReceiveWindow: 134217728
EOF
cat > hysteria.service <<EOF
[Unit]
Description=Hysteria 2 Service
After=network.target

[Service]
User=nobody
Group=${XRAY_GROUP}
AmbientCapabilities=CAP_NET_BIND_SERVICE
CapabilityBoundingSet=CAP_NET_BIND_SERVICE
NoNewPrivileges=true
PrivateTmp=true
ProtectHome=true
ProtectSystem=strict
ExecStart=/usr/local/bin/hysteria server -c /usr/local/etc/xray/hy2/config.yaml
Restart=on-failure
RestartSec=2

[Install]
WantedBy=multi-user.target
EOF

# TUIC shares the TLS certificate with Hysteria and uses independent credentials.
TUIC_UUID=$(cat /proc/sys/kernel/random/uuid)
TUIC_PASSWORD=$(openssl rand -hex 32)
ANYTLS_PASSWORD=$(openssl rand -hex 32)
cat > tuic.json <<EOF
{"log":{"level":"warn"},"inbounds":[{"type":"tuic","listen":"0.0.0.0","listen_port":${TUIC_PORT},"users":[{"uuid":"${TUIC_UUID}","password":"${TUIC_PASSWORD}"}],"congestion_control":"bbr","tls":{"enabled":true,"alpn":["h3"],"certificate_path":"${HY2_DIR}/server.crt","key_path":"${HY2_DIR}/server.key"}},{"type":"anytls","listen":"0.0.0.0","listen_port":${ANYTLS_PORT},"users":[{"name":"user","password":"${ANYTLS_PASSWORD}"}],"tls":{"enabled":true,"certificate_path":"${HY2_DIR}/server.crt","key_path":"${HY2_DIR}/server.key"}}]}
EOF
sed "s|${HY2_DIR}/server.crt|${TMP}/server.crt|g; s|${HY2_DIR}/server.key|${TMP}/server.key|g" tuic.json > tuic-check.json
sing-box-release/sing-box check -c tuic-check.json || { err "TUIC 或 AnyTLS 配置校验失败"; exit 1; }
cat > tuic-sing-box.service <<EOF
[Unit]
Description=TUIC sing-box service
After=network-online.target

[Service]
User=nobody
Group=${XRAY_GROUP}
NoNewPrivileges=true
ProtectSystem=strict
ProtectHome=true
PrivateTmp=true
AmbientCapabilities=CAP_NET_BIND_SERVICE
CapabilityBoundingSet=CAP_NET_BIND_SERVICE
ExecStart=/usr/local/bin/tuic-sing-box run -c /usr/local/etc/xray/tuic/config.json
Restart=on-failure
RestartSec=2

[Install]
WantedBy=multi-user.target
EOF

# ---------- staged client files ----------
LINK="vless://${UUID}@${SERVER_IP}:${PORT}?encryption=none&flow=xtls-rprx-vision&security=reality&sni=${SNI}&fp=chrome&pbk=${PUBLIC_KEY}&sid=${SHORT_ID}&type=tcp#${NAME}"
HY2_LINK="hysteria2://${HY2_PASSWORD}@${SERVER_IP}:${PORT}/?sni=${HY2_SNI}&insecure=0&pinSHA256=${HY2_FINGERPRINT}#${HY2_NAME}"
TUIC_LINK="tuic://${TUIC_UUID}:${TUIC_PASSWORD}@${SERVER_IP}:${TUIC_PORT}?sni=${HY2_SNI}&alpn=h3&congestion_control=bbr&pinSHA256=${HY2_FINGERPRINT}#${NAME}-tuic"
ANYTLS_LINK="anytls://${ANYTLS_PASSWORD}@${SERVER_IP}:${ANYTLS_PORT}?sni=${HY2_SNI}&pinSHA256=${HY2_FINGERPRINT}#${NAME}-anytls"

printf '%s' "$LINK" | qrencode -o vless-qr.png -s 8
printf '%s' "$HY2_LINK" | qrencode -o hy2-qr.png -s 8
printf '%s' "$TUIC_LINK" | qrencode -o tuic-qr.png -s 8
printf '%s' "$ANYTLS_LINK" | qrencode -o anytls-qr.png -s 8
cat > clash.yaml <<EOF
mixed-port: 7890
allow-lan: false
mode: rule
log-level: info
dns:
  enable: true
  ipv6: false
  enhanced-mode: fake-ip
  fake-ip-range: 198.18.0.1/16
  fake-ip-filter:
    - '+.lan'
    - '+.local'
    - '+.localhost'
    - '+.home.arpa'
  default-nameserver:
    - 223.5.5.5
    - 119.29.29.29
  nameserver:
    - 'https://1.1.1.1/dns-query#PROXY'
    - 'https://8.8.8.8/dns-query#PROXY'
  nameserver-policy:
    'geosite:cn': &cn-dns
      - https://dns.alidns.com/dns-query
      - https://doh.pub/dns-query
    '+.cn': *cn-dns
    '+.lan': system
    '+.local': system
    '+.localhost': system
    '+.home.arpa': system
proxies:
  - name: "${NAME}"
    type: vless
    server: ${SERVER_IP}
    port: ${PORT}
    uuid: ${UUID}
    network: tcp
    tls: true
    udp: true
    flow: xtls-rprx-vision
    servername: "${SNI}"
    client-fingerprint: chrome
    reality-opts:
      public-key: "${PUBLIC_KEY}"
      short-id: "${SHORT_ID}"
      support-x25519mlkem768: true
  - name: "${HY2_NAME}"
    type: hysteria2
    server: ${SERVER_IP}
    port: ${PORT}
    password: "${HY2_PASSWORD}"
    sni: "${HY2_SNI}"
    fingerprint: "${HY2_FINGERPRINT}"
    skip-cert-verify: false
    initial-stream-receive-window: 33554432
    max-stream-receive-window: 33554432
    initial-connection-receive-window: 134217728
    max-connection-receive-window: 134217728
  - name: "${NAME}-tuic"
    type: tuic
    server: ${SERVER_IP}
    port: ${TUIC_PORT}
    uuid: "${TUIC_UUID}"
    password: "${TUIC_PASSWORD}"
    sni: "${HY2_SNI}"
    fingerprint: "${HY2_FINGERPRINT}"
    skip-cert-verify: false
    alpn: [h3]
    congestion-controller: bbr
    udp-relay-mode: native
  - name: "${NAME}-anytls"
    type: anytls
    server: ${SERVER_IP}
    port: ${ANYTLS_PORT}
    password: "${ANYTLS_PASSWORD}"
    sni: "${HY2_SNI}"
    fingerprint: "${HY2_FINGERPRINT}"
    skip-cert-verify: false
    client-fingerprint: chrome
    udp: true
proxy-groups:
  - name: PROXY
    type: select
    proxies:
      - "${NAME}"
      - "${HY2_NAME}"
      - "${NAME}-tuic"
      - "${NAME}-anytls"
      - DIRECT
rules:
  - IP-CIDR,${SERVER_IP}/32,DIRECT,no-resolve
  - GEOIP,LAN,DIRECT,no-resolve
  - DOMAIN-SUFFIX,lan,DIRECT
  - DOMAIN-SUFFIX,local,DIRECT
  - DOMAIN-SUFFIX,localhost,DIRECT
  - DOMAIN-SUFFIX,home.arpa,DIRECT
  - DOMAIN-SUFFIX,cn,DIRECT
  - GEOSITE,CN,DIRECT
  - GEOIP,CN,DIRECT
  - MATCH,PROXY
EOF

# A failed rollback must never destroy the only copies of the old credentials.
CONFIG_DIR=/usr/local/etc/xray
CLIENT_DIR=/root/vpn
published=() original_exists=() previously_active=() enable_attempts=()
activated=0 committed=0
sysctl_applied=0
bbr_applied=0
previous_rmem=$(sysctl -n net.core.rmem_max)
previous_wmem=$(sysctl -n net.core.wmem_max)
previous_tcp_congestion=$(sysctl -n net.ipv4.tcp_congestion_control)
pending_file=''
recovery_dir=''
for unit in xray.service hysteria.service tuic-sing-box.service; do
  if systemctl is-active --quiet "$unit"; then previously_active+=("$unit"); fi
done

cleanup() {
  local status=$? failed=0 i target restore_dir unit
  trap - EXIT
  trap '' INT TERM
  set +e
  if [[ -n "$pending_file" ]]; then rm -f -- "$pending_file" || failed=1; fi
  if (( ! committed && ${#published[@]} )); then
    err "部署未完成，正在恢复原文件和服务状态"
    if (( activated )); then
      systemctl stop xray.service hysteria.service tuic-sing-box.service || failed=1
      for unit in "${enable_attempts[@]}"; do systemctl disable "$unit" || failed=1; done
    fi
    for ((i=${#published[@]}-1; i>=0; i--)); do
      target=${published[i]}
      if (( original_exists[i] )); then
        # Stage the restore on the target filesystem. Do not truncate a working
        # destination (or follow its symlink) if a backup is missing or invalid.
        restore_dir=$(mktemp -d -- "${target}.restore.XXXXXXXX") || { failed=1; continue; }
        if ! cp -aT -- "$recovery_dir/$i" "$restore_dir/original" ||
           ! mv -fT -- "$restore_dir/original" "$target"; then
          failed=1
        fi
        rm -rf -- "$restore_dir" || failed=1
      else
        rm -f -- "$target" || failed=1
      fi
    done
    if (( sysctl_applied )); then
      sysctl -w "net.core.rmem_max=${previous_rmem}" "net.core.wmem_max=${previous_wmem}" >/dev/null || failed=1
    fi
    if (( bbr_applied )); then
      sysctl -w "net.ipv4.tcp_congestion_control=${previous_tcp_congestion}" >/dev/null || failed=1
    fi
    if (( activated )); then
      systemctl daemon-reload || failed=1
      for unit in "${previously_active[@]}"; do systemctl start "$unit" || failed=1; done
    fi
  fi
  rm -rf -- "$TMP"
  if (( failed )); then
    err "自动恢复未完全成功。旧文件和恢复清单保留在：$recovery_dir"
    err "请以 root 查看 manifest.tsv、state.txt 及服务日志；恢复确认前勿删除备份或重新运行安装。"
    exit 1
  fi
  if [[ -n "$recovery_dir" ]]; then
    rm -rf -- "$recovery_dir" || { err "清理私有备份失败，请检查：$recovery_dir"; exit 1; }
  fi
  exit "$status"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

# Keep recovery snapshots separate from downloaded binaries and newly minted
# keys in TMP. A failed restore (or abrupt kill) leaves a private disk copy.
mkdir -p /var/backups
recovery_dir=$(mktemp -d /var/backups/vps-recovery.XXXXXXXX)
printf 'index\toriginal\ttarget\n' > "$recovery_dir/manifest.tsv"
{
  printf 'net.core.rmem_max=%s\nnet.core.wmem_max=%s\nnet.ipv4.tcp_congestion_control=%s\n' \
    "$previous_rmem" "$previous_wmem" "$previous_tcp_congestion"
  printf 'previously_active: %s\n' "${previously_active[*]:-(none)}"
} > "$recovery_dir/state.txt"

publish_file() {
  local source=$1 target=$2 mode=$3 group=${4:-root} i=${#published[@]} existed=0 action=absent
  if [[ -e "$target" || -L "$target" ]]; then
    [[ -f "$target" || -L "$target" ]] || { err "目标不是文件：$target"; return 1; }
    cp -aT -- "$target" "$recovery_dir/$i"
    existed=1 action=backup
  fi
  printf '%s\t%s\t%s\n' "$i" "$action" "$target" >> "$recovery_dir/manifest.tsv"
  pending_file=$(mktemp "${target}.new.XXXXXXXX")
  install -o root -g "$group" -m "$mode" -- "$source" "$pending_file"
  original_exists+=("$existed")
  published+=("$target")
  mv -fT -- "$pending_file" "$target"
  pending_file=''
}

mkdir -p /usr/local/bin /usr/local/share/xray
install -d -o root -g "$XRAY_GROUP" -m 750 "$CONFIG_DIR" "$HY2_DIR" "$CONFIG_DIR/tuic"
install -d -o root -g root -m 700 "$CLIENT_DIR"
publish_file xray-release/xray /usr/local/bin/xray 755
publish_file hysteria /usr/local/bin/hysteria 755
publish_file sing-box-release/sing-box /usr/local/bin/tuic-sing-box 755
for file in geoip.dat geosite.dat; do
  if [[ -f "xray-release/$file" ]]; then publish_file "xray-release/$file" "/usr/local/share/xray/$file" 644; fi
done
publish_file config.json "$CONFIG_DIR/config.json" 640 "$XRAY_GROUP"
publish_file hy2.yaml "$HY2_DIR/config.yaml" 640 "$XRAY_GROUP"
publish_file server.key "$HY2_DIR/server.key" 640 "$XRAY_GROUP"
publish_file server.crt "$HY2_DIR/server.crt" 644
publish_file xray.service /etc/systemd/system/xray.service 644
publish_file hysteria.service /etc/systemd/system/hysteria.service 644
publish_file tuic.json "$CONFIG_DIR/tuic/config.json" 640 "$XRAY_GROUP"
publish_file tuic-sing-box.service /etc/systemd/system/tuic-sing-box.service 644

# Never downsize a host that already has a larger per-socket UDP buffer cap.
[[ "$previous_rmem" =~ ^[0-9]+$ && "$previous_wmem" =~ ^[0-9]+$ ]] \
  || { err "无法读取 UDP 缓冲区上限"; exit 1; }
rmem_target=$(( previous_rmem > 33554432 ? previous_rmem : 33554432 ))
wmem_target=$(( previous_wmem > 33554432 ? previous_wmem : 33554432 ))
cat > udp-buffers.conf <<EOF
net.core.rmem_max = ${rmem_target}
net.core.wmem_max = ${wmem_target}
EOF
mkdir -p /etc/sysctl.d
publish_file udp-buffers.conf /etc/sysctl.d/90-vps-udp-buffers.conf 644
sysctl_applied=1
sysctl -w "net.core.rmem_max=$rmem_target" "net.core.wmem_max=$wmem_target" >/dev/null
[[ $(sysctl -n net.core.rmem_max) == "$rmem_target" && $(sysctl -n net.core.wmem_max) == "$wmem_target" ]] \
  || { err "UDP 缓冲区上限未生效"; exit 1; }

printf '%s\n' 'tcp_bbr' > tcp-bbr-module.conf
printf '%s\n' 'net.ipv4.tcp_congestion_control = bbr' > tcp-bbr.conf
mkdir -p /etc/modules-load.d
publish_file tcp-bbr-module.conf /etc/modules-load.d/90-vps-tcp-bbr.conf 644
publish_file tcp-bbr.conf /etc/sysctl.d/90-vps-tcp-bbr.conf 644
bbr_applied=1
sysctl -w net.ipv4.tcp_congestion_control=bbr >/dev/null
[[ $(sysctl -n net.ipv4.tcp_congestion_control) == bbr ]] \
  || { err "TCP BBR 未生效"; exit 1; }

listening() {
  local protocol=$1 unit=$2 port=${3:-$PORT} pid listeners
  systemctl is-active --quiet "$unit" || return 1
  pid=$(systemctl show -p MainPID --value "$unit") || return 1
  listeners=$(ss -Hlnp "-$protocol" "sport = :${port}") || return 1
  [[ "$pid" =~ ^[1-9][0-9]*$ && "$listeners" == *"pid=$pid,"* ]]
}

activated=1
systemctl daemon-reload
systemctl restart xray.service hysteria.service tuic-sing-box.service
for ((attempt=0; attempt<10; attempt++)); do
  if listening t xray.service && listening u hysteria.service && listening u tuic-sing-box.service "$TUIC_PORT" && listening t tuic-sing-box.service "$ANYTLS_PORT"; then break; fi
  sleep 1
done
if ! listening t xray.service || ! listening u hysteria.service || ! listening u tuic-sing-box.service "$TUIC_PORT" || ! listening t tuic-sing-box.service "$ANYTLS_PORT"; then
  err "代理端口未就绪，检查 journalctl -u xray -u hysteria -u tuic-sing-box"
  exit 1
fi
for unit in xray.service hysteria.service tuic-sing-box.service; do
  if ! systemctl is-enabled --quiet "$unit"; then
    printf 'enable_attempt: %s\n' "$unit" >> "$recovery_dir/state.txt"
    enable_attempts+=("$unit")
    systemctl enable "$unit"
  fi
done
for file in clash.yaml vless-qr.png hy2-qr.png tuic-qr.png anytls-qr.png; do
  publish_file "$file" "$CLIENT_DIR/$file" 600
done
install -d -o root -g root -m 700 -- "$DEPLOYMENT_DIR"
printf 'vps-install-1\t%s\t%s\t%s\t%s\t%s\t%s\n' \
  "$PORT" "$TUIC_PORT" "$ANYTLS_PORT" "$xray_release" "$hy2_release" "$sing_release" > deployment.tsv
publish_file deployment.tsv "$DEPLOYMENT_MANIFEST" 600
committed=1

# The service/client transaction is committed. A firewall failure must not undo
# a working local deployment, rotate keys again, or silently claim success.
configure_firewall() {
  local LC_ALL=C backend='' status saved failed=0 rule routes iface zone state rc
  local -a rules=("$PORT/tcp" "$PORT/udp" "$TUIC_PORT/udp" "$ANYTLS_PORT/tcp") scope
  if command -v ufw >/dev/null; then
    status=$(LC_ALL=C ufw status) || { err "无法读取 UFW 状态"; return 1; }
    case "${status%%$'\n'*}" in
      'Status: active') backend=ufw ;;
      'Status: inactive') ;;
      *) err "UFW 状态未知，不切换至其他后端"; return 1 ;;
    esac
  fi
  if command -v firewall-cmd >/dev/null; then
    if state=$(LC_ALL=C firewall-cmd --state 2>&1); then
      [[ "$state" == running ]] || { err "firewalld 状态未知：$state"; return 1; }
      [[ -z "$backend" ]] || { err "UFW 与 firewalld 同时运行，需手工核对规则"; return 1; }
      backend=firewalld
    elif [[ "$state" != 'not running' ]]; then
      err "无法读取 firewalld 状态，不切换至其他后端"; return 1
    fi
  fi
  if [[ "$backend" == ufw ]]; then
    for rule in "${rules[@]}"; do
      LC_ALL=C ufw allow "$rule" >/dev/null || { err "UFW 未能添加 $rule"; failed=1; }
    done
    status=$(LC_ALL=C ufw status) && saved=$(LC_ALL=C ufw show added) ||
      { err "无法核验 UFW 的运行或已保存规则"; return 1; }
    for rule in "${rules[@]}"; do
      # IPv4, unrestricted inbound ALLOW. Do not mistake a v6/outbound/source-
      # restricted line for the intended rule. Unexpected formats fail closed.
      awk -v r="$rule" '$1==r && $2=="ALLOW" && ($3=="Anywhere" || ($3=="IN" && $4=="Anywhere")) {ok=1} END {exit !ok}' <<< "$status" &&
        awk -v r="$rule" '$1=="ufw" && $2=="allow" && $3==r && (NF==3 || $4=="comment") {ok=1} END {exit !ok}' <<< "$saved" ||
        { err "UFW 未核实 $rule 的运行及持久规则"; failed=1; }
    done
    [[ "$(systemctl is-enabled ufw.service)" == enabled ]] ||
      { err "未确认 ufw.service 已持久启用"; failed=1; }
  elif [[ "$backend" == firewalld ]]; then
    # Inspect only local routes. Never guess a management/internal zone on a
    # multihomed server, or reload (and discard) unrelated runtime changes.
    routes=$(ip -o -4 route show default) || { err "无法读取本机 IPv4 默认路由"; return 1; }
    iface=$(awk '{for(i=1;i<NF;i++) if($i=="dev") seen[$(i+1)]=1} END{for(k in seen) print k}' <<< "$routes")
    [[ -n "$iface" && "$iface" != *$'\n'* ]] || { err "无法唯一确定 IPv4 出口接口，请手工选择防火墙区域"; return 1; }
    if ! zone=$(LC_ALL=C firewall-cmd --get-zone-of-interface="$iface"); then
      [[ "$zone" == 'no zone' ]] || { err "无法确定接口 $iface 的防火墙区域"; return 1; }
    fi
    if [[ "$zone" == 'no zone' ]]; then
      zone=$(firewall-cmd --get-default-zone) || { err "无法读取默认防火墙区域"; return 1; }
    fi
    [[ "$zone" =~ ^[[:alnum:]_-]+$ ]] || { err "无效的 firewalld 区域"; return 1; }
    log "在 IPv4 接口 $iface 对应的 firewalld 区域 $zone 核对规则。"
    for state in runtime permanent; do
      scope=("--zone=$zone")
      [[ "$state" == runtime ]] || scope+=(--permanent)
      for rule in "${rules[@]}"; do
        if ! firewall-cmd "${scope[@]}" --add-port="$rule" >/dev/null ||
           ! firewall-cmd "${scope[@]}" --query-port="$rule" >/dev/null; then
          err "firewalld $zone/$state 未核实 $rule"; failed=1
        fi
      done
    done
    [[ "$(systemctl is-enabled firewalld.service)" == enabled ]] ||
      { err "未确认 firewalld.service 已持久启用"; failed=1; }
  elif systemctl is-active --quiet nftables.service; then
    err "使用原生 nftables，请在现有策略中手动核对并持久化规则"; return 1
  elif command -v iptables >/dev/null; then
    for rule in "${rules[@]}"; do
      scope=(INPUT -p "${rule#*/}" --dport "${rule%/*}" -j ACCEPT)
      if iptables -w 5 -C "${scope[@]}" 2>/dev/null; then continue; else rc=$?; fi
      if (( rc != 1 )) || ! iptables -w 5 -I "${scope[@]}" || ! iptables -w 5 -C "${scope[@]}"; then
        err "iptables 未核实 $rule"
      fi
    done
    err "仅检查/添加了运行时 IPv4 iptables 规则，未保存其他程序的规则；请手工核对持久化配置"
    return 1
  else
    err "未检测到可核验的主机防火墙；不等同于端口被阻断或已对外开放"; return 1
  fi
  (( failed == 0 ))
}

log "本机监听已核对：VLESS ${PORT}/tcp，HY2 ${PORT}/udp，TUIC ${TUIC_PORT}/udp，AnyTLS ${ANYTLS_PORT}/tcp。"
log "新凭据已生效，旧配置已失效；新配置和二维码见 ${CLIENT_DIR}/。"
log "TCP BBR 已启用；UDP 接收/发送缓冲上限分别为 ${rmem_target}/${wmem_target} 字节。"
if ! configure_firewall; then
  err "服务与新凭据已保留（退出码 2）。请手工核对并持久放行：${PORT}/tcp、${PORT}/udp、${TUIC_PORT}/udp、${ANYTLS_PORT}/tcp。"
  err "不要为了修防火墙重跑安装，否则凭据将再次更换。另需核对云安全组并用新配置实测连接。"
  exit 2
fi
log "已核对主机防火墙的运行及持久规则。云安全组、公网路径、四种协议的客户端认证均未实测。"
