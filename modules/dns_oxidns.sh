#!/usr/bin/env bash
# SMARTDNS_MODULE_NAME=dns_oxidns
# SMARTDNS_MODULE_API=1
# SMARTDNS_MODULE_VERSION=5.0.0-stealth
# OxiDNS binary installation (SHA-256), configuration and systemd unit

install_oxidns_binary() {
    if [[ "${CPU_ARCH}" != "x86_64" ]]; then
        log_error_tr "dns.log" "M_0097" "${CPU_ARCH}"
        exit 1
    fi

    local target_ver="${OXIDNS_DEFAULT_VER}"
    local target_url="${OXIDNS_DEFAULT_URL}"
    local target_sha_url=""
    local expected_sha256="${OXIDNS_DEFAULT_SHA256}"

    log_info_tr "dns.log" "M_0098" "${OXIDNS_REPO}"
    local latest_json=""
    if latest_json="$(curl -fsSL --retry 2 --connect-timeout 10 https://api.github.com/repos/svenshi/oxidns/releases/latest 2>/dev/null)"; then
        local latest_tag
        latest_tag="$(printf '%s' "${latest_json}" | jq -r '.tag_name // empty')"
        local latest_pre
        latest_pre="$(printf '%s' "${latest_json}" | jq -r '.prerelease // true')"
        local latest_asset
        latest_asset="$(printf '%s' "${latest_json}" | jq -r '.assets[]? | select(.name | test("x86_64.*linux.*tar\\.gz$")) | .browser_download_url' | sed -n '1p')"
        local latest_sha_asset
        latest_sha_asset="$(printf '%s' "${latest_json}" | jq -r '.assets[]? | select(.name | test("(x86_64.*linux.*tar\\.gz\\.sha256|checksums?\\.txt|SHA256SUMS)$"; "i")) | .browser_download_url' | sed -n '1p')"
        if [[ -n "${latest_tag}" && "${latest_pre}" == "false" && -n "${latest_asset}" ]]; then
            if [[ "${latest_asset}" == "${OXIDNS_DEFAULT_URL}" ]]; then
                target_ver="${OXIDNS_DEFAULT_VER}"
                target_url="${OXIDNS_DEFAULT_URL}"
                expected_sha256="${OXIDNS_DEFAULT_SHA256}"
            elif [[ -n "${latest_sha_asset}" ]]; then
                target_ver="${latest_tag}"
                target_url="${latest_asset}"
                target_sha_url="${latest_sha_asset}"
                expected_sha256=""
            else
                # Never silently install an unverified newer release without checksums; stay on pinned verified version
                target_ver="${OXIDNS_DEFAULT_VER}"
                target_url="${OXIDNS_DEFAULT_URL}"
                expected_sha256="${OXIDNS_DEFAULT_SHA256}"
            fi
        fi
    fi

    local tmp_dir
    tmp_dir="$(mktemp -d /tmp/oxidns-install.XXXXXX)"
    log_info_tr "dns.log" "M_0099" "${target_ver}" "${target_url}"
    curl -fsSL --retry 3 --connect-timeout 15 -o "${tmp_dir}/oxidns.tar.gz" "${target_url}"

    if [[ -n "${target_sha_url}" ]]; then
        curl -fsSL --retry 3 --connect-timeout 10 -o "${tmp_dir}/oxidns.sha256" "${target_sha_url}"
        local oxi_asset_name
        oxi_asset_name="$(basename "${target_url}")"
        expected_sha256="$(awk -v f="${oxi_asset_name}" 'NF==1 && $1 ~ /^[0-9a-fA-F]{64}$/ {print tolower($1); exit} ($2 == f || $2 == ("./" f) || $2 == ("*" f)) && $1 ~ /^[0-9a-fA-F]{64}$/ {print tolower($1); exit}' "${tmp_dir}/oxidns.sha256")"
    fi

    local oxi_act_sha
    oxi_act_sha="$(sha256sum "${tmp_dir}/oxidns.tar.gz" | awk '{print tolower($1)}')"
    if [[ -z "${expected_sha256}" || "${expected_sha256}" != "${oxi_act_sha}" ]]; then
        rm -rf "${tmp_dir}"
        log_error_tr "dns.log" "M_0095" "${expected_sha256:-missing}" "${oxi_act_sha}"
        exit 1
    fi

    if ! gzip -t "${tmp_dir}/oxidns.tar.gz" 2>/dev/null; then
        rm -rf "${tmp_dir}"
        log_error_tr "dns.log" "M_0100"
        exit 1
    fi

    tar -xzf "${tmp_dir}/oxidns.tar.gz" -C "${tmp_dir}"
    local bin_path
    bin_path="$(find "${tmp_dir}" -type f -name "oxidns" | sed -n '1p')"
    if [[ -z "${bin_path}" ]]; then
        rm -rf "${tmp_dir}"
        log_error_tr "dns.log" "M_0101"
        exit 1
    fi
    chmod 0755 "${bin_path}"

    local actual_ver
    actual_ver="$("${bin_path}" --version 2>&1 || "${bin_path}" -V 2>&1 || echo "${target_ver}")"
    install -m 0755 -o root -g root "${bin_path}" /usr/local/bin/oxidns.new
    mv -f /usr/local/bin/oxidns.new /usr/local/bin/oxidns
    rm -rf "${tmp_dir}"

    DNS_INSTALLED_VER="${target_ver} (${actual_ver})"
    DNS_SOURCE_URL="${target_url}"
    log_info_tr "dns.log" "M_0102" "${DNS_INSTALLED_VER}"
}

