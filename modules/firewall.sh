#!/usr/bin/env bash
# SMARTDNS_MODULE_NAME=firewall
# SMARTDNS_MODULE_API=1
# SMARTDNS_MODULE_VERSION=5.0.0-stealth
# UFW, iptables/ip6tables, ipset, sysctl, auth watchers and DoT whitelist CLI

firewall_collect_all_ssh_ports() {
    load_initial_setup_state
    ssh_detect_state
    local raw_ports="${SSH_CURRENT_PORTS} ${INITIAL_SETUP_SSH_PORT:-}"
    local ss_ports
    ss_ports="$(ss -tlnp 2>/dev/null | awk '/(sshd|ssh\.socket)/ {split($4,a,":"); print a[length(a)]}' | paste -sd ' ' - || true)"
    raw_ports="${raw_ports} ${ss_ports}"
    tr ' ' '\n' <<<"${raw_ports}" | awk '/^[0-9]+$/ && $1 >= 1 && $1 <= 65535' | sort -nu | paste -sd ' ' -
}

firewall_allow_all_ssh_ports_ufw() {
    command -v ufw >/dev/null 2>&1 || return 0
    local all_ssh_ports
    all_ssh_ports="$(firewall_collect_all_ssh_ports)"
    all_ssh_ports="${all_ssh_ports:-22}"
    local -a ssh_port_arr=()
    read -r -a ssh_port_arr <<<"${all_ssh_ports}"
    local sp
    for sp in "${ssh_port_arr[@]}"; do
        ufw allow "${sp}/tcp" comment 'SSH Access' >/dev/null 2>&1 || ufw allow "${sp}/tcp" >/dev/null 2>&1 || true
        if ! LC_ALL=C ufw show added 2>/dev/null | grep -Eq "allow[[:space:]]+${sp}/tcp"; then
            ufw allow "${sp}/tcp" >/dev/null 2>&1 || true
        fi
        log_info_tr "installation.log" "M_0508" "${sp}"
    done
}

firewall_verify_ssh_ports_open() {
    command -v ufw >/dev/null 2>&1 || return 0
    local all_ssh_ports
    all_ssh_ports="$(firewall_collect_all_ssh_ports)"
    all_ssh_ports="${all_ssh_ports:-22}"
    local -a ssh_port_arr=()
    read -r -a ssh_port_arr <<<"${all_ssh_ports}"
    local sp
    for sp in "${ssh_port_arr[@]}"; do
        if ! LC_ALL=C ufw status 2>/dev/null | grep -Eq "^${sp}/tcp([[:space:]]+\(v6\))?[[:space:]]+ALLOW"; then
            log_warn_tr "installation.log" "M_0509" "${sp}"
            ufw allow "${sp}/tcp" >/dev/null 2>&1 || true
        fi
        if ! ss -tlnp 2>/dev/null | grep -Eq ":${sp}[[:space:]]"; then
            log_warn_tr "installation.log" "M_0509" "${sp}"
        fi
    done
}

