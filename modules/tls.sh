#!/usr/bin/env bash
# SMARTDNS_MODULE_NAME=tls
# SMARTDNS_MODULE_API=1
# SMARTDNS_MODULE_VERSION=5.0.0-stealth
# Cloudflare DNS-01 (acme.sh) and Provider Hostname (Certbot) TLS lifecycle

detect_install_profile_from_context() {
    if [[ -n "${INSTALL_PROFILE:-}" ]]; then
        INSTALL_PROFILE="${INSTALL_PROFILE,,}"
        if [[ "${INSTALL_PROFILE}" != "cloudflare" && "${INSTALL_PROFILE}" != "hostname" ]]; then
            printf_err_tr "HN_PROFILE_BAD" "${INSTALL_PROFILE}"
            return 1
        fi
        return 0
    fi

    if [[ -f "${SETTINGS_FILE}" ]]; then
        local saved_prof saved_tls saved_dns
        saved_prof="$(awk -F'"' '/^INSTALL_PROFILE=/ {print $2; exit}' "${SETTINGS_FILE}" 2>/dev/null || true)"
        saved_tls="$(awk -F'"' '/^TLS_MODE=/ {print $2; exit}' "${SETTINGS_FILE}" 2>/dev/null || true)"
        saved_dns="$(awk -F'"' '/^DNS_PROVIDER=/ {print $2; exit}' "${SETTINGS_FILE}" 2>/dev/null || true)"
        if [[ "${saved_prof}" == "hostname" || "${saved_tls}" == "existing-certbot" || "${saved_dns}" == "external" ]]; then
            INSTALL_PROFILE="hostname"
            return 0
        fi
        if [[ "${saved_prof}" == "cloudflare" ]]; then
            INSTALL_PROFILE="cloudflare"
            return 0
        fi
    fi

    if [[ -n "${PROVIDER_HOSTNAME:-}" ]]; then
        INSTALL_PROFILE="hostname"
        return 0
    fi
    return 0
}

prompt_install_profile_choice() {
    detect_install_profile_from_context || return 1
    if [[ -n "${INSTALL_PROFILE:-}" ]]; then
        return 0
    fi
    if [[ ! -t 0 ]]; then
        INSTALL_PROFILE="cloudflare"
        return 0
    fi
    local pchoice=""
    while true; do
        read_tr "HN_PROFILE_MENU" pchoice
        pchoice="${pchoice//$'\r'/}"
        pchoice="${pchoice:-1}"
        case "${pchoice}" in
            1)
                INSTALL_PROFILE="cloudflare"
                return 0
                ;;
            2)
                INSTALL_PROFILE="hostname"
                return 0
                ;;
            *)
                printf_tr "M_0042"
                ;;
        esac
    done
}

initialize_hostname_profile() {
    # Explicit environment inputs override settings saved by an earlier install.
    local input_host="${PROVIDER_HOSTNAME:-}"
    local input_v4="${PUBLIC_IPV4:-}"
    local input_v6="${PUBLIC_IPV6-}"
    local has_input_v6="${PUBLIC_IPV6+x}"
    local input_cert="${HOSTNAME_CERT_LINEAGE:-}"
    local input_webroot="${HOSTNAME_ACME_WEBROOT:-}"
    local input_renewal="${HOSTNAME_RENEWAL_CONF:-}"
    local path=""

    if [[ -f "${SETTINGS_FILE}" ]]; then
        load_settings_safely "${SETTINGS_FILE}" || return 1
        restore_hostname_profile
    else
        # Fresh hostname profile must never silently inherit auto-detected interface IPs
        # (such as ULA/private IPv6 or NAT IPv4) populated earlier by detect_environment().
        ROOT_DOMAIN=""
        PROVIDER_HOSTNAME=""
        PUBLIC_IPV4=""
        PUBLIC_IPV6=""
        SERVER_IPV4=""
        SERVER_IPV6=""
    fi

    if [[ -n "${input_host}" && -n "${ROOT_DOMAIN:-}" ]]; then
        local norm_in="${input_host,,}"
        norm_in="${norm_in%.}"
        local norm_root="${ROOT_DOMAIN,,}"
        norm_root="${norm_root%.}"
        if [[ "${norm_in}" != "${norm_root}" ]]; then
            printf_err_tr "HN_04" "${ROOT_DOMAIN}"
            return 1
        fi
    fi

    PROVIDER_HOSTNAME="${input_host:-${PROVIDER_HOSTNAME:-${ROOT_DOMAIN:-}}}"
    PUBLIC_IPV4="${input_v4:-${PUBLIC_IPV4:-${SERVER_IPV4:-}}}"

    local prompted_interactive=0
    if [[ -t 0 ]]; then
        if [[ -z "${PROVIDER_HOSTNAME}" ]]; then
            read_tr "HN_HOST" PROVIDER_HOSTNAME
            prompted_interactive=1
        fi
        if [[ -z "${PUBLIC_IPV4}" ]]; then
            read_tr "HN_IPV4" PUBLIC_IPV4
            prompted_interactive=1
        fi
        if [[ "${prompted_interactive}" -eq 1 && -z "${has_input_v6}" && -z "${PUBLIC_IPV6:-}" && -z "${SERVER_IPV6:-}" && ! -f "${SETTINGS_FILE}" ]]; then
            read_tr "HN_IPV6" input_v6
            has_input_v6="x"
        fi
    fi

    PROVIDER_HOSTNAME="${PROVIDER_HOSTNAME//$'\r'/}"
    PUBLIC_IPV4="${PUBLIC_IPV4//$'\r'/}"
    input_v6="${input_v6//$'\r'/}"

    if [[ -z "${PROVIDER_HOSTNAME}" || -z "${PUBLIC_IPV4}" ]]; then
        printf_err_tr "HN_05"
        return 1
    fi

    PROVIDER_HOSTNAME="${PROVIDER_HOSTNAME,,}"
    PROVIDER_HOSTNAME="${PROVIDER_HOSTNAME%.}"
    if ! validate_domain_syntax "${PROVIDER_HOSTNAME}"; then
        printf_err_tr "HN_06"
        return 1
    fi
    if ! validate_single_ipv4 "${PUBLIC_IPV4}"; then
        printf_err_tr "HN_07"
        return 1
    fi

    if [[ -n "${has_input_v6}" ]]; then
        PUBLIC_IPV6="${input_v6}"
    else
        PUBLIC_IPV6="${PUBLIC_IPV6:-${SERVER_IPV6:-}}"
    fi
    if [[ -n "${PUBLIC_IPV6}" ]]; then
        if ! validate_strict_ipv6 "${PUBLIC_IPV6}"; then
            printf_err_tr "HN_08"
            return 1
        fi
    fi

    # A different hostname gets its own default paths, not the previous lineage.
    if [[ -n "${input_host}" && "${PROVIDER_HOSTNAME}" != "${ROOT_DOMAIN:-}" ]]; then
        HOSTNAME_CERT_LINEAGE="${input_cert:-/etc/letsencrypt/live/${PROVIDER_HOSTNAME}}"
        HOSTNAME_ACME_WEBROOT="${input_webroot:-/var/www/${PROVIDER_HOSTNAME}}"
        HOSTNAME_RENEWAL_CONF="${input_renewal:-/etc/letsencrypt/renewal/${HOSTNAME_CERT_LINEAGE##*/}.conf}"
    else
        HOSTNAME_CERT_LINEAGE="${input_cert:-${HOSTNAME_CERT_LINEAGE:-/etc/letsencrypt/live/${PROVIDER_HOSTNAME}}}"
        HOSTNAME_ACME_WEBROOT="${input_webroot:-${HOSTNAME_ACME_WEBROOT:-/var/www/${PROVIDER_HOSTNAME}}}"
        HOSTNAME_RENEWAL_CONF="${input_renewal:-${HOSTNAME_RENEWAL_CONF:-/etc/letsencrypt/renewal/${HOSTNAME_CERT_LINEAGE##*/}.conf}}"
    fi

    HOSTNAME_CERT_LINEAGE="${HOSTNAME_CERT_LINEAGE%/}"
    HOSTNAME_ACME_WEBROOT="${HOSTNAME_ACME_WEBROOT%/}"

    for path in "${HOSTNAME_CERT_LINEAGE}" "${HOSTNAME_ACME_WEBROOT}" "${HOSTNAME_RENEWAL_CONF}"; do
        if ! validate_safe_abs_path "${path}"; then
            printf_err_tr "HN_09" "${path}"
            return 1
        fi
    done

    INSTALL_PROFILE="hostname"
    DNS_PROVIDER="external"
    TLS_MODE="existing-certbot"
    ROOT_DOMAIN="${PROVIDER_HOSTNAME}"
    DOH_HOST="${PROVIDER_HOSTNAME}"
    DOT_HOST="${PROVIDER_HOSTNAME}"
    SERVER_IPV4="${PUBLIC_IPV4}"
    SERVER_IPV6="${PUBLIC_IPV6}"
    HAS_IPV6=0
    if [[ -n "${PUBLIC_IPV6}" ]]; then
        HAS_IPV6=1
    fi

    HOSTNAME_PROFILE=()
    local key
    for key in INSTALL_PROFILE DNS_PROVIDER TLS_MODE PROVIDER_HOSTNAME PUBLIC_IPV4 PUBLIC_IPV6 \
               HOSTNAME_CERT_LINEAGE HOSTNAME_ACME_WEBROOT HOSTNAME_RENEWAL_CONF \
               ROOT_DOMAIN DOH_HOST DOT_HOST SERVER_IPV4 SERVER_IPV6 HAS_IPV6; do
        HOSTNAME_PROFILE["${key}"]="${!key}"
    done
    HOSTNAME_PROFILE_READY=1
    return 0
}

