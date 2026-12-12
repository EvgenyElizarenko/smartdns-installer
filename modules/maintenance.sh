#!/usr/bin/env bash
# SMARTDNS_MODULE_NAME=maintenance
# SMARTDNS_MODULE_API=1
# SMARTDNS_MODULE_VERSION=5.0.0-stealth
# Install/update/test/status orchestrators, wizards and maintenance workflows

configure_dns_engine() {
    if [[ "${DNS_ENGINE}" == "oxidns" ]]; then
        if ! declare -F configure_oxidns_engine >/dev/null 2>&1; then
            smartdns_load_modules "modules/dns_oxidns.sh" || return 1
        fi
        configure_oxidns_engine
    else
        if ! declare -F configure_adguardhome_engine >/dev/null 2>&1; then
            smartdns_load_modules "modules/dns_adguardhome.sh" || return 1
        fi
        configure_adguardhome_engine
    fi
}

write_dns_engine_systemd_unit() {
    if [[ "${DNS_ENGINE}" == "oxidns" ]]; then
        if ! declare -F write_oxidns_systemd_unit >/dev/null 2>&1; then
            smartdns_load_modules "modules/dns_oxidns.sh" || return 1
        fi
        write_oxidns_systemd_unit
    else
        if ! declare -F write_adguardhome_systemd_unit >/dev/null 2>&1; then
            smartdns_load_modules "modules/dns_adguardhome.sh" || return 1
        fi
        write_adguardhome_systemd_unit
    fi
}

run_noninteractive_hostname_wizard() {
    if [[ -z "${DNS_ENGINE:-}" ]]; then
        if [[ "${CPU_ARCH}" == "x86_64" ]]; then
            DNS_ENGINE="oxidns"
        else
            DNS_ENGINE="adguardhome"
        fi
    fi
    if [[ "${DNS_ENGINE}" == "oxidns" && "${CPU_ARCH}" != "x86_64" ]]; then
        log_error_tr "installation.log" "M_0041" "${CPU_ARCH}"
        return 1
    fi
    if [[ "${DNS_ENGINE}" == "adguardhome" ]]; then
        DNS_USER="adguard"
    else
        DNS_ENGINE="oxidns"
        DNS_USER="oxidns"
    fi

    ROOT_DOMAIN="${PROVIDER_HOSTNAME}"
    DOH_HOST="${ROOT_DOMAIN}"
    DOT_HOST="${ROOT_DOMAIN}"
    CF_API_TOKEN=""
    ACME_EMAIL=""

    if [[ -z "${DOH_PATH:-}" ]]; then
        DOH_PATH="$(generate_random_alnum 52)"
    elif [[ "${#DOH_PATH}" -lt 48 || ! "${DOH_PATH}" =~ ^[A-Za-z0-9]+$ ]]; then
        printf_err_tr "M_0051"
        return 1
    fi

    DOT_WHITELIST_ENABLED="true"
    DOT_WHITELIST_MODE="shared"
    SELECTED_DOMAIN_GROUPS="${SELECTED_DOMAIN_GROUPS:-ALL}"
    EXCLUDE_GOOGLE_SYS="${EXCLUDE_GOOGLE_SYS:-N}"
    INCLUDE_XBOX_IPIFY="${INCLUDE_XBOX_IPIFY:-N}"
    return 0
}

run_interactive_wizard() {
    local existing_dot_wl=""
    local existing_dot_mode="shared"
    if [[ -f "${SETTINGS_FILE}" ]]; then
        existing_dot_wl="$(awk -F'"' '/^DOT_WHITELIST_ENABLED=/ {print $2}' "${SETTINGS_FILE}" 2>/dev/null || true)"
        existing_dot_mode="$(awk -F'"' '/^DOT_WHITELIST_MODE=/ {print $2}' "${SETTINGS_FILE}" 2>/dev/null || echo "shared")"
    fi

    printf '\n==============================================================================\n'
    printf_tr "M_0032"
    printf '==============================================================================\n\n'

    printf_tr "M_0033"
    printf '+------------------------+-------------------------------+-------------------------------+\n'
    printf_tr "M_0034"
    printf '+------------------------+-------------------------------+-------------------------------+\n'
    printf_tr "M_0035"
    printf_tr "M_0036"
    printf_tr "M_0037"
    printf_tr "M_0038"
    printf_tr "M_0039"
    printf '+------------------------+-------------------------------+-------------------------------+\n\n'

    while true; do
        read_tr "M_0040" engine_choice
        engine_choice="${engine_choice:-1}"
        if [[ "${engine_choice}" == "1" ]]; then
            if [[ "${CPU_ARCH}" != "x86_64" ]]; then
                printf_tr "M_0041" "${CPU_ARCH}"
                continue
            fi
            DNS_ENGINE="oxidns"
            DNS_USER="oxidns"
            break
        elif [[ "${engine_choice}" == "2" ]]; then
            DNS_ENGINE="adguardhome"
            DNS_USER="adguard"
            break
        else
            printf_tr "M_0042"
        fi
    done

    if is_hostname_profile; then
        ROOT_DOMAIN="${PROVIDER_HOSTNAME}"
        DOH_HOST="${ROOT_DOMAIN}"
        DOT_HOST="${ROOT_DOMAIN}"
        CF_API_TOKEN=""
        ACME_EMAIL=""
        printf_tr "HN_00" "${ROOT_DOMAIN}"
        printf_tr "HN_01"
    else
        while true; do
            read_tr "M_0043" ROOT_DOMAIN
            ROOT_DOMAIN="${ROOT_DOMAIN,,}"
            if validate_domain_syntax "${ROOT_DOMAIN}"; then
                break
            fi
            printf_tr "M_0044"
        done

        DOH_HOST="${ROOT_DOMAIN}"
        printf_tr "M_0045" "${DOH_HOST}"

        local default_dot_prefix
        default_dot_prefix="$(generate_random_lower 10)"
        while true; do
            read_tr "M_0046" DOT_HOST "${default_dot_prefix}" "${ROOT_DOMAIN}"
            DOT_HOST="${DOT_HOST:-${default_dot_prefix}.${ROOT_DOMAIN}}"
            DOT_HOST="${DOT_HOST,,}"
            if validate_domain_syntax "${DOT_HOST}" && [[ "${DOT_HOST}" == *".${ROOT_DOMAIN}" ]] && [[ "${DOT_HOST}" != "${ROOT_DOMAIN}" ]]; then
                break
            fi
            printf_tr "M_0047" "${ROOT_DOMAIN}"
        done
    fi

    printf_tr "M_0048"
    read_tr "M_0049" auto_doh
    auto_doh="${auto_doh:-Y}"
    if [[ "${auto_doh}" =~ ^[Yy]$ ]]; then
        DOH_PATH="$(generate_random_alnum 52)"
    else
        while true; do
            read -r -s -p "$(tr_msg M_0050)" DOH_PATH
            printf '\n'
            if [[ "${#DOH_PATH}" -ge 48 && "${DOH_PATH}" =~ ^[A-Za-z0-9]+$ ]]; then
                break
            fi
            printf_tr "M_0051"
        done
    fi

    if is_hostname_profile; then
        # The DoT SNI equals the public provider hostname, so require IP authorization.
        DOT_WHITELIST_ENABLED="true"
        DOT_WHITELIST_MODE="shared"
        printf_tr "HN_02"
        printf_tr "HN_03"
    else
        printf_tr "M_0052"
        if [[ -n "${existing_dot_wl}" ]]; then
            printf_tr "M_0053" "${existing_dot_wl}" "${existing_dot_mode}"
        fi
        local dot_wl_prompt
        dot_wl_prompt="$(tr_msg "M_0054")"
        read -r -p "${dot_wl_prompt}" dot_wl_choice
        if [[ -z "${dot_wl_choice}" && -n "${existing_dot_wl}" ]]; then
            read_tr "M_0055" keep_existing_wl "${existing_dot_wl}"
            if [[ "${keep_existing_wl:-Y}" =~ ^[Yy]$ ]]; then
                DOT_WHITELIST_ENABLED="${existing_dot_wl}"
                DOT_WHITELIST_MODE="${existing_dot_mode:-shared}"
            else
                DOT_WHITELIST_ENABLED="false"
                DOT_WHITELIST_MODE="shared"
            fi
        elif [[ "${dot_wl_choice:-N}" =~ ^[Yy]$ ]]; then
            DOT_WHITELIST_ENABLED="true"
        else
            DOT_WHITELIST_ENABLED="false"
        fi

        if [[ "${DOT_WHITELIST_ENABLED}" == "true" ]]; then
            printf_tr "M_0056"
            printf_tr "M_0057"
            printf_tr "M_0058"
            read_tr "M_0059" wl_mode_choice
            if [[ "${wl_mode_choice:-1}" == "2" ]]; then
                DOT_WHITELIST_MODE="separate"
            else
                DOT_WHITELIST_MODE="shared"
            fi
        else
            DOT_WHITELIST_MODE="${existing_dot_mode:-shared}"
        fi
    fi

    local existing_groups=""
    if [[ -f "${SETTINGS_FILE}" ]]; then
        existing_groups="$(awk -F'"' '/^SELECTED_DOMAIN_GROUPS=/ {print $2}' "${SETTINGS_FILE}" 2>/dev/null || true)"
    fi
    if ! prompt_domain_groups_selection "${existing_groups}"; then
        exit 0
    fi
    prompt_custom_domains_import
    cleanup_domain_index_tmp

    if is_hostname_profile; then
        CF_API_TOKEN=""
        ACME_EMAIL=""
    else
        local saved_cf_token=""
        if [[ -f "${SECRETS_FILE}" ]]; then
            saved_cf_token="$(awk -F'"' '/^CF_API_TOKEN=/ {print $2}' "${SECRETS_FILE}" 2>/dev/null || true)"
        fi

        while true; do
            if [[ -n "${saved_cf_token}" && "${saved_cf_token}" != "REUSE_EXISTING_CERT_TOKEN" ]]; then
                read -r -s -p "$(tr_msg M_0068)" CF_API_TOKEN
                printf '\n'
                CF_API_TOKEN="${CF_API_TOKEN:-${saved_cf_token}}"
                break
            else
                read -r -s -p "Введите Cloudflare API Token (с правами Zone:DNS:Edit для синхронизации DNS и выпуска сертификата ${ROOT_DOMAIN}): " CF_API_TOKEN
                printf '\n'
                if [[ -n "${CF_API_TOKEN}" && "${#CF_API_TOKEN}" -ge 20 ]]; then
                    break
                fi
                printf_tr "M_0069"
            fi
        done

        read_tr "M_0070" ACME_EMAIL "${ROOT_DOMAIN}"
        ACME_EMAIL="${ACME_EMAIL:-admin@${ROOT_DOMAIN}}"
    fi

    printf '\n==============================================================================\n'
    printf_tr "M_0071"
    printf '==============================================================================\n'
    printf_tr "M_0072" "${DNS_ENGINE}" "${DNS_USER}"
    printf_tr "M_0073" "${ROOT_DOMAIN}"
    printf_tr "M_0074" "${DOT_HOST}"
    printf_tr "M_0075" "${#DOH_PATH}"
    printf_tr "M_0076" "${DOT_WHITELIST_ENABLED}" "${DOT_WHITELIST_MODE}"
    printf_tr "M_0360" "${SELECTED_DOMAIN_GROUPS}"
    printf_tr "M_0361" "${PENDING_CUSTOM_DOMAINS_COUNT}"
    printf 'EXCLUDE_GOOGLE_SYS         : %s\n' "${EXCLUDE_GOOGLE_SYS}"
    printf 'INCLUDE_XBOX_IPIFY         : %s\n' "${INCLUDE_XBOX_IPIFY}"
    printf_tr "M_0077"
    printf_tr "M_0078"
    printf_tr "M_0079" "${IPTABLES_BACKEND}"
    if [[ "${DOCKER_PRESENT}" -eq 1 ]]; then
        printf_tr "M_0080"
    fi
    printf '==============================================================================\n'

    read_tr "M_0081" confirm_install
    if [[ ! "${confirm_install:-N}" =~ ^[Yy]$ ]]; then
        rm -f "${PENDING_CUSTOM_DOMAINS_FILE:-}" 2>/dev/null || true
        printf_tr "M_0082"
        exit 0
    fi
}

