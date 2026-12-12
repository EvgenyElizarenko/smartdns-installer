#!/usr/bin/env python3
"""Automated test suite for SmartDNS v5.0.0-stealth modular GitHub loader,
dependency graph, lazy on-demand loading, SHA-256 integrity & error handling.
"""

from __future__ import annotations

import hashlib
import os
import re
import shutil
import subprocess
import tempfile
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
INSTALL_SH = REPO_ROOT / "install.sh"
WRAPPER_SH = REPO_ROOT / "smartdns-installer.sh"


def run_bash(script: str, cwd: Path | None = None, env_extra: dict[str, str] | None = None) -> subprocess.CompletedProcess[str]:
    env = dict(os.environ, SCRIPT_LANG="en", LANGUAGE_SELECTED="1")
    if env_extra:
        env.update(env_extra)
    return subprocess.run(
        ["bash", "-c", script],
        cwd=str(cwd or REPO_ROOT),
        stdin=subprocess.DEVNULL,
        capture_output=True,
        text=True,
        env=env,
        timeout=25,
    )


def main() -> None:
    install_text = INSTALL_SH.read_text(encoding="utf-8")

    # 1. Every core/*.sh and modules/*.sh has valid metadata headers, LF endings, syntax & manifest entry
    manifest_block = re.search(r"# BEGIN_SMARTDNS_MANIFEST\n(.*?)# END_SMARTDNS_MANIFEST", install_text, flags=re.S)
    assert manifest_block, "Embedded manifest block missing in install.sh"
    manifest = dict(re.findall(r'\["([^"]+)"\]="([0-9a-f]{64})"', manifest_block.group(1)))

    disk_files = sorted(
        p.relative_to(REPO_ROOT).as_posix()
        for folder in ("core", "modules")
        for p in (REPO_ROOT / folder).glob("*.sh")
    )
    assert sorted(manifest.keys()) == disk_files, f"Manifest mismatch: {set(manifest) ^ set(disk_files)}"

    for rel in disk_files:
        raw = (REPO_ROOT / rel).read_bytes()
        assert b"\r" not in raw, f"CRLF found in {rel}"
        actual_sha = hashlib.sha256(raw).hexdigest()
        assert actual_sha == manifest[rel], f"SHA-256 mismatch in manifest for {rel}"
        head = "\n".join(raw.decode("utf-8").splitlines()[:15])
        assert "# SMARTDNS_MODULE_API=1" in head, f"Missing SMARTDNS_MODULE_API=1 in {rel}"
        assert "# SMARTDNS_MODULE_VERSION=5.0.0-stealth" in head, f"Missing SMARTDNS_MODULE_VERSION in {rel}"
        subprocess.run(["bash", "-n", str(REPO_ROOT / rel)], check=True)
    print(f"PASS: All {len(disk_files)} core/modules files match embedded manifest, headers, LF & bash -n")

    # 2. Verify sync-manifest.sh --check and SHA256SUMS
    res_sync = subprocess.run(["bash", str(REPO_ROOT / "scripts" / "sync-manifest.sh"), "--check"], cwd=str(REPO_ROOT), capture_output=True, text=True)
    assert res_sync.returncode == 0, res_sync.stdout + res_sync.stderr
    print("PASS: scripts/sync-manifest.sh --check & SHA256SUMS verified")

    # 3. Dependency graph is acyclic and references only manifest entries
    deps_block = re.search(r"declare -rA _SMARTDNS_MODULE_DEPS=\((.*?)\n\)", install_text, flags=re.S)
    assert deps_block, "_SMARTDNS_MODULE_DEPS missing in install.sh"
    graph: dict[str, list[str]] = {}
    for k, v in re.findall(r'\["([^"]+)"\]="([^"]*)"', deps_block.group(1)):
        graph[k] = v.split()
    for node, deps in graph.items():
        assert node in manifest, f"Graph node missing from manifest: {node}"
        for d in deps:
            assert d in manifest, f"Dependency {d} of {node} missing from manifest"

    state: dict[str, int] = {}

    def dfs(n: str) -> None:
        st = state.get(n, 0)
        assert st != 1, f"Cycle detected at {n}"
        if st == 2:
            return
        state[n] = 1
        for dep in graph.get(n, []):
            dfs(dep)
        state[n] = 2

    for n in graph:
        dfs(n)
    print(f"PASS: Dependency graph ({len(graph)} nodes) is acyclic and valid")

    # 4. Security: direct pipe execution rejected, bad --ref rejected, untrusted URL blocked
    res_pipe = subprocess.run(["bash"], input=install_text, capture_output=True, text=True, timeout=10)
    assert res_pipe.returncode != 0 and "curl | bash" in res_pipe.stderr
    res_pipe_w = subprocess.run(["bash"], input=WRAPPER_SH.read_text(encoding="utf-8"), capture_output=True, text=True, timeout=10)
    assert res_pipe_w.returncode != 0 and "curl | bash" in res_pipe_w.stderr

    for bad_ref in ("https://evil.example/x", "dev/../main", "dev;id", "shortsha123"):
        r = run_bash(f'bash "{INSTALL_SH.as_posix()}" --ref "{bad_ref}" --version')
        assert r.returncode != 0, f"Bad ref accepted: {bad_ref}"

    sha40 = "a" * 40
    for good_ref, expected_part in (
        ("dev/v5.0.0-stealth", "/refs/heads/dev/v5.0.0-stealth/core/github.sh"),
        ("v5.0.0-stealth", "/refs/tags/v5.0.0-stealth/core/github.sh"),
        (sha40, f"/{sha40}/core/github.sh"),
    ):
        r = run_bash(
            f'source "{INSTALL_SH.as_posix()}"; SMARTDNS_REMOTE_REF="{good_ref}"; '
            f'u="$(_sd_remote_url_for "core/github.sh")"; [[ "$u" == *"{expected_part}" ]]'
        )
        assert r.returncode == 0, f"Ref URL mapping failed for {good_ref}: {r.stderr}"

    with tempfile.TemporaryDirectory(prefix="sd-url-test-") as td:
        out_f = (Path(td) / "out").as_posix()
        err_f = (Path(td) / "err").as_posix()
        for bad_url in (
            "https://evil.example/EvgenyElizarenko/smartdns-installer/refs/heads/dev/core/github.sh",
            "http://raw.githubusercontent.com/EvgenyElizarenko/smartdns-installer/refs/heads/dev/core/github.sh",
            "file:///etc/passwd",
        ):
            r = run_bash(
                f'source "{INSTALL_SH.as_posix()}"; '
                f'rc=0; code="$(_sd_download_once "{bad_url}" "{out_f}" "{err_f}")" || rc=$?; '
                f'[[ "$rc" -eq 2 && "$code" == "000" ]] && grep -q UNTRUSTED_URL_BLOCKED "{err_f}"'
            )
            assert r.returncode == 0, f"Untrusted URL not blocked: {bad_url} ({r.stdout} {r.stderr})"
    print("PASS: Pipe execution, bad --ref & untrusted URLs strictly blocked")

    # 5. Compatibility wrapper delegates cleanly
    r_wrap = run_bash(f'bash "{WRAPPER_SH.as_posix()}" --version')
    assert r_wrap.returncode == 0 and "smartdns-installer 5.0.0-stealth" in r_wrap.stdout
    print("PASS: smartdns-installer.sh wrapper delegates cleanly to install.sh")

    # 6. On-demand lazy loading, local cache self-healing & negative download cases
    with tempfile.TemporaryDirectory(prefix="sd-lazy-test-") as td:
        work = Path(td) / "clean-work"
        work.mkdir()
        shutil.copy2(INSTALL_SH, work / "install.sh")
        dl_log = Path(td) / "downloads.log"

        mock_harness = f'''
set -Eeuo pipefail
source "{(work / "install.sh").as_posix()}"
SMARTDNS_ROOT="{work.as_posix()}"
_sd_download_once() {{
    local url="$1" out="$2" err="$3"
    local rel="${{url#*/refs/heads/dev/v5.0.0-stealth/}}"
    printf '%s\\n' "${{rel}}" >> "{dl_log.as_posix()}"
    case "${{MOCK_MODE:-ok}}" in
        404) printf '404'; return 2 ;;
        403) printf '403'; return 2 ;;
        empty) : > "${{out}}"; printf '200'; return 0 ;;
        html) printf '<!DOCTYPE html><html>err</html>\\n' > "${{out}}"; printf '200'; return 0 ;;
        crlf) cp -f "{REPO_ROOT.as_posix()}/${{rel}}" "${{out}}"; printf '\\r\\n' >> "${{out}}"; printf '200'; return 0 ;;
        badsha) cp -f "{REPO_ROOT.as_posix()}/${{rel}}" "${{out}}"; printf '# tampered\\n' >> "${{out}}"; printf '200'; return 0 ;;
        badapi) sed 's/^# SMARTDNS_MODULE_API=1/# SMARTDNS_MODULE_API=99/' "{REPO_ROOT.as_posix()}/${{rel}}" > "${{out}}"; printf '200'; return 0 ;;
        *)
            cp -f "{REPO_ROOT.as_posix()}/${{rel}}" "${{out}}"
            printf '200'
            return 0
            ;;
    esac
}}
_sd_bootstrap_loader
github_check_connectivity() {{ return 0; }}
'''
        r = run_bash(mock_harness + "smartdns_load_core")
        assert r.returncode == 0, r.stdout + r.stderr
        assert (work / "core" / "constants.sh").is_file()
        assert not (work / "modules").exists(), "Core load must NOT download any modules/*"

        r = run_bash(mock_harness + 'smartdns_load_modules "modules/telegram.sh"')
        assert r.returncode == 0, r.stdout + r.stderr
        assert (work / "modules" / "telegram.sh").is_file()
        for unused in ("nspawn.sh", "init_server.sh", "dns_oxidns.sh", "dns_adguardhome.sh", "uninstall.sh", "caddy.sh"):
            assert not (work / "modules" / unused).exists(), f"Unused module {unused} was unexpectedly downloaded"

        r = run_bash(mock_harness + 'smartdns_load_modules "modules/dns_oxidns.sh"')
        assert r.returncode == 0, r.stdout + r.stderr
        assert (work / "modules" / "dns_oxidns.sh").is_file()
        assert (work / "modules" / "domains.sh").is_file()
        assert not (work / "modules" / "dns_adguardhome.sh").exists()
        print("PASS: On-demand lazy loader fetches only required modules & transitive dependencies")

        target_mod = work / "modules" / "domains.sh"
        target_mod.write_text("# corrupted local file\n", encoding="utf-8")
        r = run_bash(mock_harness + 'smartdns_load_modules "modules/domains.sh"')
        assert r.returncode == 0, r.stdout + r.stderr
        assert hashlib.sha256(target_mod.read_bytes()).hexdigest() == manifest["modules/domains.sh"]
        print("PASS: Corrupted local cached module detected and cleanly re-downloaded")

        for mode in ("404", "403", "empty", "html", "crlf", "badsha", "badapi"):
            r = run_bash(
                mock_harness + 'smartdns_load_modules "modules/nspawn.sh"',
                env_extra={"MOCK_MODE": mode},
            )
            assert r.returncode != 0, f"Mode {mode} should have failed!"
            assert not (work / "modules" / "nspawn.sh").exists(), f"Partial/bad file leaked on mode={mode}"
            leftover_stage = list(work.glob(".sd-fetch.*"))
            assert not leftover_stage, f"Staging dir leaked on mode={mode}: {leftover_stage}"
        print("PASS: Negative download cases (404/403/empty/HTML/CRLF/bad SHA-256/bad API) cleanly rejected")

    print("\nALL LOADER, DEPENDENCY GRAPH & SHA-256 INTEGRITY TESTS PASSED")


if __name__ == "__main__":
    main()
