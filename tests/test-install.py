"""Offline regression tests; never run the installer or change host networking."""

from pathlib import Path
import re
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]
INSTALL = ROOT / "install.sh"
SCRIPT = INSTALL.read_text()


class InstallerTest(unittest.TestCase):
    def test_shell_syntax(self):
        subprocess.run(["bash", "-n", str(INSTALL)], check=True)

    def test_documented_custom_ports_are_distinct_per_transport(self):
        source = dict(re.findall(r'^([A-Z_]+)="\$\{[A-Z_]+:-(\d+)\}"$', SCRIPT, re.M))
        example = re.search(r"sudo env PORT=(\d+) NODE_NAME=", (ROOT / "README.md").read_text())
        self.assertIsNotNone(example)
        self.assertNotEqual(example[1], source["TUIC_PORT"])
        self.assertNotEqual(example[1], source["ANYTLS_PORT"])

    def test_generated_secrets_are_ignored(self):
        outputs = (
            "clash.yaml", "vless-qr.png", "hy2-qr.png", "tuic-qr.png", "anytls-qr.png",
            "server.key", "hy2.yaml", "tuic.json", "vpn/export.yaml",
        )
        result = subprocess.run(
            ["git", "check-ignore", "--no-index", "--stdin"],
            cwd=ROOT, input="\n".join(outputs) + "\n", text=True, capture_output=True, check=True,
        )
        self.assertEqual(set(result.stdout.splitlines()), set(outputs))

    def run_firewall(self, mode):
        match = re.search(r"^configure_firewall\(\) \{\n.*?^\}", SCRIPT, re.M | re.S)
        self.assertIsNotNone(match)
        body = r"""
set -euo pipefail
MODE=$1
PORT=9443 TUIC_PORT=8443 ANYTLS_PORT=8443
log() { printf '%s\n' "$*"; }
err() { printf '%s\n' "$*" >&2; }
command() {
  case "$MODE:$2" in
    all_rules:ufw|rule_failure:ufw|firewalld_*:firewall-cmd) return 0 ;;
    *) return 1 ;;
  esac
}
systemctl() {
  case "$*" in
    'is-enabled ufw.service'|'is-enabled firewalld.service') printf '%s\n' enabled ;;
    *) return 1 ;;
  esac
}
ip() { printf '%s\n' 'default via 192.0.2.1 dev test0'; }
firewall-cmd() {
  case "$*" in
    --state) printf '%s\n' running ;;
    --get-zone-of-interface=test0) printf '%s\n' fixture-zone ;;
    '--zone=fixture-zone --permanent --query-port=8443/udp')
      [[ "$MODE" != firewalld_failure ]]
      ;;
    --zone=fixture-zone\ *) return 0 ;;
    *) return 99 ;;
  esac
}
ufw() {
  case "$*" in
    status)
      printf '%s\n' 'Status: active' '9443/tcp ALLOW Anywhere' '9443/udp ALLOW Anywhere' \
        '8443/udp ALLOW Anywhere' '8443/tcp ALLOW Anywhere'
      ;;
    'show added')
      printf '%s\n' 'ufw allow 9443/tcp' 'ufw allow 9443/udp' 'ufw allow 8443/udp' 'ufw allow 8443/tcp'
      ;;
    'allow 8443/udp') [[ "$MODE" != rule_failure ]] ;;
    allow\ *) return 0 ;;
    *) return 99 ;;
  esac
}
"""
        return subprocess.run(
            ["bash", "-c", body + "\n" + match[0] + "\nconfigure_firewall\n", "firewall-test", mode],
            text=True, capture_output=True,
        )

    def test_firewall_never_reports_success_if_unverified(self):
        for mode in ("unknown", "rule_failure"):
            with self.subTest(mode=mode):
                self.assertNotEqual(self.run_firewall(mode).returncode, 0)

    def test_firewall_accepts_all_verified_ufw_rules(self):
        result = self.run_firewall("all_rules")
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_firewalld_checks_both_runtime_and_permanent_rules(self):
        good = self.run_firewall("firewalld_success")
        self.assertEqual(good.returncode, 0, good.stderr)
        failure = self.run_firewall("firewalld_failure")
        self.assertNotEqual(failure.returncode, 0)
        self.assertIn("fixture-zone/permanent", failure.stderr)

    def test_server_and_client_use_same_larger_windows(self):
        for window, size in (("stream", 32 * 1024**2), ("connection", 128 * 1024**2)):
            server = "Stream" if window == "stream" else "Conn"
            for prefix in ("init", "max"):
                self.assertRegex(SCRIPT, rf"(?m)^  {prefix}{server}ReceiveWindow: {size}$")
            for prefix in ("initial", "max"):
                self.assertRegex(SCRIPT, rf"(?m)^    {prefix}-{window}-receive-window: {size}$")

    def test_committed_firewall_failure_is_distinct(self):
        after = SCRIPT[SCRIPT.index('log "本机监听已核对'):]
        stub = r"""
set -euo pipefail
PORT=9443 TUIC_PORT=8443 ANYTLS_PORT=8443 CLIENT_DIR=/fixture/vpn
rmem_target=33554432 wmem_target=33554432
log() { printf '%s\n' "$*"; }
err() { printf '%s\n' "$*" >&2; }
configure_firewall() { return 1; }
"""
        result = subprocess.run(["bash", "-c", stub + after], text=True, capture_output=True)
        self.assertEqual(result.returncode, 2)
        self.assertIn("9443/tcp", result.stderr)
        self.assertIn("8443/udp", result.stderr)

    def run_rollback(self, fail_copy):
        match = re.search(r"^cleanup\(\) \{\n.*?^\}", SCRIPT, re.M | re.S)
        self.assertIsNotNone(match)
        with tempfile.TemporaryDirectory() as parent:
            parent = Path(parent)
            workspace = parent / "stage"
            workspace.mkdir(mode=0o700)
            backup = parent / "recovery"
            backup.mkdir(mode=0o700)
            manifest = backup / "manifest.tsv"
            manifest.write_text("0\tfixture\n")
            live = parent / "active.conf"
            live.write_text("new fixture")
            (backup / "0").write_text("old fixture")

            body = r"""
set -euo pipefail
TMP=$1
cd "$TMP"
published=("$2")
recovery_dir=$4
original_exists=(1)
previously_active=() enable_attempts=()
activated=0 committed=0 sysctl_applied=0 bbr_applied=0
pending_file=''
err() { printf '%s\n' "$*" >&2; }
systemctl() { exit 99; }
sysctl() { exit 99; }
if [[ "$3" == fail ]]; then
  cp() { return 1; }
fi
"""
            result = subprocess.run(
                ["bash", "-c", body + "\n" + match[0] + "\ntrap cleanup EXIT\nexit 23\n",
                 "rollback-test", str(workspace), str(live), "fail" if fail_copy else "success", str(backup)],
                text=True, capture_output=True,
            )
            self.assertNotEqual(result.returncode, 0, result.stderr)
            self.assertEqual(live.read_text(), "new fixture" if fail_copy else "old fixture")
            if fail_copy:
                self.assertEqual((backup / "0").read_text(), "old fixture")
                self.assertEqual(manifest.read_text(), "0\tfixture\n")
                self.assertIn(str(backup), result.stderr)
                self.assertFalse(workspace.exists())
            else:
                self.assertEqual(result.returncode, 23, result.stderr)
                self.assertFalse(workspace.exists())
                self.assertFalse(backup.exists())

    def test_successful_rollback_discards_staging(self):
        self.run_rollback(False)

    def test_failed_rollback_preserves_private_backup(self):
        self.run_rollback(True)


if __name__ == "__main__":
    unittest.main()
