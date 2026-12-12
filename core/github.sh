#!/usr/bin/env bash
# SMARTDNS_MODULE_NAME=github
# SMARTDNS_MODULE_API=1
# SMARTDNS_MODULE_VERSION=5.0.0-stealth
# GitHub on-demand module loader with transitive dependency resolution & SHA-256 verification.

declare -gA _SD_DEP_STATE=()
declare -ga _SD_EXPANDED_LIST=()

github_check_connectivity() {
    local probe_url err_file http_code rc=0
    probe_url="$(_sd_remote_url_for "install.sh")" || return 1
    err_file="$(mktemp "${SMARTDNS_ROOT}/.sd-probe.XXXXXX")" || return 1

    if command -v curl >/dev/null 2>&1; then
        http_code="$(curl -sSI \
            --proto '=https' --proto-redir '=https' --tlsv1.2 \
            --connect-timeout "${SMARTDNS_FETCH_CONNECT_TIMEOUT}" \
            --max-time "${SMARTDNS_FETCH_MAX_TIME}" \
            -o /dev/null -w '%{http_code}' \
            "${probe_url}" 2>"${err_file}")" || rc=$?
    elif command -v wget >/dev/null 2>&1; then
        if wget --spider --https-only --secure-protocol=TLSv1_2 \
            --timeout="${SMARTDNS_FETCH_MAX_TIME}" --tries=1 \
            -S -q "${probe_url}" 2>"${err_file}"; then
            http_code="200"
        else
            rc=1
            http_code="$(awk '/^[[:space:]]*HTTP\/[0-9.]+/{c=$2} END{print c}' "${err_file}" 2>/dev/null || true)"
        fi
    else
        rm -f "${err_file}"
        _sd_boot_log "ERROR" "Neither curl nor wget is available to check GitHub connectivity."
        return 1
    fi

    local err_msg=""
    err_msg="$(head -n 1 "${err_file}" 2>/dev/null || true)"
    rm -f "${err_file}"

    if [[ "${rc}" -eq 0 && "${http_code}" == "200" ]]; then
        return 0
    fi
    case "${http_code:-000}" in
        403) _sd_boot_log "ERROR" "GitHub access denied or rate-limited (HTTP 403) for ref '${SMARTDNS_REMOTE_REF}'." ;;
        404) _sd_boot_log "ERROR" "GitHub ref '${SMARTDNS_REMOTE_REF}' or install.sh not found (HTTP 404)." ;;
        *)   _sd_boot_log "ERROR" "GitHub is unreachable (HTTP=${http_code:-000}${err_msg:+, ${err_msg}})." ;;
    esac
    return 1
}

_github_dfs_deps() {
    local rel="$1"
    local st="${_SD_DEP_STATE[${rel}]:-0}"
    if [[ "${st}" == "2" ]]; then
        return 0
    fi
    if [[ "${st}" == "1" ]]; then
        _sd_boot_log "ERROR" "Cyclic module dependency detected at '${rel}'."
        return 1
    fi
    if [[ -z "${_SMARTDNS_MANIFEST_SHA256[${rel}]:-}" ]]; then
        _sd_boot_log "ERROR" "Requested module '${rel}' is missing from manifest v${SMARTDNS_INSTALLER_VERSION}."
        return 1
    fi

    _SD_DEP_STATE["${rel}"]=1
    local deps_str="${_SMARTDNS_MODULE_DEPS[${rel}]:-}"
    if [[ -n "${deps_str}" ]]; then
        local -a deps_arr=()
        local dep
        read -r -a deps_arr <<<"${deps_str}"
        for dep in "${deps_arr[@]}"; do
            _github_dfs_deps "${dep}" || return 1
        done
    fi
    _SD_DEP_STATE["${rel}"]=2
    _SD_EXPANDED_LIST+=("${rel}")
    return 0
}

github_expand_deps() {
    _SD_DEP_STATE=()
    _SD_EXPANDED_LIST=()
    local rel
    for rel in "$@"; do
        _github_dfs_deps "${rel}" || return 1
    done
    return 0
}

