#!/usr/bin/env bash
# SMARTDNS_MODULE_NAME=backup
# SMARTDNS_MODULE_API=1
# SMARTDNS_MODULE_VERSION=5.0.0-stealth
# Installation manifest, initial backup store and verified snapshots

init_install_manifest() {
    install -d -m 0700 -o root -g root "${STATE_DIR}"
    if [[ ! -f "${INSTALL_MANIFEST_FILE}" ]]; then
        cat > "${INSTALL_MANIFEST_FILE}" <<EOF
# FORMAT=v1
# INSTALLER_VERSION=${INSTALLER_VERSION}
# INSTALL_DATE=$(date -Is)
# TYPE	COMPONENT	OBJECT	META	SHA256
EOF
        chmod 0600 "${INSTALL_MANIFEST_FILE}"
        log_info_tr "installation.log" "M_0282" "${INSTALL_MANIFEST_FILE}"
    fi
}

manifest_record() {
    local rec_type="$1"
    local rec_comp="$2"
    local rec_obj="$3"
    local rec_meta="${4:--}"
    local rec_sha="${5:-}"

    [[ -f "${INSTALL_MANIFEST_FILE}" ]] || init_install_manifest

    if [[ -z "${rec_sha}" ]]; then
        if [[ -L "${rec_obj}" ]]; then
            rec_sha="symlink:$(readlink "${rec_obj}" 2>/dev/null || echo unknown)"
        elif [[ -f "${rec_obj}" ]]; then
            rec_sha="$(sha256sum "${rec_obj}" 2>/dev/null | awk '{print $1}' || echo "-")"
        else
            rec_sha="-"
        fi
    fi

    local tmp_mf="${INSTALL_MANIFEST_FILE}.tmp"
    awk -F'\t' -v t="${rec_type}" -v c="${rec_comp}" -v o="${rec_obj}" '
        /^#/ { print; next }
        ($1 == t && $2 == c && $3 == o) { next }
        { print }
    ' "${INSTALL_MANIFEST_FILE}" > "${tmp_mf}"
    printf '%s\t%s\t%s\t%s\t%s\n' "${rec_type}" "${rec_comp}" "${rec_obj}" "${rec_meta}" "${rec_sha}" >> "${tmp_mf}"
    chmod 0600 "${tmp_mf}"
    mv -f "${tmp_mf}" "${INSTALL_MANIFEST_FILE}"
}

