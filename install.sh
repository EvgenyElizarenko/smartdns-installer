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
    ["core/backup.sh"]="03997123cd795b93b6dc7b2737bbe63ccf3db68ca13e90b40229de84d3ba0871"
    ["core/common.sh"]="e9c3ea58d0379263f6a28e995b020f9c80d6fa71c5abfd1fcd59a72acc88c028"
    ["core/constants.sh"]="1d5b30531de93f71fabed8762bb31ea5d725b328c0a0efcb91cedd44725c6c2f"
    ["core/github.sh"]="ad25b7943f7805f743a1299c9d8cbb479a31aec1da062b6eca05feae7d653f09"
    ["core/i18n.sh"]="1de7c742f1352e8b44cd211b7a57c9c00f450bf98277ed6a6645d3b5ea3c4ea7"
    ["core/logging.sh"]="32ec23649e997d2fc17ba15a19ace8fdeb491c8be6338bf0e0f2846b2a3cbaf7"
    ["core/rollback.sh"]="d100280828ceba6e733c0e22207c2b8b1208441826f4b8ca6ff361f7f4b4d1d1"
    ["core/system.sh"]="c45d6d84e80441d31ebc29c4ad19832d026757b627d84551daf86626402a957d"
    ["core/validation.sh"]="6078947a8762257baf13d42f0b040a0badac0fc913b5f0d54ada6e0f33eed336"
    ["modules/caddy.sh"]="00541bdf7a21ea94dd7394f7a01b0edfd94996fc770c9273974246e123da9012"
    ["modules/cover_site.sh"]="7404c21bc4527029f5a4786fcbb0168b1b9bfb4dd83041dbb7d7f26f09363c4c"
    ["modules/dns_adguardhome.sh"]="0999057db3c6222ad644a3a887b9af279561cd0091c14a6fbf273074cd819ca9"
    ["modules/dns_oxidns.sh"]="b5994902a214a029325ca5c5bd3ddc085087e6782ac8e9ea7b82db01e231ff46"
    ["modules/domains.sh"]="869c222a3346f8faf9f43a6c7c2cd5f39940f323061680b84267d219c0fd230a"
    ["modules/firewall.sh"]="f7b51fe8ef8ae0d12cbfc8ff27e8a728082c8b399cc9b0d13b01e97867769fff"
    ["modules/init_server.sh"]="edf3748a05262cb34df8e509574c1e40dbf90d67947f4c0a5f27e10c8a93eee7"
    ["modules/maintenance.sh"]="5663da9cdb0924850defce5260ed0c226cba94ba23989c8272fe703e9bd73905"
    ["modules/nspawn.sh"]="82d0b04846a09c41c78cd17c025c5fe95c00c001a0a9d17a379b11f566f53598"
    ["modules/telegram.sh"]="e25737706cc10b0bc623ad273edbc22d95287589fdb59258c0d4735d29d1a92a"
    ["modules/tls.sh"]="28f9712db173901c2988886c3c359d2fc0ed76d6c60c0ee63920223355ed6c41"
    ["modules/uninstall.sh"]="0b5a4f51c54a99ca5c44263428ab3405bbcf7696edd7d712aac6f3edf2677ccf"
    ["modules/xray.sh"]="0565ee49c9021b0579e26001e672b71a4258052a5866db4f2327478800a82e4a"
)
# END_SMARTDNS_MANIFEST

