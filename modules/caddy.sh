#!/usr/bin/env bash
# SMARTDNS_MODULE_NAME=caddy
# SMARTDNS_MODULE_API=1
# SMARTDNS_MODULE_VERSION=5.0.0-stealth
# Web server & reverse proxy module (transitional Nginx -> Caddy replacement in Stage 3.6)

configure_nginx() {
    log_info_tr "installation.log" "M_0140"
    install -d -m 0750 -o www-data -g adm /var/log/nginx
    touch /var/log/nginx/doh-auth.log /var/log/nginx/dot-auth.log
    chown www-data:adm /var/log/nginx/doh-auth.log /var/log/nginx/dot-auth.log
    chmod 0640 /var/log/nginx/doh-auth.log /var/log/nginx/dot-auth.log
    if [[ -z "${DOH_PATH:-}" && -f "${SECRETS_FILE}" ]]; then
        # shellcheck disable=SC1091
        source "${SECRETS_FILE}"
    fi
    ensure_web_auth_nginx_snippet "${WEB_ROOT}" "${WEB_AUTH_SNIPPET_FILE}"

    local acme_http01_block=""
    local nginx_server_names="${ROOT_DOMAIN} www.${ROOT_DOMAIN} ${DOT_HOST} _"
    if is_hostname_profile; then
        validate_safe_abs_path "${HOSTNAME_ACME_WEBROOT}" || return 1
        nginx_server_names="${ROOT_DOMAIN} _"
        acme_http01_block="
        location ^~ /.well-known/acme-challenge/ {
            root ${HOSTNAME_ACME_WEBROOT};
            default_type \"text/plain\";
            autoindex off;
            try_files \$uri =404;
        }"
    fi

    cat > /etc/nginx/nginx.conf.tmp <<EOF
user www-data;
worker_processes auto;
pid /run/nginx.pid;

events {
    worker_connections 2048;
    multi_accept on;
}

# Internal DoT TLS terminator (receives SNI-verified stream from Xray dot-in with PROXY protocol v1)
stream {
    log_format dot_stream '\$time_iso8601|\$remote_addr|\$protocol|\$status|\$bytes_sent|\$bytes_received';

    server {
        listen 127.0.0.1:8853 ssl proxy_protocol;
        set_real_ip_from 127.0.0.1;
        ssl_certificate ${CERT_DIR}/fullchain.pem;
        ssl_certificate_key ${CERT_DIR}/privkey.pem;
        ssl_protocols TLSv1.2 TLSv1.3;
        ssl_ciphers HIGH:!aNULL:!MD5;
        ssl_handshake_timeout 10s;

        proxy_pass 127.0.0.1:5353;
        proxy_timeout 30s;
        proxy_connect_timeout 5s;
        access_log /var/log/nginx/dot-auth.log dot_stream;
    }
}

http {
    include /etc/nginx/mime.types;
    default_type application/octet-stream;
    server_tokens off;
    sendfile on;
    tcp_nopush on;
    tcp_nodelay on;
    keepalive_timeout 65;

    # Never log \$request_uri so secret DOH_PATH is never written to disk
    log_format doh_auth_fmt '\$time_iso8601|\$remote_addr|\$status|\$upstream_status|\$upstream_http_content_type|\$bytes_sent';
    log_format web_auth_fmt '\$time_iso8601|\$remote_addr|\$status|200|web-auth-verified|\$bytes_sent';
    log_format safe_main '\$remote_addr - [\$time_local] "\$request_method \$scheme://\$host/" \$status \$body_bytes_sent';

    access_log /var/log/nginx/access.log safe_main;
    error_log /var/log/nginx/error.log warn;

    limit_req_zone \$binary_remote_addr zone=doh_ratelimit:10m rate=200r/s;
    limit_req_zone \$binary_remote_addr zone=web_ratelimit:10m rate=30r/s;

    map "\$request_method:\$arg_dns" \$doh_get_ok {
        "~^GET:[A-Za-z0-9_=-]{12,2048}\$" 1;
        default 0;
    }

    map "\$request_method:\$content_type" \$doh_post_ok {
        "~*^POST:application/dns-message" 1;
        default 0;
    }

    map "\$doh_get_ok:\$doh_post_ok" \$doh_req_valid {
        "1:0" 1;
        "0:1" 1;
        default 0;
    }

    map "\$request_method" \$web_auth_method_ok {
        GET 1;
        HEAD 1;
        default 0;
    }

    map "\$status:\$upstream_status:\$upstream_http_content_type" \$doh_verified {
        "~*^200:200:application/dns-message" 1;
        default 0;
    }

    upstream doh_backend {
        server 127.0.0.1:8053;
        keepalive 16;
    }

    server {
        listen 80 default_server;
        listen [::]:80 default_server;
        server_name _;

        location ~ ^/(generate_204|gen_204)\$ {
            return 204;
        }
${acme_http01_block}
        location / {
            return 301 https://\$host\$request_uri;
        }
    }

    # Unified Stealth Server: Procedural Cover Site + Root Domain DoH & Web-Auth
    server {
        listen 9443 ssl default_server;
        listen [::]:9443 ssl default_server;
        listen 127.0.0.1:9444 ssl proxy_protocol default_server;
        http2 on;
        server_name ${nginx_server_names};

        set_real_ip_from 127.0.0.1;
        real_ip_header proxy_protocol;

        ssl_certificate ${CERT_DIR}/fullchain.pem;
        ssl_certificate_key ${CERT_DIR}/privkey.pem;
        ssl_protocols TLSv1.2 TLSv1.3;
        ssl_prefer_server_ciphers on;
        ssl_session_cache shared:SSL:10m;
        ssl_session_timeout 1d;
        ssl_session_tickets off;

        add_header Strict-Transport-Security "max-age=63072000; includeSubDomains" always;
        add_header X-Content-Type-Options "nosniff" always;
        add_header X-Frame-Options "DENY" always;
        add_header Referrer-Policy "no-referrer" always;
        add_header Content-Security-Policy "default-src 'self'; style-src 'self'; img-src 'self' data:; script-src 'none'; object-src 'none'" always;

        root ${WEB_ROOT};
        index index.html;
        error_page 404 /404.html;

        location = /404.html {
            internal;
        }

        # Secret Browser Bookmark Endpoint for one-tap Wi-Fi IP authorization
        location = /auth/${DOH_PATH} {
            limit_req zone=web_ratelimit burst=15 nodelay;
            if (\$web_auth_method_ok = 0) {
                return 404;
            }
            default_type text/html;
            charset utf-8;
            add_header Strict-Transport-Security "max-age=63072000; includeSubDomains" always;
            add_header X-Content-Type-Options "nosniff" always;
            add_header X-Frame-Options "DENY" always;
            add_header Referrer-Policy "no-referrer" always;
            add_header Content-Security-Policy "default-src 'self'; style-src 'self'; img-src 'self' data:; script-src 'none'; object-src 'none'" always;
            add_header Cache-Control "no-store, no-cache, must-revalidate, max-age=0" always;
            add_header Pragma "no-cache" always;
            add_header X-Robots-Tag "noindex, nofollow" always;
            access_log /var/log/nginx/doh-auth.log web_auth_fmt;
            include ${WEB_AUTH_SNIPPET_FILE};
        }

        # Secret DoH Endpoint disguised inside root domain
        location = /resolve/${DOH_PATH} {
            limit_req zone=doh_ratelimit burst=300 nodelay;
            if (\$doh_req_valid = 0) {
                return 404;
            }

            proxy_http_version 1.1;
            proxy_request_buffering on;
            proxy_buffering on;
            proxy_set_header Host \$host;
            proxy_set_header Connection "";
            proxy_hide_header Server;
            proxy_hide_header X-Powered-By;
            proxy_pass http://doh_backend/dns-query;

            access_log /var/log/nginx/doh-auth.log doh_auth_fmt if=\$doh_verified;
        }

        location / {
            limit_req zone=web_ratelimit burst=40 nodelay;
            try_files \$uri \$uri/ =404;
        }
    }
}
EOF
    backup_file_before_modify "/etc/nginx/nginx.conf" "nginx" || return 1
    mv -f /etc/nginx/nginx.conf.tmp /etc/nginx/nginx.conf
    nginx -t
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

/var/log/nginx/doh-auth.log /var/log/nginx/dot-auth.log {
    daily
    maxsize 10M
    rotate 5
    missingok
    notifempty
    compress
    delaycompress
    copytruncate
    su www-data adm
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