install_systemd_units() {
    log_info_tr "installation.log" "M_0146"

    cat > /etc/systemd/system/smartdns-firewall.service <<'EOF'
[Unit]
Description=SmartDNS ipset and Netfilter Rules Manager
After=network-online.target ufw.service
Wants=network-online.target

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/usr/local/bin/smartdns-firewall-apply.sh
ExecStop=/bin/sh -c 'ipset save > /var/lib/oxidns-installer/ipset-whitelist.save'

[Install]
WantedBy=multi-user.target
EOF

    write_dns_engine_systemd_unit

    cat > /etc/systemd/system/xray.service <<'EOF'
[Unit]
Description=Xray Transparent SNI Proxy Service
After=network-online.target smartdns-firewall.service
Wants=network-online.target
StartLimitIntervalSec=120
StartLimitBurst=5

[Service]
Type=simple
User=xray
Group=xray
ExecStartPre=/usr/local/bin/xray run -test -confdir /etc/xray/conf.d
ExecStart=/usr/local/bin/xray run -confdir /etc/xray/conf.d
Restart=on-failure
RestartSec=3s
TimeoutStartSec=60s
TimeoutStopSec=15s

AmbientCapabilities=CAP_NET_BIND_SERVICE
CapabilityBoundingSet=CAP_NET_BIND_SERVICE
NoNewPrivileges=true
PrivateTmp=true
ProtectSystem=strict
ProtectHome=true
ProtectKernelTunables=true
ProtectKernelModules=true
ProtectControlGroups=true
RestrictSUIDSGID=true
LockPersonality=true
ReadWritePaths=/var/log/xray
ReadOnlyPaths=/etc/xray/conf.d /etc/xray/rules.d

[Install]
WantedBy=multi-user.target
EOF

    cat > /usr/local/bin/xray-safe-reload.sh <<'EOF'
#!/usr/bin/env bash
set -Eeuo pipefail

exec 9>/run/lock/xray-safe-reload.lock
if ! flock -n 9; then
    exit 0
fi

LOG_FILE="/var/log/oxidns-installer/xray.log"
BACKUP_GOOD="/var/lib/oxidns-installer/10-smartdns-routing.json.lastgood"
TARGET_JSON="/etc/xray/rules.d/10-smartdns-routing.json"

if /usr/local/bin/xray run -test -confdir /etc/xray/conf.d >> "${LOG_FILE}" 2>&1; then
    cp -a "${TARGET_JSON}" "${BACKUP_GOOD}"
    systemctl restart xray
    printf '[%s] [XRAY-RELOAD] Проверка пройдена, Xray успешно перезагружен.\n' "$(date -Is)" >> "${LOG_FILE}"
else
    printf '[%s] [XRAY-RELOAD] ОШИБКА проверки конфигурации! Восстановление предыдущего рабочего JSON.\n' "$(date -Is)" >> "${LOG_FILE}"
    if [[ -f "${BACKUP_GOOD}" ]]; then
        cp -a "${BACKUP_GOOD}" "${TARGET_JSON}"
    fi
    exit 1
fi
EOF
    chmod 0755 /usr/local/bin/xray-safe-reload.sh

    cat > /etc/systemd/system/xray-reload.path <<'EOF'
[Unit]
Description=Monitor /etc/xray/rules.d/10-smartdns-routing.json for changes

[Path]
PathChanged=/etc/xray/rules.d/10-smartdns-routing.json
Unit=xray-reload.service

[Install]
WantedBy=multi-user.target
EOF

    cat > /etc/systemd/system/xray-reload.service <<'EOF'
[Unit]
Description=Validated Xray Configuration Reload Service
After=xray.service

[Service]
Type=oneshot
ExecStart=/usr/local/bin/xray-safe-reload.sh
EOF

    caddy_install_systemd_hardening

    cat > /etc/systemd/system/doh-ipset-watcher.service <<'EOF'
[Unit]
Description=SmartDNS DoH Authorization ipset Watcher
After=caddy.service smartdns-firewall.service
Requires=smartdns-firewall.service
StartLimitIntervalSec=120
StartLimitBurst=5

[Service]
Type=simple
ExecStart=/usr/local/bin/doh-ipset-watcher.sh
Restart=on-failure
RestartSec=3s
NoNewPrivileges=true
PrivateTmp=true
ProtectHome=true
ProtectKernelTunables=true
ProtectKernelModules=true

[Install]
WantedBy=multi-user.target
EOF

    cat > /etc/systemd/system/dot-ipset-watcher.service <<'EOF'
[Unit]
Description=SmartDNS DoT Authorization ipset Watcher
After=xray.service caddy.service smartdns-firewall.service
Requires=smartdns-firewall.service
StartLimitIntervalSec=120
StartLimitBurst=5

[Service]
Type=simple
ExecStart=/usr/local/bin/dot-ipset-watcher.sh
Restart=on-failure
RestartSec=3s
NoNewPrivileges=true
PrivateTmp=true
ProtectHome=true
ProtectKernelTunables=true
ProtectKernelModules=true

[Install]
WantedBy=multi-user.target
EOF

    cat > /etc/systemd/system/geosite-update.service <<'EOF'
[Unit]
Description=Update geosite.dat for SmartDNS
After=network-online.target
Wants=network-online.target

[Service]
Type=oneshot
ExecStart=/usr/local/bin/update-geosite.sh
EOF

    cat > /etc/systemd/system/geosite-update.timer <<'EOF'
[Unit]
Description=Daily geosite.dat update at 04:00 Europe/Moscow

[Timer]
OnCalendar=*-*-* 04:00:00 Europe/Moscow
Persistent=true

[Install]
WantedBy=timers.target
EOF

    cat > /etc/systemd/system/geohide-update.service <<'EOF'
[Unit]
Description=Update GeoHideDNS domains and Xray routing rules
After=network-online.target
Wants=network-online.target

[Service]
Type=oneshot
ExecStart=/usr/local/bin/update-geohide-domains.sh
EOF

    cat > /etc/systemd/system/geohide-update.timer <<'EOF'
[Unit]
Description=Daily GeoHideDNS update at 04:05 Europe/Moscow

[Timer]
OnCalendar=*-*-* 04:05:00 Europe/Moscow
Persistent=true

[Install]
WantedBy=timers.target
EOF

    if [[ "${CONTAINER_MODE:-0}" == "1" ]]; then
        # Container itself provides mount/PID/net isolation; strip nested mount-ns hardening
        # so services run reliably without granting CAP_SYS_ADMIN to the nspawn container.
        local ufile
        for ufile in /etc/systemd/system/oxidns.service /etc/systemd/system/adguardhome.service                      /etc/systemd/system/xray.service /etc/systemd/system/caddy.service.d/hardening.conf                      /etc/systemd/system/doh-ipset-watcher.service /etc/systemd/system/dot-ipset-watcher.service                      /etc/systemd/system/smartdns-cert-renew.service; do
            if [[ -f "${ufile}" ]]; then
                sed -i -E '/^(PrivateTmp|ProtectSystem|ProtectHome|ProtectKernelTunables|ProtectKernelModules|ProtectControlGroups|ReadWritePaths|ReadOnlyPaths)=/d' "${ufile}"
            fi
        done
    fi

    systemctl daemon-reload
    systemctl enable smartdns-firewall.service "${DNS_ENGINE}.service" xray.service \
        xray-reload.path caddy.service doh-ipset-watcher.service dot-ipset-watcher.service \
        geosite-update.timer geohide-update.timer
    if ! is_hostname_profile && [[ -f /etc/systemd/system/smartdns-cert-renew.timer ]]; then
        systemctl enable smartdns-cert-renew.timer
    fi

    systemctl restart smartdns-firewall.service
    systemctl restart "${DNS_ENGINE}.service"
    wait_for_dns_backend_ready "${DNS_ENGINE}" || true
    systemctl restart caddy.service
    systemctl restart xray.service
    systemctl start xray-reload.path
    systemctl restart doh-ipset-watcher.service dot-ipset-watcher.service
    systemctl start geosite-update.timer geohide-update.timer
    if ! is_hostname_profile && [[ -f /etc/systemd/system/smartdns-cert-renew.timer ]]; then
        systemctl start smartdns-cert-renew.timer
    fi
}

