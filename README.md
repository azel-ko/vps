# vps-proxy

简体中文 · [English](README.en.md)

在 Linux VPS 上一键部署四种代理协议。需要 systemd，支持 x86_64、aarch64 和 armv7。

| 协议 | 默认端口 |
| --- | --- |
| VLESS + Reality | 443/TCP |
| Hysteria 2 | 443/UDP |
| TUIC | 8443/UDP |
| AnyTLS | 8443/TCP |

## 安装

在云安全组放行所需端口，然后在 VPS 上下载、预览并安装。版本说明见 [GitHub Releases](https://github.com/azel-ko/vps-proxy/releases)。

```bash
curl -fsSL https://raw.githubusercontent.com/azel-ko/vps-proxy/v1.0.0/install.sh -o install.sh
bash install.sh --plan
sudo bash install.sh --install
sudo bash install.sh --status
```

安装会覆盖同名服务，并启用系统 TCP BBR、调整 UDP 缓冲。升级时沿用自定义参数，**旧客户端配置会因凭据轮换而失效**。退出码 `2` 表示部署成功，但主机防火墙未全部核验，先检查规则。公网连通性请用客户端验证。

## 客户端

以 root 权限从 VPS 的 `/root/vpn/` 获取 `clash.yaml`（导入 Mihomo / Clash Verge）或四个节点二维码。文件包含连接凭据，请妥善保管。Hysteria 2、TUIC 和 AnyTLS 使用自签名证书，请使用支持证书指纹校验的客户端。

## 自定义

运行 `bash install.sh --help` 查看参数。自定义示例：

```bash
sudo env PORT=9443 NODE_NAME=my-vps bash install.sh
```

`PORT` 同时调整 VLESS 的 TCP 端口和 Hysteria 2 的 UDP 端口。TUIC、AnyTLS 分别用 `TUIC_PORT` 和 `ANYTLS_PORT` 设置。预览和安装使用相同参数，并同步调整云安全组。

本地测试用 `python3 tests/test-install.py -v`。许可证为 [GPL-3.0-or-later](LICENSE)。