init_initial_backup_store() {
    install -d -m 0700 -o root -g root "${STATE_DIR}" "${BACKUP_ROOT}"
    if [[ -f "${INITIAL_BACKUP_SEAL}" ]]; then
        log_info_tr "rollback.log" "M_0276" "${INITIAL_BACKUP_DIR}"
        return 0
    fi

    log_info_tr "rollback.log" "M_0275" "${INITIAL_BACKUP_DIR}"
    install -d -m 0700 -o root -g root "${INITIAL_BACKUP_DIR}" "${INITIAL_BACKUP_DIR}/fs"

    if [[ ! -f "${INITIAL_BACKUP_MANIFEST}" ]]; then
        cat > "${INITIAL_BACKUP_MANIFEST}" <<EOF
# FORMAT=v1
# INSTALLER_VERSION=${INSTALLER_VERSION}
# CREATED_AT=$(date -Is)
# TIMESTAMP	PATH	TYPE	MODE	OWNER	GROUP	LINK_TARGET	SHA256	BACKUP_REL
EOF
        chmod 0600 "${INITIAL_BACKUP_MANIFEST}"
    fi

    if [[ ! -f "${INITIAL_BACKUP_DIR}/meta.env" ]]; then
        cat > "${INITIAL_BACKUP_DIR}/meta.env" <<EOF
INITIAL_BACKUP_DATE="$(date -Is)"
INSTALLER_VERSION="${INSTALLER_VERSION}"
OS_ID="${OS_ID:-unknown}"
OS_VERSION_ID="${OS_VERSION_ID:-unknown}"
KERNEL_VER="${KERNEL_VER:-unknown}"
EOF
        chmod 0600 "${INITIAL_BACKUP_DIR}/meta.env"
    fi

    if [[ ! -f "${INITIAL_BACKUP_DIR}/preinstall-packages.list" ]]; then
        dpkg-query -W -f='${Package}\n' 2>/dev/null | sort -u > "${INITIAL_BACKUP_DIR}/preinstall-packages.list" || true
        chmod 0600 "${INITIAL_BACKUP_DIR}/preinstall-packages.list"
    fi
    if [[ ! -f "${INITIAL_BACKUP_DIR}/preinstall-users.list" ]]; then
        getent passwd | cut -d: -f1 | sort -u > "${INITIAL_BACKUP_DIR}/preinstall-users.list"
        chmod 0600 "${INITIAL_BACKUP_DIR}/preinstall-users.list"
    fi
    if [[ ! -f "${INITIAL_BACKUP_DIR}/preinstall-groups.list" ]]; then
        getent group | cut -d: -f1 | sort -u > "${INITIAL_BACKUP_DIR}/preinstall-groups.list"
        chmod 0600 "${INITIAL_BACKUP_DIR}/preinstall-groups.list"
    fi
    if [[ ! -f "${INITIAL_BACKUP_DIR}/preinstall-ufw-state.txt" ]]; then
        if command -v ufw >/dev/null 2>&1; then
            local ufw_stat
            ufw_stat="$(ufw status 2>/dev/null | head -n 1 || echo "Status: inactive")"
            printf 'UFW_INSTALLED=yes\n%s\n' "${ufw_stat}" > "${INITIAL_BACKUP_DIR}/preinstall-ufw-state.txt"
        else
            printf 'UFW_INSTALLED=no\nStatus: not-installed\n' > "${INITIAL_BACKUP_DIR}/preinstall-ufw-state.txt"
        fi
        chmod 0600 "${INITIAL_BACKUP_DIR}/preinstall-ufw-state.txt"
    fi
    if [[ ! -f "${INITIAL_BACKUP_DIR}/preinstall-iptables.v4" ]] && command -v iptables-save >/dev/null 2>&1; then
        iptables-save > "${INITIAL_BACKUP_DIR}/preinstall-iptables.v4" 2>/dev/null || true
        chmod 0600 "${INITIAL_BACKUP_DIR}/preinstall-iptables.v4"
    fi
    if [[ ! -f "${INITIAL_BACKUP_DIR}/preinstall-iptables.v6" ]] && command -v ip6tables-save >/dev/null 2>&1; then
        ip6tables-save > "${INITIAL_BACKUP_DIR}/preinstall-iptables.v6" 2>/dev/null || true
        chmod 0600 "${INITIAL_BACKUP_DIR}/preinstall-iptables.v6"
    fi
    if [[ ! -f "${INITIAL_BACKUP_DIR}/preinstall-ipset.rules" ]] && command -v ipset >/dev/null 2>&1; then
        ipset save > "${INITIAL_BACKUP_DIR}/preinstall-ipset.rules" 2>/dev/null || true
        chmod 0600 "${INITIAL_BACKUP_DIR}/preinstall-ipset.rules"
    fi
}

backup_single_entry_before_modify() {
    local orig_path="$1"
    local component="${2:-system}"

    if [[ -f "${INITIAL_BACKUP_SEAL}" ]]; then
        return 0
    fi
    if [[ ! -e "${orig_path}" && ! -L "${orig_path}" ]]; then
        return 0
    fi
    [[ -f "${INITIAL_BACKUP_MANIFEST}" ]] || init_initial_backup_store

    # Не перезаписывать уже сохранённый оригинал
    if awk -F'\t' -v p="${orig_path}" '!/^#/ && $2 == p { found=1 } END { exit !found }' "${INITIAL_BACKUP_MANIFEST}"; then
        return 0
    fi

    local rel_path="${orig_path#/}"
    local dest_path="${INITIAL_BACKUP_DIR}/fs/${rel_path}"
    local dest_parent
    dest_parent="$(dirname "${dest_path}")"
    mkdir -p "${dest_parent}"

    local ftype="file"
    local link_target="-"
    local orig_sha="-"
    local mode_val owner_val group_val
    mode_val="$(stat -c '%a' "${orig_path}" 2>/dev/null || echo "0644")"
    owner_val="$(stat -c '%U' "${orig_path}" 2>/dev/null || echo "root")"
    group_val="$(stat -c '%G' "${orig_path}" 2>/dev/null || echo "root")"

    if [[ -L "${orig_path}" ]]; then
        ftype="symlink"
        link_target="$(readlink "${orig_path}")"
        orig_sha="symlink"
        if ! cp -a --no-dereference "${orig_path}" "${dest_path}"; then
            log_error_tr "rollback.log" "M_0277" "${orig_path}"
            return 1
        fi
        local bak_target
        bak_target="$(readlink "${dest_path}" 2>/dev/null || true)"
        if [[ "${bak_target}" != "${link_target}" ]]; then
            rm -f "${dest_path}"
            log_error_tr "rollback.log" "M_0277" "${orig_path}"
            return 1
        fi
    elif [[ -f "${orig_path}" ]]; then
        ftype="file"
        orig_sha="$(sha256sum "${orig_path}" | awk '{print $1}')"
        if ! cp -a "${orig_path}" "${dest_path}"; then
            log_error_tr "rollback.log" "M_0277" "${orig_path}"
            return 1
        fi
        local bak_sha
        bak_sha="$(sha256sum "${dest_path}" 2>/dev/null | awk '{print $1}' || true)"
        if [[ -z "${bak_sha}" || "${bak_sha}" != "${orig_sha}" ]]; then
            rm -f "${dest_path}"
            log_error_tr "rollback.log" "M_0277" "${orig_path}"
            return 1
        fi
        if command -v getfacl >/dev/null 2>&1; then
            getfacl -p "${orig_path}" > "${dest_path}.acl" 2>/dev/null || rm -f "${dest_path}.acl"
        fi
    else
        return 0
    fi

    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
        "$(date -Is)" "${orig_path}" "${ftype}" "${mode_val}" "${owner_val}" "${group_val}" "${link_target}" "${orig_sha}" "fs/${rel_path}" \
        >> "${INITIAL_BACKUP_MANIFEST}"

    manifest_record "MODIFIED_FILE" "${component}" "${orig_path}" "initial-backup:fs/${rel_path}" "${orig_sha}"
    log_info_tr "rollback.log" "M_0278" "${orig_path}" "${orig_sha}"
    return 0
}