restore_hostname_profile() {
    [[ "${HOSTNAME_PROFILE_READY:-0}" == "1" ]] || return 0
    local key
    for key in "${!HOSTNAME_PROFILE[@]}"; do
        printf -v "${key}" '%s' "${HOSTNAME_PROFILE[${key}]}"
    done
}

validate_hostname_profile() {
    if [[ "${ROOT_DOMAIN:-}" != "${PROVIDER_HOSTNAME:-}" || "${DOT_HOST:-}" != "${ROOT_DOMAIN:-}" ]]; then
        printf_err_tr "HN_10" "${PROVIDER_HOSTNAME:-unknown}"
        return 1
    fi
    return 0
}

verify_provider_hostname_dns() {
    local target_ipv4="$1"
    local target_ipv6="${2:-}"
    local resolver records

    validate_hostname_profile || return 1
    validate_single_ipv4 "${target_ipv4}" || return 1
    if [[ -n "${target_ipv6}" ]]; then
        validate_strict_ipv6 "${target_ipv6}" || return 1
    fi

    for resolver in 1.1.1.1 8.8.8.8; do
        if ! records="$(dig +time=5 +tries=1 +short @"${resolver}" A "${ROOT_DOMAIN}" 2>/dev/null)"; then
            printf_err_tr "HN_11" "${ROOT_DOMAIN}" "${target_ipv4}" "${resolver}" "dig-error"
            return 1
        fi
        records="$(printf '%s\n' "${records}" | awk 'NF' | sort -u | paste -sd ',' -)"
        if [[ "${records}" != "${target_ipv4}" ]]; then
            printf_err_tr "HN_11" "${ROOT_DOMAIN}" "${target_ipv4}" "${resolver}" "${records:-empty}"
            return 1
        fi

        if ! records="$(dig +time=5 +tries=1 +short @"${resolver}" AAAA "${ROOT_DOMAIN}" 2>/dev/null)"; then
            printf_err_tr "HN_12" "dig-error" "${target_ipv6:-none}" "${resolver}"
            return 1
        fi
        records="$(printf '%s\n' "${records}" | awk 'NF' | sort -u | paste -sd ',' -)"
        if [[ -n "${target_ipv6}" ]]; then
            if [[ "${records}" != "${target_ipv6}" ]]; then
                printf_err_tr "HN_12" "${records:-empty}" "${target_ipv6}" "${resolver}"
                return 1
            fi
        elif [[ -n "${records}" ]]; then
            printf_err_tr "HN_12" "${records}" "none" "${resolver}"
            return 1
        fi
    done
    printf_tr "HN_13"
    return 0
}

verify_hostname_source_certificate() {
    local lineage="${HOSTNAME_CERT_LINEAGE}"
    local cert_hash key_hash

    [[ -s "${lineage}/fullchain.pem" && -s "${lineage}/privkey.pem" && -s "${lineage}/cert.pem" && -s "${lineage}/chain.pem" ]] || return 1
    openssl x509 -in "${lineage}/fullchain.pem" -noout -checkend 86400 >/dev/null 2>&1 || return 1

    cert_hash="$(openssl x509 -in "${lineage}/fullchain.pem" -pubkey -noout 2>/dev/null | openssl pkey -pubin -outform DER 2>/dev/null | sha256sum | awk '{print $1}')" || return 1
    key_hash="$(openssl pkey -in "${lineage}/privkey.pem" -pubout -outform DER 2>/dev/null | sha256sum | awk '{print $1}')" || return 1
    if [[ -z "${cert_hash}" || "${cert_hash}" != "${key_hash}" ]]; then
        printf_err_tr "HN_14"
        return 1
    fi

    openssl verify -CAfile /etc/ssl/certs/ca-certificates.crt \
        -verify_hostname "${PROVIDER_HOSTNAME}" \
        -untrusted "${lineage}/chain.pem" "${lineage}/cert.pem" >/dev/null 2>&1 || return 1
    return 0
}

