#!/usr/bin/env bash
# ==============================================================================
# Unified SmartDNS + SNI Proxy Installer — Compatibility Wrapper
# Version: 5.0.0-stealth
# Delegates execution to the modular entry point: install.sh
# ==============================================================================

set -Eeuo pipefail

if [[ -z "${BASH_SOURCE[0]:-}" || "${BASH_SOURCE[0]}" == "/dev/stdin" || "${BASH_SOURCE[0]}" == "bash" ]]; then
    printf '[ERROR] Direct pipe execution (curl | bash) is disabled for security.\n' >&2
    printf 'Download install.sh, verify SHA-256, and run: sudo bash ./install.sh\n' >&2
    exit 1
fi

WRAPPER_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
TARGET_INSTALL="${WRAPPER_DIR}/install.sh"

if [[ ! -f "${TARGET_INSTALL}" || ! -r "${TARGET_INSTALL}" ]]; then
    printf '[ERROR] Modular master script not found: %s\n' "${TARGET_INSTALL}" >&2
    printf 'Download install.sh from https://github.com/EvgenyElizarenko/smartdns-installer and place it alongside %s.\n' "$(basename -- "${BASH_SOURCE[0]}")" >&2
    exit 1
fi

exec bash "${TARGET_INSTALL}" "$@"