run_install() {
    detect_environment
    prompt_install_profile_choice
    if is_hostname_profile; then
        initialize_hostname_profile || exit 1
    fi
    validate_os_and_resources
    if is_hostname_profile; then
        assert_fresh_install_target || exit 1
        run_hostname_check || exit 1
    fi

    init_logging
    if [[ "${CONTAINER_MODE:-0}" != "1" ]]; then
        smartdns_load_modules "modules/init_server.sh" || return 1
        init_reboot_lock "enforce"
        if [[ -t 0 && "${SKIP_INITIAL_SETUP_IN_INSTALL:-0}" -ne 1 ]]; then
            run_initial_server_setup "install"
        fi
    fi

    if is_hostname_profile && [[ ! -t 0 ]]; then
        run_noninteractive_hostname_wizard
    else
        run_interactive_wizard
    fi

    init_logging
    log_info_tr "installation.log" "M_0270" "${INSTALLER_VERSION}"

    init_initial_backup_store
    init_install_manifest
    create_system_backup
    TRANSACTION_ACTIVE=1
    setup_users_and_dirs

    apply_pending_custom_domains
    save_persistent_settings
    install_system_packages
    install_caddy_package
    install_xray_binary
    if [[ "${DNS_ENGINE}" == "oxidns" ]]; then
        smartdns_load_modules "modules/dns_oxidns.sh" || return 1
        install_oxidns_binary
    else
        smartdns_load_modules "modules/dns_adguardhome.sh" || return 1
        install_adguardhome_binary
    fi
    record_installed_versions

    if is_hostname_profile; then
        verify_provider_hostname_dns "${SERVER_IPV4}" "${SERVER_IPV6:-}"
        deploy_existing_hostname_certificate
    else
        log_info_tr "installation.log" "M_0271" "${ROOT_DOMAIN}"
        if ! sync_cloudflare_dns_records "${SERVER_IPV4}" "${SERVER_IPV6:-}"; then
            log_warn_tr "installation.log" "M_0272"
        fi

        issue_wildcard_certificate
    fi
    install_domain_update_scripts
    configure_xray_base
    log_info_tr "installation.log" "M_0374"
    /usr/local/bin/update-geosite.sh
    log_info_tr "installation.log" "M_0375"
    /usr/local/bin/update-geohide-domains.sh
    configure_dns_engine

    generate_procedural_cover_site "${WEB_ROOT}" "1"
    configure_caddy
    install_ipset_watchers
    configure_firewall_and_sysctl
    install_systemd_units

    verify_dns_backend_isolated
    run_test_suite
    if [[ "${CONTAINER_MODE:-0}" != "1" ]]; then
        unlock_reboot_after_smartdns "1" || true
    fi
    record_postinstall_packages_and_accounts
    record_full_install_manifest
    seal_initial_backup
    TRANSACTION_ACTIVE=0
    generate_installation_report
    if [[ "${CONTAINER_MODE:-0}" != "1" ]]; then
        prompt_deferred_reboot_if_needed
    fi
}

run_update() {
    detect_environment
    if [[ ! -f "${SETTINGS_FILE}" ]]; then
        printf_err_tr "M_0266"
        exit 1
    fi
    load_settings_safely "${SETTINGS_FILE}" || exit 1
    if is_hostname_profile; then
        restore_hostname_profile
    fi
    DOH_HOST="${ROOT_DOMAIN}"
    sed -i "s/^DOH_HOST=.*/DOH_HOST=\"${ROOT_DOMAIN}\"/" "${SETTINGS_FILE}"
    # shellcheck disable=SC1091
    source "${SECRETS_FILE}"

    local migrating_from_nginx=0
    if caddy_detect_legacy_nginx; then
        migrating_from_nginx=1
        log_info "update.log" "Detected legacy Nginx installation — preparing transactional migration to official Caddy (>= 2.7.0) and native DoT."
    fi

    # Ленивая подгрузка только активного DNS-модуля
    if [[ "${DNS_ENGINE}" == "oxidns" ]]; then
        smartdns_load_modules "modules/dns_oxidns.sh" || return 1
    else
        smartdns_load_modules "modules/dns_adguardhome.sh" || return 1
    fi

    create_system_backup
    TRANSACTION_ACTIVE=1

    install_system_packages
    install_caddy_package
    setup_users_and_dirs
    install_xray_binary
    if [[ "${DNS_ENGINE}" == "oxidns" ]]; then
        smartdns_load_modules "modules/dns_oxidns.sh" || return 1
        install_oxidns_binary
    else
        smartdns_load_modules "modules/dns_adguardhome.sh" || return 1
        install_adguardhome_binary
    fi

    if is_hostname_profile; then
        verify_provider_hostname_dns "${SERVER_IPV4}" "${SERVER_IPV6:-}"
        deploy_existing_hostname_certificate
    else
        sync_cloudflare_dns_records "${SERVER_IPV4}" "${SERVER_IPV6:-}" || true
        configure_cert_auto_renewal
    fi

    install_domain_update_scripts
    configure_xray_base
    log_info_tr "update.log" "M_0374"
    /usr/local/bin/update-geosite.sh
    log_info_tr "update.log" "M_0375"
    /usr/local/bin/update-geohide-domains.sh
    configure_dns_engine
    generate_procedural_cover_site "${WEB_ROOT}" "0"

    # Валидация нового Caddyfile и Xray ДО остановки legacy Nginx
    configure_caddy
    caddy_validate_config "${CADDY_CONF_FILE}"
    /usr/local/bin/xray run -test -confdir "${XRAY_CONF_DIR}" >/dev/null

    install_ipset_watchers
    configure_firewall_and_sysctl

    WEB_SERVER="caddy"
    if grep -q '^WEB_SERVER=' "${SETTINGS_FILE}" 2>/dev/null; then
        sed -i 's/^WEB_SERVER=.*/WEB_SERVER="caddy"/' "${SETTINGS_FILE}"
    else
        printf 'WEB_SERVER="caddy"
' >> "${SETTINGS_FILE}"
    fi

    # Атомарное переключение портов 80/443 с Nginx на Caddy
    if [[ "${migrating_from_nginx}" -eq 1 ]]; then
        log_info "update.log" "Stopping legacy Nginx service for clean port 80/443 handoff to Caddy..."
        systemctl stop nginx.service 2>/dev/null || true
        systemctl disable nginx.service 2>/dev/null || true
    fi

    install_systemd_units

    # Если установлен Telegram-бот — обновляем его код под Caddy без потери токена и конфига
    if [[ -f /etc/systemd/system/smartdns-tgbot.service || -d "${TGBOT_LIB_DIR}" ]]; then
        if smartdns_load_modules "modules/telegram.sh"; then
            tgbot_deploy_code
            systemctl restart smartdns-tgbot-ctl.service smartdns-tgbot.service 2>/dev/null || true
            log_info "update.log" "Telegram Bot code updated for Caddy compatibility (token and config preserved)."
        fi
    fi

    wait_for_dns_backend_ready "${DNS_ENGINE}" || true
    verify_dns_backend_isolated
    run_test_suite

    if [[ "${migrating_from_nginx}" -eq 1 ]]; then
        caddy_cleanup_legacy_nginx_post_migration
    fi

    record_installed_versions
    record_full_install_manifest
    TRANSACTION_ACTIVE=0
    log_info_tr "update.log" "M_0267"
}

run_status() {
    detect_environment
    printf_tr "M_0264"
    local status_timers="smartdns-cert-renew.timer"
    if [[ -f "${SETTINGS_FILE}" ]]; then
        load_settings_safely "${SETTINGS_FILE}" || true
        printf '  %-26s : %s\n' "$(tr_msg M_0265)" "${DNS_ENGINE:-unknown}"
        printf '  %-26s : %s\n' "INSTALL_PROFILE" "${INSTALL_PROFILE:-cloudflare}"
        if is_hostname_profile; then
            status_timers="certbot.timer"
        fi
    fi
    for svc in smartdns-firewall oxidns adguardhome xray xray-reload.path caddy doh-ipset-watcher dot-ipset-watcher geosite-update.timer geohide-update.timer ${status_timers}; do
        if systemctl list-unit-files "${svc}*" >/dev/null 2>&1; then
            printf '  %-26s : %s\n' "${svc}" "$(systemctl is-active "${svc}" 2>/dev/null || echo inactive)"
        fi
    done
    if [[ -f "${SETTINGS_FILE}" ]]; then
        printf '\n'
        run_whitelist_status
    fi
}

