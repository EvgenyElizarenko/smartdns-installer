#!/usr/bin/env bash
# SMARTDNS_MODULE_NAME=validation
# SMARTDNS_MODULE_API=1
# SMARTDNS_MODULE_VERSION=5.0.0-stealth
# Runtime health checks and DNS backend isolated verification

wait_for_dns_backend_ready() {
    local target_svc="${1:-${DNS_ENGINE}}"
    local _attempt
    for _attempt in {1..20}; do
        if systemctl is-active --quiet "${target_svc}" 2>/dev/null \
            && ss -ulnp 2>/dev/null | grep -q "127.0.0.1:5353 " \
            && ss -tlnp 2>/dev/null | grep -q "127.0.0.1:5353 " \
            && ss -tlnp 2>/dev/null | grep -q "127.0.0.1:8053 "; then
            return 0
        fi
        sleep 1
    done
    return 1
}

verify_dns_backend_isolated() {
    local expected_engine="${DNS_ENGINE}"
    local other_engine="adguardhome"
    [[ "${expected_engine}" == "adguardhome" ]] && other_engine="oxidns"

    printf '==============================================================================\n'
    printf_tr "M_0147" "${expected_engine}"
    printf '==============================================================================\n'

    # 1. Service state & no port conflict
    if ! systemctl is-active --quiet "${expected_engine}"; then
        log_error_tr "dns.log" "M_0148" "${expected_engine}"
        return 1
    fi
    if systemctl is-active --quiet "${other_engine}" 2>/dev/null; then
        log_error_tr "dns.log" "M_0149" "${other_engine}"
        return 1
    fi
    printf_tr "M_0150" "${expected_engine}" "${other_engine}"

    # 2. Listening sockets check (127.0.0.1:5353 UDP/TCP and 127.0.0.1:8053 TCP)
    if ss -ulnp | grep -q "127.0.0.1:5353 " && ss -tlnp | grep -q "127.0.0.1:5353 " && ss -tlnp | grep -q "127.0.0.1:8053 "; then
        printf_tr "M_0151"
    else
        log_error_tr "dns.log" "M_0152" "${expected_engine}"
        return 1
    fi

    # 3. Upstream A resolution + Cache test
    local upstream_ip
    upstream_ip="$(dig +time=4 +tries=2 +short @127.0.0.1 -p 5353 example.com A | sed -n '1p' || true)"
    if ! validate_single_ipv4 "${upstream_ip}" || [[ "${upstream_ip}" == "${SERVER_IPV4}" ]]; then
        log_error_tr "dns.log" "M_0153" "${expected_engine}" "${upstream_ip:-пусто}"
        return 1
    fi
    local cached_ip
    cached_ip="$(dig +time=2 +tries=1 +short @127.0.0.1 -p 5353 example.com A | sed -n '1p' || true)"
    if [[ "${cached_ip}" != "${upstream_ip}" ]]; then
        log_error_tr "dns.log" "M_0154"
        return 1
    fi
    printf_tr "M_0155" "${upstream_ip}"

    # 4-5. SmartDNS A spoofing, AAAA NODATA & HTTPS TYPE65 (динамический домен из активных групп)
    local test_dom
    test_dom="$(get_test_proxied_domain)"
    if [[ -z "${test_dom}" ]]; then
        printf_tr "M_0366" "${SELECTED_DOMAIN_GROUPS:-NONE}"
    else
        local spoofed_ip=""
        for i in {1..15}; do
            spoofed_ip="$(dig +time=2 +tries=1 +short @127.0.0.1 -p 5353 "probe-${i}.${test_dom}" A | sed -n '1p' || true)"
            if [[ "${spoofed_ip}" == "${SERVER_IPV4}" ]]; then
                break
            fi
            sleep 1
        done
        spoofed_ip="$(dig +time=3 +tries=2 +short @127.0.0.1 -p 5353 "${test_dom}" A | sed -n '1p' || true)"
        if [[ "${spoofed_ip}" != "${SERVER_IPV4}" ]]; then
            log_error_tr "dns.log" "M_0156" "${expected_engine}" "${SERVER_IPV4}" "${spoofed_ip:-пусто}"
            return 1
        fi
        printf_tr "M_0157" "${SERVER_IPV4}"

        local aaaa_resp https_resp
        aaaa_resp="$(dig +time=3 +tries=2 @127.0.0.1 -p 5353 "${test_dom}" AAAA || true)"
        https_resp="$(dig +time=3 +tries=2 @127.0.0.1 -p 5353 "${test_dom}" TYPE65 || true)"
        if ! grep -q "status: NOERROR" <<<"${aaaa_resp}" || ! grep -q "ANSWER: 0" <<<"${aaaa_resp}"; then
            log_error_tr "dns.log" "M_0158" "${expected_engine}"
            return 1
        fi
        if ! grep -Eq "status: (NOERROR|REFUSED)" <<<"${https_resp}" || ! grep -q "ANSWER: 0" <<<"${https_resp}"; then
            log_error_tr "dns.log" "M_0159" "${expected_engine}"
            return 1
        fi
        printf_tr "M_0160"
    fi

    # 6. Ad-blocking filter test (allow up to 10s on first AdGuardHome start while filter list initializes)
    local ad_blocked=0
    for _ in {1..10}; do
        local ad_out
        ad_out="$(dig +time=2 +tries=1 @127.0.0.1 -p 5353 doubleclick.net A || true)"
        if grep -q "NXDOMAIN" <<<"${ad_out}" || grep -Eq '[[:space:]]0\.0\.0\.0$' <<<"${ad_out}"; then
            ad_blocked=1
            break
        fi
        sleep 1
    done
    if [[ "${ad_blocked}" -ne 1 ]]; then
        log_error_tr "dns.log" "M_0161" "${expected_engine}"
        return 1
    fi
    printf_tr "M_0162"

    # 7. Direct RFC 8484 HTTP DoH POST on 127.0.0.1:8053/dns-query
    local local_doh_check
    local_doh_check="$(printf '\x12\x34\x01\x00\x00\x01\x00\x00\x00\x00\x00\x00\x07example\x03com\x00\x00\x01\x00\x01' | \
        curl -s -o /dev/null -w '%{http_code}:%{content_type}' \
        -H 'Content-Type: application/dns-message' --data-binary @- \
        'http://127.0.0.1:8053/dns-query' || echo '000:none')"
    if [[ "${local_doh_check}" != "200:application/dns-message" ]]; then
        log_error_tr "dns.log" "M_0163" "${local_doh_check}"
        return 1
    fi
    printf_tr "M_0164" "${local_doh_check}"
    printf '==============================================================================\n'
    return 0
}

assert_fresh_install_target() {
    [[ ! -f "${SETTINGS_FILE}" ]] || return 0
    local port svc proc_info
    for port in 80 443 853 5353 8053 8443 8444 8853 9443 9444; do
        proc_info="$(ss -H -lntup "sport = :${port}" 2>/dev/null || ss -H -lntu "sport = :${port}" 2>/dev/null || true)"
        if [[ -n "${proc_info}" ]]; then
            printf_err_tr "HN_17" "${port}" "$(printf '%s' "${proc_info}" | sed -n '1p')"
            return 1
        fi
    done
    for svc in nginx apache2 caddy xray oxidns adguardhome AdGuardHome caddy-naive sing-box; do
        if systemctl is-active --quiet "${svc}" 2>/dev/null; then
            printf_err_tr "HN_18" "${svc}"
            return 1
        fi
    done
    return 0
}