run_hostname_check() {
    ROOT_DOMAIN="${PROVIDER_HOSTNAME}"
    DOH_HOST="${PROVIDER_HOSTNAME}"
    DOT_HOST="${PROVIDER_HOSTNAME}"

    local critical=0
    local warnings=0
    local lineage="${HOSTNAME_CERT_LINEAGE}"
    local webroot="${HOSTNAME_ACME_WEBROOT}"
    local renewal_conf="${HOSTNAME_RENEWAL_CONF}"

    _hc_ok()   { printf '[  OK  ] %s\n' "$1"; }
    _hc_warn() { printf '[ WARN ] %s\n' "$1"; warnings=$((warnings + 1)); }
    _hc_crit() { printf '[ CRIT ] %s\n' "$1"; critical=$((critical + 1)); }

    printf '==============================================================================\n'
    printf_tr "HN_CHECK_BANNER"
    printf '==============================================================================\n'
    printf '  PROVIDER_HOSTNAME     : %s\n' "${PROVIDER_HOSTNAME}"
    printf '  PUBLIC_IPV4           : %s\n' "${PUBLIC_IPV4}"
    printf '  PUBLIC_IPV6           : %s\n' "${PUBLIC_IPV6:-disabled}"
    printf '  HOSTNAME_CERT_LINEAGE : %s\n' "${lineage}"
    printf '  HOSTNAME_ACME_WEBROOT : %s\n' "${webroot}"
    printf '  HOSTNAME_RENEWAL_CONF : %s\n' "${renewal_conf}"
    printf -- '------------------------------------------------------------------------------\n'

    # 1-3. Public DNS A / AAAA and IP matching
    if verify_provider_hostname_dns "${PUBLIC_IPV4}" "${PUBLIC_IPV6:-}" >/dev/null 2>&1; then
        _hc_ok "DNS A/AAAA records match ${PUBLIC_IPV4}${PUBLIC_IPV6:+ / ${PUBLIC_IPV6}} on 1.1.1.1 & 8.8.8.8"
    else
        _hc_crit "DNS A/AAAA mismatch for ${PROVIDER_HOSTNAME} (expected IPv4=${PUBLIC_IPV4}, IPv6=${PUBLIC_IPV6:-none})"
    fi

    # 10-11. Required files, directories, and permissions
    local files_ok=1
    local req_f
    for req_f in "${lineage}/fullchain.pem" "${lineage}/privkey.pem" "${lineage}/cert.pem" "${lineage}/chain.pem"; do
        if [[ ! -s "${req_f}" || ! -r "${req_f}" ]]; then
            _hc_crit "Missing or unreadable certificate file: ${req_f}"
            files_ok=0
        fi
    done
    if [[ "${files_ok}" -eq 1 ]]; then
        _hc_ok "Certificate lineage files exist and are readable (${lineage})"
        local key_mode
        key_mode="$(stat -L -c '%a' "${lineage}/privkey.pem" 2>/dev/null || echo '')"
        if [[ -n "${key_mode}" && "${key_mode: -1}" != "0" ]]; then
            _hc_warn "Private key ${lineage}/privkey.pem is world-accessible (mode ${key_mode}); recommend 0600 or 0640"
        else
            _hc_ok "Private key permissions look safe (mode ${key_mode:-n/a})"
        fi
    fi

    if [[ -d "${webroot}" && -r "${webroot}" ]]; then
        _hc_ok "Certbot webroot directory exists: ${webroot}"
    else
        _hc_crit "Certbot webroot directory missing or unreadable: ${webroot}"
    fi

    # 4-8. Certificate hostname coverage, expiry, key match, chain & CA trust
    if [[ "${files_ok}" -eq 1 ]]; then
        if openssl x509 -in "${lineage}/fullchain.pem" -noout -checkend 86400 >/dev/null 2>&1; then
            if openssl x509 -in "${lineage}/fullchain.pem" -noout -checkend 1209600 >/dev/null 2>&1; then
                _hc_ok "Certificate validity > 14 days"
            else
                _hc_warn "Certificate expires within 14 days (check Certbot auto-renewal)"
            fi
        else
            _hc_crit "Certificate is expired or expires within 24 hours"
        fi

        local cert_hash key_hash
        cert_hash="$(openssl x509 -in "${lineage}/fullchain.pem" -pubkey -noout 2>/dev/null | openssl pkey -pubin -outform DER 2>/dev/null | sha256sum | awk '{print $1}' || true)"
        key_hash="$(openssl pkey -in "${lineage}/privkey.pem" -pubout -outform DER 2>/dev/null | sha256sum | awk '{print $1}' || true)"
        if [[ -n "${cert_hash}" && "${cert_hash}" == "${key_hash}" ]]; then
            _hc_ok "Certificate public key matches private key (SHA-256 DER verified)"
        else
            _hc_crit "Certificate and private key mismatch"
        fi

        if openssl verify -CAfile /etc/ssl/certs/ca-certificates.crt \
            -verify_hostname "${PROVIDER_HOSTNAME}" \
            -untrusted "${lineage}/chain.pem" "${lineage}/cert.pem" >/dev/null 2>&1; then
            _hc_ok "Certificate chain, CA trust, and hostname coverage (${PROVIDER_HOSTNAME}) verified"
        else
            _hc_crit "Certificate chain, CA trust, or hostname coverage failed for ${PROVIDER_HOSTNAME}"
        fi
    fi

    # 9, 12, 15. Certbot renewal configuration & HTTP-01 readiness
    if [[ -s "${renewal_conf}" && -r "${renewal_conf}" ]]; then
        local ren_ok=1
        if ! grep -q '^authenticator = webroot$' "${renewal_conf}" 2>/dev/null; then
            _hc_crit "Certbot renewal config (${renewal_conf}) does not use 'authenticator = webroot'"
            ren_ok=0
        fi
        if ! grep -Fq "webroot_path = ${webroot}" "${renewal_conf}" 2>/dev/null; then
            _hc_crit "Certbot renewal config (${renewal_conf}) does not reference webroot_path = ${webroot}"
            ren_ok=0
        fi
        if [[ "${ren_ok}" -eq 1 ]]; then
            _hc_ok "Certbot renewal config uses webroot (${webroot}) for HTTP-01 challenge"
        fi
    else
        _hc_crit "Certbot renewal configuration missing or unreadable: ${renewal_conf}"
    fi

    if command -v certbot >/dev/null 2>&1; then
        _hc_ok "Certbot binary detected ($(command -v certbot))"
    else
        _hc_warn "Certbot binary not found in PATH; automatic renewal timer may not run"
    fi

    # 13-14, 16. Occupied ports & conflicting services (read-only)
    if [[ ! -f "${SETTINGS_FILE}" ]]; then
        local port occupied_ports="" proc_info
        for port in 80 443 853 5353 8053 8443 8444 8853 9443 9444; do
            proc_info="$(ss -H -lntu "sport = :${port}" 2>/dev/null || true)"
            if [[ -n "${proc_info}" ]]; then
                occupied_ports+="${port} "
            fi
        done
        if [[ -n "${occupied_ports}" ]]; then
            _hc_crit "Required ports occupied on fresh target: ${occupied_ports% } (migration required)"
        else
            _hc_ok "All required SmartDNS ports (80/443/853/5353/8053/8443/8444/8853/9443/9444) are free"
        fi

        local svc active_svcs=""
        for svc in nginx apache2 caddy xray oxidns adguardhome AdGuardHome caddy-naive sing-box; do
            if systemctl is-active --quiet "${svc}" 2>/dev/null; then
                active_svcs+="${svc} "
            fi
        done
        if [[ -n "${active_svcs}" ]]; then
            _hc_crit "Active conflicting services detected on fresh target: ${active_svcs% } (migration required)"
        else
            _hc_ok "No conflicting web/DNS/proxy services active"
        fi
    else
        _hc_ok "Existing SmartDNS installation detected (${SETTINGS_FILE}); port/service check in maintenance mode"
    fi

    printf '==============================================================================\n'
    if [[ "${critical}" -gt 0 ]]; then
        printf_err_tr "HN_CHECK_FAIL" "${critical}" "${warnings}"
        return 1
    fi
    printf_tr "HN_15"
    printf_tr "HN_16" "${PROVIDER_HOSTNAME}"
    printf_tr "HN_CHECK_PASS" "${warnings}"
    return 0
}

