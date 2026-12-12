#!/usr/bin/env bash
# SMARTDNS_MODULE_NAME=dns_adguardhome
# SMARTDNS_MODULE_API=1
# SMARTDNS_MODULE_VERSION=5.0.0-stealth
# AdGuardHome binary installation (SHA-256), configuration and systemd unit

install_adguardhome_binary() {
    log_info_tr "dns.log" "M_0103"
    local api_json
    api_json="$(curl -fsSL --retry 3 --connect-timeout 10 https://api.github.com/repos/AdguardTeam/AdGuardHome/releases/latest)"
    local tag_name
    tag_name="$(printf '%s' "${api_json}" | jq -r '.tag_name')"
    local pre_flag
    pre_flag="$(printf '%s' "${api_json}" | jq -r '.prerelease')"
    if [[ -z "${tag_name}" || "${tag_name}" == "null" || "${pre_flag}" != "false" ]]; then
        log_error_tr "dns.log" "M_0104"
        exit 1
    fi

    local agh_arch=""
    case "${CPU_ARCH}" in
        x86_64)  agh_arch="amd64" ;;
        aarch64) agh_arch="arm64" ;;
        *)
            log_error_tr "dns.log" "M_0105" "${CPU_ARCH}"
            exit 1
            ;;
    esac

    local tar_name="AdGuardHome_linux_${agh_arch}.tar.gz"
    local tar_url="https://github.com/AdguardTeam/AdGuardHome/releases/download/${tag_name}/${tar_name}"
    local csum_url="https://github.com/AdguardTeam/AdGuardHome/releases/download/${tag_name}/checksums.txt"
    local tmp_dir
    tmp_dir="$(mktemp -d /tmp/agh-install.XXXXXX)"
    curl -fsSL --retry 3 --connect-timeout 15 -o "${tmp_dir}/agh.tar.gz" "${tar_url}"
    curl -fsSL --retry 3 --connect-timeout 15 -o "${tmp_dir}/checksums.txt" "${csum_url}"

    local expected_sha256 actual_sha256
    expected_sha256="$(awk -v f="${tar_name}" '$2 == f || $2 == ("./" f) {print $1; exit}' "${tmp_dir}/checksums.txt" | tr -d ' \r\n')"
    actual_sha256="$(sha256sum "${tmp_dir}/agh.tar.gz" | awk '{print $1}')"
    if [[ -z "${expected_sha256}" || "${expected_sha256}" != "${actual_sha256}" ]]; then
        rm -rf "${tmp_dir}"
        log_error_tr "dns.log" "M_0095" "${expected_sha256}" "${actual_sha256}"
        exit 1
    fi

    tar -xzf "${tmp_dir}/agh.tar.gz" -C "${tmp_dir}"
    if [[ ! -f "${tmp_dir}/AdGuardHome/AdGuardHome" ]]; then
        rm -rf "${tmp_dir}"
        log_error_tr "dns.log" "M_0106"
        exit 1
    fi

    chmod 0755 "${tmp_dir}/AdGuardHome/AdGuardHome"
    local ver_out
    ver_out="$("${tmp_dir}/AdGuardHome/AdGuardHome" --version 2>&1 | sed -n '1p')"
    install -m 0755 -o root -g root "${tmp_dir}/AdGuardHome/AdGuardHome" /usr/local/bin/AdGuardHome.new
    mv -f /usr/local/bin/AdGuardHome.new /usr/local/bin/AdGuardHome
    rm -rf "${tmp_dir}"

    DNS_INSTALLED_VER="${tag_name} (${ver_out})"
    DNS_SOURCE_URL="${tar_url}"
    log_info_tr "dns.log" "M_0107" "${DNS_INSTALLED_VER}"
}