install_ipset_watchers() {
    log_info_tr "firewall.log" "M_0141"

    cat > /usr/local/bin/doh-ipset-watcher.sh <<'EOF'
#!/usr/bin/env bash
set -uo pipefail

LOG_FILE="/var/log/caddy/doh-auth.log"
FIREWALL_LOG="/var/log/oxidns-installer/firewall.log"
IPSET_SAVE="/var/lib/oxidns-installer/ipset-whitelist.save"

mkdir -p "$(dirname "${LOG_FILE}")" "$(dirname "${FIREWALL_LOG}")"
touch "${LOG_FILE}" "${FIREWALL_LOG}"

declare -gA LAST_SEEN
LAST_PERSIST=0

is_valid_ipv4() {
    local ip="$1"
    [[ "${ip}" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] || return 1
    local IFS='.'
    read -r o1 o2 o3 o4 <<<"${ip}"
    [[ "${o1}" -le 255 && "${o2}" -le 255 && "${o3}" -le 255 && "${o4}" -le 255 ]]
}

is_valid_ipv6() {
    local ip="$1"
    [[ "${ip}" =~ ^[0-9a-fA-F:]+$ ]] && [[ "${ip}" == *:* ]]
}

normalize_client_ip() {
    local raw="$1"
    if [[ "${raw}" =~ ^\[([0-9a-fA-F:]+)\]:[0-9]+$ ]]; then
        raw="${BASH_REMATCH[1]}"
    elif [[ "${raw}" =~ ^([0-9]{1,3}(\.[0-9]{1,3}){3}):[0-9]+$ ]]; then
        raw="${BASH_REMATCH[1]}"
    fi
    raw="${raw#::ffff:}"
    printf '%s' "${raw}"
}

tail -n 0 -F "${LOG_FILE}" 2>/dev/null | jq -r --unbuffered '
    select(type == "object")
    | [
        (.ts // 0 | tostring),
        (.logger // ""),
        (.request.client_ip // .request.remote_ip // ""),
        (.status // 0 | tostring),
        ((.resp_headers["Content-Type"][0] // .resp_headers["content-type"][0] // "") | tostring),
        (.size // 0 | tostring)
      ] | join("|")
' 2>/dev/null | while IFS='|' read -r ts logger_name raw_ip status resp_ctype bytes_sent; do
    [[ "${status:-}" == "200" ]] || continue

    ctype=""
    if [[ "${logger_name:-}" == "http.log.access.web_auth" ]]; then
        ctype="web-auth-verified"
    elif [[ "${logger_name:-}" == "http.log.access.doh_auth" ]]; then
        [[ "${resp_ctype:-}" == application/dns-message* ]] || continue
        [[ "${bytes_sent:-0}" =~ ^[0-9]+$ && "${bytes_sent}" -ge 12 ]] || continue
        ctype="${resp_ctype}"
    else
        continue
    fi

    client_ip="$(normalize_client_ip "${raw_ip:-}")"
    now="$(date +%s)"
    key="${ctype}:${client_ip}"
    prev="${LAST_SEEN[${key}]:-0}"

    if [[ "${ctype}" != "web-auth-verified" && $((now - prev)) -lt 60 ]]; then
        continue
    fi

    if is_valid_ipv4 "${client_ip}"; then
        [[ "${client_ip}" =~ ^(0\.|127\.|10\.|192\.168\.|169\.254\.|172\.(1[6-9]|2[0-9]|3[0-1])\.|100\.(6[4-9]|[7-9][0-9]|1[0-1][0-9]|12[0-7])\.) ]] && continue
        if ipset add smartdns_clients "${client_ip}" timeout 86400 -exist 2>/dev/null; then
            LAST_SEEN["${key}"]="${now}"
            if [[ "${ctype}" == "web-auth-verified" ]]; then
                ipset add dot_clients "${client_ip}" timeout 86400 -exist 2>/dev/null || true
                printf '[%s] [WEB-AUTH] Авторизован IPv4 %s через веб-закладку (TTL 86400s)\n' "$(date -Is)" "${client_ip}" >> "${FIREWALL_LOG}"
            else
                printf '[%s] [DOH-AUTH] Авторизован IPv4 %s (TTL 86400s)\n' "$(date -Is)" "${client_ip}" >> "${FIREWALL_LOG}"
            fi
        fi
    elif is_valid_ipv6 "${client_ip}"; then
        [[ "${client_ip}" == "::1" || "${client_ip}" == "::" || "${client_ip,,}" =~ ^(fe[89ab][0-9a-f]:|f[cd][0-9a-f]{2}:|ff[0-9a-f]{2}:) ]] && continue
        if ipset add smartdns_clients6 "${client_ip}" timeout 86400 -exist 2>/dev/null; then
            LAST_SEEN["${key}"]="${now}"
            if [[ "${ctype}" == "web-auth-verified" ]]; then
                ipset add dot_clients6 "${client_ip}" timeout 86400 -exist 2>/dev/null || true
                printf '[%s] [WEB-AUTH] Авторизован IPv6 %s через веб-закладку (TTL 86400s)\n' "$(date -Is)" "${client_ip}" >> "${FIREWALL_LOG}"
            else
                printf '[%s] [DOH-AUTH] Авторизован IPv6 %s (TTL 86400s)\n' "$(date -Is)" "${client_ip}" >> "${FIREWALL_LOG}"
            fi
        fi
    fi

    if [[ "${ctype}" == "web-auth-verified" || $((now - LAST_PERSIST)) -ge 30 ]]; then
        (
            flock -w 5 9 || exit 0
            tmp_save="${IPSET_SAVE}.doh.$$.tmp"
            if ipset save > "${tmp_save}" 2>/dev/null; then
                mv -f "${tmp_save}" "${IPSET_SAVE}"
            else
                rm -f "${tmp_save}"
            fi
        ) 9>/run/lock/smartdns-ipset-save.lock || true
        LAST_PERSIST="${now}"
    fi
done
EOF
    chmod 0755 /usr/local/bin/doh-ipset-watcher.sh

    cat > /usr/local/bin/dot-ipset-watcher.sh <<'EOF'
#!/usr/bin/env bash
set -uo pipefail

XRAY_ACCESS_LOG="/var/log/xray/access.log"
FIREWALL_LOG="/var/log/oxidns-installer/firewall.log"
SETTINGS_FILE="/var/lib/oxidns-installer/settings"
IPSET_SAVE="/var/lib/oxidns-installer/ipset-whitelist.save"

mkdir -p "$(dirname "${XRAY_ACCESS_LOG}")" "$(dirname "${FIREWALL_LOG}")"
touch "${XRAY_ACCESS_LOG}" "${FIREWALL_LOG}"

declare -gA LAST_DOT_SEEN
LAST_PERSIST=0

tail -n 0 -F "${XRAY_ACCESS_LOG}" 2>/dev/null | while IFS= read -r line; do
    [[ "${line}" == *"[dot-in -> dot-backend]"* || "${line}" == *"[dot-in >> dot-backend]"* ]] || continue

    src_token="$(awk '{for(i=1;i<=NF;i++) if($i=="from") {print $(i+1); exit}}' <<<"${line}")"
    src_token="${src_token#tcp:}"
    client_ip="${src_token%:*}"
    client_ip="${client_ip#[}"
    client_ip="${client_ip%]}"
    client_ip="${client_ip#::ffff:}"

    now="$(date +%s)"
    prev="${LAST_DOT_SEEN[${client_ip}]:-0}"
    [[ $((now - prev)) -ge 60 ]] || continue

    dot_wl_mode="shared"
    if [[ -f "${SETTINGS_FILE}" ]]; then
        dot_wl_mode="$(awk -F'"' '/^DOT_WHITELIST_MODE=/ {print $2}' "${SETTINGS_FILE}" 2>/dev/null || echo "shared")"
    fi

    if [[ "${client_ip}" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]]; then
        [[ "${client_ip}" =~ ^(0\.|127\.|10\.|192\.168\.|169\.254\.|172\.(1[6-9]|2[0-9]|3[0-1])\.|100\.(6[4-9]|[7-9][0-9]|1[0-1][0-9]|12[0-7])\.) ]] && continue
        if ipset add smartdns_clients "${client_ip}" timeout 86400 -exist 2>/dev/null; then
            LAST_DOT_SEEN["${client_ip}"]="${now}"
            if [[ "${dot_wl_mode}" == "separate" ]]; then
                ipset add dot_clients "${client_ip}" timeout 86400 -exist 2>/dev/null || true
            fi
            printf '[%s] [DOT-AUTH] Авторизован IPv4 %s через DoT (TTL 86400s, режим %s)\n' "$(date -Is)" "${client_ip}" "${dot_wl_mode}" >> "${FIREWALL_LOG}"
        fi
    elif [[ "${client_ip}" =~ ^[0-9a-fA-F:]+$ ]] && [[ "${client_ip}" == *:* ]]; then
        [[ "${client_ip}" == "::1" || "${client_ip}" == "::" || "${client_ip,,}" =~ ^(fe[89ab][0-9a-f]:|f[cd][0-9a-f]{2}:|ff[0-9a-f]{2}:) ]] && continue
        if ipset add smartdns_clients6 "${client_ip}" timeout 86400 -exist 2>/dev/null; then
            LAST_DOT_SEEN["${client_ip}"]="${now}"
            if [[ "${dot_wl_mode}" == "separate" ]]; then
                ipset add dot_clients6 "${client_ip}" timeout 86400 -exist 2>/dev/null || true
            fi
            printf '[%s] [DOT-AUTH] Авторизован IPv6 %s через DoT (TTL 86400s, режим %s)\n' "$(date -Is)" "${client_ip}" "${dot_wl_mode}" >> "${FIREWALL_LOG}"
        fi
    fi

    if [[ $((now - LAST_PERSIST)) -ge 30 ]]; then
        (
            flock -w 5 9 || exit 0
            tmp_save="${IPSET_SAVE}.dot.$$.tmp"
            if ipset save > "${tmp_save}" 2>/dev/null; then
                mv -f "${tmp_save}" "${IPSET_SAVE}"
            else
                rm -f "${tmp_save}"
            fi
        ) 9>/run/lock/smartdns-ipset-save.lock || true
        LAST_PERSIST="${now}"
    fi
done
EOF
    chmod 0755 /usr/local/bin/dot-ipset-watcher.sh
    configure_logrotate
}

configure_firewall_and_sysctl() {
    log_info_tr "firewall.log" "M_0142"

    backup_file_before_modify "/etc/sysctl.d/90-smartdns-keepalive.conf" "firewall" || return 1
    cat > /etc/sysctl.d/90-smartdns-keepalive.conf <<'EOF'
net.ipv4.tcp_keepalive_time = 120
net.ipv4.tcp_keepalive_intvl = 30
net.ipv4.tcp_keepalive_probes = 4
net.ipv4.tcp_mtu_probing = 1
EOF
    sysctl --system >/dev/null 2>&1 || true

    cat > /usr/local/bin/smartdns-firewall-apply.sh <<'EOF'
#!/usr/bin/env bash
set -Eeuo pipefail

# shellcheck disable=SC1091
source /var/lib/oxidns-installer/settings

STATE_DIR="/var/lib/oxidns-installer"
IPSET_SAVE_FILE="${STATE_DIR}/ipset-whitelist.save"
FW_BACKUP_DIR="${STATE_DIR}/fw-backup"
mkdir -p "${FW_BACKUP_DIR}"
chmod 0700 "${FW_BACKUP_DIR}"

iptables-save > "${FW_BACKUP_DIR}/iptables.v4.bak" 2>/dev/null || true
ip6tables-save > "${FW_BACKUP_DIR}/iptables.v6.bak" 2>/dev/null || true
ipset save > "${FW_BACKUP_DIR}/ipset.bak" 2>/dev/null || true

# 1. Create or ensure ipset tables exist
ipset create smartdns_clients hash:ip family inet timeout 86400 -exist
ipset create smartdns_clients6 hash:ip family inet6 timeout 86400 -exist
ipset create dot_clients hash:ip family inet timeout 86400 -exist
ipset create dot_clients6 hash:ip family inet6 timeout 86400 -exist

if [[ -s "${IPSET_SAVE_FILE}" ]]; then
    ipset restore -! < "${IPSET_SAVE_FILE}" 2>/dev/null || true
fi

DOT_WL_ENABLED="${DOT_WHITELIST_ENABLED:-false}"
DOT_WL_MODE="${DOT_WHITELIST_MODE:-shared}"

if [[ "${DOT_WL_MODE}" == "separate" ]]; then
    DOT_SET_V4="dot_clients"
    DOT_SET_V6="dot_clients6"
else
    DOT_SET_V4="smartdns_clients"
    DOT_SET_V6="smartdns_clients6"
fi

# 2. Cleanly recreate dedicated IPv4 chains
iptables -t nat -N SMARTDNS_PREROUTING 2>/dev/null || iptables -t nat -F SMARTDNS_PREROUTING
iptables -t filter -N SMARTDNS_INPUT 2>/dev/null || iptables -t filter -F SMARTDNS_INPUT
iptables -t filter -N SMARTDNS_OUTPUT 2>/dev/null || iptables -t filter -F SMARTDNS_OUTPUT

for cidr in 127.0.0.0/8 10.0.0.0/8 172.16.0.0/12 192.168.0.0/16 100.64.0.0/10 169.254.0.0/16 "${SERVER_IPV4}/32"; do
    iptables -t nat -A SMARTDNS_PREROUTING -s "${cidr}" -j RETURN
done

iptables -t nat -A SMARTDNS_PREROUTING -p tcp --dport 443 -m set --match-set smartdns_clients src -j REDIRECT --to-ports 8444
if [[ "${DOT_WL_MODE}" == "separate" ]]; then
    iptables -t nat -A SMARTDNS_PREROUTING -p tcp --dport 443 -m set --match-set dot_clients src -j REDIRECT --to-ports 8444
fi
iptables -t nat -A SMARTDNS_PREROUTING -p tcp --dport 443 -j REDIRECT --to-ports 9443

if ! iptables -t nat -C PREROUTING -j SMARTDNS_PREROUTING 2>/dev/null; then
    iptables -t nat -I PREROUTING 1 -j SMARTDNS_PREROUTING
fi

# INPUT Chain Protection (IPv4)
iptables -t filter -A SMARTDNS_INPUT -p tcp ! --syn -m conntrack --ctstate INVALID -j REJECT --reject-with tcp-reset
iptables -t filter -A SMARTDNS_INPUT -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT

if [[ "${DOT_WL_ENABLED}" == "true" ]]; then
    iptables -t filter -A SMARTDNS_INPUT -p tcp --dport 853 -m set --match-set "${DOT_SET_V4}" src \
        -m hashlimit --hashlimit-name dot_v4_rate --hashlimit-mode srcip --hashlimit-upto 30/min --hashlimit-burst 40 -j ACCEPT
    iptables -t filter -A SMARTDNS_INPUT -p tcp --dport 853 -j DROP
else
    iptables -t filter -A SMARTDNS_INPUT -p tcp --dport 853 --syn \
        -m hashlimit --hashlimit-name dot_v4_rate --hashlimit-mode srcip --hashlimit-above 30/min --hashlimit-burst 40 -j DROP
    iptables -t filter -A SMARTDNS_INPUT -p tcp --dport 853 -j ACCEPT
fi

iptables -t filter -A SMARTDNS_INPUT -i lo -j ACCEPT
iptables -t filter -A SMARTDNS_INPUT -p tcp --dport 80 --syn -m hashlimit --hashlimit-name web80_v4_rate --hashlimit-mode srcip --hashlimit-above 30/sec --hashlimit-burst 60 -j DROP
iptables -t filter -A SMARTDNS_INPUT -p tcp --dport 9443 --syn -m hashlimit --hashlimit-name web443_v4_rate --hashlimit-mode srcip --hashlimit-above 150/sec --hashlimit-burst 300 -j DROP
iptables -t filter -A SMARTDNS_INPUT -p tcp --dport 9443 -m conntrack --ctstate DNAT --ctorigdstport 443 -j ACCEPT
iptables -t filter -A SMARTDNS_INPUT -p tcp --dport 9443 -j DROP
iptables -t filter -A SMARTDNS_INPUT -p tcp -m multiport --dports 8443,9444,8853,5353,8053,3000 -j DROP
iptables -t filter -A SMARTDNS_INPUT -p udp --dport 5353 -j DROP
iptables -t filter -A SMARTDNS_INPUT -p tcp --dport 8444 -m conntrack --ctstate DNAT --ctorigdstport 443 -m set --match-set smartdns_clients src -j ACCEPT
if [[ "${DOT_WL_MODE}" == "separate" ]]; then
    iptables -t filter -A SMARTDNS_INPUT -p tcp --dport 8444 -m conntrack --ctstate DNAT --ctorigdstport 443 -m set --match-set dot_clients src -j ACCEPT
fi
iptables -t filter -A SMARTDNS_INPUT -p tcp --dport 8444 -j DROP

if ! iptables -t filter -C INPUT -j SMARTDNS_INPUT 2>/dev/null; then
    iptables -t filter -I INPUT 1 -j SMARTDNS_INPUT
fi

# OUTPUT Chain Anti-Loop & Anti-SSRF for Xray user (allows local ports 9443, 9444, 8853)
XRAY_UID="$(id -u xray)"
iptables -t filter -A SMARTDNS_OUTPUT -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT
iptables -t filter -A SMARTDNS_OUTPUT -m owner --uid-owner "${XRAY_UID}" -d 127.0.0.1/32 -p tcp -m multiport --dports 9443,9444,8853 -j ACCEPT
for cidr in "${SERVER_IPV4}/32" 127.0.0.0/8 10.0.0.0/8 172.16.0.0/12 192.168.0.0/16 100.64.0.0/10 169.254.0.0/16; do
    iptables -t filter -A SMARTDNS_OUTPUT -m owner --uid-owner "${XRAY_UID}" -p tcp -d "${cidr}" -j REJECT --reject-with tcp-reset
    iptables -t filter -A SMARTDNS_OUTPUT -m owner --uid-owner "${XRAY_UID}" -d "${cidr}" -j DROP
done

if ! iptables -t filter -C OUTPUT -j SMARTDNS_OUTPUT 2>/dev/null; then
    iptables -t filter -I OUTPUT 1 -j SMARTDNS_OUTPUT
fi

# 3. IPv6 Protection
ip6tables -t nat -N SMARTDNS6_PREROUTING 2>/dev/null || ip6tables -t nat -F SMARTDNS6_PREROUTING
ip6tables -t filter -N SMARTDNS6_INPUT 2>/dev/null || ip6tables -t filter -F SMARTDNS6_INPUT
ip6tables -t filter -N SMARTDNS6_OUTPUT 2>/dev/null || ip6tables -t filter -F SMARTDNS6_OUTPUT

for cidr6 in ::1/128 fe80::/10 fc00::/7; do
    ip6tables -t nat -A SMARTDNS6_PREROUTING -s "${cidr6}" -j RETURN
done
if [[ -n "${SERVER_IPV6:-}" ]]; then
    ip6tables -t nat -A SMARTDNS6_PREROUTING -s "${SERVER_IPV6}/128" -j RETURN
fi
ip6tables -t nat -A SMARTDNS6_PREROUTING -p tcp --dport 443 -m set --match-set smartdns_clients6 src -j REDIRECT --to-ports 8444
if [[ "${DOT_WL_MODE}" == "separate" ]]; then
    ip6tables -t nat -A SMARTDNS6_PREROUTING -p tcp --dport 443 -m set --match-set dot_clients6 src -j REDIRECT --to-ports 8444
fi
ip6tables -t nat -A SMARTDNS6_PREROUTING -p tcp --dport 443 -j REDIRECT --to-ports 9443

if ! ip6tables -t nat -C PREROUTING -j SMARTDNS6_PREROUTING 2>/dev/null; then
    ip6tables -t nat -I PREROUTING 1 -j SMARTDNS6_PREROUTING
fi

ip6tables -t filter -A SMARTDNS6_INPUT -p tcp ! --syn -m conntrack --ctstate INVALID -j REJECT --reject-with tcp-reset
ip6tables -t filter -A SMARTDNS6_INPUT -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT

if [[ "${DOT_WL_ENABLED}" == "true" ]]; then
    ip6tables -t filter -A SMARTDNS6_INPUT -p tcp --dport 853 -m set --match-set "${DOT_SET_V6}" src \
        -m hashlimit --hashlimit-name dot_v6_rate --hashlimit-mode srcip --hashlimit-upto 30/min --hashlimit-burst 40 -j ACCEPT
    ip6tables -t filter -A SMARTDNS6_INPUT -p tcp --dport 853 -j DROP
else
    ip6tables -t filter -A SMARTDNS6_INPUT -p tcp --dport 853 --syn \
        -m hashlimit --hashlimit-name dot_v6_rate --hashlimit-mode srcip --hashlimit-above 30/min --hashlimit-burst 40 -j DROP
    ip6tables -t filter -A SMARTDNS6_INPUT -p tcp --dport 853 -j ACCEPT
fi

ip6tables -t filter -A SMARTDNS6_INPUT -i lo -j ACCEPT
ip6tables -t filter -A SMARTDNS6_INPUT -p tcp --dport 80 --syn -m hashlimit --hashlimit-name web80_v6_rate --hashlimit-mode srcip --hashlimit-above 30/sec --hashlimit-burst 60 -j DROP
ip6tables -t filter -A SMARTDNS6_INPUT -p tcp --dport 9443 --syn -m hashlimit --hashlimit-name web443_v6_rate --hashlimit-mode srcip --hashlimit-above 150/sec --hashlimit-burst 300 -j DROP
ip6tables -t filter -A SMARTDNS6_INPUT -p tcp --dport 9443 -m conntrack --ctstate DNAT --ctorigdstport 443 -j ACCEPT
ip6tables -t filter -A SMARTDNS6_INPUT -p tcp --dport 9443 -j DROP
ip6tables -t filter -A SMARTDNS6_INPUT -p tcp -m multiport --dports 8443,9444,8853,5353,8053,3000 -j DROP
ip6tables -t filter -A SMARTDNS6_INPUT -p tcp --dport 8444 -m conntrack --ctstate DNAT --ctorigdstport 443 -m set --match-set smartdns_clients6 src -j ACCEPT
if [[ "${DOT_WL_MODE}" == "separate" ]]; then
    ip6tables -t filter -A SMARTDNS6_INPUT -p tcp --dport 8444 -m conntrack --ctstate DNAT --ctorigdstport 443 -m set --match-set dot_clients6 src -j ACCEPT
fi
ip6tables -t filter -A SMARTDNS6_INPUT -p tcp --dport 8444 -j DROP
ip6tables -t filter -A SMARTDNS6_INPUT -p udp --dport 5353 -j DROP

if ! ip6tables -t filter -C INPUT -j SMARTDNS6_INPUT 2>/dev/null; then
    ip6tables -t filter -I INPUT 1 -j SMARTDNS6_INPUT
fi

ip6tables -t filter -A SMARTDNS6_OUTPUT -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT
for cidr6 in ::1/128 fe80::/10 fc00::/7; do
    ip6tables -t filter -A SMARTDNS6_OUTPUT -m owner --uid-owner "${XRAY_UID}" -p tcp -d "${cidr6}" -j REJECT --reject-with tcp-reset
    ip6tables -t filter -A SMARTDNS6_OUTPUT -m owner --uid-owner "${XRAY_UID}" -d "${cidr6}" -j DROP
done
if [[ -n "${SERVER_IPV6:-}" ]]; then
    ip6tables -t filter -A SMARTDNS6_OUTPUT -m owner --uid-owner "${XRAY_UID}" -p tcp -d "${SERVER_IPV6}/128" -j REJECT --reject-with tcp-reset
    ip6tables -t filter -A SMARTDNS6_OUTPUT -m owner --uid-owner "${XRAY_UID}" -d "${SERVER_IPV6}/128" -j DROP
fi
if ! ip6tables -t filter -C OUTPUT -j SMARTDNS6_OUTPUT 2>/dev/null; then
    ip6tables -t filter -I OUTPUT 1 -j SMARTDNS6_OUTPUT
fi

ipset save > "${IPSET_SAVE_FILE}.tmp" 2>/dev/null && mv -f "${IPSET_SAVE_FILE}.tmp" "${IPSET_SAVE_FILE}" || true
EOF
    chmod 0755 /usr/local/bin/smartdns-firewall-apply.sh

    if [[ "${CONTAINER_MODE:-0}" == "1" ]]; then
        # Inside systemd-nspawn: UFW/sshd are absent; host firewall filters perimeter for IP #2.
        /usr/local/bin/smartdns-firewall-apply.sh
        seed_initial_admin_ip
        log_info_tr "firewall.log" "M_0143" "${IPTABLES_BACKEND} (nspawn-container)" "${DOT_WHITELIST_ENABLED}" "${DOT_WHITELIST_MODE}"
        return 0
    fi

    local ssh_port
    ssh_port="$(ss -tlnp | awk '/sshd/ {split($4,a,":"); print a[length(a)]; exit}')"
    ssh_port="${ssh_port:-22}"

    backup_file_before_modify "/etc/ufw" "firewall" || return 1
    ufw allow "${ssh_port}/tcp" comment 'SSH Access' >/dev/null
    ufw allow 80/tcp comment 'HTTP Redirect' >/dev/null
    ufw allow 443/tcp comment 'SmartDNS HTTPS / SNI Proxy' >/dev/null
    ufw allow 853/tcp comment 'SmartDNS DoT' >/dev/null
    firewall_allow_all_ssh_ports_ufw
    ufw --force enable >/dev/null

    /usr/local/bin/smartdns-firewall-apply.sh
    seed_initial_admin_ip
    log_info_tr "firewall.log" "M_0143" "${IPTABLES_BACKEND}" "${DOT_WHITELIST_ENABLED}" "${DOT_WHITELIST_MODE}"
    firewall_verify_ssh_ports_open
}

seed_initial_admin_ip() {
    local admin_ip=""
    if [[ -n "${SSH_CLIENT:-}" ]]; then
        admin_ip="$(awk '{print $1}' <<<"${SSH_CLIENT}")"
    elif [[ -n "${SSH_CONNECTION:-}" ]]; then
        admin_ip="$(awk '{print $1}' <<<"${SSH_CONNECTION}")"
    elif [[ -n "${ADMIN_SSH_IP:-}" ]]; then
        admin_ip="${ADMIN_SSH_IP}"
    fi
    admin_ip="${admin_ip#::ffff:}"

    if [[ -z "${admin_ip}" ]]; then
        return 0
    fi

    if validate_single_ipv4 "${admin_ip}"; then
        if [[ ! "${admin_ip}" =~ ^(127\.|10\.|192\.168\.|169\.254\.) ]]; then
            ipset add smartdns_clients "${admin_ip}" timeout 86400 -exist
            ipset add dot_clients "${admin_ip}" timeout 86400 -exist
            persist_ipset_state
            log_info_tr "firewall.log" "M_0144" "${admin_ip}"
        fi
    elif validate_single_ipv6 "${admin_ip}"; then
        if [[ "${admin_ip}" != "::1" && ! "${admin_ip}" =~ ^fe80: && ! "${admin_ip}" =~ ^fc00: && ! "${admin_ip}" =~ ^fd00: ]]; then
            ipset add smartdns_clients6 "${admin_ip}" timeout 86400 -exist
            ipset add dot_clients6 "${admin_ip}" timeout 86400 -exist
            persist_ipset_state
            log_info_tr "firewall.log" "M_0145" "${admin_ip}"
        fi
    fi
}

load_whitelist_sets() {
    if [[ ! -f "${SETTINGS_FILE}" ]]; then
        printf_err_tr "M_0180" "${SETTINGS_FILE}"
        exit 1
    fi
    # shellcheck disable=SC1091
    source "${SETTINGS_FILE}"
    if [[ "${DOT_WHITELIST_MODE:-shared}" == "separate" ]]; then
        ACTIVE_DOT_SET_V4="dot_clients"
        ACTIVE_DOT_SET_V6="dot_clients6"
    else
        ACTIVE_DOT_SET_V4="smartdns_clients"
        ACTIVE_DOT_SET_V6="smartdns_clients6"
    fi
}

persist_ipset_state() {
    ipset save > "${IPSET_SAVE_FILE}.tmp" 2>/dev/null && mv -f "${IPSET_SAVE_FILE}.tmp" "${IPSET_SAVE_FILE}"
    chmod 0600 "${IPSET_SAVE_FILE}"
}

run_whitelist_status() {
    load_whitelist_sets
    local wl_banner="DISABLED"
    [[ "${DOT_WHITELIST_ENABLED:-false}" == "true" ]] && wl_banner="ENABLED"

    printf '==============================================================================\n'
    printf 'DoT IP-whitelist: %s\n' "${wl_banner}"
    printf 'DOT_WHITELIST_ENABLED : %s\n' "${DOT_WHITELIST_ENABLED:-false}"
    printf_tr "M_0181" "${DOT_WHITELIST_MODE:-shared}" "${ACTIVE_DOT_SET_V4}" "${ACTIVE_DOT_SET_V6}"
    printf_tr "M_0182"
    printf_tr "M_0183" "${IPSET_SAVE_FILE}"
    printf -- '------------------------------------------------------------------------------\n'
    printf_tr "M_0184" "${ACTIVE_DOT_SET_V4}"
    ipset list "${ACTIVE_DOT_SET_V4}" 2>/dev/null | awk '/^[0-9]/ {print "  - " $0}' || printf "$(tr_msg M_0185)"
    if [[ "${DOT_WHITELIST_MODE:-shared}" == "separate" ]]; then
        printf -- '------------------------------------------------------------------------------\n'
        printf_tr "M_0186"
        ipset list smartdns_clients 2>/dev/null | awk '/^[0-9]/ {print "  - " $0}' || printf "$(tr_msg M_0185)"
    fi
    printf -- '------------------------------------------------------------------------------\n'
    printf_tr "M_0187" "${ACTIVE_DOT_SET_V6}"
    ipset list "${ACTIVE_DOT_SET_V6}" 2>/dev/null | awk '/^[0-9a-fA-F:]/ && $0 ~ /:/ && $0 !~ /^Name|^Type|^Revision|^Header|^Size|^References|^Number|^Members/ {print "  - " $0}' || printf "$(tr_msg M_0185)"
    printf '==============================================================================\n'
}

run_whitelist_add() {
    local target_ip="${1:-}"
    if [[ -z "${target_ip}" ]]; then
        printf_err_tr "M_0188" "${SCRIPT_NAME}"
        exit 1
    fi
    if [[ "${target_ip}" == *"/"* ]]; then
        printf_err_tr "M_0189"
        exit 1
    fi
    load_whitelist_sets

    if validate_single_ipv4 "${target_ip}"; then
        ipset add "${ACTIVE_DOT_SET_V4}" "${target_ip}" timeout 86400 -exist
        ipset add smartdns_clients "${target_ip}" timeout 86400 -exist
        persist_ipset_state
        log_info_tr "firewall.log" "M_0190" "${target_ip}" "${ACTIVE_DOT_SET_V4}"
        printf_tr "M_0191" "${target_ip}" "${ACTIVE_DOT_SET_V4}"
    elif validate_single_ipv6 "${target_ip}"; then
        ipset add "${ACTIVE_DOT_SET_V6}" "${target_ip}" timeout 86400 -exist
        ipset add smartdns_clients6 "${target_ip}" timeout 86400 -exist
        persist_ipset_state
        log_info_tr "firewall.log" "M_0192" "${target_ip}" "${ACTIVE_DOT_SET_V6}"
        printf_tr "M_0193" "${target_ip}" "${ACTIVE_DOT_SET_V6}"
    else
        printf_err_tr "M_0194" "${target_ip}"
        exit 1
    fi
}

run_whitelist_remove() {
    local target_ip="${1:-}"
    if [[ -z "${target_ip}" ]]; then
        printf_err_tr "M_0195"
        exit 1
    fi
    load_whitelist_sets

    if validate_single_ipv4 "${target_ip}"; then
        ipset del "${ACTIVE_DOT_SET_V4}" "${target_ip}" -exist
        ipset del smartdns_clients "${target_ip}" -exist
        persist_ipset_state
        log_info_tr "firewall.log" "M_0196" "${target_ip}" "${ACTIVE_DOT_SET_V4}"
        printf_tr "M_0197" "${target_ip}" "${ACTIVE_DOT_SET_V4}"
    elif validate_single_ipv6 "${target_ip}"; then
        ipset del "${ACTIVE_DOT_SET_V6}" "${target_ip}" -exist
        ipset del smartdns_clients6 "${target_ip}" -exist
        persist_ipset_state
        log_info_tr "firewall.log" "M_0198" "${target_ip}" "${ACTIVE_DOT_SET_V6}"
        printf_tr "M_0199" "${target_ip}" "${ACTIVE_DOT_SET_V6}"
    else
        printf_err_tr "M_0194" "${target_ip}"
        exit 1
    fi
}

run_whitelist_flush() {
    load_whitelist_sets
    ipset flush "${ACTIVE_DOT_SET_V4}"
    ipset flush "${ACTIVE_DOT_SET_V6}"
    persist_ipset_state
    log_info_tr "firewall.log" "M_0200" "${ACTIVE_DOT_SET_V4}" "${ACTIVE_DOT_SET_V6}"
    printf_tr "M_0201" "${ACTIVE_DOT_SET_V4}" "${ACTIVE_DOT_SET_V6}"
}

run_whitelist_toggle() {
    local desired="${1:-toggle}"
    if [[ ! -f "${SETTINGS_FILE}" ]]; then
        printf_err_tr "M_0180" "${SETTINGS_FILE}"
        exit 1
    fi
    # shellcheck disable=SC1091
    source "${SETTINGS_FILE}"

    local current_state="${DOT_WHITELIST_ENABLED:-false}"
    local new_state=""

    case "${desired,,}" in
        toggle|"")
            if [[ "${current_state}" == "true" ]]; then
                new_state="false"
            else
                new_state="true"
            fi
            ;;
        on|enable|enabled|true|1)
            new_state="true"
            ;;
        off|disable|disabled|false|0)
            new_state="false"
            ;;
        *)
            printf_err_tr "M_0202" "${desired}" "${SCRIPT_NAME}"
            exit 1
            ;;
    esac

    if grep -q '^DOT_WHITELIST_ENABLED=' "${SETTINGS_FILE}"; then
        sed -i "s|^DOT_WHITELIST_ENABLED=.*|DOT_WHITELIST_ENABLED=\"${new_state}\"|" "${SETTINGS_FILE}"
    else
        printf 'DOT_WHITELIST_ENABLED="%s"\n' "${new_state}" >> "${SETTINGS_FILE}"
    fi

    if [[ -f "${ROUTING_VARS_FILE}" ]]; then
        if grep -q '^DOT_WHITELIST_ENABLED=' "${ROUTING_VARS_FILE}"; then
            sed -i "s|^DOT_WHITELIST_ENABLED=.*|DOT_WHITELIST_ENABLED=\"${new_state}\"|" "${ROUTING_VARS_FILE}"
        else
            printf 'DOT_WHITELIST_ENABLED="%s"\n' "${new_state}" >> "${ROUTING_VARS_FILE}"
        fi
    fi

    /usr/local/bin/smartdns-firewall-apply.sh
    if [[ "${new_state}" == "true" ]]; then
        seed_initial_admin_ip
    fi

    log_info_tr "firewall.log" "M_0203" "${current_state}" "${new_state}" "${DOT_WHITELIST_MODE:-shared}"
    printf_tr "M_0204" "${current_state}" "${new_state}"
    run_whitelist_status
}

run_whitelist_mode() {
    local new_mode="${1:-}"
    if [[ "${new_mode}" != "shared" && "${new_mode}" != "separate" ]]; then
        printf_err_tr "M_0205" "${SCRIPT_NAME}"
        exit 1
    fi
    if [[ ! -f "${SETTINGS_FILE}" ]]; then
        printf_err_tr "M_0180" "${SETTINGS_FILE}"
        exit 1
    fi
    # shellcheck disable=SC1091
    source "${SETTINGS_FILE}"

    local old_mode="${DOT_WHITELIST_MODE:-shared}"
    if grep -q '^DOT_WHITELIST_MODE=' "${SETTINGS_FILE}"; then
        sed -i "s|^DOT_WHITELIST_MODE=.*|DOT_WHITELIST_MODE=\"${new_mode}\"|" "${SETTINGS_FILE}"
    else
        printf 'DOT_WHITELIST_MODE="%s"\n' "${new_mode}" >> "${SETTINGS_FILE}"
    fi

    if [[ -f "${ROUTING_VARS_FILE}" ]]; then
        if grep -q '^DOT_WHITELIST_MODE=' "${ROUTING_VARS_FILE}"; then
            sed -i "s|^DOT_WHITELIST_MODE=.*|DOT_WHITELIST_MODE=\"${new_mode}\"|" "${ROUTING_VARS_FILE}"
        else
            printf 'DOT_WHITELIST_MODE="%s"\n' "${new_mode}" >> "${ROUTING_VARS_FILE}"
        fi
    fi

    /usr/local/bin/smartdns-firewall-apply.sh
    if [[ "${DOT_WHITELIST_ENABLED:-false}" == "true" ]]; then
        seed_initial_admin_ip
    fi

    log_info_tr "firewall.log" "M_0206" "${old_mode}" "${new_mode}"
    printf_tr "M_0207" "${old_mode}" "${new_mode}"
    run_whitelist_status
}
