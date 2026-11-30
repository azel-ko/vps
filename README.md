# vps

在一台 Linux VPS 上部署 VLESS + Reality、Hysteria 2、TUIC 和 AnyTLS。默认使用 TCP 443、UDP 443、UDP 8443 和 TCP 8443。

## 安装与更新

需要 systemd，支持 x86_64、aarch64 和 armv7。云安全组需放行 TCP 443、UDP 443、UDP 8443 和 TCP 8443，使用自定义端口时应放行对应端口。

```bash
curl -fL https://raw.githubusercontent.com/azel-ko/vps/main/install.sh -o install.sh && sudo bash install.sh
```

更新时重新运行同一条命令，并沿用原来使用的自定义参数。每次成功更新都会轮换 VLESS UUID、Reality 密钥和短 ID、HY2 密码和证书以及 TUIC 和 AnyTLS 凭据。旧节点及二维码随即失效，请重新导入。

脚本校验安装包的 SHA-256，生成新文件后再切换服务。切换失败时会尝试恢复原文件和服务状态。

部署时会将系统接收和发送缓冲上限 `net.core.rmem_max`、`net.core.wmem_max` 设置为 16 MiB，并写入 `/etc/sysctl.d/90-vps-udp-buffers.conf`。这是系统范围的上限，重启后仍然生效。

部署时会启用系统级 TCP BBR，并通过 `/etc/modules-load.d/90-vps-tcp-bbr.conf` 和 `/etc/sysctl.d/90-vps-tcp-bbr.conf` 持久化。需要内核支持 BBR；原有网络队列算法保持不变。TCP 设置作用于新建连接。

HY2 服务端和生成的 Mihomo 节点将 QUIC 单流接收窗口设为 26843545 字节，连接接收窗口设为 67108864 字节。其他客户端需单独配置其接收窗口。

## 客户端文件

从 VPS 的 `/root/vpn/` 获取以下五个文件。文件含节点凭据，仅 root 可读。

| 文件 | 用法 |
| --- | --- |
| `clash.yaml` | 导入 Clash Verge / Mihomo，包含四个节点、分流规则和 DNS |
| `vless-qr.png` | VLESS 节点二维码 |
| `hy2-qr.png` | Hysteria 2 节点二维码 |
| `tuic-qr.png` | TUIC 节点二维码 |
| `anytls-qr.png` | AnyTLS 节点二维码 |

HY2、TUIC 和 AnyTLS 使用自签名证书。二维码中的证书指纹参数和分享链接格式的支持因客户端而异；请确认客户端实际校验证书指纹。若不支持，使用 `clash.yaml` 导入支持证书指纹校验的 Mihomo 客户端。

Clash 配置默认直连 VPS IP、局域网和中国大陆流量，其余走 `PROXY`。DNS 使用 Fake IP，中国大陆域名使用国内 DoH，其他域名经代理走 DoH。局域网域名交给系统 DNS。节点二维码只包含连接信息。

## 可选参数

自定义时可执行 `sudo env PORT=8443 NODE_NAME=my-vps bash install.sh`。

| 参数 | 默认值 |
| --- | --- |
| `PORT` | `443`，两种协议共用端口号 |
| `TUIC_PORT` | `8443`，TUIC 的 UDP 端口，需与 HY2 端口不同 |
| `ANYTLS_PORT` | `8443`，AnyTLS 的 TCP 端口，需与 VLESS 端口不同 |
| `SING_BOX_VERSION` | 最新正式发行版，可指定 `vX.Y.Z` |
| `SERVER_IP` | 自动检测，可显式指定客户端连接的 IPv4 |
| `NODE_NAME` | `vps-reality`，HY2 节点名追加 `-hy2` |
| `DEST` / `SNI` | `www.microsoft.com:443` / `www.microsoft.com` |
| `HY2_SNI` | `hy2.local`，用于生成自签名证书 |
| `XRAY_VERSION` / `HY2_VERSION` | 最新正式发行版，可指定 `vX.Y.Z` |

查看服务日志：`sudo journalctl -u xray -u hysteria -u tuic-sing-box -n 50`。

许可证：MIT。
