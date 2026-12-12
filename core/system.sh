#!/usr/bin/env bash
# SMARTDNS_MODULE_NAME=system
# SMARTDNS_MODULE_API=1
# SMARTDNS_MODULE_VERSION=5.0.0-stealth
# Environment detection, preflight, base packages, users/dirs and SSH port inspection

detect_environment() {
    if [[ ! -f /etc/os-release ]]; then
        log_error_tr "preflight.log" "M_0005"
        exit 1
    fi
    # shellcheck disable=SC1091
    source /etc/os-release
    OS_ID="${ID:-unknown}"
    OS_VERSION_ID="${VERSION_ID:-unknown}"
    OS_CODENAME="${VERSION_CODENAME:-unknown}"
    OS_PRETTY="${PRETTY_NAME:-unknown}"

    CPU_ARCH="$(uname -m)"
    KERNEL_VER="$(uname -r)"
    CPU_CORES="$(nproc 2>/dev/null || echo 1)"
    MEM_TOTAL_MB="$(awk '/MemTotal/ {printf "%d", $2/1024}' /proc/meminfo)"
    DISK_FREE_MB="$(df -Pm / /var /usr 2>/dev/null | awk 'NR==2 {print $4}')"

    PRIMARY_IFACE="$(ip -4 route show default 2>/dev/null | awk '{print $5; exit}')"
    if [[ -z "${PRIMARY_IFACE}" ]]; then
        PRIMARY_IFACE="$(ip -o link show | awk -F': ' '$2 != "lo" {print $2; exit}')"
    fi

    SERVER_IPV4="$(ip -4 -o addr show dev "${PRIMARY_IFACE}" scope global 2>/dev/null | awk '{split($4,a,"/"); print a[1]; exit}' || true)"
    SERVER_IPV6="$(ip -6 -o addr show dev "${PRIMARY_IFACE}" scope global 2>/dev/null | awk '{split($4,a,"/"); print a[1]; exit}' || true)"
    ALL_LOCAL_IPS="$(ip -o addr show 2>/dev/null | awk '{split($4,a,"/"); print a[1]}' | paste -sd ',' -)"

    HAS_IPV6=0
    if [[ -f /proc/net/if_inet6 && -n "${SERVER_IPV6}" ]]; then
        HAS_IPV6=1
    fi

    IPTABLES_BACKEND="unknown"
    if command -v iptables >/dev/null 2>&1; then
        if iptables --version 2>/dev/null | grep -qi "nf_tables"; then
            IPTABLES_BACKEND="iptables-nft"
        else
            IPTABLES_BACKEND="iptables-legacy"
        fi
    fi

    DOCKER_PRESENT=0
    if command -v docker >/dev/null 2>&1 || systemctl is-active --quiet docker 2>/dev/null; then
        DOCKER_PRESENT=1
    fi

    if [[ "${HOSTNAME_PROFILE_READY:-0}" == "1" ]]; then
        restore_hostname_profile
    fi

    if [[ "${CONTAINER_MODE:-0}" == "1" ]]; then
        if [[ -n "${CONTAINER_PUBLIC_IPV4:-}" ]]; then
            SERVER_IPV4="${CONTAINER_PUBLIC_IPV4}"
        fi
        if [[ -n "${CONTAINER_PUBLIC_IPV6+x}" && -n "${CONTAINER_PUBLIC_IPV6:-}" ]]; then
            SERVER_IPV6="${CONTAINER_PUBLIC_IPV6}"
            HAS_IPV6=1
        elif [[ -n "${CONTAINER_PUBLIC_IPV6+x}" ]]; then
            SERVER_IPV6=""
            HAS_IPV6=0
        fi
    fi
}