run_test_suite() {
    detect_environment
    if [[ ! -f "${SETTINGS_FILE}" ]]; then
        printf_err_tr "M_0180" "${SETTINGS_FILE}"
        exit 1
    fi
    # shellcheck disable=SC1091
    source "${SETTINGS_FILE}"
    # shellcheck disable=SC1091
    source "${SECRETS_FILE}"
    load_whitelist_sets

    local failures=0
    printf '==============================================================================\n'
    printf_tr "M_0233"
    printf_tr "M_0234" "${DNS_ENGINE}"
    printf '==============================================================================\n'

    check_step() {
        local name="$1"
        local result="$2"
        if [[ "${result}" == "PASS" ]]; then
            printf '[ PASS ] %s\n' "${name}"
        else
            printf '[ FAIL ] %s\n' "${name}"
            failures=$((failures + 1))
        fi
    }

    # 1. Service status & non-root execution
    for svc in "${DNS_ENGINE}" xray caddy doh-ipset-watcher dot-ipset-watcher; do
        if systemctl is-active --quiet "${svc}"; then
            check_step "$(tr_msg "M_0235" "${svc}")" "PASS"
        else
            check_step "$(tr_msg "M_0235" "${svc}")" "FAIL"
        fi
    done

    local xray_proc_user
    xray_proc_user="$(ps -o user= -C xray | sed -n '1p' | tr -d ' ')"
    check_step "$(tr_msg "M_0236" "${xray_proc_user}")" "$( [[ "${xray_proc_user}" == "xray" ]] && echo PASS || echo FAIL )"

    # 2. Certificate cryptographic verification & auto-renewal check
    if is_hostname_profile; then
        restore_hostname_profile
        if /usr/local/bin/verify-hostname-tls-keys.sh "${CERT_DIR}/fullchain.pem" "${CERT_DIR}/privkey.pem" "${ROOT_DOMAIN}" >/dev/null 2>&1; then
            check_step "$(tr_msg "M_0237")" "PASS"
        else
            check_step "$(tr_msg "M_0237")" "FAIL"
        fi

        local hn_renew_ok=1
        if [[ ! -x /usr/local/bin/smartdns-hostname-cert-deploy.sh || ! -x /etc/letsencrypt/renewal-hooks/deploy/smartdns-hostname.sh ]]; then
            hn_renew_ok=0
        fi
        if ! grep -Fq 'handle /.well-known/acme-challenge/*' "${CADDY_CONF_FILE}" 2>/dev/null; then
            hn_renew_ok=0
        fi
        if [[ ! -f "${HOSTNAME_RENEWAL_CONF:-/nonexistent}" ]]; then
            hn_renew_ok=0
        fi
        check_step "$(tr_msg "HN_TEST_RENEW")" "$( [[ "${hn_renew_ok}" -eq 1 ]] && echo PASS || echo FAIL )"
    else
        if /usr/local/bin/verify-tls-keys.sh "${CERT_DIR}/fullchain.pem" "${CERT_DIR}/privkey.pem" "${ROOT_DOMAIN}" >/dev/null 2>&1; then
            check_step "$(tr_msg "M_0237")" "PASS"
        else
            check_step "$(tr_msg "M_0237")" "FAIL"
        fi

        local cert_renew_ok=1
        if ! systemctl is-active --quiet smartdns-cert-renew.timer || ! systemctl is-enabled --quiet smartdns-cert-renew.timer; then
            cert_renew_ok=0
        fi
        if [[ ! -x /usr/local/bin/smartdns-cert-renew.sh || ! -x /usr/local/bin/smartdns-cert-deploy.sh ]]; then
            cert_renew_ok=0
        fi
        local acme_dom_conf="/root/.acme.sh/${ROOT_DOMAIN}_ecc/${ROOT_DOMAIN}.conf"
        if [[ -f "${acme_dom_conf}" ]]; then
            if grep -q "Le_RealFullChainPath='/tmp/" "${acme_dom_conf}" 2>/dev/null || grep -q "^Le_ReloadCmd=''" "${acme_dom_conf}" 2>/dev/null; then
                cert_renew_ok=0
            fi
        fi
        check_step "$(tr_msg "M_0372")" "$( [[ "${cert_renew_ok}" -eq 1 ]] && echo PASS || echo FAIL )"
    fi

    # 3. Ordinary DNS resolution via internal listener
    local normal_a
    normal_a="$(dig +time=3 +tries=2 +short @127.0.0.1 -p 5353 example.com A || true)"
    normal_a="$(printf '%s\n' "${normal_a}" | sed -n '1p')"
    check_step "$(tr_msg "M_0238" "${normal_a}")" "$( validate_single_ipv4 "${normal_a}" && [[ "${normal_a}" != "${SERVER_IPV4}" ]] && echo PASS || echo FAIL )"

    # 4-5. SmartDNS A spoofing, AAAA NODATA & HTTPS TYPE65 (динамический домен)
    local suite_test_dom
    suite_test_dom="$(get_test_proxied_domain)"
    if [[ -z "${suite_test_dom}" ]]; then
        check_step "$(tr_msg "M_0367" "${SELECTED_DOMAIN_GROUPS:-NONE}")" "PASS"
    else
        local spoof_a
        spoof_a="$(dig +time=3 +tries=2 +short @127.0.0.1 -p 5353 "${suite_test_dom}" A || true)"
        spoof_a="$(printf '%s\n' "${spoof_a}" | sed -n '1p')"
        check_step "$(tr_msg "M_0239" "${SERVER_IPV4}")" "$( [[ "${spoof_a}" == "${SERVER_IPV4}" ]] && echo PASS || echo FAIL )"

        local aaaa_out
        aaaa_out="$(dig +time=3 +tries=2 @127.0.0.1 -p 5353 "${suite_test_dom}" AAAA || true)"
        if grep -q "status: NOERROR" <<<"${aaaa_out}" && grep -q "ANSWER: 0" <<<"${aaaa_out}"; then
            check_step "$(tr_msg "M_0240")" "PASS"
        else
            check_step "$(tr_msg "M_0240")" "FAIL"
        fi

        local https_out
        https_out="$(dig +time=3 +tries=2 @127.0.0.1 -p 5353 "${suite_test_dom}" TYPE65 || true)"
        if grep -Eq "status: (NOERROR|REFUSED)" <<<"${https_out}" && grep -q "ANSWER: 0" <<<"${https_out}"; then
            check_step "$(tr_msg "M_0241")" "PASS"
        else
            check_step "$(tr_msg "M_0241")" "FAIL"
        fi
    fi

    # 6. Negative Test: Wrong DoH path on ROOT_DOMAIN returns disguised 404
    local wrong_doh_code
    wrong_doh_code="$(curl -sk -o /dev/null -w '%{http_code}' --resolve "${ROOT_DOMAIN}:9443:127.0.0.1" "https://${ROOT_DOMAIN}:9443/resolve/wrongpath12345" || echo 000)"
    check_step "$(tr_msg "M_0242" "${ROOT_DOMAIN}" "${wrong_doh_code}")" "$( [[ "${wrong_doh_code}" == "404" ]] && echo PASS || echo FAIL )"

    # 7. Valid DoH RFC 8484 query on ROOT_DOMAIN
    local valid_doh_ctype
    valid_doh_ctype="$(curl -sk -o /dev/null -w '%{content_type}' --resolve "${ROOT_DOMAIN}:9443:127.0.0.1" \
        "https://${ROOT_DOMAIN}:9443/resolve/${DOH_PATH}?dns=AAABAAABAAAAAAAAB2V4YW1wbGUDY29tAAABAAE" || true)"
    check_step "$(tr_msg "M_0243" "${ROOT_DOMAIN}")" "$( [[ "${valid_doh_ctype}" == "application/dns-message" ]] && echo PASS || echo FAIL )"

    # 8. Web-Auth bookmark endpoint check
    local web_auth_check
    web_auth_check="$(curl -sk --resolve "${ROOT_DOMAIN}:9443:127.0.0.1" "https://${ROOT_DOMAIN}:9443/auth/${DOH_PATH}" || true)"
    check_step "$(tr_msg "M_0244")" "$( grep -q "Session Synchronized" <<<"${web_auth_check}" && echo PASS || echo FAIL )"

    # 9. DoT IPv4/IPv6 Whitelist, TTL Expiration, Re-auth, and Wrong SNI Checks
    if [[ "${DOT_WHITELIST_ENABLED:-false}" == "true" ]]; then
        ipset del "${ACTIVE_DOT_SET_V4}" 127.0.0.2 -exist
        if ! timeout 2 openssl s_client -connect 127.0.0.2:853 -servername "${DOT_HOST}" </dev/null 2>/dev/null | grep -q "BEGIN CERTIFICATE"; then
            check_step "$(tr_msg "M_0245")" "PASS"
        else
            check_step "$(tr_msg "M_0245")" "FAIL"
        fi

        ipset add "${ACTIVE_DOT_SET_V4}" 127.0.0.1 timeout 86400 -exist
        if timeout 4 openssl s_client -connect 127.0.0.1:853 -servername "${DOT_HOST}" </dev/null 2>/dev/null | grep -q "BEGIN CERTIFICATE"; then
            check_step "$(tr_msg "M_0246")" "PASS"
        else
            check_step "$(tr_msg "M_0246")" "FAIL"
        fi

        if ! timeout 3 openssl s_client -connect 127.0.0.1:853 -servername "invalid.sni.${ROOT_DOMAIN}" </dev/null 2>/dev/null | grep -q "BEGIN CERTIFICATE"; then
            check_step "$(tr_msg "M_0247")" "PASS"
        else
            check_step "$(tr_msg "M_0247")" "FAIL"
        fi

        ipset del "${ACTIVE_DOT_SET_V6}" ::1 -exist
        if ! timeout 2 openssl s_client -6 -connect "[::1]:853" -servername "${DOT_HOST}" </dev/null 2>/dev/null | grep -q "BEGIN CERTIFICATE"; then
            check_step "$(tr_msg "M_0248")" "PASS"
        else
            check_step "$(tr_msg "M_0248")" "FAIL"
        fi

        ipset add "${ACTIVE_DOT_SET_V6}" ::1 timeout 86400 -exist
        if ipset test "${ACTIVE_DOT_SET_V6}" ::1 >/dev/null 2>&1 && ip6tables -t filter -C SMARTDNS6_INPUT -p tcp --dport 853 -m set --match-set "${ACTIVE_DOT_SET_V6}" src -m hashlimit --hashlimit-name dot_v6_rate --hashlimit-mode srcip --hashlimit-upto 30/min --hashlimit-burst 40 -j ACCEPT 2>/dev/null; then
            check_step "$(tr_msg "M_0249")" "PASS"
        else
            check_step "$(tr_msg "M_0249")" "FAIL"
        fi
        ipset del "${ACTIVE_DOT_SET_V6}" ::1 -exist

        ipset add "${ACTIVE_DOT_SET_V4}" 198.51.100.250 timeout 2 -exist
        sleep 3
        if ! ipset test "${ACTIVE_DOT_SET_V4}" 198.51.100.250 >/dev/null 2>&1; then
            check_step "$(tr_msg "M_0250")" "PASS"
        else
            check_step "$(tr_msg "M_0250")" "FAIL"
        fi

        ipset add "${ACTIVE_DOT_SET_V4}" 198.51.100.250 timeout 100 -exist
        ipset add "${ACTIVE_DOT_SET_V4}" 198.51.100.250 timeout 86400 -exist
        local refreshed_ttl
        refreshed_ttl="$(ipset list "${ACTIVE_DOT_SET_V4}" | awk '$1 == "198.51.100.250" {print $3}')"
        ipset del "${ACTIVE_DOT_SET_V4}" 198.51.100.250 -exist
        ipset del "${ACTIVE_DOT_SET_V4}" 127.0.0.1 -exist
        check_step "$(tr_msg "M_0251" "${refreshed_ttl:-0}")" "$( [[ "${refreshed_ttl:-0}" -gt 86000 ]] && echo PASS || echo FAIL )"
    else
        ipset del "${ACTIVE_DOT_SET_V4}" 127.0.0.1 -exist
        if ! timeout 3 openssl s_client -connect 127.0.0.1:853 -servername "invalid.sni.${ROOT_DOMAIN}" </dev/null 2>/dev/null | grep -q "BEGIN CERTIFICATE"; then
            check_step "$(tr_msg "M_0252")" "PASS"
        else
            check_step "$(tr_msg "M_0252")" "FAIL"
        fi

        if timeout 5 openssl s_client -connect 127.0.0.1:853 -servername "${DOT_HOST}" </dev/null 2>/dev/null | grep -q "BEGIN CERTIFICATE"; then
            check_step "$(tr_msg "M_0253")" "PASS"
        else
            check_step "$(tr_msg "M_0253")" "FAIL"
        fi
    fi

    # 10. Persistence & Internal Ports Protection Check
    if systemctl is-enabled --quiet smartdns-firewall.service && [[ -f "${IPSET_SAVE_FILE}" ]] && iptables -t filter -C SMARTDNS_INPUT -p tcp -m multiport --dports 8443,9444,8853,5353,8053,3000 -j DROP 2>/dev/null; then
        check_step "$(tr_msg "M_0254")" "PASS"
    else
        check_step "$(tr_msg "M_0254")" "FAIL"
    fi

    # 11. Procedural Cover Site availability & structural integrity check
    local site_html site_code css_code
    site_code="$(curl -sk -o /dev/null -w '%{http_code}' --resolve "${ROOT_DOMAIN}:9443:127.0.0.1" "https://${ROOT_DOMAIN}:9443/" || echo 000)"
    site_html="$(curl -sk --resolve "${ROOT_DOMAIN}:9443:127.0.0.1" "https://${ROOT_DOMAIN}:9443/" || true)"
    css_code="$(curl -sk -o /dev/null -w '%{http_code}' --resolve "${ROOT_DOMAIN}:9443:127.0.0.1" "https://${ROOT_DOMAIN}:9443/assets/style.css" || echo 000)"
    if [[ "${site_code}" == "200" && "${css_code}" == "200" ]] && grep -Fq "<!DOCTYPE html>" <<<"${site_html}" && grep -Fq "<main>" <<<"${site_html}" && grep -Fq "<footer" <<<"${site_html}"; then
        check_step "$(tr_msg "M_0255")" "PASS"
    else
        check_step "$(tr_msg "M_0255")" "FAIL"
    fi

    # 12. Negative Test: Damaged JSON rejected by xray-safe-reload
    local test_tmp_dir tmp_bad
    test_tmp_dir="$(mktemp -d /run/smartdns-test.XXXXXX 2>/dev/null || mktemp -d)"
    chmod 0700 "${test_tmp_dir}"
    tmp_bad="${test_tmp_dir}/bad-routing.json"
    printf '{ "routing": INVALID_JSON }' > "${tmp_bad}"
    if ! /usr/local/bin/xray run -test -config "${XRAY_CONF_DIR}/00-base.json" -config "${tmp_bad}" >/dev/null 2>&1; then
        check_step "$(tr_msg "M_0256")" "PASS"
    else
        check_step "$(tr_msg "M_0256")" "FAIL"
    fi
    rm -rf -- "${test_tmp_dir}"

    # 13. Firewall & ipset status check
    if ipset list smartdns_clients >/dev/null 2>&1 && iptables -t nat -C PREROUTING -j SMARTDNS_PREROUTING 2>/dev/null; then
        check_step "$(tr_msg "M_0257")" "PASS"
    else
        check_step "$(tr_msg "M_0257")" "FAIL"
    fi

    printf '==============================================================================\n'
    if [[ "${failures}" -eq 0 ]]; then
        printf_tr "M_0258"
        return 0
    else
        printf_tr "M_0259" "${failures}" "${LOG_DIR}"
        return 1
    fi
}

