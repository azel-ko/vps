# vps-proxy

[简体中文](README.md) · English

Deploy four proxy protocols on a Linux VPS with one script. Requires systemd and supports x86_64, aarch64, and armv7.

| Protocol | Default port |
| --- | --- |
| VLESS + Reality | 443/TCP |
| Hysteria 2 | 443/UDP |
| TUIC | 8443/UDP |
| AnyTLS | 8443/TCP |

## Install

Open the required ports in your cloud firewall, then download, preview, and run the installer on the VPS. See [GitHub Releases](https://github.com/azel-ko/vps-proxy/releases) for release notes.

```bash
curl -fsSL https://raw.githubusercontent.com/azel-ko/vps-proxy/v1.0.0/install.sh -o install.sh
bash install.sh --plan
sudo bash install.sh --install
sudo bash install.sh --status
```

Installation replaces services with matching names, enables TCP BBR, and tunes UDP buffers system-wide. Reuse your custom settings when upgrading. **Upgrades rotate credentials, invalidating existing client profiles.** Exit code `2` means deployment succeeded but some host firewall rules still need checking. Test public connectivity from a client.

## Clients

As root, retrieve `clash.yaml` or the four node QR codes from `/root/vpn/` on the VPS. Import `clash.yaml` into Mihomo or Clash Verge. Keep these files private because they contain credentials. Hysteria 2, TUIC, and AnyTLS use self-signed certificates, so use a client that verifies certificate fingerprints.

## Customize

Run `bash install.sh --help` to see the options. For example:

```bash
sudo env PORT=9443 NODE_NAME=my-vps bash install.sh
```

`PORT` sets both the VLESS TCP port and the Hysteria 2 UDP port. Use `TUIC_PORT` and `ANYTLS_PORT` for the other two. Use the same settings for preview and installation, and update the cloud firewall to match.

Run local tests with `python3 tests/test-install.py -v`. Licensed under [GPL-3.0-or-later](LICENSE).
