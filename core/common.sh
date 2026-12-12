#!/usr/bin/env bash
# SMARTDNS_MODULE_NAME=common
# SMARTDNS_MODULE_API=1
# SMARTDNS_MODULE_VERSION=5.0.0-stealth
# Locking, validators, random generators and shared utilities

acquire_lock() {
    if [[ "${ACTION_MODE}" == "help" ]]; then
        return 0
    fi
    mkdir -p "$(dirname "${LOCK_FILE}")"
    exec 9>"${LOCK_FILE}"
    if ! flock -n 9; then
        printf_err_tr "M_0003" "${SCRIPT_NAME}" "${LOCK_FILE}"
        exit 1
    fi
}

check_root() {
    if [[ "${EUID}" -ne 0 ]]; then
        printf_err_tr "M_0004"
        exit 1
    fi
}

generate_random_alnum() {
    local len="${1:-48}"
    local out=""
    while [[ "${#out}" -lt "${len}" ]]; do
        out+="$(LC_ALL=C head -c 2048 /dev/urandom | LC_ALL=C tr -dc 'A-Za-z0-9' || true)"
    done
    printf '%s' "${out:0:${len}}"
}

generate_random_lower() {
    local len="${1:-10}"
    local out=""
    while [[ "${#out}" -lt "${len}" ]]; do
        out+="$(LC_ALL=C head -c 2048 /dev/urandom | LC_ALL=C tr -dc 'a-z0-9' || true)"
    done
    printf '%s' "${out:0:${len}}"
}

validate_domain_syntax() {
    local fqdn="$1"
    [[ "${#fqdn}" -le 253 ]] || return 1
    [[ "${fqdn}" =~ ^([a-zA-Z0-9]([a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?\.)+[a-zA-Z]{2,63}$ ]] || return 1
    return 0
}

validate_single_ipv4() {
    local ip="$1"
    [[ "${ip}" != *"/"* ]] || return 1
    [[ "${ip}" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] || return 1
    local IFS='.'
    read -r o1 o2 o3 o4 <<<"${ip}"
    [[ "${o1}" -le 255 && "${o2}" -le 255 && "${o3}" -le 255 && "${o4}" -le 255 ]] || return 1
    return 0
}

validate_single_ipv6() {
    local ip="$1"
    [[ "${ip}" != *"/"* ]] || return 1
    [[ "${ip}" == *:* ]] || return 1
    [[ "${ip}" =~ ^[0-9a-fA-F:]+$ ]] || return 1
    return 0
}

validate_safe_abs_path() {
    local p="$1"
    [[ -n "${p}" ]] || return 1
    [[ "${p}" == /* ]] || return 1
    [[ "${p}" =~ ^/[A-Za-z0-9_./-]+$ ]] || return 1
    [[ "${p}" != *"//"* ]] || return 1
    [[ "${p}" != *"/../"* && "${p}" != *"/.." && "${p}" != "../*" && "${p}" != ".." ]] || return 1
    case "${p}" in
        /|/etc|/var|/usr|/root|/tmp|/dev|/proc|/sys) return 1 ;;
    esac
    return 0
}

validate_strict_ipv6() {
    local ip="$1"
    [[ -n "${ip}" ]] || return 1
    [[ "${ip}" =~ ^[0-9a-fA-F:]+$ ]] || return 1
    [[ "${ip}" == *:* ]] || return 1
    [[ "${ip}" != *":::"* ]] || return 1
    if [[ "${ip}" == :* && "${ip}" != ::* ]]; then
        return 1
    fi
    if [[ "${ip}" == *: && "${ip}" != *:: ]]; then
        return 1
    fi

    local rest="${ip#*::}"
    local has_double=0
    if [[ "${rest}" != "${ip}" ]]; then
        has_double=1
        if [[ "${rest}" == *"::"* ]]; then
            return 1
        fi
    fi

    local left="" right=""
    if [[ "${has_double}" -eq 1 ]]; then
        left="${ip%%::*}"
        right="${ip#*::}"
    else
        left="${ip}"
        right=""
    fi

    local group_count=0
    local part g
    for part in "${left}" "${right}"; do
        [[ -n "${part}" ]] || continue
        local IFS=':'
        local -a groups=()
        read -r -a groups <<< "${part}"
        for g in "${groups[@]}"; do
            [[ "${g}" =~ ^[0-9a-fA-F]{1,4}$ ]] || return 1
            group_count=$((group_count + 1))
        done
    done

    if [[ "${has_double}" -eq 1 ]]; then
        [[ "${group_count}" -le 7 ]] || return 1
    else
        [[ "${group_count}" -eq 8 ]] || return 1
    fi
    return 0
}

is_hostname_profile() {
    [[ "${INSTALL_PROFILE:-}" == "hostname" || "${TLS_MODE:-}" == "existing-certbot" || "${DNS_PROVIDER:-}" == "external" ]]
}

load_settings_safely() {
    local sf="${1:-${SETTINGS_FILE}}"
    [[ -f "${sf}" ]] || return 1
    if [[ ! -r "${sf}" ]] || ! bash -n "${sf}" >/dev/null 2>&1; then
        printf_err_tr "HN_SETTINGS_CORRUPT" "${sf}"
        return 1
    fi
    # shellcheck disable=SC1090
    source "${sf}"
    return 0
}

sanitize_env_value() {
    local val="$1"
    val="${val//$'\n'/ }"
    val="${val//$'\r'/}"
    val="${val//\"/\'}"
    val="${val//\$/}"
    val="${val//\`/}"
    printf '%s' "${val}"
}

html_escape() {
    local s="$1"
    s="${s//&/&amp;}"
    s="${s//</&lt;}"
    s="${s//>/&gt;}"
    s="${s//\"/&quot;}"
    s="${s//\'/&#39;}"
    printf '%s' "${s}"
}

rand_u32() {
    od -An -tu4 -N4 /dev/urandom | tr -d ' 
'
}

rand_range() {
    local min="$1"
    local max="$2"
    local span=$((max - min + 1))
    local val
    val="$(rand_u32)"
    printf '%d' $((min + (val % span)))
}

shuffle_indices() {
    local count="$1"
    local -a arr=()
    local i j tmp
    for ((i = 0; i < count; i++)); do
        arr+=("${i}")
    done
    for ((i = count - 1; i > 0; i--)); do
        j="$(rand_range 0 "${i}")"
        tmp="${arr[${i}]}"
        arr[i]="${arr[${j}]}"
        arr[j]="${tmp}"
    done
    printf '%s ' "${arr[@]}"
}