configure_adguardhome_engine() {
    log_info_tr "dns.log" "M_0127"
    install -d -m 0750 -o adguard -g adguard /etc/adguardhome /var/lib/adguardhome

    render_dns_domain_lists_from_cache

    local existing_agh_user=""
    local existing_agh_pass=""
    if [[ -f "${SECRETS_FILE}" ]]; then
        existing_agh_user="$(awk -F'"' '/^AGH_ADMIN_USER=/ {print $2}' "${SECRETS_FILE}" 2>/dev/null || true)"
        existing_agh_pass="$(awk -F'"' '/^AGH_ADMIN_PASS=/ {print $2}' "${SECRETS_FILE}" 2>/dev/null || true)"
    fi

    if [[ -n "${existing_agh_user}" && -n "${existing_agh_pass}" ]]; then
        AGH_ADMIN_USER="${existing_agh_user}"
        AGH_ADMIN_PASS="${existing_agh_pass}"
    else
        AGH_ADMIN_USER="admin_$(generate_random_lower 6)"
        AGH_ADMIN_PASS="$(generate_random_alnum 24)"
        cat >> "${SECRETS_FILE}" <<EOF
AGH_PANEL_URL="http://127.0.0.1:8053 (через SSH-туннель)"
AGH_ADMIN_USER="${AGH_ADMIN_USER}"
AGH_ADMIN_PASS="${AGH_ADMIN_PASS}"
EOF
    fi

    local agh_pass_hash=""
    if python3 -c "import bcrypt" >/dev/null 2>&1; then
        agh_pass_hash="$(AGH_ADMIN_PASS="${AGH_ADMIN_PASS}" python3 -c 'import bcrypt, os; print(bcrypt.hashpw(os.environ["AGH_ADMIN_PASS"].encode(), bcrypt.gensalt(rounds=10)).decode())')"
    elif command -v htpasswd >/dev/null 2>&1; then
        agh_pass_hash="$(htpasswd -nbB "" "${AGH_ADMIN_PASS}" | cut -d: -f2)"
    else
        log_error_tr "dns.log" "M_0128"
        exit 1
    fi

    cat > /etc/adguardhome/AdGuardHome.yaml.tmp <<EOF
http:
  address: 127.0.0.1:8053
  session_ttl: 720h
users:
  - name: "${AGH_ADMIN_USER}"
password: "${agh_pass_hash}"
dns:
  bind_hosts:
- 127.0.0.1
  port: 5353
  upstream_dns:
- https://1.1.1.1/dns-query
- https://8.8.8.8/dns-query
  bootstrap_dns:
- 1.1.1.1
- 8.8.8.8
  cache_size: 4194304
  ratelimit: 0
  refuse_any: true
  serve_plain_dns: true
tls:
  enabled: true
  server_name: "${DOT_HOST:-${ROOT_DOMAIN}}"
  force_https: false
  port_https: 0
  port_dns_over_tls: 8853
  port_dns_over_quic: 0
  certificate_path: "${CERT_DIR}/fullchain.pem"
  private_key_path: "${CERT_DIR}/privkey.pem"
  allow_unencrypted_doh: true
filtering:
  protection_enabled: true
  filtering_enabled: true
  filters_update_interval: 24
  safe_fs_patterns:
- /var/lib/dns-assets/*
- /var/lib/adguardhome/*
filters:
  - enabled: true
url: https://adguardteam.github.io/AdGuardSDNSFilter/Filters/filter.txt
name: AdGuard DNS filter
id: 1
  - enabled: true
url: /var/lib/dns-assets/ag-smartdns-rules.txt
name: GeoHide SmartDNS Rules
id: 2
schema_version: 29
EOF
    backup_file_before_modify "/etc/adguardhome/AdGuardHome.yaml" "adguardhome" || return 1
    chown adguard:adguard /etc/adguardhome/AdGuardHome.yaml.tmp
    chmod 0640 /etc/adguardhome/AdGuardHome.yaml.tmp
    mv -f /etc/adguardhome/AdGuardHome.yaml.tmp /etc/adguardhome/AdGuardHome.yaml
}

write_adguardhome_systemd_unit() {
    cat > /etc/systemd/system/adguardhome.service <<'EOF'
[Unit]
Description=AdGuardHome SmartDNS Server
After=network-online.target
Wants=network-online.target
StartLimitIntervalSec=120
StartLimitBurst=5

[Service]
Type=simple
User=adguard
Group=adguard
SupplementaryGroups=xray ssl-smartdns
WorkingDirectory=/var/lib/adguardhome
ExecStart=/usr/local/bin/AdGuardHome -c /etc/adguardhome/AdGuardHome.yaml -w /var/lib/adguardhome --no-check-update
Restart=on-failure
RestartSec=3s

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
ReadWritePaths=/etc/adguardhome /var/lib/adguardhome
ReadOnlyPaths=/var/lib/dns-assets /etc/ssl/smartdns

[Install]
WantedBy=multi-user.target
EOF
}
