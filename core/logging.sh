#!/usr/bin/env bash
# SMARTDNS_MODULE_NAME=logging
# SMARTDNS_MODULE_API=1
# SMARTDNS_MODULE_VERSION=5.0.0-stealth
# Structured logging, secret redaction and ERR trap handler

init_logging() {
    if [[ "${ACTION_MODE}" == "preflight" || "${ACTION_MODE}" == "help" ]]; then
        return 0
    fi
    mkdir -p "${LOG_DIR}"
    chmod 0750 "${LOG_DIR}"
    for lf in installation.log preflight.log firewall.log dns.log xray.log certificate.log update.log rollback.log; do
        touch "${LOG_DIR}/${lf}"
        chmod 0640 "${LOG_DIR}/${lf}"
    done
}

redact_secrets() {
    local msg="$1"
    if [[ -n "${CF_API_TOKEN:-}" ]]; then
        msg="${msg//${CF_API_TOKEN}/[REDACTED_CF_TOKEN]}"
    fi
    if [[ -n "${DOH_PATH:-}" ]]; then
        msg="${msg//${DOH_PATH}/[REDACTED_DOH_PATH]}"
    fi
    if [[ -n "${AGH_ADMIN_PASS:-}" ]]; then
        msg="${msg//${AGH_ADMIN_PASS}/[REDACTED_PASS]}"
    fi
    if [[ -n "${TG_BOT_TOKEN:-}" ]]; then
        msg="${msg//${TG_BOT_TOKEN}/[REDACTED_TG_TOKEN]}"
    fi
    printf '%s' "${msg}"
}

log_msg() {
    local level="$1"
    local log_file="$2"
    shift 2
    local raw_msg="$*"
    local safe_msg
    safe_msg="$(redact_secrets "${raw_msg}")"
    local ts
    ts="$(date '+%Y-%m-%d %H:%M:%S %z')"
    printf '[%s] [%s] %s\n' "${ts}" "${level}" "${safe_msg}" >&2
    if [[ "${ACTION_MODE}" != "preflight" && "${ACTION_MODE}" != "help" && -d "${LOG_DIR}" ]]; then
        printf '[%s] [%s] %s\n' "${ts}" "${level}" "${safe_msg}" >> "${LOG_DIR}/${log_file}"
        if [[ "${log_file}" != "installation.log" ]]; then
            printf '[%s] [%s] [%s] %s\n' "${ts}" "${level}" "${log_file}" "${safe_msg}" >> "${LOG_DIR}/installation.log"
        fi
    fi
}

log_info()  { log_msg "INFO"  "${1}" "${@:2}"; }

log_warn()  { log_msg "WARN"  "${1}" "${@:2}"; }

log_error() { log_msg "ERROR" "${1}" "${@:2}"; }

on_error_trap() {
    local exit_code=$?
    local line_no="${1:-unknown}"
    trap - ERR
    if [[ "${BASH_SUBSHELL:-0}" -gt 0 ]]; then
        exit "${exit_code}"
    fi
    log_error_tr "installation.log" "M_0001" "${line_no}" "${exit_code}"
    if [[ "${SMARTDNS_VERIFIED:-false}" != "true" && -d "${STATE_DIR}" ]]; then
        REBOOT_LOCKED="true"
        REBOOT_ALLOWED="false"
        save_reboot_lock_state 2>/dev/null || true
    fi
    if [[ "${TRANSACTION_ACTIVE}" -eq 1 && -n "${CURRENT_BACKUP_DIR}" && -d "${CURRENT_BACKUP_DIR}" ]]; then
        log_warn_tr "rollback.log" "M_0002"
        perform_rollback "${CURRENT_BACKUP_DIR}" || true
    fi
    exit "${exit_code}"
}

trap 'on_error_trap "${LINENO}"' ERR
