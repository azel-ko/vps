#!/usr/bin/env bash
# Xray VLESS + Reality 一键部署脚本
# 用法: curl -fsSL <raw-url>/install.sh | bash
set -euo pipefail

PORT="${PORT:-443}"
DEST="${DEST:-www.microsoft.com:443}"
SNI="${SNI:-www.microsoft.com}"
NAME="${NODE_NAME:-vps-reality}"
XRAY_VERSION="${XRAY_VERSION:-}"

log() { printf '\033[1;32m[+]\033[0m %s\n' "$*"; }
err() { printf '\033[1;31m[!]\033[0m %s\n' "$*" >&2; }

[ "$(id -u)" -eq 0 ] || { err "请用 root 运行"; exit 1; }

[[ "$PORT" =~ ^[0-9]+$ ]] && [ "$PORT" -ge 1 ] && [ "$PORT" -le 65535 ] || { err "PORT 必须是 1-65535 的端口号"; exit 1; }
[[ "$DEST" =~ ^[A-Za-z0-9.-]+:[0-9]+$ ]] || { err "DEST 格式应为域名:端口"; exit 1; }
[[ "$SNI" =~ ^[A-Za-z0-9.-]+$ ]] || { err "SNI 格式无效"; exit 1; }
[[ "$NAME" =~ ^[A-Za-z0-9._-]+$ ]] || { err "NODE_NAME 仅支持字母、数字、点、下划线和连字符"; exit 1; }

# ---------- port occupied check ----------
if command -v ss >/dev/null 2>&1 && ss -tlnH "sport = :${PORT}" 2>/dev/null | grep -q .; then
  if ! pgrep -x xray >/dev/null 2>&1; then
    err "端口 ${PORT} 已被其他进程占用，请换 PORT 或先释放端口"; exit 1
  fi
fi

# ---------- arch ----------
case "$(uname -m)" in
  x86_64)  XRAY_ARCH=64 ;;
  aarch64) XRAY_ARCH=arm64-v8a ;;
  armv7l)  XRAY_ARCH=armv7 ;;
  *) err "不支持的架构: $(uname -m)"; exit 1 ;;
esac

# ---------- unzip ----------
if ! command -v unzip >/dev/null 2>&1; then
  if command -v apt-get >/dev/null 2>&1; then
    apt-get update -qq && apt-get install -y -qq unzip >/dev/null
  elif command -v dnf >/dev/null 2>&1; then
    dnf install -y unzip >/dev/null
  elif command -v yum >/dev/null 2>&1; then
    yum install -y unzip >/dev/null
  fi
fi
command -v unzip >/dev/null 2>&1 || { err "需要 unzip"; exit 1; }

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

# ---------- firewall (best effort) ----------
if command -v ufw >/dev/null 2>&1 && ufw status | grep -q "Status: active"; then
  ufw allow "${PORT}/tcp" >/dev/null 2>&1 || true
elif command -v firewall-cmd >/dev/null 2>&1 && firewall-cmd --state >/dev/null 2>&1; then
  firewall-cmd --permanent --add-port="${PORT}/tcp" >/dev/null 2>&1 && firewall-cmd --reload >/dev/null 2>&1 || true
elif command -v iptables >/dev/null 2>&1; then
  iptables -C INPUT -p tcp --dport "${PORT}" -j ACCEPT 2>/dev/null || iptables -I INPUT -p tcp --dport "${PORT}" -j ACCEPT
fi

# ---------- public ip ----------
SERVER_IP=$(curl -4 -fsS --max-time 10 https://api.ipify.org 2>/dev/null \
  || curl -4 -fsS --max-time 10 https://api.ip.sb/ip 2>/dev/null \
  || curl -4 -fsS --max-time 10 https://ipinfo.io/ip 2>/dev/null \
  || true)
[ -n "$SERVER_IP" ] || { err "无法获取公网 IPv4 地址，请检查网络后重试"; exit 1; }

LINK="vless://${UUID}@${SERVER_IP}:${PORT}?encryption=none&flow=xtls-rprx-vision&security=reality&sni=${SNI}&fp=chrome&pbk=${PUBLIC_KEY}&sid=${SHORT_ID}&type=tcp#${NAME}"

# ---------- persist ----------
LINK_FILE=/usr/local/etc/xray/node-link.txt
printf '%s\n' "$LINK" > "$LINK_FILE"
chmod 600 "$LINK_FILE"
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
proxy-groups:
  - name: PROXY
    type: select
    proxies:
      - "${NAME}"
      - DIRECT
rules:
  - MATCH,PROXY
EOF
chmod 600 "$CLASH_FILE"
QR_FILE=/usr/local/etc/xray/node-qr.png
if command -v qrencode >/dev/null 2>&1; then
  qrencode -o "$QR_FILE" -s 8 "$LINK" 2>/dev/null && chmod 600 "$QR_FILE" || rm -f "$QR_FILE"
fi

echo
echo "=============================================="
echo " 节点链接:"
echo " ${LINK}"
echo "=============================================="
if command -v qrencode >/dev/null 2>&1; then
  echo " 二维码:"
  qrencode -t ansiutf8 "$LINK"
else
  echo " (未安装 qrencode，需要二维码可执行: apt install qrencode)"
fi
echo "=============================================="
log "完成。客户端导入上面的 vless:// 链接即可。"
log "链接已保存: ${LINK_FILE}"
log "Clash/Mihomo 配置已保存: ${CLASH_FILE}（在客户端以配置文件方式导入）"
[ -f "$QR_FILE" ] && log "二维码已保存: ${QR_FILE}"
log "注意: 云厂商安全组/面板防火墙也要放行 TCP ${PORT}。"
