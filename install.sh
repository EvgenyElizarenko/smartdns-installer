#!/usr/bin/env bash
# ==============================================================================
# Unified SmartDNS + SNI Proxy Installer (Modular Edition)
# Version: 5.0.0-stealth
# Repository: https://github.com/EvgenyElizarenko/smartdns-installer
# ==============================================================================

set -Eeuo pipefail
umask 027
ulimit -c 0 2>/dev/null || true
unset HISTFILE

# Запрет небезопасного запуска через "curl ... | bash"
if [[ -z "${BASH_SOURCE[0]:-}" || "${BASH_SOURCE[0]}" == "/dev/stdin" || "${BASH_SOURCE[0]}" == "bash" ]]; then
    printf '[ERROR] Direct pipe execution (curl | bash) is disabled for security.\n' >&2
    printf 'Download install.sh, verify SHA-256, and run: sudo bash ./install.sh\n' >&2
    exit 1
fi

if (( BASH_VERSINFO[0] < 4 || (BASH_VERSINFO[0] == 4 && BASH_VERSINFO[1] < 3) )); then
    printf '[ERROR] Bash >= 4.3 is required (detected: %s).\n' "${BASH_VERSION:-unknown}" >&2
    exit 1
fi

# Неизменяемые параметры официального источника (защита от подмены URL)
readonly SMARTDNS_INSTALLER_VERSION="5.0.0-stealth"
# shellcheck disable=SC2034
readonly SMARTDNS_MODULE_API="1"
readonly SMARTDNS_GH_OWNER="EvgenyElizarenko"
readonly SMARTDNS_GH_REPO="smartdns-installer"
readonly SMARTDNS_GH_HOST="https://raw.githubusercontent.com"
readonly SMARTDNS_DEFAULT_REF="dev/v5.0.0-stealth"

# Настройки таймаутов и ретраев загрузчика
readonly SMARTDNS_FETCH_RETRIES=3
readonly SMARTDNS_FETCH_CONNECT_TIMEOUT=10
readonly SMARTDNS_FETCH_MAX_TIME=30
readonly SMARTDNS_FETCH_MIN_FREE_KB=5120

SMARTDNS_SCRIPT_PATH="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)/$(basename -- "${BASH_SOURCE[0]}")"
readonly SMARTDNS_SCRIPT_PATH
SMARTDNS_SCRIPT_DIR="$(dirname -- "${SMARTDNS_SCRIPT_PATH}")"
readonly SMARTDNS_SCRIPT_DIR

SMARTDNS_REMOTE_REF="${SMARTDNS_DEFAULT_REF}"
SMARTDNS_ROOT="${SMARTDNS_SCRIPT_DIR}"
SMARTDNS_STAGE_DIR=""

