#!/usr/bin/env python3
"""Shared helpers for testing the modular SmartDNS Installer (v5.0.0-stealth)."""

from __future__ import annotations

import re
from pathlib import Path

CORE_ORDER = (
    "core/constants.sh",
    "core/i18n.sh",
    "core/logging.sh",
    "core/common.sh",
    "core/backup.sh",
    "core/validation.sh",
    "core/system.sh",
    "core/rollback.sh",
)


def read_modular_sources(repo_root: Path) -> str:
    """Concatenate install.sh, smartdns-installer.sh, core/*.sh and modules/*.sh for static audits."""
    parts: list[str] = []
    for rel in ("install.sh", "smartdns-installer.sh"):
        p = repo_root / rel
        if p.exists():
            parts.append(p.read_text(encoding="utf-8").replace("\r\n", "\n"))
    for folder in ("core", "modules"):
        for p in sorted((repo_root / folder).glob("*.sh")):
            parts.append(p.read_text(encoding="utf-8").replace("\r\n", "\n"))
    return "\n\n".join(parts) + "\n"


def build_combined_library(
    repo_root: Path,
    dest_file: Path,
    replacements: dict[str, str] | None = None,
) -> Path:
    """Build a single sourceable Bash library containing core/* and modules/* for sandboxed unit tests."""
    chunks: list[str] = [
        "#!/usr/bin/env bash",
        'readonly SMARTDNS_INSTALLER_VERSION="5.0.0-stealth"',
        'readonly SMARTDNS_MODULE_API="1"',
        'readonly SMARTDNS_GH_OWNER="EvgenyElizarenko"',
        'readonly SMARTDNS_GH_REPO="smartdns-installer"',
        'readonly SMARTDNS_GH_HOST="https://raw.githubusercontent.com"',
        'readonly SMARTDNS_DEFAULT_REF="dev/v5.0.0-stealth"',
        'SMARTDNS_REMOTE_REF="${SMARTDNS_DEFAULT_REF}"',
        f'SMARTDNS_SCRIPT_PATH="{(repo_root / "install.sh").as_posix()}"',
        f'SMARTDNS_SCRIPT_DIR="{repo_root.as_posix()}"',
        f'SMARTDNS_ROOT="{repo_root.as_posix()}"',
        'smartdns_load_modules() { return 0; }',
    ]

    for rel in CORE_ORDER:
        txt = (repo_root / rel).read_text(encoding="utf-8").replace("\r\n", "\n")
        txt = re.sub(r"^#!/usr/bin/env bash\n", "", txt)
        chunks.append(f"# --- {rel} ---\n" + txt)

    for p in sorted((repo_root / "modules").glob("*.sh")):
        txt = p.read_text(encoding="utf-8").replace("\r\n", "\n")
        txt = re.sub(r"^#!/usr/bin/env bash\n", "", txt)
        chunks.append(f"# --- modules/{p.name} ---\n" + txt)

    combined = "\n\n".join(chunks) + "\n"
    if replacements:
        for old, new in replacements.items():
            combined = combined.replace(old, new)

    dest_file.write_text(combined, encoding="utf-8", newline="\n")
    return dest_file


def extract_function(content: str, fn_name: str) -> str:
    lines = content.splitlines(keepends=True)
    for idx, ln in enumerate(lines):
        if ln.startswith(f"{fn_name}() {{"):
            body = [ln]
            heredoc = None
            j = idx + 1
            while j < len(lines):
                cur = lines[j]
                body.append(cur)
                if heredoc is not None:
                    if cur.rstrip("\r\n") == heredoc:
                        heredoc = None
                else:
                    m = re.search(r"(?<!<)<<(?!<)-?\s*['\"]?([A-Za-z_][A-Za-z0-9_]*)['\"]?(?:\s|$)", cur)
                    if m:
                        heredoc = m.group(1)
                    elif cur.strip() == "}":
                        break
                j += 1
            return "".join(body)
    raise AssertionError(f"Function not found: {fn_name}")