generate_installation_report() {
    local fw_report_backend="${IPTABLES_BACKEND:-iptables} + UFW"
    if [[ "${CONTAINER_MODE:-0}" == "1" ]]; then
        fw_report_backend="${IPTABLES_BACKEND:-iptables} (systemd-nspawn container)"
    fi
    # shellcheck disable=SC1091
    source "${SETTINGS_FILE}"
    # shellcheck disable=SC1091
    source "${VERSIONS_FILE}"
    # shellcheck disable=SC1091
    source "${SECRETS_FILE}"
    # shellcheck disable=SC1091
    [[ -f "${STATE_DIR}/geohide-stats.env" ]] && source "${STATE_DIR}/geohide-stats.env"
    load_whitelist_sets

    local report_file="${LAUNCH_DIR}/smartdns-installation-report-${TIMESTAMP}.txt"
    local secret_report_file="${STATE_DIR}/credentials-${TIMESTAMP}.txt"
    local auth_ip_count
    auth_ip_count="$(ipset list smartdns_clients 2>/dev/null | awk '/Number of entries:/ {print $4}' || echo 0)"
    local dot_ip4_count
    dot_ip4_count="$(ipset list "${ACTIVE_DOT_SET_V4}" 2>/dev/null | awk '/Number of entries:/ {print $4}' || echo 0)"
    local dot_ip6_count
    dot_ip6_count="$(ipset list "${ACTIVE_DOT_SET_V6}" 2>/dev/null | awk '/Number of entries:/ {print $4}' || echo 0)"
    local dot_wl_banner="DISABLED"
    [[ "${DOT_WHITELIST_ENABLED:-false}" == "true" ]] && dot_wl_banner="ENABLED"

    cat > "${report_file}" <<EOF
================================================================================
     ИТОГОВЫЙ ОТЧЁТ УСТАНОВКИ UNIFIED SMARTDNS + SNI PROXY (STEALTH MODE)
================================================================================
1. ОБЩАЯ ИНФОРМАЦИЯ
   Дата установки            : ${INSTALL_DATE}
   Версия установщика        : ${INSTALLER_VERSION}
   Операционная система      : ${OS_PRETTY} (${CPU_ARCH}, ядро ${KERNEL_VER})
   Публичный IPv4            : ${SERVER_IPV4}
   Публичный IPv6            : ${SERVER_IPV6:-отсутствует}
   Выбранный DNS-движок      : ${DNS_ENGINE}
   Версия DNS-движка         : ${DNS_VERSION}
   Версия Xray-core          : ${XRAY_VERSION}
   Версия Caddy              : ${CADDY_VERSION:-unknown}

2. ИСТОЧНИКИ И СОСТОЯНИЕ СПИСКОВ (OxiDNS & GeoHideDNS)
   OxiDNS repository         : ${OXIDNS_REPO}
   OxiDNS release            : ${DNS_VERSION}
   OxiDNS binary             : /usr/local/bin/oxidns
   GeoHideDNS repository     : ${GEOHIDE_REPO}
   GeoHideDNS source         : ${GEOHIDE_RAW_URL}
   Последнее обновление      : ${LAST_UPDATE:-неизвестно}
   Количество исходных домен.: ${RAW_DOMAIN_COUNT:-0}
   Количество итоговых домен.: ${FINAL_DOMAIN_COUNT:-0}
   Выбранные группы доменов  : ${SELECTED_DOMAIN_GROUPS:-ALL}
   EXCLUDE_GOOGLE_SYS        : ${EXCLUDE_GOOGLE_SYS}
   INCLUDE_XBOX_IPIFY        : ${INCLUDE_XBOX_IPIFY}
   Xray rules                : ${XRAY_RULES_STATUS:-VERIFIED_OK}

3. DNS, МАСКИРОВКА И ФИЛЬТРАЦИЯ
   Единый домен (Сайт + DoH) : https://${ROOT_DOMAIN}/resolve/[СКРЫТО_В_ФАЙЛЕ_СЕКРЕТОВ]
   Веб-авторизация Wi-Fi     : https://${ROOT_DOMAIN}/auth/[СКРЫТО_В_ФАЙЛЕ_СЕКРЕТОВ]
   DoT Hostname              : ${DOT_HOST} (порт 853/TCP)
   DNS Upstream              : Cloudflare (1.1.1.1), Google (8.8.8.8) по HTTPS
   Расписание обновлений     : 04:00 MSK (geosite.dat), 04:05 MSK (GeoHideDNS)

4. КОНТРОЛЬ ДОСТУПА DoT (TCP 853 WHITELIST)
   DoT IP-whitelist: ${dot_wl_banner}
   DOT_WHITELIST_ENABLED     : ${DOT_WHITELIST_ENABLED:-false}
   Режим whitelist           : ${DOT_WHITELIST_MODE:-shared} (${ACTIVE_DOT_SET_V4} / ${ACTIVE_DOT_SET_V6})
   Количество разрешённых IP : IPv4=${dot_ip4_count}, IPv6=${dot_ip6_count}
   TTL записей               : 86400 секунд
   Состояние firewall        : $(systemctl is-active smartdns-firewall) (${IPTABLES_BACKEND})
   Команды управления        :
     - ${SCRIPT_NAME} --switch-engine [oxidns|adguardhome]
     - ${SCRIPT_NAME} --whitelist-status
     - ${SCRIPT_NAME} --whitelist-toggle [on|off]
     - ${SCRIPT_NAME} --whitelist-mode [shared|separate]
     - ${SCRIPT_NAME} --whitelist-add IP
     - ${SCRIPT_NAME} --whitelist-remove IP
     - ${SCRIPT_NAME} --whitelist-flush
     - ${SCRIPT_NAME} --sync-ip
     - ${SCRIPT_NAME} --change-domain [NEW_DOMAIN]
     - ${SCRIPT_NAME} --domain-groups

5. XRAY TRANSPARENT SNI PROXY
   Статус службы             : $(systemctl is-active xray)
   Входящие (Inbounds)       : https-in (0.0.0.0:8444 dokodemo-door), dot-in (0.0.0.0:853)
   Исходящие (Outbounds)     : direct-v4 (UseIPv4), caddy-local (127.0.0.1:9444 PROXY protocol), dot-backend (127.0.0.1:8853 native DoT), block
   Проксируемых доменов      : ${FINAL_DOMAIN_COUNT:-0}
   Автоперезагрузка правил   : $(systemctl is-active xray-reload.path)

6. CADDY И ПРОЦЕДУРНЫЙ САЙТ-ЗАГЛУШКА (COVER SITE)
   Статус службы             : $(systemctl is-active caddy)
   Домен сайта-заглушки      : https://${ROOT_DOMAIN}
   Внутренние TLS-порты      : 9443/TCP (DNAT), 127.0.0.1:9444/TCP (PROXY protocol от Xray)
   Сертификат TLS            : ${CERT_DIR}/fullchain.pem (SAN: $( is_hostname_profile && printf '%s (existing Certbot)' "${ROOT_DOMAIN}" || printf '%s, *.%s' "${ROOT_DOMAIN}" "${ROOT_DOMAIN}" ))
   Автопродление TLS         : $( is_hostname_profile && printf 'certbot.timer (%s) + /etc/letsencrypt/renewal-hooks/deploy/smartdns-hostname.sh' "$(systemctl is-active certbot.timer 2>/dev/null || echo inactive)" || printf 'smartdns-cert-renew.timer (%s, 03:30 MSK)' "$(systemctl is-active smartdns-cert-renew.timer 2>/dev/null || echo inactive)" )

7. FIREWALL И IPSET
   Используемый backend      : ${fw_report_backend}
   Публичные порты           : 80/TCP, 443/TCP, 853/TCP
   Закрытые внутренние порты : 8444, 9444, 8853, 5353, 8053, 3000
   Набор ipset               : smartdns_clients (TTL 86400s), авторизовано IP: ${auth_ip_count}
   Состояние защиты IPv6     : Активна (ip6tables + smartdns_clients6 + DNS NODATA для AAAA)
================================================================================
EOF
    chmod 0640 "${report_file}"

    cat > "${secret_report_file}" <<EOF
================================================================================
 СЕКРЕТНЫЕ ДАННЫЕ ПОДКЛЮЧЕНИЯ (ХРАНИТЬ В БЕЗОПАСНОМ МЕСТЕ, ПРАВА 0600)
================================================================================
Полный DoH URL (используется корневой домен без поддоменов):
  https://${ROOT_DOMAIN}/resolve/${DOH_PATH}

Секретная ссылка-закладка для быстрой авторизации нового Wi-Fi с телефона:
  https://${ROOT_DOMAIN}/auth/${DOH_PATH}

Хост DoT (для Android Private DNS / роутеров, порт 853/TCP):
  ${DOT_HOST}
EOF
    if [[ "${DNS_ENGINE}" == "adguardhome" ]]; then
        cat >> "${secret_report_file}" <<EOF

Учётные данные панели AdGuardHome (доступ только через SSH-туннель 127.0.0.1:8053):
  Логин             : ${AGH_ADMIN_USER:-admin}
  Временный пароль  : ${AGH_ADMIN_PASS:-см. мастер}
EOF
    fi
    chmod 0600 "${secret_report_file}"

    cat "${report_file}"
    printf_tr "M_0260" "${report_file}"
    printf_tr "M_0261" "${secret_report_file}"

    read_tr "M_0262" show_sec
    if [[ "${show_sec:-N}" =~ ^[Yy]$ ]]; then
        cat "${secret_report_file}"
    fi
    if [[ "${CONTAINER_MODE:-0}" != "1" ]] && declare -F print_initial_setup_report_summary >/dev/null 2>&1; then
        print_initial_setup_report_summary
    fi
}