validate_os_and_resources() {
    local supported=0
    case "${OS_ID}" in
        debian)
            if [[ "${OS_VERSION_ID}" == "12" || "${OS_VERSION_ID}" == "13" || "${OS_CODENAME}" == "trixie" || "${OS_CODENAME}" == "bookworm" ]]; then
                supported=1
            fi
            ;;
        ubuntu)
            if [[ "${OS_VERSION_ID}" == "22.04" || "${OS_VERSION_ID}" == "24.04" ]]; then
                supported=1
            fi
            ;;
    esac

    if [[ "${supported}" -ne 1 ]]; then
        log_error_tr "preflight.log" "M_0006" "${OS_PRETTY}"
        exit 1
    fi

    if [[ "${MEM_TOTAL_MB}" -lt 512 ]]; then
        log_error_tr "preflight.log" "M_0007" "${MEM_TOTAL_MB}"
        exit 1
    fi

    if [[ "${DISK_FREE_MB}" -lt 1500 ]]; then
        log_error_tr "preflight.log" "M_0008" "${DISK_FREE_MB}"
        exit 1
    fi

    if [[ -z "${SERVER_IPV4}" ]]; then
        log_error_tr "preflight.log" "M_0009" "${PRIMARY_IFACE}"
        exit 1
    fi
}

run_preflight() {
    detect_environment
    printf '==============================================================================\n'
    printf_tr "M_0010"
    printf '==============================================================================\n'
    printf_tr "M_0011" "${OS_PRETTY}" "${OS_ID}" "${OS_CODENAME}"
    printf_tr "M_0012" "${KERNEL_VER}"
    printf_tr "M_0013" "${CPU_ARCH}" "${CPU_CORES}"
    printf_tr "M_0014" "${MEM_TOTAL_MB}"
    printf_tr "M_0015" "${DISK_FREE_MB}"
    printf_tr "M_0016" "${PRIMARY_IFACE}"
    printf_tr "M_0017" "${SERVER_IPV4:-нет}"
    printf_tr "M_0018" "${SERVER_IPV6:-нет}" "${HAS_IPV6}"
    printf_tr "M_0019" "${ALL_LOCAL_IPS}"
    printf 'Firewall backend     : %s\n' "${IPTABLES_BACKEND}"
    printf_tr "M_0022" "$( [[ "${DOCKER_PRESENT}" -eq 1 ]] && echo "$(tr_msg M_0020)" || echo "$(tr_msg M_0021)" )"
    printf -- '------------------------------------------------------------------------------\n'
    printf_tr "M_0023"
    for svc in nginx xray oxidns adguardhome ufw; do
        if systemctl is-active --quiet "${svc}" 2>/dev/null; then
            printf_tr "M_0024" "${svc}"
        else
            printf_tr "M_0025" "${svc}"
        fi
    done
    printf -- '------------------------------------------------------------------------------\n'
    printf_tr "M_0026"
    if [[ "${CPU_ARCH}" == "x86_64" ]]; then
        printf_tr "M_0027"
    else
        printf_tr "M_0028"
    fi
    printf_tr "M_0029" "${CPU_ARCH}"
    printf -- '------------------------------------------------------------------------------\n'
    printf_tr "M_0030"
    ss -tulnp 2>/dev/null | sed 's/^/  /' || true
    printf '==============================================================================\n'
    validate_os_and_resources
    printf_tr "M_0031"
}

