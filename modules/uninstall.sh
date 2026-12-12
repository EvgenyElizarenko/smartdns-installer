#!/usr/bin/env bash
# SMARTDNS_MODULE_NAME=uninstall
# SMARTDNS_MODULE_API=1
# SMARTDNS_MODULE_VERSION=5.0.0-stealth
# Selective and full component uninstaller with dependency validation

# shellcheck disable=SC2034

# ------------------------------ Safe Selective Uninstall ----------------------
UNINSTALL_LEGACY_MODE=0
UNINSTALL_BACKUP_OK=0
UNINSTALL_REMOVE_USER_DATA=0
UNINSTALL_REMOVE_ACME=0
UNINSTALL_REMOVE_PACKAGES=0
declare -ga UNINSTALL_DETECTED_COMPS=()
declare -ga UNINSTALL_CANDIDATE_PKGS=()
declare -gA UNINSTALL_COMP_SELECTED=()


uninstall_comp_label() {
    local cid="$1"
    if [[ "${SCRIPT_LANG:-ru}" == "en" ]]; then
        case "${cid}" in
            caddy)          printf '%s' "Caddy (SmartDNS Caddyfile, hardening drop-in & repo)" ;;
            nginx)          printf '%s' "Nginx (legacy SmartDNS config, drop-in & repo)" ;;
            xray)           printf '%s' "Xray-core (transparent SNI proxy & reload path)" ;;
            oxidns)         printf '%s' "OxiDNS (Rust SmartDNS backend)" ;;
            adguardhome)    printf '%s' "AdGuardHome (Go SmartDNS backend)" ;;
            ipset-watchers) printf '%s' "Dynamic ipset Watchers (DoH / DoT auth)" ;;
            firewall)       printf '%s' "Firewall rules (SMARTDNS_* chains, ipset, UFW, sysctl)" ;;
            systemd-timers) printf '%s' "Systemd update timers (geosite & GeoHideDNS)" ;;
            certificates)   printf '%s' "TLS Certificates & ACME renewal (/etc/ssl/smartdns)" ;;
            domain-rules)   printf '%s' "Proxy domain rules & DNS assets (/var/lib/dns-assets)" ;;
            cover-site)     printf '%s' "Cover Site (/var/www/studio-nord)" ;;
            installer-core) printf '%s' "Installer state, manifest & logs (/var/lib/oxidns-installer)" ;;
            *)              printf '%s' "${cid}" ;;
        esac
    else
        case "${cid}" in
            caddy)          printf '%s' "Caddy (конфиг SmartDNS Caddyfile, drop-in hardening и репозиторий)" ;;
            nginx)          printf '%s' "Nginx (legacy конфиг SmartDNS, drop-in и репозиторий)" ;;
            xray)           printf '%s' "Xray-core (прозрачный SNI-прокси и автоперезагрузка)" ;;
            oxidns)         printf '%s' "OxiDNS (DNS-движок Rust)" ;;
            adguardhome)    printf '%s' "AdGuardHome (DNS-движок Go)" ;;
            ipset-watchers) printf '%s' "Службы динамической авторизации ipset (DoH / DoT)" ;;
            firewall)       printf '%s' "Правила Firewall (цепочки SMARTDNS_*, ipset, UFW, sysctl)" ;;
            systemd-timers) printf '%s' "Systemd-таймеры обновления (geosite и GeoHideDNS)" ;;
            certificates)   printf '%s' "TLS-сертификаты и автопродление ACME (/etc/ssl/smartdns)" ;;
            domain-rules)   printf '%s' "Правила проксируемых доменов (/var/lib/dns-assets)" ;;
            cover-site)     printf '%s' "Сайт-заглушка Cover Site (/var/www/studio-nord)" ;;
            installer-core) printf '%s' "Состояние, manifest и логи установщика (/var/lib/oxidns-installer)" ;;
            *)              printf '%s' "${cid}" ;;
        esac
    fi
}