backup_file_before_modify() {
    local target_path="$1"
    local component="${2:-system}"

    if [[ -f "${INITIAL_BACKUP_SEAL}" ]]; then
        return 0
    fi
    if [[ ! -e "${target_path}" && ! -L "${target_path}" ]]; then
        return 0
    fi

    if [[ -d "${target_path}" && ! -L "${target_path}" ]]; then
        local entry
        while IFS= read -r -d '' entry; do
            backup_single_entry_before_modify "${entry}" "${component}" || return 1
        done < <(find "${target_path}" \( -type f -o -type l \) -print0 2>/dev/null)
        return 0
    fi

    backup_single_entry_before_modify "${target_path}" "${component}"
}

verify_backup_integrity() {
    local bdir="${1:-${INITIAL_BACKUP_DIR}}"
    local bmanifest="${bdir}/backup-manifest.tsv"
    if [[ ! -f "${bmanifest}" ]]; then
        return 1
    fi

    local checked=0
    local errors=0
    local ts orig_path ftype mode_val owner_val group_val link_target orig_sha rel_bak
    while IFS=$'\t' read -r ts orig_path ftype mode_val owner_val group_val link_target orig_sha rel_bak; do
        [[ -z "${ts}" || "${ts}" == \#* ]] && continue
        local full_bak="${bdir}/${rel_bak}"
        if [[ "${ftype}" == "file" ]]; then
            if [[ ! -f "${full_bak}" ]]; then
                log_error_tr "rollback.log" "M_0280" "${orig_path}" "${orig_sha}" "MISSING"
                errors=$((errors + 1))
                continue
            fi
            local cur_sha
            cur_sha="$(sha256sum "${full_bak}" | awk '{print $1}')"
            if [[ "${cur_sha}" != "${orig_sha}" ]]; then
                log_error_tr "rollback.log" "M_0280" "${orig_path}" "${orig_sha}" "${cur_sha}"
                errors=$((errors + 1))
                continue
            fi
            checked=$((checked + 1))
        elif [[ "${ftype}" == "symlink" ]]; then
            if [[ ! -L "${full_bak}" || "$(readlink "${full_bak}" 2>/dev/null || true)" != "${link_target}" ]]; then
                log_error_tr "rollback.log" "M_0280" "${orig_path}" "${link_target}" "SYMLINK_MISMATCH"
                errors=$((errors + 1))
                continue
            fi
            checked=$((checked + 1))
        fi
    done < "${bmanifest}"

    if [[ "${errors}" -ne 0 ]]; then
        return 1
    fi
    log_info_tr "rollback.log" "M_0281" "${bdir}" "${checked}"
    return 0
}

seal_initial_backup() {
    if [[ -f "${INITIAL_BACKUP_SEAL}" ]]; then
        return 0
    fi
    if [[ ! -f "${INITIAL_BACKUP_MANIFEST}" ]]; then
        return 0
    fi
    if ! verify_backup_integrity "${INITIAL_BACKUP_DIR}"; then
        log_error_tr "rollback.log" "M_0284"
        return 1
    fi
    local mf_sha
    mf_sha="$(sha256sum "${INITIAL_BACKUP_MANIFEST}" | awk '{print $1}')"
    cat > "${INITIAL_BACKUP_SEAL}" <<EOF
SEALED_AT=$(date -Is)
INSTALLER_VERSION=${INSTALLER_VERSION}
MANIFEST_SHA256=${mf_sha}
EOF
    chmod 0400 "${INITIAL_BACKUP_SEAL}"
    log_info_tr "rollback.log" "M_0279" "${INITIAL_BACKUP_DIR}"
}

record_postinstall_packages_and_accounts() {
    [[ -f "${INSTALL_MANIFEST_FILE}" ]] || init_install_manifest

    if [[ -f "${INITIAL_BACKUP_DIR}/preinstall-packages.list" ]]; then
        local pkg
        while IFS= read -r pkg; do
            [[ -n "${pkg}" ]] || continue
            local pkg_comp="packages"
            if [[ "${pkg}" == "caddy" ]]; then pkg_comp="caddy"; elif [[ "${pkg}" == "nginx" ]]; then pkg_comp="nginx"; fi
            manifest_record "PACKAGE" "${pkg_comp}" "${pkg}" "apt-installed" "-"
        done < <(comm -13 "${INITIAL_BACKUP_DIR}/preinstall-packages.list" <(dpkg-query -W -f='${Package}\n' 2>/dev/null | sort -u) 2>/dev/null || true)
    fi

    if [[ -f "${INITIAL_BACKUP_DIR}/preinstall-users.list" ]]; then
        local usr
        while IFS= read -r usr; do
            case "${usr}" in
                xray)    manifest_record "USER" "xray" "${usr}" "system-user" "-" ;;
                oxidns)  manifest_record "USER" "oxidns" "${usr}" "system-user" "-" ;;
                adguard) manifest_record "USER" "adguardhome" "${usr}" "system-user" "-" ;;
            esac
        done < <(comm -13 "${INITIAL_BACKUP_DIR}/preinstall-users.list" <(getent passwd | cut -d: -f1 | sort -u) 2>/dev/null || true)
    fi

    if [[ -f "${INITIAL_BACKUP_DIR}/preinstall-groups.list" ]]; then
        local grp
        while IFS= read -r grp; do
            case "${grp}" in
                xray)         manifest_record "GROUP" "xray" "${grp}" "system-group" "-" ;;
                oxidns)       manifest_record "GROUP" "oxidns" "${grp}" "system-group" "-" ;;
                adguard)      manifest_record "GROUP" "adguardhome" "${grp}" "system-group" "-" ;;
                ssl-smartdns) manifest_record "GROUP" "certificates" "${grp}" "system-group" "-" ;;
            esac
        done < <(comm -13 "${INITIAL_BACKUP_DIR}/preinstall-groups.list" <(getent group | cut -d: -f1 | sort -u) 2>/dev/null || true)
    fi
}

