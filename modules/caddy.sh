#!/usr/bin/env bash
# SMARTDNS_MODULE_NAME=caddy
# SMARTDNS_MODULE_API=1
# SMARTDNS_MODULE_VERSION=5.0.0-stealth
# Official Caddy (>= 2.7.0) web server, reverse proxy, PROXY protocol & safe reload

caddy_get_bin() {
    local unit_exec="" bin_path=""
    if command -v systemctl >/dev/null 2>&1; then
        unit_exec="$(systemctl show -p ExecStart --value caddy.service 2>/dev/null || true)"
        if [[ "${unit_exec}" =~ path=([^[:space:];]+) ]]; then
            bin_path="${BASH_REMATCH[1]}"
        fi
    fi
    if [[ -n "${bin_path}" && -x "${bin_path}" ]]; then
        printf '%s' "${bin_path}"
        return 0
    fi
    if command -v caddy >/dev/null 2>&1; then
        command -v caddy
        return 0
    fi
    for bin_path in /usr/bin/caddy /usr/local/bin/caddy; do
        if [[ -x "${bin_path}" ]]; then
            printf '%s' "${bin_path}"
            return 0
        fi
    done
    printf '/usr/bin/caddy'
    return 1
}

caddy_get_version() {
    local caddy_bin raw_ver
    caddy_bin="$(caddy_get_bin 2>/dev/null || echo /usr/bin/caddy)"
    if [[ ! -x "${caddy_bin}" ]]; then
        printf 'unknown'
        return 1
    fi
    raw_ver="$("${caddy_bin}" version 2>/dev/null | awk '{print $1}' | sed 's/^v//')"
    printf '%s' "${raw_ver:-unknown}"
}

caddy_version_ge_270() {
    local ver="${1:-}"
    [[ "${ver}" =~ ^[0-9]+\.[0-9]+(\.[0-9]+)? ]] || return 1
    if command -v dpkg >/dev/null 2>&1; then
        dpkg --compare-versions "${ver}" ge "2.7.0"
        return $?
    fi
    awk -v v="${ver}" 'BEGIN {
        split(v, a, /[.+-]/);
        if ((a[1]+0) > 2) exit 0;
        if ((a[1]+0) == 2 && (a[2]+0) >= 7) exit 0;
        exit 1;
    }'
}

caddy_validate_config() {
    local cfg_file="${1:-${CADDY_CONF_FILE}}"
    local caddy_bin
    caddy_bin="$(caddy_get_bin)" || {
        log_error "installation.log" "Caddy binary not found for configuration validation."
        return 1
    }
    "${caddy_bin}" validate --config "${cfg_file}" --adapter caddyfile
}

caddy_safe_reload() {
    local caddy_bin
    caddy_bin="$(caddy_get_bin)" || return 1
    if ! "${caddy_bin}" validate --config "${CADDY_CONF_FILE}" --adapter caddyfile >/dev/null 2>&1; then
        log_error "installation.log" "Caddy validation failed before reload; active service untouched."
        return 1
    fi
    if systemctl is-active --quiet caddy.service 2>/dev/null; then
        systemctl reload caddy.service
    else
        systemctl restart caddy.service
    fi
}