detect_installed_components() {
    UNINSTALL_DETECTED_COMPS=()
    UNINSTALL_COMP_SELECTED=()
    UNINSTALL_LEGACY_MODE=0
    UNINSTALL_BACKUP_OK=0

    if ! validate_install_manifest_file; then
        UNINSTALL_LEGACY_MODE=1
    fi

    if [[ -f "${INITIAL_BACKUP_MANIFEST}" ]] && verify_backup_integrity "${INITIAL_BACKUP_DIR}" >/dev/null 2>&1; then
        UNINSTALL_BACKUP_OK=1
    fi

    if manifest_has_component "caddy" || [[ -f /etc/systemd/system/caddy.service.d/hardening.conf ]] || { [[ -f "${CADDY_CONF_FILE}" ]] && grep -q 'doh-auth.log' "${CADDY_CONF_FILE}" 2>/dev/null; }; then
        UNINSTALL_DETECTED_COMPS+=("caddy")
    fi
    if manifest_has_component "nginx" || [[ -f /etc/systemd/system/nginx.service.d/hardening.conf ]] || { [[ -f /etc/nginx/nginx.conf ]] && grep -q 'doh-auth.log' /etc/nginx/nginx.conf 2>/dev/null; }; then
        UNINSTALL_DETECTED_COMPS+=("nginx")
    fi
    if manifest_has_component "xray" || [[ -x /usr/local/bin/xray || -f /etc/systemd/system/xray.service || -f "${XRAY_CONF_DIR}/00-base.json" ]]; then
        UNINSTALL_DETECTED_COMPS+=("xray")
    fi
    if manifest_has_component "oxidns" || [[ -x /usr/local/bin/oxidns || -f /etc/systemd/system/oxidns.service || -f /etc/oxidns/config.yaml ]]; then
        UNINSTALL_DETECTED_COMPS+=("oxidns")
    fi
    if manifest_has_component "adguardhome" || [[ -x /usr/local/bin/AdGuardHome || -f /etc/systemd/system/adguardhome.service || -f /etc/adguardhome/AdGuardHome.yaml ]]; then
        UNINSTALL_DETECTED_COMPS+=("adguardhome")
    fi
    if manifest_has_component "ipset-watchers" || [[ -x /usr/local/bin/doh-ipset-watcher.sh || -f /etc/systemd/system/doh-ipset-watcher.service || -f /etc/systemd/system/dot-ipset-watcher.service ]]; then
        UNINSTALL_DETECTED_COMPS+=("ipset-watchers")
    fi
    if manifest_has_component "firewall" || [[ -x /usr/local/bin/smartdns-firewall-apply.sh || -f /etc/systemd/system/smartdns-firewall.service || -f /etc/sysctl.d/90-smartdns-keepalive.conf ]] || iptables -t nat -S SMARTDNS_PREROUTING >/dev/null 2>&1; then
        UNINSTALL_DETECTED_COMPS+=("firewall")
    fi
    if manifest_has_component "systemd-timers" || [[ -f /etc/systemd/system/geosite-update.timer || -f /etc/systemd/system/geohide-update.timer ]]; then
        UNINSTALL_DETECTED_COMPS+=("systemd-timers")
    fi
    if manifest_has_component "certificates" || [[ -f "${CERT_DIR}/fullchain.pem" || -x /usr/local/bin/smartdns-cert-deploy.sh || -f /etc/systemd/system/smartdns-cert-renew.timer ]]; then
        UNINSTALL_DETECTED_COMPS+=("certificates")
    fi
    if manifest_has_component "domain-rules" || [[ -f "${GEOHIDE_LIST_FILE}" || -f "${XRAY_ROUTING_JSON}" || -x /usr/local/bin/update-geohide-domains.sh ]]; then
        UNINSTALL_DETECTED_COMPS+=("domain-rules")
    fi
    if manifest_has_component "cover-site" || [[ -f "${WEB_ROOT}/index.html" ]]; then
        UNINSTALL_DETECTED_COMPS+=("cover-site")
    fi
    if manifest_has_component "installer-core" || [[ -f "${SETTINGS_FILE}" || -f "${INSTALL_MANIFEST_FILE}" || -d "${STATE_DIR}" ]]; then
        UNINSTALL_DETECTED_COMPS+=("installer-core")
    fi

    local cid
    for cid in "${UNINSTALL_DETECTED_COMPS[@]}"; do
        UNINSTALL_COMP_SELECTED["${cid}"]=0
    done
}

comp_is_detected() {
    local target="$1"
    local cid
    for cid in "${UNINSTALL_DETECTED_COMPS[@]}"; do
        [[ "${cid}" == "${target}" ]] && return 0
    done
    return 1
}

comp_is_removing() {
    local target="$1"
    comp_is_detected "${target}" && [[ "${UNINSTALL_COMP_SELECTED[${target}]:-0}" -eq 1 ]]
}

comp_is_keeping() {
    local target="$1"
    comp_is_detected "${target}" && [[ "${UNINSTALL_COMP_SELECTED[${target}]:-0}" -eq 0 ]]
}

print_uninstall_component_menu() {
    printf_tr "M_0293"
    local i=0
    local cid mark label
    for cid in "${UNINSTALL_DETECTED_COMPS[@]}"; do
        i=$((i + 1))
        mark=" "
        [[ "${UNINSTALL_COMP_SELECTED[${cid}]:-0}" -eq 1 ]] && mark="x"
        label="$(uninstall_comp_label "${cid}")"
        printf '  [%s] [%2d] %s\n' "${mark}" "${i}" "${label}"
    done
}

prompt_uninstall_selection() {
    local choice=""
    local cid
    while true; do
        print_uninstall_component_menu
        read_tr "M_0294" choice
        choice="${choice^^}"
        choice="${choice:-Q}"

        case "${choice}" in
            A)
                for cid in "${UNINSTALL_DETECTED_COMPS[@]}"; do
                    UNINSTALL_COMP_SELECTED["${cid}"]=1
                done
                return 0
                ;;
            S|Q)
                printf_tr "M_0295"
                return 1
                ;;
            C)
                local custom_in=""
                while true; do
                    print_uninstall_component_menu
                    printf '\n'
                    read_tr "M_0296" custom_in
                    custom_in="${custom_in//$'\r'/}"
                    case "${custom_in^^}" in
                        Q)
                            printf_tr "M_0295"
                            return 1
                            ;;
                        A)
                            for cid in "${UNINSTALL_DETECTED_COMPS[@]}"; do
                                UNINSTALL_COMP_SELECTED["${cid}"]=1
                            done
                            ;;
                        N)
                            for cid in "${UNINSTALL_DETECTED_COMPS[@]}"; do
                                UNINSTALL_COMP_SELECTED["${cid}"]=0
                            done
                            ;;
                        D)
                            return 0
                            ;;
                        *)
                            local tok idx target_cid
                            for tok in ${custom_in//,/ }; do
                                if [[ "${tok}" =~ ^[0-9]+$ ]] && [[ "${tok}" -ge 1 && "${tok}" -le "${#UNINSTALL_DETECTED_COMPS[@]}" ]]; then
                                    idx=$((tok - 1))
                                    target_cid="${UNINSTALL_DETECTED_COMPS[${idx}]}"
                                    if [[ "${UNINSTALL_COMP_SELECTED[${target_cid}]:-0}" -eq 1 ]]; then
                                        UNINSTALL_COMP_SELECTED["${target_cid}"]=0
                                    else
                                        UNINSTALL_COMP_SELECTED["${target_cid}"]=1
                                    fi
                                fi
                            done
                            ;;
                    esac
                done
                ;;
        esac
    done
}