# BEGIN_SMARTDNS_MANIFEST
declare -rA _SMARTDNS_MANIFEST_SHA256=(
    ["core/backup.sh"]="91f156a44eddeb518ecf7d555bf5b7fa9ff9a1e0e5f4a804634fc4e3a073458e"
    ["core/common.sh"]="e9c3ea58d0379263f6a28e995b020f9c80d6fa71c5abfd1fcd59a72acc88c028"
    ["core/constants.sh"]="abb99554ccc00265f4a0325b82e193fe3aa02ed5a0729fbf220f824efee4e554"
    ["core/github.sh"]="74e764254fd5c05b2631c0f65388aff6adddf872778892fd0043bca710a69331"
    ["core/i18n.sh"]="b694fd770d472c9b571e0bc72e37286938e56c8aad3f03b17c2a4086cb662013"
    ["core/logging.sh"]="32ec23649e997d2fc17ba15a19ace8fdeb491c8be6338bf0e0f2846b2a3cbaf7"
    ["core/rollback.sh"]="78bd4de17c5da2b9ef4d0e224221a5b1da78ca451708d49af4ec38cb2adedc52"
    ["core/system.sh"]="b3b1b36a13bba51d5451cd3d36e10a93696615df01f553bd13f0aaa1e397c3fd"
    ["core/validation.sh"]="6078947a8762257baf13d42f0b040a0badac0fc913b5f0d54ada6e0f33eed336"
    ["modules/caddy.sh"]="fc368268a944d5d99858b5bd83b2f4696c059289c07fb85b5430ef922bd6fc63"
    ["modules/cover_site.sh"]="f192763edaf1ceffd8591c62d48b3225c327169b3a17faab6784382dd9c177c3"
    ["modules/dns_adguardhome.sh"]="0394b44eda6f61b2ae2cc3cdba10a2c52d5e752dc2c45703414ee18ef7ad59d8"
    ["modules/dns_oxidns.sh"]="6ade5f851dffc46c1589e5fc3ea3d3d2c1ecac44bf59f31959cf624e4130be76"
    ["modules/domains.sh"]="96386ed051ce3c47e9b898a6c01edea32b3b0de78f8a942e3ea85d26d8f98f23"
    ["modules/firewall.sh"]="9af99a56a38268dbdca050cd9982dc2a349909ae5f30cb46750ed693b9911f68"
    ["modules/init_server.sh"]="4757537b82885f4c37ab1dba5b7d5b4418564a7b0f394c0b0d587e6272db8842"
    ["modules/maintenance.sh"]="096faaaa7278b942a0ce299ee4ce4cdae89aec2380f5a2c352c5c92e218182c7"
    ["modules/nspawn.sh"]="42ecfb3c2a30e4933c641cc5d3c0f2a6e93e53642c78487ac74ada749eee374a"
    ["modules/telegram.sh"]="49e46092a8487b76cb2dd91258a67401755253bb39e75c2a3000bdebff47d7d3"
    ["modules/tls.sh"]="a21b25172c36ad44d15a59470742fb9c16f33420279a07d87ae974afd11d9567"
    ["modules/uninstall.sh"]="2a99d790c5e4f1df0ce49f9c597d34a8fbe890eb075b33116f39d2a410f3a1c4"
    ["modules/xray.sh"]="1ffc021ed6a307855bd1cf61b9e1acb0a460b7229bad73ca94c8f17a947b8662"
)
# END_SMARTDNS_MANIFEST

# Граф прямых межфайловых зависимостей модулей (транзитивное разрешение в core/github.sh)
# shellcheck disable=SC2034
declare -rA _SMARTDNS_MODULE_DEPS=(
    ["core/constants.sh"]=""
    ["core/i18n.sh"]="core/constants.sh"
    ["core/logging.sh"]="core/constants.sh core/i18n.sh"
    ["core/common.sh"]="core/constants.sh core/i18n.sh core/logging.sh"
    ["core/system.sh"]="core/constants.sh core/i18n.sh core/logging.sh core/common.sh core/backup.sh"
    ["core/validation.sh"]="core/constants.sh core/i18n.sh core/logging.sh core/common.sh"
    ["core/backup.sh"]="core/constants.sh core/i18n.sh core/logging.sh core/common.sh"
    ["core/rollback.sh"]="core/constants.sh core/i18n.sh core/logging.sh core/common.sh core/backup.sh core/validation.sh"
    ["modules/init_server.sh"]="core/system.sh core/backup.sh"
    ["modules/domains.sh"]="core/system.sh core/backup.sh"
    ["modules/tls.sh"]="core/system.sh core/backup.sh core/validation.sh"
    ["modules/dns_oxidns.sh"]="core/system.sh core/backup.sh core/validation.sh modules/domains.sh"
    ["modules/dns_adguardhome.sh"]="core/system.sh core/backup.sh core/validation.sh modules/domains.sh"
    ["modules/xray.sh"]="core/system.sh core/backup.sh modules/domains.sh"
    ["modules/cover_site.sh"]="core/system.sh core/backup.sh"
    ["modules/caddy.sh"]="core/system.sh core/backup.sh core/validation.sh modules/cover_site.sh modules/tls.sh"
    ["modules/firewall.sh"]="core/system.sh core/backup.sh modules/caddy.sh"
    ["modules/maintenance.sh"]="core/system.sh core/backup.sh core/rollback.sh core/validation.sh modules/domains.sh modules/tls.sh modules/dns_oxidns.sh modules/dns_adguardhome.sh modules/xray.sh modules/cover_site.sh modules/caddy.sh modules/firewall.sh"
    ["modules/uninstall.sh"]="core/system.sh core/backup.sh modules/caddy.sh modules/firewall.sh"
    ["modules/nspawn.sh"]="core/system.sh core/backup.sh core/validation.sh"
    ["modules/telegram.sh"]="core/system.sh core/validation.sh modules/caddy.sh"
)