install_system_packages() {
    log_info_tr "installation.log" "M_0088"
    umask 022
    export DEBIAN_FRONTEND=noninteractive
    export NEEDRESTART_MODE=l
    export NEEDRESTART_SUSPEND=1
    apt-get update -y -q
    apt-get install -y -q curl ca-certificates gnupg2 lsb-release jq ufw ipset conntrack \
        dnsutils openssl tar unzip socat cron logrotate python3-bcrypt
    update-ca-certificates --fresh >/dev/null 2>&1 || true

    backup_file_before_modify "/etc/apt/keyrings/nginx-archive-keyring.gpg" "nginx" || return 1
    backup_file_before_modify "/etc/apt/sources.list.d/nginx-official.list" "nginx" || return 1
    backup_file_before_modify "/etc/apt/preferences.d/99nginx-official" "nginx" || return 1
    backup_file_before_modify "/etc/nginx/nginx.conf" "nginx" || return 1

    install -d -m 0755 /etc/apt/keyrings
    if [[ ! -f /etc/apt/keyrings/nginx-archive-keyring.gpg ]]; then
        curl -fsSL https://nginx.org/keys/nginx_signing.key | gpg --dearmor -o /etc/apt/keyrings/nginx-archive-keyring.gpg
        chmod 0644 /etc/apt/keyrings/nginx-archive-keyring.gpg
    fi

    if [[ "${OS_ID}" == "debian" ]]; then
        printf 'deb [signed-by=/etc/apt/keyrings/nginx-archive-keyring.gpg] http://nginx.org/packages/debian %s nginx\n' "${OS_CODENAME}" \
            > /etc/apt/sources.list.d/nginx-official.list
    else
        printf 'deb [signed-by=/etc/apt/keyrings/nginx-archive-keyring.gpg] http://nginx.org/packages/ubuntu %s nginx\n' "${OS_CODENAME}" \
            > /etc/apt/sources.list.d/nginx-official.list
    fi

    cat > /etc/apt/preferences.d/99nginx-official <<'EOF'
Package: *
Pin: origin nginx.org
Pin: release o=nginx
Pin-Priority: 900
EOF

    apt-get update -y -q
    apt-get install -y -q nginx
    umask 027
    NGINX_INSTALLED_VER="$(nginx -v 2>&1 | awk -F'/' '{print $2}')"
    log_info_tr "installation.log" "M_0089" "${NGINX_INSTALLED_VER}"
    if declare -F check_reboot_required >/dev/null 2>&1; then
        check_reboot_required 1 || true
    fi
}

setup_users_and_dirs() {
    log_info_tr "installation.log" "M_0090"

    for usr in xray "${DNS_USER}"; do
        if ! getent group "${usr}" >/dev/null 2>&1; then
            groupadd --system "${usr}"
        fi
        if ! id -u "${usr}" >/dev/null 2>&1; then
            useradd --system --gid "${usr}" --no-create-home --home-dir /nonexistent --shell /usr/sbin/nologin "${usr}"
        else
            usermod --shell /usr/sbin/nologin --home /nonexistent "${usr}"
        fi
    done

    if ! getent group ssl-smartdns >/dev/null 2>&1; then
        groupadd --system ssl-smartdns
    fi

    usermod -aG xray "${DNS_USER}"
    usermod -aG "${DNS_USER}" xray

    if ! id -u www-data >/dev/null 2>&1; then
        useradd --system --no-create-home --shell /usr/sbin/nologin www-data
    fi
    usermod -aG ssl-smartdns www-data
    gpasswd -d xray ssl-smartdns >/dev/null 2>&1 || true

    install -d -m 0700 -o root -g root "${STATE_DIR}" "${BACKUP_ROOT}"
    install -d -m 0750 -o root -g xray /etc/xray "${XRAY_CONF_DIR}"
    install -d -m 2750 -o "${DNS_USER}" -g xray "${XRAY_RULES_DIR}" "${DNS_ASSETS_DIR}"
    install -d -m 0750 -o root -g ssl-smartdns "${CERT_DIR}"
    install -d -m 0755 -o root -g root "${WEB_ROOT}" "${WEB_ROOT}/assets"
    install -d -m 0750 -o "${DNS_USER}" -g "${DNS_USER}" "/etc/${DNS_ENGINE}" "/var/lib/${DNS_ENGINE}"

    chown -R "${DNS_USER}:xray" "${DNS_ASSETS_DIR}" "${XRAY_RULES_DIR}" 2>/dev/null || true
    touch "${CUSTOM_ALLOW_FILE}" "${CUSTOM_DENY_FILE}" "${GEOHIDE_LIST_FILE}" "${GEOHIDE_HOSTS_FILE}"
    chown "${DNS_USER}:xray" "${CUSTOM_ALLOW_FILE}" "${CUSTOM_DENY_FILE}" "${GEOHIDE_LIST_FILE}" "${GEOHIDE_HOSTS_FILE}"
    chmod 0640 "${CUSTOM_ALLOW_FILE}" "${CUSTOM_DENY_FILE}" "${GEOHIDE_LIST_FILE}" "${GEOHIDE_HOSTS_FILE}"
}