validate_uninstall_dependencies() {
    while true; do
        local -a dep_from=()
        local -a dep_need=()
        local -a dep_reason=()

        if comp_is_keeping "xray"; then
            if comp_is_removing "caddy"; then
                dep_from+=("xray"); dep_need+=("caddy"); dep_reason+=("caddy-local 127.0.0.1:9444")
            fi
            if comp_is_removing "nginx"; then
                dep_from+=("xray"); dep_need+=("nginx"); dep_reason+=("legacy nginx-local 127.0.0.1:9444")
            fi
            if comp_is_removing "domain-rules"; then
                dep_from+=("xray"); dep_need+=("domain-rules"); dep_reason+=("10-smartdns-routing.json")
            fi
            if comp_is_removing "firewall"; then
                dep_from+=("xray"); dep_need+=("firewall"); dep_reason+=("PREROUTING & anti-loop OUTPUT")
            fi
        fi

        if comp_is_keeping "caddy"; then
            if comp_is_removing "certificates"; then
                dep_from+=("caddy"); dep_need+=("certificates"); dep_reason+=("tls /etc/ssl/smartdns")
            fi
            if [[ -n "${active_dns}" ]] && comp_is_removing "${active_dns}"; then
                dep_from+=("caddy"); dep_need+=("${active_dns}"); dep_reason+=("reverse_proxy 127.0.0.1:8053")
            fi
        fi
        if comp_is_keeping "nginx"; then
            if comp_is_removing "certificates"; then
                dep_from+=("nginx"); dep_need+=("certificates"); dep_reason+=("ssl_certificate /etc/ssl/smartdns")
            fi
            local active_dns="oxidns"
            if [[ -f "${SETTINGS_FILE}" ]]; then
                active_dns="$(awk -F'"' '/^DNS_ENGINE=/ {print $2}' "${SETTINGS_FILE}" 2>/dev/null || echo "oxidns")"
            fi
            if comp_is_removing "${active_dns}"; then
                local other_dns="adguardhome"
                [[ "${active_dns}" == "adguardhome" ]] && other_dns="oxidns"
                if ! comp_is_keeping "${other_dns}"; then
                    dep_from+=("nginx"); dep_need+=("${active_dns}"); dep_reason+=("upstream 127.0.0.1:5353 / 8053")
                fi
            fi
        fi

        if comp_is_keeping "ipset-watchers" && comp_is_removing "firewall"; then
            dep_from+=("ipset-watchers"); dep_need+=("firewall"); dep_reason+=("ipset smartdns_clients / dot_clients")
        fi

        if comp_is_keeping "systemd-timers" && comp_is_removing "domain-rules"; then
            dep_from+=("systemd-timers"); dep_need+=("domain-rules"); dep_reason+=("update-geosite.sh / update-geohide-domains.sh")
        fi

        if comp_is_removing "installer-core"; then
            local kcomp
            for kcomp in firewall ipset-watchers domain-rules systemd-timers xray caddy nginx oxidns adguardhome; do
                if comp_is_keeping "${kcomp}"; then
                    dep_from+=("${kcomp}"); dep_need+=("installer-core"); dep_reason+=("/var/lib/oxidns-installer/settings")
                    break
                fi
            done
        fi

        if [[ "${#dep_from[@]}" -eq 0 ]]; then
            return 0
        fi

        printf_tr "M_0298"
        local i=0
        while [[ "${i}" -lt "${#dep_from[@]}" ]]; do
            printf_tr "M_0299" "${dep_from[${i}]}" "${dep_need[${i}]}" "${dep_reason[${i}]}"
            i=$((i + 1))
        done

        local dep_choice=""
        read_tr "M_0300" dep_choice
        dep_choice="${dep_choice^^}"
        dep_choice="${dep_choice:-1}"
        case "${dep_choice}" in
            1)
                local req
                for req in "${dep_need[@]}"; do
                    UNINSTALL_COMP_SELECTED["${req}"]=0
                done
                ;;
            2)
                return 2
                ;;
            *)
                printf_tr "M_0295"
                return 1
                ;;
        esac
    done
}

collect_removable_packages() {
    UNINSTALL_CANDIDATE_PKGS=()
    [[ "${UNINSTALL_LEGACY_MODE}" -eq 0 && -f "${INSTALL_MANIFEST_FILE}" ]] || return 0

    local pkg
    while IFS= read -r pkg; do
        [[ -n "${pkg}" ]] || continue
        case "${pkg}" in
            caddy)
                if comp_is_removing "caddy"; then UNINSTALL_CANDIDATE_PKGS+=("${pkg}"); fi
                ;;
            nginx)
                if comp_is_removing "nginx"; then UNINSTALL_CANDIDATE_PKGS+=("${pkg}"); fi
                ;;
            ipset|conntrack)
                if comp_is_removing "firewall"; then UNINSTALL_CANDIDATE_PKGS+=("${pkg}"); fi
                ;;
            jq|dnsutils|unzip|socat|python3-bcrypt)
                # Предлагаем к удалению только при удалении всего стека
                if comp_is_removing "installer-core"; then
                    UNINSTALL_CANDIDATE_PKGS+=("${pkg}")
                fi
                ;;
        esac
    done < <(awk -F'\t' '!/^#/ && $1 == "PACKAGE" { print $3 }' "${INSTALL_MANIFEST_FILE}" | sort -u)
}

restore_file_from_initial_backup() {
    local target_path="$1"
    local bak_info="$2"

    local b_type b_mode b_owner b_group b_link b_sha b_rel
    IFS=$'\t' read -r b_type b_mode b_owner b_group b_link b_sha b_rel <<<"${bak_info}"
    local bak_full="${INITIAL_BACKUP_DIR}/${b_rel}"

    if [[ "${b_type}" == "file" ]]; then
        if [[ ! -f "${bak_full}" ]]; then
            log_error_tr "rollback.log" "M_0320" "${target_path}"
            return 1
        fi
        local bak_sha_now
        bak_sha_now="$(sha256sum "${bak_full}" | awk '{print $1}')"
        if [[ "${bak_sha_now}" != "${b_sha}" ]]; then
            log_error_tr "rollback.log" "M_0320" "${target_path}"
            return 1
        fi
        mkdir -p "$(dirname "${target_path}")"
        cp -a "${bak_full}" "${target_path}.restore.tmp" || return 1
        mv -f "${target_path}.restore.tmp" "${target_path}"
        chown "${b_owner}:${b_group}" "${target_path}" 2>/dev/null || true
        chmod "${b_mode}" "${target_path}" 2>/dev/null || true
        if [[ -f "${bak_full}.acl" ]] && command -v setfacl >/dev/null 2>&1; then
            setfacl --restore="${bak_full}.acl" 2>/dev/null || true
        fi
        log_info_tr "rollback.log" "M_0319" "${target_path}"
        return 0
    elif [[ "${b_type}" == "symlink" ]]; then
        mkdir -p "$(dirname "${target_path}")"
        rm -f "${target_path}"
        ln -s "${b_link}" "${target_path}"
        log_info_tr "rollback.log" "M_0319" "${target_path}"
        return 0
    fi
    return 1
}

