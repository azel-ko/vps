#!/usr/bin/env bash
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

[ "$(id -u)" -eq 0 ] || { err "请用 root 运行"; exit 1; }

[[ "$PORT" =~ ^[0-9]{1,5}$ ]] && (( 10#$PORT >= 1 && 10#$PORT <= 65535 )) || { err "PORT 必须是 1-65535 的端口号"; exit 1; }
PORT=$((10#$PORT))
[[ "$TUIC_PORT" =~ ^[0-9]{1,5}$ ]] && (( 10#$TUIC_PORT >= 1 && 10#$TUIC_PORT <= 65535 )) || { err "TUIC_PORT 必须是 1-65535 的端口号"; exit 1; }
TUIC_PORT=$((10#$TUIC_PORT))
[[ "$ANYTLS_PORT" =~ ^[0-9]{1,5}$ ]] && (( 10#$ANYTLS_PORT >= 1 && 10#$ANYTLS_PORT <= 65535 )) || { err "ANYTLS_PORT 必须是 1-65535 的端口号"; exit 1; }
ANYTLS_PORT=$((10#$ANYTLS_PORT))
(( ANYTLS_PORT != PORT )) || { err "ANYTLS_PORT 与 VLESS TCP 端口冲突"; exit 1; }
(( TUIC_PORT != PORT )) || { err "TUIC_PORT 与 HY2 UDP 端口冲突"; exit 1; }
[[ -z "$SING_BOX_VERSION" || "${SING_BOX_VERSION#v}" =~ ^[0-9][A-Za-z0-9._-]*$ ]] || { err "SING_BOX_VERSION 格式无效"; exit 1; }
[[ "$DEST" =~ ^[A-Za-z0-9.-]+:[0-9]+$ ]] || { err "DEST 格式应为域名:端口"; exit 1; }
[[ "$SNI" =~ ^[A-Za-z0-9.-]+$ ]] || { err "SNI 格式无效"; exit 1; }
[[ "$NAME" =~ ^[A-Za-z0-9._-]+$ ]] || { err "NODE_NAME 仅支持字母、数字、点、下划线和连字符"; exit 1; }
[[ "$NAME" != PROXY && "$NAME" != DIRECT && "$NAME" != REJECT ]] || { err "NODE_NAME 与策略名冲突"; exit 1; }
[[ "$HY2_SNI" =~ ^[A-Za-z0-9.-]+$ ]] || { err "HY2_SNI 格式无效"; exit 1; }
[[ -z "$HY2_VERSION" || "${HY2_VERSION#v}" =~ ^[0-9][A-Za-z0-9._-]*$ ]] || { err "HY2_VERSION 格式无效"; exit 1; }
[[ -z "$XRAY_VERSION" || "${XRAY_VERSION#v}" =~ ^[0-9][A-Za-z0-9._-]*$ ]] || { err "XRAY_VERSION 格式无效"; exit 1; }

for cmd in systemctl ss flock sysctl; do
  command -v "$cmd" >/dev/null || { err "需要 $cmd"; exit 1; }
done
[[ -d /run/systemd/system ]] || { err "需要运行中的 systemd"; exit 1; }
exec 9>/run/lock/vps-install.lock
flock -n 9 || { err "已有安装或更新正在运行"; exit 1; }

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
  [[ "$digest" =~ ^sha256:[a-fA-F0-9]{64}$ && "$url" == https://github.com/* ]] \
    || { err "找不到 $repo $version 的 $asset 或 SHA-256 摘要"; return 1; }
  curl -fsSL --retry 3 --max-time 120 -o "$out" "$url" || return 1
  printf '%s  %s\n' "${digest#sha256:}" "$out" | sha256sum -c - >/dev/null \
    || { err "$asset SHA-256 校验失败"; return 1; }
  log "$repo $version 下载并校验完成"
}

download_release XTLS/Xray-core "${XRAY_VERSION:+v${XRAY_VERSION#v}}" "Xray-linux-${XRAY_ARCH}.zip" xray.zip
unzip -q xray.zip -d xray-release
chmod 755 xray-release/xray
download_release apernet/hysteria "${HY2_VERSION:+app/v${HY2_VERSION#v}}" "hysteria-linux-${HY2_ARCH}" hysteria
SING_TAG=${SING_BOX_VERSION:+v${SING_BOX_VERSION#v}}
if [[ -z "$SING_TAG" ]]; then
  SING_TAG=$(curl -fsSL --max-time 30 https://api.github.com/repos/SagerNet/sing-box/releases/latest | python3 -c 'import json,sys; print(json.load(sys.stdin)["tag_name"])')
fi
[[ "$SING_TAG" =~ ^v[0-9][A-Za-z0-9._-]*$ ]] || { err "sing-box 版本格式无效"; exit 1; }
SING_ARCH=$HY2_ARCH
[[ "$SING_ARCH" != arm ]] || SING_ARCH=armv7
SING_ASSET="sing-box-${SING_TAG#v}-linux-${SING_ARCH}"
download_release SagerNet/sing-box "$SING_TAG" "$SING_ASSET.tar.gz" sing-box.tar.gz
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
HY2_DIR=/usr/local/etc/xray/hy2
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
  initStreamReceiveWindow: 26843545
  maxStreamReceiveWindow: 26843545
  initConnReceiveWindow: 67108864
  maxConnReceiveWindow: 67108864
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
    initial-stream-receive-window: 26843545
    max-stream-receive-window: 26843545
    initial-connection-receive-window: 67108864
    max-connection-receive-window: 67108864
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

# Keep rollback copies private and discard them once both services are ready.
CONFIG_DIR=/usr/local/etc/xray
CLIENT_DIR=/root/vpn
published=() previously_active=() enable_attempts=()
activated=0 committed=0
sysctl_applied=0
bbr_applied=0
previous_rmem=$(sysctl -n net.core.rmem_max)
previous_wmem=$(sysctl -n net.core.wmem_max)
previous_tcp_congestion=$(sysctl -n net.ipv4.tcp_congestion_control)
pending_file=''
mkdir backup
for unit in xray.service hysteria.service tuic-sing-box.service; do
  if systemctl is-active --quiet "$unit"; then previously_active+=("$unit"); fi
done

cleanup() {
  local status=$? failed=0 i target
  trap - EXIT
  trap '' INT TERM
  set +e
  if [[ -n "$pending_file" ]]; then rm -f -- "$pending_file"; fi
  if (( ! committed && ${#published[@]} )); then
    err "部署未完成，正在恢复原文件和服务状态"
    if (( activated )); then
      systemctl stop xray.service hysteria.service tuic-sing-box.service || failed=1
      for unit in "${enable_attempts[@]}"; do systemctl disable "$unit" || failed=1; done
    fi
    for ((i=${#published[@]}-1; i>=0; i--)); do
      target=${published[i]}
      if [[ -e "backup/$i" || -L "backup/$i" ]]; then
        cp -aT -- "backup/$i" "$target" || failed=1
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
  if (( failed )); then err "自动恢复未完全成功，请检查服务日志和配置"; exit 1; fi
  exit "$status"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

publish_file() {
  local source=$1 target=$2 mode=$3 group=${4:-root} i=${#published[@]}
  if [[ -e "$target" || -L "$target" ]]; then cp -aT -- "$target" "backup/$i"; fi
  pending_file=$(mktemp "${target}.new.XXXXXXXX")
  install -o root -g "$group" -m "$mode" -- "$source" "$pending_file"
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

cat > udp-buffers.conf <<'EOF'
net.core.rmem_max = 16777216
net.core.wmem_max = 16777216
EOF
mkdir -p /etc/sysctl.d
publish_file udp-buffers.conf /etc/sysctl.d/90-vps-udp-buffers.conf 644
sysctl_applied=1
sysctl -w net.core.rmem_max=16777216 net.core.wmem_max=16777216 >/dev/null
[[ $(sysctl -n net.core.rmem_max) == 16777216 && $(sysctl -n net.core.wmem_max) == 16777216 ]] \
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
    enable_attempts+=("$unit")
    systemctl enable "$unit"
  fi
done
for file in clash.yaml vless-qr.png hy2-qr.png tuic-qr.png anytls-qr.png; do
  publish_file "$file" "$CLIENT_DIR/$file" 600
done
committed=1

# ---------- firewall (best effort) ----------
for protocol in tcp udp; do
  if command -v ufw >/dev/null && ufw status | grep -F 'Status: active' >/dev/null; then
    ufw allow "${PORT}/$protocol" >/dev/null || err "ufw 未能放行 ${PORT}/$protocol"
  elif command -v firewall-cmd >/dev/null && firewall-cmd --state >/dev/null 2>&1; then
    firewall-cmd --permanent --add-port="${PORT}/$protocol" >/dev/null && firewall-cmd --reload >/dev/null \
      || err "firewalld 未能放行 ${PORT}/$protocol"
  elif command -v iptables >/dev/null; then
    iptables -C INPUT -p "$protocol" --dport "$PORT" -j ACCEPT 2>/dev/null \
      || iptables -I INPUT -p "$protocol" --dport "$PORT" -j ACCEPT \
      || err "iptables 未能放行 ${PORT}/$protocol"
  fi
done

if command -v ufw >/dev/null && ufw status | grep -F 'Status: active' >/dev/null; then
  ufw allow "${TUIC_PORT}/udp" >/dev/null || err "ufw 未能放行 ${TUIC_PORT}/udp"
elif command -v firewall-cmd >/dev/null && firewall-cmd --state >/dev/null 2>&1; then
  firewall-cmd --permanent --add-port="${TUIC_PORT}/udp" >/dev/null && firewall-cmd --reload >/dev/null || err "firewalld 未能放行 ${TUIC_PORT}/udp"
elif command -v iptables >/dev/null; then
  iptables -C INPUT -p udp --dport "$TUIC_PORT" -j ACCEPT 2>/dev/null || iptables -I INPUT -p udp --dport "$TUIC_PORT" -j ACCEPT || err "iptables 未能放行 ${TUIC_PORT}/udp"
fi
if command -v ufw >/dev/null && ufw status | grep -F 'Status: active' >/dev/null; then
  ufw allow "${ANYTLS_PORT}/tcp" >/dev/null || err "ufw 未能放行 ${ANYTLS_PORT}/tcp"
elif command -v firewall-cmd >/dev/null && firewall-cmd --state >/dev/null 2>&1; then
  firewall-cmd --permanent --add-port="${ANYTLS_PORT}/tcp" >/dev/null && firewall-cmd --reload >/dev/null || err "firewalld 未能放行 ${ANYTLS_PORT}/tcp"
elif command -v iptables >/dev/null; then
  iptables -C INPUT -p tcp --dport "$ANYTLS_PORT" -j ACCEPT 2>/dev/null || iptables -I INPUT -p tcp --dport "$ANYTLS_PORT" -j ACCEPT || err "iptables 未能放行 ${ANYTLS_PORT}/tcp"
fi
log "VLESS 已监听 TCP ${PORT}，HY2 已监听 UDP ${PORT}，TUIC 已监听 UDP ${TUIC_PORT}，AnyTLS 已监听 TCP ${ANYTLS_PORT}。云安全组需同时放行。"
log "已生成新凭据，旧节点配置失效。"
log "在 ${CLIENT_DIR}/ 获取 clash.yaml 和四个节点二维码。"