# Граф прямых межфайловых зависимостей модулей (транзитивное разрешение в core/github.sh)
# shellcheck disable=SC2034
declare -rA _SMARTDNS_MODULE_DEPS=(
    ["core/constants.sh"]=""
    ["core/i18n.sh"]="core/constants.sh"
    ["core/logging.sh"]="core/constants.sh core/i18n.sh"
    ["core/common.sh"]="core/constants.sh core/i18n.sh core/logging.sh"
    ["core/backup.sh"]="core/constants.sh core/i18n.sh core/logging.sh core/common.sh"
    ["core/validation.sh"]="core/constants.sh core/i18n.sh core/logging.sh core/common.sh"
    ["core/system.sh"]="core/constants.sh core/i18n.sh core/logging.sh core/common.sh core/backup.sh"
    ["core/rollback.sh"]="core/constants.sh core/i18n.sh core/logging.sh core/common.sh core/backup.sh core/validation.sh"
    ["modules/init_server.sh"]="core/system.sh core/backup.sh"
    ["modules/domains.sh"]="core/system.sh core/backup.sh"
    ["modules/tls.sh"]="core/system.sh core/backup.sh core/validation.sh"
    ["modules/dns_oxidns.sh"]="core/system.sh core/backup.sh core/validation.sh modules/domains.sh"
    ["modules/dns_adguardhome.sh"]="core/system.sh core/backup.sh core/validation.sh modules/domains.sh"
    ["modules/xray.sh"]="core/system.sh core/backup.sh modules/domains.sh"
    ["modules/cover_site.sh"]="core/system.sh core/backup.sh"
    ["modules/caddy.sh"]="core/system.sh core/backup.sh core/validation.sh modules/cover_site.sh"
    ["modules/firewall.sh"]="core/system.sh core/backup.sh modules/caddy.sh"
    ["modules/maintenance.sh"]="core/system.sh core/backup.sh core/rollback.sh core/validation.sh modules/domains.sh modules/tls.sh modules/xray.sh modules/cover_site.sh modules/caddy.sh modules/firewall.sh"
    ["modules/uninstall.sh"]="core/system.sh core/backup.sh modules/caddy.sh modules/firewall.sh"
    ["modules/nspawn.sh"]="core/system.sh core/backup.sh core/validation.sh"
    ["modules/telegram.sh"]="core/system.sh core/validation.sh"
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


# ==============================================================================
# Interactive Launcher Menu & On-Demand Module CLI Dispatcher
# ==============================================================================

print_help() {
    printf_tr "M_0273"
    printf '\nProvider Hostname profile (No Cloudflare account required):\n'
    printf '  --profile hostname         Use existing Certbot certificate & provider hostname\n'
    printf '  --hostname-check           Read-only Provider Hostname preflight check\n'
    printf '\nTelegram Bot (Optional, Owner-Only):\n'
    printf '  --install-telegram-bot     Install and configure isolated Telegram Bot\n'
    printf '  --telegram-bot-config      Reconfigure Telegram Bot token/admin/modules\n'
    printf '  --telegram-bot-check       Run Telegram Bot API & ctl.sock health check\n'
    printf '  --telegram-bot-status      Show Telegram Bot service and socket status\n'
    printf '  --telegram-bot-start       Start Telegram Bot services\n'
    printf '  --telegram-bot-stop        Stop Telegram Bot services\n'
    printf '  --telegram-bot-restart     Restart Telegram Bot services\n'
    printf '  --telegram-bot-remove      Remove ONLY Telegram Bot (SmartDNS untouched)\n'
    printf '\nModular loader options:\n'
    printf '  --version                  Show installer version and active Git ref\n'
    printf '  --ref <ref>                Pin GitHub ref (dev/v5.0.0-stealth, main, vX.Y.Z, or 40-char SHA)\n'
    printf '  --verify-cache             Verify SHA-256 integrity of cached core/modules\n'
    printf '  --self-update              Atomically update install.sh from pinned GitHub ref\n'
}

run_launcher_exec() {
    local rc=0
    (
        export SCRIPT_LANG="${SCRIPT_LANG:-ru}"
        export LANGUAGE_SELECTED=1
        export SKIP_INITIAL_SETUP_IN_INSTALL="${SKIP_INITIAL_SETUP_IN_INSTALL:-0}"
        smartdns_dispatch_main "$@"
    ) || rc=$?
    if [[ -t 0 ]]; then
        printf '\n'
        local _pause=""
        read -r -p "$( [[ "${SCRIPT_LANG:-ru}" == "en" ]] && printf 'Press Enter to return to menu...' || printf 'Нажмите Enter для возврата в меню...' )" _pause || return 1
    fi
    return "${rc}"
}

run_launcher_switch_engine_submenu() {
    printf '\n  1) OxiDNS\n  2) AdGuardHome\n  0) %s\n' "$( [[ "${SCRIPT_LANG:-ru}" == "en" ]] && printf 'Back' || printf 'Назад' )"
    local c=""
    read_tr "M_0511" c
    [[ "${LAST_READ_EOF}" -eq 1 ]] && return 1
    case "${c}" in
        1) run_launcher_exec --switch-engine oxidns || true ;;
        2) run_launcher_exec --switch-engine adguardhome || true ;;
    esac
}

