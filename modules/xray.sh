#!/usr/bin/env bash
# SMARTDNS_MODULE_NAME=xray
# SMARTDNS_MODULE_API=1
# SMARTDNS_MODULE_VERSION=5.0.0-stealth
# Xray-core installation (SHA-256) and transparent SNI proxy configuration

install_xray_binary() {
    local tag_name="${XRAY_DEFAULT_VER}"
    local zip_url=""

    case "${CPU_ARCH}" in
        x86_64)
            zip_url="https://github.com/XTLS/Xray-core/releases/download/${tag_name}/Xray-linux-64.zip"
            ;;
        aarch64)
            zip_url="https://github.com/XTLS/Xray-core/releases/download/${tag_name}/Xray-linux-arm64-v8a.zip"
            ;;
        *)
            log_error_tr "xray.log" "M_0091" "${CPU_ARCH}"
            exit 1
            ;;
    esac

    log_info_tr "xray.log" "M_0092" "${tag_name}"
    local api_json=""
    if api_json="$(curl -fsSL --retry 2 --connect-timeout 10 https://api.github.com/repos/XTLS/Xray-core/releases/latest 2>/dev/null)"; then
        local latest_tag
        latest_tag="$(printf '%s' "${api_json}" | jq -r '.tag_name // empty')"
        local pre_flag
        pre_flag="$(printf '%s' "${api_json}" | jq -r '.prerelease // true')"
        if [[ -n "${latest_tag}" && "${latest_tag}" != "null" && "${pre_flag}" == "false" ]]; then
            tag_name="${latest_tag}"
            if [[ "${CPU_ARCH}" == "x86_64" ]]; then
                zip_url="https://github.com/XTLS/Xray-core/releases/download/${tag_name}/Xray-linux-64.zip"
            else
                zip_url="https://github.com/XTLS/Xray-core/releases/download/${tag_name}/Xray-linux-arm64-v8a.zip"
            fi
        fi
    else
        log_warn_tr "xray.log" "M_0093" "${zip_url}"
    fi

    local dgst_url="${zip_url}.dgst"
    local tmp_dir
    tmp_dir="$(mktemp -d /tmp/xray-install.XXXXXX)"

    log_info_tr "xray.log" "M_0094" "${tag_name}" "${zip_url}"
    curl -fsSL --retry 3 --connect-timeout 15 -o "${tmp_dir}/Xray.zip" "${zip_url}"
    curl -fsSL --retry 3 --connect-timeout 15 -o "${tmp_dir}/Xray.zip.dgst" "${dgst_url}"

    local expected_sha256
    expected_sha256="$(awk -F'= ' '/SHA2-256=/ {print $2; exit}' "${tmp_dir}/Xray.zip.dgst" | tr -d ' \r\n')"
    local actual_sha256
    actual_sha256="$(sha256sum "${tmp_dir}/Xray.zip" | awk '{print $1}')"

    if [[ -z "${expected_sha256}" || "${expected_sha256}" != "${actual_sha256}" ]]; then
        rm -rf "${tmp_dir}"
        log_error_tr "xray.log" "M_0095" "${expected_sha256}" "${actual_sha256}"
        exit 1
    fi

    unzip -q "${tmp_dir}/Xray.zip" -d "${tmp_dir}/unpacked"
    if [[ ! -x "${tmp_dir}/unpacked/xray" ]]; then
        chmod +x "${tmp_dir}/unpacked/xray"
    fi

    local ver_out
    ver_out="$("${tmp_dir}/unpacked/xray" version | sed -n '1p')"
    install -m 0755 -o root -g root "${tmp_dir}/unpacked/xray" /usr/local/bin/xray.new
    mv -f /usr/local/bin/xray.new /usr/local/bin/xray
    rm -rf "${tmp_dir}"

    XRAY_INSTALLED_VER="${tag_name}"
    XRAY_SOURCE_URL="${zip_url}"
    log_info_tr "xray.log" "M_0096" "${ver_out}" "${tag_name}"
}

configure_xray_base() {
    log_info_tr "xray.log" "M_0129"
    install -d -m 0750 -o xray -g xray /var/log/xray
    touch /var/log/xray/access.log /var/log/xray/error.log
    chown xray:xray /var/log/xray/access.log /var/log/xray/error.log
    chmod 0640 /var/log/xray/access.log /var/log/xray/error.log

    cat > "${XRAY_CONF_DIR}/00-base.json.tmp" <<EOF
{
  "log": {
    "access": "/var/log/xray/access.log",
    "error": "/var/log/xray/error.log",
    "loglevel": "warning"
  },
  "dns": {
    "servers": [
      "https+local://1.1.1.1/dns-query",
      "https+local://8.8.8.8/dns-query"
    ],
    "queryStrategy": "UseIPv4"
  },
  "inbounds": [
    {
      "tag": "https-in",
      "listen": "0.0.0.0",
      "port": 8444,
      "protocol": "dokodemo-door",
      "settings": {
        "address": "127.0.0.1",
        "port": 443,
        "network": "tcp",
        "followRedirect": false
      },
      "sniffing": {
        "enabled": true,
        "destOverride": ["tls"],
        "routeOnly": false
      },
      "streamSettings": {
        "sockopt": {
          "tcpKeepAliveInterval": 120,
          "tcpNoDelay": true
        }
      }
    },
    {
      "tag": "dot-in",
      "listen": "0.0.0.0",
      "port": 853,
      "protocol": "dokodemo-door",
      "settings": {
        "address": "127.0.0.1",
        "port": 8853,
        "network": "tcp",
        "followRedirect": false
      },
      "sniffing": {
        "enabled": true,
        "destOverride": ["tls"],
        "routeOnly": true
      },
      "streamSettings": {
        "sockopt": {
          "tcpKeepAliveInterval": 60,
          "tcpNoDelay": true
        }
      }
    }
  ],
  "outbounds": [
    {
      "tag": "direct-v4",
      "protocol": "freedom",
      "settings": {},
      "streamSettings": {
        "sockopt": {
          "domainStrategy": "UseIPv4",
          "tcpKeepAliveInterval": 120
        }
      }
    },
    {
      "tag": "nginx-local",
      "protocol": "freedom",
      "settings": {
        "redirect": "127.0.0.1:9444",
        "proxyProtocol": 1
      }
    },
    {
      "tag": "dot-backend",
      "protocol": "freedom",
      "settings": {
        "redirect": "127.0.0.1:8853",
        "proxyProtocol": 1
      }
    },
    {
      "tag": "block",
      "protocol": "blackhole",
      "settings": {}
    }
  ]
}
EOF
    backup_file_before_modify "${XRAY_CONF_DIR}/00-base.json" "xray" || return 1
    chown root:xray "${XRAY_CONF_DIR}/00-base.json.tmp"
    chmod 0640 "${XRAY_CONF_DIR}/00-base.json.tmp"
    mv -f "${XRAY_CONF_DIR}/00-base.json.tmp" "${XRAY_CONF_DIR}/00-base.json"
}