save_persistent_settings() {
    DOH_HOST="${ROOT_DOMAIN}"
    if [[ -f "${SETTINGS_FILE}" ]]; then
        cp -p "${SETTINGS_FILE}" "${SETTINGS_FILE}.bak" 2>/dev/null || true
        chmod 0600 "${SETTINGS_FILE}.bak" 2>/dev/null || true
    fi

    local eff_profile="cloudflare"
    local eff_dns_provider="cloudflare"
    local eff_tls_mode="acme-cloudflare"
    if is_hostname_profile; then
        eff_profile="hostname"
        eff_dns_provider="external"
        eff_tls_mode="existing-certbot"
    fi

    local tmp_settings="${SETTINGS_FILE}.tmp"
    cat > "${tmp_settings}" <<EOF
INSTALL_PROFILE="${eff_profile}"
DNS_PROVIDER="${eff_dns_provider}"
TLS_MODE="${eff_tls_mode}"
CONTAINER_MODE="${CONTAINER_MODE:-0}"
DNS_ENGINE="${DNS_ENGINE}"
DNS_USER="${DNS_USER}"
ROOT_DOMAIN="${ROOT_DOMAIN}"
DOH_HOST="${ROOT_DOMAIN}"
DOT_HOST="${DOT_HOST}"
DOT_WHITELIST_ENABLED="${DOT_WHITELIST_ENABLED}"
DOT_WHITELIST_MODE="${DOT_WHITELIST_MODE}"
SELECTED_DOMAIN_GROUPS="${SELECTED_DOMAIN_GROUPS:-ALL}"
EXCLUDE_GOOGLE_SYS="${EXCLUDE_GOOGLE_SYS}"
INCLUDE_XBOX_IPIFY="${INCLUDE_XBOX_IPIFY}"
SERVER_IPV4="${SERVER_IPV4}"
SERVER_IPV6="${SERVER_IPV6}"
HAS_IPV6="${HAS_IPV6}"
PRIMARY_IFACE="${PRIMARY_IFACE}"
ACME_EMAIL="${ACME_EMAIL:-}"
EOF
    if is_hostname_profile; then
        local profile_key
        for profile_key in PROVIDER_HOSTNAME PUBLIC_IPV4 PUBLIC_IPV6 HOSTNAME_CERT_LINEAGE HOSTNAME_ACME_WEBROOT HOSTNAME_RENEWAL_CONF; do
            printf '%s=%q\n' "${profile_key}" "${!profile_key:-}" >> "${tmp_settings}"
        done
    fi
    chmod 0600 "${tmp_settings}"
    mv -f "${tmp_settings}" "${SETTINGS_FILE}"

    local tmp_vars="${ROUTING_VARS_FILE}.tmp"
    cat > "${tmp_vars}" <<EOF
DNS_ENGINE="${DNS_ENGINE}"
DOT_WHITELIST_ENABLED="${DOT_WHITELIST_ENABLED}"
DOT_WHITELIST_MODE="${DOT_WHITELIST_MODE}"
SELECTED_DOMAIN_GROUPS="${SELECTED_DOMAIN_GROUPS:-ALL}"
EXCLUDE_GOOGLE_SYS="${EXCLUDE_GOOGLE_SYS}"
INCLUDE_XBOX_IPIFY="${INCLUDE_XBOX_IPIFY}"
SERVER_IPV4="${SERVER_IPV4}"
EOF
    chown "${DNS_USER}:xray" "${tmp_vars}"
    chmod 0640 "${tmp_vars}"
    mv -f "${tmp_vars}" "${ROUTING_VARS_FILE}"

    local tmp_secrets="${SECRETS_FILE}.tmp"
    if is_hostname_profile; then
        cat > "${tmp_secrets}" <<EOF
DOH_PATH="${DOH_PATH}"
EOF
    else
        cat > "${tmp_secrets}" <<EOF
DOH_PATH="${DOH_PATH}"
CF_API_TOKEN="${CF_API_TOKEN}"
EOF
    fi
    if [[ -n "${AGH_ADMIN_USER:-}" ]]; then
        printf 'AGH_ADMIN_USER="%s"\n' "${AGH_ADMIN_USER}" >> "${tmp_secrets}"
    fi
    if [[ -n "${AGH_ADMIN_PASS:-}" ]]; then
        printf 'AGH_ADMIN_PASS="%s"\n' "${AGH_ADMIN_PASS}" >> "${tmp_secrets}"
    fi
    chmod 0600 "${tmp_secrets}"
    mv -f "${tmp_secrets}" "${SECRETS_FILE}"
}