hostname_check() {
    run_hostname_check
}

install_hostname_tls_verification_helper() {
    cat > /usr/local/bin/verify-hostname-tls-keys.sh <<'EOF'
#!/usr/bin/env bash
set -Eeuo pipefail

CERT_FILE="${1:?Specify fullchain.pem path}"
KEY_FILE="${2:?Specify privkey.pem path}"
ROOT_DOM="${3:?Specify PROVIDER_HOSTNAME}"

if [[ ! -s "${CERT_FILE}" || ! -s "${KEY_FILE}" ]]; then
    echo "ERROR: Certificate or private key file is missing or empty." >&2
    exit 1
fi

CERT_PUB_HASH="$(openssl x509 -in "${CERT_FILE}" -pubkey -noout | openssl pkey -pubin -outform DER | sha256sum | awk '{print $1}')"
KEY_PUB_HASH="$(openssl pkey -in "${KEY_FILE}" -pubout -outform DER | sha256sum | awk '{print $1}')"

if [[ -z "${CERT_PUB_HASH}" || "${CERT_PUB_HASH}" != "${KEY_PUB_HASH}" ]]; then
    echo "CRITICAL ERROR: Public key SHA-256 mismatch between fullchain.pem (${CERT_PUB_HASH}) and privkey.pem (${KEY_PUB_HASH})!" >&2
    exit 1
fi

if ! openssl x509 -in "${CERT_FILE}" -noout -checkend 86400 >/dev/null 2>&1; then
    echo "ERROR: Certificate is expired or expires in less than 24 hours." >&2
    exit 1
fi

if ! openssl verify -CAfile /etc/ssl/certs/ca-certificates.crt \
    -verify_hostname "${ROOT_DOM}" -untrusted "${CERT_FILE}" "${CERT_FILE}" >/dev/null 2>&1; then
    echo "ERROR: Certificate chain or hostname verification failed for ${ROOT_DOM}." >&2
    exit 1
fi

echo "OK: Single-host certificate, key, and trust chain verified (SHA-256 PubKey DER: ${CERT_PUB_HASH})."
EOF
    chmod 0755 /usr/local/bin/verify-hostname-tls-keys.sh
}