uninstall_safe_remove_or_restore_file() {
    local target_path="$1"
    local allow_delete_without_manifest="${2:-0}"

    if [[ ! -e "${target_path}" && ! -L "${target_path}" ]]; then
        return 0
    fi

    local bak_info=""
    local has_backup=0
    if [[ -f "${INITIAL_BACKUP_MANIFEST}" ]]; then
        bak_info="$(initial_backup_lookup "${target_path}" || true)"
        if [[ -n "${bak_info}" ]]; then has_backup=1; fi
    fi

    local expected_sha=""
    if [[ "${UNINSTALL_LEGACY_MODE}" -eq 0 ]]; then
        expected_sha="$(manifest_get_file_sha "${target_path}" || true)"
    fi

    local user_modified=0
    if [[ -f "${target_path}" && ! -L "${target_path}" ]]; then
        if [[ -n "${expected_sha}" && "${expected_sha}" != "-" && "${expected_sha}" != symlink:* ]]; then
            local cur_sha
            cur_sha="$(sha256sum "${target_path}" | awk '{print $1}')"
            if [[ "${cur_sha}" != "${expected_sha}" ]]; then
                user_modified=1
            fi
        elif [[ "${UNINSTALL_LEGACY_MODE}" -eq 1 && "${allow_delete_without_manifest}" -ne 1 ]]; then
            user_modified=1
        fi
    fi

    if [[ "${user_modified}" -eq 1 ]]; then
        printf_tr "M_0312" "${target_path}"
        while true; do
            printf_tr "M_0313" "${target_path}"
            if [[ "${has_backup}" -eq 1 && "${UNINSTALL_BACKUP_OK}" -eq 1 ]]; then
                printf_tr "M_0314"
                printf_tr "M_0315"
            else
                printf_tr "M_0316"
            fi
            local fchoice=""
            read_tr "M_0317" fchoice
            fchoice="${fchoice^^}"
            fchoice="${fchoice:-K}"

            case "${fchoice}" in
                K|C)
                    log_info_tr "rollback.log" "M_0318" "${target_path}"
                    return 0
                    ;;
                D)
                    if [[ "${has_backup}" -eq 1 ]]; then
                        local b_rel
                        b_rel="$(awk -F'\t' '{print $7}' <<<"${bak_info}")"
                        diff -u "${INITIAL_BACKUP_DIR}/${b_rel}" "${target_path}" || true
                    else
                        printf_tr "M_0332" "${target_path}"
                    fi
                    ;;
                R)
                    if [[ "${has_backup}" -eq 1 && "${UNINSTALL_BACKUP_OK}" -eq 1 ]]; then
                        restore_file_from_initial_backup "${target_path}" "${bak_info}"
                        return $?
                    fi
                    ;;
                X)
                    if [[ "${has_backup}" -eq 0 ]]; then
                        rm -f "${target_path}"
                        log_info_tr "rollback.log" "M_0321" "${target_path}"
                        return 0
                    fi
                    ;;
            esac
        done
    fi

    if [[ "${has_backup}" -eq 1 ]]; then
        if [[ "${UNINSTALL_BACKUP_OK}" -eq 1 ]]; then
            restore_file_from_initial_backup "${target_path}" "${bak_info}"
            return $?
        else
            log_warn_tr "rollback.log" "M_0322" "${target_path}"
            return 0
        fi
    fi

    rm -f "${target_path}"
    log_info_tr "rollback.log" "M_0321" "${target_path}"
    return 0
}

remove_dir_if_empty() {
    local dir_path="$1"
    [[ -d "${dir_path}" ]] || return 0
    if [[ -z "$(ls -A "${dir_path}" 2>/dev/null)" ]]; then
        rmdir "${dir_path}" 2>/dev/null || true
    else
        log_info_tr "rollback.log" "M_0330" "${dir_path}"
    fi
}

remove_manifest_account_if_owned() {
    local acc_type="$1"
    local acc_name="$2"
    if [[ "${acc_name}" == "www-data" || "${acc_name}" == "caddy" || "${acc_name}" == "root" ]]; then return 0; fi
    if manifest_has_account "${acc_type}" "${acc_name}"; then
        if [[ "${acc_type}" == "USER" ]] && id -u "${acc_name}" >/dev/null 2>&1; then
            userdel "${acc_name}" 2>/dev/null || true
        elif [[ "${acc_type}" == "GROUP" ]] && getent group "${acc_name}" >/dev/null 2>&1; then
            groupdel "${acc_name}" 2>/dev/null || true
        fi
    fi
}

uninstall_component_ipset_watchers() {
    systemctl disable --now doh-ipset-watcher.service dot-ipset-watcher.service 2>/dev/null || true
    uninstall_safe_remove_or_restore_file "/etc/systemd/system/doh-ipset-watcher.service" 1
    uninstall_safe_remove_or_restore_file "/etc/systemd/system/dot-ipset-watcher.service" 1
    systemctl daemon-reload || true
    uninstall_safe_remove_or_restore_file "/usr/local/bin/doh-ipset-watcher.sh" 1
    uninstall_safe_remove_or_restore_file "/usr/local/bin/dot-ipset-watcher.sh" 1
}

uninstall_component_systemd_timers() {
    systemctl disable --now geosite-update.timer geohide-update.timer geosite-update.service geohide-update.service 2>/dev/null || true
    uninstall_safe_remove_or_restore_file "/etc/systemd/system/geosite-update.timer" 1
    uninstall_safe_remove_or_restore_file "/etc/systemd/system/geosite-update.service" 1
    uninstall_safe_remove_or_restore_file "/etc/systemd/system/geohide-update.timer" 1
    uninstall_safe_remove_or_restore_file "/etc/systemd/system/geohide-update.service" 1
    systemctl daemon-reload || true
}