_oxidns_append_dot_block() {
    local plugin_type="$1"
    local cfg_file="$2"
    cat >> "${cfg_file}" <<EOF_OXI_DOT

  - tag: dot_local
    type: ${plugin_type}
    args:
      entry: "main"
      listen: "127.0.0.1:8853"
      cert: "${CERT_DIR}/fullchain.pem"
      key: "${CERT_DIR}/privkey.pem"
EOF_OXI_DOT
}

configure_oxidns_engine() {
    log_info_tr "dns.log" "M_0126"
    install -d -m 0750 -o oxidns -g oxidns /var/lib/oxidns

    render_dns_domain_lists_from_cache

    cat > /etc/oxidns/config.yaml.tmp <<EOF
log:
  level: info

plugins:
  - tag: ads_domains
type: geosite
args:
  file: "/var/lib/dns-assets/geosite.dat"
  selectors:
    - "category-ads-all"

  - tag: proxied_sites
type: domain_set
args:
  files:
    - "/var/lib/dns-assets/geohide-domains.txt"

  - tag: smart_a
type: hosts
args:
  files:
    - "/var/lib/dns-assets/geohide-hosts.txt"

  - tag: cache
type: cache
args:
  size: 4096
  short_circuit: true
  cache_negative: true

  - tag: upstream_doh
type: forward
args:
  upstreams:
    - addr: "https://1.1.1.1/dns-query"
    - addr: "https://8.8.8.8/dns-query"

  - tag: main
type: sequence
args:
  - matches: "qname \$ads_domains"
    exec: "reject 3"
  - matches:
      - "qname \$proxied_sites"
      - "qtype 64 65"
    exec: "reject 5"
  - matches:
      - "qname \$proxied_sites"
      - "qtype 1 28"
    exec: "\$smart_a"
  - matches: "has_resp"
    exec: "accept"
  - exec: "\$cache"
  - matches: "!has_resp"
    exec: "\$upstream_doh"

  - tag: udp_local
type: udp_server
args:
  entry: "main"
  listen: "127.0.0.1:5353"

  - tag: tcp_local
type: tcp_server
args:
  entry: "main"
  listen: "127.0.0.1:5353"

  - tag: doh_local
type: http_server
args:
  listen: "127.0.0.1:8053"
  entries:
    - path: "/dns-query"
      exec: "main"
EOF
    cp -f /etc/oxidns/config.yaml.tmp /etc/oxidns/config.yaml.base
    local dot_applied=0 dot_type
    if [[ -x /usr/local/bin/oxidns && -s "${CERT_DIR}/fullchain.pem" && -s "${CERT_DIR}/privkey.pem" ]]; then
        for dot_type in tls_server tcp_server dot_server; do
            cp -f /etc/oxidns/config.yaml.base /etc/oxidns/config.yaml.tmp
            _oxidns_append_dot_block "${dot_type}" /etc/oxidns/config.yaml.tmp
            if /usr/local/bin/oxidns check -c /etc/oxidns/config.yaml.tmp -d /var/lib/oxidns >/dev/null 2>&1; then
                dot_applied=1
                log_info "dns.log" "OxiDNS native DoT listener configured on 127.0.0.1:8853 (plugin: ${dot_type})."
                break
            fi
        done
    fi
    if [[ "${dot_applied}" -eq 0 ]]; then
        cp -f /etc/oxidns/config.yaml.base /etc/oxidns/config.yaml.tmp
        _oxidns_append_dot_block "tls_server" /etc/oxidns/config.yaml.tmp
    fi
    rm -f /etc/oxidns/config.yaml.base

    backup_file_before_modify "/etc/oxidns/config.yaml" "oxidns" || return 1
    chown oxidns:oxidns /etc/oxidns/config.yaml.tmp
    chmod 0640 /etc/oxidns/config.yaml.tmp
    mv -f /etc/oxidns/config.yaml.tmp /etc/oxidns/config.yaml
}

write_oxidns_systemd_unit() {
    cat > /etc/systemd/system/oxidns.service <<'EOF'
[Unit]
Description=OxiDNS SmartDNS Server
After=network-online.target
Wants=network-online.target
StartLimitIntervalSec=120
StartLimitBurst=5

[Service]
Type=simple
User=oxidns
Group=oxidns
SupplementaryGroups=xray ssl-smartdns
WorkingDirectory=/var/lib/oxidns
ExecStartPre=/usr/local/bin/oxidns check -c /etc/oxidns/config.yaml -d /var/lib/oxidns
ExecStart=/usr/local/bin/oxidns start -c /etc/oxidns/config.yaml -d /var/lib/oxidns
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
ReadWritePaths=/var/lib/oxidns
ReadOnlyPaths=/etc/oxidns /var/lib/dns-assets /etc/ssl/smartdns

[Install]
WantedBy=multi-user.target
EOF
}