record_full_install_manifest() {
    init_install_manifest

    # Компоненты
    if [[ -f "${CADDY_CONF_FILE}" ]]; then manifest_record "COMPONENT" "caddy" "caddy" "installed" "-"; fi
    if [[ -f /etc/systemd/system/nginx.service.d/hardening.conf ]]; then manifest_record "COMPONENT" "nginx" "nginx" "installed" "-"; fi
    if [[ -x /usr/local/bin/xray ]]; then manifest_record "COMPONENT" "xray" "xray" "installed" "-"; fi
    if [[ -x /usr/local/bin/oxidns || -f /etc/oxidns/config.yaml ]]; then manifest_record "COMPONENT" "oxidns" "oxidns" "installed" "-"; fi
    if [[ -x /usr/local/bin/AdGuardHome || -f /etc/adguardhome/AdGuardHome.yaml ]]; then manifest_record "COMPONENT" "adguardhome" "adguardhome" "installed" "-"; fi
    if [[ -x /usr/local/bin/doh-ipset-watcher.sh || -x /usr/local/bin/dot-ipset-watcher.sh ]]; then manifest_record "COMPONENT" "ipset-watchers" "ipset-watchers" "installed" "-"; fi
    if [[ -x /usr/local/bin/smartdns-firewall-apply.sh ]]; then manifest_record "COMPONENT" "firewall" "firewall" "installed" "-"; fi
    manifest_record "COMPONENT" "systemd-timers" "systemd-timers" "installed" "-"
    if [[ -f "${CERT_DIR}/fullchain.pem" || -x /root/.acme.sh/acme.sh ]]; then manifest_record "COMPONENT" "certificates" "certificates" "installed" "-"; fi
    if [[ -d "${DNS_ASSETS_DIR}" ]]; then manifest_record "COMPONENT" "domain-rules" "domain-rules" "installed" "-"; fi
    if [[ -f "${WEB_ROOT}/index.html" ]]; then manifest_record "COMPONENT" "cover-site" "cover-site" "installed" "-"; fi
    manifest_record "COMPONENT" "installer-core" "installer-core" "installed" "-"

    # Caddy
    for f in "${CADDY_CONF_FILE}" /etc/systemd/system/caddy.service.d/hardening.conf \
             /usr/share/keyrings/caddy-stable-archive-keyring.gpg /etc/apt/sources.list.d/caddy-stable.list \
             /etc/apt/preferences.d/99caddy-official "${CADDY_DOH_AUTH_LOG}" "${CADDY_LOG_DIR}/access.log"; do
        if [[ -e "${f}" ]]; then manifest_record "FILE" "caddy" "${f}" "managed"; fi
    done

    # Xray
    for f in /usr/local/bin/xray /usr/local/bin/xray-safe-reload.sh "${XRAY_CONF_DIR}/00-base.json"; do
        if [[ -e "${f}" ]]; then manifest_record "FILE" "xray" "${f}" "managed"; fi
    done
    if [[ -L /etc/xray/conf.d/10-smartdns-routing.json ]]; then manifest_record "SYMLINK" "xray" "/etc/xray/conf.d/10-smartdns-routing.json" "target:${XRAY_ROUTING_JSON}"; fi
    for u in /etc/systemd/system/xray.service /etc/systemd/system/xray-reload.service; do
        if [[ -f "${u}" ]]; then manifest_record "UNIT" "xray" "${u}" "systemd-service"; fi
    done
    if [[ -f /etc/systemd/system/xray-reload.path ]]; then manifest_record "PATH_UNIT" "xray" "/etc/systemd/system/xray-reload.path" "systemd-path"; fi
    for d in /etc/xray "${XRAY_CONF_DIR}" "${XRAY_RULES_DIR}" /var/log/xray; do
        if [[ -d "${d}" ]]; then manifest_record "DIR" "xray" "${d}" "managed" "-"; fi
    done

    # OxiDNS
    for f in /usr/local/bin/oxidns /etc/oxidns/config.yaml; do
        if [[ -e "${f}" ]]; then manifest_record "FILE" "oxidns" "${f}" "managed"; fi
    done
    if [[ -f /etc/systemd/system/oxidns.service ]]; then manifest_record "UNIT" "oxidns" "/etc/systemd/system/oxidns.service" "systemd-service"; fi
    for d in /etc/oxidns /var/lib/oxidns; do
        if [[ -d "${d}" ]]; then manifest_record "DIR" "oxidns" "${d}" "managed" "-"; fi
    done

    # AdGuardHome
    for f in /usr/local/bin/AdGuardHome /etc/adguardhome/AdGuardHome.yaml; do
        if [[ -e "${f}" ]]; then manifest_record "FILE" "adguardhome" "${f}" "managed"; fi
    done
    if [[ -f /etc/systemd/system/adguardhome.service ]]; then manifest_record "UNIT" "adguardhome" "/etc/systemd/system/adguardhome.service" "systemd-service"; fi
    for d in /etc/adguardhome /var/lib/adguardhome; do
        if [[ -d "${d}" ]]; then manifest_record "DIR" "adguardhome" "${d}" "managed" "-"; fi
    done

    # Watchers
    for f in /usr/local/bin/doh-ipset-watcher.sh /usr/local/bin/dot-ipset-watcher.sh; do
        if [[ -e "${f}" ]]; then manifest_record "SCRIPT" "ipset-watchers" "${f}" "managed"; fi
    done
    for u in /etc/systemd/system/doh-ipset-watcher.service /etc/systemd/system/dot-ipset-watcher.service; do
        if [[ -f "${u}" ]]; then manifest_record "UNIT" "ipset-watchers" "${u}" "systemd-service"; fi
    done

    # Firewall & Sysctl
    for f in /usr/local/bin/smartdns-firewall-apply.sh /etc/sysctl.d/90-smartdns-keepalive.conf; do
        if [[ -e "${f}" ]]; then manifest_record "FILE" "firewall" "${f}" "managed"; fi
    done
    if [[ -f /etc/systemd/system/smartdns-firewall.service ]]; then manifest_record "UNIT" "firewall" "/etc/systemd/system/smartdns-firewall.service" "systemd-service"; fi
    for ch in "ipv4:nat:SMARTDNS_PREROUTING" "ipv4:filter:SMARTDNS_INPUT" "ipv4:filter:SMARTDNS_OUTPUT" \
              "ipv6:nat:SMARTDNS6_PREROUTING" "ipv6:filter:SMARTDNS6_INPUT" "ipv6:filter:SMARTDNS6_OUTPUT"; do
        manifest_record "FIREWALL_CHAIN" "firewall" "${ch}" "iptables-chain" "-"
    done
    for iset in smartdns_clients smartdns_clients6 dot_clients dot_clients6; do
        manifest_record "IPSET" "firewall" "${iset}" "ipset-table" "-"
    done
    for u_port in "80/tcp" "443/tcp" "853/tcp"; do
        manifest_record "UFW_RULE" "firewall" "${u_port}" "allow" "-"
    done

    # Domain Rules & Timers
    for f in /usr/local/bin/update-geosite.sh /usr/local/bin/update-geohide-domains.sh \
             "${XRAY_ROUTING_JSON}" "${ROUTING_VARS_FILE}" "${GEOHIDE_LIST_FILE}" \
             "${GEOHIDE_HOSTS_FILE}" "${AGH_RULES_FILE}" "${DNS_ASSETS_DIR}/geosite.dat" \
             "${DOMAIN_GROUPS_MAP_FILE}"; do
        if [[ -e "${f}" ]]; then manifest_record "FILE" "domain-rules" "${f}" "managed"; fi
    done
    for f in "${CUSTOM_ALLOW_FILE}" "${CUSTOM_DENY_FILE}"; do
        if [[ -e "${f}" ]]; then manifest_record "USER_DATA" "domain-rules" "${f}" "custom-rules"; fi
    done
    if [[ -d "${DNS_ASSETS_DIR}" ]]; then manifest_record "DIR" "domain-rules" "${DNS_ASSETS_DIR}" "managed" "-"; fi
    for u in /etc/systemd/system/geosite-update.service /etc/systemd/system/geohide-update.service; do
        if [[ -f "${u}" ]]; then manifest_record "UNIT" "systemd-timers" "${u}" "systemd-service"; fi
    done
    for t in /etc/systemd/system/geosite-update.timer /etc/systemd/system/geohide-update.timer; do
        if [[ -f "${t}" ]]; then manifest_record "TIMER" "systemd-timers" "${t}" "systemd-timer"; fi
    done

    # Certificates
    if is_hostname_profile; then
        for f in /usr/local/bin/verify-hostname-tls-keys.sh /usr/local/bin/smartdns-hostname-cert-deploy.sh /etc/letsencrypt/renewal-hooks/deploy/smartdns-hostname.sh; do
            if [[ -e "${f}" ]]; then manifest_record "SCRIPT" "certificates" "${f}" "managed"; fi
        done
        for f in "${CERT_DIR}/fullchain.pem" "${CERT_DIR}/privkey.pem"; do
            if [[ -e "${f}" ]]; then manifest_record "CERT" "certificates" "${f}" "tls-material"; fi
        done
        if [[ -d "${CERT_DIR}" ]]; then manifest_record "DIR" "certificates" "${CERT_DIR}" "managed" "-"; fi
    else
        for f in /usr/local/bin/verify-tls-keys.sh /usr/local/bin/smartdns-cert-deploy.sh /usr/local/bin/smartdns-cert-renew.sh; do
            if [[ -e "${f}" ]]; then manifest_record "SCRIPT" "certificates" "${f}" "managed"; fi
        done
        for f in "${CERT_DIR}/fullchain.pem" "${CERT_DIR}/privkey.pem"; do
            if [[ -e "${f}" ]]; then manifest_record "CERT" "certificates" "${f}" "tls-material"; fi
        done
        if [[ -f /etc/systemd/system/smartdns-cert-renew.service ]]; then manifest_record "UNIT" "certificates" "/etc/systemd/system/smartdns-cert-renew.service" "systemd-service"; fi
        if [[ -f /etc/systemd/system/smartdns-cert-renew.timer ]]; then manifest_record "TIMER" "certificates" "/etc/systemd/system/smartdns-cert-renew.timer" "systemd-timer"; fi
        if [[ -d "${CERT_DIR}" ]]; then manifest_record "DIR" "certificates" "${CERT_DIR}" "managed" "-"; fi
    fi

    # Cover Site
    for f in "${WEB_ROOT}/index.html" "${WEB_ROOT}/404.html" "${WEB_ROOT}/favicon.svg" \
             "${WEB_ROOT}/robots.txt" "${WEB_ROOT}/sitemap.xml" \
             "${WEB_ROOT}/assets/style.css" "${WEB_ROOT}/assets/app.js"; do
        if [[ -e "${f}" ]]; then manifest_record "FILE" "cover-site" "${f}" "managed"; fi
    done
    if [[ -d "${WEB_ROOT}" ]]; then manifest_record "DIR" "cover-site" "${WEB_ROOT}" "managed" "-"; fi

    # Installer Core State
    for f in "${SETTINGS_FILE}" "${VERSIONS_FILE}" "${SECRETS_FILE}" "${IPSET_SAVE_FILE}" \
             "${STATE_DIR}/geohide-stats.env" "${STATE_DIR}/cover-site.sha256" \
             "${STATE_DIR}/10-smartdns-routing.json.lastgood" "${STATE_DIR}/latest_backup"; do
        if [[ -e "${f}" ]]; then manifest_record "FILE" "installer-core" "${f}" "state"; fi
    done
    manifest_record "DIR" "installer-core" "${STATE_DIR}" "state-dir" "-"
    manifest_record "DIR" "installer-core" "${LOG_DIR}" "log-dir" "-"

    log_info_tr "installation.log" "M_0283" "${INSTALL_MANIFEST_FILE}"
    if [[ -f "${WEB_AUTH_SNIPPET_FILE}" ]]; then manifest_record "CONFIG" "caddy" "${WEB_AUTH_SNIPPET_FILE}" "managed"; fi
    if [[ -f /etc/logrotate.d/smartdns-stealth ]]; then manifest_record "FILE" "installer-core" "/etc/logrotate.d/smartdns-stealth" "managed"; fi
}

