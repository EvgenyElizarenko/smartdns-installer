#!/usr/bin/env bash
# SMARTDNS_MODULE_NAME=nspawn
# SMARTDNS_MODULE_API=1
# SMARTDNS_MODULE_VERSION=5.0.0-stealth
# Isolated dual-IP systemd-nspawn deployment and container routing

# shellcheck disable=SC2034

# ------------------------------ CLI Argument Parser ---------------------------
# ==============================================================================
# Dual-IP Isolated Installation Subsystem (systemd-nspawn, v3.1.0-stealth)
# ==============================================================================
NSPAWN_AUDIT_STATE="BLOCKED"
NSPAWN_AUDIT_CRIT_COUNT=0
NSPAWN_AUDIT_WARN_COUNT=0
NSPAWN_MISSING_PKGS=()
NSPAWN_DETECTED_V4=()
NSPAWN_DETECTED_V4_IFACE=()
NSPAWN_DETECTED_V6=()
NSPAWN_DETECTED_V6_IFACE=()
NSPAWN_PRIMARY_IPV4=""
NSPAWN_PRIMARY_IFACE=""
NSPAWN_SELECTED_IPV4=""
NSPAWN_SELECTED_IPV4_IFACE=""
NSPAWN_SELECTED_IPV6=""
NSPAWN_HOST_FW_BACKEND="unknown"
NSPAWN_EXISTING_OWNED=0


nspawn_is_installed() {
    [[ -f "${NSPAWN_ENV_FILE}" && -d "${NSPAWN_MACHINE_DIR}" ]] && grep -q '^MANAGED_BY="smartdns-installer"$' "${NSPAWN_ENV_FILE}" 2>/dev/null
}

nspawn_is_foreign_machine() {
    if nspawn_is_installed; then
        return 1
    fi
    if [[ -e "${NSPAWN_MACHINE_DIR}" || -f "${NSPAWN_CONF_FILE}" ]]; then
        return 0
    fi
    if command -v machinectl >/dev/null 2>&1 && machinectl show "${NSPAWN_CONTAINER_NAME}" >/dev/null 2>&1; then
        return 0
    fi
    return 1
}

nspawn_detect_host_firewall() {
    NSPAWN_HOST_FW_BACKEND="none"
    if command -v ufw >/dev/null 2>&1 && LC_ALL=C ufw status 2>/dev/null | grep -qi '^Status:[[:space:]]*active'; then
        NSPAWN_HOST_FW_BACKEND="ufw"
        return 0
    fi
    local has_nft_rules=0 has_ipt_rules=0
    if command -v nft >/dev/null 2>&1; then
        if nft list tables 2>/dev/null | grep -Evq '^(table (ip|ip6|bridge|arp) (filter|nat|mangle|raw|security))$'; then
            has_nft_rules=1
        fi
    fi
    if command -v iptables >/dev/null 2>&1; then
        if iptables -S 2>/dev/null | grep -q '^-A '; then
            has_ipt_rules=1
        fi
    fi
    if [[ "${has_nft_rules}" -eq 1 && "${has_ipt_rules}" -eq 0 ]]; then
        NSPAWN_HOST_FW_BACKEND="nftables"
    elif command -v iptables >/dev/null 2>&1; then
        if iptables --version 2>/dev/null | grep -qi "nf_tables"; then
            NSPAWN_HOST_FW_BACKEND="iptables-nft"
        else
            NSPAWN_HOST_FW_BACKEND="iptables-legacy"
        fi
    elif command -v nft >/dev/null 2>&1; then
        NSPAWN_HOST_FW_BACKEND="nftables"
    fi
}

nspawn_is_virtual_iface() {
    local ifc="$1"
    case "${ifc}" in
        lo|docker*|br-*|veth*|sdns-*|virbr*|wg*|tun*|tap*|tailscale*|amnezia*|amn*|awg*|cni*|flannel*) return 0 ;;
        *) return 1 ;;
    esac
}

nspawn_collect_host_ips() {
    NSPAWN_DETECTED_V4=()
    NSPAWN_DETECTED_V4_IFACE=()
    NSPAWN_DETECTED_V6=()
    NSPAWN_DETECTED_V6_IFACE=()
    NSPAWN_PRIMARY_IFACE=""
    NSPAWN_PRIMARY_IPV4=""

    NSPAWN_PRIMARY_IFACE="$(ip -4 route show default 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="dev"){print $(i+1); exit}}')"
    NSPAWN_PRIMARY_IPV4="$(ip -4 route show default 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="src"){print $(i+1); exit}}')"

    local line ifc addr ip_only
    while IFS= read -r line; do
        [[ -n "${line}" ]] || continue
        ifc="$(awk '{print $2}' <<<"${line}")"
        addr="$(awk '{print $4}' <<<"${line}")"
        ip_only="${addr%%/*}"
        nspawn_is_virtual_iface "${ifc}" && continue
        validate_single_ipv4 "${ip_only}" || continue
        [[ "${ip_only}" =~ ^127\. ]] && continue
        NSPAWN_DETECTED_V4+=("${ip_only}")
        NSPAWN_DETECTED_V4_IFACE+=("${ifc}")
    done < <(ip -4 -o addr show scope global 2>/dev/null || true)

    if [[ -z "${NSPAWN_PRIMARY_IPV4}" && "${#NSPAWN_DETECTED_V4[@]}" -gt 0 ]]; then
        NSPAWN_PRIMARY_IPV4="${NSPAWN_DETECTED_V4[0]}"
        NSPAWN_PRIMARY_IFACE="${NSPAWN_PRIMARY_IFACE:-${NSPAWN_DETECTED_V4_IFACE[0]}}"
    fi

    while IFS= read -r line; do
        [[ -n "${line}" ]] || continue
        ifc="$(awk '{print $2}' <<<"${line}")"
        addr="$(awk '{print $4}' <<<"${line}")"
        ip_only="${addr%%/*}"
        nspawn_is_virtual_iface "${ifc}" && continue
        validate_strict_ipv6 "${ip_only}" || continue
        [[ "${ip_only}" == "::1" || "${ip_only,,}" =~ ^fe80: || "${ip_only,,}" =~ ^fc00: || "${ip_only,,}" =~ ^fd ]] && continue
        NSPAWN_DETECTED_V6+=("${ip_only}")
        NSPAWN_DETECTED_V6_IFACE+=("${ifc}")
    done < <(ip -6 -o addr show scope global 2>/dev/null || true)
}