record_installed_versions() {
    if [[ -z "${NGINX_INSTALLED_VER:-}" ]] && command -v nginx >/dev/null 2>&1; then
        NGINX_INSTALLED_VER="$(nginx -v 2>&1 | awk -F'/' '{print $2}' || echo "unknown")"
    fi
    NGINX_INSTALLED_VER="${NGINX_INSTALLED_VER:-unknown}"
    local tmp_ver="${VERSIONS_FILE}.tmp"
    cat > "${tmp_ver}" <<EOF
INSTALL_DATE="$(date -Is)"
INSTALLER_VERSION="${INSTALLER_VERSION}"
DNS_ENGINE="${DNS_ENGINE}"
DNS_VERSION="${DNS_INSTALLED_VER}"
DNS_SOURCE_URL="${DNS_SOURCE_URL}"
XRAY_VERSION="${XRAY_INSTALLED_VER}"
XRAY_SOURCE_URL="${XRAY_SOURCE_URL}"
NGINX_VERSION="${NGINX_INSTALLED_VER}"
NGINX_SOURCE="http://nginx.org/packages/${OS_ID}"
GEOHIDE_REPO="${GEOHIDE_REPO}"
GEOHIDE_SOURCE_URL="${GEOHIDE_RAW_URL}"
EOF
    chmod 0640 "${tmp_ver}"
    mv -f "${tmp_ver}" "${VERSIONS_FILE}"
}

ssh_is_installed() {
    command -v sshd >/dev/null 2>&1 && [[ -f /etc/ssh/sshd_config ]]
}

ssh_ensure_runtime_dir() {
    if [[ ! -d /run/sshd ]]; then
        install -d -m 0755 -o root -g root /run/sshd
    fi
}

ssh_get_effective_param() {
    local param_name="$1"
    local test_user="${2:-}"
    ssh_ensure_runtime_dir
    local out=""
    if [[ -n "${test_user}" ]]; then
        out="$(sshd -T -C "user=${test_user},host=localhost,addr=127.0.0.1" 2>/dev/null || sshd -T 2>/dev/null || true)"
    else
        out="$(sshd -T 2>/dev/null || true)"
    fi
    awk -v k="${param_name,,}" 'tolower($1) == k { $1=""; sub(/^[[:space:]]+/, ""); print; exit }' <<<"${out}"
}

ssh_get_all_effective_ports() {
    ssh_ensure_runtime_dir
    local ports=""
    if command -v sshd >/dev/null 2>&1; then
        ports="$(sshd -T 2>/dev/null | awk 'tolower($1) == "port" { print $2 }' | sort -nu | paste -sd ' ' - || true)"
    fi
    if [[ "${SSH_SOCKET_ACTIVE:-0}" -eq 1 ]]; then
        local sock_ports
        sock_ports="$(systemctl cat ssh.socket 2>/dev/null | awk -F= '/^[[:space:]]*ListenStream=/ {
            v=$2; gsub(/^[[:space:]]+|[[:space:]]+$/, "", v);
            if (v == "") { delete p; next }
            sub(/^.*:/, "", v);
            if (v ~ /^[0-9]+$/) p[v]=1
        } END { for (k in p) print k }' | sort -nu | paste -sd ' ' - || true)"
        if [[ -n "${sock_ports}" ]]; then
            ports="${sock_ports}"
        fi
    fi
    if [[ -z "${ports}" ]]; then
        ports="$(ss -tlnp 2>/dev/null | awk '/(sshd|ssh\.socket)/ {split($4,a,":"); print a[length(a)]}' | sort -nu | paste -sd ' ' - || true)"
    fi
    printf '%s' "${ports:-22}"
}