create_system_backup() {
    CURRENT_BACKUP_DIR="${BACKUP_ROOT}/backup-${TIMESTAMP}"
    mkdir -p "${CURRENT_BACKUP_DIR}"
    chmod 0700 "${CURRENT_BACKUP_DIR}"
    install -d -m 0755 "${CURRENT_BACKUP_DIR}/fs"
    log_info_tr "rollback.log" "M_0083" "${CURRENT_BACKUP_DIR}"

    for path in /etc/caddy /etc/nginx /etc/xray /etc/oxidns /etc/adguardhome /etc/ufw \
        /etc/sysctl.d/90-smartdns-keepalive.conf /etc/logrotate.d/smartdns-stealth \
        /etc/systemd/system/caddy.service.d /etc/systemd/system/nginx.service.d \
        /etc/letsencrypt/renewal-hooks/deploy/smartdns-hostname.sh \
        /usr/local/bin/doh-ipset-watcher.sh /usr/local/bin/dot-ipset-watcher.sh \
        /usr/local/bin/smartdns-firewall-apply.sh /usr/local/bin/smartdns-cert-deploy.sh \
        /usr/local/bin/smartdns-hostname-cert-deploy.sh \
        "${CERT_DIR}" "${STATE_DIR}/settings" "${DNS_ASSETS_DIR}" "${IPSET_SAVE_FILE}"; do
        if [[ -e "${path}" ]]; then
            local rel_path="${path#/}"
            local parent_dir
            parent_dir="${CURRENT_BACKUP_DIR}/fs/$(dirname "${rel_path}")"
            mkdir -p "${parent_dir}"
            chmod 0755 "${CURRENT_BACKUP_DIR}/fs" "${CURRENT_BACKUP_DIR}/fs/etc" "${CURRENT_BACKUP_DIR}/fs/var" "${CURRENT_BACKUP_DIR}/fs/var/lib" 2>/dev/null || true
            cp -a "${path}" "${CURRENT_BACKUP_DIR}/fs/${rel_path}"
        fi
    done

    mkdir -p "${CURRENT_BACKUP_DIR}/systemd"
    for unit in xray.service xray-reload.path xray-reload.service oxidns.service adguardhome.service \
                doh-ipset-watcher.service dot-ipset-watcher.service geohide-update.service geohide-update.timer \
                geosite-update.service geosite-update.timer smartdns-firewall.service smartdns-cert-renew.service smartdns-cert-renew.timer; do
        if [[ -f "/etc/systemd/system/${unit}" ]]; then
            cp -a "/etc/systemd/system/${unit}" "${CURRENT_BACKUP_DIR}/systemd/"
        fi
    done

    if command -v iptables-save >/dev/null 2>&1; then
        iptables-save > "${CURRENT_BACKUP_DIR}/iptables.v4" 2>/dev/null || true
    fi
    if command -v ip6tables-save >/dev/null 2>&1; then
        ip6tables-save > "${CURRENT_BACKUP_DIR}/iptables.v6" 2>/dev/null || true
    fi
    if command -v ipset >/dev/null 2>&1; then
        ipset save > "${CURRENT_BACKUP_DIR}/ipset.rules" 2>/dev/null || true
    fi

    local active_ws="caddy"
    if systemctl is-active --quiet nginx.service 2>/dev/null && ! systemctl is-active --quiet caddy.service 2>/dev/null; then
        active_ws="nginx"
    elif [[ ! -f "${CADDY_CONF_FILE}" && -f /etc/nginx/nginx.conf ]]; then
        active_ws="nginx"
    fi
    printf '%s
' "${active_ws}" > "${CURRENT_BACKUP_DIR}/web_server.meta"
    chmod 0600 "${CURRENT_BACKUP_DIR}/web_server.meta"

    (
        cd "${CURRENT_BACKUP_DIR}" && find fs systemd web_server.meta -type f -print0 2>/dev/null | xargs -0 -r sha256sum > "${CURRENT_BACKUP_DIR}/checksums.sha256"
    ) || true
    chmod 0600 "${CURRENT_BACKUP_DIR}/checksums.sha256" 2>/dev/null || true

    printf '%s\n' "${CURRENT_BACKUP_DIR}" > "${STATE_DIR}/latest_backup"
    log_info_tr "rollback.log" "M_0084" "${CURRENT_BACKUP_DIR}"
}