nspawn_ip4_belongs_to_host() {
    local target="$1"
    local i
    for ((i = 0; i < ${#NSPAWN_DETECTED_V4[@]}; i++)); do
        if [[ "${NSPAWN_DETECTED_V4[${i}]}" == "${target}" ]]; then
            NSPAWN_SELECTED_IPV4_IFACE="${NSPAWN_DETECTED_V4_IFACE[${i}]}"
            return 0
        fi
    done
    return 1
}

nspawn_ip6_belongs_to_host() {
    local target="$1"
    local i
    for ((i = 0; i < ${#NSPAWN_DETECTED_V6[@]}; i++)); do
        if [[ "${NSPAWN_DETECTED_V6[${i}],,}" == "${target,,}" ]]; then
            return 0
        fi
    done
    return 1
}

nspawn_select_second_ip() {
    local interactive_prompt="${1:-1}"
    NSPAWN_SELECTED_IPV4=""
    NSPAWN_SELECTED_IPV4_IFACE=""
    NSPAWN_SELECTED_IPV6=""

    # 1. Explicit CLI --second-ip / --second-ipv6
    if [[ -n "${SECOND_IP_ARG:-}" ]]; then
        NSPAWN_SELECTED_IPV4="${SECOND_IP_ARG}"
        nspawn_ip4_belongs_to_host "${NSPAWN_SELECTED_IPV4}" || true
        if [[ -n "${SECOND_IPV6_ARG:-}" ]]; then
            NSPAWN_SELECTED_IPV6="${SECOND_IPV6_ARG}"
        fi
        return 0
    fi

    # 2. Interactive selection when >= 2 IPv4 addresses exist and stdin is a TTY
    if [[ "${interactive_prompt}" -eq 1 && -t 0 && "${#NSPAWN_DETECTED_V4[@]}" -ge 2 ]]; then
        printf '\n'
        printf_tr "NS_04"
        local i role_lbl
        for ((i = 0; i < ${#NSPAWN_DETECTED_V4[@]}; i++)); do
            if [[ "${NSPAWN_DETECTED_V4[${i}]}" == "${NSPAWN_PRIMARY_IPV4}" ]]; then
                role_lbl="primary IP (${NSPAWN_DETECTED_V4_IFACE[${i}]})"
            else
                role_lbl="secondary IP (${NSPAWN_DETECTED_V4_IFACE[${i}]})"
            fi
            printf '  [%d] %s — %s\n' "$((i + 1))" "${NSPAWN_DETECTED_V4[${i}]}" "${role_lbl}"
        done
        local v6_offset="${#NSPAWN_DETECTED_V4[@]}"
        for ((i = 0; i < ${#NSPAWN_DETECTED_V6[@]}; i++)); do
            printf '  [%d] %s — IPv6 (%s)\n' "$((v6_offset + i + 1))" "${NSPAWN_DETECTED_V6[${i}]}" "${NSPAWN_DETECTED_V6_IFACE[${i}]}"
        done
        printf '\n'

        local sel=""
        while true; do
            read_tr "NS_05" sel
            if [[ "${LAST_READ_EOF}" -eq 1 ]]; then
                printf_tr "NS_06"
                return 2
            fi
            sel="${sel//$'\r'/}"
            if [[ "${sel}" == "0" || "${sel,,}" == "q" ]]; then
                printf_tr "NS_06"
                return 2
            fi
            if [[ "${sel}" =~ ^[0-9]+$ ]] && [[ "${sel}" -ge 1 && "${sel}" -le "${#NSPAWN_DETECTED_V4[@]}" ]]; then
                local idx=$((sel - 1))
                NSPAWN_SELECTED_IPV4="${NSPAWN_DETECTED_V4[${idx}]}"
                NSPAWN_SELECTED_IPV4_IFACE="${NSPAWN_DETECTED_V4_IFACE[${idx}]}"
                break
            fi
            printf_err_tr "NS_07"
        done

        if [[ "${#NSPAWN_DETECTED_V6[@]}" -gt 0 ]]; then
            local sel6=""
            read_tr "NS_08" sel6
            sel6="${sel6//$'\r'/}"
            if [[ -n "${sel6}" && "${sel6}" =~ ^[0-9]+$ ]]; then
                local idx6=$((sel6 - v6_offset - 1))
                if [[ "${idx6}" -ge 0 && "${idx6}" -lt "${#NSPAWN_DETECTED_V6[@]}" ]]; then
                    NSPAWN_SELECTED_IPV6="${NSPAWN_DETECTED_V6[${idx6}]}"
                fi
            fi
        fi
        return 0
    fi

    # 3. Non-interactive auto-pick of first non-primary IPv4 for read-only preflight
    local i
    for ((i = 0; i < ${#NSPAWN_DETECTED_V4[@]}; i++)); do
        if [[ "${NSPAWN_DETECTED_V4[${i}]}" != "${NSPAWN_PRIMARY_IPV4}" ]]; then
            NSPAWN_SELECTED_IPV4="${NSPAWN_DETECTED_V4[${i}]}"
            NSPAWN_SELECTED_IPV4_IFACE="${NSPAWN_DETECTED_V4_IFACE[${i}]}"
            break
        fi
    done
    if [[ -n "${SECOND_IPV6_ARG:-}" ]]; then
        NSPAWN_SELECTED_IPV6="${SECOND_IPV6_ARG}"
    fi
    return 0
}

nspawn_check_port_binding() {
    local port="$1"
    local target_v4="$2"
    local target_v6="${3:-}"
    local ss_lines="$4"
    local has_target=0 has_wildcard=0 has_other=0
    local procs_target="" procs_wildcard="" procs_other=""

    local line local_addr proc_part host_part p_num
    while IFS= read -r line; do
        [[ -n "${line}" ]] || continue
        local_addr="$(awk '{print $5}' <<<"${line}")"
        p_num="${local_addr##*:}"
        [[ "${p_num}" == "${port}" ]] || continue
        host_part="${local_addr%:*}"
        host_part="${host_part#[}"
        host_part="${host_part%]}"
        host_part="${host_part%%\%*}"
        proc_part="$(awk '{for(i=7;i<=NF;i++) printf "%s ", $i}' <<<"${line}" | sed 's/[[:space:]]*$//')"
        proc_part="${proc_part:-unknown}"

        if [[ -n "${target_v4}" && "${host_part}" == "${target_v4}" ]]; then
            has_target=1
            procs_target+="${proc_part}; "
        elif [[ -n "${target_v6}" && "${host_part,,}" == "${target_v6,,}" ]]; then
            has_target=1
            procs_target+="${proc_part}; "
        elif [[ "${host_part}" == "0.0.0.0" || "${host_part}" == "*" || "${host_part}" == "::" ]]; then
            has_wildcard=1
            procs_wildcard+="${host_part}:${port}(${proc_part}); "
        else
            has_other=1
            procs_other+="${host_part}:${port}(${proc_part}); "
        fi
    done <<<"${ss_lines}"

    if [[ "${has_target}" -eq 1 ]]; then
        printf 'OCCUPIED_TARGET|%s\n' "${procs_target%; }"
    elif [[ "${has_wildcard}" -eq 1 ]]; then
        printf 'WILDCARD|%s\n' "${procs_wildcard%; }"
    elif [[ "${has_other}" -eq 1 ]]; then
        printf 'OCCUPIED_OTHER|%s\n' "${procs_other%; }"
    else
        printf 'FREE|none\n'
    fi
}

run_preflight_second_ip() {
    local interactive_select="${1:-1}"
    NSPAWN_AUDIT_STATE="BLOCKED"
    NSPAWN_AUDIT_CRIT_COUNT=0
    NSPAWN_AUDIT_WARN_COUNT=0
    NSPAWN_MISSING_PKGS=()
    NSPAWN_EXISTING_OWNED=0

    local -a crit_reasons=()
    local -a warn_reasons=()
    local -a active_svcs=()
    local -a other_machines=()

    _ns_crit() { crit_reasons+=("$1"); NSPAWN_AUDIT_CRIT_COUNT=$((NSPAWN_AUDIT_CRIT_COUNT + 1)); }
    _ns_warn() { warn_reasons+=("$1"); NSPAWN_AUDIT_WARN_COUNT=$((NSPAWN_AUDIT_WARN_COUNT + 1)); }

    detect_environment
    nspawn_detect_host_firewall
    nspawn_collect_host_ips

    local sel_rc=0
    nspawn_select_second_ip "${interactive_select}" || sel_rc=$?
    if [[ "${sel_rc}" -eq 2 ]]; then
        return 2
    fi

    # 7.1 OS, kernel, systemd, cgroups, namespaces & resources
    local os_ok=0
    case "${OS_ID}" in
        debian) [[ "${OS_VERSION_ID}" == "12" || "${OS_VERSION_ID}" == "13" || "${OS_CODENAME}" == "bookworm" || "${OS_CODENAME}" == "trixie" ]] && os_ok=1 ;;
        ubuntu) [[ "${OS_VERSION_ID}" == "22.04" || "${OS_VERSION_ID}" == "24.04" ]] && os_ok=1 ;;
    esac
    [[ "${os_ok}" -eq 1 ]] || _ns_crit "Unsupported OS: ${OS_PRETTY} (supported: Debian 12/13, Ubuntu 22.04/24.04)."
    [[ "${MEM_TOTAL_MB:-0}" -ge 512 ]] || _ns_crit "Insufficient RAM: ${MEM_TOTAL_MB:-0} MB (minimum 512 MB; 1024+ MB recommended for container)."
    if [[ "${MEM_TOTAL_MB:-0}" -ge 512 && "${MEM_TOTAL_MB:-0}" -lt 1024 ]]; then
        _ns_warn "Low RAM (${MEM_TOTAL_MB} MB); 1024+ MB is recommended for running host services + systemd-nspawn container."
    fi
    [[ "${DISK_FREE_MB:-0}" -ge 2000 ]] || _ns_crit "Insufficient free disk space: ${DISK_FREE_MB:-0} MB (minimum 2000 MB; 3500+ MB recommended)."
    if [[ "${DISK_FREE_MB:-0}" -ge 2000 && "${DISK_FREE_MB:-0}" -lt 3500 ]]; then
        _ns_warn "Disk space is tight (${DISK_FREE_MB} MB); 3500+ MB is recommended for container rootfs + backups."
    fi

    local systemd_ok=0 cgroups_ok=0 ns_ok=0
    [[ -d /run/systemd/system ]] && systemd_ok=1
    [[ -d /sys/fs/cgroup ]] && cgroups_ok=1
    if [[ -e /proc/self/ns/net && -e /proc/self/ns/pid && -e /proc/self/ns/mnt ]]; then
        if command -v unshare >/dev/null 2>&1; then
            if unshare --net --pid --fork true 2>/dev/null; then
                ns_ok=1
            fi
        else
            ns_ok=1
        fi
    fi
    [[ "${systemd_ok}" -eq 1 ]] || _ns_crit "Host is not booted with systemd (/run/systemd/system missing)."
    [[ "${cgroups_ok}" -eq 1 ]] || _ns_crit "cgroups filesystem (/sys/fs/cgroup) is not available."
    [[ "${ns_ok}" -eq 1 ]] || _ns_crit "Linux namespaces (net/pid/mnt) cannot be created on this kernel/VPS virtualization."

    # 7.2 systemd-nspawn & container tooling (read-only check; never auto-install here)
    local nspawn_status="Available"
    if ! command -v systemd-nspawn >/dev/null 2>&1 || ! command -v machinectl >/dev/null 2>&1; then
        nspawn_status="Missing (package: systemd-container)"
        NSPAWN_MISSING_PKGS+=("systemd-container")
    fi
    if ! command -v debootstrap >/dev/null 2>&1; then
        NSPAWN_MISSING_PKGS+=("debootstrap")
    fi
    if [[ "${#NSPAWN_MISSING_PKGS[@]}" -gt 0 ]]; then
        _ns_warn "Missing host packages required to build/run nspawn container: ${NSPAWN_MISSING_PKGS[*]} (will be installed ONLY after your confirmation)."
    fi

    # 7.3 IP address validation
    if [[ "${#NSPAWN_DETECTED_V4[@]}" -lt 2 ]]; then
        _ns_crit "Fewer than 2 global IPv4 addresses detected on this server (found: ${#NSPAWN_DETECTED_V4[@]}). Dual-IP isolated mode requires a dedicated second IPv4."
    fi
    if [[ -z "${NSPAWN_SELECTED_IPV4}" ]]; then
        _ns_crit "No secondary IPv4 address selected or available for isolated installation."
    elif ! validate_single_ipv4 "${NSPAWN_SELECTED_IPV4}"; then
        _ns_crit "Selected IPv4 address '${NSPAWN_SELECTED_IPV4}' has invalid syntax."
    elif ! nspawn_ip4_belongs_to_host "${NSPAWN_SELECTED_IPV4}"; then
        _ns_crit "Selected IPv4 '${NSPAWN_SELECTED_IPV4}' is not assigned to any non-virtual interface on this server."
    elif [[ "${NSPAWN_SELECTED_IPV4}" == "${NSPAWN_PRIMARY_IPV4}" ]]; then
        _ns_crit "Selected IPv4 '${NSPAWN_SELECTED_IPV4}' is the server primary IP #1. Select a secondary IP to avoid disrupting existing services and SSH."
    fi

    if [[ -n "${NSPAWN_SELECTED_IPV6}" ]]; then
        if ! validate_strict_ipv6 "${NSPAWN_SELECTED_IPV6}"; then
            _ns_crit "Selected IPv6 address '${NSPAWN_SELECTED_IPV6}' has invalid syntax."
        elif ! nspawn_ip6_belongs_to_host "${NSPAWN_SELECTED_IPV6}"; then
            _ns_crit "Selected IPv6 '${NSPAWN_SELECTED_IPV6}' is not assigned to this server."
        fi
    fi

    # 7.4 Port analysis (TCP & UDP, IPv4 & IPv6, wildcard detection)
    local ss_tcp ss_udp
    ss_tcp="$(ss -H -lntup 2>/dev/null || ss -H -lntu 2>/dev/null || true)"
    ss_udp="$(ss -H -lnup 2>/dev/null || true)"

    local -a port_report=()
    local p p_res p_state p_info
    for p in 80 443 853; do
        p_res="$(nspawn_check_port_binding "${p}" "${NSPAWN_SELECTED_IPV4}" "${NSPAWN_SELECTED_IPV6}" "${ss_tcp}")"
        p_state="${p_res%%|*}"
        p_info="${p_res#*|}"
        case "${p_state}" in
            FREE)
                port_report+=("  TCP ${p}: Free")
                ;;
            OCCUPIED_OTHER)
                port_report+=("  TCP ${p}: Occupied on other IP (${p_info}) — Free on IP #2")
                ;;
            WILDCARD)
                port_report+=("  TCP ${p}: Wildcard listener (${p_info}) [WARNING]")
                _ns_warn "TCP port ${p} has a wildcard listener (${p_info}). Host PREROUTING DNAT for IP #2 will intercept external traffic on IP #2:${p} before this listener; consider binding the host service to IP #1 (${NSPAWN_PRIMARY_IPV4})."
                ;;
            OCCUPIED_TARGET)
                port_report+=("  TCP ${p}: OCCUPIED directly on IP #2 (${p_info}) [BLOCKED]")
                _ns_crit "TCP port ${p} is already bound directly on selected IP #2 (${NSPAWN_SELECTED_IPV4}) by: ${p_info}."
                ;;
        esac
    done

    local p53_res
    p53_res="$(nspawn_check_port_binding "53" "${NSPAWN_SELECTED_IPV4}" "${NSPAWN_SELECTED_IPV6}" "${ss_udp}")"
    if [[ "${p53_res%%|*}" != "FREE" ]]; then
        port_report+=("  UDP 53: ${p53_res%%|*} (${p53_res#*|}) — info only (SmartDNS uses isolated container loopback 5353)")
    fi

    # Check conflicting host NAT PREROUTING rules (e.g. existing host SmartDNS)
    if command -v iptables >/dev/null 2>&1; then
        if iptables -t nat -S SMARTDNS_PREROUTING >/dev/null 2>&1; then
            _ns_crit "Host already has active SmartDNS iptables chain SMARTDNS_PREROUTING. It intercepts TCP 443 globally and will conflict with IP #2 DNAT."
        fi
    fi

    # 7.5 Existing services, host SmartDNS, and systemd-nspawn machines
    local svc
    for svc in nginx apache2 caddy xray x-ui 3x-ui adguardhome AdGuardHome oxidns dnsmasq unbound named bind9 systemd-resolved telemt sing-box docker podman; do
        if systemctl is-active --quiet "${svc}" 2>/dev/null; then
            active_svcs+=("${svc}")
        fi
    done

    if [[ -f "${SETTINGS_FILE}" ]]; then
        _ns_warn "Existing host SmartDNS settings detected at ${SETTINGS_FILE}. Verify host SMARTDNS_* firewall rules are not active on IP #2."
    fi

    if nspawn_is_foreign_machine; then
        _ns_crit "Container name '${NSPAWN_CONTAINER_NAME}' already exists on this host and is NOT managed by SmartDNS Installer. Refusing to overwrite or modify it."
    elif nspawn_is_installed; then
        NSPAWN_EXISTING_OWNED=1
    fi

    if command -v machinectl >/dev/null 2>&1; then
        local mline mname
        while IFS= read -r mline; do
            mname="$(awk '{print $1}' <<<"${mline}")"
            [[ -n "${mname}" && "${mname}" != "${NSPAWN_CONTAINER_NAME}" ]] && other_machines+=("${mname}")
        done < <(machinectl list --no-legend --no-pager 2>/dev/null || true)
    fi

    # Determine final state (Section 8)
    if [[ "${NSPAWN_AUDIT_CRIT_COUNT}" -gt 0 ]]; then
        NSPAWN_AUDIT_STATE="BLOCKED"
    elif [[ "${NSPAWN_AUDIT_WARN_COUNT}" -gt 0 ]]; then
        NSPAWN_AUDIT_STATE="WARNINGS"
    else
        NSPAWN_AUDIT_STATE="READY"
    fi

    # Render Pre-Installation Audit Report
    printf '\n==============================================================================\n'
    printf '  PRE-INSTALLATION AUDIT (DUAL-IP systemd-nspawn — READ-ONLY)\n'
    printf '==============================================================================\n'
    printf 'Operating system  : %s (%s)\n' "${OS_PRETTY}" "${CPU_ARCH}"
    printf 'Kernel            : %s\n' "${KERNEL_VER}"
    printf 'Resources         : RAM %s MB | Disk free %s MB\n' "${MEM_TOTAL_MB:-0}" "${DISK_FREE_MB:-0}"
    printf 'systemd / cgroups : systemd=%s, cgroups=%s, namespaces=%s\n' "${systemd_ok}" "${cgroups_ok}" "${ns_ok}"
    printf 'systemd-nspawn    : %s\n' "${nspawn_status}"
    printf 'Host firewall     : %s\n' "${NSPAWN_HOST_FW_BACKEND}"
    printf '\nDetected IP addresses:\n'
    local idx
    for ((idx = 0; idx < ${#NSPAWN_DETECTED_V4[@]}; idx++)); do
        local tag="secondary"
        [[ "${NSPAWN_DETECTED_V4[${idx}]}" == "${NSPAWN_PRIMARY_IPV4}" ]] && tag="primary"
        printf '  IPv4 #%d: %-16s (%s, %s)\n' "$((idx + 1))" "${NSPAWN_DETECTED_V4[${idx}]}" "${NSPAWN_DETECTED_V4_IFACE[${idx}]}" "${tag}"
    done
    for ((idx = 0; idx < ${#NSPAWN_DETECTED_V6[@]}; idx++)); do
        printf '  IPv6 #%d: %-39s (%s)\n' "$((idx + 1))" "${NSPAWN_DETECTED_V6[${idx}]}" "${NSPAWN_DETECTED_V6_IFACE[${idx}]}"
    done
    printf '\nSelected installation IP:\n'
    printf '  IPv4 : %s (%s)\n' "${NSPAWN_SELECTED_IPV4:-none}" "${NSPAWN_SELECTED_IPV4_IFACE:-n/a}"
    printf '  IPv6 : %s\n' "${NSPAWN_SELECTED_IPV6:-disabled}"

    printf '\nExisting active host services (will NOT be modified):\n'
    if [[ "${#active_svcs[@]}" -eq 0 ]]; then
        printf '  (none of the monitored services are active)\n'
    else
        for svc in "${active_svcs[@]}"; do
            printf '  - %s: Active\n' "${svc}"
        done
    fi
    if [[ "${#other_machines[@]}" -gt 0 ]]; then
        printf 'Existing other systemd-nspawn machines: %s\n' "${other_machines[*]}"
    fi

    printf '\nPort analysis:\n'
    for line in "${port_report[@]}"; do
        printf '%s\n' "${line}"
    done

    if [[ "${#warn_reasons[@]}" -gt 0 ]]; then
        printf '\nWarnings (%d):\n' "${#warn_reasons[@]}"
        for line in "${warn_reasons[@]}"; do
            printf '  [WARN] %s\n' "${line}"
        done
    fi

    if [[ "${#crit_reasons[@]}" -gt 0 ]]; then
        printf '\nBlocking conflicts (%d):\n' "${#crit_reasons[@]}"
        for line in "${crit_reasons[@]}"; do
            printf '  [BLOCKED] %s\n' "${line}"
        done
    fi

    printf -- '------------------------------------------------------------------------------\n'
    case "${NSPAWN_AUDIT_STATE}" in
        READY)
            printf 'Result: INSTALLATION READY\n'
            ;;
        WARNINGS)
            printf 'Result: INSTALLATION READY WITH WARNINGS\n'
            ;;
        *)
            printf 'Result: INSTALLATION BLOCKED\n'
            ;;
    esac
    printf 'No system changes have been made.\n'
    printf '==============================================================================\n'

    [[ "${NSPAWN_AUDIT_STATE}" != "BLOCKED" ]]
}

nspawn_create_host_backup() {
    local bdir="${NSPAWN_BACKUP_DIR}/host-backup-${TIMESTAMP}"
    install -d -m 0700 -o root -g root "${NSPAWN_STATE_DIR}" "${NSPAWN_BACKUP_DIR}" "${bdir}"
    ip -o addr show > "${bdir}/ip-addr.txt" 2>/dev/null || true
    ip route show > "${bdir}/ip-route.txt" 2>/dev/null || true
    ip -6 route show > "${bdir}/ip6-route.txt" 2>/dev/null || true
    ss -tulnp > "${bdir}/ss-ports.txt" 2>/dev/null || true
    systemctl list-units --type=service --state=running --no-pager > "${bdir}/active-services.txt" 2>/dev/null || true
    sysctl -n net.ipv4.ip_forward > "${bdir}/orig-ipv4-forward.txt" 2>/dev/null || echo "0" > "${bdir}/orig-ipv4-forward.txt"
    sysctl -n net.ipv6.conf.all.forwarding > "${bdir}/orig-ipv6-forward.txt" 2>/dev/null || echo "0" > "${bdir}/orig-ipv6-forward.txt"
    command -v iptables-save >/dev/null 2>&1 && iptables-save > "${bdir}/iptables.v4" 2>/dev/null || true
    command -v ip6tables-save >/dev/null 2>&1 && ip6tables-save > "${bdir}/iptables.v6" 2>/dev/null || true
    command -v nft >/dev/null 2>&1 && nft list ruleset > "${bdir}/nftables.ruleset" 2>/dev/null || true
    command -v ufw >/dev/null 2>&1 && ufw status verbose > "${bdir}/ufw-status.txt" 2>/dev/null || true
    chmod 0600 "${bdir}"/* 2>/dev/null || true
    printf '%s\n' "${bdir}" > "${NSPAWN_STATE_DIR}/latest_host_backup"
    log_info "installation.log" "Host pre-installation snapshot saved to ${bdir}."
}

nspawn_write_host_net_script() {
    cat > /usr/local/bin/smartdns-nspawn-host-net.sh <<'EOF_HOST_NET'
#!/usr/bin/env bash
set -Eeuo pipefail

ACTION="${1:-status}"
ENV_FILE="/var/lib/smartdns-nspawn/smartdns-v3.1.0.env"
[[ -f "${ENV_FILE}" ]] || { echo "ERROR: ${ENV_FILE} not found." >&2; exit 1; }
# shellcheck disable=SC1090
source "${ENV_FILE}"

load_kernel_modules() {
    local mod
    for mod in veth ip_set ip_set_hash_ip xt_set xt_conntrack xt_hashlimit xt_owner nf_nat xt_REDIRECT; do
        modprobe "${mod}" 2>/dev/null || true
    done
}

apply_nftables_rules() {
    nft delete table ip smartdns_nspawn_nat 2>/dev/null || true
    nft delete table inet smartdns_nspawn_filter 2>/dev/null || true
    nft delete table ip6 smartdns_nspawn_nat6 2>/dev/null || true

    nft -f - <<NFT_RULES
table ip smartdns_nspawn_nat {
    chain prerouting {
        type nat hook prerouting priority dstnat - 5; policy accept;
        ip daddr ${SECOND_IPV4} tcp dport { 80, 443, 853 } dnat to ${TRANSIT_CONT_V4}
    }
    chain postrouting {
        type nat hook postrouting priority srcnat - 5; policy accept;
        ip saddr ${TRANSIT_CONT_V4} oifname "${PRIMARY_IFACE}" snat to ${SECOND_IPV4}
    }
}
table inet smartdns_nspawn_filter {
    chain input {
        type filter hook input priority filter - 5; policy accept;
        iifname "${HOST_IF}" ct state established,related accept
        iifname "${HOST_IF}" drop
    }
    chain forward {
        type filter hook forward priority filter - 5; policy accept;
        ct state established,related accept
        oifname "${HOST_IF}" ip daddr ${TRANSIT_CONT_V4} tcp dport { 80, 443, 853 } accept
        iifname "${HOST_IF}" ip daddr { ${PRIMARY_IPV4}, 127.0.0.0/8, 10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16, 169.254.0.0/16 } drop
        iifname "${HOST_IF}" oifname "${PRIMARY_IFACE}" ip saddr ${TRANSIT_CONT_V4} accept
        iifname "${HOST_IF}" drop
    }
}
NFT_RULES

    if [[ -n "${SECOND_IPV6:-}" ]]; then
        nft -f - <<NFT_RULES6
table ip6 smartdns_nspawn_nat6 {
    chain prerouting {
        type nat hook prerouting priority dstnat - 5; policy accept;
        ip6 daddr ${SECOND_IPV6} tcp dport { 80, 443, 853 } dnat to ${TRANSIT_CONT_V6}
    }
    chain postrouting {
        type nat hook postrouting priority srcnat - 5; policy accept;
        ip6 saddr ${TRANSIT_CONT_V6} oifname "${PRIMARY_IFACE}" snat to ${SECOND_IPV6}
    }
}
NFT_RULES6
        nft insert rule inet smartdns_nspawn_filter forward oifname "${HOST_IF}" ip6 daddr "${TRANSIT_CONT_V6}" tcp dport '{ 80, 443, 853 }' accept
        nft insert rule inet smartdns_nspawn_filter forward iifname "${HOST_IF}" oifname "${PRIMARY_IFACE}" ip6 saddr "${TRANSIT_CONT_V6}" accept
    fi
}

remove_nftables_rules() {
    nft delete table ip smartdns_nspawn_nat 2>/dev/null || true
    nft delete table inet smartdns_nspawn_filter 2>/dev/null || true
    nft delete table ip6 smartdns_nspawn_nat6 2>/dev/null || true
}

apply_iptables_rules() {
    # Scoped chains ONLY — never flush global chains, never disable UFW, never touch IP #1
    iptables -t nat -N SMARTDNS_NSPAWN_PRE 2>/dev/null || iptables -t nat -F SMARTDNS_NSPAWN_PRE
    iptables -t nat -N SMARTDNS_NSPAWN_POST 2>/dev/null || iptables -t nat -F SMARTDNS_NSPAWN_POST
    iptables -t filter -N SMARTDNS_NSPAWN_FWD 2>/dev/null || iptables -t filter -F SMARTDNS_NSPAWN_FWD
    iptables -t filter -N SMARTDNS_NSPAWN_IN 2>/dev/null || iptables -t filter -F SMARTDNS_NSPAWN_IN

    iptables -t nat -A SMARTDNS_NSPAWN_PRE -d "${SECOND_IPV4}/32" -p tcp -m multiport --dports 80,443,853 \
        -j DNAT --to-destination "${TRANSIT_CONT_V4}"
    iptables -t nat -A SMARTDNS_NSPAWN_POST -s "${TRANSIT_CONT_V4}/32" -o "${PRIMARY_IFACE}" \
        -j SNAT --to-source "${SECOND_IPV4}"

    iptables -t filter -A SMARTDNS_NSPAWN_IN -i "${HOST_IF}" -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT
    iptables -t filter -A SMARTDNS_NSPAWN_IN -i "${HOST_IF}" -j DROP

    iptables -t filter -A SMARTDNS_NSPAWN_FWD -i "${HOST_IF}" -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT
    iptables -t filter -A SMARTDNS_NSPAWN_FWD -o "${HOST_IF}" -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT
    iptables -t filter -A SMARTDNS_NSPAWN_FWD -o "${HOST_IF}" -d "${TRANSIT_CONT_V4}/32" -p tcp -m multiport --dports 80,443,853 -j ACCEPT
    local blocked_cidr
    for blocked_cidr in "${PRIMARY_IPV4}/32" 127.0.0.0/8 10.0.0.0/8 172.16.0.0/12 192.168.0.0/16 169.254.0.0/16; do
        iptables -t filter -A SMARTDNS_NSPAWN_FWD -i "${HOST_IF}" -d "${blocked_cidr}" -j DROP
    done
    iptables -t filter -A SMARTDNS_NSPAWN_FWD -i "${HOST_IF}" -o "${PRIMARY_IFACE}" -s "${TRANSIT_CONT_V4}/32" -j ACCEPT
    iptables -t filter -A SMARTDNS_NSPAWN_FWD -i "${HOST_IF}" -j DROP

    iptables -t nat -C PREROUTING -j SMARTDNS_NSPAWN_PRE 2>/dev/null || iptables -t nat -I PREROUTING 1 -j SMARTDNS_NSPAWN_PRE
    iptables -t nat -C POSTROUTING -j SMARTDNS_NSPAWN_POST 2>/dev/null || iptables -t nat -I POSTROUTING 1 -j SMARTDNS_NSPAWN_POST
    iptables -t filter -C INPUT -j SMARTDNS_NSPAWN_IN 2>/dev/null || iptables -t filter -I INPUT 1 -j SMARTDNS_NSPAWN_IN
    iptables -t filter -C FORWARD -j SMARTDNS_NSPAWN_FWD 2>/dev/null || iptables -t filter -I FORWARD 1 -j SMARTDNS_NSPAWN_FWD

    if [[ -n "${SECOND_IPV6:-}" ]]; then
        ip6tables -t nat -N SMARTDNS_NSPAWN6_PRE 2>/dev/null || ip6tables -t nat -F SMARTDNS_NSPAWN6_PRE
        ip6tables -t nat -N SMARTDNS_NSPAWN6_POST 2>/dev/null || ip6tables -t nat -F SMARTDNS_NSPAWN6_POST
        ip6tables -t filter -N SMARTDNS_NSPAWN6_FWD 2>/dev/null || ip6tables -t filter -F SMARTDNS_NSPAWN6_FWD
        ip6tables -t filter -N SMARTDNS_NSPAWN6_IN 2>/dev/null || ip6tables -t filter -F SMARTDNS_NSPAWN6_IN

        ip6tables -t nat -A SMARTDNS_NSPAWN6_PRE -d "${SECOND_IPV6}/128" -p tcp -m multiport --dports 80,443,853 \
            -j DNAT --to-destination "${TRANSIT_CONT_V6}"
        ip6tables -t nat -A SMARTDNS_NSPAWN6_POST -s "${TRANSIT_CONT_V6}/128" -o "${PRIMARY_IFACE}" \
            -j SNAT --to-source "${SECOND_IPV6}"
        ip6tables -t filter -A SMARTDNS_NSPAWN6_IN -i "${HOST_IF}" -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT
        ip6tables -t filter -A SMARTDNS_NSPAWN6_IN -i "${HOST_IF}" -j DROP
        ip6tables -t filter -A SMARTDNS_NSPAWN6_FWD -i "${HOST_IF}" -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT
        ip6tables -t filter -A SMARTDNS_NSPAWN6_FWD -o "${HOST_IF}" -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT
        ip6tables -t filter -A SMARTDNS_NSPAWN6_FWD -o "${HOST_IF}" -d "${TRANSIT_CONT_V6}/128" -p tcp -m multiport --dports 80,443,853 -j ACCEPT
        ip6tables -t filter -A SMARTDNS_NSPAWN6_FWD -i "${HOST_IF}" -d ::1/128 -j DROP
        ip6tables -t filter -A SMARTDNS_NSPAWN6_FWD -i "${HOST_IF}" -d fe80::/10 -j DROP
        ip6tables -t filter -A SMARTDNS_NSPAWN6_FWD -i "${HOST_IF}" -d fc00::/7 -j DROP
        ip6tables -t filter -A SMARTDNS_NSPAWN6_FWD -i "${HOST_IF}" -o "${PRIMARY_IFACE}" -s "${TRANSIT_CONT_V6}/128" -j ACCEPT
        ip6tables -t filter -A SMARTDNS_NSPAWN6_FWD -i "${HOST_IF}" -j DROP

        ip6tables -t nat -C PREROUTING -j SMARTDNS_NSPAWN6_PRE 2>/dev/null || ip6tables -t nat -I PREROUTING 1 -j SMARTDNS_NSPAWN6_PRE
        ip6tables -t nat -C POSTROUTING -j SMARTDNS_NSPAWN6_POST 2>/dev/null || ip6tables -t nat -I POSTROUTING 1 -j SMARTDNS_NSPAWN6_POST
        ip6tables -t filter -C INPUT -j SMARTDNS_NSPAWN6_IN 2>/dev/null || ip6tables -t filter -I INPUT 1 -j SMARTDNS_NSPAWN6_IN
        ip6tables -t filter -C FORWARD -j SMARTDNS_NSPAWN6_FWD 2>/dev/null || ip6tables -t filter -I FORWARD 1 -j SMARTDNS_NSPAWN6_FWD
    fi
}

remove_iptables_rules() {
    while iptables -t nat -C PREROUTING -j SMARTDNS_NSPAWN_PRE 2>/dev/null; do iptables -t nat -D PREROUTING -j SMARTDNS_NSPAWN_PRE || break; done
    while iptables -t nat -C POSTROUTING -j SMARTDNS_NSPAWN_POST 2>/dev/null; do iptables -t nat -D POSTROUTING -j SMARTDNS_NSPAWN_POST || break; done
    while iptables -t filter -C INPUT -j SMARTDNS_NSPAWN_IN 2>/dev/null; do iptables -t filter -D INPUT -j SMARTDNS_NSPAWN_IN || break; done
    while iptables -t filter -C FORWARD -j SMARTDNS_NSPAWN_FWD 2>/dev/null; do iptables -t filter -D FORWARD -j SMARTDNS_NSPAWN_FWD || break; done
    iptables -t nat -F SMARTDNS_NSPAWN_PRE 2>/dev/null || true; iptables -t nat -X SMARTDNS_NSPAWN_PRE 2>/dev/null || true
    iptables -t nat -F SMARTDNS_NSPAWN_POST 2>/dev/null || true; iptables -t nat -X SMARTDNS_NSPAWN_POST 2>/dev/null || true
    iptables -t filter -F SMARTDNS_NSPAWN_IN 2>/dev/null || true; iptables -t filter -X SMARTDNS_NSPAWN_IN 2>/dev/null || true
    iptables -t filter -F SMARTDNS_NSPAWN_FWD 2>/dev/null || true; iptables -t filter -X SMARTDNS_NSPAWN_FWD 2>/dev/null || true

    while ip6tables -t nat -C PREROUTING -j SMARTDNS_NSPAWN6_PRE 2>/dev/null; do ip6tables -t nat -D PREROUTING -j SMARTDNS_NSPAWN6_PRE || break; done
    while ip6tables -t nat -C POSTROUTING -j SMARTDNS_NSPAWN6_POST 2>/dev/null; do ip6tables -t nat -D POSTROUTING -j SMARTDNS_NSPAWN6_POST || break; done
    while ip6tables -t filter -C INPUT -j SMARTDNS_NSPAWN6_IN 2>/dev/null; do ip6tables -t filter -D INPUT -j SMARTDNS_NSPAWN6_IN || break; done
    while ip6tables -t filter -C FORWARD -j SMARTDNS_NSPAWN6_FWD 2>/dev/null; do ip6tables -t filter -D FORWARD -j SMARTDNS_NSPAWN6_FWD || break; done
    ip6tables -t nat -F SMARTDNS_NSPAWN6_PRE 2>/dev/null || true; ip6tables -t nat -X SMARTDNS_NSPAWN6_PRE 2>/dev/null || true
    ip6tables -t nat -F SMARTDNS_NSPAWN6_POST 2>/dev/null || true; ip6tables -t nat -X SMARTDNS_NSPAWN6_POST 2>/dev/null || true
    ip6tables -t filter -F SMARTDNS_NSPAWN6_IN 2>/dev/null || true; ip6tables -t filter -X SMARTDNS_NSPAWN6_IN 2>/dev/null || true
    ip6tables -t filter -F SMARTDNS_NSPAWN6_FWD 2>/dev/null || true; ip6tables -t filter -X SMARTDNS_NSPAWN6_FWD 2>/dev/null || true
}

case "${ACTION}" in
    up)
        load_kernel_modules
        for _ in {1..20}; do
            ip link show dev "${HOST_IF}" >/dev/null 2>&1 && break
            sleep 0.5
        done
        ip link show dev "${HOST_IF}" >/dev/null 2>&1 || { echo "ERROR: Interface ${HOST_IF} not found." >&2; exit 1; }
        ip addr replace "${TRANSIT_HOST_V4}/30" dev "${HOST_IF}"
        if [[ -n "${SECOND_IPV6:-}" ]]; then
            ip -6 addr replace "${TRANSIT_HOST_V6}/126" dev "${HOST_IF}"
        fi
        ip link set dev "${HOST_IF}" up
        sysctl -w net.ipv4.ip_forward=1 >/dev/null 2>&1 || true
        if [[ -n "${SECOND_IPV6:-}" ]]; then
            sysctl -w net.ipv6.conf.all.forwarding=1 >/dev/null 2>&1 || true
        fi
        if [[ "${HOST_FW_BACKEND}" == "nftables" ]]; then
            apply_nftables_rules
        else
            apply_iptables_rules
        fi
        ;;
    down)
        if [[ "${HOST_FW_BACKEND}" == "nftables" ]]; then
            remove_nftables_rules
        else
            remove_iptables_rules
        fi
        ;;
    status)
        echo "Container     : ${CONTAINER_NAME}"
        echo "Second IPv4   : ${SECOND_IPV4}"
        echo "Second IPv6   : ${SECOND_IPV6:-disabled}"
        echo "Host FW mode  : ${HOST_FW_BACKEND}"
        echo "Transit iface : ${HOST_IF} ($(ip -4 -o addr show dev "${HOST_IF}" 2>/dev/null | awk '{print $4}' | paste -sd ',' - || echo down))"
        if [[ "${HOST_FW_BACKEND}" == "nftables" ]]; then
            nft list table ip smartdns_nspawn_nat 2>/dev/null || echo "(nft table smartdns_nspawn_nat inactive)"
        else
            iptables -t nat -S SMARTDNS_NSPAWN_PRE 2>/dev/null || echo "(iptables chain SMARTDNS_NSPAWN_PRE inactive)"
        fi
        ;;
    *)
        echo "Usage: $0 [up|down|status]" >&2
        exit 1
        ;;
esac
EOF_HOST_NET
    chmod 0750 /usr/local/bin/smartdns-nspawn-host-net.sh
}

nspawn_rollback_host() {
    local remove_rootfs="${1:-0}"
    log_warn "rollback.log" "Executing scoped rollback of systemd-nspawn host configuration (${NSPAWN_CONTAINER_NAME})..."

    systemctl disable --now "systemd-nspawn@${NSPAWN_CONTAINER_NAME}.service" 2>/dev/null || true
    if command -v machinectl >/dev/null 2>&1; then
        machinectl terminate "${NSPAWN_CONTAINER_NAME}" 2>/dev/null || true
    fi
    if [[ -x /usr/local/bin/smartdns-nspawn-host-net.sh && -f "${NSPAWN_ENV_FILE}" ]]; then
        /usr/local/bin/smartdns-nspawn-host-net.sh down 2>/dev/null || true
    fi

    rm -f "${NSPAWN_CONF_FILE}"
    rm -rf "${NSPAWN_DROPIN_DIR}"
    rm -f /etc/modules-load.d/smartdns-nspawn.conf
    rm -f /etc/sysctl.d/91-smartdns-nspawn-forward.conf
    rm -f /usr/local/bin/smartdns-nspawn-host-net.sh

    # Restore original ip_forward value if captured and previously 0
    if [[ -f "${NSPAWN_ENV_FILE}" ]]; then
        local orig_v4_fwd orig_v6_fwd
        orig_v4_fwd="$(awk -F'"' '/^ORIG_IPV4_FORWARD=/ {print $2; exit}' "${NSPAWN_ENV_FILE}" 2>/dev/null || true)"
        orig_v6_fwd="$(awk -F'"' '/^ORIG_IPV6_FORWARD=/ {print $2; exit}' "${NSPAWN_ENV_FILE}" 2>/dev/null || true)"
        [[ "${orig_v4_fwd}" == "0" ]] && sysctl -w net.ipv4.ip_forward=0 >/dev/null 2>&1 || true
        [[ "${orig_v6_fwd}" == "0" ]] && sysctl -w net.ipv6.conf.all.forwarding=0 >/dev/null 2>&1 || true
    fi

    systemctl daemon-reload 2>/dev/null || true

    if [[ "${remove_rootfs}" -eq 1 && -d "${NSPAWN_MACHINE_DIR}" ]]; then
        rm -rf "${NSPAWN_MACHINE_DIR}"
    fi
}

nspawn_sync_bundle_to_container() {
    local c_dir="${NSPAWN_MACHINE_DIR}/usr/local/lib/smartdns-installer"
    install -d -m 0750 "${c_dir}" "${c_dir}/core" "${c_dir}/modules" "${NSPAWN_MACHINE_DIR}/usr/local/sbin"
    install -m 0750 "${SMARTDNS_SCRIPT_PATH}" "${c_dir}/install.sh"
    if [[ -f "${SMARTDNS_ROOT}/SHA256SUMS" ]]; then
        install -m 0640 "${SMARTDNS_ROOT}/SHA256SUMS" "${c_dir}/SHA256SUMS"
    fi
    local f
    for f in "${SMARTDNS_ROOT}"/core/*.sh; do
        [[ -f "${f}" ]] && install -m 0640 "${f}" "${c_dir}/core/$(basename -- "${f}")"
    done
    for f in "${SMARTDNS_ROOT}"/modules/*.sh; do
        [[ -f "${f}" ]] && install -m 0640 "${f}" "${c_dir}/modules/$(basename -- "${f}")"
    done
    ln -sf /usr/local/lib/smartdns-installer/install.sh "${NSPAWN_MACHINE_DIR}/usr/local/sbin/install.sh"
    ln -sf /usr/local/lib/smartdns-installer/install.sh "${NSPAWN_MACHINE_DIR}/usr/local/sbin/${SCRIPT_NAME}"
}

nspawn_exec_in_container() {
    if ! nspawn_is_installed; then
        printf_err_tr "NS_12" "${NSPAWN_CONTAINER_NAME}"
        return 1
    fi
    if ! systemctl is-active --quiet "systemd-nspawn@${NSPAWN_CONTAINER_NAME}.service"; then
        systemctl start "systemd-nspawn@${NSPAWN_CONTAINER_NAME}.service"
        sleep 2
    fi

    # shellcheck disable=SC1090
    source "${NSPAWN_ENV_FILE}"
    local c_script="/usr/local/lib/smartdns-installer/install.sh"
    if [[ ! -x "${NSPAWN_MACHINE_DIR}${c_script}" ]]; then
        nspawn_sync_bundle_to_container
    fi

    local -a srun_args=(
        -M "${NSPAWN_CONTAINER_NAME}"
        --wait --pipe --collect
        "--setenv=CONTAINER_MODE=1"
        "--setenv=CONTAINER_PUBLIC_IPV4=${SECOND_IPV4}"
        "--setenv=CONTAINER_PUBLIC_IPV6=${SECOND_IPV6:-}"
        "--setenv=SCRIPT_LANG=${SCRIPT_LANG:-ru}"
        "--setenv=LANGUAGE_SELECTED=1"
        "--setenv=SKIP_INITIAL_SETUP_IN_INSTALL=1"
    )
    if [[ -n "${INSTALL_PROFILE:-}" ]]; then
        srun_args+=("--setenv=INSTALL_PROFILE=${INSTALL_PROFILE}")
    fi
    if [[ -n "${ADMIN_SSH_IP:-}" ]]; then
        srun_args+=("--setenv=ADMIN_SSH_IP=${ADMIN_SSH_IP}")
    fi
    if [[ -t 0 ]]; then
        srun_args+=(--pty)
    fi

    systemd-run "${srun_args[@]}" /usr/bin/env bash "${c_script}" --ref "${SMARTDNS_REMOTE_REF}" "$@"
}

nspawn_resolve_maintenance_target() {
    local has_host=0 has_cont=0
    [[ -f "${SETTINGS_FILE}" ]] && has_host=1
    nspawn_is_installed && has_cont=1

    case "${EXEC_TARGET:-auto}" in
        host)
            printf 'host'
            return 0
            ;;
        container)
            if [[ "${has_cont}" -ne 1 ]]; then
                printf_err_tr "NS_12" "${NSPAWN_CONTAINER_NAME}"
                return 1
            fi
            printf 'container'
            return 0
            ;;
        auto|"")
            if [[ "${has_cont}" -eq 1 && "${has_host}" -eq 0 ]]; then
                printf 'container'
                return 0
            elif [[ "${has_cont}" -eq 1 && "${has_host}" -eq 1 ]]; then
                if [[ -t 0 ]]; then
                    local tchoice=""
                    read_tr "NS_13" tchoice "${NSPAWN_CONTAINER_NAME}" "${NSPAWN_CONTAINER_NAME}"
                    tchoice="${tchoice:-2}"
                    case "${tchoice}" in
                        1) printf 'host'; return 0 ;;
                        2) printf 'container'; return 0 ;;
                        *) printf_tr "NS_06"; return 2 ;;
                    esac
                else
                    printf 'host'
                    return 0
                fi
            else
                printf 'host'
                return 0
            fi
            ;;
        *)
            printf_err_tr "NS_01" "${EXEC_TARGET}"
            return 1
            ;;
    esac
}

nspawn_update_container() {
    if ! nspawn_is_installed; then
        printf_err_tr "NS_12" "${NSPAWN_CONTAINER_NAME}"
        return 1
    fi
    nspawn_create_host_backup
    nspawn_sync_bundle_to_container
    nspawn_exec_in_container --update
}

nspawn_uninstall_container() {
    if ! nspawn_is_installed; then
        printf_err_tr "NS_12" "${NSPAWN_CONTAINER_NAME}"
        return 1
    fi
    if [[ -t 0 ]]; then
        local confirm_del=""
        read_tr "NS_15" confirm_del "${NSPAWN_CONTAINER_NAME}"
        if [[ "${confirm_del^^}" != "YES" ]]; then
            printf_tr "NS_16"
            return 0
        fi
    fi
    nspawn_rollback_host 1
    rm -f "${NSPAWN_ENV_FILE}"
    printf_tr "NS_17" "${NSPAWN_CONTAINER_NAME}"
}

nspawn_handle_existing_installation() {
    # shellcheck disable=SC1090
    source "${NSPAWN_ENV_FILE}"
    if [[ ! -t 0 ]]; then
        /usr/local/bin/smartdns-nspawn-host-net.sh status
        return 0
    fi
    local act=""
    read_tr "NS_14" act "${NSPAWN_CONTAINER_NAME}" "${SECOND_IPV4:-unknown}" "${INSTALLER_VERSION}"
    act="${act:-0}"
    case "${act}" in
        1)
            /usr/local/bin/smartdns-nspawn-host-net.sh status
            nspawn_exec_in_container --status
            ;;
        2)
            nspawn_exec_in_container --test
            ;;
        3)
            nspawn_update_container
            ;;
        4)
            /usr/local/bin/smartdns-nspawn-host-net.sh up
            /usr/local/bin/smartdns-nspawn-host-net.sh status
            ;;
        *)
            return 0
            ;;
    esac
}

run_install_on_second_ip() {
    if nspawn_is_installed; then
        nspawn_handle_existing_installation
        return $?
    fi

    local pre_rc=0
    run_preflight_second_ip 1 || pre_rc=$?
    if [[ "${pre_rc}" -eq 2 ]]; then
        return 0
    fi
    if [[ "${NSPAWN_AUDIT_STATE}" == "BLOCKED" || "${pre_rc}" -ne 0 ]]; then
        return 1
    fi

    if [[ "${NSPAWN_AUDIT_STATE}" == "WARNINGS" ]]; then
        if [[ ! -t 0 ]]; then
            printf 'ERROR: Pre-installation audit reported warnings in non-interactive mode; refusing to continue without explicit confirmation.\n' >&2
            return 1
        fi
        local warn_ok=""
        read_tr "NS_09" warn_ok
        if [[ ! "${warn_ok:-N}" =~ ^[Yy]$ ]]; then
            printf_tr "NS_11"
            return 0
        fi
    fi

    # Section 9: Explicit Installation Plan & Confirmation
    printf '\n==============================================================================\n'
    printf '  ISOLATED INSTALLATION PLAN (v%s)\n' "${INSTALLER_VERSION}"
    printf '==============================================================================\n'
    printf 'Installation mode       : systemd-nspawn (isolated PID/FS/netns)\n'
    printf 'Selected public IPv4    : %s (interface: %s)\n' "${NSPAWN_SELECTED_IPV4}" "${NSPAWN_SELECTED_IPV4_IFACE}"
    printf 'Selected public IPv6    : %s\n' "${NSPAWN_SELECTED_IPV6:-disabled}"
    printf 'Container name          : %s\n' "${NSPAWN_CONTAINER_NAME}"
    printf 'Container rootfs        : %s (%s %s)\n' "${NSPAWN_MACHINE_DIR}" "${OS_ID}" "${OS_CODENAME}"
    printf 'Transit network         : %s (%s) <-> host0 (%s)\n' "${NSPAWN_HOST_IF}" "${NSPAWN_TRANSIT_HOST_V4}" "${NSPAWN_TRANSIT_CONT_V4}"
    printf 'Planned services        : SmartDNS (OxiDNS/AdGuardHome), Xray SNI Proxy, Caddy, TLS renewal\n'
    printf 'Planned ports (IP #2)   : 80/TCP, 443/TCP, 853/TCP\n'
    printf 'Host firewall integration: %s (scoped SMARTDNS_NSPAWN_* rules only)\n' "${NSPAWN_HOST_FW_BACKEND}"
    if [[ "${#NSPAWN_MISSING_PKGS[@]}" -gt 0 ]]; then
        printf 'Host packages to install: %s\n' "${NSPAWN_MISSING_PKGS[*]}"
    fi
    printf 'Existing host services  : Will NOT be modified, stopped, or reloaded.\n'
    printf '==============================================================================\n\n'

    local proceed=""
    if [[ -t 0 ]]; then
        read_tr "NS_10" proceed
        if [[ ! "${proceed:-N}" =~ ^[Yy]$ ]]; then
            printf_tr "NS_11"
            return 0
        fi
    else
        printf 'ERROR: Explicit interactive confirmation is required for dual-IP systemd-nspawn installation.\n' >&2
        return 1
    fi

    init_logging
    nspawn_create_host_backup

    # Capture original forwarding state and admin SSH IP
    local orig_v4_fwd orig_v6_fwd host_admin_ip=""
    orig_v4_fwd="$(sysctl -n net.ipv4.ip_forward 2>/dev/null || echo 0)"
    orig_v6_fwd="$(sysctl -n net.ipv6.conf.all.forwarding 2>/dev/null || echo 0)"
    if [[ -n "${SSH_CLIENT:-}" ]]; then
        host_admin_ip="$(awk '{print $1}' <<<"${SSH_CLIENT}")"
    elif [[ -n "${SSH_CONNECTION:-}" ]]; then
        host_admin_ip="$(awk '{print $1}' <<<"${SSH_CONNECTION}")"
    fi
    host_admin_ip="${host_admin_ip#::ffff:}"

    # Install missing host container packages ONLY after explicit user confirmation
    if [[ "${#NSPAWN_MISSING_PKGS[@]}" -gt 0 ]]; then
        export DEBIAN_FRONTEND=noninteractive
        apt-get update -y -q
        apt-get install -y -q "${NSPAWN_MISSING_PKGS[@]}"
    fi

    # Load required kernel modules on host & persist across reboots
    cat > /etc/modules-load.d/smartdns-nspawn.conf <<'MODS'
veth
ip_set
ip_set_hash_ip
xt_set
xt_conntrack
xt_hashlimit
xt_owner
nf_nat
xt_REDIRECT
MODS
    local mod
    for mod in veth ip_set ip_set_hash_ip xt_set xt_conntrack xt_hashlimit xt_owner nf_nat xt_REDIRECT; do
        modprobe "${mod}" 2>/dev/null || true
    done

    # Persist scoped host metadata
    install -d -m 0700 -o root -g root "${NSPAWN_STATE_DIR}"
    cat > "${NSPAWN_ENV_FILE}" <<EOF_ENV
MANAGED_BY="smartdns-installer"
INSTALLER_VERSION="${INSTALLER_VERSION}"
CONTAINER_NAME="${NSPAWN_CONTAINER_NAME}"
PRIMARY_IFACE="${NSPAWN_PRIMARY_IFACE}"
PRIMARY_IPV4="${NSPAWN_PRIMARY_IPV4}"
SECOND_IPV4="${NSPAWN_SELECTED_IPV4}"
SECOND_IPV4_IFACE="${NSPAWN_SELECTED_IPV4_IFACE}"
SECOND_IPV6="${NSPAWN_SELECTED_IPV6}"
HOST_IF="${NSPAWN_HOST_IF}"
TRANSIT_HOST_V4="${NSPAWN_TRANSIT_HOST_V4}"
TRANSIT_CONT_V4="${NSPAWN_TRANSIT_CONT_V4}"
TRANSIT_HOST_V6="${NSPAWN_TRANSIT_HOST_V6}"
TRANSIT_CONT_V6="${NSPAWN_TRANSIT_CONT_V6}"
HOST_FW_BACKEND="${NSPAWN_HOST_FW_BACKEND}"
ORIG_IPV4_FORWARD="${orig_v4_fwd}"
ORIG_IPV6_FORWARD="${orig_v6_fwd}"
EOF_ENV
    chmod 0600 "${NSPAWN_ENV_FILE}"

    # Bootstrap isolated OS rootfs inside /var/lib/machines/smartdns-v3.1.0
    local mirror_url="http://deb.debian.org/debian"
    if [[ "${OS_ID}" == "ubuntu" ]]; then
        mirror_url="http://archive.ubuntu.com/ubuntu"
    fi
    log_info "installation.log" "Bootstrapping isolated rootfs ${NSPAWN_MACHINE_DIR} (${OS_ID}/${OS_CODENAME})..."
    install -d -m 0755 /var/lib/machines
    if ! debootstrap --variant=minbase \
        --include=systemd,systemd-sysv,dbus,iproute2,iputils-ping,ca-certificates,curl,iptables,ipset,procps,locales \
        "${OS_CODENAME}" "${NSPAWN_MACHINE_DIR}" "${mirror_url}"; then
        log_error "installation.log" "debootstrap failed for ${NSPAWN_CONTAINER_NAME}; rolling back host changes."
        nspawn_rollback_host 1
        rm -f "${NSPAWN_ENV_FILE}"
        return 1
    fi

    # Configure container identity, DNS, and internal transit network (host0)
    printf '%s\n' "${NSPAWN_CONTAINER_NAME}" > "${NSPAWN_MACHINE_DIR}/etc/hostname"
    cat > "${NSPAWN_MACHINE_DIR}/etc/hosts" <<EOF_HOSTS
127.0.0.1 localhost ${NSPAWN_CONTAINER_NAME}
::1       localhost ip6-localhost ip6-loopback
EOF_HOSTS
    rm -f "${NSPAWN_MACHINE_DIR}/etc/resolv.conf"
    cat > "${NSPAWN_MACHINE_DIR}/etc/resolv.conf" <<'EOF_RES'
nameserver 1.1.1.1
nameserver 8.8.8.8
EOF_RES

    # Configure container transit interface (host0) via self-contained iproute2 unit
    # (works reliably across Debian 12/13 and Ubuntu 22.04/24.04 minbase without systemd-networkd)
    install -d -m 0755 "${NSPAWN_MACHINE_DIR}/usr/local/sbin" \
        "${NSPAWN_MACHINE_DIR}/etc/systemd/system/multi-user.target.wants"
    cat > "${NSPAWN_MACHINE_DIR}/usr/local/sbin/smartdns-container-net.sh" <<EOF_CNET
#!/usr/bin/env bash
set -Eeuo pipefail
for _ in {1..20}; do
    ip link show dev host0 >/dev/null 2>&1 && break
    sleep 0.25
done
ip link set dev lo up || true
ip link set dev host0 up
ip addr replace ${NSPAWN_TRANSIT_CONT_V4}/30 dev host0
ip route replace default via ${NSPAWN_TRANSIT_HOST_V4} dev host0
EOF_CNET
    if [[ -n "${NSPAWN_SELECTED_IPV6}" ]]; then
        cat >> "${NSPAWN_MACHINE_DIR}/usr/local/sbin/smartdns-container-net.sh" <<EOF_CNET6
ip -6 addr replace ${NSPAWN_TRANSIT_CONT_V6}/126 dev host0
ip -6 route replace default via ${NSPAWN_TRANSIT_HOST_V6} dev host0
EOF_CNET6
    fi
    chmod 0750 "${NSPAWN_MACHINE_DIR}/usr/local/sbin/smartdns-container-net.sh"

    cat > "${NSPAWN_MACHINE_DIR}/etc/systemd/system/smartdns-container-net.service" <<'EOF_CNET_UNIT'
[Unit]
Description=SmartDNS Isolated Container Transit Network (host0)
Before=network-online.target
Wants=network-online.target

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/usr/local/sbin/smartdns-container-net.sh

[Install]
WantedBy=multi-user.target
EOF_CNET_UNIT
    ln -sf /etc/systemd/system/smartdns-container-net.service \
        "${NSPAWN_MACHINE_DIR}/etc/systemd/system/multi-user.target.wants/smartdns-container-net.service"

    # Copy installer inside container (no persistent host filesystem bind mounts)
    install -d -m 0755 "${NSPAWN_MACHINE_DIR}/usr/local/sbin"
    nspawn_sync_bundle_to_container

    # Write minimal-privilege systemd-nspawn configuration
    install -d -m 0755 /etc/systemd/nspawn
    cat > "${NSPAWN_CONF_FILE}" <<EOF_NSPAWN
[Exec]
Boot=yes
Capability=CAP_NET_ADMIN CAP_NET_RAW CAP_NET_BIND_SERVICE
NotifyReady=yes

[Network]
Private=yes
VirtualEthernetExtra=${NSPAWN_HOST_IF}:host0
EOF_NSPAWN
    chmod 0644 "${NSPAWN_CONF_FILE}"

    # Persist host IP forwarding only for this isolated installation
    cat > /etc/sysctl.d/91-smartdns-nspawn-forward.conf <<EOF_FWD
net.ipv4.ip_forward = 1
EOF_FWD
    if [[ -n "${NSPAWN_SELECTED_IPV6}" ]]; then
        printf 'net.ipv6.conf.all.forwarding = 1\n' >> /etc/sysctl.d/91-smartdns-nspawn-forward.conf
    fi

    nspawn_write_host_net_script

    install -d -m 0755 "${NSPAWN_DROPIN_DIR}"
    cat > "${NSPAWN_DROPIN_DIR}/10-smartdns-net.conf" <<'EOF_DROPIN'
[Service]
ExecStartPost=/usr/local/bin/smartdns-nspawn-host-net.sh up
ExecStopPost=-/usr/local/bin/smartdns-nspawn-host-net.sh down
EOF_DROPIN

    systemctl daemon-reload
    if ! systemctl enable --now "systemd-nspawn@${NSPAWN_CONTAINER_NAME}.service"; then
        log_error "installation.log" "Failed to start systemd-nspawn@${NSPAWN_CONTAINER_NAME}.service; rolling back host changes."
        nspawn_rollback_host 1
        rm -f "${NSPAWN_ENV_FILE}"
        return 1
    fi

    # Wait for container systemd to reach operational state
    local c_ready=0
    for _ in {1..30}; do
        local c_state
        c_state="$(systemctl -M "${NSPAWN_CONTAINER_NAME}" is-system-running 2>/dev/null || true)"
        if [[ "${c_state}" == "running" || "${c_state}" == "degraded" ]]; then
            c_ready=1
            break
        fi
        sleep 1
    done
    if [[ "${c_ready}" -ne 1 ]]; then
        log_error "installation.log" "Container ${NSPAWN_CONTAINER_NAME} failed to boot cleanly; rolling back host changes."
        nspawn_rollback_host 1
        rm -f "${NSPAWN_ENV_FILE}"
        return 1
    fi

    # Enable autostart on host reboot via machines.target
    systemctl enable machines.target >/dev/null 2>&1 || true

    # Launch existing SmartDNS installer INSIDE the isolated container
    ADMIN_SSH_IP="${host_admin_ip}"
    if ! nspawn_exec_in_container --install; then
        log_error "installation.log" "Installation inside container ${NSPAWN_CONTAINER_NAME} failed; rolling back scoped host changes."
        nspawn_rollback_host 1
        rm -f "${NSPAWN_ENV_FILE}"
        return 1
    fi

    log_info "installation.log" "Isolated SmartDNS + SNI Proxy installation in ${NSPAWN_CONTAINER_NAME} (IP ${NSPAWN_SELECTED_IPV4}) completed successfully."
}
