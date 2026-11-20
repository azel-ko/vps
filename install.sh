#!/usr/bin/env bash
# Xray VLESS + Reality and Hysteria 2 一键部署脚本
# 用法: curl -fsSL <raw-url>/install.sh | bash
set -euo pipefail

PORT="${PORT:-443}"
DEST="${DEST:-www.microsoft.com:443}"
SNI="${SNI:-www.microsoft.com}"
NAME="${NODE_NAME:-vps-reality}"
XRAY_VERSION="${XRAY_VERSION:-}"
HY2_VERSION="${HY2_VERSION:-}"
HY2_NAME="${NAME}-hy2"
HY2_SNI="${HY2_SNI:-hy2.local}"

log() { printf '\033[1;32m[+]\033[0m %s\n' "$*"; }
err() { printf '\033[1;31m[!]\033[0m %s\n' "$*" >&2; }

[ "$(id -u)" -eq 0 ] || { err "请用 root 运行"; exit 1; }

[[ "$PORT" =~ ^[0-9]+$ ]] && [ "$PORT" -ge 1 ] && [ "$PORT" -le 65535 ] || { err "PORT 必须是 1-65535 的端口号"; exit 1; }
[[ "$DEST" =~ ^[A-Za-z0-9.-]+:[0-9]+$ ]] || { err "DEST 格式应为域名:端口"; exit 1; }
[[ "$SNI" =~ ^[A-Za-z0-9.-]+$ ]] || { err "SNI 格式无效"; exit 1; }
[[ "$NAME" =~ ^[A-Za-z0-9._-]+$ ]] || { err "NODE_NAME 仅支持字母、数字、点、下划线和连字符"; exit 1; }
[[ "$HY2_SNI" =~ ^[A-Za-z0-9.-]+$ ]] || { err "HY2_SNI 格式无效"; exit 1; }
[[ -z "$HY2_VERSION" || "${HY2_VERSION#v}" =~ ^[0-9][A-Za-z0-9._-]*$ ]] || { err "HY2_VERSION 格式无效"; exit 1; }

# ---------- port occupied check ----------
if command -v ss >/dev/null 2>&1 && ss -tlnH "sport = :${PORT}" 2>/dev/null | grep -q .; then
  if ! pgrep -x xray >/dev/null 2>&1; then
    err "端口 ${PORT} 已被其他进程占用，请换 PORT 或先释放端口"; exit 1
  fi
fi
if command -v ss >/dev/null 2>&1 && ss -ulnH "sport = :${PORT}" 2>/dev/null | grep -q .; then
  if ! pgrep -x hysteria >/dev/null 2>&1; then
    err "UDP 端口 ${PORT} 已被其他进程占用，请换 PORT 或先释放端口"; exit 1
  fi
fi

# ---------- arch ----------
case "$(uname -m)" in
  x86_64)  XRAY_ARCH=64; HY2_ARCH=amd64 ;;
  aarch64) XRAY_ARCH=arm64-v8a; HY2_ARCH=arm64 ;;
  armv7l)  XRAY_ARCH=armv7; HY2_ARCH=arm ;;
  *) err "不支持的架构: $(uname -m)"; exit 1 ;;
esac

# ---------- dependencies ----------
if ! command -v unzip >/dev/null 2>&1 || ! command -v qrencode >/dev/null 2>&1 \
  || ! command -v openssl >/dev/null 2>&1 || ! command -v python3 >/dev/null 2>&1; then
  if command -v apt-get >/dev/null 2>&1; then
    apt-get update -qq && apt-get install -y -qq unzip qrencode openssl python3 >/dev/null
  elif command -v dnf >/dev/null 2>&1; then
    dnf install -y unzip qrencode openssl python3 >/dev/null
  elif command -v yum >/dev/null 2>&1; then
    yum install -y unzip qrencode openssl python3 >/dev/null
  fi
fi
command -v unzip >/dev/null 2>&1 || { err "需要 unzip"; exit 1; }
command -v qrencode >/dev/null 2>&1 || { err "需要 qrencode 以生成节点二维码"; exit 1; }
command -v openssl >/dev/null 2>&1 || { err "需要 openssl 以生成 HY2 TLS 证书"; exit 1; }
command -v python3 >/dev/null 2>&1 || { err "需要 python3 以校验 Hysteria 发布文件"; exit 1; }