validate_install_manifest_file() {
    [[ -f "${INSTALL_MANIFEST_FILE}" ]] || return 1
    grep -q '^# FORMAT=v1$' "${INSTALL_MANIFEST_FILE}" 2>/dev/null || return 1
    awk -F'\t' '!/^#/ && NF != 5 { bad=1 } END { exit bad }' "${INSTALL_MANIFEST_FILE}" 2>/dev/null || return 1
    return 0
}

manifest_has_component() {
    local cid="$1"
    [[ "${UNINSTALL_LEGACY_MODE}" -eq 0 && -f "${INSTALL_MANIFEST_FILE}" ]] || return 1
    awk -F'\t' -v c="${cid}" '!/^#/ && $1 == "COMPONENT" && $2 == c { found=1 } END { exit !found }' "${INSTALL_MANIFEST_FILE}"
}

manifest_get_file_sha() {
    local target_path="$1"
    [[ "${UNINSTALL_LEGACY_MODE}" -eq 0 && -f "${INSTALL_MANIFEST_FILE}" ]] || return 1
    awk -F'\t' -v p="${target_path}" '!/^#/ && ($1 == "FILE" || $1 == "SCRIPT" || $1 == "CERT" || $1 == "UNIT" || $1 == "TIMER" || $1 == "PATH_UNIT") && $3 == p { sha=$5 } END { if (sha != "") print sha }' "${INSTALL_MANIFEST_FILE}"
}