deploy_existing_hostname_certificate() {
    validate_hostname_profile || return 1
    verify_hostname_source_certificate || return 1
    backup_file_before_modify "${CERT_DIR}/fullchain.pem" "certificates" || return 1
    backup_file_before_modify "${CERT_DIR}/privkey.pem" "certificates" || return 1

    install_hostname_tls_verification_helper
    /usr/local/bin/verify-hostname-tls-keys.sh "${HOSTNAME_CERT_LINEAGE}/fullchain.pem" \
        "${HOSTNAME_CERT_LINEAGE}/privkey.pem" "${ROOT_DOMAIN}" >> "${LOG_DIR}/certificate.log" 2>&1

    install -d -m 0750 -o root -g ssl-smartdns "${CERT_DIR}"
    install -m 0644 -o root -g ssl-smartdns "${HOSTNAME_CERT_LINEAGE}/fullchain.pem" "${CERT_DIR}/fullchain.pem.new"
    install -m 0640 -o root -g ssl-smartdns "${HOSTNAME_CERT_LINEAGE}/privkey.pem" "${CERT_DIR}/privkey.pem.new"
    mv -f "${CERT_DIR}/fullchain.pem.new" "${CERT_DIR}/fullchain.pem"
    mv -f "${CERT_DIR}/privkey.pem.new" "${CERT_DIR}/privkey.pem"

    # Certbot continues to own renewal. This hook deploys ONLY the saved hostname lineage.
    cat > /usr/local/bin/smartdns-hostname-cert-deploy.sh <<'HOOK'
#!/usr/bin/env bash
set -Eeuo pipefail
umask 027

[[ -f /var/lib/oxidns-installer/settings ]] || exit 0
# shellcheck disable=SC1091
source /var/lib/oxidns-installer/settings

# Strict profile guard: never run for Cloudflare / acme.sh installations.
[[ "${TLS_MODE:-}" == "existing-certbot" ]] || exit 0

lineage="${HOSTNAME_CERT_LINEAGE:?Missing saved certificate lineage}"
provider_host="${PROVIDER_HOSTNAME:?Missing saved hostname}"

# Strict lineage guard: ignore renewals for any other certificate lineage.
[[ "${RENEWED_LINEAGE:-}" == "${lineage}" ]] || exit 0

exec 9>/run/lock/smartdns-hostname-cert.lock
flock -x 9

LOG_FILE="/var/log/oxidns-installer/certificate.log"
CERT_DIR="/etc/ssl/smartdns"
mkdir -p "$(dirname "${LOG_FILE}")"

log() {
    printf '[%s] [HOSTNAME-CERT-DEPLOY] %s\n' "$(date '+%Y-%m-%d %H:%M:%S %z')" "$*" >> "${LOG_FILE}"
}

if ! /usr/local/bin/verify-hostname-tls-keys.sh "${lineage}/fullchain.pem" "${lineage}/privkey.pem" "${provider_host}" >> "${LOG_FILE}" 2>&1; then
    log "ERROR: New certificate verification failed for ${provider_host}; active certificates unchanged."
    exit 1
fi

install -d -m 0750 -o root -g ssl-smartdns "${CERT_DIR}"
install -m 0644 -o root -g ssl-smartdns "${lineage}/fullchain.pem" "${CERT_DIR}/fullchain.pem.new"
install -m 0640 -o root -g ssl-smartdns "${lineage}/privkey.pem" "${CERT_DIR}/privkey.pem.new"

had_prev=0
if [[ -f "${CERT_DIR}/fullchain.pem" && -f "${CERT_DIR}/privkey.pem" ]]; then
    cp -p "${CERT_DIR}/fullchain.pem" "${CERT_DIR}/fullchain.pem.previous"
    cp -p "${CERT_DIR}/privkey.pem" "${CERT_DIR}/privkey.pem.previous"
    had_prev=1
fi

mv -f "${CERT_DIR}/fullchain.pem.new" "${CERT_DIR}/fullchain.pem"
mv -f "${CERT_DIR}/privkey.pem.new" "${CERT_DIR}/privkey.pem"

CADDY_BIN="$(systemctl show -p ExecStart --value caddy.service 2>/dev/null | sed -nE 's/.*path=([^ ;]+).*/\1/p')"
[[ -n "${CADDY_BIN}" && -x "${CADDY_BIN}" ]] || CADDY_BIN="$(command -v caddy 2>/dev/null || echo /usr/bin/caddy)"

reload_failed=0
if ! "${CADDY_BIN}" validate --config /etc/caddy/Caddyfile --adapter caddyfile >> "${LOG_FILE}" 2>&1; then
    reload_failed=1
elif systemctl is-active --quiet caddy 2>/dev/null; then
    if ! systemctl reload caddy >> "${LOG_FILE}" 2>&1; then
        reload_failed=1
    fi
fi

if [[ "${reload_failed}" -ne 0 ]]; then
    if [[ "${had_prev}" -eq 1 ]]; then
        mv -f "${CERT_DIR}/fullchain.pem.previous" "${CERT_DIR}/fullchain.pem"
        mv -f "${CERT_DIR}/privkey.pem.previous" "${CERT_DIR}/privkey.pem"
        "${CADDY_BIN}" validate --config /etc/caddy/Caddyfile --adapter caddyfile >> "${LOG_FILE}" 2>&1 || true
        if systemctl is-active --quiet caddy 2>/dev/null; then
            systemctl reload caddy >> "${LOG_FILE}" 2>&1 || true
        fi
    fi
    log "ERROR: Caddy validation/reload failed for ${provider_host}; previous certificates restored."
    echo 'SmartDNS hostname certificate deployment failed; previous files restored.' >&2
    exit 1
fi

if [[ -n "${DNS_ENGINE:-}" ]] && systemctl is-active --quiet "${DNS_ENGINE}" 2>/dev/null; then
    systemctl restart "${DNS_ENGINE}" >> "${LOG_FILE}" 2>&1 || true
fi

rm -f "${CERT_DIR}/fullchain.pem.previous" "${CERT_DIR}/privkey.pem.previous"
log "Successfully deployed renewed certificate for ${provider_host} and reloaded Caddy + ${DNS_ENGINE:-oxidns}."
HOOK
    chmod 0750 /usr/local/bin/smartdns-hostname-cert-deploy.sh

    install -d -m 0755 /etc/letsencrypt/renewal-hooks/deploy
    # Add dedicated hook file without touching any existing hooks in /etc/letsencrypt/renewal-hooks/deploy/.
    install -m 0750 /usr/local/bin/smartdns-hostname-cert-deploy.sh \
        /etc/letsencrypt/renewal-hooks/deploy/smartdns-hostname.sh

    if systemctl list-unit-files certbot.timer >/dev/null 2>&1; then
        systemctl enable --now certbot.timer >/dev/null 2>&1 || true
    fi
    log_info_tr "certificate.log" "HN_19"
    printf_tr "HN_19"
}