# Базовый список файлов ядра, загружаемый на Этапе 2 подготовки
# shellcheck disable=SC2034
readonly -a SMARTDNS_CORE_FILES=(
    "core/constants.sh"
    "core/i18n.sh"
    "core/logging.sh"
    "core/common.sh"
    "core/backup.sh"
    "core/validation.sh"
    "core/system.sh"
    "core/rollback.sh"
)

declare -A _SMARTDNS_LOADED_FILES=()

_sd_bootstrap_cleanup() {
    if [[ -n "${SMARTDNS_STAGE_DIR:-}" && -d "${SMARTDNS_STAGE_DIR}" ]]; then
        rm -rf -- "${SMARTDNS_STAGE_DIR}" 2>/dev/null || true
        SMARTDNS_STAGE_DIR=""
    fi
}
trap '_sd_bootstrap_cleanup' EXIT

_sd_boot_log() {
    local level="$1"
    local msg="$2"
    if declare -F log_msg >/dev/null 2>&1; then
        case "${level}" in
            ERROR)   log_error "bootstrap.log" "${msg}" ;;
            WARNING) log_warn "bootstrap.log" "${msg}" ;;
            *)       log_info "bootstrap.log" "${msg}" ;;
        esac
    else
        printf '[%s] [bootstrap] %s\n' "${level}" "${msg}" >&2
    fi
}

_sd_validate_ref() {
    local ref="$1"
    if [[ "${ref}" == *".."* ]]; then
        return 1
    fi
    # Допускаются: dev, dev/<name>, main, семантический тег vX.Y.Z* или 40-символьный commit SHA
    if [[ "${ref}" =~ ^(dev|dev/[A-Za-z0-9][A-Za-z0-9._-]*|main|v[0-9]+\.[0-9]+\.[0-9]+([.-][A-Za-z0-9._-]+)?|[0-9a-f]{40})$ ]]; then
        return 0
    fi
    return 1
}