install_caddy_package() {
    log_info "installation.log" "Installing official Caddy (>= 2.7.0) from official Cloudsmith stable repository..."
    umask 022
    export DEBIAN_FRONTEND=noninteractive
    export NEEDRESTART_MODE=l
    export NEEDRESTART_SUSPEND=1

    backup_file_before_modify "/usr/share/keyrings/caddy-stable-archive-keyring.gpg" "caddy" || return 1
    backup_file_before_modify "/etc/apt/sources.list.d/caddy-stable.list" "caddy" || return 1
    backup_file_before_modify "/etc/apt/preferences.d/99caddy-official" "caddy" || return 1
    backup_file_before_modify "${CADDY_CONF_FILE}" "caddy" || return 1

    install -d -m 0755 /usr/share/keyrings
    if [[ ! -s /usr/share/keyrings/caddy-stable-archive-keyring.gpg ]]; then
        curl -fsSL --retry 3 --connect-timeout 15 \
            https://dl.cloudsmith.io/public/caddy/stable/gpg.key \
            | gpg --dearmor --yes -o /usr/share/keyrings/caddy-stable-archive-keyring.gpg
        chmod 0644 /usr/share/keyrings/caddy-stable-archive-keyring.gpg
    fi

    cat > /etc/apt/sources.list.d/caddy-stable.list <<'EOF_CADDY_REPO'
deb [signed-by=/usr/share/keyrings/caddy-stable-archive-keyring.gpg] https://dl.cloudsmith.io/public/caddy/stable/deb/debian any-version main
EOF_CADDY_REPO
    chmod 0644 /etc/apt/sources.list.d/caddy-stable.list

    cat > /etc/apt/preferences.d/99caddy-official <<'EOF_CADDY_PIN'
Package: caddy
Pin: origin dl.cloudsmith.io
Pin-Priority: 900
EOF_CADDY_PIN
    chmod 0644 /etc/apt/preferences.d/99caddy-official

    # Защита от автостарта caddy.service на портах 80/443 во время apt install (критично при миграции с Nginx)
    local created_policy_rc=0
    if [[ ! -e /usr/sbin/policy-rc.d ]]; then
        printf '#!/bin/sh\nexit 101\n' > /usr/sbin/policy-rc.d
        chmod 0755 /usr/sbin/policy-rc.d
        created_policy_rc=1
    fi

    local apt_rc=0
    apt-get update -y -q && apt-get install -y -q caddy || apt_rc=$?

    if [[ "${created_policy_rc}" -eq 1 ]]; then
        rm -f /usr/sbin/policy-rc.d
    fi
    umask 027

    if [[ "${apt_rc}" -ne 0 ]]; then
        log_error "installation.log" "Failed to install official Caddy package (apt rc=${apt_rc})."
        return 1
    fi

    if ! id -u caddy >/dev/null 2>&1; then
        useradd --system --no-create-home --shell /usr/sbin/nologin caddy
    fi
    if getent group ssl-smartdns >/dev/null 2>&1; then
        usermod -aG ssl-smartdns caddy
    fi

    CADDY_INSTALLED_VER="$(caddy_get_version)"
    if ! caddy_version_ge_270 "${CADDY_INSTALLED_VER}"; then
        log_error "installation.log" "Installed Caddy version '${CADDY_INSTALLED_VER}' is older than 2.7.0 (native proxy_protocol required)."
        return 1
    fi

    log_info_tr "installation.log" "M_0089" "${CADDY_INSTALLED_VER}"
    if declare -F check_reboot_required >/dev/null 2>&1; then
        check_reboot_required 1 || true
    fi
}

caddy_install_systemd_hardening() {
    local caddy_bin
    caddy_bin="$(caddy_get_bin 2>/dev/null || echo /usr/bin/caddy)"
    backup_file_before_modify "/etc/systemd/system/caddy.service.d/hardening.conf" "caddy" || return 1
    install -d -m 0755 /etc/systemd/system/caddy.service.d
    cat > /etc/systemd/system/caddy.service.d/hardening.conf <<EOF_CADDY_HARDEN
[Unit]
After=network-online.target smartdns-firewall.service

[Service]
ExecStartPre=${caddy_bin} validate --config ${CADDY_CONF_FILE} --adapter caddyfile
SupplementaryGroups=ssl-smartdns
NoNewPrivileges=true
PrivateTmp=true
ProtectHome=true
ProtectKernelTunables=true
ProtectKernelModules=true
ProtectControlGroups=true
RestrictSUIDSGID=true
LockPersonality=true
ReadWritePaths=${CADDY_LOG_DIR} /var/lib/caddy
ReadOnlyPaths=/etc/caddy ${CERT_DIR} ${WEB_ROOT}
EOF_CADDY_HARDEN
    chmod 0644 /etc/systemd/system/caddy.service.d/hardening.conf
}