uninstall_component_xray() {
    systemctl disable --now xray-reload.path xray-reload.service xray.service 2>/dev/null || true
    uninstall_safe_remove_or_restore_file "/etc/systemd/system/xray-reload.path" 1
    uninstall_safe_remove_or_restore_file "/etc/systemd/system/xray-reload.service" 1
    uninstall_safe_remove_or_restore_file "/etc/systemd/system/xray.service" 1
    systemctl daemon-reload || true
    uninstall_safe_remove_or_restore_file "/etc/xray/conf.d/10-smartdns-routing.json" 1
    uninstall_safe_remove_or_restore_file "${XRAY_CONF_DIR}/00-base.json" 0
    uninstall_safe_remove_or_restore_file "/usr/local/bin/xray" 1
    uninstall_safe_remove_or_restore_file "/usr/local/bin/xray-safe-reload.sh" 1
    rm -f /var/log/xray/access.log /var/log/xray/error.log 2>/dev/null || true
    remove_dir_if_empty /var/log/xray
    remove_dir_if_empty "${XRAY_CONF_DIR}"
    remove_dir_if_empty "${XRAY_RULES_DIR}"
    remove_dir_if_empty /etc/xray
    remove_manifest_account_if_owned "USER" "xray"
    remove_manifest_account_if_owned "GROUP" "xray"
}

uninstall_component_caddy() {
    systemctl stop caddy.service 2>/dev/null || true
    uninstall_safe_remove_or_restore_file "/etc/systemd/system/caddy.service.d/hardening.conf" 1
    remove_dir_if_empty /etc/systemd/system/caddy.service.d
    systemctl daemon-reload || true
    uninstall_safe_remove_or_restore_file "${CADDY_CONF_FILE}" 0
    uninstall_safe_remove_or_restore_file "${WEB_AUTH_SNIPPET_FILE}" 1
    uninstall_safe_remove_or_restore_file "/etc/apt/sources.list.d/caddy-stable.list" 1
    uninstall_safe_remove_or_restore_file "/etc/apt/preferences.d/99caddy-official" 1
    uninstall_safe_remove_or_restore_file "/usr/share/keyrings/caddy-stable-archive-keyring.gpg" 1
    rm -f "${CADDY_DOH_AUTH_LOG}" "${CADDY_LOG_DIR}/access.log" 2>/dev/null || true
    gpasswd -d caddy ssl-smartdns >/dev/null 2>&1 || true

    if [[ -f "${INITIAL_BACKUP_DIR}/preinstall-packages.list" ]] && grep -qx 'caddy' "${INITIAL_BACKUP_DIR}/preinstall-packages.list" 2>/dev/null; then
        if caddy_validate_config "${CADDY_CONF_FILE}" >/dev/null 2>&1; then
            systemctl restart caddy.service 2>/dev/null || true
        fi
    else
        systemctl disable caddy.service 2>/dev/null || true
    fi
}

uninstall_component_nginx() {
    systemctl stop nginx.service 2>/dev/null || true
    uninstall_safe_remove_or_restore_file "/etc/systemd/system/nginx.service.d/hardening.conf" 1
    remove_dir_if_empty /etc/systemd/system/nginx.service.d
    systemctl daemon-reload || true
    uninstall_safe_remove_or_restore_file "/etc/nginx/nginx.conf" 0
    uninstall_safe_remove_or_restore_file "${WEB_AUTH_SNIPPET_FILE}" 1
    uninstall_safe_remove_or_restore_file "/etc/apt/sources.list.d/nginx-official.list" 1
    uninstall_safe_remove_or_restore_file "/etc/apt/preferences.d/99nginx-official" 1
    uninstall_safe_remove_or_restore_file "/etc/apt/keyrings/nginx-archive-keyring.gpg" 1
    rm -f /var/log/nginx/doh-auth.log /var/log/nginx/dot-auth.log 2>/dev/null || true
    gpasswd -d www-data ssl-smartdns >/dev/null 2>&1 || true

    # Если nginx существовал до установки и его оригинальный конфиг восстановлен, вернуть в работу
    if [[ -f "${INITIAL_BACKUP_DIR}/preinstall-packages.list" ]] && grep -qx 'nginx' "${INITIAL_BACKUP_DIR}/preinstall-packages.list" 2>/dev/null; then
        if nginx -t >/dev/null 2>&1; then
            systemctl restart nginx.service 2>/dev/null || true
        fi
    else
        systemctl disable nginx.service 2>/dev/null || true
    fi
}

uninstall_component_oxidns() {
    systemctl disable --now oxidns.service 2>/dev/null || true
    uninstall_safe_remove_or_restore_file "/etc/systemd/system/oxidns.service" 1
    systemctl daemon-reload || true
    uninstall_safe_remove_or_restore_file "/etc/oxidns/config.yaml" 0
    uninstall_safe_remove_or_restore_file "/usr/local/bin/oxidns" 1
    remove_dir_if_empty /etc/oxidns
    remove_dir_if_empty /var/lib/oxidns
    remove_manifest_account_if_owned "USER" "oxidns"
    remove_manifest_account_if_owned "GROUP" "oxidns"
}

uninstall_component_adguardhome() {
    systemctl disable --now adguardhome.service 2>/dev/null || true
    uninstall_safe_remove_or_restore_file "/etc/systemd/system/adguardhome.service" 1
    systemctl daemon-reload || true
    uninstall_safe_remove_or_restore_file "/etc/adguardhome/AdGuardHome.yaml" 0
    uninstall_safe_remove_or_restore_file "/usr/local/bin/AdGuardHome" 1
    remove_dir_if_empty /etc/adguardhome
    remove_dir_if_empty /var/lib/adguardhome
    remove_manifest_account_if_owned "USER" "adguard"
    remove_manifest_account_if_owned "GROUP" "adguard"
}