run_launcher_whitelist_submenu() {
    printf '\n  1) --whitelist-status\n  2) --whitelist-toggle on\n  3) --whitelist-toggle off\n  4) --whitelist-mode shared\n  5) --whitelist-mode separate\n  6) --whitelist-add <IP>\n  7) --whitelist-remove <IP>\n  8) --whitelist-flush\n  0) %s\n' "$( [[ "${SCRIPT_LANG:-ru}" == "en" ]] && printf 'Back' || printf 'Назад' )"
    local c="" ip=""
    read_tr "M_0511" c
    [[ "${LAST_READ_EOF}" -eq 1 ]] && return 1
    case "${c}" in
        1) run_launcher_exec --whitelist-status || true ;;
        2) run_launcher_exec --whitelist-toggle on || true ;;
        3) run_launcher_exec --whitelist-toggle off || true ;;
        4) run_launcher_exec --whitelist-mode shared || true ;;
        5) run_launcher_exec --whitelist-mode separate || true ;;
        6) read -r -p "IP: " ip && [[ -n "${ip}" ]] && run_launcher_exec --whitelist-add "${ip}" || true ;;
        7) read -r -p "IP: " ip && [[ -n "${ip}" ]] && run_launcher_exec --whitelist-remove "${ip}" || true ;;
        8) run_launcher_exec --whitelist-flush || true ;;
    esac
}

run_launcher_rollback_submenu() {
    local bdir=""
    read -r -p "$( [[ "${SCRIPT_LANG:-ru}" == "en" ]] && printf 'Backup path (Enter for latest): ' || printf 'Путь к бэкапу (Enter — последний): ' )" bdir || return 1
    if [[ -n "${bdir}" ]]; then
        run_launcher_exec --rollback "${bdir}" || true
    else
        run_launcher_exec --rollback || true
    fi
}

run_launcher_tgbot_submenu() {
    printf '\n  1) --install-telegram-bot\n  2) --telegram-bot-config\n  3) --telegram-bot-check\n  4) --telegram-bot-status\n  5) --telegram-bot-start\n  6) --telegram-bot-stop\n  7) --telegram-bot-restart\n  8) --telegram-bot-remove\n  0) %s\n' "$( [[ "${SCRIPT_LANG:-ru}" == "en" ]] && printf 'Back' || printf 'Назад' )"
    local c=""
    read_tr "M_0511" c
    [[ "${LAST_READ_EOF}" -eq 1 ]] && return 1
    case "${c}" in
        1) run_launcher_exec --install-telegram-bot || true ;;
        2) run_launcher_exec --telegram-bot-config || true ;;
        3) run_launcher_exec --telegram-bot-check || true ;;
        4) run_launcher_exec --telegram-bot-status || true ;;
        5) run_launcher_exec --telegram-bot-start || true ;;
        6) run_launcher_exec --telegram-bot-stop || true ;;
        7) run_launcher_exec --telegram-bot-restart || true ;;
        8) run_launcher_exec --telegram-bot-remove || true ;;
    esac
}

