#!/usr/bin/env bash
# SMARTDNS_MODULE_NAME=rollback
# SMARTDNS_MODULE_API=1
# SMARTDNS_MODULE_VERSION=5.0.0-stealth
# Verified transactional rollback supporting both Caddy and legacy Nginx snapshots

perform_rollback() {
    local target_backup="${1:-}"
    if [[ -z "${target_backup}" && -f "${STATE_DIR}/latest_backup" ]]; then
        target_backup="$(cat "${STATE_DIR}/latest_backup")"
    fi
    if [[ -z "${target_backup}" || ! -d "${target_backup}" ]]; then
        log_error_tr "rollback.log" "M_0085"
        exit 1
    fi

    TRANSACTION_ACTIVE=0
    log_warn_tr "rollback.log" "M_0086" "${target_backup}"

    if command -v ufw >/dev/null 2>&1; then
        ufw allow OpenSSH >/dev/null 2>&1 || ufw allow 22/tcp >/dev/null 2>&1 || true
    fi

    if [[ -f "${target_backup}/checksums.sha256" ]]; then
        if ! (cd "${target_backup}" && sha256sum -c checksums.sha256 >/dev/null 2>&1); then
            printf '[%s] [ERROR] Rollback aborted: backup checksum verification failed in %s\n' "$(date -Is)" "${target_backup}" | tee -a "${LOG_DIR}/rollback.log" >&2
            return 1
        fi
    fi

    # Определяем целевой веб-сервер снимка (caddy или legacy nginx)
    local target_ws=""
    if [[ -f "${target_backup}/web_server.meta" ]]; then
        target_ws="$(tr -d ' \r\n' < "${target_backup}/web_server.meta" 2>/dev/null || true)"
    fi
    if [[ "${target_ws}" != "caddy" && "${target_ws}" != "nginx" ]]; then
        if [[ -f "${target_backup}/fs/etc/caddy/Caddyfile" ]]; then
            target_ws="caddy"
        elif [[ -f "${target_backup}/fs/etc/nginx/nginx.conf" ]]; then
            target_ws="nginx"
        else
            target_ws="caddy"
        fi
    fi

    # Освобождаем порты 80/443/9443/9444 от конфликтующего веб-сервера перед восстановлением
    if [[ "${target_ws}" == "nginx" ]]; then
        systemctl stop caddy.service 2>/dev/null || true
        systemctl disable caddy.service 2>/dev/null || true
    else
        systemctl stop nginx.service 2>/dev/null || true
    fi

    local restore_errors=0
    if [[ -d "${target_backup}/fs" ]]; then
        local b_path rel_path src_path dst_parent
        for b_path in /etc/caddy /etc/nginx /etc/xray /etc/oxidns /etc/adguardhome /etc/ufw \
                      /etc/sysctl.d/90-smartdns-keepalive.conf \
                      /etc/logrotate.d/smartdns-stealth \
                      /etc/systemd/system/caddy.service.d \
                      /etc/systemd/system/nginx.service.d \
                      /etc/letsencrypt/renewal-hooks/deploy/smartdns-hostname.sh \
                      /usr/local/bin/doh-ipset-watcher.sh \
                      /usr/local/bin/dot-ipset-watcher.sh \
                      /usr/local/bin/smartdns-firewall-apply.sh \
                      /usr/local/bin/smartdns-cert-deploy.sh \
                      /usr/local/bin/smartdns-hostname-cert-deploy.sh \
                      "${CERT_DIR}" "${STATE_DIR}/settings" "${DNS_ASSETS_DIR}" "${IPSET_SAVE_FILE}"; do
            rel_path="${b_path#/}"
            src_path="${target_backup}/fs/${rel_path}"
            if [[ -e "${src_path}" || -L "${src_path}" ]]; then
                dst_parent="$(dirname "${b_path}")"
                mkdir -p "${dst_parent}"
                if ! cp -a "${src_path}" "${dst_parent}/"; then
                    printf '[%s] [ERROR] Rollback failed to restore %s\n' "$(date -Is)" "${b_path}" >> "${LOG_DIR}/rollback.log"
                    restore_errors=$((restore_errors + 1))
                fi
            fi
        done
    fi

    if [[ -d "${target_backup}/systemd" ]]; then
        if ! cp -a "${target_backup}/systemd/." /etc/systemd/system/; then
            printf '[%s] [ERROR] Rollback failed to restore systemd units\n' "$(date -Is)" >> "${LOG_DIR}/rollback.log"
            restore_errors=$((restore_errors + 1))
        fi
        systemctl daemon-reload || true
    fi
    if [[ -f "${target_backup}/ipset.rules" ]] && command -v ipset >/dev/null 2>&1; then
        if ! ipset restore -! < "${target_backup}/ipset.rules" 2>>"${LOG_DIR}/rollback.log"; then
            printf '[%s] [ERROR] Rollback: ipset restore failed\n' "$(date -Is)" >> "${LOG_DIR}/rollback.log"
            restore_errors=$((restore_errors + 1))
        fi
    fi
    if [[ -f "${target_backup}/iptables.v4" ]] && command -v iptables-restore >/dev/null 2>&1; then
        if ! iptables-restore < "${target_backup}/iptables.v4" 2>>"${LOG_DIR}/rollback.log"; then
            printf '[%s] [ERROR] Rollback: iptables-restore failed\n' "$(date -Is)" >> "${LOG_DIR}/rollback.log"
            restore_errors=$((restore_errors + 1))
        fi
    fi
    if [[ -f "${target_backup}/iptables.v6" ]] && command -v ip6tables-restore >/dev/null 2>&1; then
        if ! ip6tables-restore < "${target_backup}/iptables.v6" 2>>"${LOG_DIR}/rollback.log"; then
            printf '[%s] [ERROR] Rollback: ip6tables-restore failed\n' "$(date -Is)" >> "${LOG_DIR}/rollback.log"
            restore_errors=$((restore_errors + 1))
        fi
    fi

    local restored_engine="oxidns"
    if [[ -f "${SETTINGS_FILE}" ]]; then
        restored_engine="$(awk -F'"' '/^DNS_ENGINE=/ {print $2}' "${SETTINGS_FILE}" 2>/dev/null || echo "oxidns")"
    fi

    if [[ "${restored_engine}" == "adguardhome" ]]; then
        chown -R adguard:xray "${DNS_ASSETS_DIR}" "${XRAY_RULES_DIR}" 2>/dev/null || true
        systemctl disable --now oxidns.service 2>/dev/null || true
        systemctl enable --now adguardhome.service 2>/dev/null || true
    else
        chown -R oxidns:xray "${DNS_ASSETS_DIR}" "${XRAY_RULES_DIR}" 2>/dev/null || true
        systemctl disable --now adguardhome.service 2>/dev/null || true
        systemctl enable --now oxidns.service 2>/dev/null || true
    fi

    wait_for_dns_backend_ready "${restored_engine}" || true

    if [[ "${target_ws}" == "nginx" ]]; then
        if command -v nginx >/dev/null 2>&1 && nginx -t >/dev/null 2>&1; then
            systemctl enable nginx.service 2>/dev/null || true
            systemctl restart nginx.service 2>/dev/null || true
        else
            printf '[%s] [ERROR] Rollback: nginx -t validation failed after restore\n' "$(date -Is)" >> "${LOG_DIR}/rollback.log"
            restore_errors=$((restore_errors + 1))
        fi
    else
        local caddy_bin
        caddy_bin="$(command -v caddy 2>/dev/null || echo /usr/bin/caddy)"
        if [[ -x "${caddy_bin}" ]] && "${caddy_bin}" validate --config "${CADDY_CONF_FILE}" --adapter caddyfile >/dev/null 2>&1; then
            systemctl enable caddy.service 2>/dev/null || true
            systemctl restart caddy.service 2>/dev/null || true
        else
            printf '[%s] [ERROR] Rollback: caddy validate failed after restore\n' "$(date -Is)" >> "${LOG_DIR}/rollback.log"
            restore_errors=$((restore_errors + 1))
        fi
    fi

    for svc in xray doh-ipset-watcher dot-ipset-watcher; do
        if systemctl list-unit-files "${svc}.service" >/dev/null 2>&1; then
            systemctl restart "${svc}" 2>/dev/null || true
        fi
    done

    log_info_tr "rollback.log" "M_0087" "${target_backup}" "${restored_engine} (${target_ws})"
    if [[ "${restore_errors}" -gt 0 ]]; then
        printf '[%s] [WARN] Rollback completed with %d restore error(s); inspect %s/rollback.log\n' "$(date -Is)" "${restore_errors}" "${LOG_DIR}" | tee -a "${LOG_DIR}/rollback.log" >&2
        return 1
    fi
}
