#!/usr/bin/env python3
"""Regression tests for SmartDNS Installer audit fixes (adapted to v5.0.0-stealth modular Caddy)."""

from __future__ import annotations

import subprocess
import tempfile
from pathlib import Path

from _test_helpers import read_modular_sources

REPO_ROOT = Path(__file__).resolve().parent.parent


def main() -> None:
    text = read_modular_sources(REPO_ROOT)
    caddy_text = (REPO_ROOT / "modules" / "caddy.sh").read_text(encoding="utf-8")
    xray_text = (REPO_ROOT / "modules" / "xray.sh").read_text(encoding="utf-8")
    domains_text = (REPO_ROOT / "modules" / "domains.sh").read_text(encoding="utf-8")

    assert 'readonly SMARTDNS_INSTALLER_VERSION="5.0.0-stealth"' in text
    print("PASS: Version set to 5.0.0-stealth")

    assert '"loglevel": "warning"' in xray_text
    assert '"domainStrategy": "UseIPv4"' in xray_text
    assert '"settings": {\n        "domainStrategy": "UseIPv4"' not in xray_text
    assert '"tag": "caddy-local"' in xray_text
    assert '"redirect": "127.0.0.1:9444",\n        "proxyProtocol": 1' in xray_text
    assert '"redirect": "127.0.0.1:8853"\n      }' in xray_text
    print("PASS: Xray sockopt.domainStrategy, loglevel=warning, caddy-local & native DoT verified")

    assert "servers 127.0.0.1:9444 {" in caddy_text
    assert "proxy_protocol {" in caddy_text and "allow 127.0.0.1/32" in caddy_text
    assert "reverse_proxy 127.0.0.1:8053 {" in caddy_text
    assert "request>uri delete" in caddy_text
    auth_idx = caddy_text.index("handle /auth/${DOH_PATH}")
    auth_block = caddy_text[auth_idx : auth_idx + 1200]
    for hdr in (
        "Strict-Transport-Security",
        "X-Content-Type-Options",
        "X-Frame-Options",
        "Referrer-Policy",
        "Content-Security-Policy",
        "Cache-Control",
    ):
        assert hdr in auth_block, f"Missing {hdr} in /auth/ Caddy block"
    print("PASS: Caddy PROXY protocol, DoH reverse_proxy, URI-scrubbed logs & /auth/ security headers verified")

    assert "configure_logrotate()" in caddy_text
    assert "/etc/logrotate.d/smartdns-stealth" in text
    assert "copytruncate" in caddy_text
    assert "/var/log/caddy/doh-auth.log" in caddy_text
    print("PASS: Logrotate configuration & lifecycle hooks verified")

    assert 'ipset save > "${IPSET_SAVE}.tmp"' not in text
    assert "smartdns-ipset-save.lock" in text
    assert "${IPSET_SAVE}.doh.$$.tmp" in text
    assert "${IPSET_SAVE}.dot.$$.tmp" in text
    assert r"172\.(1[6-9]|2[0-9]|3[0-1])\." in text
    assert r"100\.(6[4-9]|[7-9][0-9]|1[0-1][0-9]|12[0-7])\." in text
    assert "f[cd][0-9a-f]{2}:" in text
    print("PASS: Watchers flock atomicity & private/CGNAT/ULA filters verified")

    assert "checksums.txt" in text
    assert "expected_sha256" in text and "OXIDNS_DEFAULT_SHA256" in text
    print("PASS: Binary SHA-256 verification present for AdGuardHome & OxiDNS")

    assert 'grep -vFf "${ASSETS_DIR}/custom-deny.txt"' not in domains_text
    anchor = 'if [[ -s "${ASSETS_DIR}/custom-deny.txt" ]]; then'
    awk_start = domains_text.index("NR == FNR {", domains_text.index(anchor))
    awk_end = domains_text.index('\' "${ASSETS_DIR}/custom-deny.txt"', awk_start)
    awk_prog = domains_text[awk_start:awk_end]

    with tempfile.TemporaryDirectory() as td:
        deny_f = Path(td) / "custom-deny.txt"
        doms_f = Path(td) / "domains.txt"
        deny_f.write_text(
            "\n  # comment line\n\n*.x.com # inline comment\nblocked.example.org\n\n",
            encoding="utf-8",
        )
        doms_f.write_text(
            "x.com\napi.x.com\nnetflix.com\nxbox.com\nplex.com\n"
            "blocked.example.org\nsub.blocked.example.org\nnotblocked.example.org\n",
            encoding="utf-8",
        )
        res = subprocess.run(
            ["awk", awk_prog, str(deny_f), str(doms_f)],
            capture_output=True, text=True, check=True,
        )
        kept = set(res.stdout.splitlines())
        assert kept == {"netflix.com", "xbox.com", "plex.com", "notblocked.example.org"}, f"Unexpected result: {kept}"
    print("PASS: custom-deny.txt awk filter handles empty lines, comments & exact/subdomain matching")
    print("\nALL AUDIT FIX REGRESSION TESTS PASSED (v5.0.0-stealth)")


if __name__ == "__main__":
    main()