run_main_launcher_menu() {
    while true; do
        if [[ "${SCRIPT_LANG:-ru}" == "en" ]]; then
            cat <<MENU_EN

==============================================================================
  UNIFIED SMARTDNS INSTALLER (v${INSTALLER_VERSION}, Caddy Modular Edition)
==============================================================================
  Setup & Installation:
    [ 1] Initial server setup & SSH hardening             (--initial-setup)
    [ 2] Install SmartDNS + SNI Proxy on dedicated server (--install)
    [ 3] Install SmartDNS + SNI Proxy on dual-IP server   (--install-on-second-IP)

  Diagnostics & Maintenance:
    [ 4] Service status & DoT whitelist                   (--status)
    [ 5] Run full verification test suite                 (--test)
    [ 6] Server preflight check                           (--preflight)
    [ 7] Dual-IP systemd-nspawn audit (read-only)         (--preflight-second-IP)
    [ 8] Provider Hostname check (read-only)              (--hostname-check)
    [ 9] Update binaries, rules & TLS renewal             (--update)

  Configuration Management:
    [10] Manage proxied domain groups                     (--domain-groups)
    [11] Switch DNS backend (OxiDNS/AdGuard)              (--switch-engine)
    [12] Manage DoT IP-whitelist                          (--whitelist-*)
    [13] Sync server IP & Cloudflare DNS                  (--sync-ip)
    [14] Change root domain & certificate                 (--change-domain)
    [15] Regenerate procedural Cover Site                 (--regenerate-cover)

  Backup & Removal:
    [16] Create full system backup                        (--backup)
    [17] Rollback to a previous backup                    (--rollback)
    [18] Selective / full uninstall                       (--uninstall)

  Telegram Bot (Optional):
    [19] Telegram Bot setup & management                  (--install-telegram-bot)

    [ 0] Exit
==============================================================================
MENU_EN
        else
            cat <<MENU_RU

==============================================================================
  УСТАНОВЩИК UNIFIED SMARTDNS (v${INSTALLER_VERSION}, Caddy Modular Edition)
==============================================================================
  Настройка и установка:
    [ 1] Начальная настройка сервера и SSH                        (--initial-setup)
    [ 2] Установка SmartDNS + SNI Proxy на выделенный сервер      (--install)
    [ 3] Установка SmartDNS + SNI Proxy на сервер с 2мя IP        (--install-on-second-IP)

  Диагностика и обслуживание:
    [ 4] Статус служб и DoT whitelist                             (--status)
    [ 5] Комплексное тестирование стека                           (--test)
    [ 6] Предварительная проверка сервера                         (--preflight)
    [ 7] Аудит установки на сервер с 2мя IP (только чтение)       (--preflight-second-IP)
    [ 8] Проверка Provider Hostname (только чтение)               (--hostname-check)
    [ 9] Обновление компонентов, правил и TLS                     (--update)

  Управление конфигурацией:
    [10] Группы проксируемых доменов и импорт                     (--domain-groups)
    [11] Переключение DNS backend                                 (--switch-engine)
    [12] Управление DoT IP-whitelist                              (--whitelist-*)
    [13] Синхронизация IP и Cloudflare DNS                        (--sync-ip)
    [14] Смена корневого домена и сертификата                     (--change-domain)
    [15] Перегенерация сайта-заглушки                             (--regenerate-cover)

  Резервные копии и удаление:
    [16] Создать резервную копию                                  (--backup)
    [17] Откат к резервной копии                                  (--rollback)
    [18] Выборочное / полное удаление                             (--uninstall)

  Telegram-бот (опционально):
    [19] Установка и управление Telegram-ботом                    (--install-telegram-bot)

    [ 0] Выход
==============================================================================
MENU_RU
        fi

        local menu_choice=""
        read_tr "M_0511" menu_choice
        if [[ "${LAST_READ_EOF}" -eq 1 ]]; then
            return 0
        fi
        menu_choice="${menu_choice//$'\r'/}"
        menu_choice="${menu_choice#"${menu_choice%%[![:space:]]*}"}"
        menu_choice="${menu_choice%"${menu_choice##*[![:space:]]}"}"

        case "${menu_choice}" in
            "") continue ;;
            1)  run_launcher_exec --initial-setup || true ;;
            2)
                SKIP_INITIAL_SETUP_IN_INSTALL=1
                run_launcher_exec --install || true
                ;;
            3)  run_launcher_exec --install-on-second-IP || true ;;
            4)  run_launcher_exec --status || true ;;
            5)  run_launcher_exec --test || true ;;
            6)  run_launcher_exec --preflight || true ;;
            7)  run_launcher_exec --preflight-second-IP || true ;;
            8)  run_launcher_exec --hostname-check || true ;;
            9)  run_launcher_exec --update || true ;;
            10) run_launcher_exec --domain-groups || true ;;
            11) run_launcher_switch_engine_submenu || true ;;
            12) run_launcher_whitelist_submenu || true ;;
            13) run_launcher_exec --sync-ip || true ;;
            14) run_launcher_exec --change-domain || true ;;
            15) run_launcher_exec --regenerate-cover || true ;;
            16) run_launcher_exec --backup || true ;;
            17) run_launcher_rollback_submenu || true ;;
            18) run_launcher_exec --uninstall || true ;;
            19) run_launcher_tgbot_submenu || true ;;
            0|q|Q)
                printf_tr "M_0513"
                return 0
                ;;
            *)
                printf_tr "M_0512"
                ;;
        esac
    done
}