manifest_has_account() {
    local acc_type="$1"
    local acc_name="$2"
    [[ "${UNINSTALL_LEGACY_MODE}" -eq 0 && -f "${INSTALL_MANIFEST_FILE}" ]] || return 1
    awk -F'\t' -v t="${acc_type}" -v n="${acc_name}" '!/^#/ && $1 == t && $3 == n { found=1 } END { exit !found }' "${INSTALL_MANIFEST_FILE}"
}

manifest_remove_component_entries() {
    local cid="$1"
    [[ -f "${INSTALL_MANIFEST_FILE}" ]] || return 0
    local tmp_mf="${INSTALL_MANIFEST_FILE}.tmp"
    awk -F'\t' -v c="${cid}" '/^#/ { print; next } $2 == c { next } { print }' "${INSTALL_MANIFEST_FILE}" > "${tmp_mf}"
    chmod 0600 "${tmp_mf}"
    mv -f "${tmp_mf}" "${INSTALL_MANIFEST_FILE}"
}

initial_backup_lookup() {
    local target_path="$1"
    [[ -f "${INITIAL_BACKUP_MANIFEST}" ]] || return 1
    awk -F'\t' -v p="${target_path}" '!/^#/ && $2 == p { print $3 "\t" $4 "\t" $5 "\t" $6 "\t" $7 "\t" $8 "\t" $9; exit }' "${INITIAL_BACKUP_MANIFEST}"
}
