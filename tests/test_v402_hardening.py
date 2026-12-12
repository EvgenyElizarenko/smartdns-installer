#!/usr/bin/env python3
"""Regression tests for SmartDNS Installer v5.0.0-stealth hardening & CI integrity."""

from __future__ import annotations

import re
from pathlib import Path

from _test_helpers import read_modular_sources

REPO_ROOT = Path(__file__).resolve().parent.parent


def main() -> None:
    install_text = (REPO_ROOT / "install.sh").read_text(encoding="utf-8")
    wrapper_text = (REPO_ROOT / "smartdns-installer.sh").read_text(encoding="utf-8")
    maint_text = (REPO_ROOT / "modules" / "maintenance.sh").read_text(encoding="utf-8")
    rb_text = (REPO_ROOT / "core" / "rollback.sh").read_text(encoding="utf-8")
    tg_text = (REPO_ROOT / "modules" / "telegram.sh").read_text(encoding="utf-8")
    all_text = read_modular_sources(REPO_ROOT)

    m_ver = re.search(r'^readonly SMARTDNS_INSTALLER_VERSION="([^"]+)"$', install_text, flags=re.M)
    assert m_ver, "SMARTDNS_INSTALLER_VERSION not found in install.sh"
    ver = m_ver.group(1)
    assert ver == "5.0.0-stealth", f"Unexpected version: {ver}"
    assert f"# Version: {ver}" in install_text, "install.sh # Version mismatch"
    assert f"# Version: {ver}" in wrapper_text, "smartdns-installer.sh # Version mismatch"
    assert f"SmartDNS Telegram Bot (v{ver})." in tg_text, "ctl.py docstring version mismatch"
    assert f"daemon for SmartDNS (v{ver})." in tg_text, "bot.py docstring version mismatch"
    print(f"PASS: Version metadata synchronized ({ver})")

    assert "chmod 0755 / /etc /var" not in all_text
    assert "chmod 0755 /etc/ssl /etc/ssl/certs" not in all_text
    print("PASS: Global system-directory chmod absent from core/ & modules/")

    ri_idx = maint_text.index("run_install() {")
    ri_block = maint_text[ri_idx : ri_idx + 2200]
    assert ri_block.index("TRANSACTION_ACTIVE=1") < ri_block.index("setup_users_and_dirs")
    print("PASS: TRANSACTION_ACTIVE=1 activated before setup_users_and_dirs")

    assert "sha256sum -c checksums.sha256" in rb_text
    assert 'cp -a "${target_backup}/fs/." /' not in rb_text
    assert 'iptables-restore < "${target_backup}/iptables.v4" || true' not in rb_text
    assert "restore_errors" in rb_text
    assert "web_server.meta" in rb_text
    print("PASS: perform_rollback verifies checksums, avoids global overwrite & supports Caddy/Nginx")

    assert "refs/heads/master.tar.gz" not in all_text
    assert re.search(r'^readonly ACME_SH_SHA256="[0-9a-f]{64}"$', all_text, flags=re.M)
    assert re.search(r'^readonly OXIDNS_DEFAULT_SHA256="[0-9a-f]{64}"$', all_text, flags=re.M)
    assert '"${acme_act_sha}" != "${ACME_SH_SHA256}"' in all_text
    assert '"${expected_sha256}" != "${oxi_act_sha}"' in all_text
    print("PASS: acme.sh & OxiDNS pinned with mandatory SHA-256 verification")

    assert 'local tmp_bad="/tmp/bad-routing.json"' not in all_text
    assert "mktemp -d /run/smartdns-test.XXXXXX" in maint_text
    assert 'rm -rf -- "${test_tmp_dir}"' in maint_text
    print("PASS: run_test_suite uses secure 0700 mktemp directory")

    for rname in ("README.md", "README_EN.md"):
        rt = (REPO_ROOT / rname).read_text(encoding="utf-8")
        assert "releases/latest/download/SHA256SUMS.txt" in rt
        assert "sha256sum -c SHA256SUMS.txt" in rt
        assert "9f9e36f45584bfcbd52db76885a59100095001c5a4d6e5b06b0b5b6829862d6a" not in rt
    print("PASS: README.md & README_EN.md verify Latest Release via SHA256SUMS.txt")

    for wf in (".github/workflows/shellcheck.yml", ".github/workflows/release.yml"):
        wt = (REPO_ROOT / wf).read_text(encoding="utf-8")
        assert "scripts/sync-manifest.sh --check" in wt, f"sync-manifest check missing in {wf}"
        for tname in (
            "test_v401_audit_fixes.py",
            "test_v402_hardening.py",
            "test_telegram_bot.py",
            "test_hostname_profile.py",
            "test_nspawn_second_ip.py",
            "test_loader_integrity.py",
            "test_caddy_migration.py",
        ):
            assert tname in wt, f"{tname} missing in {wf}"
    print("PASS: GitHub Actions (shellcheck.yml & release.yml) run manifest check & all 7 test suites")
    print("\nALL HARDENING & CI INTEGRITY TESTS PASSED (v5.0.0-stealth)")


if __name__ == "__main__":
    main()