run_switch_engine() {
    local target_engine="${1:-}"
    if [[ "${target_engine}" != "oxidns" && "${target_engine}" != "adguardhome" ]]; then
        printf_err_tr "M_0165" "${SCRIPT_NAME}"
        exit 1
    fi

    if [[ ! -f "${SETTINGS_FILE}" || ! -f "${SECRETS_FILE}" ]]; then
        printf_err_tr "M_0166" "${SETTINGS_FILE}"
        exit 1
    fi

    detect_environment
    # shellcheck disable=SC1091
    source "${SETTINGS_FILE}"
    # shellcheck disable=SC1091
    source "${SECRETS_FILE}"

    local previous_engine="${DNS_ENGINE}"
    if [[ "${previous_engine}" == "${target_engine}" ]] && systemctl is-active --quiet "${target_engine}"; then
        printf_tr "M_0167" "${target_engine}"
        verify_dns_backend_isolated
        run_test_suite
        return 0
    fi

    if [[ "${target_engine}" == "oxidns" && "${CPU_ARCH}" != "x86_64" ]]; then
        printf_err_tr "M_0168"
        exit 1
    fi

    log_info_tr "dns.log" "M_0169" "${previous_engine}" "${target_engine}"
    create_system_backup
    TRANSACTION_ACTIVE=1

    if [[ "${target_engine}" == "adguardhome" ]]; then
        smartdns_load_modules "modules/dns_adguardhome.sh" || return 1
        if [[ ! -x /usr/local/bin/AdGuardHome ]]; then
            install_adguardhome_binary
        fi
        DNS_ENGINE="adguardhome"
        DNS_USER="adguard"
    else
        smartdns_load_modules "modules/dns_oxidns.sh" || return 1
        if [[ ! -x /usr/local/bin/oxidns ]]; then
            install_oxidns_binary
        fi
        DNS_ENGINE="oxidns"
        DNS_USER="oxidns"
    fi

    setup_users_and_dirs
    save_persistent_settings
    configure_dns_engine
    write_dns_engine_systemd_unit
    systemctl daemon-reload

    log_info_tr "dns.log" "M_0170" "${previous_engine}" "${target_engine}"
    systemctl disable --now "${previous_engine}.service" 2>/dev/null || true

    for _ in {1..10}; do
        if ! ss -ulnp 2>/dev/null | grep -q ":5353 " && ! ss -tlnp 2>/dev/null | grep -q ":8053 "; then
            break
        fi
        sleep 1
    done

    systemctl enable --now "${target_engine}.service"

    local ready=0
    for _ in {1..15}; do
        if ss -ulnp 2>/dev/null | grep -q "127.0.0.1:5353 " && ss -tlnp 2>/dev/null | grep -q "127.0.0.1:8053 "; then
            ready=1
            break
        fi
        sleep 1
    done

    if [[ "${ready}" -ne 1 ]]; then
        log_error_tr "dns.log" "M_0171" "${target_engine}"
        return 1
    fi

    verify_dns_backend_isolated
    caddy_safe_reload
    run_test_suite
    record_full_install_manifest

    TRANSACTION_ACTIVE=0
    log_info_tr "dns.log" "M_0172" "${target_engine}"

    if [[ "${target_engine}" == "adguardhome" ]]; then
        # shellcheck disable=SC1091
        source "${SECRETS_FILE}"
        printf '\n==============================================================================\n'
        printf_tr "M_0173"
        printf '==============================================================================\n'
        printf_tr "M_0174"
        printf_tr "M_0175"
        printf_tr "M_0176" "${AGH_ADMIN_USER:-см. secrets.env}"
        printf_tr "M_0177" "${SECRETS_FILE}"
        printf_tr "M_0178" "${SCRIPT_NAME}"
        printf '==============================================================================\n'
    else
        printf '\n==============================================================================\n'
        printf_tr "M_0179"
        printf '==============================================================================\n'
    fi
}