uninstall_component_domain_rules() {
    local f
    for f in /usr/local/bin/update-geosite.sh /usr/local/bin/update-geohide-domains.sh \
             "${XRAY_ROUTING_JSON}" "${ROUTING_VARS_FILE}" "${GEOHIDE_LIST_FILE}" \
             "${GEOHIDE_HOSTS_FILE}" "${AGH_RULES_FILE}" "${DNS_ASSETS_DIR}/geosite.dat" \
             "${DNS_ASSETS_DIR}/domain-groups.map"; do
        uninstall_safe_remove_or_restore_file "${f}" 1
    done
    if [[ "${UNINSTALL_REMOVE_USER_DATA}" -eq 1 ]]; then
        uninstall_safe_remove_or_restore_file "${CUSTOM_ALLOW_FILE}" 1
        uninstall_safe_remove_or_restore_file "${CUSTOM_DENY_FILE}" 1
    fi
    remove_dir_if_empty "${DNS_ASSETS_DIR}"
    remove_dir_if_empty "${XRAY_RULES_DIR}"
}

uninstall_component_cover_site() {
    local f
    for f in "${WEB_ROOT}/index.html" "${WEB_ROOT}/404.html" "${WEB_ROOT}/favicon.svg" \
             "${WEB_ROOT}/robots.txt" "${WEB_ROOT}/sitemap.xml" \
             "${WEB_ROOT}/assets/style.css" "${WEB_ROOT}/assets/app.js"; do
        uninstall_safe_remove_or_restore_file "${f}" 0
    done
    remove_dir_if_empty "${WEB_ROOT}/assets"
    remove_dir_if_empty "${WEB_ROOT}"
}

uninstall_component_certificates() {
    if [[ -f "${SETTINGS_FILE}" ]]; then
        load_settings_safely "${SETTINGS_FILE}" || true
    fi
    if is_hostname_profile; then
        # Remove only SmartDNS hostname hooks & deployed copies; preserve user Certbot lineages and certbot.timer.
        uninstall_safe_remove_or_restore_file "/etc/letsencrypt/renewal-hooks/deploy/smartdns-hostname.sh" 1
        uninstall_safe_remove_or_restore_file "/usr/local/bin/smartdns-hostname-cert-deploy.sh" 1
        uninstall_safe_remove_or_restore_file "/usr/local/bin/verify-hostname-tls-keys.sh" 1
        uninstall_safe_remove_or_restore_file "${CERT_DIR}/fullchain.pem" 0
        uninstall_safe_remove_or_restore_file "${CERT_DIR}/privkey.pem" 0
        remove_dir_if_empty "${CERT_DIR}"
        remove_manifest_account_if_owned "GROUP" "ssl-smartdns"
        return 0
    fi
    systemctl disable --now smartdns-cert-renew.timer smartdns-cert-renew.service 2>/dev/null || true
    uninstall_safe_remove_or_restore_file "/etc/systemd/system/smartdns-cert-renew.timer" 1
    uninstall_safe_remove_or_restore_file "/etc/systemd/system/smartdns-cert-renew.service" 1
    systemctl daemon-reload || true
    uninstall_safe_remove_or_restore_file "/usr/local/bin/verify-tls-keys.sh" 1
    uninstall_safe_remove_or_restore_file "/usr/local/bin/smartdns-cert-deploy.sh" 1
    uninstall_safe_remove_or_restore_file "/usr/local/bin/smartdns-cert-renew.sh" 1
    uninstall_safe_remove_or_restore_file "${CERT_DIR}/fullchain.pem" 0
    uninstall_safe_remove_or_restore_file "${CERT_DIR}/privkey.pem" 0
    rm -rf "${STATE_DIR}/cert-stage" 2>/dev/null || true
    remove_dir_if_empty "${CERT_DIR}"
    if [[ "${UNINSTALL_REMOVE_ACME}" -eq 1 && -d /root/.acme.sh ]]; then
        /root/.acme.sh/acme.sh --uninstall >/dev/null 2>&1 || true
        rm -rf /root/.acme.sh 2>/dev/null || true
    fi
    remove_manifest_account_if_owned "GROUP" "ssl-smartdns"
}