sync_cloudflare_dns_records() {
    local new_ipv4="$1"
    local new_ipv6="${2:-}"

    # shellcheck disable=SC1091
    [[ -f "${SECRETS_FILE}" ]] && source "${SECRETS_FILE}"

    if [[ -z "${CF_API_TOKEN:-}" || "${CF_API_TOKEN}" == "REUSE_EXISTING_CERT_TOKEN" ]]; then
        if [[ -t 0 ]]; then
            read -r -s -p "Введите Cloudflare API Token (с правами Zone:DNS:Edit для ${ROOT_DOMAIN}): " CF_API_TOKEN
            printf '\n'
            if [[ -n "${CF_API_TOKEN}" && "${#CF_API_TOKEN}" -ge 20 ]]; then
                sed -i "s|^CF_API_TOKEN=.*|CF_API_TOKEN=\"${CF_API_TOKEN}\"|" "${SECRETS_FILE}" 2>/dev/null || true
            else
                log_error_tr "update.log" "M_0108"
                return 1
            fi
        else
            log_warn_tr "update.log" "M_0109" "${SECRETS_FILE}"
            return 1
        fi
    fi

    log_info_tr "update.log" "M_0110" "${ROOT_DOMAIN}"
    local zone_resp
    zone_resp="$(curl -fsSL --retry 3 --connect-timeout 10 -G \
        "https://api.cloudflare.com/client/v4/zones" \
        --data-urlencode "name=${ROOT_DOMAIN}" \
        --data-urlencode "status=active" \
        -H "Authorization: Bearer ${CF_API_TOKEN}" \
        -H "Content-Type: application/json" 2>/dev/null || true)"

    local zone_id
    zone_id="$(printf '%s' "${zone_resp}" | jq -r '.result[0].id // empty' 2>/dev/null || true)"
    if [[ -z "${zone_id}" ]]; then
        log_error_tr "update.log" "M_0111" "${ROOT_DOMAIN}"
        return 1
    fi

    upsert_cf_record() {
        local rec_type="$1"
        local rec_name="$2"
        local rec_content="$3"
        local create_if_missing="$4"

        local search_resp
        search_resp="$(curl -fsSL --retry 3 --connect-timeout 10 -G \
            "https://api.cloudflare.com/client/v4/zones/${zone_id}/dns_records" \
            --data-urlencode "type=${rec_type}" \
            --data-urlencode "name=${rec_name}" \
            -H "Authorization: Bearer ${CF_API_TOKEN}" \
            -H "Content-Type: application/json" 2>/dev/null || true)"

        local rec_id
        rec_id="$(printf '%s' "${search_resp}" | jq -r '.result[0].id // empty' 2>/dev/null || true)"

        local payload
        payload="$(jq -n \
            --arg t "${rec_type}" \
            --arg n "${rec_name}" \
            --arg c "${rec_content}" \
            '{type: $t, name: $n, content: $c, ttl: 120, proxied: false}')"

        if [[ -n "${rec_id}" ]]; then
            local put_resp
            put_resp="$(curl -fsSL --retry 3 --connect-timeout 10 -X PUT \
                "https://api.cloudflare.com/client/v4/zones/${zone_id}/dns_records/${rec_id}" \
                -H "Authorization: Bearer ${CF_API_TOKEN}" \
                -H "Content-Type: application/json" \
                --data "${payload}" 2>/dev/null || true)"
            if [[ "$(printf '%s' "${put_resp}" | jq -r '.success // false')" == "true" ]]; then
                log_info_tr "update.log" "M_0112" "${rec_type}" "${rec_name}" "${rec_content}"
            else
                log_error_tr "update.log" "M_0113" "${rec_type}" "${rec_name}"
                return 1
            fi
        elif [[ "${create_if_missing}" == "true" ]]; then
            local post_resp
            post_resp="$(curl -fsSL --retry 3 --connect-timeout 10 -X POST \
                "https://api.cloudflare.com/client/v4/zones/${zone_id}/dns_records" \
                -H "Authorization: Bearer ${CF_API_TOKEN}" \
                -H "Content-Type: application/json" \
                --data "${payload}" 2>/dev/null || true)"
            if [[ "$(printf '%s' "${post_resp}" | jq -r '.success // false')" == "true" ]]; then
                log_info_tr "update.log" "M_0114" "${rec_type}" "${rec_name}" "${rec_content}"
            else
                log_error_tr "update.log" "M_0115" "${rec_type}" "${rec_name}"
                return 1
            fi
        fi
    }

    delete_cf_record_if_exists() {
        local rec_type="$1"
        local rec_name="$2"
        local search_resp
        search_resp="$(curl -fsSL --retry 3 --connect-timeout 10 -G \
            "https://api.cloudflare.com/client/v4/zones/${zone_id}/dns_records" \
            --data-urlencode "type=${rec_type}" \
            --data-urlencode "name=${rec_name}" \
            -H "Authorization: Bearer ${CF_API_TOKEN}" \
            -H "Content-Type: application/json" 2>/dev/null || true)"

        local rec_ids
        rec_ids="$(printf '%s' "${search_resp}" | jq -r '.result[]?.id // empty' 2>/dev/null || true)"
        for rid in ${rec_ids}; do
            curl -fsSL --retry 2 --connect-timeout 10 -X DELETE \
                "https://api.cloudflare.com/client/v4/zones/${zone_id}/dns_records/${rid}" \
                -H "Authorization: Bearer ${CF_API_TOKEN}" \
                -H "Content-Type: application/json" >/dev/null 2>&1 || true
            log_info_tr "update.log" "M_0116" "${rec_type}" "${rec_name}" "${rid}"
        done
    }

    upsert_cf_record "A" "${ROOT_DOMAIN}" "${new_ipv4}" "true"
    upsert_cf_record "A" "*.${ROOT_DOMAIN}" "${new_ipv4}" "true"
    upsert_cf_record "A" "${DOT_HOST}" "${new_ipv4}" "false"

    if [[ -n "${new_ipv6}" ]]; then
        upsert_cf_record "AAAA" "${ROOT_DOMAIN}" "${new_ipv6}" "false"
        upsert_cf_record "AAAA" "*.${ROOT_DOMAIN}" "${new_ipv6}" "false"
        upsert_cf_record "AAAA" "${DOT_HOST}" "${new_ipv6}" "false"
    else
        delete_cf_record_if_exists "AAAA" "${ROOT_DOMAIN}"
        delete_cf_record_if_exists "AAAA" "*.${ROOT_DOMAIN}"
        delete_cf_record_if_exists "AAAA" "${DOT_HOST}"
    fi
}

install_tls_verification_helper() {
    cat > /usr/local/bin/verify-tls-keys.sh <<'EOF'
#!/usr/bin/env bash
set -Eeuo pipefail

CERT_FILE="${1:?Укажите путь к fullchain.pem}"
KEY_FILE="${2:?Укажите путь к privkey.pem}"
ROOT_DOM="${3:?Укажите ROOT_DOMAIN}"

if [[ ! -s "${CERT_FILE}" || ! -s "${KEY_FILE}" ]]; then
    echo "ОШИБКА: Файлы сертификата или ключа отсутствуют или пусты." >&2
    exit 1
fi

CERT_PUB_HASH="$(openssl x509 -in "${CERT_FILE}" -pubkey -noout | openssl pkey -pubin -outform DER | sha256sum | awk '{print $1}')"
KEY_PUB_HASH="$(openssl pkey -in "${KEY_FILE}" -pubout -outform DER | sha256sum | awk '{print $1}')"

if [[ -z "${CERT_PUB_HASH}" || "${CERT_PUB_HASH}" != "${KEY_PUB_HASH}" ]]; then
    echo "КРИТИЧЕСКАЯ ОШИБКА: Несовпадение SHA-256 публичных ключей fullchain.pem (${CERT_PUB_HASH}) и privkey.pem (${KEY_PUB_HASH})!" >&2
    exit 1
fi

if ! openssl x509 -in "${CERT_FILE}" -noout -checkend 86400 >/dev/null 2>&1; then
    echo "ОШИБКА: Срок действия сертификата истёк или истекает менее чем через 24 часа." >&2
    exit 1
fi

SAN_TEXT="$(openssl x509 -in "${CERT_FILE}" -noout -ext subjectAltName)"
if ! grep -Fq "DNS:${ROOT_DOM}" <<<"${SAN_TEXT}" || ! grep -Fq "DNS:*.${ROOT_DOM}" <<<"${SAN_TEXT}"; then
    echo "ОШИБКА: Сертификат не содержит обязательные SAN: ${ROOT_DOM} и *.${ROOT_DOM}." >&2
    exit 1
fi

DNS_COUNT="$(grep -o 'DNS:' <<<"${SAN_TEXT}" | wc -l)"
if [[ "${DNS_COUNT}" -ne 2 ]]; then
    echo "ОШИБКА: Сертификат содержит лишние SAN записи (ожидалось строго 2: ${ROOT_DOM} и *.${ROOT_DOM}, найдено: ${DNS_COUNT})." >&2
    exit 1
fi

echo "OK: Сертификат и ключ прошли криптографическую проверку (SHA-256 PubKey DER: ${CERT_PUB_HASH})."
EOF
    chmod 0755 /usr/local/bin/verify-tls-keys.sh
}