run_sync_ip() {
    if [[ ! -f "${SETTINGS_FILE}" ]]; then
        printf_err_tr "M_0180" "${SETTINGS_FILE}"
        exit 1
    fi

    local old_ipv4 old_ipv6
    old_ipv4="$(awk -F'"' '/^SERVER_IPV4=/ {print $2}' "${SETTINGS_FILE}" 2>/dev/null || true)"
    old_ipv6="$(awk -F'"' '/^SERVER_IPV6=/ {print $2}' "${SETTINGS_FILE}" 2>/dev/null || true)"

    detect_environment
    if [[ -z "${SERVER_IPV4}" ]]; then
        log_error_tr "update.log" "M_0208"
        exit 1
    fi

    local new_ipv4="${SERVER_IPV4}"
    local new_ipv6="${SERVER_IPV6:-}"

    load_settings_safely "${SETTINGS_FILE}" || exit 1
    if is_hostname_profile; then
        restore_hostname_profile
        new_ipv4="${PUBLIC_IPV4}"
        new_ipv6="${PUBLIC_IPV6:-}"
        HAS_IPV6=0
        [[ -n "${new_ipv6}" ]] && HAS_IPV6=1
    fi
    SERVER_IPV4="${new_ipv4}"
    SERVER_IPV6="${new_ipv6}"

    log_info_tr "update.log" "M_0209" "${old_ipv4:-нет}" "${new_ipv4}" "${new_ipv6:-нет}"

    create_system_backup
    TRANSACTION_ACTIVE=1

    sed -i "s|^SERVER_IPV4=.*|SERVER_IPV4=\"${new_ipv4}\"|" "${SETTINGS_FILE}" "${ROUTING_VARS_FILE}"
    sed -i "s|^SERVER_IPV6=.*|SERVER_IPV6=\"${new_ipv6}\"|" "${SETTINGS_FILE}"
    sed -i "s|^HAS_IPV6=.*|HAS_IPV6=\"${HAS_IPV6}\"|" "${SETTINGS_FILE}"
    sed -i "s|^PRIMARY_IFACE=.*|PRIMARY_IFACE=\"${PRIMARY_IFACE}\"|" "${SETTINGS_FILE}"

    if is_hostname_profile; then
        save_persistent_settings
        verify_provider_hostname_dns "${new_ipv4}" "${new_ipv6}"
    else
        if ! sync_cloudflare_dns_records "${new_ipv4}" "${new_ipv6}"; then
            log_warn_tr "update.log" "M_0210"
        fi
    fi

    /usr/local/bin/update-geohide-domains.sh
    /usr/local/bin/smartdns-firewall-apply.sh

    systemctl restart "${DNS_ENGINE}" xray
    caddy_safe_reload

    run_test_suite
    TRANSACTION_ACTIVE=0
    log_info_tr "update.log" "M_0211" "${new_ipv4}"
}

run_change_domain() {
    if [[ ! -f "${SETTINGS_FILE}" || ! -f "${SECRETS_FILE}" ]]; then
        printf_err_tr "M_0212"
        exit 1
    fi

    detect_environment
    load_settings_safely "${SETTINGS_FILE}" || exit 1
    if is_hostname_profile; then
        printf_err_tr "HN_20"
        return 1
    fi
    # shellcheck disable=SC1091
    source "${SECRETS_FILE}"

    local old_root_domain="${ROOT_DOMAIN}"
    local old_dot_host="${DOT_HOST}"

    local dot_prefix="${old_dot_host%.${old_root_domain}}"
    if [[ -z "${dot_prefix}" || "${dot_prefix}" == "${old_dot_host}" ]]; then
        dot_prefix="${old_dot_host%%.*}"
    fi

    printf '\n==============================================================================\n'
    printf_tr "M_0213"
    printf '==============================================================================\n'
    printf_tr "M_0214" "${old_root_domain}"
    printf_tr "M_0215" "${old_dot_host}" "${dot_prefix}"
    printf_tr "M_0216" "${#DOH_PATH}"

    local new_root_domain="${1:-}"
    if [[ -n "${new_root_domain}" ]]; then
        new_root_domain="${new_root_domain,,}"
        if ! validate_domain_syntax "${new_root_domain}"; then
            printf_err_tr "M_0217" "${new_root_domain}"
            exit 1
        fi
    else
        while true; do
            read_tr "M_0218" new_root_domain
            new_root_domain="${new_root_domain,,}"
            if validate_domain_syntax "${new_root_domain}"; then
                break
            fi
            printf_tr "M_0044"
        done
    fi

    local new_dot_host="${dot_prefix}.${new_root_domain}"

    if [[ -t 0 ]]; then
        read -r -s -p "Введите Cloudflare API Token для зоны ${new_root_domain} (Enter — использовать текущий токен): " input_cf_token
        printf '\n'
        if [[ -n "${input_cf_token}" ]]; then
            CF_API_TOKEN="${input_cf_token}"
        fi
    fi

    if [[ -z "${CF_API_TOKEN:-}" || "${CF_API_TOKEN}" == "REUSE_EXISTING_CERT_TOKEN" ]]; then
        printf_err_tr "M_0219"
        exit 1
    fi

    printf_tr "M_0220"
    printf_tr "M_0221" "${new_root_domain}"
    printf_tr "M_0222" "${new_dot_host}" "${dot_prefix}"
    printf_tr "M_0223"
    if [[ -t 0 ]]; then
        read_tr "M_0224" confirm_dom
        if [[ ! "${confirm_dom:-N}" =~ ^[Yy]$ ]]; then
            printf_tr "M_0225"
            exit 0
        fi
    fi

    create_system_backup
    TRANSACTION_ACTIVE=1

    ROOT_DOMAIN="${new_root_domain}"
    DOH_HOST="${new_root_domain}"
    DOT_HOST="${new_dot_host}"
    ACME_EMAIL="admin@${new_root_domain}"

    save_persistent_settings

    log_info_tr "update.log" "M_0226" "${ROOT_DOMAIN}"
    sync_cloudflare_dns_records "${SERVER_IPV4}" "${SERVER_IPV6:-}" || true

    log_info_tr "certificate.log" "M_0227" "${ROOT_DOMAIN}"
    issue_wildcard_certificate

    sync_cover_site_domain_metadata
    configure_caddy

    if [[ "${DNS_ENGINE}" == "adguardhome" && -f /etc/adguardhome/AdGuardHome.yaml ]]; then
        sed -i "s|^  server_name:.*|  server_name: \"${DOT_HOST}\"|" /etc/adguardhome/AdGuardHome.yaml
    fi

    /usr/local/bin/update-geohide-domains.sh

    systemctl restart "${DNS_ENGINE}" xray
    caddy_safe_reload

    run_test_suite
    TRANSACTION_ACTIVE=0

    log_info_tr "update.log" "M_0228" "${old_root_domain}" "${ROOT_DOMAIN}" "${DOT_HOST}"
    printf '\n==============================================================================\n'
    printf_tr "M_0229"
    printf '==============================================================================\n'
    printf_tr "M_0230" "${ROOT_DOMAIN}" "${DOH_PATH}"
    printf_tr "M_0231" "${ROOT_DOMAIN}" "${DOH_PATH}"
    printf_tr "M_0232" "${DOT_HOST}"
    printf '==============================================================================\n'
}

run_regenerate_cover() {
    detect_environment
    if [[ ! -f "${SETTINGS_FILE}" ]]; then
        printf_err_tr "M_0180" "${SETTINGS_FILE}"
        exit 1
    fi
    # shellcheck disable=SC1091
    source "${SETTINGS_FILE}"
    if [[ -f "${SECRETS_FILE}" ]]; then
        # shellcheck disable=SC1091
        source "${SECRETS_FILE}"
    fi

    create_system_backup
    TRANSACTION_ACTIVE=1
    generate_procedural_cover_site "${WEB_ROOT}" "1"
    if [[ -f "${CADDY_CONF_FILE}" ]] && ! grep -Fq "${WEB_AUTH_SNIPPET_FILE}" "${CADDY_CONF_FILE}" 2>/dev/null; then
        configure_caddy
    fi
    caddy_safe_reload
    run_test_suite
    TRANSACTION_ACTIVE=0
    log_info_tr "installation.log" "M_0263"
}