_sd_remote_url_for() {
    local rel="$1"
    if ! _sd_validate_ref "${SMARTDNS_REMOTE_REF}"; then
        _sd_boot_log "ERROR" "Invalid GitHub ref: ${SMARTDNS_REMOTE_REF}"
        return 1
    fi
    if [[ ! "${rel}" =~ ^(install\.sh|(core|modules)/[a-z0-9_]+\.sh)$ ]]; then
        _sd_boot_log "ERROR" "Rejected unsafe relative path: ${rel}"
        return 1
    fi

    local ref_path=""
    case "${SMARTDNS_REMOTE_REF}" in
        dev|dev/*|main) ref_path="refs/heads/${SMARTDNS_REMOTE_REF}" ;;
        v*)             ref_path="refs/tags/${SMARTDNS_REMOTE_REF}" ;;
        *)              ref_path="${SMARTDNS_REMOTE_REF}" ;;
    esac

    printf '%s/%s/%s/%s/%s' \
        "${SMARTDNS_GH_HOST}" \
        "${SMARTDNS_GH_OWNER}" \
        "${SMARTDNS_GH_REPO}" \
        "${ref_path}" \
        "${rel}"
}

_sd_sha256_of() {
    local fpath="$1"
    sha256sum "${fpath}" 2>/dev/null | awk '{print tolower($1)}'
}

_sd_check_module_headers() {
    local rel="$1"
    local fpath="$2"
    local api_line ver_line
    api_line="$(head -n 15 "${fpath}" | awk -F'=' '/^# SMARTDNS_MODULE_API=/{print $2; exit}')"
    ver_line="$(head -n 15 "${fpath}" | awk -F'=' '/^# SMARTDNS_MODULE_VERSION=/{print $2; exit}')"
    if [[ "${api_line}" != "${SMARTDNS_MODULE_API}" ]]; then
        _sd_boot_log "ERROR" "Incompatible module API in ${rel}: expected ${SMARTDNS_MODULE_API}, got '${api_line:-missing}'."
        return 1
    fi
    if [[ "${ver_line}" != "${SMARTDNS_INSTALLER_VERSION}" ]]; then
        _sd_boot_log "ERROR" "Version mismatch in ${rel}: expected ${SMARTDNS_INSTALLER_VERSION}, got '${ver_line:-missing}'."
        return 1
    fi
    return 0
}

_sd_file_matches_manifest() {
    local rel="$1"
    local fpath="$2"
    local expected actual

    expected="${_SMARTDNS_MANIFEST_SHA256[${rel}]:-}"
    [[ "${expected}" =~ ^[0-9a-f]{64}$ ]] || return 1
    [[ -f "${fpath}" && -r "${fpath}" && -s "${fpath}" ]] || return 1

    actual="$(_sd_sha256_of "${fpath}")"
    [[ "${actual}" == "${expected}" ]] || return 1
    _sd_check_module_headers "${rel}" "${fpath}" >/dev/null 2>&1 || return 1
    return 0
}

_sd_check_free_space() {
    local target_dir="$1"
    local avail_kb=""
    avail_kb="$(df -Pk "${target_dir}" 2>/dev/null | awk 'NR==2 {print $4}' || true)"
    if [[ "${avail_kb}" =~ ^[0-9]+$ ]] && (( avail_kb < SMARTDNS_FETCH_MIN_FREE_KB )); then
        _sd_boot_log "ERROR" "Insufficient disk space in ${target_dir}: ${avail_kb} KB available, need >= ${SMARTDNS_FETCH_MIN_FREE_KB} KB."
        return 1
    fi
    return 0
}

_sd_download_once() {
    local url="$1"
    local out_file="$2"
    local err_file="$3"
    local http_code="" rc=0

    rm -f "${out_file}" "${err_file}"

    # Строгий запрет любых не-HTTPS и сторонних URL
    local allowed_prefix="${SMARTDNS_GH_HOST}/${SMARTDNS_GH_OWNER}/${SMARTDNS_GH_REPO}/"
    if [[ "${url}" != "${allowed_prefix}"* ]]; then
        printf 'UNTRUSTED_URL_BLOCKED' > "${err_file}"
        printf '000'
        return 2
    fi

    if command -v curl >/dev/null 2>&1; then
        http_code="$(curl -sSL \
            --proto '=https' --proto-redir '=https' --tlsv1.2 \
            --connect-timeout "${SMARTDNS_FETCH_CONNECT_TIMEOUT}" \
            --max-time "${SMARTDNS_FETCH_MAX_TIME}" \
            -o "${out_file}" \
            -w '%{http_code}' \
            "${url}" 2>"${err_file}")" || rc=$?
        printf '%s' "${http_code:-000}"
        if [[ "${rc}" -ne 0 ]]; then
            return 1
        fi
        if [[ "${http_code}" == "200" ]]; then
            return 0
        fi
        case "${http_code}" in
            400|401|403|404|410) return 2 ;;
            *) return 1 ;;
        esac
    fi

    if command -v wget >/dev/null 2>&1; then
        if wget --https-only --secure-protocol=TLSv1_2 \
            --timeout="${SMARTDNS_FETCH_MAX_TIME}" --tries=1 \
            -S -q -O "${out_file}" "${url}" 2>"${err_file}"; then
            printf '200'
            return 0
        fi
        http_code="$(awk '/^[[:space:]]*HTTP\/[0-9.]+/{c=$2} END{print c}' "${err_file}" 2>/dev/null || true)"
        printf '%s' "${http_code:-000}"
        case "${http_code}" in
            400|401|403|404|410) return 2 ;;
            *) return 1 ;;
        esac
    fi

    printf 'Neither curl nor wget is installed' > "${err_file}"
    printf '000'
    return 2
}

_sd_validate_staged_file() {
    local rel="$1"
    local tmp_file="$2"
    local expected actual

    if [[ ! -f "${tmp_file}" || ! -s "${tmp_file}" ]]; then
        _sd_boot_log "ERROR" "Downloaded file is empty or missing: ${rel}"
        return 1
    fi
    if head -n 1 "${tmp_file}" | grep -qiE '^[[:space:]]*<(!doctype|html)'; then
        _sd_boot_log "ERROR" "Received HTML instead of shell script for ${rel}."
        return 1
    fi
    if LC_ALL=C grep -q $'\r' "${tmp_file}"; then
        _sd_boot_log "ERROR" "File ${rel} contains invalid CRLF line endings."
        return 1
    fi
    if ! bash -n "${tmp_file}" >/dev/null 2>&1; then
        _sd_boot_log "ERROR" "Bash syntax check (bash -n) failed for ${rel}."
        return 1
    fi
    if ! _sd_check_module_headers "${rel}" "${tmp_file}"; then
        return 1
    fi

    expected="${_SMARTDNS_MANIFEST_SHA256[${rel}]:-}"
    actual="$(_sd_sha256_of "${tmp_file}")"
    if [[ -z "${expected}" || "${actual}" != "${expected}" ]]; then
        _sd_boot_log "ERROR" "SHA-256 mismatch for ${rel}: expected ${expected:-<none>}, got ${actual:-<none>}."
        return 1
    fi
    return 0
}

_sd_bootstrap_check_env() {
    local tool missing=()
    for tool in bash sha256sum mktemp awk grep; do
        if ! command -v "${tool}" >/dev/null 2>&1; then
            missing+=("${tool}")
        fi
    done
    if ! command -v curl >/dev/null 2>&1 && ! command -v wget >/dev/null 2>&1; then
        missing+=("curl|wget")
    fi
    if (( ${#missing[@]} > 0 )); then
        _sd_boot_log "ERROR" "Missing required system tools for bootstrap: ${missing[*]}"
        return 1
    fi

    # Ранняя проверка совместимости ОС на Linux (пропускается на MSYS/MINGW для локальных тестов)
    if [[ -r /etc/os-release ]]; then
        local os_id os_ver
        os_id="$(awk -F= '$1=="ID"{gsub(/"/,"",$2); print tolower($2)}' /etc/os-release)"
        os_ver="$(awk -F= '$1=="VERSION_ID"{gsub(/"/,"",$2); print $2}' /etc/os-release)"
        case "${os_id}" in
            debian|ubuntu) ;;
            *)
                _sd_boot_log "ERROR" "Unsupported OS: ${os_id} ${os_ver}. Supported: Debian 12/13 and Ubuntu 22.04/24.04."
                return 1
                ;;
        esac
    fi

    # Выбор рабочей директории кэша модулей
    if [[ ! -w "${SMARTDNS_ROOT}" ]]; then
        if [[ "${EUID:-1}" -eq 0 ]]; then
            SMARTDNS_ROOT="/var/lib/oxidns-installer/runtime/${SMARTDNS_INSTALLER_VERSION}"
            mkdir -p "${SMARTDNS_ROOT}"
            chmod 0750 "${SMARTDNS_ROOT}"
        else
            _sd_boot_log "ERROR" "Working directory is not writable: ${SMARTDNS_ROOT}"
            return 1
        fi
    fi

    _sd_check_free_space "${SMARTDNS_ROOT}" || return 1
    return 0
}

_sd_bootstrap_loader() {
    local rel="core/github.sh"
    local dst="${SMARTDNS_ROOT}/${rel}"

    if [[ -z "${_SMARTDNS_MANIFEST_SHA256[${rel}]:-}" ]]; then
        _sd_boot_log "ERROR" "Manifest does not contain ${rel}. Run scripts/sync-manifest.sh."
        return 1
    fi

    if ! _sd_file_matches_manifest "${rel}" "${dst}"; then
        local stage_dir err_file url staged_path attempt delay http_code dl_rc err_msg
        stage_dir="$(mktemp -d "${SMARTDNS_ROOT}/.sd-boot.XXXXXX")" || {
            _sd_boot_log "ERROR" "Failed to create bootstrap staging directory in ${SMARTDNS_ROOT}."
            return 1
        }
        chmod 0700 "${stage_dir}"
        SMARTDNS_STAGE_DIR="${stage_dir}"
        err_file="${stage_dir}/.err"
        staged_path="${stage_dir}/github.sh"

        url="$(_sd_remote_url_for "${rel}")" || return 1
        _sd_boot_log "INFO" "Fetching verified bootstrap loader ${rel} (ref=${SMARTDNS_REMOTE_REF})..."

        attempt=1
        while true; do
            dl_rc=0
            http_code="$(_sd_download_once "${url}" "${staged_path}" "${err_file}")" || dl_rc=$?
            if [[ "${dl_rc}" -eq 0 ]]; then
                if _sd_validate_staged_file "${rel}" "${staged_path}"; then
                    break
                fi
                _sd_bootstrap_cleanup
                return 1
            fi

            err_msg="$(head -n 1 "${err_file}" 2>/dev/null || true)"
            if [[ "${http_code}" == "403" ]]; then
                _sd_boot_log "ERROR" "GitHub returned HTTP 403 (forbidden or rate-limited) for ${rel}."
                _sd_bootstrap_cleanup
                return 1
            elif [[ "${http_code}" == "404" ]]; then
                _sd_boot_log "ERROR" "GitHub returned HTTP 404 (not found) for ${rel} at ref '${SMARTDNS_REMOTE_REF}'."
                _sd_bootstrap_cleanup
                return 1
            elif [[ "${dl_rc}" -eq 2 || "${attempt}" -ge "${SMARTDNS_FETCH_RETRIES}" ]]; then
                _sd_boot_log "ERROR" "Failed to fetch ${rel} (HTTP=${http_code}${err_msg:+, ${err_msg}})."
                _sd_bootstrap_cleanup
                return 1
            fi

            delay=$(( attempt * 2 ))
            _sd_boot_log "WARNING" "Transient download error for ${rel} (attempt ${attempt}/${SMARTDNS_FETCH_RETRIES}, HTTP=${http_code}); retrying in ${delay}s..."
            sleep "${delay}"
            attempt=$(( attempt + 1 ))
        done

        mkdir -p "$(dirname -- "${dst}")"
        chmod 0640 "${staged_path}" 2>/dev/null || true
        mv -f "${staged_path}" "${dst}"
        _sd_bootstrap_cleanup
    fi

    # shellcheck source=/dev/null
    source "${dst}"
    _SMARTDNS_LOADED_FILES["${rel}"]=1
}

_sd_bootstrap_print_usage() {
    cat <<USAGE_EOF
Unified SmartDNS + SNI Proxy Installer (v${SMARTDNS_INSTALLER_VERSION}, modular Caddy edition)
Usage: sudo bash ./install.sh [--ref <dev/name|main|tag|commit-sha>] [OPTIONS]

Bootstrap & Loader flags:
  --version                  Show installer version and active Git ref
  --ref <ref>                Pin GitHub ref (dev, dev/<name>, main, vX.Y.Z*, or 40-char SHA)
  --verify-cache             Verify integrity of locally cached core/modules
  --self-update              Check and atomically sync install.sh & cached components
  --help, -h                 Show full help
USAGE_EOF
}

_sd_main_bootstrap() {
    local -a pass_args=()
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --version)
                printf 'smartdns-installer %s (api=%s, repo=%s/%s, ref=%s)\n' \
                    "${SMARTDNS_INSTALLER_VERSION}" \
                    "${SMARTDNS_MODULE_API}" \
                    "${SMARTDNS_GH_OWNER}" \
                    "${SMARTDNS_GH_REPO}" \
                    "${SMARTDNS_REMOTE_REF}"
                return 0
                ;;
            --ref)
                if [[ $# -lt 2 ]] || ! _sd_validate_ref "$2"; then
                    _sd_boot_log "ERROR" "Invalid --ref value '${2:-}'. Allowed: dev, dev/<name>, main, vX.Y.Z*, or 40-char lowercase SHA."
                    return 1
                fi
                SMARTDNS_REMOTE_REF="$2"
                shift 2
                ;;
            --ref=*)
                local ref_val="${1#--ref=}"
                if ! _sd_validate_ref "${ref_val}"; then
                    _sd_boot_log "ERROR" "Invalid --ref value '${ref_val}'. Allowed: dev, dev/<name>, main, vX.Y.Z*, or 40-char lowercase SHA."
                    return 1
                fi
                SMARTDNS_REMOTE_REF="${ref_val}"
                shift
                ;;
            *)
                pass_args+=("$1")
                shift
                ;;
        esac
    done

    _sd_bootstrap_check_env || return 1
    _sd_bootstrap_loader || return 1

    if (( ${#pass_args[@]} == 1 )); then
        case "${pass_args[0]}" in
            --verify-cache)
                github_verify_cache
                return $?
                ;;
            --self-update)
                github_self_update
                return $?
                ;;
            --help|-h)
                if [[ -z "${_SMARTDNS_MANIFEST_SHA256[core/constants.sh]:-}" ]]; then
                    _sd_bootstrap_print_usage
                    return 0
                fi
                ;;
        esac
    fi

    # Загрузка ядра (Этап 2) и передача управления основному диспетчеру (подключается на Этапах 3.4-3.8)
    if [[ -n "${_SMARTDNS_MANIFEST_SHA256[core/constants.sh]:-}" ]]; then
        smartdns_load_core || return 1
        if declare -F smartdns_dispatch_main >/dev/null 2>&1; then
            if (( ${#pass_args[@]} > 0 )); then
                smartdns_dispatch_main "${pass_args[@]}"
            else
                smartdns_dispatch_main
            fi
            return $?
        fi
    fi

    _sd_bootstrap_print_usage
    return 0
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    _sd_main_bootstrap "$@"
fi