configure_cert_auto_renewal() {
    log_info_tr "certificate.log" "M_0369"
    install_tls_verification_helper

    install -d -m 0700 -o root -g root "${CERT_STAGE_DIR}"
    if [[ -f /root/.acme.sh/account.conf ]]; then
        chmod 0600 /root/.acme.sh/account.conf
    fi

    cat > /usr/local/bin/smartdns-cert-deploy.sh <<'EOF'
#!/usr/bin/env bash
set -Eeuo pipefail
umask 027

exec 9>/run/lock/smartdns-cert-deploy.lock
if ! flock -n 9; then
    exit 0
fi

# shellcheck disable=SC1091
source /var/lib/oxidns-installer/settings

LOG_FILE="/var/log/oxidns-installer/certificate.log"
CERT_DIR="/etc/ssl/smartdns"
STAGE_DIR="/var/lib/oxidns-installer/cert-stage"
ACME_ECC_DIR="/root/.acme.sh/${ROOT_DOMAIN}_ecc"

log() {
    printf '[%s] [CERT-DEPLOY] %s\n' "$(date '+%Y-%m-%d %H:%M:%S %z')" "$*" >> "${LOG_FILE}"
}

SRC_CERT=""
SRC_KEY=""
if [[ -s "${STAGE_DIR}/fullchain.pem" && -s "${STAGE_DIR}/privkey.pem" ]]; then
    SRC_CERT="${STAGE_DIR}/fullchain.pem"
    SRC_KEY="${STAGE_DIR}/privkey.pem"
elif [[ -s "${ACME_ECC_DIR}/fullchain.cer" && -s "${ACME_ECC_DIR}/${ROOT_DOMAIN}.key" ]]; then
    SRC_CERT="${ACME_ECC_DIR}/fullchain.cer"
    SRC_KEY="${ACME_ECC_DIR}/${ROOT_DOMAIN}.key"
else
    log "ОШИБКА: Файлы сертификата не найдены ни в ${STAGE_DIR}, ни в ${ACME_ECC_DIR}."
    exit 1
fi

if ! /usr/local/bin/verify-tls-keys.sh "${SRC_CERT}" "${SRC_KEY}" "${ROOT_DOMAIN}" >> "${LOG_FILE}" 2>&1; then
    log "ОШИБКА: Криптографическая проверка нового сертификата не пройдена. Рабочие файлы в ${CERT_DIR} сохранены без изменений."
    exit 1
fi

install -d -m 0750 -o root -g ssl-smartdns "${CERT_DIR}"
install -m 0644 -o root -g ssl-smartdns "${SRC_CERT}" "${CERT_DIR}/fullchain.pem.new"
install -m 0640 -o root -g ssl-smartdns "${SRC_KEY}" "${CERT_DIR}/privkey.pem.new"
mv -f "${CERT_DIR}/fullchain.pem.new" "${CERT_DIR}/fullchain.pem"
mv -f "${CERT_DIR}/privkey.pem.new" "${CERT_DIR}/privkey.pem"
log "Сертификат для ${ROOT_DOMAIN} атомарно установлен в ${CERT_DIR}."

CADDY_BIN="$(systemctl show -p ExecStart --value caddy.service 2>/dev/null | sed -nE 's/.*path=([^ ;]+).*/\1/p')"
[[ -n "${CADDY_BIN}" && -x "${CADDY_BIN}" ]] || CADDY_BIN="$(command -v caddy 2>/dev/null || echo /usr/bin/caddy)"

if systemctl is-active --quiet caddy 2>/dev/null; then
    if "${CADDY_BIN}" validate --config /etc/caddy/Caddyfile --adapter caddyfile >> "${LOG_FILE}" 2>&1; then
        systemctl reload caddy
        log "Caddy успешно перезагружен с актуальным TLS-сертификатом."
    else
        log "ОШИБКА: Проверка caddy validate не пройдена после установки сертификата."
        exit 1
    fi
else
    log "Служба caddy не активна — reload пропущен (сертификат установлен)."
fi

if [[ -n "${DNS_ENGINE:-}" ]] && systemctl is-active --quiet "${DNS_ENGINE}" 2>/dev/null; then
    systemctl restart "${DNS_ENGINE}" >> "${LOG_FILE}" 2>&1 || true
    log "DNS-движок ${DNS_ENGINE} (DoT) перезапущен с актуальным TLS-сертификатом."
fi
EOF
    chmod 0750 /usr/local/bin/smartdns-cert-deploy.sh

    cat > /usr/local/bin/smartdns-cert-renew.sh <<'EOF'
#!/usr/bin/env bash
set -Eeuo pipefail
umask 027

exec 9>/run/lock/smartdns-cert-renew.lock
if ! flock -n 9; then
    exit 0
fi

# shellcheck disable=SC1091
source /var/lib/oxidns-installer/settings
# shellcheck disable=SC1091
[[ -f /var/lib/oxidns-installer/secrets.env ]] && source /var/lib/oxidns-installer/secrets.env

LOG_FILE="/var/log/oxidns-installer/certificate.log"
CERT_DIR="/etc/ssl/smartdns"

log() {
    printf '[%s] [CERT-RENEW] %s\n' "$(date '+%Y-%m-%d %H:%M:%S %z')" "$*" >> "${LOG_FILE}"
}

if [[ ! -x /root/.acme.sh/acme.sh ]]; then
    log "ОШИБКА: Клиент /root/.acme.sh/acme.sh не найден."
    exit 1
fi

if [[ -f /root/.acme.sh/account.conf ]]; then
    chmod 0600 /root/.acme.sh/account.conf
fi

log "Запуск плановой проверки продления сертификата для ${ROOT_DOMAIN}..."
if [[ -n "${CF_API_TOKEN:-}" && "${CF_API_TOKEN}" != "REUSE_EXISTING_CERT_TOKEN" ]]; then
    export CF_Token="${CF_API_TOKEN}"
fi

rc=0
/root/.acme.sh/acme.sh --cron --home /root/.acme.sh >> "${LOG_FILE}" 2>&1 || rc=$?
unset CF_Token || true

if [[ "${rc}" -ne 0 ]]; then
    log "ОШИБКА: acme.sh --cron завершился с кодом ${rc}. Действующий сертификат в ${CERT_DIR} не изменён."
    exit "${rc}"
fi

if ! /usr/local/bin/verify-tls-keys.sh "${CERT_DIR}/fullchain.pem" "${CERT_DIR}/privkey.pem" "${ROOT_DOMAIN}" >> "${LOG_FILE}" 2>&1; then
    log "ПРЕДУПРЕЖДЕНИЕ: Проверка установленного сертификата в ${CERT_DIR} не пройдена после --cron."
    exit 1
fi

log "Плановая проверка продления сертификата для ${ROOT_DOMAIN} успешно завершена."
EOF
    chmod 0750 /usr/local/bin/smartdns-cert-renew.sh

    local acme_ecc_conf="/root/.acme.sh/${ROOT_DOMAIN}_ecc/${ROOT_DOMAIN}.conf"
    if [[ -x /root/.acme.sh/acme.sh && -f "${acme_ecc_conf}" ]]; then
        if ! /root/.acme.sh/acme.sh --home /root/.acme.sh --install-cert -d "${ROOT_DOMAIN}" --ecc \
            --fullchain-file "${CERT_STAGE_DIR}/fullchain.pem" \
            --key-file "${CERT_STAGE_DIR}/privkey.pem" \
            --reloadcmd "/usr/local/bin/smartdns-cert-deploy.sh" >> "${LOG_DIR}/certificate.log" 2>&1; then
            log_warn_tr "certificate.log" "M_0371" "${ROOT_DOMAIN}"
        fi
    else
        log_info_tr "certificate.log" "M_0373" "${ROOT_DOMAIN}"
    fi

    cat > /etc/systemd/system/smartdns-cert-renew.service <<'EOF'
[Unit]
Description=SmartDNS Automated TLS Certificate Renewal (acme.sh)
After=network-online.target
Wants=network-online.target

[Service]
Type=oneshot
ExecStart=/usr/local/bin/smartdns-cert-renew.sh
NoNewPrivileges=true
PrivateTmp=true
ProtectKernelTunables=true
ProtectKernelModules=true
ProtectControlGroups=true
EOF

    cat > /etc/systemd/system/smartdns-cert-renew.timer <<'EOF'
[Unit]
Description=Daily SmartDNS TLS Certificate Renewal Check (03:30 Europe/Moscow)

[Timer]
OnCalendar=*-*-* 03:30:00 Europe/Moscow
RandomizedDelaySec=1800
Persistent=true

[Install]
WantedBy=timers.target
EOF

    systemctl daemon-reload
    systemctl enable --now smartdns-cert-renew.timer
    log_info_tr "certificate.log" "M_0370"
}

