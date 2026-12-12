#!/usr/bin/env python3
"""Automated test suite for SmartDNS v5.0.0-stealth Caddy replacement,
native DoT (Variant A), JSON doh-ipset-watcher, Nginx->Caddy migration & bidirectional rollback.
"""

from __future__ import annotations

import hashlib
import json
import os
import re
import shutil
import subprocess
import tempfile
from pathlib import Path

from _test_helpers import build_combined_library

REPO_ROOT = Path(__file__).resolve().parent.parent


def run_bash(script: str, env_extra: dict[str, str] | None = None) -> subprocess.CompletedProcess[str]:
    env = dict(os.environ, SCRIPT_LANG="en", LANGUAGE_SELECTED="1")
    if env_extra:
        env.update(env_extra)
    return subprocess.run(
        ["bash", "-c", script],
        stdin=subprocess.DEVNULL,
        capture_output=True,
        text=True,
        env=env,
        timeout=25,
    )


def main() -> None:
    caddy_mod = (REPO_ROOT / "modules" / "caddy.sh").read_text(encoding="utf-8")
    oxi_mod = (REPO_ROOT / "modules" / "dns_oxidns.sh").read_text(encoding="utf-8")
    agh_mod = (REPO_ROOT / "modules" / "dns_adguardhome.sh").read_text(encoding="utf-8")
    xray_mod = (REPO_ROOT / "modules" / "xray.sh").read_text(encoding="utf-8")
    fw_mod = (REPO_ROOT / "modules" / "firewall.sh").read_text(encoding="utf-8")
    maint_mod = (REPO_ROOT / "modules" / "maintenance.sh").read_text(encoding="utf-8")

    # 1. Functional generation of Caddyfile for Cloudflare & Hostname profiles + validation/reload rollback
    with tempfile.TemporaryDirectory(prefix="sd-caddy-test-") as td:
        tmp = Path(td)
        caddy_conf = tmp / "etc/caddy/Caddyfile"
        caddy_log_dir = tmp / "var/log/caddy"
        web_root = tmp / "var/www/cover"
        snippet = tmp / "etc/caddy/smartdns-web-auth.caddy"
        cert_dir = tmp / "etc/ssl/smartdns"
        cert_dir.mkdir(parents=True)
        web_root.mkdir(parents=True)
        (web_root / "404.html").write_text(
            '<span class="brand-badge">AB</span><span>Acme Labs</span>'
            '<div class="wrap footer-inner"><span>&copy; 2026</span><span>Oslo</span></div>',
            encoding="utf-8",
        )

        lib = build_combined_library(
            REPO_ROOT,
            tmp / "lib.sh",
            {
                'readonly CADDY_CONF_FILE="/etc/caddy/Caddyfile"': f'readonly CADDY_CONF_FILE="{caddy_conf.as_posix()}"',
                'readonly CADDY_LOG_DIR="/var/log/caddy"': f'readonly CADDY_LOG_DIR="{caddy_log_dir.as_posix()}"',
                'readonly WEB_ROOT="/var/www/studio-nord"': f'readonly WEB_ROOT="{web_root.as_posix()}"',
                'readonly CERT_DIR="/etc/ssl/smartdns"': f'readonly CERT_DIR="{cert_dir.as_posix()}"',
                'WEB_AUTH_SNIPPET_FILE="${WEB_AUTH_SNIPPET_FILE:-/etc/caddy/smartdns-web-auth.caddy}"': f'WEB_AUTH_SNIPPET_FILE="{snippet.as_posix()}"',
            },
        )

        caddy_mocks = f'''
source "{lib.as_posix()}"
trap - ERR
ROOT_DOMAIN="example.test"
DOT_HOST="dot.example.test"
DOH_PATH="SecretDoHPathTest0123456789abcdef0123456789abcdef"
log_info_tr() {{ :; }}
log_info() {{ :; }}
log_error() {{ printf '%s\\n' "$*" >&2; }}
backup_file_before_modify() {{ return 0; }}
id() {{ return 0; }}
getent() {{ return 1; }}
usermod() {{ return 0; }}
chown() {{ return 0; }}
install() {{
    local -a args=()
    while [[ $# -gt 0 ]]; do
        case "$1" in
            -o|-g) shift 2 ;;
            *) args+=("$1"); shift ;;
        esac
    done
    command install "${{args[@]}}"
}}
systemctl() {{
    if [[ "$1" == "is-active" ]]; then
        [[ "${{MOCK_CADDY_ACTIVE:-0}}" == "1" ]] && return 0 || return 3
    fi
    if [[ "$1" == "reload" ]]; then
        [[ "${{MOCK_RELOAD_FAIL:-0}}" == "1" ]] && return 1 || return 0
    fi
    return 0
}}
caddy_validate_config() {{
    [[ "${{MOCK_VALIDATE_FAIL:-0}}" == "1" ]] && return 1 || return 0
}}
'''
        r = run_bash(caddy_mocks + "INSTALL_PROFILE=cloudflare\nconfigure_caddy\n")
        assert r.returncode == 0, r.stdout + r.stderr
        cfg_cf = caddy_conf.read_text(encoding="utf-8")
        for expected in (
            "auto_https off",
            "admin off",
            "servers 127.0.0.1:9444 {",
            "proxy_protocol {",
            "allow 127.0.0.1/32",
            "fallback_policy reject",
            "request>uri delete",
            "request>raw_uri delete",
            "request>headers>Cookie delete",
            "request>headers>Authorization delete",
            "log_name web_auth",
            "log_name doh_auth",
            "reverse_proxy 127.0.0.1:8053 {",
            "https://:9443 {",
            "https://:9444 {",
            "bind 127.0.0.1",
            "@gen204 path /generate_204 /gen_204",
        ):
            assert expected in cfg_cf, f"Missing '{expected}' in Cloudflare Caddyfile"
        assert "handle /.well-known/acme-challenge/*" not in cfg_cf
        print("PASS: Cloudflare Caddyfile generation verified (PROXY protocol, URI-scrubbed JSON logs, DoH, /auth/)")

        sentinel = "# PREVIOUS WORKING CADDYFILE\n"
        caddy_conf.write_text(sentinel, encoding="utf-8")
        r_bad = run_bash(caddy_mocks + "configure_caddy\n", env_extra={"MOCK_VALIDATE_FAIL": "1"})
        assert r_bad.returncode != 0
        assert caddy_conf.read_text(encoding="utf-8") == sentinel, "Failed validation overwrote working Caddyfile!"

        r_rel = run_bash(caddy_mocks + "configure_caddy\n", env_extra={"MOCK_CADDY_ACTIVE": "1", "MOCK_RELOAD_FAIL": "1"})
        assert r_rel.returncode != 0
        assert caddy_conf.read_text(encoding="utf-8") == sentinel, "Failed reload did not restore previous Caddyfile!"
        print("PASS: Caddy validation & reload failures preserve/restore working Caddyfile")

        r_hn = run_bash(
            caddy_mocks
            + 'INSTALL_PROFILE=hostname\nHOSTNAME_ACME_WEBROOT="/var/www/dns.example.net"\nconfigure_caddy\n'
        )
        assert r_hn.returncode == 0, r_hn.stdout + r_hn.stderr
        cfg_hn = caddy_conf.read_text(encoding="utf-8")
        assert "handle /.well-known/acme-challenge/*" in cfg_hn and "/var/www/dns.example.net" in cfg_hn
        print("PASS: Hostname Caddyfile includes HTTP-01 /.well-known/acme-challenge/ handler")

        r_ver = run_bash(
            f'source "{lib.as_posix()}"; trap - ERR; '
            'caddy_version_ge_270 "2.7.0" && caddy_version_ge_270 "2.8.4" && caddy_version_ge_270 "2.10.0" && '
            '! caddy_version_ge_270 "2.6.2" && ! caddy_version_ge_270 "2.6.4" && ! caddy_version_ge_270 "unknown"'
        )
        assert r_ver.returncode == 0, r_ver.stderr
        print("PASS: Caddy version check enforces >= 2.7.0 (rejects legacy 2.6.2)")

    # 2. Native DoT (Variant A) configuration in OxiDNS, AdGuardHome & Xray
    assert 'listen: "127.0.0.1:8853"' in oxi_mod and 'cert: "${CERT_DIR}/fullchain.pem"' in oxi_mod
    assert "SupplementaryGroups=xray ssl-smartdns" in oxi_mod and "/etc/ssl/smartdns" in oxi_mod
    assert "port_dns_over_tls: 8853" in agh_mod and 'enabled: true' in agh_mod
    assert "SupplementaryGroups=xray ssl-smartdns" in agh_mod and "/etc/ssl/smartdns" in agh_mod
    assert '"tag": "caddy-local"' in xray_mod and '"redirect": "127.0.0.1:9444",\n        "proxyProtocol": 1' in xray_mod
    dot_out = re.search(r'"tag": "dot-backend".*?\}', xray_mod, flags=re.S)
    assert dot_out and '"127.0.0.1:8853"' in dot_out.group(0) and "proxyProtocol" not in dot_out.group(0)
    print("PASS: Native DoT (Variant A) verified across OxiDNS, AdGuardHome & Xray")

    # 3. JSON doh-ipset-watcher.sh syntax, IP normalization & jq filter verification
    m_w = re.search(r"cat > /usr/local/bin/doh-ipset-watcher\.sh <<'EOF'\n(.*?)\nEOF", fw_mod, flags=re.S)
    assert m_w, "doh-ipset-watcher.sh not found in modules/firewall.sh"
    watcher_src = m_w.group(1) + "\n"
    assert "/var/log/caddy/doh-auth.log" in watcher_src
    assert "http.log.access.web_auth" in watcher_src and "http.log.access.doh_auth" in watcher_src
    assert "jq -r --unbuffered" in watcher_src

    with tempfile.TemporaryDirectory(prefix="sd-watcher-test-") as td:
        wf = Path(td) / "doh-ipset-watcher.sh"
        wf.write_text(watcher_src, encoding="utf-8", newline="\n")
        subprocess.run(["bash", "-n", str(wf)], check=True)

        norm_fn = watcher_src[watcher_src.index("is_valid_ipv4()"):watcher_src.index("tail -n 0 -F")]
        r_norm = run_bash(
            norm_fn + '''
[[ "$(normalize_client_ip "::ffff:203.0.113.55")" == "203.0.113.55" ]]
[[ "$(normalize_client_ip "203.0.113.55:44321")" == "203.0.113.55" ]]
[[ "$(normalize_client_ip "[2001:db8::9]:54321")" == "2001:db8::9" ]]
is_valid_ipv4 "203.0.113.55" && ! is_valid_ipv4 "999.0.0.1"
is_valid_ipv6 "2001:db8::9" && ! is_valid_ipv6 "203.0.113.55"
'''
        )
        assert r_norm.returncode == 0, r_norm.stderr

        if shutil.which("jq"):
            jq_m = re.search(r"jq -r --unbuffered '\n(.*?)\n'", watcher_src, flags=re.S)
            assert jq_m, "jq filter not found in doh-ipset-watcher.sh"
            sample_logs = "\n".join([
                json.dumps({
                    "ts": 1733999001.12,
                    "logger": "http.log.access.web_auth",
                    "request": {"client_ip": "::ffff:203.0.113.55", "remote_ip": "127.0.0.1"},
                    "status": 200,
                    "size": 912,
                    "resp_headers": {"Content-Type": ["text/html; charset=utf-8"]},
                }),
                json.dumps({
                    "ts": 1733999002.34,
                    "logger": "http.log.access.doh_auth",
                    "request": {"client_ip": "198.51.100.77"},
                    "status": 200,
                    "size": 128,
                    "resp_headers": {"Content-Type": ["application/dns-message"]},
                }),
            ]) + "\n"
            res_jq = subprocess.run(["jq", "-r", jq_m.group(1)], input=sample_logs, capture_output=True, text=True, check=True)
            out_lines = res_jq.stdout.strip().splitlines()
            assert len(out_lines) == 2
            assert "|http.log.access.web_auth|::ffff:203.0.113.55|200|text/html; charset=utf-8|912" in out_lines[0]
            assert "|http.log.access.doh_auth|198.51.100.77|200|application/dns-message|128" in out_lines[1]
            print("PASS: doh-ipset-watcher.sh syntax, IP normalization & live jq Caddy JSON filter verified")
        else:
            print("PASS: doh-ipset-watcher.sh syntax & IP normalization verified (live jq pipe will run in Linux CI)")

    # 4. Bidirectional rollback (checksum verification + legacy Nginx vs Caddy switching)
    with tempfile.TemporaryDirectory(prefix="sd-rb-test-") as td:
        tmp = Path(td)
        log_dir = tmp / "logs"
        log_dir.mkdir()
        lib = build_combined_library(
            REPO_ROOT,
            tmp / "lib.sh",
            {
                'readonly LOG_DIR="/var/log/oxidns-installer"': f'readonly LOG_DIR="{log_dir.as_posix()}"',
                'readonly SETTINGS_FILE="${STATE_DIR}/settings"': f'readonly SETTINGS_FILE="{(tmp / "settings").as_posix()}"',
            },
        )

        bad_bak = tmp / "bak-bad"
        (bad_bak / "fs/etc/caddy").mkdir(parents=True)
        (bad_bak / "fs/etc/caddy/Caddyfile").write_text("tampered\n", encoding="utf-8")
        (bad_bak / "checksums.sha256").write_text(f"{'0' * 64}  fs/etc/caddy/Caddyfile\n", encoding="utf-8")
        r_tamper = run_bash(
            f'source "{lib.as_posix()}"; trap - ERR; '
            'log_warn_tr() { :; }; log_error_tr() { :; }; log_info_tr() { :; }; ufw() { :; }; '
            f'perform_rollback "{bad_bak.as_posix()}"'
        )
        assert r_tamper.returncode != 0 and "checksum verification failed" in r_tamper.stderr

        ng_bak = tmp / "bak-nginx"
        ng_bak.mkdir()
        (ng_bak / "web_server.meta").write_text("nginx\n", encoding="utf-8", newline="\n")
        meta_sha = hashlib.sha256((ng_bak / "web_server.meta").read_bytes()).hexdigest()
        (ng_bak / "checksums.sha256").write_text(f"{meta_sha}  web_server.meta\n", encoding="utf-8", newline="\n")
        actions_log = tmp / "rb-actions.log"
        r_ng = run_bash(
            f'source "{lib.as_posix()}"; trap - ERR; '
            'log_warn_tr() { :; }; log_error_tr() { :; }; log_info_tr() { :; }; ufw() { :; }; '
            'chown() { :; }; wait_for_dns_backend_ready() { return 0; }; '
            f'systemctl() {{ printf "systemctl %s\\n" "$*" >> "{actions_log.as_posix()}"; return 0; }}; '
            'command() { [[ "$1" == "-v" && "$2" == "nginx" ]] && return 0; builtin command "$@"; }; '
            f'nginx() {{ printf "nginx %s\\n" "$*" >> "{actions_log.as_posix()}"; return 0; }}; '
            f'perform_rollback "{ng_bak.as_posix()}"'
        )
        assert r_ng.returncode == 0, r_ng.stdout + r_ng.stderr
        acts = actions_log.read_text(encoding="utf-8")
        assert "systemctl stop caddy.service" in acts
        assert "nginx -t" in acts
        assert "systemctl restart nginx.service" in acts
        print("PASS: Bidirectional rollback rejects tampered SHA-256 & cleanly restores legacy Nginx snapshots")

    # 5. Transactional Nginx -> Caddy migration guards in modules/caddy.sh & modules/maintenance.sh
    assert "/usr/sbin/policy-rc.d" in caddy_mod, "install_caddy_package must prevent port conflict during apt install"
    assert "preinstall-packages.list" in caddy_mod, "post-migration cleanup must respect pre-existing nginx package"
    upd_idx = maint_mod.index("run_update() {")
    upd_block = maint_mod[upd_idx : maint_mod.index("\n}\n", upd_idx)]
    assert upd_block.index("create_system_backup") < upd_block.index("TRANSACTION_ACTIVE=1")
    assert upd_block.index("configure_caddy") < upd_block.index("systemctl stop nginx.service")
    assert upd_block.index("caddy_validate_config") < upd_block.index("systemctl stop nginx.service")
    assert upd_block.index("run_test_suite") < upd_block.index("caddy_cleanup_legacy_nginx_post_migration")
    print("PASS: Transactional Nginx -> Caddy migration order & pre-existing Nginx safety guards verified")

    print("\nALL CADDY, NATIVE DOT, MIGRATION & ROLLBACK TESTS PASSED")


if __name__ == "__main__":
    main()
