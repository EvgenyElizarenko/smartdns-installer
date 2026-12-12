from pathlib import Path
import os
import subprocess
import tempfile

from _test_helpers import build_combined_library, extract_function, read_modular_sources

repo_root = Path(__file__).resolve().parents[1]
installer = Path(os.environ.get("SMARTDNS_INSTALLER", str(repo_root / "install.sh")))
v30_baseline = (
    repo_root / "smartdns-installer-v3.0-stealth.sh"
    if (repo_root / "smartdns-installer-v3.0-stealth.sh").exists()
    else repo_root / "old" / "smartdns-installer-v3.0-stealth.sh"
)
live = os.environ.get("SMARTDNS_LIVE_TESTS") == "1"

os.environ.setdefault("PROVIDER_HOSTNAME", "dns.example.net")
os.environ.setdefault("PUBLIC_IPV4", "192.0.2.25")

install_text = installer.read_text(encoding="utf-8").replace("\r\n", "\n")
assert '_sd_main_bootstrap "$@"' in install_text, "Expected _sd_main_bootstrap entrypoint in install.sh"
assert "smartdns_dispatch_main()" in install_text, "Expected smartdns_dispatch_main in install.sh"

source = read_modular_sources(repo_root)
tls_source = (repo_root / "modules" / "tls.sh").read_text(encoding="utf-8").replace("\r\n", "\n")

# 1. Regression check: Cloudflare renewal logic preserved vs v3.0 baseline (with pinned acme.sh + Caddy reload)
if v30_baseline.exists():
    v30_source = v30_baseline.read_text(encoding="utf-8").replace("\r\n", "\n")
    for fn in (
        "sync_cloudflare_dns_records",
        "install_tls_verification_helper",
        "configure_cert_auto_renewal",
        "issue_wildcard_certificate",
    ):
        v30_fn = extract_function(v30_source, fn)
        cur_fn = extract_function(tls_source, fn)
        if fn == "issue_wildcard_certificate":
            pinned_snip = (
                '        curl -fsSL --retry 3 --connect-timeout 15 -o "${tmp_acme}/acme.tar.gz" "${ACME_SH_URL}"\n'
                '        local acme_act_sha\n'
                '        acme_act_sha="$(sha256sum "${tmp_acme}/acme.tar.gz" | awk \'' + "{print tolower($1)}" + '\')"\n'
                '        if [[ "${acme_act_sha}" != "${ACME_SH_SHA256}" ]]; then\n'
                '            rm -rf "${tmp_acme}"\n'
                '            log_error_tr "certificate.log" "M_0095" "${ACME_SH_SHA256}" "${acme_act_sha}"\n'
                '            exit 1\n'
                '        fi'
            )
            legacy_snip = (
                '        local git_tar_url="https://github.com/acmesh-official/acme.sh/archive/refs/heads/master.tar.gz"\n'
                '        curl -fsSL --retry 3 -o "${tmp_acme}/acme.tar.gz" "${git_tar_url}"'
            )
            assert pinned_snip in cur_fn, "issue_wildcard_certificate must enforce pinned ACME_SH_SHA256"
            cur_fn = cur_fn.replace(pinned_snip, legacy_snip, 1)
            cur_fn = cur_fn.replace('pushd "${tmp_acme}"/acme.sh-* >/dev/null || return 1', 'pushd "${tmp_acme}"/acme.sh-* >/dev/null', 1)
            cur_fn = cur_fn.replace('popd >/dev/null || return 1', 'popd >/dev/null', 1)
        elif fn == "configure_cert_auto_renewal":
            caddy_reload_snip = r'''CADDY_BIN="$(systemctl show -p ExecStart --value caddy.service 2>/dev/null | sed -nE 's/.*path=([^ ;]+).*/\1/p')"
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
fi'''
            legacy_nginx_reload = '''if systemctl is-active --quiet nginx 2>/dev/null; then
    if nginx -t >> "${LOG_FILE}" 2>&1; then
        systemctl reload nginx
        log "Nginx успешно перезагружен с актуальным TLS-сертификатом."
    else
        log "ОШИБКА: Проверка nginx -t не пройдена после установки сертификата."
        exit 1
    fi
else
    log "Служба nginx не активна — reload пропущен (сертификат установлен)."
fi'''
            assert caddy_reload_snip in cur_fn, "configure_cert_auto_renewal must validate/reload Caddy & restart DoT engine"
            cur_fn = cur_fn.replace(caddy_reload_snip, legacy_nginx_reload, 1)
        assert v30_fn == cur_fn, f"Cloudflare function unexpectedly modified: {fn}"
    print("PASS: Cloudflare renewal functions match v3.0-stealth baseline (pinned acme.sh + Caddy/DoT reload)")

