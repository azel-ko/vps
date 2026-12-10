# vps

在一台 Linux VPS 上部署 VLESS + Reality、Hysteria 2、TUIC 和 AnyTLS。默认使用 TCP 443、UDP 443、UDP 8443 和 TCP 8443。

## 安装与更新

需要 systemd，支持 x86_64、aarch64 和 armv7。先按计划在云安全组放行对应的 TCP/UDP 端口（默认 TCP/UDP 443、TCP/UDP 8443）。

### 取得私有仓库里的安装脚本

在已获仓库访问权限的电脑上检出并复制。不要用匿名 `raw.githubusercontent.com` 链接，也不用把 GitHub 凭据复制到 VPS。

```bash
gh repo clone azel-ko/vps
cd vps
git log -1 --oneline
scp install.sh your-user@your-vps:~/vps-install.sh
```

如果本机已经配置 GitHub SSH 权限，也可以用 `git clone git@github.com:azel-ko/vps.git`。已有克隆时用 `git pull --ff-only` 后重新复制脚本。

### 先预览，再安装

在 VPS 上运行：

```bash
bash ~/vps-install.sh --help
bash ~/vps-install.sh --plan        # 或 --dry-run，仅读取参数，不执行部署
sudo bash ~/vps-install.sh --install
sudo bash ~/vps-install.sh --status # 安装后查看本机状态，不测试公网
```

`--help`、`--plan` 和 `--dry-run` 不需要 root，不写文件、不联网。预览会显示端口和这次安装的影响；自定义端口时，预览和安装必须使用同样的环境变量。状态检查仅读取本机；普通用户看不到的检查项会标为不可用。新版部署会记录本次端口和实际组件版本，不保存或展示任何凭据；该记录不会自动覆盖下次安装参数。未知或多余参数直接报错，不会进入安装。

不带参数和 `--install` 都会强制覆盖同名服务。更新时用新版脚本重新运行，并沿用实际需要的自定义参数。每次成功安装或更新都会重建所有节点凭据、证书及二维码，**旧客户端配置会失效**。

脚本校验安装包的 SHA-256，生成新文件后再切换服务。运行脚本即表示允许覆盖同名代理服务和配置。服务切换失败时会尝试恢复原文件和状态；如果回滚也失败，不删除终端提示的 root 专用恢复目录，里面有文件映射清单和旧文件。

退出码 `0` 表示本机服务监听和可核验的主机防火墙规则通过，不代表云安全组或外网客户端已经可用。退出码 `2` 表示新服务和凭据已更新，但主机防火墙未全部核验。此时先按日志核对端口及规则，不要为了重试防火墙再次运行全量安装，否则会再换一次凭据。随后从另一台设备分别验证四个节点能认证和传输数据。

部署时把系统 UDP 接收和发送缓冲上限调到至少 32 MiB，并写入 `/etc/sysctl.d/90-vps-udp-buffers.conf`。设置对整台机器生效，重启后仍保留，不按内存大小降档。

部署时会启用系统级 TCP BBR，并通过 `/etc/modules-load.d/90-vps-tcp-bbr.conf` 和 `/etc/sysctl.d/90-vps-tcp-bbr.conf` 持久化。需要内核支持 BBR；原有网络队列算法保持不变。TCP 设置作用于新建连接。

HY2 服务端和生成的 Mihomo 节点将 QUIC 单流接收窗口设为 32 MiB，单连接接收窗口设为 128 MiB，不按内存大小降档。这些值是接收流量控制上限，不是启动时预分配的内存。其他客户端需单独配置其接收窗口。

## 客户端文件

从 VPS 的 `/root/vpn/` 获取以下五个文件。文件含节点凭据，仅 root 可读。不要把这些文件放到公开网盘、截图或 Git；即使文件被 Git 忽略，也不要强制加入版本库。

| 文件 | 用法 |
| --- | --- |
| `clash.yaml` | 导入 Clash Verge / Mihomo，包含四个节点、分流规则和 DNS |
| `vless-qr.png` | VLESS 节点二维码 |
| `hy2-qr.png` | Hysteria 2 节点二维码 |
| `tuic-qr.png` | TUIC 节点二维码 |
| `anytls-qr.png` | AnyTLS 节点二维码 |

如果需要复制管理台客户端配置，在已有 SSH 权限的设备上保存到本机私有临时文件（远端需许可执行该条 `sudo -n`，不修改 `/root/vpn/` 的访问权限）：

```bash
umask 077
output=$(mktemp ./vps-clash.XXXXXXXX.yaml)
if ssh -T your-user@your-vps 'sudo -n cat /root/vpn/clash.yaml' > "$output"; then
  printf '已保存到 %s\n' "$output"
else
  rm -f -- "$output"
fi
```

HY2、TUIC 和 AnyTLS 使用自签名证书。二维码中的证书指纹参数和分享链接格式的支持因客户端而异；请确认客户端实际校验证书指纹。若不支持，使用 `clash.yaml` 导入支持证书指纹校验的 Mihomo 客户端。

Clash 配置默认直连 VPS IP、局域网和中国大陆流量，其余走 `PROXY`。DNS 使用 Fake IP，中国大陆域名使用国内 DoH，其他域名经代理走 DoH。局域网域名交给系统 DNS。节点二维码只包含连接信息。

## 可选参数

自定义时可执行 `sudo env PORT=9443 NODE_NAME=my-vps bash install.sh`。此例使用 TCP/UDP 9443，TUIC 保持 UDP 8443、AnyTLS 保持 TCP 8443；云安全组也要对应修改。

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

本地回归：`python3 tests/test-install.py -v`。测试不运行完整安装器、改防火墙或连接 VPS。