issue_wildcard_certificate() {
    backup_file_before_modify "${CERT_DIR}/fullchain.pem" "certificates" || return 1
    backup_file_before_modify "${CERT_DIR}/privkey.pem" "certificates" || return 1
    install_tls_verification_helper
    log_info_tr "certificate.log" "M_0117" "${ROOT_DOMAIN}"

    if [[ -s "${CERT_DIR}/fullchain.pem" && -s "${CERT_DIR}/privkey.pem" ]]; then
        if /usr/local/bin/verify-tls-keys.sh "${CERT_DIR}/fullchain.pem" "${CERT_DIR}/privkey.pem" "${ROOT_DOMAIN}" >> "${LOG_DIR}/certificate.log" 2>&1; then
            chown root:ssl-smartdns "${CERT_DIR}/fullchain.pem" "${CERT_DIR}/privkey.pem"
            chmod 0644 "${CERT_DIR}/fullchain.pem"
            chmod 0640 "${CERT_DIR}/privkey.pem"
            log_info_tr "certificate.log" "M_0118" "${CERT_DIR}"
            configure_cert_auto_renewal
            return 0
        fi
    fi

    local acme_ecc_dir="/root/.acme.sh/${ROOT_DOMAIN}_ecc"
    if [[ -s "${acme_ecc_dir}/fullchain.cer" && -s "${acme_ecc_dir}/${ROOT_DOMAIN}.key" ]]; then
        if /usr/local/bin/verify-tls-keys.sh "${acme_ecc_dir}/fullchain.cer" "${acme_ecc_dir}/${ROOT_DOMAIN}.key" "${ROOT_DOMAIN}" >> "${LOG_DIR}/certificate.log" 2>&1; then
            install -m 0644 -o root -g ssl-smartdns "${acme_ecc_dir}/fullchain.cer" "${CERT_DIR}/fullchain.pem.new"
            install -m 0640 -o root -g ssl-smartdns "${acme_ecc_dir}/${ROOT_DOMAIN}.key" "${CERT_DIR}/privkey.pem.new"
            mv -f "${CERT_DIR}/fullchain.pem.new" "${CERT_DIR}/fullchain.pem"
            mv -f "${CERT_DIR}/privkey.pem.new" "${CERT_DIR}/privkey.pem"
            log_info_tr "certificate.log" "M_0119" "${acme_ecc_dir}"
            configure_cert_auto_renewal
            return 0
        fi
    fi

    log_info_tr "certificate.log" "M_0120"

    if [[ ! -x /root/.acme.sh/acme.sh ]]; then
        local tmp_acme
        tmp_acme="$(mktemp -d /tmp/acme-install.XXXXXX)"
        curl -fsSL --retry 3 --connect-timeout 15 -o "${tmp_acme}/acme.tar.gz" "${ACME_SH_URL}"
        local acme_act_sha
        acme_act_sha="$(sha256sum "${tmp_acme}/acme.tar.gz" | awk '{print tolower($1)}')"
        if [[ "${acme_act_sha}" != "${ACME_SH_SHA256}" ]]; then
            rm -rf "${tmp_acme}"
            log_error_tr "certificate.log" "M_0095" "${ACME_SH_SHA256}" "${acme_act_sha}"
            exit 1
        fi
        tar -xzf "${tmp_acme}/acme.tar.gz" -C "${tmp_acme}"
        pushd "${tmp_acme}"/acme.sh-* >/dev/null || return 1
        ./acme.sh --install --home /root/.acme.sh --accountemail "${ACME_EMAIL}" --nocron >/dev/null
        popd >/dev/null || return 1
        rm -rf "${tmp_acme}"
    fi

    install -d -m 0700 -o root -g root "${CERT_STAGE_DIR}"

    export CF_Token="${CF_API_TOKEN}"
    /root/.acme.sh/acme.sh --home /root/.acme.sh --set-default-ca --server letsencrypt >/dev/null 2>&1 || true

    log_info_tr "certificate.log" "M_0121" "${ROOT_DOMAIN}" "${ROOT_DOMAIN}"
    if ! /root/.acme.sh/acme.sh --home /root/.acme.sh --issue --dns dns_cf \
        -d "${ROOT_DOMAIN}" -d "*.${ROOT_DOMAIN}" --keylength ec-256 >> "${LOG_DIR}/certificate.log" 2>&1; then
        unset CF_Token
        log_error_tr "certificate.log" "M_0122"
        exit 1
    fi
    unset CF_Token

    configure_cert_auto_renewal

    if ! /usr/local/bin/verify-tls-keys.sh "${CERT_DIR}/fullchain.pem" "${CERT_DIR}/privkey.pem" "${ROOT_DOMAIN}" >> "${LOG_DIR}/certificate.log" 2>&1; then
        log_error_tr "certificate.log" "M_0123"
        exit 1
    fi

    log_info_tr "certificate.log" "M_0124" "${ROOT_DOMAIN}" "${ROOT_DOMAIN}"
}