smartdns_dispatch_main() {
    local -a parsed_args=()
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --profile)
                if [[ $# -lt 2 ]]; then
                    printf_err_tr "HN_PROFILE_BAD" ""
                    exit 1
                fi
                INSTALL_PROFILE="${2,,}"
                if [[ "${INSTALL_PROFILE}" != "cloudflare" && "${INSTALL_PROFILE}" != "hostname" ]]; then
                    printf_err_tr "HN_PROFILE_BAD" "${INSTALL_PROFILE}"
                    exit 1
                fi
                shift 2
                ;;
            --profile=*)
                INSTALL_PROFILE="${1#--profile=}"
                INSTALL_PROFILE="${INSTALL_PROFILE,,}"
                if [[ "${INSTALL_PROFILE}" != "cloudflare" && "${INSTALL_PROFILE}" != "hostname" ]]; then
                    printf_err_tr "HN_PROFILE_BAD" "${INSTALL_PROFILE}"
                    exit 1
                fi
                shift
                ;;
            --target)
                if [[ $# -lt 2 ]]; then
                    printf_err_tr "NS_01" ""
                    exit 1
                fi
                EXEC_TARGET="${2,,}"
                if [[ "${EXEC_TARGET}" != "auto" && "${EXEC_TARGET}" != "host" && "${EXEC_TARGET}" != "container" ]]; then
                    printf_err_tr "NS_01" "${EXEC_TARGET}"
                    exit 1
                fi
                shift 2
                ;;
            --target=*)
                EXEC_TARGET="${1#--target=}"
                EXEC_TARGET="${EXEC_TARGET,,}"
                if [[ "${EXEC_TARGET}" != "auto" && "${EXEC_TARGET}" != "host" && "${EXEC_TARGET}" != "container" ]]; then
                    printf_err_tr "NS_01" "${EXEC_TARGET}"
                    exit 1
                fi
                shift
                ;;
            --second-ip)
                if [[ $# -lt 2 || -z "$2" ]]; then
                    printf_err_tr "NS_02"
                    exit 1
                fi
                SECOND_IP_ARG="$2"
                shift 2
                ;;
            --second-ip=*)
                SECOND_IP_ARG="${1#--second-ip=}"
                if [[ -z "${SECOND_IP_ARG}" ]]; then
                    printf_err_tr "NS_02"
                    exit 1
                fi
                shift
                ;;
            --second-ipv6)
                if [[ $# -lt 2 ]]; then
                    printf_err_tr "NS_03"
                    exit 1
                fi
                SECOND_IPV6_ARG="$2"
                shift 2
                ;;
            --second-ipv6=*)
                SECOND_IPV6_ARG="${1#--second-ipv6=}"
                shift
                ;;
            *)
                parsed_args+=("$1")
                shift
                ;;
        esac
    done
    set -- "${parsed_args[@]}"

    if [[ $# -eq 0 && -t 0 ]]; then
        select_interface_language
        run_main_launcher_menu
        return 0
    fi
    select_interface_language
    if [[ $# -eq 0 ]]; then
        print_help
        exit 0
    fi

    # Ленивая маршрутизация в systemd-nspawn: модуль nspawn.sh НЕ загружается на обычных серверах без контейнера
    if [[ "${CONTAINER_MODE:-0}" != "1" ]] \
        && [[ "${EXEC_TARGET}" == "container" || -f "${NSPAWN_ENV_FILE}" || -d "${NSPAWN_MACHINE_DIR}" ]]; then
        case "$1" in
            --status|--test|--update|--domain-groups|--switch-engine|--sync-ip|--change-domain|--regenerate-cover|--backup|--rollback|--uninstall|--whitelist-status|--whitelist-toggle|--whitelist-mode|--whitelist-add|--whitelist-remove|--whitelist-flush|--install-telegram-bot|--telegram-bot-config|--telegram-bot-check|--telegram-bot-status|--telegram-bot-start|--telegram-bot-stop|--telegram-bot-restart|--telegram-bot-remove)
                smartdns_load_modules "modules/nspawn.sh" || exit 1
                local resolved_target="" tgt_rc=0
                resolved_target="$(nspawn_resolve_maintenance_target)" || tgt_rc=$?
                if [[ "${tgt_rc}" -eq 2 ]]; then
                    exit 0
                elif [[ "${tgt_rc}" -ne 0 ]]; then
                    exit "${tgt_rc}"
                fi
                if [[ "${resolved_target}" == "container" ]]; then
                    check_root
                    case "$1" in
                        --update)
                            acquire_lock
                            init_logging
                            nspawn_update_container || exit 1
                            ;;
                        --uninstall)
                            acquire_lock
                            init_logging
                            nspawn_uninstall_container || exit 1
                            ;;
                        --status)
                            /usr/local/bin/smartdns-nspawn-host-net.sh status || true
                            printf '\n'
                            nspawn_exec_in_container "$@" || exit 1
                            ;;
                        *)
                            nspawn_exec_in_container "$@" || exit 1
                            ;;
                    esac
                    return 0
                fi
                ;;
        esac
    fi

    case "$1" in
        --hostname-check)
            INSTALL_PROFILE="hostname"
            ;;
        --update|--sync-ip|--switch-engine|--regenerate-cover|--test)
            smartdns_load_modules "modules/tls.sh" || exit 1
            detect_install_profile_from_context || exit 1
            if is_hostname_profile; then
                initialize_hostname_profile || exit 1
            fi
            ;;
    esac

    case "$1" in
        --help|-h)
            ACTION_MODE="help"
            print_help
            ;;
        --hostname-check)
            ACTION_MODE="preflight"
            check_root
            smartdns_load_modules "modules/tls.sh" || exit 1
            initialize_hostname_profile || exit 1
            run_hostname_check || exit 1
            ;;
        --preflight)
            ACTION_MODE="preflight"
            check_root
            run_preflight
            ;;
        --preflight-second-IP|--preflight-second-ip)
            ACTION_MODE="preflight"
            check_root
            smartdns_load_modules "modules/nspawn.sh" || exit 1
            run_preflight_second_ip 1 || exit 1
            ;;
        --install-on-second-IP|--install-on-second-ip)
            ACTION_MODE="install"
            check_root
            acquire_lock
            smartdns_load_modules "modules/nspawn.sh" || exit 1
            run_install_on_second_ip || exit 1
            ;;
        --initial-setup)
            check_root
            acquire_lock
            smartdns_load_modules "modules/init_server.sh" || exit 1
            detect_environment
            validate_os_and_resources
            init_logging
            init_reboot_lock "enforce"
            run_initial_server_setup "standalone"
            ;;
        --install)
            ACTION_MODE="install"
            check_root
            acquire_lock
            smartdns_load_modules "modules/maintenance.sh" || exit 1
            run_install
            ;;
        --switch-engine)
            ACTION_MODE="switch-engine"
            check_root
            acquire_lock
            init_logging
            smartdns_load_modules "modules/maintenance.sh" || exit 1
            run_switch_engine "${2:-}"
            ;;
        --sync-ip)
            ACTION_MODE="sync-ip"
            check_root
            acquire_lock
            init_logging
            smartdns_load_modules "modules/maintenance.sh" || exit 1
            run_sync_ip
            ;;
        --change-domain)
            ACTION_MODE="change-domain"
            check_root
            acquire_lock
            init_logging
            smartdns_load_modules "modules/maintenance.sh" || exit 1
            run_change_domain "${2:-}" || exit 1
            ;;
        --domain-groups)
            ACTION_MODE="domain-groups"
            check_root
            acquire_lock
            init_logging
            smartdns_load_modules "modules/domains.sh" || exit 1
            run_manage_domain_groups
            ;;
        --update)
            ACTION_MODE="update"
            check_root
            acquire_lock
            init_logging
            smartdns_load_modules "modules/maintenance.sh" || exit 1
            run_update
            ;;
        --regenerate-cover)
            ACTION_MODE="regenerate-cover"
            check_root
            acquire_lock
            init_logging
            smartdns_load_modules "modules/maintenance.sh" || exit 1
            run_regenerate_cover
            ;;
        --status)
            ACTION_MODE="status"
            check_root
            smartdns_load_modules "modules/maintenance.sh" || exit 1
            run_status
            ;;
        --test)
            ACTION_MODE="test"
            check_root
            smartdns_load_modules "modules/maintenance.sh" || exit 1
            run_test_suite
            ;;
        --backup)
            ACTION_MODE="backup"
            check_root
            acquire_lock
            init_logging
            create_system_backup
            ;;
        --rollback)
            ACTION_MODE="rollback"
            check_root
            acquire_lock
            init_logging
            perform_rollback "${2:-}"
            ;;
        --uninstall)
            ACTION_MODE="uninstall"
            check_root
            acquire_lock
            smartdns_load_modules "modules/uninstall.sh" || exit 1
            run_uninstall
            ;;
        --whitelist-status)
            ACTION_MODE="whitelist"
            check_root
            smartdns_load_modules "modules/firewall.sh" || exit 1
            run_whitelist_status
            ;;
        --whitelist-toggle)
            ACTION_MODE="whitelist"
            check_root
            acquire_lock
            init_logging
            smartdns_load_modules "modules/firewall.sh" || exit 1
            run_whitelist_toggle "${2:-toggle}"
            ;;
        --whitelist-mode)
            ACTION_MODE="whitelist"
            check_root
            acquire_lock
            init_logging
            smartdns_load_modules "modules/firewall.sh" || exit 1
            run_whitelist_mode "${2:-}"
            ;;
        --whitelist-add)
            ACTION_MODE="whitelist"
            check_root
            acquire_lock
            init_logging
            smartdns_load_modules "modules/firewall.sh" || exit 1
            run_whitelist_add "${2:-}"
            ;;
        --whitelist-remove)
            ACTION_MODE="whitelist"
            check_root
            acquire_lock
            init_logging
            smartdns_load_modules "modules/firewall.sh" || exit 1
            run_whitelist_remove "${2:-}"
            ;;
        --whitelist-flush)
            ACTION_MODE="whitelist"
            check_root
            acquire_lock
            init_logging
            smartdns_load_modules "modules/firewall.sh" || exit 1
            run_whitelist_flush
            ;;
        --install-telegram-bot)
            ACTION_MODE="telegram-bot"
            check_root
            acquire_lock
            init_logging
            smartdns_load_modules "modules/telegram.sh" || exit 1
            run_install_telegram_bot || exit 1
            ;;
        --telegram-bot-config)
            ACTION_MODE="telegram-bot"
            check_root
            acquire_lock
            init_logging
            smartdns_load_modules "modules/telegram.sh" || exit 1
            run_telegram_bot_config || exit 1
            ;;
        --telegram-bot-check)
            ACTION_MODE="telegram-bot"
            check_root
            smartdns_load_modules "modules/telegram.sh" || exit 1
            run_telegram_bot_check || exit 1
            ;;
        --telegram-bot-status)
            ACTION_MODE="telegram-bot"
            check_root
            smartdns_load_modules "modules/telegram.sh" || exit 1
            run_telegram_bot_status || exit 1
            ;;
        --telegram-bot-start)
            ACTION_MODE="telegram-bot"
            check_root
            acquire_lock
            init_logging
            smartdns_load_modules "modules/telegram.sh" || exit 1
            run_telegram_bot_start || exit 1
            ;;
        --telegram-bot-stop)
            ACTION_MODE="telegram-bot"
            check_root
            acquire_lock
            init_logging
            smartdns_load_modules "modules/telegram.sh" || exit 1
            run_telegram_bot_stop || exit 1
            ;;
        --telegram-bot-restart)
            ACTION_MODE="telegram-bot"
            check_root
            acquire_lock
            init_logging
            smartdns_load_modules "modules/telegram.sh" || exit 1
            run_telegram_bot_restart || exit 1
            ;;
        --telegram-bot-remove)
            ACTION_MODE="telegram-bot"
            check_root
            acquire_lock
            init_logging
            smartdns_load_modules "modules/telegram.sh" || exit 1
            run_telegram_bot_remove || exit 1
            ;;
        *)
            printf_err_tr "M_0274" "$1"
            print_help
            exit 1
            ;;
    esac
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    _sd_main_bootstrap "$@"
fi
