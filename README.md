# vps

一键在 VPS 上部署 Xray VLESS + Reality 与 Hysteria 2，生成包含两个协议的 Clash/Mihomo 配置和 Base64 订阅，并分别输出两个节点二维码。

## 使用

在 VPS 上以 root 执行：

```bash
curl -fsSL https://raw.githubusercontent.com/azel-ko/vps/main/install.sh | bash
```

或下载后运行：

```bash
bash install.sh
```

忘记链接时找回：

```bash
cat /usr/local/etc/xray/node-link.txt
```

## 可选环境变量

| 变量 | 默认值 | 说明 |
|---|---|---|
| `PORT` | `443` | 监听端口 |
| `DEST` | `www.microsoft.com:443` | Reality 伪装目标 |
| `SNI` | `www.microsoft.com` | 伪装 SNI |
| `NODE_NAME` | `vps-reality` | 节点名称 |
| `XRAY_VERSION` | latest | 指定 Xray 版本，如 `25.8.3` 或 `v25.8.3` |
| `HY2_VERSION` | latest | 指定 Hysteria 版本；下载文件会按 GitHub 官方发布摘要校验 |
| `HY2_SNI` | `hy2.local` | HY2 TLS SNI；脚本生成自签名证书并在客户端配置证书指纹固定 |

## 说明

- 依赖：Linux x86_64 / aarch64 / armv7，root 权限
- 防火墙：脚本会尽力放行 TCP 和 UDP 的 `${PORT}`；云厂商安全组也需分别放行 TCP 与 UDP 端口
- 服务：VLESS + Reality 由 `xray.service` 监听 TCP；Hysteria 2 由 `hysteria.service` 监听同号 UDP 端口
- 双协议订阅：`/usr/local/etc/xray/subscription.txt` 是包含两条节点 URI 的 Base64 订阅；`/usr/local/etc/xray/clash.yaml` 是同时含两个节点的 Clash/Mihomo 配置
- 节点链接：VLESS 保存在 `/usr/local/etc/xray/node-link.txt`，HY2 保存在 `/usr/local/etc/xray/hy2-link.txt`；均为权限 600
- 二维码：`node-qr.png` 是 VLESS；`node-hy2-qr.png` 是 HY2。每张二维码对应一个节点。Clash Verge / Mihomo 可直接导入包含双节点的 `clash.yaml`
- HY2 使用脚本生成的自签名 TLS 证书，客户端配置了 SHA-256 指纹固定；重新运行脚本会生成新凭据，需要重新导入新配置/二维码
- 网络识别：Hysteria 默认模仿 HTTP/3/QUIC；某些网络可能限速或阻断 UDP/QUIC，协议特征识别或封禁风险无法保证为零。Salamander 混淆是可选手段，也不保证避免识别或封 IP
- 兼容性：安装需要 `unzip`、`qrencode`、`openssl` 和 `python3`；支持 Linux x86_64 / aarch64 / armv7
- 卸载：`systemctl disable --now xray hysteria && rm -f /etc/systemd/system/xray.service /etc/systemd/system/hysteria.service /usr/local/bin/xray /usr/local/bin/hysteria && rm -rf /usr/local/etc/xray /usr/local/share/xray`

## License

MIT