configure_caddy() {
    log_info_tr "installation.log" "M_0140"

    if ! id -u caddy >/dev/null 2>&1; then
        useradd --system --no-create-home --shell /usr/sbin/nologin caddy
    fi
    if getent group ssl-smartdns >/dev/null 2>&1; then
        usermod -aG ssl-smartdns caddy
    fi

    install -d -m 0750 -o root -g caddy "$(dirname -- "${CADDY_CONF_FILE}")"
    install -d -m 0750 -o caddy -g adm "${CADDY_LOG_DIR}"
    touch "${CADDY_DOH_AUTH_LOG}" "${CADDY_LOG_DIR}/access.log"
    chown caddy:adm "${CADDY_DOH_AUTH_LOG}" "${CADDY_LOG_DIR}/access.log"
    chmod 0640 "${CADDY_DOH_AUTH_LOG}" "${CADDY_LOG_DIR}/access.log"

    if [[ -z "${DOH_PATH:-}" && -f "${SECRETS_FILE}" ]]; then
        # shellcheck disable=SC1091
        source "${SECRETS_FILE}"
    fi
    ensure_web_auth_caddy_snippet "${WEB_ROOT}" "${WEB_AUTH_SNIPPET_FILE}"

    local acme_http01_block=""
    if is_hostname_profile; then
        validate_safe_abs_path "${HOSTNAME_ACME_WEBROOT}" || return 1
        acme_http01_block="
    handle /.well-known/acme-challenge/* {
        root * ${HOSTNAME_ACME_WEBROOT}
        header Content-Type \"text/plain\"
        file_server
    }"
    fi

    local tmp_cfg="${CADDY_CONF_FILE}.tmp.$$"
    cat > "${tmp_cfg}" <<EOF_CADDY
# Managed by Unified SmartDNS Installer (v${INSTALLER_VERSION})
# Official Caddy >= 2.7.0: Cover Site + DoH + Web-Auth + PROXY protocol on 127.0.0.1:9444
{
    auto_https off
    admin off
    persist_config off

    servers 127.0.0.1:9444 {
        listener_wrappers {
            proxy_protocol {
                timeout 5s
                allow 127.0.0.1/32
                fallback_policy reject
            }
            tls
        }
    }

    log default {
        exclude http.log.access
    }

    log access_sink {
        output file ${CADDY_LOG_DIR}/access.log {
            roll_size 10mb
            roll_keep 5
        }
        include http.log.access
        exclude http.log.access.web_auth http.log.access.doh_auth
        format filter {
            wrap json
            fields {
                request>uri delete
                request>raw_uri delete
                request>headers>Cookie delete
                request>headers>Authorization delete
            }
        }
    }

    log doh_auth_sink {
        output file ${CADDY_DOH_AUTH_LOG} {
            roll_size 10mb
            roll_keep 5
        }
        include http.log.access.web_auth http.log.access.doh_auth
        format filter {
            wrap json
            fields {
                request>uri delete
                request>raw_uri delete
                request>headers>Cookie delete
                request>headers>Authorization delete
            }
        }
    }
}

(smartdns_https_site) {
    tls ${CERT_DIR}/fullchain.pem ${CERT_DIR}/privkey.pem {
        protocols tls1.2 tls1.3
    }

    log

    header {
        Strict-Transport-Security "max-age=63072000; includeSubDomains"
        X-Content-Type-Options "nosniff"
        X-Frame-Options "DENY"
        Referrer-Policy "no-referrer"
        Content-Security-Policy "default-src 'self'; style-src 'self'; img-src 'self' data:; script-src 'none'; object-src 'none'"
        -Server
    }

    root * ${WEB_ROOT}

    # Secret Browser Bookmark Endpoint for one-tap Wi-Fi IP authorization
    handle /auth/${DOH_PATH} {
        @web_auth_ok method GET HEAD
        handle @web_auth_ok {
            log_name web_auth
            header {
                Strict-Transport-Security "max-age=63072000; includeSubDomains"
                X-Content-Type-Options "nosniff"
                X-Frame-Options "DENY"
                Referrer-Policy "no-referrer"
                Content-Security-Policy "default-src 'self'; style-src 'self'; img-src 'self' data:; script-src 'none'; object-src 'none'"
                Cache-Control "no-store, no-cache, must-revalidate, max-age=0"
                Pragma "no-cache"
                X-Robots-Tag "noindex, nofollow"
                Content-Type "text/html; charset=utf-8"
                -Server
            }
            import ${WEB_AUTH_SNIPPET_FILE}
        }
        handle {
            error 404
        }
    }

    # Secret DoH Endpoint disguised inside root domain
    handle /resolve/${DOH_PATH} {
        @doh_get {
            method GET
            vars_regexp doh_dns {query.dns} ^[A-Za-z0-9_=-]{12,2048}\$
        }
        @doh_post {
            method POST
            header_regexp Content-Type (?i)^application/dns-message
        }
        handle @doh_get {
            log_name doh_auth
            rewrite * /dns-query
            reverse_proxy 127.0.0.1:8053 {
                header_down -Server
                header_down -X-Powered-By
            }
        }
        handle @doh_post {
            log_name doh_auth
            rewrite * /dns-query
            reverse_proxy 127.0.0.1:8053 {
                header_down -Server
                header_down -X-Powered-By
            }
        }
        handle {
            error 404
        }
    }

    handle /404.html {
        error 404
    }

    handle {
        file_server
    }

    handle_errors {
        @is_404 expression \`{err.status_code} == 404\`
        handle @is_404 {
            rewrite * /404.html
            file_server
        }
    }
}

:80 {
    @gen204 path /generate_204 /gen_204
    handle @gen204 {
        respond "" 204
    }${acme_http01_block}
    handle {
        redir https://{host}{uri} 301
    }
}

https://:9443 {
    import smartdns_https_site
}

https://:9444 {
    bind 127.0.0.1
    import smartdns_https_site
}
EOF_CADDY

    chown root:caddy "${tmp_cfg}"
    chmod 0640 "${tmp_cfg}"

    # Строгая валидация конфигурации ДО применения изменений
    if ! caddy_validate_config "${tmp_cfg}"; then
        rm -f "${tmp_cfg}"
        log_error "installation.log" "Caddyfile validation failed; previous configuration preserved."
        return 1
    fi

    local prev_cfg="${CADDY_CONF_FILE}.prev.$$"
    local had_prev=0
    if [[ -f "${CADDY_CONF_FILE}" ]]; then
        cp -a "${CADDY_CONF_FILE}" "${prev_cfg}"
        had_prev=1
    fi

    backup_file_before_modify "${CADDY_CONF_FILE}" "caddy" || { rm -f "${tmp_cfg}" "${prev_cfg}"; return 1; }
    mv -f "${tmp_cfg}" "${CADDY_CONF_FILE}"

    # Если служба Caddy уже активна — сразу выполняем reload с автооткатом при сбое
    if systemctl is-active --quiet caddy.service 2>/dev/null; then
        if ! systemctl reload caddy.service; then
            log_error "installation.log" "Caddy reload failed; rolling back to previous Caddyfile."
            if [[ "${had_prev}" -eq 1 ]]; then
                mv -f "${prev_cfg}" "${CADDY_CONF_FILE}"
                systemctl reload caddy.service 2>/dev/null || true
            fi
            return 1
        fi
    fi

    rm -f "${prev_cfg}"
    WEB_SERVER="caddy"
}

configure_logrotate() {
    install -d -m 0755 /etc/logrotate.d
    cat > /etc/logrotate.d/smartdns-stealth.tmp <<'EOF_LOGROTATE'
/var/log/xray/access.log /var/log/xray/error.log {
    daily
    maxsize 10M
    rotate 5
    missingok
    notifempty
    compress
    delaycompress
    copytruncate
    su xray xray
}

/var/log/caddy/doh-auth.log /var/log/caddy/access.log {
    daily
    maxsize 10M
    rotate 5
    missingok
    notifempty
    compress
    delaycompress
    copytruncate
    su caddy adm
}

/var/log/oxidns-installer/*.log /var/log/smartdns-tgbot/*.log {
    weekly
    maxsize 10M
    rotate 4
    missingok
    notifempty
    compress
    delaycompress
    copytruncate
    su root root
}
EOF_LOGROTATE
    chown root:root /etc/logrotate.d/smartdns-stealth.tmp
    chmod 0644 /etc/logrotate.d/smartdns-stealth.tmp
    mv -f /etc/logrotate.d/smartdns-stealth.tmp /etc/logrotate.d/smartdns-stealth
}

caddy_detect_legacy_nginx() {
    if systemctl is-active --quiet nginx.service 2>/dev/null; then
        return 0
    fi
    if [[ -f /etc/systemd/system/nginx.service.d/hardening.conf ]]; then
        return 0
    fi
    if [[ -f /etc/nginx/nginx.conf ]] && grep -q 'doh-auth.log' /etc/nginx/nginx.conf 2>/dev/null; then
        return 0
    fi
    if [[ "${WEB_SERVER:-}" == "nginx" ]]; then
        return 0
    fi
    return 1
}

caddy_cleanup_legacy_nginx_post_migration() {
    log_info "update.log" "Cleaning up SmartDNS-managed legacy Nginx artifacts after verified Caddy migration..."

    systemctl stop nginx.service 2>/dev/null || true
    systemctl disable nginx.service 2>/dev/null || true

    rm -f /etc/systemd/system/nginx.service.d/hardening.conf 2>/dev/null || true
    rmdir /etc/systemd/system/nginx.service.d 2>/dev/null || true
    rm -f /etc/nginx/smartdns-web-auth.conf \
          /etc/apt/sources.list.d/nginx-official.list \
          /etc/apt/preferences.d/99nginx-official \
          /etc/apt/keyrings/nginx-archive-keyring.gpg \
          /var/log/nginx/doh-auth.log \
          /var/log/nginx/dot-auth.log 2>/dev/null || true
    gpasswd -d www-data ssl-smartdns >/dev/null 2>&1 || true

    if [[ -f "${INITIAL_BACKUP_DIR}/preinstall-packages.list" ]] \
        && grep -qx 'nginx' "${INITIAL_BACKUP_DIR}/preinstall-packages.list" 2>/dev/null; then
        # Nginx был установлен до SmartDNS: не удаляем пакет, оставляем остановленным без конфликта портов
        log_info "update.log" "Nginx was present prior to SmartDNS; package kept installed (disabled to avoid port 80/443 conflict)."
    else
        if dpkg -s nginx >/dev/null 2>&1; then
            export DEBIAN_FRONTEND=noninteractive
            apt-get remove -y -q nginx >/dev/null 2>&1 || true
            log_info "update.log" "Removed SmartDNS-installed legacy nginx package."
        fi
    fi

    if declare -F manifest_remove_component_entries >/dev/null 2>&1; then
        manifest_remove_component_entries "nginx" || true
    fi
    systemctl daemon-reload 2>/dev/null || true
}