# ---------- download xray ----------
if [ -z "$XRAY_VERSION" ]; then
  XRAY_VERSION=$(curl -fsSL --max-time 20 https://api.github.com/repos/XTLS/Xray-core/releases/latest | grep -oP '"tag_name":\s*"v\K[^"]+')
fi
XRAY_VERSION="${XRAY_VERSION#v}"
[ -n "$XRAY_VERSION" ] || { err "获取 Xray 版本失败，可用 XRAY_VERSION=vX.Y.Z 指定"; exit 1; }
log "Xray 版本: v$XRAY_VERSION"

TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
cd "$TMP"
curl -fsSL --retry 3 -o xray.zip "https://github.com/XTLS/Xray-core/releases/download/v${XRAY_VERSION}/Xray-linux-${XRAY_ARCH}.zip"
unzip -q xray.zip

install -m 755 xray /usr/local/bin/xray
mkdir -p /usr/local/share/xray /usr/local/etc/xray
for f in geoip.dat geosite.dat; do
  [ -f "$f" ] && install -m 644 "$f" "/usr/local/share/xray/$f"
done
log "Xray 已安装"

# ---------- download Hysteria 2 ----------
if [ -z "$HY2_VERSION" ]; then
  HY2_RELEASE=$(curl -fsSL --max-time 20 https://api.github.com/repos/apernet/hysteria/releases/latest)
  HY2_TAG=$(printf '%s' "$HY2_RELEASE" | python3 -c 'import json,sys; print(json.load(sys.stdin)["tag_name"])')
else
  HY2_TAG="app/v${HY2_VERSION#v}"
  HY2_RELEASE=$(curl -fsSL --max-time 20 "https://api.github.com/repos/apernet/hysteria/releases/tags/${HY2_TAG//\//%2F}")
fi
HY2_ASSET="hysteria-linux-${HY2_ARCH}"
HY2_DIGEST=$(printf '%s' "$HY2_RELEASE" | python3 -c 'import json,sys; d=json.load(sys.stdin); n=sys.argv[1]; a=next((x for x in d.get("assets",[]) if x["name"]==n),None); print((a or {}).get("digest") or "")' "$HY2_ASSET")
[[ "$HY2_DIGEST" =~ ^sha256:[a-fA-F0-9]{64}$ ]] || { err "无法从 Hysteria 官方发布信息获取 ${HY2_ASSET} 的 SHA-256"; exit 1; }
HY2_TAG="${HY2_TAG#app/}"
log "Hysteria 版本: ${HY2_TAG#v}"
curl -fsSL --retry 3 -o hysteria "https://github.com/apernet/hysteria/releases/download/app%2F${HY2_TAG}/${HY2_ASSET}"
printf '%s  %s\n' "${HY2_DIGEST#sha256:}" hysteria | sha256sum -c - >/dev/null || { err "Hysteria 下载文件校验失败"; exit 1; }
install -m 755 hysteria /usr/local/bin/hysteria
log "Hysteria 已安装并通过 SHA-256 校验"

# ---------- keys ----------
UUID=$(/usr/local/bin/xray uuid 2>/dev/null || cat /proc/sys/kernel/random/uuid)
KEYS=$(/usr/local/bin/xray x25519)
PRIVATE_KEY=$(printf '%s\n' "$KEYS" | sed -nE 's/^Private(Key| key):[[:space:]]*([^[:space:]]+).*/\2/p')
PUBLIC_KEY=$(printf '%s\n' "$KEYS" | sed -nE 's/^(PublicKey|Public key|Password|Password \(PublicKey\)):[[:space:]]*([^[:space:]]+).*/\2/p')
[ -n "$PRIVATE_KEY" ] && [ -n "$PUBLIC_KEY" ] || { err "生成 Reality 密钥失败"; exit 1; }
SHORT_ID=$(head -c 8 /dev/urandom | od -An -tx1 | tr -d ' \n')
log "密钥已生成"

# ---------- config ----------
if [ -f /usr/local/etc/xray/config.json ]; then
  cp /usr/local/etc/xray/config.json "/usr/local/etc/xray/config.json.bak.$(date +%Y%m%d%H%M%S)"
fi
XRAY_GROUP=$(id -gn nobody)
chown root:"$XRAY_GROUP" /usr/local/etc/xray
chmod 750 /usr/local/etc/xray
install -o root -g "$XRAY_GROUP" -m 640 /dev/null /usr/local/etc/xray/config.json
cat > /usr/local/etc/xray/config.json <<EOF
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
/usr/local/bin/xray run -test -config /usr/local/etc/xray/config.json
log "配置已写入 /usr/local/etc/xray/config.json"

# ---------- systemd ----------
cat > /etc/systemd/system/xray.service <<'EOF'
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

systemctl daemon-reload
systemctl enable xray
systemctl restart xray 2>/dev/null || systemctl start xray
sleep 1
systemctl is-active --quiet xray || { err "xray 启动失败，查看: journalctl -u xray -n 50"; exit 1; }
log "xray 服务已启动 (port ${PORT})"

# ---------- Hysteria 2 config and service ----------
HY2_DIR=/usr/local/etc/xray/hy2
mkdir -p "$HY2_DIR"
chown root:"$XRAY_GROUP" "$HY2_DIR"
chmod 750 "$HY2_DIR"
HY2_PASSWORD=$(openssl rand -hex 32)
HY2_KEY="$HY2_DIR/server.key"
HY2_CERT="$HY2_DIR/server.crt"
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -days 3650 \
  -subj "/CN=${HY2_SNI}" -addext "subjectAltName=DNS:${HY2_SNI}" \
  -keyout "$HY2_KEY" -out "$HY2_CERT" >/dev/null 2>&1
chown root:"$XRAY_GROUP" "$HY2_KEY" "$HY2_CERT"
chmod 640 "$HY2_KEY"
chmod 644 "$HY2_CERT"
HY2_FINGERPRINT=$(openssl x509 -noout -fingerprint -sha256 -in "$HY2_CERT" | sed 's/^[^=]*=//; s/://g' | tr 'A-F' 'a-f')
HY2_CONFIG="$HY2_DIR/config.yaml"
cat > "$HY2_CONFIG" <<EOF
listen: 0.0.0.0:${PORT}
tls:
  cert: ${HY2_CERT}
  key: ${HY2_KEY}
auth:
  type: password
  password: ${HY2_PASSWORD}
EOF
chown root:"$XRAY_GROUP" "$HY2_CONFIG"
chmod 640 "$HY2_CONFIG"
cat > /etc/systemd/system/hysteria.service <<EOF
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
systemctl daemon-reload
systemctl enable hysteria
systemctl restart hysteria 2>/dev/null || systemctl start hysteria
sleep 1
systemctl is-active --quiet hysteria || { err "Hysteria 启动失败，查看: journalctl -u hysteria -n 50"; exit 1; }
log "Hysteria 2 服务已启动 (UDP ${PORT})"

# ---------- firewall (best effort) ----------
if command -v ufw >/dev/null 2>&1 && ufw status | grep -q "Status: active"; then
  ufw allow "${PORT}/tcp" >/dev/null 2>&1 || true
  ufw allow "${PORT}/udp" >/dev/null 2>&1 || true
elif command -v firewall-cmd >/dev/null 2>&1 && firewall-cmd --state >/dev/null 2>&1; then
  firewall-cmd --permanent --add-port="${PORT}/tcp" >/dev/null 2>&1 && firewall-cmd --reload >/dev/null 2>&1 || true
  firewall-cmd --permanent --add-port="${PORT}/udp" >/dev/null 2>&1 && firewall-cmd --reload >/dev/null 2>&1 || true
elif command -v iptables >/dev/null 2>&1; then
  iptables -C INPUT -p tcp --dport "${PORT}" -j ACCEPT 2>/dev/null || iptables -I INPUT -p tcp --dport "${PORT}" -j ACCEPT
  iptables -C INPUT -p udp --dport "${PORT}" -j ACCEPT 2>/dev/null || iptables -I INPUT -p udp --dport "${PORT}" -j ACCEPT
fi

# ---------- public ip ----------
SERVER_IP=$(curl -4 -fsS --max-time 10 https://api.ipify.org 2>/dev/null \
  || curl -4 -fsS --max-time 10 https://api.ip.sb/ip 2>/dev/null \
  || curl -4 -fsS --max-time 10 https://ipinfo.io/ip 2>/dev/null \
  || true)
[ -n "$SERVER_IP" ] || { err "无法获取公网 IPv4 地址，请检查网络后重试"; exit 1; }

LINK="vless://${UUID}@${SERVER_IP}:${PORT}?encryption=none&flow=xtls-rprx-vision&security=reality&sni=${SNI}&fp=chrome&pbk=${PUBLIC_KEY}&sid=${SHORT_ID}&type=tcp#${NAME}"
HY2_LINK="hysteria2://${HY2_PASSWORD}@${SERVER_IP}:${PORT}/?sni=${HY2_SNI}&insecure=0&pinSHA256=${HY2_FINGERPRINT}#${HY2_NAME}"

# ---------- persist ----------
LINK_FILE=/usr/local/etc/xray/node-link.txt
printf '%s\n' "$LINK" > "$LINK_FILE"
chmod 600 "$LINK_FILE"
HY2_LINK_FILE=/usr/local/etc/xray/hy2-link.txt
printf '%s\n' "$HY2_LINK" > "$HY2_LINK_FILE"
chmod 600 "$HY2_LINK_FILE"
SUBSCRIPTION_FILE=/usr/local/etc/xray/subscription.txt
printf '%s\n%s\n' "$LINK" "$HY2_LINK" | base64 -w 0 > "$SUBSCRIPTION_FILE"
printf '\n' >> "$SUBSCRIPTION_FILE"
chmod 600 "$SUBSCRIPTION_FILE"
CLASH_FILE=/usr/local/etc/xray/clash.yaml
cat > "$CLASH_FILE" <<EOF
mixed-port: 7890
allow-lan: false
mode: rule
log-level: info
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
    servername: ${SNI}
    client-fingerprint: chrome
    reality-opts:
      public-key: ${PUBLIC_KEY}
      short-id: "${SHORT_ID}"
      support-x25519mlkem768: true
  - name: "${HY2_NAME}"
    type: hysteria2
    server: ${SERVER_IP}
    port: ${PORT}
    password: "${HY2_PASSWORD}"
    sni: ${HY2_SNI}
    fingerprint: ${HY2_FINGERPRINT}
    skip-cert-verify: false
proxy-groups:
  - name: PROXY
    type: select
    proxies:
      - "${NAME}"
      - "${HY2_NAME}"
      - DIRECT
rules:
  - MATCH,PROXY
EOF
chmod 600 "$CLASH_FILE"
QR_FILE=/usr/local/etc/xray/node-qr.png
HY2_QR_FILE=/usr/local/etc/xray/node-hy2-qr.png
qrencode -o "$QR_FILE" -s 8 "$LINK" 2>/dev/null
qrencode -o "$HY2_QR_FILE" -s 8 "$HY2_LINK" 2>/dev/null
chmod 600 "$QR_FILE" "$HY2_QR_FILE"

echo
echo "=============================================="
echo " 节点链接:"
echo " ${LINK}"
echo " HY2 节点链接:"
echo " ${HY2_LINK}"
echo "=============================================="
echo " VLESS 二维码:"
qrencode -t ansiutf8 "$LINK"
echo " HY2 二维码:"
qrencode -t ansiutf8 "$HY2_LINK"
echo "=============================================="
log "完成。Clash/Mihomo 导入 clash.yaml 可同时使用 VLESS + HY2；其他客户端可分别导入节点链接或 subscription.txt。"
log "链接已保存: ${LINK_FILE}"
log "HY2 链接已保存: ${HY2_LINK_FILE}"
log "双协议 Base64 订阅已保存: ${SUBSCRIPTION_FILE}"
log "Clash/Mihomo 配置已保存: ${CLASH_FILE}（在客户端以配置文件方式导入）"
log "VLESS 二维码已保存: ${QR_FILE}"
log "HY2 二维码已保存: ${HY2_QR_FILE}"
log "注意: 云厂商安全组/面板防火墙也要放行 TCP 和 UDP ${PORT}。"
