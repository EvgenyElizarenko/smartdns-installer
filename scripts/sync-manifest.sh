#!/usr/bin/env bash
# Синхронизация встроенного SHA-256 манифеста в install.sh и корневого SHA256SUMS.
# Использование:
#   ./scripts/sync-manifest.sh         — обновить манифест в install.sh и пересчитать SHA256SUMS
#   ./scripts/sync-manifest.sh --check — проверить соответствие без изменения файлов (для CI)

set -Eeuo pipefail

MODE="update"
if [[ "${1:-}" == "--check" ]]; then
    MODE="check"
elif [[ -n "${1:-}" ]]; then
    printf 'Usage: %s [--check]\n' "$0" >&2
    exit 2
fi

REPO_ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
cd "${REPO_ROOT}"

TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/smartdns-sync-manifest.XXXXXX")"
trap 'rm -rf -- "${TMP_DIR}"' EXIT

BLOCK_FILE="${TMP_DIR}/manifest.block"
CURRENT_FILE="${TMP_DIR}/current.block"

{
    printf '# BEGIN_SMARTDNS_MANIFEST\n'
    printf 'declare -rA _SMARTDNS_MANIFEST_SHA256=(\n'
    while IFS= read -r rel; do
        [[ -z "${rel}" ]] && continue
        hash="$(sha256sum "${rel}" | awk '{print tolower($1)}')"
        printf '    ["%s"]="%s"\n' "${rel}" "${hash}"
    done < <(find core modules -maxdepth 1 -type f -name '*.sh' 2>/dev/null | LC_ALL=C sort)
    printf ')\n'
    printf '# END_SMARTDNS_MANIFEST\n'
} > "${BLOCK_FILE}"

if [[ "${MODE}" == "check" ]]; then
    awk '
        /^# BEGIN_SMARTDNS_MANIFEST$/ { p=1 }
        p { print }
        /^# END_SMARTDNS_MANIFEST$/ { p=0 }
    ' install.sh > "${CURRENT_FILE}"

    if ! diff -u "${CURRENT_FILE}" "${BLOCK_FILE}"; then
        printf 'FAIL: embedded _SMARTDNS_MANIFEST_SHA256 in install.sh is out of date. Run ./scripts/sync-manifest.sh\n' >&2
        exit 1
    fi
    if [[ ! -f SHA256SUMS ]] || ! sha256sum -c --quiet SHA256SUMS; then
        printf 'FAIL: SHA256SUMS verification failed. Run ./scripts/sync-manifest.sh\n' >&2
        exit 1
    fi
    printf 'EMBEDDED_MANIFEST_AND_SHA256SUMS_CHECK: PASS\n'
    exit 0
fi

OUT_MAIN="${TMP_DIR}/install.sh.new"
awk -v blk="${BLOCK_FILE}" '
BEGIN { in_blk = 0; replaced = 0 }
/^# BEGIN_SMARTDNS_MANIFEST$/ {
    while ((getline l < blk) > 0) print l
    close(blk)
    in_blk = 1
    replaced = 1
    next
}
/^# END_SMARTDNS_MANIFEST$/ {
    in_blk = 0
    next
}
!in_blk { print }
END {
    if (replaced != 1) {
        print "ERROR: BEGIN_SMARTDNS_MANIFEST/END_SMARTDNS_MANIFEST markers not found" > "/dev/stderr"
        exit 2
    }
}
' install.sh > "${OUT_MAIN}"

chmod --reference=install.sh "${OUT_MAIN}" 2>/dev/null || chmod 0755 "${OUT_MAIN}"
mv -f "${OUT_MAIN}" install.sh
bash -n install.sh

TMP_SUMS="${TMP_DIR}/SHA256SUMS.new"
: > "${TMP_SUMS}"
while IFS= read -r rel; do
    [[ -z "${rel}" ]] && continue
    hash="$(sha256sum "${rel}" | awk '{print tolower($1)}')"
    printf '%s  %s\n' "${hash}" "${rel}" >> "${TMP_SUMS}"
done < <(
    {
        [[ -f install.sh ]] && printf 'install.sh\n'
        [[ -f smartdns-installer.sh ]] && printf 'smartdns-installer.sh\n'
        find core modules scripts -maxdepth 1 -type f -name '*.sh' 2>/dev/null
    } | LC_ALL=C sort -u
)

mv -f "${TMP_SUMS}" SHA256SUMS
sha256sum -c --quiet SHA256SUMS
printf 'SYNC_MANIFEST: PASS (embedded=%s modules, SHA256SUMS=%s files)\n' \
    "$(grep -c '^[[:space:]]*\["' "${BLOCK_FILE}" || true)" "$(wc -l < SHA256SUMS)"