run_launcher_exec() {
    check_root
    local rc=0
    LANGUAGE_SELECTED=1 SCRIPT_LANG="${SCRIPT_LANG:-ru}" \
        SKIP_INITIAL_SETUP_IN_INSTALL="${SKIP_INITIAL_SETUP_IN_INSTALL:-0}" \
        bash "${BASH_SOURCE[0]}" "$@" || rc=$?
    SKIP_INITIAL_SETUP_IN_INSTALL=0
    if [[ "${rc}" -ne 0 ]]; then
        printf_tr "M_0515" "${rc}"
    fi
    local _pause=""
    read_tr "M_0514" _pause
    if [[ "${LAST_READ_EOF}" -eq 1 ]]; then
        return 1
    fi
    return 0
}

run_launcher_switch_engine_submenu() {
    local eng_choice=""
    read_tr "M_0516" eng_choice
    if [[ "${LAST_READ_EOF}" -eq 1 || -z "${eng_choice}" || "${eng_choice}" == "0" ]]; then
        return 0
    fi
    case "${eng_choice}" in
        1) run_launcher_exec --switch-engine oxidns ;;
        2) run_launcher_exec --switch-engine adguardhome ;;
        *) printf_tr "M_0512" ;;
    esac
}

run_launcher_whitelist_submenu() {
    local wl_choice=""
    read_tr "M_0517" wl_choice
    if [[ "${LAST_READ_EOF}" -eq 1 || -z "${wl_choice}" || "${wl_choice}" == "0" ]]; then
        return 0
    fi
    case "${wl_choice}" in
        1) run_launcher_exec --whitelist-toggle on ;;
        2) run_launcher_exec --whitelist-toggle off ;;
        3) run_launcher_exec --whitelist-mode shared ;;
        4) run_launcher_exec --whitelist-mode separate ;;
        *) printf_tr "M_0512" ;;
    esac
}

run_launcher_rollback_submenu() {
    if [[ -d "${BACKUP_ROOT}" ]]; then
        printf_tr "M_0519"
        ls -1dt "${BACKUP_ROOT}"/backup-* 2>/dev/null | head -n 10 | sed 's/^/  - /' || true
    fi
    local rb_path=""
    read_tr "M_0518" rb_path
    if [[ "${LAST_READ_EOF}" -eq 1 || "${rb_path}" == "0" ]]; then
        return 0
    fi
    if [[ -n "${rb_path}" ]]; then
        run_launcher_exec --rollback "${rb_path}"
    else
        run_launcher_exec --rollback
    fi
}

run_launcher_tgbot_submenu() {
    local tg_choice=""
    read_tr "TG_SUBMENU" tg_choice
    if [[ "${LAST_READ_EOF}" -eq 1 || -z "${tg_choice}" || "${tg_choice}" == "0" ]]; then
        return 0
    fi
    case "${tg_choice}" in
        1) run_launcher_exec --install-telegram-bot ;;
        2) run_launcher_exec --telegram-bot-config ;;
        3) run_launcher_exec --telegram-bot-check ;;
        4) run_launcher_exec --telegram-bot-status ;;
        5) run_launcher_exec --telegram-bot-start ;;
        6) run_launcher_exec --telegram-bot-stop ;;
        7) run_launcher_exec --telegram-bot-restart ;;
        8) run_launcher_exec --telegram-bot-remove ;;
        *) printf_tr "M_0512" ;;
    esac
}

run_main_launcher_menu() {
    while true; do
        if [[ "${SCRIPT_LANG:-ru}" == "en" ]]; then
            cat <<MENU_EN

==============================================================================
  UNIFIED SMARTDNS INSTALLER (v${INSTALLER_VERSION})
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
  УСТАНОВЩИК UNIFIED SMARTDNS (v${INSTALLER_VERSION})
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
            "")
                continue
                ;;
            1)  run_launcher_exec --initial-setup || return 0 ;;
            2)
                SKIP_INITIAL_SETUP_IN_INSTALL=1
                run_launcher_exec --install || return 0
                ;;
            3)  run_launcher_exec --install-on-second-IP || return 0 ;;
            4)  run_launcher_exec --status || return 0 ;;
            5)  run_launcher_exec --test || return 0 ;;
            6)  run_launcher_exec --preflight || return 0 ;;
            7)  run_launcher_exec --preflight-second-IP || return 0 ;;
            8)  run_launcher_exec --hostname-check || return 0 ;;
            9)  run_launcher_exec --update || return 0 ;;
            10) run_launcher_exec --domain-groups || return 0 ;;
            11) run_launcher_switch_engine_submenu || return 0 ;;
            12) run_launcher_whitelist_submenu || return 0 ;;
            13) run_launcher_exec --sync-ip || return 0 ;;
            14) run_launcher_exec --change-domain || return 0 ;;
            15) run_launcher_exec --regenerate-cover || return 0 ;;
            16) run_launcher_exec --backup || return 0 ;;
            17) run_launcher_rollback_submenu || return 0 ;;
            18) run_launcher_exec --uninstall || return 0 ;;
            19) run_launcher_tgbot_submenu || return 0 ;;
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

print_help() {
    printf '%s\n' "$(tr_msg "M_0273")"
    printf_tr "HN_21"
    printf_tr "HN_22"
    printf_tr "HN_23"
    printf_tr "HN_24"
    printf_tr "HN_25"
    printf_tr "TG_HELP"
}

main() {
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

    # Route maintenance commands to container when isolated installation is selected/active
    if [[ "${CONTAINER_MODE:-0}" != "1" ]]; then
        case "$1" in
            --status|--test|--update|--domain-groups|--switch-engine|--sync-ip|--change-domain|--regenerate-cover|--backup|--rollback|--uninstall|--whitelist-status|--whitelist-toggle|--whitelist-mode|--whitelist-add|--whitelist-remove|--whitelist-flush|--install-telegram-bot|--telegram-bot-config|--telegram-bot-check|--telegram-bot-status|--telegram-bot-start|--telegram-bot-stop|--telegram-bot-restart|--telegram-bot-remove)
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
            run_preflight_second_ip 1 || exit 1
            ;;
        --install-on-second-IP|--install-on-second-ip)
            ACTION_MODE="install"
            check_root
            acquire_lock
            run_install_on_second_ip || exit 1
            ;;
        --initial-setup)
            check_root
            acquire_lock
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
            run_install
            ;;
        --switch-engine)
            ACTION_MODE="switch-engine"
            check_root
            acquire_lock
            init_logging
            run_switch_engine "${2:-}"
            ;;
        --sync-ip)
            ACTION_MODE="sync-ip"
            check_root
            acquire_lock
            init_logging
            run_sync_ip
            ;;
        --change-domain)
            ACTION_MODE="change-domain"
            check_root
            acquire_lock
            init_logging
            run_change_domain "${2:-}" || exit 1
            ;;
        --domain-groups)
            ACTION_MODE="domain-groups"
            check_root
            acquire_lock
            init_logging
            run_manage_domain_groups
            ;;
        --update)
            ACTION_MODE="update"
            check_root
            acquire_lock
            init_logging
            run_update
            ;;
        --regenerate-cover)
            ACTION_MODE="regenerate-cover"
            check_root
            acquire_lock
            init_logging
            run_regenerate_cover
            ;;
        --status)
            ACTION_MODE="status"
            check_root
            run_status
            ;;
        --test)
            ACTION_MODE="test"
            check_root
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
            run_uninstall
            ;;
        --whitelist-status)
            ACTION_MODE="whitelist"
            check_root
            run_whitelist_status
            ;;
        --whitelist-toggle)
            ACTION_MODE="whitelist"
            check_root
            acquire_lock
            init_logging
            run_whitelist_toggle "${2:-toggle}"
            ;;
        --whitelist-mode)
            ACTION_MODE="whitelist"
            check_root
            acquire_lock
            init_logging
            run_whitelist_mode "${2:-}"
            ;;
        --whitelist-add)
            ACTION_MODE="whitelist"
            check_root
            acquire_lock
            init_logging
            run_whitelist_add "${2:-}"
            ;;
        --whitelist-remove)
            ACTION_MODE="whitelist"
            check_root
            acquire_lock
            init_logging
            run_whitelist_remove "${2:-}"
            ;;
        --whitelist-flush)
            ACTION_MODE="whitelist"
            check_root
            acquire_lock
            init_logging
            run_whitelist_flush
            ;;
        --install-telegram-bot)
            ACTION_MODE="telegram-bot"
            check_root
            acquire_lock
            init_logging
            run_install_telegram_bot || exit 1
            ;;
        --telegram-bot-config)
            ACTION_MODE="telegram-bot"
            check_root
            acquire_lock
            init_logging
            run_telegram_bot_config || exit 1
            ;;
        --telegram-bot-check)
            ACTION_MODE="telegram-bot"
            check_root
            run_telegram_bot_check || exit 1
            ;;
        --telegram-bot-status)
            ACTION_MODE="telegram-bot"
            check_root
            run_telegram_bot_status || exit 1
            ;;
        --telegram-bot-start)
            ACTION_MODE="telegram-bot"
            check_root
            acquire_lock
            init_logging
            run_telegram_bot_start || exit 1
            ;;
        --telegram-bot-stop)
            ACTION_MODE="telegram-bot"
            check_root
            acquire_lock
            init_logging
            run_telegram_bot_stop || exit 1
            ;;
        --telegram-bot-restart)
            ACTION_MODE="telegram-bot"
            check_root
            acquire_lock
            init_logging
            run_telegram_bot_restart || exit 1
            ;;
        --telegram-bot-remove)
            ACTION_MODE="telegram-bot"
            check_root
            acquire_lock
            init_logging
            run_telegram_bot_remove || exit 1
            ;;
        *)
            printf_err_tr "M_0274" "$1"
            print_help
            exit 1
            ;;
    esac
}