uninstall_component_firewall() {
    systemctl disable --now smartdns-firewall.service 2>/dev/null || true
    uninstall_safe_remove_or_restore_file "/etc/systemd/system/smartdns-firewall.service" 1
    systemctl daemon-reload || true

    # Удаляем строго цепочки установщика, не затрагивая остальные правила iptables
    while iptables -t nat -C PREROUTING -j SMARTDNS_PREROUTING 2>/dev/null; do
        iptables -t nat -D PREROUTING -j SMARTDNS_PREROUTING || break
    done
    iptables -t nat -F SMARTDNS_PREROUTING 2>/dev/null || true
    iptables -t nat -X SMARTDNS_PREROUTING 2>/dev/null || true

    while iptables -t filter -C INPUT -j SMARTDNS_INPUT 2>/dev/null; do
        iptables -t filter -D INPUT -j SMARTDNS_INPUT || break
    done
    iptables -t filter -F SMARTDNS_INPUT 2>/dev/null || true
    iptables -t filter -X SMARTDNS_INPUT 2>/dev/null || true

    while iptables -t filter -C OUTPUT -j SMARTDNS_OUTPUT 2>/dev/null; do
        iptables -t filter -D OUTPUT -j SMARTDNS_OUTPUT || break
    done
    iptables -t filter -F SMARTDNS_OUTPUT 2>/dev/null || true
    iptables -t filter -X SMARTDNS_OUTPUT 2>/dev/null || true

    while ip6tables -t nat -C PREROUTING -j SMARTDNS6_PREROUTING 2>/dev/null; do
        ip6tables -t nat -D PREROUTING -j SMARTDNS6_PREROUTING || break
    done
    ip6tables -t nat -F SMARTDNS6_PREROUTING 2>/dev/null || true
    ip6tables -t nat -X SMARTDNS6_PREROUTING 2>/dev/null || true

    while ip6tables -t filter -C INPUT -j SMARTDNS6_INPUT 2>/dev/null; do
        ip6tables -t filter -D INPUT -j SMARTDNS6_INPUT || break
    done
    ip6tables -t filter -F SMARTDNS6_INPUT 2>/dev/null || true
    ip6tables -t filter -X SMARTDNS6_INPUT 2>/dev/null || true

    while ip6tables -t filter -C OUTPUT -j SMARTDNS6_OUTPUT 2>/dev/null; do
        ip6tables -t filter -D OUTPUT -j SMARTDNS6_OUTPUT || break
    done
    ip6tables -t filter -F SMARTDNS6_OUTPUT 2>/dev/null || true
    ip6tables -t filter -X SMARTDNS6_OUTPUT 2>/dev/null || true

    if command -v ipset >/dev/null 2>&1; then
        local iset
        for iset in smartdns_clients smartdns_clients6 dot_clients dot_clients6; do
            ipset destroy "${iset}" 2>/dev/null || true
        done
    fi

    uninstall_safe_remove_or_restore_file "/etc/sysctl.d/90-smartdns-keepalive.conf" 1
    sysctl --system >/dev/null 2>&1 || true

    if command -v ufw >/dev/null 2>&1; then
        local ssh_port
        ssh_port="$(ss -tlnp 2>/dev/null | awk '/sshd/ {split($4,a,":"); print a[length(a)]; exit}')"
        ssh_port="${ssh_port:-22}"
        ufw allow "${ssh_port}/tcp" >/dev/null 2>&1 || true

        ufw delete allow 853/tcp >/dev/null 2>&1 || true
        if ! comp_is_keeping "caddy" && ! comp_is_keeping "nginx"; then
            ufw delete allow 80/tcp >/dev/null 2>&1 || true
            ufw delete allow 443/tcp >/dev/null 2>&1 || true
        fi

        if [[ -f "${INITIAL_BACKUP_DIR}/preinstall-ufw-state.txt" ]]; then
            if grep -Eq 'Status: (inactive|not-installed)' "${INITIAL_BACKUP_DIR}/preinstall-ufw-state.txt" 2>/dev/null; then
                ufw --force disable >/dev/null 2>&1 || true
            fi
        fi
    fi

    uninstall_safe_remove_or_restore_file "/usr/local/bin/smartdns-firewall-apply.sh" 1
    if command -v ufw >/dev/null 2>&1 && LC_ALL=C ufw status 2>/dev/null | grep -qi '^Status:[[:space:]]*active'; then
        firewall_allow_all_ssh_ports_ufw
    fi
}