with tempfile.TemporaryDirectory(prefix="smartdns-hostname-test-") as folder:
    temp = Path(folder)
    library = build_combined_library(
        repo_root,
        temp / "library.sh",
        {
            'readonly SETTINGS_FILE="${STATE_DIR}/settings"': f'readonly SETTINGS_FILE="{temp.as_posix()}/settings"',
            'readonly SECRETS_FILE="${STATE_DIR}/secrets.env"': f'readonly SECRETS_FILE="{temp.as_posix()}/secrets.env"',
        },
    )
    prefix = f'source "{library.as_posix()}"\ntrap - ERR\nACTION_MODE=preflight\n'

    def check(label, script, succeeds=True, inputs=None, initialize=True):
        env = dict(os.environ, SCRIPT_LANG="en")
        if inputs is not None:
            for key in [
                "INSTALL_PROFILE",
                "PROVIDER_HOSTNAME",
                "PUBLIC_IPV4",
                "PUBLIC_IPV6",
                "HOSTNAME_CERT_LINEAGE",
                "HOSTNAME_ACME_WEBROOT",
                "HOSTNAME_RENEWAL_CONF",
            ]:
                env.pop(key, None)
            env.update(inputs)
        setup = "initialize_hostname_profile\n" if initialize else ""
        result = subprocess.run(
            ["bash", "-c", prefix + setup + script],
            stdin=subprocess.DEVNULL,
            env=env,
            capture_output=True,
            text=True,
            timeout=25,
        )
        assert (result.returncode == 0) == succeeds, (label, result.returncode, result.stdout, result.stderr)
        print("PASS:", label)
        return result

    generic = {"PROVIDER_HOSTNAME": "dns.example.net", "PUBLIC_IPV4": "192.0.2.25"}

    check(
        "generic environment inputs derive all hostname paths",
        '''
[[ "$INSTALL_PROFILE" == hostname && "$TLS_MODE" == existing-certbot && "$DNS_PROVIDER" == external ]]
[[ "$ROOT_DOMAIN" == dns.example.net && "$DOT_HOST" == dns.example.net && "$SERVER_IPV4" == 192.0.2.25 ]]
[[ "$HOSTNAME_CERT_LINEAGE" == /etc/letsencrypt/live/dns.example.net ]]
[[ "$HOSTNAME_ACME_WEBROOT" == /var/www/dns.example.net ]]
[[ "$HOSTNAME_RENEWAL_CONF" == /etc/letsencrypt/renewal/dns.example.net.conf ]]
''',
        inputs=generic,
    )
    check(
        "custom certificate paths and IPv6 accepted",
        '''
[[ "$HOSTNAME_CERT_LINEAGE" == /etc/letsencrypt/live/custom-name ]]
[[ "$HOSTNAME_RENEWAL_CONF" == /etc/letsencrypt/renewal/custom-name.conf ]]
[[ "$SERVER_IPV6" == 2001:db8::25 && "$HAS_IPV6" == 1 ]]
''',
        inputs=dict(
            generic,
            HOSTNAME_CERT_LINEAGE="/etc/letsencrypt/live/custom-name",
            HOSTNAME_ACME_WEBROOT="/srv/acme",
            PUBLIC_IPV6="2001:db8::25",
        ),
    )

    check(
        "fresh install does not inherit auto-detected interface SERVER_IPV4/SERVER_IPV6",
        '''
SERVER_IPV4="10.0.2.15"
SERVER_IPV6="fd17:625c:f037::1"
initialize_hostname_profile
[[ "$PUBLIC_IPV4" == "192.0.2.25" && "$SERVER_IPV4" == "192.0.2.25" ]]
[[ -z "$PUBLIC_IPV6" && -z "$SERVER_IPV6" && "$HAS_IPV6" == "0" ]]
''',
        inputs=generic,
        initialize=False,
    )

    check("missing noninteractive inputs rejected", "", False, inputs={})
    check("invalid hostname (command injection) rejected", "", False, inputs=dict(generic, PROVIDER_HOSTNAME="bad;hostname"))
    check("invalid IPv4 rejected", "", False, inputs=dict(generic, PUBLIC_IPV4="999.0.0.1"))
    check("CIDR IPv4 rejected", "", False, inputs=dict(generic, PUBLIC_IPV4="192.0.2.25/24"))
    check("invalid IPv6 rejected", "", False, inputs=dict(generic, PUBLIC_IPV6="::::"))
    check("unsafe shell expansion in path rejected", "", False, inputs=dict(generic, HOSTNAME_CERT_LINEAGE="/tmp/$(touch bad)"))
    check("path traversal (..) in cert lineage rejected", "", False, inputs=dict(generic, HOSTNAME_CERT_LINEAGE="/etc/letsencrypt/../shadow"))
    check("path traversal (..) in webroot rejected", "", False, inputs=dict(generic, HOSTNAME_ACME_WEBROOT="/var/www/../../etc"))
    check("relative path rejected", "", False, inputs=dict(generic, HOSTNAME_RENEWAL_CONF="etc/letsencrypt/renewal/x.conf"))
    check("root system directory path rejected", "", False, inputs=dict(generic, HOSTNAME_ACME_WEBROOT="/etc"))

    check(
        "selected inputs survive lifecycle settings reload",
        '''
SERVER_IPV4=198.51.100.1
HOSTNAME_CERT_LINEAGE=/tmp/previous
restore_hostname_profile
[[ "$SERVER_IPV4" == 192.0.2.25 && "$HOSTNAME_CERT_LINEAGE" == /etc/letsencrypt/live/dns.example.net ]]
''',
        inputs=generic,
    )

    settings = temp / "settings"
    settings.write_text(
        'INSTALL_PROFILE="hostname"\nDNS_PROVIDER="external"\nTLS_MODE="existing-certbot"\n'
        'ROOT_DOMAIN="dns.example.net"\nSERVER_IPV4="192.0.2.10"\n'
        'PROVIDER_HOSTNAME="dns.example.net"\nPUBLIC_IPV4="192.0.2.10"\n',
        encoding="utf-8",
    )
    check("saved profile usable without repeated environment variables", '[[ "$PROVIDER_HOSTNAME" == dns.example.net && "$PUBLIC_IPV4" == 192.0.2.10 ]]\n', inputs={})
    check("explicit IP overrides saved IP", '[[ "$PUBLIC_IPV4" == 192.0.2.25 && "$SERVER_IPV4" == 192.0.2.25 ]]\n', inputs=generic)
    with settings.open("a", encoding="utf-8") as f:
        f.write('HOSTNAME_CERT_LINEAGE="/etc/letsencrypt/live/custom-saved"\n')
    check("repeating hostname retains saved custom certificate path", '[[ "$HOSTNAME_CERT_LINEAGE" == /etc/letsencrypt/live/custom-saved ]]\n', inputs=generic)
    check("existing hostname change requires migration", "", False, inputs=dict(generic, PROVIDER_HOSTNAME="other.example.net"))
    settings.write_text('BROKEN_SYNTAX="unclosed\n', encoding="utf-8")
    check("corrupted settings file cleanly rejected", "", False, inputs=generic)
    settings.unlink()

    try:
        import pty
        master, slave = pty.openpty()
        env = {
            k: v for k, v in os.environ.items()
            if k not in ["PROVIDER_HOSTNAME", "PUBLIC_IPV4", "PUBLIC_IPV6", "INSTALL_PROFILE"]
        }
        env["SCRIPT_LANG"] = "en"
        proc = subprocess.Popen(
            ["bash", "-c", prefix + 'initialize_hostname_profile\n[[ "$PROVIDER_HOSTNAME" == dns.example.net && "$PUBLIC_IPV4" == 192.0.2.25 ]]\n'],
            stdin=slave, stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=env, text=True,
        )
        os.close(slave)
        os.write(master, b"dns.example.net\n192.0.2.25\n\n")
        try:
            _, stderr = proc.communicate(timeout=5)
            assert proc.returncode == 0, stderr
        finally:
            if proc.poll() is None:
                proc.kill()
            os.close(master)
        print("PASS: interactive hostname and IPv4 prompts (PTY)")
    except (ImportError, OSError):
        print("SKIP: PTY interactive test (POSIX pty unavailable on Windows host; will run on Linux VM)")

    check(
        "wizard uses one hostname, shared DoT whitelist, and no Cloudflare input",
        '''
CPU_ARCH=x86_64
IPTABLES_BACKEND=nft
DOCKER_PRESENT=0
prompt_domain_groups_selection() { SELECTED_DOMAIN_GROUPS="ALL"; EXCLUDE_GOOGLE_SYS="N"; INCLUDE_XBOX_IPIFY="N"; return 0; }
prompt_custom_domains_import() { PENDING_CUSTOM_DOMAINS_COUNT=0; return 0; }
cleanup_domain_index_tmp() { return 0; }
read_tr() {
    case "$1" in
        M_0040) printf -v "$2" 2 ;;
        M_0049|M_0081) printf -v "$2" Y ;;
        *) echo "Unexpected prompt: $1" >&2; return 1 ;;
    esac
}
run_interactive_wizard </dev/null
[[ "$ROOT_DOMAIN" == "$PROVIDER_HOSTNAME" && "$DOT_HOST" == "$ROOT_DOMAIN" ]]
[[ "$DOT_WHITELIST_ENABLED" == true && "$DOT_WHITELIST_MODE" == shared ]]
[[ -z "${CF_API_TOKEN:-}" && ${#DOH_PATH} -ge 48 ]]
''',
        inputs=generic,
    )

    check(
        "noninteractive hostname wizard derives safe defaults without prompts",
        '''
CPU_ARCH=x86_64
run_noninteractive_hostname_wizard
[[ "$DNS_ENGINE" == oxidns && "$DOT_WHITELIST_ENABLED" == true && "$DOT_WHITELIST_MODE" == shared ]]
[[ -z "${CF_API_TOKEN:-}" && ${#DOH_PATH} -ge 48 ]]
''',
        inputs=generic,
    )

    profile = 'ROOT_DOMAIN="$PROVIDER_HOSTNAME"\nDOT_HOST="$ROOT_DOMAIN"\n'
    dig_ok = 'dig() { if [[ "${*: -2:1}" == A ]]; then echo "$PUBLIC_IPV4"; fi; }\n'
    dig_v6_ok = 'dig() { if [[ "${*: -2:1}" == A ]]; then echo "$PUBLIC_IPV4"; else echo "$PUBLIC_IPV6"; fi; }\n'
    check("provider DNS validation accepts correct A / no AAAA", profile + dig_ok + 'verify_provider_hostname_dns "$PUBLIC_IPV4"\n', inputs=generic)
    check("provider DNS validation accepts matching A and AAAA", profile + dig_v6_ok + 'verify_provider_hostname_dns "$PUBLIC_IPV4" "$PUBLIC_IPV6"\n', inputs=dict(generic, PUBLIC_IPV6="2001:db8::25"))
    check("provider DNS validation rejects wrong A", profile + 'dig() { echo 192.0.2.1; }\nverify_provider_hostname_dns "$PUBLIC_IPV4"\n', False, inputs=generic)
    check("provider DNS validation rejects unexpected AAAA", profile + 'dig() { if [[ "${*: -2:1}" == A ]]; then echo "$PUBLIC_IPV4"; else echo 2001:db8::1; fi; }\nverify_provider_hostname_dns "$PUBLIC_IPV4"\n', False, inputs=generic)
    check("provider DNS validation rejects child DoT name", profile + 'DOT_HOST=dot.$ROOT_DOMAIN\nvalidate_hostname_profile\n', False, inputs=generic)

    settings.write_text(
        'INSTALL_PROFILE="hostname"\nDNS_PROVIDER="external"\nTLS_MODE="existing-certbot"\n'
        'ROOT_DOMAIN="dns.example.net"\nDOT_HOST="dns.example.net"\n',
        encoding="utf-8",
    )
    (temp / "secrets.env").write_text('DOH_PATH="' + "a" * 52 + '"\n', encoding="utf-8")
    res_cd = check(
        "provider domain change is blocked in hostname profile",
        'detect_environment() { :; }\nrun_change_domain example.com\n',
        False,
        inputs=generic,
    )
    assert "separate migration" in res_cd.stderr, res_cd.stderr
    settings.unlink()

    check("occupied port blocks fresh hostname install", 'ss() { echo "LISTEN 0 128 0.0.0.0:443"; }\nassert_fresh_install_target\n', False, inputs=generic)
    check("active conflicting service blocks fresh hostname install", 'ss() { :; }\nsystemctl() { [[ "$1" == is-active && "$3" == caddy ]]; }\nassert_fresh_install_target\n', False, inputs=generic)

    hook_marker = "#!/usr/bin/env bash\nset -Eeuo pipefail\numask 027\n\n[[ -f /var/lib/oxidns-installer/settings ]] || exit 0"
    start = tls_source.index(hook_marker)
    end = tls_source.index("\nHOOK", start)
    hook = temp / "renew-hook.sh"
    hook.write_text(tls_source[start:end], encoding="utf-8", newline="\n")
    subprocess.run(["bash", "-n", str(hook)], check=True)
    assert "validate --config /etc/caddy/Caddyfile" in hook.read_text(encoding="utf-8")
    print("PASS: hostname renewal deploy hook syntax (Caddy + DoT)")

    hook_isolated = temp / "renew-hook-isolated.sh"
    hook_isolated.write_text(
        hook.read_text(encoding="utf-8").replace("/var/lib/oxidns-installer/settings", settings.as_posix()),
        encoding="utf-8",
        newline="\n",
    )
    settings.write_text('TLS_MODE="acme-cloudflare"\nROOT_DOMAIN="cf.example.com"\n', encoding="utf-8")
    subprocess.run(["bash", str(hook_isolated)], env=dict(os.environ, RENEWED_LINEAGE="/etc/letsencrypt/live/cf.example.com"), check=True)
    print("PASS: hostname renewal hook ignores Cloudflare/acme-cloudflare installations")

    settings.write_text(
        'TLS_MODE="existing-certbot"\nPROVIDER_HOSTNAME="dns.example.net"\n'
        'HOSTNAME_CERT_LINEAGE="/etc/letsencrypt/live/dns.example.net"\n',
        encoding="utf-8",
    )
    subprocess.run(["bash", str(hook_isolated)], env=dict(os.environ, RENEWED_LINEAGE="/etc/letsencrypt/live/other.example.net"), check=True)
    print("PASS: hostname renewal hook ignores other Certbot certificate lineages")
    settings.unlink()

    process = subprocess.Popen(
        ["bash", str(installer), "--help"],
        stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
        env=dict(os.environ, SCRIPT_LANG="en"), text=True,
    )
    try:
        process.wait(timeout=10)
        out = process.stdout.read()
        assert process.returncode == 0 and "--hostname-check" in out and "No Cloudflare account" in out, out
    finally:
        if process.poll() is None:
            process.kill()
        process.stdin.close()
    print("PASS: noninteractive --help exits cleanly without hanging")

    assert "handle /.well-known/acme-challenge/*" in source
    assert "verify-hostname-tls-keys.sh" in source
    assert "smartdns-hostname-cert-deploy.sh" in source
    assert "--dns dns_cf" in source and "smartdns-cert-renew.timer" in source
    assert "213.21.253.61" not in source
    print("PASS: both Cloudflare and Provider Hostname profiles present; no hardcoded VPS literals")

    if live:
        check("existing source certificate validates (live)", "verify_hostname_source_certificate\n")

print("ALL HOSTNAME PROFILE & CLOUDFLARE IMMUTABILITY TESTS PASSED")
