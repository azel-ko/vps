# vps

一键在 VPS 上部署 Xray VLESS + Reality 代理，输出 `vless://` 节点链接和二维码。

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

## 说明

- 依赖：Linux x86_64 / aarch64 / armv7，root 权限
- 防火墙：脚本会尽力放行端口；云厂商安全组需自行放行 TCP 端口
- 产物：VLESS 节点链接保存在 `/usr/local/etc/xray/node-link.txt`（权限 600）；Clash/Mihomo 配置保存在 `/usr/local/etc/xray/clash.yaml`（权限 600）；二维码 PNG 在 `/usr/local/etc/xray/node-qr.png`
- 客户端：Clash Verge / Mihomo 请将 `clash.yaml` 作为配置文件导入；v2rayN / NekoBox 等可导入输出的 `vless://` 链接
- 卸载：`systemctl disable --now xray && rm -rf /usr/local/{bin/xray,etc/xray,share/xray} /etc/systemd/system/xray.service`

## License

MIT