run_uninstall() {
    detect_environment
    detect_installed_components

    printf '\n'
    printf_tr "M_0285"
    if [[ "${#UNINSTALL_DETECTED_COMPS[@]}" -eq 0 ]]; then
        printf_tr "M_0286"
        return 0
    fi

    if [[ "${UNINSTALL_LEGACY_MODE}" -eq 0 ]]; then
        printf_tr "M_0287" "$(tr_msg M_0289)"
    else
        printf_tr "M_0287" "$(tr_msg M_0290)"
    fi

    if [[ "${UNINSTALL_BACKUP_OK}" -eq 1 ]]; then
        printf_tr "M_0288" "$(tr_msg M_0291)"
    else
        printf_tr "M_0288" "$(tr_msg M_0292)"
    fi

    # Выбор компонентов с проверкой зависимостей (можно отменить на любом шаге)
    while true; do
        if ! prompt_uninstall_selection; then
            return 0
        fi

        local selected_count=0
        local cid
        for cid in "${UNINSTALL_DETECTED_COMPS[@]}"; do
            if comp_is_removing "${cid}"; then
                selected_count=$((selected_count + 1))
            fi
        done
        if [[ "${selected_count}" -eq 0 ]]; then
            printf_tr "M_0297"
            return 0
        fi

        local dep_rc=0
        validate_uninstall_dependencies || dep_rc=$?
        if [[ "${dep_rc}" -eq 0 ]]; then
            selected_count=0
            for cid in "${UNINSTALL_DETECTED_COMPS[@]}"; do
                if comp_is_removing "${cid}"; then
                    selected_count=$((selected_count + 1))
                fi
            done
            if [[ "${selected_count}" -eq 0 ]]; then
                printf_tr "M_0297"
                return 0
            fi
            break
        elif [[ "${dep_rc}" -eq 2 ]]; then
            continue
        else
            return 0
        fi
    done

    # Дополнительные безопасные опции (пользовательские данные, acme.sh, пакеты)
    UNINSTALL_REMOVE_USER_DATA=0
    if comp_is_removing "domain-rules" && { [[ -s "${CUSTOM_ALLOW_FILE}" ]] || [[ -s "${CUSTOM_DENY_FILE}" ]]; }; then
        local ans_ud=""
        read_tr "M_0308" ans_ud
        if [[ "${ans_ud:-N}" =~ ^[Yy]$ ]]; then UNINSTALL_REMOVE_USER_DATA=1; fi
    fi

    UNINSTALL_REMOVE_ACME=0
    if comp_is_removing "certificates" && [[ -d /root/.acme.sh ]]; then
        local ans_acme=""
        read_tr "M_0331" ans_acme
        if [[ "${ans_acme:-N}" =~ ^[Yy]$ ]]; then UNINSTALL_REMOVE_ACME=1; fi
    fi

    UNINSTALL_REMOVE_PACKAGES=0
    collect_removable_packages
    if [[ "${#UNINSTALL_CANDIDATE_PKGS[@]}" -gt 0 ]]; then
        local pkg_list_str
        pkg_list_str="$(printf '%s ' "${UNINSTALL_CANDIDATE_PKGS[@]}")"
        local ans_pkg=""
        read_tr "M_0309" ans_pkg "${pkg_list_str% }"
        if [[ "${ans_pkg:-N}" =~ ^[Yy]$ ]]; then UNINSTALL_REMOVE_PACKAGES=1; fi
    fi

    # Показ полного плана удаления
    printf_tr "M_0301"
    printf_tr "M_0302"
    local rem_any=0 keep_any=0
    for cid in "${UNINSTALL_DETECTED_COMPS[@]}"; do
        if comp_is_removing "${cid}"; then
            printf '  - [%s] %s\n' "${cid}" "$(uninstall_comp_label "${cid}")"
            rem_any=1
        fi
    done
    if [[ "${rem_any}" -eq 0 ]]; then printf_tr "M_0304"; fi

    printf '\n'
    printf_tr "M_0303"
    for cid in "${UNINSTALL_DETECTED_COMPS[@]}"; do
        if comp_is_keeping "${cid}"; then
            printf '  - [%s] %s\n' "${cid}" "$(uninstall_comp_label "${cid}")"
            keep_any=1
        fi
    done
    if [[ "${keep_any}" -eq 0 ]]; then printf_tr "M_0304"; fi

    printf '\n'
    if comp_is_removing "domain-rules"; then
        printf_tr "M_0305" "$( [[ "${UNINSTALL_REMOVE_USER_DATA}" -eq 1 ]] && tr_msg M_0306 || tr_msg M_0307 )"
    fi
    if [[ "${UNINSTALL_REMOVE_PACKAGES}" -eq 1 && "${#UNINSTALL_CANDIDATE_PKGS[@]}" -gt 0 ]]; then
        printf_tr "M_0310" "$(printf '%s ' "${UNINSTALL_CANDIDATE_PKGS[@]}")"
    fi
    printf '=========================================================\n\n'

    local final_confirm=""
    read_tr "M_0311" final_confirm
    if [[ "${final_confirm^^}" != "YES" ]]; then
        printf_tr "M_0295"
        return 0
    fi

    # Инициализируем логи только после подтверждения пользователя
    init_logging

    # Строгий порядок удаления с учётом зависимостей
    local -a ordered_removal=(
        "ipset-watchers"
        "systemd-timers"
        "xray"
        "caddy"
        "nginx"
        "oxidns"
        "adguardhome"
        "domain-rules"
        "cover-site"
        "certificates"
        "firewall"
    )

    local errors=0
    local failed_comps=""
    local comp_rc=0

    for cid in "${ordered_removal[@]}"; do
        if ! comp_is_removing "${cid}"; then
            continue
        fi
        log_info_tr "rollback.log" "M_0323" "${cid}"
        comp_rc=0
        case "${cid}" in
            ipset-watchers) uninstall_component_ipset_watchers || comp_rc=$? ;;
            systemd-timers) uninstall_component_systemd_timers || comp_rc=$? ;;
            xray)           uninstall_component_xray || comp_rc=$? ;;
            caddy)          uninstall_component_caddy || comp_rc=$? ;;
            nginx)          uninstall_component_nginx || comp_rc=$? ;;
            oxidns)         uninstall_component_oxidns || comp_rc=$? ;;
            adguardhome)    uninstall_component_adguardhome || comp_rc=$? ;;
            domain-rules)   uninstall_component_domain_rules || comp_rc=$? ;;
            cover-site)     uninstall_component_cover_site || comp_rc=$? ;;
            certificates)   uninstall_component_certificates || comp_rc=$? ;;
            firewall)       uninstall_component_firewall || comp_rc=$? ;;
        esac

        if [[ "${comp_rc}" -ne 0 ]]; then
            errors=$((errors + 1))
            failed_comps+="${cid} "
            log_error_tr "rollback.log" "M_0324" "${cid}"
            # Не удаляем критические зависимости при сбое удаления зависимого компонента
            break
        else
            manifest_remove_component_entries "${cid}"
        fi
    done

    # Опциональное удаление пакетов (только если не было ошибок; remove без purge сохраняет сторонние и восстановленные конфиги в /etc/)
    if [[ "${errors}" -eq 0 && "${UNINSTALL_REMOVE_PACKAGES}" -eq 1 && "${#UNINSTALL_CANDIDATE_PKGS[@]}" -gt 0 ]]; then
        export DEBIAN_FRONTEND=noninteractive
        apt-get remove -y -q "${UNINSTALL_CANDIDATE_PKGS[@]}" || errors=$((errors + 1))
        apt-get autoremove -y -q >/dev/null 2>&1 || true
    fi

    # Удаление state/manifest выполняется строго последним и только без ошибок
    if [[ "${errors}" -ne 0 ]]; then
        printf_tr "M_0328" "${failed_comps% }" "${STATE_DIR}"
        return 1
    fi

    if comp_is_removing "installer-core" && [[ "${keep_any}" -eq 0 ]]; then
        local sf
        for sf in "${SETTINGS_FILE}" "${VERSIONS_FILE}" "${SECRETS_FILE}" "${IPSET_SAVE_FILE}" \
                  "${STATE_DIR}/geohide-stats.env" "${STATE_DIR}/cover-site.sha256" \
                  "${STATE_DIR}/10-smartdns-routing.json.lastgood" "${STATE_DIR}/latest_backup"; do
            rm -f "${sf}" 2>/dev/null || true
        done
        rm -rf "${STATE_DIR}/fw-backup" 2>/dev/null || true
        rm -f /etc/logrotate.d/smartdns-stealth 2>/dev/null || true

        local ans_bak=""
        read_tr "M_0325" ans_bak "${INITIAL_BACKUP_DIR}" "${BACKUP_ROOT}"
        if [[ "${ans_bak:-N}" =~ ^[Yy]$ ]]; then
            rm -rf "${INITIAL_BACKUP_DIR}" "${BACKUP_ROOT}" 2>/dev/null || true
            rm -f "${INSTALL_MANIFEST_FILE}" 2>/dev/null || true
            rm -f "${STATE_DIR}"/credentials-*.txt 2>/dev/null || true
            remove_dir_if_empty "${STATE_DIR}"
            rm -f "${LOG_DIR}"/*.log 2>/dev/null || true
            remove_dir_if_empty "${LOG_DIR}"
            printf_tr "M_0327"
        else
            rm -f "${INSTALL_MANIFEST_FILE}" 2>/dev/null || true
            printf_tr "M_0326" "${STATE_DIR}"
        fi
    else
        printf_tr "M_0329"
    fi
    return 0
}