github_ensure_files() {
    local missing=()
    local -A seen_missing=()
    local rel dst

    for rel in "$@"; do
        if [[ -z "${_SMARTDNS_MANIFEST_SHA256[${rel}]:-}" ]]; then
            _sd_boot_log "ERROR" "Unknown component outside manifest v${SMARTDNS_INSTALLER_VERSION}: ${rel}"
            return 1
        fi
        if [[ -n "${seen_missing[${rel}]:-}" ]]; then
            continue
        fi
        dst="${SMARTDNS_ROOT}/${rel}"
        if ! _sd_file_matches_manifest "${rel}" "${dst}"; then
            if [[ -e "${dst}" ]]; then
                _sd_boot_log "WARNING" "Local file ${rel} failed integrity/version check; re-downloading cleanly from GitHub."
            fi
            seen_missing["${rel}"]=1
            missing+=("${rel}")
        fi
    done

    if (( ${#missing[@]} == 0 )); then
        return 0
    fi

    if [[ ! -w "${SMARTDNS_ROOT}" ]]; then
        _sd_boot_log "ERROR" "No write permission in ${SMARTDNS_ROOT} to download components (${missing[*]})."
        return 1
    fi
    _sd_check_free_space "${SMARTDNS_ROOT}" || return 1
    github_check_connectivity || return 1

    local stage_dir err_file url staged_path attempt delay http_code dl_rc err_msg
    stage_dir="$(mktemp -d "${SMARTDNS_ROOT}/.sd-fetch.XXXXXX")" || {
        _sd_boot_log "ERROR" "Failed to create staging directory in ${SMARTDNS_ROOT}."
        return 1
    }
    chmod 0700 "${stage_dir}"
    SMARTDNS_STAGE_DIR="${stage_dir}"
    err_file="${stage_dir}/.fetch.err"

    _sd_boot_log "INFO" "Fetching ${#missing[@]} verified component(s) for v${SMARTDNS_INSTALLER_VERSION} (ref=${SMARTDNS_REMOTE_REF})..."

    # Атомарная пакетная загрузка: сначала скачиваем и проверяем ВСЕ файлы в staging
    for rel in "${missing[@]}"; do
        url="$(_sd_remote_url_for "${rel}")" || { _sd_bootstrap_cleanup; return 1; }
        staged_path="${stage_dir}/${rel}"
        mkdir -p "$(dirname -- "${staged_path}")"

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
                _sd_boot_log "ERROR" "GitHub HTTP 403 (forbidden / rate limit) while downloading ${rel}."
                _sd_bootstrap_cleanup
                return 1
            elif [[ "${http_code}" == "404" ]]; then
                _sd_boot_log "ERROR" "GitHub HTTP 404 (missing module) for ${rel} at ref '${SMARTDNS_REMOTE_REF}'."
                _sd_bootstrap_cleanup
                return 1
            elif [[ "${dl_rc}" -eq 2 || "${attempt}" -ge "${SMARTDNS_FETCH_RETRIES}" ]]; then
                _sd_boot_log "ERROR" "Download failed for ${rel} after ${attempt} attempt(s) (HTTP=${http_code}${err_msg:+, ${err_msg}})."
                _sd_bootstrap_cleanup
                return 1
            fi

            delay=$(( attempt * 2 ))
            _sd_boot_log "WARNING" "Connection issue downloading ${rel} (attempt ${attempt}/${SMARTDNS_FETCH_RETRIES}, HTTP=${http_code}); retrying in ${delay}s..."
            sleep "${delay}"
            attempt=$(( attempt + 1 ))
        done
    done

    # Все файлы прошли проверки — атомарно переносим в рабочую директорию
    for rel in "${missing[@]}"; do
        dst="${SMARTDNS_ROOT}/${rel}"
        staged_path="${stage_dir}/${rel}"
        mkdir -p "$(dirname -- "${dst}")"
        chmod 0640 "${staged_path}" 2>/dev/null || true
        mv -f "${staged_path}" "${dst}"
    done

    _sd_bootstrap_cleanup
    return 0
}

smartdns_load_modules() {
    github_expand_deps "$@" || return 1
    if (( ${#_SD_EXPANDED_LIST[@]} == 0 )); then
        return 0
    fi

    github_ensure_files "${_SD_EXPANDED_LIST[@]}" || return 1

    local rel fpath
    for rel in "${_SD_EXPANDED_LIST[@]}"; do
        if [[ -n "${_SMARTDNS_LOADED_FILES[${rel}]:-}" ]]; then
            continue
        fi
        fpath="${SMARTDNS_ROOT}/${rel}"
        if ! _sd_file_matches_manifest "${rel}" "${fpath}"; then
            _sd_boot_log "ERROR" "Pre-source integrity check failed for ${rel}."
            return 1
        fi
        # shellcheck source=/dev/null
        source "${fpath}"
        _SMARTDNS_LOADED_FILES["${rel}"]=1
    done
    return 0
}

smartdns_load_core() {
    smartdns_load_modules "${SMARTDNS_CORE_FILES[@]}"
}

github_verify_cache() {
    local rel fpath checked=0 failed=0
    if (( ${#_SMARTDNS_MANIFEST_SHA256[@]} > 0 )); then
        for rel in "${!_SMARTDNS_MANIFEST_SHA256[@]}"; do
            fpath="${SMARTDNS_ROOT}/${rel}"
            if [[ -e "${fpath}" ]]; then
                checked=$(( checked + 1 ))
                if ! _sd_file_matches_manifest "${rel}" "${fpath}"; then
                    _sd_boot_log "ERROR" "Cache integrity mismatch: ${rel}"
                    failed=$(( failed + 1 ))
                fi
            fi
        done
    fi
    if (( failed > 0 )); then
        _sd_boot_log "ERROR" "Cache verification failed: ${failed} of ${checked} cached file(s) corrupted or out of version."
        return 1
    fi
    _sd_boot_log "INFO" "Cache verification OK (${checked} cached file(s) verified against v${SMARTDNS_INSTALLER_VERSION})."
    return 0
}

github_self_update() {
    if [[ ! -w "${SMARTDNS_SCRIPT_DIR}" ]]; then
        _sd_boot_log "ERROR" "Cannot self-update: ${SMARTDNS_SCRIPT_DIR} is not writable."
        return 1
    fi
    github_check_connectivity || return 1

    local stage_dir err_file url staged_install http_code dl_rc new_ver
    stage_dir="$(mktemp -d "${SMARTDNS_SCRIPT_DIR}/.sd-selfupd.XXXXXX")" || return 1
    chmod 0700 "${stage_dir}"
    SMARTDNS_STAGE_DIR="${stage_dir}"
    err_file="${stage_dir}/.err"
    staged_install="${stage_dir}/install.sh"
    url="$(_sd_remote_url_for "install.sh")" || { _sd_bootstrap_cleanup; return 1; }

    dl_rc=0
    http_code="$(_sd_download_once "${url}" "${staged_install}" "${err_file}")" || dl_rc=$?
    if [[ "${dl_rc}" -ne 0 ]]; then
        _sd_boot_log "ERROR" "Failed to download updated install.sh from ref '${SMARTDNS_REMOTE_REF}' (HTTP=${http_code})."
        _sd_bootstrap_cleanup
        return 1
    fi

    if [[ ! -s "${staged_install}" ]] \
        || head -n 1 "${staged_install}" | grep -qiE '^[[:space:]]*<(!doctype|html)' \
        || LC_ALL=C grep -q $'\r' "${staged_install}" \
        || ! bash -n "${staged_install}" >/dev/null 2>&1 \
        || ! grep -q '^# BEGIN_SMARTDNS_MANIFEST$' "${staged_install}"; then
        _sd_boot_log "ERROR" "Downloaded install.sh failed safety/syntax/manifest validation; update aborted."
        _sd_bootstrap_cleanup
        return 1
    fi

    new_ver="$(awk -F'"' '/^readonly SMARTDNS_INSTALLER_VERSION=/{print $2; exit}' "${staged_install}")"
    if [[ -z "${new_ver}" ]]; then
        _sd_boot_log "ERROR" "Downloaded install.sh does not declare SMARTDNS_INSTALLER_VERSION."
        _sd_bootstrap_cleanup
        return 1
    fi

    chmod --reference="${SMARTDNS_SCRIPT_PATH}" "${staged_install}" 2>/dev/null || chmod 0755 "${staged_install}"
    mv -f "${staged_install}" "${SMARTDNS_SCRIPT_PATH}"
    _sd_bootstrap_cleanup
    _sd_boot_log "INFO" "Updated install.sh atomically to v${new_ver} (ref=${SMARTDNS_REMOTE_REF})."
    return 0
}
