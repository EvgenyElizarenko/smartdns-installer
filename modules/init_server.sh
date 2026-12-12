#!/usr/bin/env bash
# SMARTDNS_MODULE_NAME=init_server
# SMARTDNS_MODULE_API=1
# SMARTDNS_MODULE_VERSION=5.0.0-stealth
# Initial server setup, reboot lock, SSH hardening and fail2ban

save_reboot_lock_state() {
    install -d -m 0700 -o root -g root "${STATE_DIR}"
    local tmp_rl="${REBOOT_LOCK_FILE}.tmp"
    local safe_reasons safe_stage safe_pause_reason safe_ext
    safe_reasons="$(sanitize_env_value "${REBOOT_REASONS:-}")"
    safe_stage="$(sanitize_env_value "${INSTALL_PAUSED_STAGE:-}")"
    safe_pause_reason="$(sanitize_env_value "${INSTALL_PAUSED_REASON:-}")"
    safe_ext="$(sanitize_env_value "${EXTERNAL_REBOOT_TRIGGERS:-}")"

    cat > "${tmp_rl}" <<EOF
REBOOT_LOCKED="${REBOOT_LOCKED:-true}"
SMARTDNS_VERIFIED="${SMARTDNS_VERIFIED:-false}"
REBOOT_ALLOWED="${REBOOT_ALLOWED:-false}"
REBOOT_REQUIRED="${REBOOT_REQUIRED:-false}"
REBOOT_REASONS="${safe_reasons}"
INSTALL_PAUSED="${INSTALL_PAUSED:-false}"
INSTALL_PAUSED_STAGE="${safe_stage}"
INSTALL_PAUSED_REASON="${safe_pause_reason}"
EXTERNAL_REBOOT_TRIGGERS="${safe_ext}"
REBOOT_LOCK_UPDATED_AT="$(date -Is)"
EOF
    chmod 0600 "${tmp_rl}"
    mv -f "${tmp_rl}" "${REBOOT_LOCK_FILE}"
}

load_reboot_lock_state() {
    if [[ -f "${REBOOT_LOCK_FILE}" ]]; then
        # shellcheck disable=SC1090
        source "${REBOOT_LOCK_FILE}"
    fi
    REBOOT_LOCKED="${REBOOT_LOCKED:-true}"
    SMARTDNS_VERIFIED="${SMARTDNS_VERIFIED:-false}"
    REBOOT_ALLOWED="${REBOOT_ALLOWED:-false}"
    REBOOT_REQUIRED="${REBOOT_REQUIRED:-false}"
    REBOOT_REASONS="${REBOOT_REASONS:-}"
    INSTALL_PAUSED="${INSTALL_PAUSED:-false}"
    INSTALL_PAUSED_STAGE="${INSTALL_PAUSED_STAGE:-}"
    INSTALL_PAUSED_REASON="${INSTALL_PAUSED_REASON:-}"
    EXTERNAL_REBOOT_TRIGGERS="${EXTERNAL_REBOOT_TRIGGERS:-}"
}

audit_external_reboot_triggers() {
    local found=""
    if grep -RqsE 'Automatic-Reboot[[:space:]]+"true"' /etc/apt/apt.conf.d/ 2>/dev/null; then
        found+="unattended-upgrades:Automatic-Reboot=true; "
    fi

    if grep -RqsE '(^|[[:space:]])(reboot|shutdown[[:space:]]+-r|systemctl[[:space:]]+reboot)' /etc/crontab /etc/cron.d/ /etc/cron.daily/ /etc/cron.hourly/ /var/spool/cron/ 2>/dev/null; then
        found+="cron:reboot-entry; "
    fi
    if grep -RqsE 'ExecStart=.*(reboot|shutdown[[:space:]]+-r)' /etc/systemd/system/*.service 2>/dev/null; then
        found+="systemd:reboot-unit; "
    fi

    EXTERNAL_REBOOT_TRIGGERS="${found%; }"
    if [[ -n "${EXTERNAL_REBOOT_TRIGGERS}" ]]; then
        log_warn_tr "installation.log" "M_0378" "${EXTERNAL_REBOOT_TRIGGERS}"
    fi
}

init_reboot_lock() {
    local mode="${1:-enforce}"
    install -d -m 0700 -o root -g root "${STATE_DIR}"
    load_reboot_lock_state

    if [[ "${mode}" == "force_lock" || "${SMARTDNS_VERIFIED}" != "true" ]]; then
        REBOOT_LOCKED="true"
        SMARTDNS_VERIFIED="false"
        REBOOT_ALLOWED="false"
    fi

    audit_external_reboot_triggers
    save_reboot_lock_state
    log_info_tr "installation.log" "M_0376" "${REBOOT_LOCK_FILE}"
    check_reboot_required || true
}

check_reboot_required() {
    local quiet="${1:-0}"
    local reason_list=""
    local need_reboot=0

    if [[ -f /var/run/reboot-required ]]; then
        need_reboot=1
        if [[ -s /var/run/reboot-required.pkgs ]]; then
            local pkgs
            pkgs="$(sort -u /var/run/reboot-required.pkgs | paste -sd ',' -)"
            reason_list="reboot-required (${pkgs})"
        else
            reason_list="reboot-required (/var/run/reboot-required)"
        fi
    fi

    local running_kern
    running_kern="$(uname -r 2>/dev/null || true)"
    if [[ -n "${running_kern}" && ! -d "/lib/modules/${running_kern}" ]]; then
        need_reboot=1
        if [[ -n "${reason_list}" ]]; then
            reason_list+="; "
        fi
        reason_list+="kernel-modules-missing-for-${running_kern}"
    fi

    if [[ "${need_reboot}" -eq 1 ]]; then
        REBOOT_REQUIRED="true"
        if [[ -z "${REBOOT_REASONS}" ]]; then
            REBOOT_REASONS="${reason_list}"
        elif [[ "${REBOOT_REASONS}" != *"${reason_list}"* ]]; then
            REBOOT_REASONS="${REBOOT_REASONS}; ${reason_list}"
        fi
        save_reboot_lock_state
        if [[ "${quiet}" != "1" ]]; then
            printf_tr "M_0377" "${REBOOT_REASONS}"
        fi
        return 0
    fi
    if [[ "${REBOOT_REQUIRED}" == "true" ]]; then
        REBOOT_REQUIRED="false"
        REBOOT_REASONS=""
        save_reboot_lock_state
    fi
    return 1
}

check_safe_to_continue_without_reboot() {
    UNSAFE_CONTINUE_REASON=""
    if command -v dpkg >/dev/null 2>&1; then
        local dpkg_issues
        dpkg_issues="$(dpkg --audit 2>/dev/null || true)"
        if [[ -n "${dpkg_issues}" ]]; then
            UNSAFE_CONTINUE_REASON="dpkg --audit reported unconfigured or broken packages"
            log_error_tr "installation.log" "M_0379" "${UNSAFE_CONTINUE_REASON}"
            return 1
        fi
    fi

    local running_kern
    running_kern="$(uname -r 2>/dev/null || true)"
    if [[ -n "${running_kern}" && ! -d "/lib/modules/${running_kern}" ]]; then
        if ! grep -q '^ip_set ' /proc/modules 2>/dev/null; then
            UNSAFE_CONTINUE_REASON="modules directory /lib/modules/${running_kern} missing and ip_set not loaded"
            log_error_tr "installation.log" "M_0379" "${UNSAFE_CONTINUE_REASON}"
            return 1
        fi
    fi
    return 0
}

pause_install_for_recovery() {
    local stage="$1"
    local reason="$2"
    REBOOT_LOCKED="true"
    SMARTDNS_VERIFIED="false"
    REBOOT_ALLOWED="false"
    INSTALL_PAUSED="true"
    INSTALL_PAUSED_STAGE="${stage}"
    INSTALL_PAUSED_REASON="${reason}"
    save_reboot_lock_state
    log_warn "installation.log" "Установка приостановлена на этапе ${stage}: ${reason}"
    printf_tr "M_0380" "${stage}" "${reason}" "${REBOOT_LOCK_FILE}" "${LOG_DIR}" "${SCRIPT_NAME}"
}

assert_reboot_allowed() {
    load_reboot_lock_state
    if [[ "${REBOOT_LOCKED}" == "false" && "${SMARTDNS_VERIFIED}" == "true" && "${REBOOT_ALLOWED}" == "true" ]]; then
        return 0
    fi
    return 1
}

unlock_reboot_after_smartdns() {
    local dns_tests_passed="${1:-0}"
    local fail_reason=""

    if [[ "${dns_tests_passed}" != "1" ]]; then
        fail_reason="DNS test suite not confirmed"
    elif [[ ! -f "${SETTINGS_FILE}" ]]; then
        fail_reason="settings file missing"
    elif [[ -z "${DNS_ENGINE:-}" ]]; then
        fail_reason="DNS_ENGINE undefined"
    elif [[ "${DNS_ENGINE}" == "oxidns" && ! -s /etc/oxidns/config.yaml ]]; then
        fail_reason="OxiDNS config missing"
    elif [[ "${DNS_ENGINE}" == "adguardhome" && ! -s /etc/adguardhome/AdGuardHome.yaml ]]; then
        fail_reason="AdGuardHome config missing"
    elif [[ "${DNS_ENGINE}" == "oxidns" ]] && ! /usr/local/bin/oxidns check -c /etc/oxidns/config.yaml -d /var/lib/oxidns >/dev/null 2>&1; then
        fail_reason="OxiDNS config validation failed"
    elif ! systemctl is-active --quiet "${DNS_ENGINE}" 2>/dev/null; then
        fail_reason="service ${DNS_ENGINE} is not active"
    elif ! ss -ulnp 2>/dev/null | grep -q "127.0.0.1:5353 " || ! ss -tlnp 2>/dev/null | grep -q "127.0.0.1:8053 "; then
        fail_reason="SmartDNS local sockets 5353/8053 not listening"
    else
        local live_a
        live_a="$(dig +time=3 +tries=1 +short @127.0.0.1 -p 5353 example.com A 2>/dev/null | sed -n '1p' || true)"
        if ! validate_single_ipv4 "${live_a}"; then
            fail_reason="live DNS resolution check failed"
        fi
    fi

    if [[ -n "${fail_reason}" ]]; then
        REBOOT_LOCKED="true"
        SMARTDNS_VERIFIED="false"
        REBOOT_ALLOWED="false"
        save_reboot_lock_state
        log_error_tr "installation.log" "M_0381" "${fail_reason}"
        return 1
    fi

    REBOOT_LOCKED="false"
    SMARTDNS_VERIFIED="true"
    REBOOT_ALLOWED="true"
    INSTALL_PAUSED="false"
    INSTALL_PAUSED_STAGE=""
    INSTALL_PAUSED_REASON=""
    save_reboot_lock_state
    log_info_tr "installation.log" "M_0382" "${DNS_ENGINE}"
    return 0
}

prompt_deferred_reboot_if_needed() {
    check_reboot_required 1 || true
    load_reboot_lock_state

    if [[ "${REBOOT_REQUIRED}" != "true" ]]; then
        return 0
    fi

    if ! assert_reboot_allowed; then
        log_error_tr "installation.log" "M_0386"
        return 0
    fi

    if [[ ! -t 0 ]]; then
        printf_tr "M_0384"
        return 0
    fi

    local confirm_reboot=""
    read_tr "M_0383" confirm_reboot "${REBOOT_REASONS:-system updates}"
    if [[ "${LAST_READ_EOF}" -eq 1 || "${confirm_reboot}" != "YES" ]]; then
        printf_tr "M_0384"
        return 0
    fi

    if ! assert_reboot_allowed; then
        log_error_tr "installation.log" "M_0386"
        return 1
    fi

    log_warn_tr "installation.log" "M_0385"
    systemctl reboot
}

load_initial_setup_state() {
    if [[ -f "${INITIAL_SETUP_STATE_FILE}" ]]; then
        # shellcheck disable=SC1090
        source "${INITIAL_SETUP_STATE_FILE}"
    fi
    INITIAL_SETUP_COMPLETED="${INITIAL_SETUP_COMPLETED:-false}"
    INITIAL_SETUP_OS_UPDATED="${INITIAL_SETUP_OS_UPDATED:-false}"
    INITIAL_SETUP_SUDO_OK="${INITIAL_SETUP_SUDO_OK:-false}"
    INITIAL_SETUP_ROOT_PASS_CHANGED="${INITIAL_SETUP_ROOT_PASS_CHANGED:-false}"
    INITIAL_SETUP_ADMIN_USER="${INITIAL_SETUP_ADMIN_USER:-}"
    INITIAL_SETUP_ADMIN_IN_SUDO="${INITIAL_SETUP_ADMIN_IN_SUDO:-false}"
    INITIAL_SETUP_SSH_PORT="${INITIAL_SETUP_SSH_PORT:-}"
    INITIAL_SETUP_SSH_ORIG_PORT="${INITIAL_SETUP_SSH_ORIG_PORT:-}"
    INITIAL_SETUP_SSH_KEY_OK="${INITIAL_SETUP_SSH_KEY_OK:-false}"
    INITIAL_SETUP_SSH_KEY_CONFIRMED="${INITIAL_SETUP_SSH_KEY_CONFIRMED:-false}"
    INITIAL_SETUP_PASSAUTH_DISABLED="${INITIAL_SETUP_PASSAUTH_DISABLED:-false}"
    INITIAL_SETUP_ROOTLOGIN_DISABLED="${INITIAL_SETUP_ROOTLOGIN_DISABLED:-false}"
    SSH_HARDENING_CRYPTO="${SSH_HARDENING_CRYPTO:-false}"
    INITIAL_SETUP_ACTIONS_DONE="${INITIAL_SETUP_ACTIONS_DONE:-}"
    INITIAL_SETUP_CHECKS_SUMMARY="${INITIAL_SETUP_CHECKS_SUMMARY:-}"
}

save_initial_setup_state() {
    install -d -m 0700 -o root -g root "${STATE_DIR}"
    local tmp_is="${INITIAL_SETUP_STATE_FILE}.tmp"
    local safe_actions safe_checks safe_user
    safe_actions="$(sanitize_env_value "${INITIAL_SETUP_ACTIONS_DONE:-}")"
    safe_checks="$(sanitize_env_value "${INITIAL_SETUP_CHECKS_SUMMARY:-}")"
    safe_user="$(sanitize_env_value "${INITIAL_SETUP_ADMIN_USER:-}")"

    cat > "${tmp_is}" <<EOF
INITIAL_SETUP_COMPLETED="${INITIAL_SETUP_COMPLETED:-false}"
INITIAL_SETUP_OS_UPDATED="${INITIAL_SETUP_OS_UPDATED:-false}"
INITIAL_SETUP_SUDO_OK="${INITIAL_SETUP_SUDO_OK:-false}"
INITIAL_SETUP_ROOT_PASS_CHANGED="${INITIAL_SETUP_ROOT_PASS_CHANGED:-false}"
INITIAL_SETUP_ADMIN_USER="${safe_user}"
INITIAL_SETUP_ADMIN_IN_SUDO="${INITIAL_SETUP_ADMIN_IN_SUDO:-false}"
INITIAL_SETUP_SSH_PORT="${INITIAL_SETUP_SSH_PORT:-}"
INITIAL_SETUP_SSH_ORIG_PORT="${INITIAL_SETUP_SSH_ORIG_PORT:-}"
INITIAL_SETUP_SSH_KEY_OK="${INITIAL_SETUP_SSH_KEY_OK:-false}"
INITIAL_SETUP_SSH_KEY_CONFIRMED="${INITIAL_SETUP_SSH_KEY_CONFIRMED:-false}"
INITIAL_SETUP_PASSAUTH_DISABLED="${INITIAL_SETUP_PASSAUTH_DISABLED:-false}"
INITIAL_SETUP_ROOTLOGIN_DISABLED="${INITIAL_SETUP_ROOTLOGIN_DISABLED:-false}"
SSH_HARDENING_CRYPTO="${SSH_HARDENING_CRYPTO:-false}"
INITIAL_SETUP_ACTIONS_DONE="${safe_actions}"
INITIAL_SETUP_CHECKS_SUMMARY="${safe_checks}"
INITIAL_SETUP_UPDATED_AT="$(date -Is)"
EOF
    chmod 0600 "${tmp_is}"
    mv -f "${tmp_is}" "${INITIAL_SETUP_STATE_FILE}"
}

initial_setup_record_action() {
    local act="$1"
    if [[ ",${INITIAL_SETUP_ACTIONS_DONE}," != *",${act},"* ]]; then
        if [[ -n "${INITIAL_SETUP_ACTIONS_DONE}" ]]; then
            INITIAL_SETUP_ACTIONS_DONE="${INITIAL_SETUP_ACTIONS_DONE},${act}"
        else
            INITIAL_SETUP_ACTIONS_DONE="${act}"
        fi
    fi
    save_initial_setup_state
}

initial_setup_record_check() {
    local kv="$1"
    if [[ "; ${INITIAL_SETUP_CHECKS_SUMMARY}; " != *"; ${kv}; "* ]]; then
        if [[ -n "${INITIAL_SETUP_CHECKS_SUMMARY}" ]]; then
            INITIAL_SETUP_CHECKS_SUMMARY="${INITIAL_SETUP_CHECKS_SUMMARY}; ${kv}"
        else
            INITIAL_SETUP_CHECKS_SUMMARY="${kv}"
        fi
    fi
    save_initial_setup_state
}

initial_setup_os_update() {
    printf_tr "M_0387"

    if [[ "${INITIAL_SETUP_OS_UPDATED}" == "true" ]]; then
        local rerun_upd=""
        read_tr "M_0388" rerun_upd
        if [[ "${LAST_READ_EOF}" -eq 1 || ! "${rerun_upd:-N}" =~ ^[Yy]$ ]]; then
            return 0
        fi
    fi

    local free_mb
    free_mb="$(df -Pm / /var /usr 2>/dev/null | awk 'NR==2 {print $4}')"
    free_mb="${free_mb:-0}"
    if [[ "${free_mb}" -lt 1500 ]]; then
        printf_err_tr "M_0389" "${free_mb}"
        log_error "installation.log" "Недостаточно места для обновления ОС: ${free_mb} MB."
        return 1
    fi

    printf_tr "M_0390"
    if ! DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=l NEEDRESTART_SUSPEND=1 apt-get update -y -q; then
        printf_err_tr "M_0391"
        log_error "installation.log" "Ошибка apt-get update на этапе Initial Server Setup."
        pause_install_for_recovery "initial-setup:os-update" "apt-get update failed"
        return 2
    fi

    local upgradable_cnt
    upgradable_cnt="$(apt list --upgradable 2>/dev/null | grep -c 'upgradable' || true)"
    upgradable_cnt="${upgradable_cnt:-0}"

    if [[ "${upgradable_cnt}" -eq 0 ]]; then
        printf_tr "M_0392"
        INITIAL_SETUP_OS_UPDATED="true"
        initial_setup_record_action "os_update_checked_clean"
        check_reboot_required || true
        return 0
    fi

    printf_tr "M_0393" "${upgradable_cnt}"
    local confirm_upd=""
    read_tr "M_0394" confirm_upd
    if [[ "${LAST_READ_EOF}" -eq 1 || ! "${confirm_upd:-N}" =~ ^[Yy]$ ]]; then
        printf_tr "M_0395"
        return 0
    fi

    printf_tr "M_0396"
    log_info "installation.log" "Запуск non-interactive apt-get upgrade (пакетов: ${upgradable_cnt}, reboot заблокирован)."
    if ! DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=l NEEDRESTART_SUSPEND=1 \
        apt-get -y -q -o Dpkg::Options::="--force-confdef" -o Dpkg::Options::="--force-confold" upgrade; then
        log_error "installation.log" "Ошибка выполнения apt-get upgrade."
        pause_install_for_recovery "initial-setup:os-update" "apt-get upgrade failed; resolve with dpkg --configure -a"
        return 2
    fi

    printf_tr "M_0397"
    INITIAL_SETUP_OS_UPDATED="true"
    initial_setup_record_action "os_updated(${upgradable_cnt})"

    # Безопасная проверка autoremove без удаления критических пакетов
    local autoremove_pkgs
    autoremove_pkgs="$(apt-get --simulate autoremove 2>/dev/null | awk '/^Remv / {print $2}' | paste -sd ' ' - || true)"
    if [[ -n "${autoremove_pkgs}" ]]; then
        local crit_hits
        crit_hits="$(tr ' ' '\n' <<<"${autoremove_pkgs}" | grep -E '^(openssh-server|openssh-client|sudo|systemd|ufw|caddy|nginx|iptables|linux-image|libc6|bash)$' | paste -sd ',' - || true)"
        if [[ -n "${crit_hits}" ]]; then
            printf_tr "M_0400" "${crit_hits}"
            log_warn "installation.log" "autoremove пропущен: найдены критические пакеты (${crit_hits})."
        else
            printf_tr "M_0398" "${autoremove_pkgs}"
            local confirm_ar=""
            read_tr "M_0399" confirm_ar
            if [[ "${LAST_READ_EOF}" -eq 0 && "${confirm_ar:-N}" =~ ^[Yy]$ ]]; then
                DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=l NEEDRESTART_SUSPEND=1 apt-get autoremove -y -q || true
                initial_setup_record_action "apt_autoremove"
            fi
        fi
    fi

    check_reboot_required || true
    if ! check_safe_to_continue_without_reboot; then
        pause_install_for_recovery "initial-setup:os-update" "${UNSAFE_CONTINUE_REASON}"
        return 2
    fi
    return 0
}

initial_setup_check_sudo() {
    printf_tr "M_0401"

    local sudo_bin=""
    sudo_bin="$(command -v sudo 2>/dev/null || true)"
    if [[ -n "${sudo_bin}" ]] && dpkg-query -W -f='${Status}' sudo 2>/dev/null | grep -q 'install ok installed'; then
        if sudo -V >/dev/null 2>&1; then
            printf_tr "M_0402" "${sudo_bin}"
            INITIAL_SETUP_SUDO_OK="true"
            initial_setup_record_check "sudo=installed"
            return 0
        fi
    fi

    printf_tr "M_0403"
    local confirm_sudo=""
    read_tr "M_0404" confirm_sudo
    if [[ "${LAST_READ_EOF}" -eq 1 || ! "${confirm_sudo:-Y}" =~ ^[Yy]$ ]]; then
        initial_setup_record_check "sudo=skipped"
        return 0
    fi

    if ! DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=l NEEDRESTART_SUSPEND=1 apt-get update -y -q \
        || ! DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=l NEEDRESTART_SUSPEND=1 apt-get install -y -q sudo; then
        printf_err_tr "M_0406"
        log_error "installation.log" "Не удалось установить пакет sudo."
        return 1
    fi

    if command -v sudo >/dev/null 2>&1 && sudo -V >/dev/null 2>&1; then
        printf_tr "M_0405"
        INITIAL_SETUP_SUDO_OK="true"
        initial_setup_record_action "sudo_installed"
        initial_setup_record_check "sudo=installed"
        return 0
    fi

    printf_err_tr "M_0406"
    return 1
}

initial_setup_root_password() {
    printf_tr "M_0407"
    local confirm_rp=""
    read_tr "M_0408" confirm_rp
    if [[ "${LAST_READ_EOF}" -eq 1 || ! "${confirm_rp:-N}" =~ ^[Yy]$ ]]; then
        return 0
    fi

    if [[ ! -t 0 ]]; then
        printf_tr "M_0409"
        return 0
    fi

    if passwd root; then
        printf_tr "M_0410"
        INITIAL_SETUP_ROOT_PASS_CHANGED="true"
        initial_setup_record_action "root_password_changed"
        log_info "installation.log" "Пароль учётной записи root успешно обновлён (интерактивно через passwd)."
    else
        printf_tr "M_0411"
        log_warn "installation.log" "Смена пароля root не завершена."
    fi
    return 0
}

validate_admin_username() {
    local uname="$1"
    [[ "${uname}" =~ ^[a-z_][a-z0-9_-]{0,31}$ ]] || return 1
    case "${uname}" in
        root|daemon|bin|sys|sync|games|man|lp|mail|news|uucp|proxy|www-data|caddy|backup|list|irc|gnats|nobody|_apt|sshd|xray|oxidns|adguard|systemd-*)
            return 1
            ;;
    esac
    return 0
}

user_in_sudo_group() {
    local uname="$1"
    id -nG "${uname}" 2>/dev/null | tr ' ' '\n' | grep -qx 'sudo'
}

initial_setup_add_user_sudo() {
    local target_user="${1:-${INITIAL_SETUP_ADMIN_USER:-}}"
    printf_tr "M_0425"

    if [[ -z "${target_user}" ]]; then
        read_tr "M_0431" target_user
        if [[ "${LAST_READ_EOF}" -eq 1 || -z "${target_user}" ]]; then
            return 0
        fi
    fi

    if ! validate_admin_username "${target_user}"; then
        printf_err_tr "M_0416" "${target_user}"
        return 1
    fi
    if ! id -u "${target_user}" >/dev/null 2>&1; then
        printf_err_tr "M_0432" "${target_user}"
        return 1
    fi

    local target_uid
    target_uid="$(id -u "${target_user}")"
    if [[ "${target_uid}" -lt 1000 ]]; then
        printf_err_tr "M_0418" "${target_user}" "${target_uid}"
        return 1
    fi

    if ! command -v sudo >/dev/null 2>&1; then
        initial_setup_check_sudo || return 1
    fi
    if ! getent group sudo >/dev/null 2>&1; then
        printf_err_tr "M_0429"
        return 1
    fi

    if user_in_sudo_group "${target_user}"; then
        printf_tr "M_0426" "${target_user}"
        INITIAL_SETUP_ADMIN_USER="${target_user}"
        INITIAL_SETUP_ADMIN_IN_SUDO="true"
        initial_setup_record_check "sudo_user=${target_user}"
        return 0
    fi

    local confirm_add_sudo=""
    read_tr "M_0427" confirm_add_sudo "${target_user}"
    if [[ "${LAST_READ_EOF}" -eq 1 || ! "${confirm_add_sudo:-Y}" =~ ^[Yy]$ ]]; then
        return 0
    fi

    usermod -aG sudo "${target_user}"

    # Проверяем наличие активного правила %sudo и целостность sudoers
    if ! grep -Eq '^[[:space:]]*%sudo[[:space:]]+' /etc/sudoers /etc/sudoers.d/* 2>/dev/null; then
        install -d -m 0750 /etc/sudoers.d
        printf '%%sudo\tALL=(ALL:ALL) ALL\n' > /etc/sudoers.d/90-smartdns-sudo-group
        chmod 0440 /etc/sudoers.d/90-smartdns-sudo-group
        if command -v visudo >/dev/null 2>&1 && ! visudo -cf /etc/sudoers.d/90-smartdns-sudo-group >/dev/null 2>&1; then
            rm -f /etc/sudoers.d/90-smartdns-sudo-group
            printf_err_tr "M_0430"
            return 1
        fi
    fi

    if command -v visudo >/dev/null 2>&1 && ! visudo -c >/dev/null 2>&1; then
        rm -f /etc/sudoers.d/90-smartdns-sudo-group 2>/dev/null || true
        printf_err_tr "M_0430"
        return 1
    fi

    if user_in_sudo_group "${target_user}"; then
        printf_tr "M_0428" "${target_user}"
        INITIAL_SETUP_ADMIN_USER="${target_user}"
        INITIAL_SETUP_ADMIN_IN_SUDO="true"
        initial_setup_record_action "user_added_to_sudo(${target_user})"
        initial_setup_record_check "sudo_user=${target_user}"
        log_info "installation.log" "Пользователь ${target_user} добавлен в группу sudo."
        return 0
    fi
    return 1
}

initial_setup_admin_user() {
    printf_tr "M_0412"

    if [[ -n "${INITIAL_SETUP_ADMIN_USER}" ]] && id -u "${INITIAL_SETUP_ADMIN_USER}" >/dev/null 2>&1; then
        local keep_u=""
        read_tr "M_0413" keep_u "${INITIAL_SETUP_ADMIN_USER}"
        if [[ "${LAST_READ_EOF}" -eq 1 || "${keep_u:-Y}" =~ ^[Yy]$ ]]; then
            initial_setup_add_user_sudo "${INITIAL_SETUP_ADMIN_USER}" || true
            return 0
        fi
    fi

    local want_user=""
    read_tr "M_0414" want_user
    if [[ "${LAST_READ_EOF}" -eq 1 || ! "${want_user:-N}" =~ ^[Yy]$ ]]; then
        return 0
    fi

    local new_user=""
    while true; do
        read_tr "M_0415" new_user
        if [[ "${LAST_READ_EOF}" -eq 1 || -z "${new_user}" ]]; then
            return 0
        fi
        new_user="${new_user,,}"
        if ! validate_admin_username "${new_user}"; then
            printf_err_tr "M_0416" "${new_user}"
            continue
        fi

        if id -u "${new_user}" >/dev/null 2>&1; then
            local ex_uid ex_home ex_shell ex_sudo="no"
            ex_uid="$(id -u "${new_user}")"
            ex_home="$(getent passwd "${new_user}" | cut -d: -f6)"
            ex_shell="$(getent passwd "${new_user}" | cut -d: -f7)"
            if user_in_sudo_group "${new_user}"; then ex_sudo="yes"; fi

            if [[ "${ex_uid}" -lt 1000 ]]; then
                printf_err_tr "M_0418" "${new_user}" "${ex_uid}"
                continue
            fi

            printf_tr "M_0417" "${new_user}" "${ex_uid}" "${ex_home}" "${ex_shell}" "${ex_sudo}"
            local use_ex=""
            read_tr "M_0419" use_ex "${new_user}"
            if [[ "${LAST_READ_EOF}" -eq 1 ]]; then
                return 0
            fi
            if [[ "${use_ex:-Y}" =~ ^[Yy]$ ]]; then
                INITIAL_SETUP_ADMIN_USER="${new_user}"
                if [[ "${ex_sudo}" == "yes" ]]; then
                    INITIAL_SETUP_ADMIN_IN_SUDO="true"
                else
                    INITIAL_SETUP_ADMIN_IN_SUDO="false"
                fi
                save_initial_setup_state
                initial_setup_add_user_sudo "${new_user}" || true
                return 0
            fi
            continue
        fi

        local full_name=""
        read_tr "M_0420" full_name
        if [[ "${LAST_READ_EOF}" -eq 1 ]]; then
            return 0
        fi
        full_name="${full_name//:/ }"

        local confirm_create=""
        read_tr "M_0421" confirm_create "${new_user}"
        if [[ "${LAST_READ_EOF}" -eq 1 || ! "${confirm_create:-Y}" =~ ^[Yy]$ ]]; then
            return 0
        fi

        if [[ -n "${full_name}" ]]; then
            if ! useradd -m -s /bin/bash -c "${full_name}" "${new_user}"; then
                printf_err_tr "M_0424" "${new_user}"
                return 1
            fi
        else
            if ! useradd -m -s /bin/bash "${new_user}"; then
                printf_err_tr "M_0424" "${new_user}"
                return 1
            fi
        fi

        local created_uid created_home
        created_uid="$(id -u "${new_user}")"
        created_home="$(getent passwd "${new_user}" | cut -d: -f6)"
        if [[ -d "${created_home}" ]]; then
            chmod 0750 "${created_home}" 2>/dev/null || true
        fi

        if [[ -t 0 ]]; then
            printf_tr "M_0422" "${new_user}"
            local pass_try=0
            while [[ "${pass_try}" -lt 3 ]]; do
                if passwd "${new_user}"; then
                    break
                fi
                pass_try=$((pass_try + 1))
            done
        else
            printf_tr "M_0409"
        fi

        printf_tr "M_0423" "${new_user}" "${created_uid}" "${created_home}"
        INITIAL_SETUP_ADMIN_USER="${new_user}"
        INITIAL_SETUP_ADMIN_IN_SUDO="false"
        initial_setup_record_action "user_created(${new_user})"
        log_info "installation.log" "Создан административный пользователь ${new_user} (UID=${created_uid})."
        initial_setup_add_user_sudo "${new_user}" || true
        return 0
    done
}

ssh_detect_state() {
    SSH_SERVICE_NAME="ssh"
    if systemctl list-unit-files sshd.service 2>/dev/null | grep -q '^sshd\.service'; then
        if ! systemctl list-unit-files ssh.service 2>/dev/null | grep -q '^ssh\.service'; then
            SSH_SERVICE_NAME="sshd"
        fi
    fi

    SSH_SOCKET_ACTIVE=0
    if systemctl is-active --quiet ssh.socket 2>/dev/null || systemctl is-enabled --quiet ssh.socket 2>/dev/null; then
        SSH_SOCKET_ACTIVE=1
    fi

    SSH_CURRENT_PORTS="$(ssh_get_all_effective_ports)"
    if [[ -z "${INITIAL_SETUP_SSH_ORIG_PORT}" ]]; then
        INITIAL_SETUP_SSH_ORIG_PORT="$(awk '{print $1}' <<<"${SSH_CURRENT_PORTS}")"
    fi
    if [[ -z "${INITIAL_SETUP_SSH_PORT}" ]]; then
        INITIAL_SETUP_SSH_PORT="$(awk '{print $1}' <<<"${SSH_CURRENT_PORTS}")"
    fi

    if [[ -z "${SSH_DESIRED_PORTS}" ]]; then
        SSH_DESIRED_PORTS="${SSH_CURRENT_PORTS}"
    fi
    if [[ -z "${SSH_DESIRED_PUBKEY}" ]]; then
        SSH_DESIRED_PUBKEY="$(ssh_get_effective_param "pubkeyauthentication")"
        SSH_DESIRED_PUBKEY="${SSH_DESIRED_PUBKEY:-yes}"
    fi
    if [[ -z "${SSH_DESIRED_PASSAUTH}" ]]; then
        SSH_DESIRED_PASSAUTH="$(ssh_get_effective_param "passwordauthentication")"
        SSH_DESIRED_PASSAUTH="${SSH_DESIRED_PASSAUTH:-yes}"
    fi
    if [[ -z "${SSH_DESIRED_ROOTLOGIN}" ]]; then
        SSH_DESIRED_ROOTLOGIN="$(ssh_get_effective_param "permitrootlogin")"
        SSH_DESIRED_ROOTLOGIN="${SSH_DESIRED_ROOTLOGIN:-prohibit-password}"
    fi
}

ssh_backup_single_dir_to() {
    local target_dir="$1"
    install -d -m 0700 -o root -g root "${target_dir}" "${target_dir}/fs"
    local mf="${target_dir}/manifest.tsv"
    cat > "${mf}" <<EOF
# SSH_BACKUP_CREATED=$(date -Is)
# INSTALLER_VERSION=${INSTALLER_VERSION}
# PATH	TYPE	MODE	OWNER	GROUP	LINK_TARGET	SHA256	REL_PATH
EOF
    chmod 0600 "${mf}"

    local count=0
    local src_item entry rel dest ftype mode_v own_v grp_v lt sha_v
    for src_item in /etc/ssh/sshd_config /etc/ssh/sshd_config.d "${SSH_SOCKET_DROPIN_DIR}"; do
        if [[ ! -e "${src_item}" && ! -L "${src_item}" ]]; then
            continue
        fi
        while IFS= read -r -d '' entry; do
            rel="${entry#/}"
            dest="${target_dir}/fs/${rel}"
            mkdir -p "$(dirname "${dest}")"
            mode_v="$(stat -c '%a' "${entry}" 2>/dev/null || echo "0644")"
            own_v="$(stat -c '%U' "${entry}" 2>/dev/null || echo "root")"
            grp_v="$(stat -c '%G' "${entry}" 2>/dev/null || echo "root")"
            lt="-"
            if [[ -L "${entry}" ]]; then
                ftype="symlink"
                lt="$(readlink "${entry}")"
                sha_v="symlink"
                cp -a --no-dereference "${entry}" "${dest}" || return 1
            elif [[ -f "${entry}" ]]; then
                ftype="file"
                sha_v="$(sha256sum "${entry}" | awk '{print $1}')"
                cp -a "${entry}" "${dest}" || return 1
                local chk_sha
                chk_sha="$(sha256sum "${dest}" | awk '{print $1}')"
                if [[ "${chk_sha}" != "${sha_v}" ]]; then
                    return 1
                fi
            else
                continue
            fi
            printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
                "${entry}" "${ftype}" "${mode_v}" "${own_v}" "${grp_v}" "${lt}" "${sha_v}" "fs/${rel}" >> "${mf}"
            count=$((count + 1))
        done < <(find "${src_item}" \( -type f -o -type l \) -print0 2>/dev/null)
    done
    log_info_tr "installation.log" "M_0433" "${target_dir}" "${count}"
    return 0
}

ssh_backup_config() {
    install -d -m 0700 -o root -g root "${SSH_BACKUP_ROOT}"
    if [[ ! -f "${SSH_BACKUP_ROOT}/initial/.sealed" ]]; then
        if ! ssh_backup_single_dir_to "${SSH_BACKUP_ROOT}/initial"; then
            log_error_tr "installation.log" "M_0434"
            return 1
        fi
        printf 'SEALED_AT=%s\n' "$(date -Is)" > "${SSH_BACKUP_ROOT}/initial/.sealed"
        chmod 0400 "${SSH_BACKUP_ROOT}/initial/.sealed"
    fi

    local ts_now
    ts_now="$(date +%Y%m%d-%H%M%S)"
    SSH_LAST_BACKUP_DIR="${SSH_BACKUP_ROOT}/backup-${ts_now}-$$"
    if ! ssh_backup_single_dir_to "${SSH_LAST_BACKUP_DIR}"; then
        log_error_tr "installation.log" "M_0434"
        return 1
    fi
    return 0
}

ssh_rollback_config() {
    local bdir="${1:-${SSH_LAST_BACKUP_DIR:-}}"
    if [[ -z "${bdir}" || ! -d "${bdir}" ]]; then
        return 1
    fi

    # Удаляем управляемые файлы, если их не было в этом backup
    if [[ ! -e "${bdir}/fs${SSH_HARDENING_CONF}" ]]; then
        rm -f "${SSH_HARDENING_CONF}"
    fi
    if [[ ! -e "${bdir}/fs${SSH_SOCKET_DROPIN_FILE}" ]]; then
        rm -f "${SSH_SOCKET_DROPIN_FILE}"
        rmdir "${SSH_SOCKET_DROPIN_DIR}" 2>/dev/null || true
    fi

    if [[ -d "${bdir}/fs" ]]; then
        local orig_p ftype mode_v own_v grp_v lt sha_v rel_p
        while IFS=$'\t' read -r orig_p ftype mode_v own_v grp_v lt sha_v rel_p; do
            [[ -z "${orig_p}" || "${orig_p}" == \#* ]] && continue
            mkdir -p "$(dirname "${orig_p}")"
            if [[ "${ftype}" == "file" && -f "${bdir}/${rel_p}" ]]; then
                cp -a "${bdir}/${rel_p}" "${orig_p}.rb.tmp"
                mv -f "${orig_p}.rb.tmp" "${orig_p}"
                chown "${own_v}:${grp_v}" "${orig_p}" 2>/dev/null || true
                chmod "${mode_v}" "${orig_p}" 2>/dev/null || true
            elif [[ "${ftype}" == "symlink" ]]; then
                rm -f "${orig_p}"
                ln -s "${lt}" "${orig_p}"
            fi
        done < "${bdir}/manifest.tsv"
    fi

    systemctl daemon-reload 2>/dev/null || true
    ssh_ensure_runtime_dir
    if sshd -t >/dev/null 2>&1; then
        if [[ "${SSH_SOCKET_ACTIVE:-0}" -eq 1 ]]; then
            systemctl restart ssh.socket 2>/dev/null || true
        fi
        systemctl reload "${SSH_SERVICE_NAME}" 2>/dev/null || systemctl restart "${SSH_SERVICE_NAME}" 2>/dev/null || true
        log_info_tr "installation.log" "M_0436" "${bdir}"
        return 0
    fi
    return 1
}

ssh_ensure_include_directive() {
    if [[ ! -f /etc/ssh/sshd_config ]]; then
        return 1
    fi
    install -d -m 0755 -o root -g root /etc/ssh/sshd_config.d

    if grep -Eq '^[[:space:]]*Match[[:space:]]+' /etc/ssh/sshd_config /etc/ssh/sshd_config.d/*.conf 2>/dev/null; then
        log_warn_tr "installation.log" "M_0438"
    fi

    if ! grep -Eq '^[[:space:]]*Include[[:space:]]+/etc/ssh/sshd_config\.d/\*\.conf' /etc/ssh/sshd_config 2>/dev/null; then
        local tmp_main="/etc/ssh/sshd_config.v3.tmp"
        {
            printf 'Include /etc/ssh/sshd_config.d/*.conf\n'
            cat /etc/ssh/sshd_config
        } > "${tmp_main}"
        chmod 0644 "${tmp_main}"
        mv -f "${tmp_main}" /etc/ssh/sshd_config
    fi
    return 0
}

ssh_validate_and_apply() {
    local verify_key="${1:-}"
    local verify_expected="${2:-}"
    local verify_user="${3:-}"

    if ! ssh_backup_config; then
        return 1
    fi

    ssh_ensure_include_directive || {
        ssh_rollback_config "${SSH_LAST_BACKUP_DIR}" || true
        return 1
    }

    local tmp_hc="${SSH_HARDENING_CONF}.tmp"
    {
        printf '# Managed by Unified SmartDNS Installer v3.0 (Initial Server Setup)\n'
        printf '# Do not edit manually if managing SSH via installer\n'
        local p
        for p in ${SSH_DESIRED_PORTS}; do
            if [[ "${p}" =~ ^[0-9]+$ ]]; then
                printf 'Port %s\n' "${p}"
            fi
        done
        if [[ -n "${SSH_DESIRED_PUBKEY}" ]]; then
            printf 'PubkeyAuthentication %s\n' "${SSH_DESIRED_PUBKEY}"
        fi
        if [[ -n "${SSH_DESIRED_PASSAUTH}" ]]; then
            printf 'PasswordAuthentication %s\n' "${SSH_DESIRED_PASSAUTH}"
            if [[ "${SSH_DESIRED_PASSAUTH}" == "no" ]]; then
                printf 'KbdInteractiveAuthentication no\n'
                printf 'ChallengeResponseAuthentication no\n'
            fi
        fi
        if [[ -n "${SSH_DESIRED_ROOTLOGIN}" ]]; then
            printf 'PermitRootLogin %s\n' "${SSH_DESIRED_ROOTLOGIN}"
        fi
        if [[ "${SSH_HARDENING_CRYPTO:-false}" == "true" ]]; then
            printf 'KexAlgorithms sntrup761x25519-sha512@openssh.com,curve25519-sha256,curve25519-sha256@libssh.org\n'
            printf 'Ciphers chacha20-poly1305@openssh.com,aes256-gcm@openssh.com,aes128-gcm@openssh.com\n'
            printf 'MACs hmac-sha2-512-etm@openssh.com,hmac-sha2-256-etm@openssh.com\n'
        fi
    } > "${tmp_hc}"
    chmod 0644 "${tmp_hc}"
    mv -f "${tmp_hc}" "${SSH_HARDENING_CONF}"

    if [[ "${SSH_SOCKET_ACTIVE:-0}" -eq 1 ]]; then
        install -d -m 0755 -o root -g root "${SSH_SOCKET_DROPIN_DIR}"
        local tmp_sd="${SSH_SOCKET_DROPIN_FILE}.tmp"
        {
            printf '[Socket]\n'
            printf 'ListenStream=\n'
            local sp
            for sp in ${SSH_DESIRED_PORTS}; do
                if [[ "${sp}" =~ ^[0-9]+$ ]]; then
                    printf 'ListenStream=%s\n' "${sp}"
                fi
            done
        } > "${tmp_sd}"
        chmod 0644 "${tmp_sd}"
        mv -f "${tmp_sd}" "${SSH_SOCKET_DROPIN_FILE}"
    fi

    ssh_ensure_runtime_dir
    if ! sshd -t >> "${LOG_DIR}/installation.log" 2>&1; then
        log_error_tr "installation.log" "M_0435" "sshd -t failed" "${SSH_LAST_BACKUP_DIR}"
        ssh_rollback_config "${SSH_LAST_BACKUP_DIR}" || true
        return 1
    fi

    if [[ -n "${verify_key}" && -n "${verify_expected}" ]]; then
        local actual_val
        actual_val="$(ssh_get_effective_param "${verify_key}" "${verify_user}")"
        if [[ "${actual_val,,}" != "${verify_expected,,}" ]]; then
            log_error_tr "installation.log" "M_0488" "${verify_key}" "${verify_expected}" "${actual_val:-empty}"
            log_error_tr "installation.log" "M_0435" "sshd -T verification mismatch" "${SSH_LAST_BACKUP_DIR}"
            ssh_rollback_config "${SSH_LAST_BACKUP_DIR}" || true
            return 1
        fi
    fi

    if [[ "${SSH_SOCKET_ACTIVE:-0}" -eq 1 ]]; then
        systemctl daemon-reload
        if ! systemctl restart ssh.socket; then
            log_error_tr "installation.log" "M_0435" "systemctl restart ssh.socket failed" "${SSH_LAST_BACKUP_DIR}"
            ssh_rollback_config "${SSH_LAST_BACKUP_DIR}" || true
            return 1
        fi
        if systemctl is-active --quiet "${SSH_SERVICE_NAME}" 2>/dev/null; then
            systemctl reload "${SSH_SERVICE_NAME}" 2>/dev/null || true
        fi
    else
        if systemctl is-active --quiet "${SSH_SERVICE_NAME}" 2>/dev/null; then
            if ! systemctl reload "${SSH_SERVICE_NAME}" 2>/dev/null; then
                if ! systemctl restart "${SSH_SERVICE_NAME}"; then
                    log_error_tr "installation.log" "M_0435" "systemctl reload/restart ${SSH_SERVICE_NAME} failed" "${SSH_LAST_BACKUP_DIR}"
                    ssh_rollback_config "${SSH_LAST_BACKUP_DIR}" || true
                    return 1
                fi
            fi
        else
            if ! systemctl enable --now "${SSH_SERVICE_NAME}"; then
                log_error_tr "installation.log" "M_0435" "systemctl start ${SSH_SERVICE_NAME} failed" "${SSH_LAST_BACKUP_DIR}"
                ssh_rollback_config "${SSH_LAST_BACKUP_DIR}" || true
                return 1
            fi
        fi
    fi

    SSH_CURRENT_PORTS="$(ssh_get_all_effective_ports)"
    log_info_tr "installation.log" "M_0437"
    return 0
}

initial_setup_ssh_base() {
    printf_tr "M_0439"

    if ! ssh_is_installed; then
        printf_tr "M_0440"
        local inst_ssh=""
        read_tr "M_0441" inst_ssh
        if [[ "${LAST_READ_EOF}" -eq 1 || ! "${inst_ssh:-Y}" =~ ^[Yy]$ ]]; then
            return 0
        fi
        if ! DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=l NEEDRESTART_SUSPEND=1 apt-get update -y -q \
            || ! DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=l NEEDRESTART_SUSPEND=1 apt-get install -y -q openssh-server; then
            log_error "installation.log" "Не удалось установить openssh-server."
            return 1
        fi
        systemctl enable --now ssh 2>/dev/null || systemctl enable --now sshd 2>/dev/null || true
        initial_setup_record_action "openssh_installed"
    fi

    ssh_detect_state
    local svc_state sock_label pub_v pass_v root_v authf_v confd_list
    svc_state="$(systemctl is-active "${SSH_SERVICE_NAME}" 2>/dev/null || echo inactive)"
    sock_label="no"
    if [[ "${SSH_SOCKET_ACTIVE}" -eq 1 ]]; then sock_label="yes (ssh.socket)"; fi
    pub_v="$(ssh_get_effective_param "pubkeyauthentication")"
    pass_v="$(ssh_get_effective_param "passwordauthentication")"
    root_v="$(ssh_get_effective_param "permitrootlogin")"
    authf_v="$(ssh_get_effective_param "authorizedkeysfile")"
    confd_list="$(find /etc/ssh/sshd_config.d -maxdepth 1 -type f 2>/dev/null | sort | paste -sd ',' - || true)"
    confd_list="${confd_list:-none}"

    printf_tr "M_0442" "${SSH_SERVICE_NAME}:${svc_state}" "${sock_label}" "${SSH_CURRENT_PORTS}" \
        "${pub_v:-unknown}" "${pass_v:-unknown}" "${root_v:-unknown}" "${authf_v:-default}" "${confd_list}"

    if [[ "${pub_v,,}" != "yes" ]]; then
        local en_pub=""
        read_tr "M_0443" en_pub
        if [[ "${LAST_READ_EOF}" -eq 0 && "${en_pub:-Y}" =~ ^[Yy]$ ]]; then
            SSH_DESIRED_PUBKEY="yes"
            if ssh_validate_and_apply "pubkeyauthentication" "yes"; then
                initial_setup_record_action "ssh_pubkey_enabled"
            fi
        fi
    fi

    initial_setup_record_check "ssh_ports=${SSH_CURRENT_PORTS// /,}"
    return 0
}

ssh_count_valid_keys() {
    local auth_file="$1"
    if [[ ! -s "${auth_file}" ]]; then
        printf '0'
        return 0
    fi
    local valid=0
    local line tmp_k
    tmp_k="$(mktemp /tmp/ssh-key-chk.XXXXXX)"
    while IFS= read -r line || [[ -n "${line}" ]]; do
        line="${line//$'\r'/}"
        [[ -z "${line}" || "${line}" =~ ^[[:space:]]*# ]] && continue
        printf '%s\n' "${line}" > "${tmp_k}"
        if ssh-keygen -lf "${tmp_k}" >/dev/null 2>&1; then
            valid=$((valid + 1))
        fi
    done < "${auth_file}"
    rm -f "${tmp_k}"
    printf '%s' "${valid}"
}

ssh_append_pubkey_safe() {
    local pub_line="$1"
    local auth_file="$2"
    local target_user="$3"

    pub_line="${pub_line//$'\r'/}"
    local tmp_k
    tmp_k="$(mktemp /tmp/ssh-key-val.XXXXXX)"
    printf '%s\n' "${pub_line}" > "${tmp_k}"
    local fp=""
    if ! fp="$(ssh-keygen -lf "${tmp_k}" 2>/dev/null)"; then
        rm -f "${tmp_k}"
        printf_err_tr "M_0449"
        return 1
    fi
    rm -f "${tmp_k}"

    local key_body
    key_body="$(awk '{print $1 " " $2}' <<<"${pub_line}")"
    if [[ -f "${auth_file}" ]] && grep -Fq "${key_body}" "${auth_file}" 2>/dev/null; then
        printf_tr "M_0450" "${auth_file}"
        return 0
    fi

    printf '%s\n' "${pub_line}" >> "${auth_file}"
    chown "${target_user}:${target_user}" "${auth_file}" 2>/dev/null || chown "${target_user}" "${auth_file}"
    chmod 0600 "${auth_file}"
    printf_tr "M_0451" "${auth_file}" "${fp}"
    return 0
}

print_ssh_key_transfer_instructions() {
    local target_user="$1"
    local priv_path="$2"
    local pub_path="$3"
    local ssh_port="$4"
    local key_base
    key_base="$(basename "${priv_path}")"
    local srv_ip="${SERVER_IPV4:-<SERVER_IP>}"

    if [[ "${SCRIPT_LANG:-ru}" == "en" ]]; then
        cat <<EOF

==============================================================================
  INSTRUCTIONS TO COPY THE GENERATED SSH KEY TO YOUR LOCAL COMPUTER
==============================================================================
Private key on server : ${priv_path}
Public key on server  : ${pub_path}

SECURITY WARNING:
  - NEVER share your private key with third parties.
  - Store the private key securely (mode 0600) and protect it with a passphrase.
  - After copying the private key to your local machine, consider removing
    ${priv_path} from the server (keeping the public key in authorized_keys).

--- Windows (PowerShell / Windows Terminal / OpenSSH Client) ---
  mkdir \$HOME\\.ssh -Force
  scp -P ${ssh_port} ${target_user}@${srv_ip}:${priv_path} "\$HOME\\.ssh\\${key_base}"
  scp -P ${ssh_port} ${target_user}@${srv_ip}:${pub_path} "\$HOME\\.ssh\\${key_base}.pub"
  icacls "\$HOME\\.ssh\\${key_base}" /inheritance:r /grant:r "\$env:USERNAME:R"
  # Connect:
  ssh -i "\$HOME\\.ssh\\${key_base}" -p ${ssh_port} ${target_user}@${srv_ip}
  # PuTTY users: open PuTTYgen -> Conversions -> Import key (${key_base}) -> Save private key (.ppk).

--- Linux ---
  mkdir -p ~/.ssh && chmod 700 ~/.ssh
  scp -P ${ssh_port} ${target_user}@${srv_ip}:${priv_path} ~/.ssh/${key_base}
  scp -P ${ssh_port} ${target_user}@${srv_ip}:${pub_path} ~/.ssh/${key_base}.pub
  chmod 600 ~/.ssh/${key_base} && chmod 644 ~/.ssh/${key_base}.pub
  # Connect:
  ssh -i ~/.ssh/${key_base} -p ${ssh_port} ${target_user}@${srv_ip}

--- macOS ---
  mkdir -p ~/.ssh && chmod 700 ~/.ssh
  scp -P ${ssh_port} ${target_user}@${srv_ip}:${priv_path} ~/.ssh/${key_base}
  scp -P ${ssh_port} ${target_user}@${srv_ip}:${pub_path} ~/.ssh/${key_base}.pub
  chmod 600 ~/.ssh/${key_base} && chmod 644 ~/.ssh/${key_base}.pub
  # Connect:
  ssh -i ~/.ssh/${key_base} -p ${ssh_port} ${target_user}@${srv_ip}
==============================================================================
EOF
    else
        cat <<EOF

==============================================================================
  ИНСТРУКЦИЯ ПО КОПИРОВАНИЮ СГЕНЕРИРОВАННОГО SSH-КЛЮЧА НА ЛОКАЛЬНЫЙ ПК
==============================================================================
Приватный ключ на сервере : ${priv_path}
Публичный ключ на сервере : ${pub_path}

ПРАВИЛА БЕЗОПАСНОСТИ:
  - НИКОГДА не передавайте приватный ключ третьим лицам.
  - Храните приватный ключ в защищённом месте (права 0600) и используйте passphrase.
  - После успешного копирования и проверки входа рекомендуется удалить
    приватный ключ ${priv_path} с сервера (оставив публичный в authorized_keys).

--- Windows (PowerShell / Windows Terminal / OpenSSH Client) ---
  mkdir \$HOME\\.ssh -Force
  scp -P ${ssh_port} ${target_user}@${srv_ip}:${priv_path} "\$HOME\\.ssh\\${key_base}"
  scp -P ${ssh_port} ${target_user}@${srv_ip}:${pub_path} "\$HOME\\.ssh\\${key_base}.pub"
  icacls "\$HOME\\.ssh\\${key_base}" /inheritance:r /grant:r "\$env:USERNAME:R"
  # Подключение:
  ssh -i "\$HOME\\.ssh\\${key_base}" -p ${ssh_port} ${target_user}@${srv_ip}
  # Для PuTTY: откройте PuTTYgen -> Conversions -> Import key (${key_base}) -> Save private key (.ppk).

--- Linux ---
  mkdir -p ~/.ssh && chmod 700 ~/.ssh
  scp -P ${ssh_port} ${target_user}@${srv_ip}:${priv_path} ~/.ssh/${key_base}
  scp -P ${ssh_port} ${target_user}@${srv_ip}:${pub_path} ~/.ssh/${key_base}.pub
  chmod 600 ~/.ssh/${key_base} && chmod 644 ~/.ssh/${key_base}.pub
  # Подключение:
  ssh -i ~/.ssh/${key_base} -p ${ssh_port} ${target_user}@${srv_ip}

--- macOS ---
  mkdir -p ~/.ssh && chmod 700 ~/.ssh
  scp -P ${ssh_port} ${target_user}@${srv_ip}:${priv_path} ~/.ssh/${key_base}
  scp -P ${ssh_port} ${target_user}@${srv_ip}:${pub_path} ~/.ssh/${key_base}.pub
  chmod 600 ~/.ssh/${key_base} && chmod 644 ~/.ssh/${key_base}.pub
  # Подключение:
  ssh -i ~/.ssh/${key_base} -p ${ssh_port} ${target_user}@${srv_ip}
==============================================================================
EOF
    fi
}

initial_setup_ssh_keys() {
    printf_tr "M_0444"
    if ! ssh_is_installed; then
        initial_setup_ssh_base || return 1
    fi
    ssh_detect_state

    local target_user="${INITIAL_SETUP_ADMIN_USER:-}"
    if [[ -z "${target_user}" ]] || ! id -u "${target_user}" >/dev/null 2>&1; then
        target_user="root"
        printf_tr "M_0446"
    fi

    local target_home target_group
    target_home="$(getent passwd "${target_user}" | cut -d: -f6)"
    target_group="$(id -gn "${target_user}")"
    local ssh_dir="${target_home}/.ssh"
    local auth_file="${ssh_dir}/authorized_keys"

    printf_tr "M_0445" "${target_user}" "${target_home}"

    install -d -m 0700 -o "${target_user}" -g "${target_group}" "${ssh_dir}"
    if [[ ! -f "${auth_file}" ]]; then
        touch "${auth_file}"
    fi
    chown "${target_user}:${target_group}" "${auth_file}"
    chmod 0600 "${auth_file}"

    local key_mode=""
    read_tr "M_0447" key_mode
    if [[ "${LAST_READ_EOF}" -eq 1 ]]; then
        return 0
    fi
    key_mode="${key_mode:-1}"

    local key_added_or_present=0
    case "${key_mode}" in
        1)
            local pasted_key=""
            while true; do
                read_tr "M_0448" pasted_key
                if [[ "${LAST_READ_EOF}" -eq 1 || -z "${pasted_key}" ]]; then
                    break
                fi
                if ssh_append_pubkey_safe "${pasted_key}" "${auth_file}" "${target_user}"; then
                    key_added_or_present=1
                    break
                fi
            done
            ;;
        2)
            local ktype_choice=""
            read_tr "M_0452" ktype_choice
            if [[ "${LAST_READ_EOF}" -eq 1 ]]; then
                return 0
            fi
            local ktype="ed25519"
            local kbits_args=()
            local def_kname="id_ed25519_${target_user}"
            if [[ "${ktype_choice}" == "2" ]]; then
                ktype="rsa"
                kbits_args=(-b 4096)
                def_kname="id_rsa_${target_user}"
            fi

            local kname=""
            while true; do
                read_tr "M_0453" kname "${def_kname}"
                if [[ "${LAST_READ_EOF}" -eq 1 ]]; then
                    return 0
                fi
                kname="${kname:-${def_kname}}"
                if [[ "${kname}" =~ ^[A-Za-z0-9._-]+$ ]]; then
                    break
                fi
                printf_err_tr "M_0454"
            done

            local priv_file="${ssh_dir}/${kname}"
            local pub_file="${priv_file}.pub"
            if [[ -e "${priv_file}" || -e "${pub_file}" ]]; then
                local ovw=""
                read_tr "M_0455" ovw "${priv_file}"
                if [[ "${LAST_READ_EOF}" -eq 1 || ! "${ovw:-N}" =~ ^[Yy]$ ]]; then
                    return 0
                fi
                rm -f "${priv_file}" "${pub_file}"
            fi

            printf_tr "M_0456"
            if [[ -t 0 ]]; then
                if ! ssh-keygen -t "${ktype}" "${kbits_args[@]}" -f "${priv_file}" -C "${target_user}@$(hostname -s 2>/dev/null || echo server)"; then
                    printf_err_tr "M_0457"
                    return 1
                fi
            else
                if ! ssh-keygen -t "${ktype}" "${kbits_args[@]}" -f "${priv_file}" -N "" -C "${target_user}@server" >/dev/null; then
                    printf_err_tr "M_0457"
                    return 1
                fi
            fi

            chown "${target_user}:${target_group}" "${priv_file}" "${pub_file}"
            chmod 0600 "${priv_file}"
            chmod 0644 "${pub_file}"

            local gen_pub
            gen_pub="$(cat "${pub_file}")"
            if ssh_append_pubkey_safe "${gen_pub}" "${auth_file}" "${target_user}"; then
                key_added_or_present=1
                local active_p
                active_p="$(awk '{print $1}' <<<"${SSH_CURRENT_PORTS}")"
                print_ssh_key_transfer_instructions "${target_user}" "${priv_file}" "${pub_file}" "${active_p:-22}"
            fi
            ;;
        3)
            local existing_cnt
            existing_cnt="$(ssh_count_valid_keys "${auth_file}")"
            printf_tr "M_0458" "${auth_file}" "${existing_cnt}"
            if [[ "${target_user}" != "root" && -s /root/.ssh/authorized_keys ]]; then
                local root_cnt
                root_cnt="$(ssh_count_valid_keys /root/.ssh/authorized_keys)"
                if [[ "${root_cnt}" -gt 0 ]]; then
                    local copy_rk=""
                    read_tr "M_0459" copy_rk "${root_cnt}" "${auth_file}"
                    if [[ "${LAST_READ_EOF}" -eq 0 && "${copy_rk:-Y}" =~ ^[Yy]$ ]]; then
                        local rk_line
                        while IFS= read -r rk_line || [[ -n "${rk_line}" ]]; do
                            [[ -z "${rk_line}" || "${rk_line}" =~ ^[[:space:]]*# ]] && continue
                            ssh_append_pubkey_safe "${rk_line}" "${auth_file}" "${target_user}" || true
                        done < /root/.ssh/authorized_keys
                        existing_cnt="$(ssh_count_valid_keys "${auth_file}")"
                    fi
                fi
            fi
            if [[ "${existing_cnt}" -gt 0 ]]; then
                key_added_or_present=1
            else
                printf_tr "M_0460" "${auth_file}"
            fi
            ;;
        4|*)
            return 0
            ;;
    esac

    local final_key_cnt
    final_key_cnt="$(ssh_count_valid_keys "${auth_file}")"
    if [[ "${key_added_or_present}" -eq 1 || "${final_key_cnt}" -gt 0 ]]; then
        SSH_DESIRED_PUBKEY="yes"
        if ssh_validate_and_apply "pubkeyauthentication" "yes" "${target_user}"; then
            INITIAL_SETUP_SSH_KEY_OK="true"
            initial_setup_record_action "ssh_keys_configured(${target_user})"
            local test_port
            test_port="$(awk '{print $1}' <<<"${SSH_CURRENT_PORTS}")"
            local conf_login=""
            read_tr "M_0461" conf_login "${test_port:-22}" "${target_user}" "${SERVER_IPV4:-<SERVER_IP>}"
            if [[ "${LAST_READ_EOF}" -eq 0 && "${conf_login:-N}" =~ ^[Yy]$ ]]; then
                INITIAL_SETUP_SSH_KEY_CONFIRMED="true"
                initial_setup_record_check "ssh_key_login=confirmed(${target_user})"
                printf_tr "M_0462"
            else
                INITIAL_SETUP_SSH_KEY_CONFIRMED="false"
                save_initial_setup_state
                printf_tr "M_0463"
            fi
        fi
    fi
    return 0
}

ssh_port_is_reserved_by_stack() {
    local p="$1"
    case "${p}" in
        80|443|853|3000|5353|8053|8443|8444|8853|9443|9444)
            return 0
            ;;
    esac
    return 1
}

initial_setup_ssh_port() {
    printf_tr "M_0464"
    if ! ssh_is_installed; then
        initial_setup_ssh_base || return 1
    fi
    ssh_detect_state

    local cur_port
    cur_port="$(awk '{print $1}' <<<"${SSH_CURRENT_PORTS}")"
    printf_tr "M_0465" "${SSH_CURRENT_PORTS}"

    local want_change=""
    read_tr "M_0466" want_change
    if [[ "${LAST_READ_EOF}" -eq 1 || ! "${want_change:-N}" =~ ^[Yy]$ ]]; then
        INITIAL_SETUP_SSH_PORT="${cur_port}"
        save_initial_setup_state
        return 0
    fi

    local new_port=""
    while true; do
        read_tr "M_0467" new_port
        if [[ "${LAST_READ_EOF}" -eq 1 || -z "${new_port}" ]]; then
            return 0
        fi
        if [[ ! "${new_port}" =~ ^[0-9]+$ ]] || [[ "${new_port}" -lt 1024 || "${new_port}" -gt 65535 ]]; then
            printf_err_tr "M_0468"
            continue
        fi
        if [[ "${new_port}" == "${cur_port}" ]]; then
            printf_tr "M_0471" "${new_port}"
            return 0
        fi
        if ssh_port_is_reserved_by_stack "${new_port}"; then
            printf_err_tr "M_0469" "${new_port}"
            continue
        fi
        if ss -tulnp 2>/dev/null | awk '{print $5}' | grep -Eq "(^|:)${new_port}$"; then
            printf_err_tr "M_0470" "${new_port}"
            continue
        fi
        break
    done

    local confirm_dual=""
    read_tr "M_0472" confirm_dual "${new_port}" "${cur_port}" "${new_port}"
    if [[ "${LAST_READ_EOF}" -eq 1 || ! "${confirm_dual:-Y}" =~ ^[Yy]$ ]]; then
        return 0
    fi

    local prev_ports="${SSH_DESIRED_PORTS}"
    SSH_DESIRED_PORTS="${cur_port} ${new_port}"
    if ! ssh_validate_and_apply; then
        SSH_DESIRED_PORTS="${prev_ports}"
        return 1
    fi

    local login_user="${INITIAL_SETUP_ADMIN_USER:-root}"
    local confirm_new_conn=""
    read_tr "M_0473" confirm_new_conn "${cur_port}" "${new_port}" "${new_port}" "${login_user}" "${SERVER_IPV4:-<SERVER_IP>}" "${new_port}"
    if [[ "${LAST_READ_EOF}" -eq 0 && "${confirm_new_conn:-N}" =~ ^[Yy]$ ]]; then
        local disable_old=""
        read_tr "M_0474" disable_old "${cur_port}" "${new_port}"
        if [[ "${LAST_READ_EOF}" -eq 0 && "${disable_old:-N}" =~ ^[Yy]$ ]]; then
            SSH_DESIRED_PORTS="${new_port}"
            if ssh_validate_and_apply "port" "${new_port}"; then
                INITIAL_SETUP_SSH_PORT="${new_port}"
                initial_setup_record_action "ssh_port_changed(${cur_port}->${new_port})"
                initial_setup_record_check "ssh_port=${new_port}"
                printf_tr "M_0475" "${new_port}" "${cur_port}"
            else
                SSH_DESIRED_PORTS="${prev_ports}"
            fi
        else
            INITIAL_SETUP_SSH_PORT="${new_port}"
            initial_setup_record_action "ssh_port_dual(${cur_port},${new_port})"
            printf_tr "M_0477" "${cur_port}" "${new_port}"
        fi
    else
        local do_rb=""
        read_tr "M_0476" do_rb "${new_port}" "${cur_port}"
        if [[ "${LAST_READ_EOF}" -eq 1 || "${do_rb:-Y}" =~ ^[Yy]$ ]]; then
            SSH_DESIRED_PORTS="${cur_port}"
            ssh_rollback_config "${SSH_LAST_BACKUP_DIR}" || true
            INITIAL_SETUP_SSH_PORT="${cur_port}"
            save_initial_setup_state
        else
            INITIAL_SETUP_SSH_PORT="${new_port}"
            initial_setup_record_action "ssh_port_dual(${cur_port},${new_port})"
            printf_tr "M_0477" "${cur_port}" "${new_port}"
        fi
    fi
    return 0
}

initial_setup_disable_password_auth() {
    printf_tr "M_0478"
    if ! ssh_is_installed; then
        initial_setup_ssh_base || return 1
    fi
    ssh_detect_state

    local target_user="${INITIAL_SETUP_ADMIN_USER:-root}"
    local cur_pass
    cur_pass="$(ssh_get_effective_param "passwordauthentication" "${target_user}")"
    if [[ "${cur_pass,,}" == "no" ]]; then
        printf_tr "M_0479"
        INITIAL_SETUP_PASSAUTH_DISABLED="true"
        save_initial_setup_state
        return 0
    fi

    local cur_pub
    cur_pub="$(ssh_get_effective_param "pubkeyauthentication" "${target_user}")"
    if [[ "${cur_pub,,}" != "yes" ]]; then
        printf_err_tr "M_0480" "PubkeyAuthentication != yes"
        return 1
    fi

    local target_home
    target_home="$(getent passwd "${target_user}" | cut -d: -f6)"
    local auth_file="${target_home}/.ssh/authorized_keys"
    local key_cnt
    key_cnt="$(ssh_count_valid_keys "${auth_file}")"
    if [[ "${key_cnt}" -lt 1 ]]; then
        printf_err_tr "M_0480" "no valid keys in ${auth_file}"
        return 1
    fi

    if [[ "${INITIAL_SETUP_SSH_KEY_CONFIRMED}" != "true" ]]; then
        printf_err_tr "M_0480" "SSH key login has not been confirmed by user (run step [7] first)"
        return 1
    fi

    local conf_dp=""
    read_tr "M_0481" conf_dp
    if [[ "${LAST_READ_EOF}" -eq 1 || ! "${conf_dp:-N}" =~ ^[Yy]$ ]]; then
        return 0
    fi

    local prev_pa="${SSH_DESIRED_PASSAUTH}"
    SSH_DESIRED_PASSAUTH="no"
    if ssh_validate_and_apply "passwordauthentication" "no" "${target_user}"; then
        INITIAL_SETUP_PASSAUTH_DISABLED="true"
        initial_setup_record_action "ssh_password_auth_disabled"
        initial_setup_record_check "passwordauth=no"
        printf_tr "M_0482"
        return 0
    else
        SSH_DESIRED_PASSAUTH="${prev_pa}"
        return 1
    fi
}

initial_setup_disable_root_login() {
    printf_tr "M_0483"
    if ! ssh_is_installed; then
        initial_setup_ssh_base || return 1
    fi
    ssh_detect_state

    local cur_rl
    cur_rl="$(ssh_get_effective_param "permitrootlogin" "root")"
    if [[ "${cur_rl,,}" == "no" ]]; then
        printf_tr "M_0484"
        INITIAL_SETUP_ROOTLOGIN_DISABLED="true"
        save_initial_setup_state
        return 0
    fi

    if [[ -z "${INITIAL_SETUP_ADMIN_USER}" ]] || ! id -u "${INITIAL_SETUP_ADMIN_USER}" >/dev/null 2>&1; then
        printf_err_tr "M_0485" "no alternative administrative user configured (run step [4] first)"
        return 1
    fi
    if ! user_in_sudo_group "${INITIAL_SETUP_ADMIN_USER}"; then
        printf_err_tr "M_0485" "user ${INITIAL_SETUP_ADMIN_USER} is not in the sudo group"
        return 1
    fi

    local admin_home
    admin_home="$(getent passwd "${INITIAL_SETUP_ADMIN_USER}" | cut -d: -f6)"
    local admin_keys
    admin_keys="$(ssh_count_valid_keys "${admin_home}/.ssh/authorized_keys")"
    if [[ "${admin_keys}" -lt 1 ]]; then
        printf_err_tr "M_0485" "no valid SSH key found for ${INITIAL_SETUP_ADMIN_USER}"
        return 1
    fi
    if [[ "${INITIAL_SETUP_SSH_KEY_CONFIRMED}" != "true" ]]; then
        printf_err_tr "M_0485" "SSH key login for ${INITIAL_SETUP_ADMIN_USER} has not been confirmed"
        return 1
    fi

    local conf_dr=""
    read_tr "M_0486" conf_dr "${INITIAL_SETUP_ADMIN_USER}"
    if [[ "${LAST_READ_EOF}" -eq 1 || ! "${conf_dr:-N}" =~ ^[Yy]$ ]]; then
        return 0
    fi

    local prev_rl="${SSH_DESIRED_ROOTLOGIN}"
    SSH_DESIRED_ROOTLOGIN="no"
    if ssh_validate_and_apply "permitrootlogin" "no" "root"; then
        INITIAL_SETUP_ROOTLOGIN_DISABLED="true"
        initial_setup_record_action "ssh_root_login_disabled"
        initial_setup_record_check "permitrootlogin=no"
        printf_tr "M_0487"
        return 0
    else
        SSH_DESIRED_ROOTLOGIN="${prev_rl}"
        return 1
    fi
}

initial_setup_extra_security() {
    printf_tr "M_0489"
    ssh_detect_state

    local ufw_state="not-installed"
    if command -v ufw >/dev/null 2>&1; then
        ufw_state="$(LC_ALL=C ufw status 2>/dev/null | head -n1 || echo installed)"
    fi
    local nft_state="missing"
    if command -v nft >/dev/null 2>&1; then nft_state="available"; fi

    local f2b_state="not-installed"
    if systemctl is-active --quiet fail2ban 2>/dev/null; then
        f2b_state="active"
    elif dpkg-query -W -f='${Status}' fail2ban 2>/dev/null | grep -q 'install ok installed'; then
        f2b_state="installed (inactive)"
    fi

    local ua_state="not-installed"
    if dpkg-query -W -f='${Status}' unattended-upgrades 2>/dev/null | grep -q 'install ok installed'; then
        local ar_val
        ar_val="$(grep -RhE 'Automatic-Reboot[[:space:]]+' /etc/apt/apt.conf.d/ 2>/dev/null | tail -n1 | tr -d ' ";' || echo "unset")"
        ua_state="installed (${ar_val})"
    fi

    local extra_svcs
    extra_svcs="$(systemctl list-units --type=service --state=running --no-legend 2>/dev/null | awk '{print $1}' | grep -E '^(rpcbind|avahi-daemon|cups|telnet|vsftpd|smbd|nmbd)\.service$' | paste -sd ',' - || true)"
    extra_svcs="${extra_svcs:-none}"

    local open_ports
    open_ports="$(ss -tulnp 2>/dev/null | awk 'NR>1 {print $1 ":" $5}' | sort -u | paste -sd ' ' - || true)"

    local ipv6_disabled="0"
    ipv6_disabled="$(sysctl -n net.ipv6.conf.all.disable_ipv6 2>/dev/null || echo 0)"
    local ipv6_info="enabled"
    if [[ "${ipv6_disabled}" == "1" ]]; then ipv6_info="disabled via sysctl"; fi

    local ssh_perm_ok="OK"
    local users_to_chk=(root)
    if [[ -n "${INITIAL_SETUP_ADMIN_USER}" ]]; then
        users_to_chk+=("${INITIAL_SETUP_ADMIN_USER}")
    fi
    local chk_u
    for chk_u in "${users_to_chk[@]}"; do
        id -u "${chk_u}" >/dev/null 2>&1 || continue
        local h_dir
        h_dir="$(getent passwd "${chk_u}" | cut -d: -f6)"
        if [[ -d "${h_dir}/.ssh" ]]; then
            local dm
            dm="$(stat -c '%a' "${h_dir}/.ssh" 2>/dev/null || echo 0)"
            if [[ "${dm}" != "700" ]]; then
                ssh_perm_ok="WARN(${h_dir}/.ssh=${dm})"
            fi
        fi
        if [[ -f "${h_dir}/.ssh/authorized_keys" ]]; then
            local fm
            fm="$(stat -c '%a' "${h_dir}/.ssh/authorized_keys" 2>/dev/null || echo 0)"
            if [[ "${fm}" != "600" ]]; then
                ssh_perm_ok="WARN(authorized_keys=${fm})"
            fi
        fi
    done

    local visudo_st="OK"
    if command -v visudo >/dev/null 2>&1 && ! visudo -c >/dev/null 2>&1; then
        visudo_st="WARN"
    fi

    local kex_v
    kex_v="$(ssh_get_effective_param "kexalgorithms" | cut -c1-48)"
    kex_v="${kex_v:-n/a}"

    local human_users
    human_users="$(awk -F: '$3 >= 1000 && $1 != "nobody" {print $1 "(" $3 ")"}' /etc/passwd | paste -sd ',' - || true)"
    human_users="${human_users:-none}"

    local ntp_st="unknown"
    if command -v timedatectl >/dev/null 2>&1; then
        ntp_st="$(timedatectl show -p NTPSynchronized --value 2>/dev/null || timedatectl status 2>/dev/null | awk -F: '/NTP|synchronized/ {gsub(/^[ \t]+/,"",$2); print $2; exit}' || echo unknown)"
    fi

    local jrnl_st="inactive"
    if systemctl is-active --quiet systemd-journald 2>/dev/null; then jrnl_st="active"; fi

    local disk_free_mb swap_total_mb
    disk_free_mb="$(df -Pm / 2>/dev/null | awk 'NR==2 {print $4}')"
    swap_total_mb="$(free -m 2>/dev/null | awk '/^Swap:/ {print $2}')"
    swap_total_mb="${swap_total_mb:-0}"

    local rb_st="no"
    if [[ -f /var/run/reboot-required ]] || [[ "${REBOOT_REQUIRED}" == "true" ]]; then
        rb_st="YES (deferred until SmartDNS)"
    fi

    local psym phard aslr
    psym="$(sysctl -n fs.protected_symlinks 2>/dev/null || echo ?)"
    phard="$(sysctl -n fs.protected_hardlinks 2>/dev/null || echo ?)"
    aslr="$(sysctl -n kernel.randomize_va_space 2>/dev/null || echo ?)"

    cat <<EOF
==============================================================================
  SECURITY & SYSTEM READINESS AUDIT (16 CHECKS)
==============================================================================
  [ 1] Firewall readiness       : ufw=${ufw_state}, nftables=${nft_state} (configured in main phase)
  [ 2] Brute-force protection   : fail2ban=${f2b_state}
  [ 3] Auto security updates    : unattended-upgrades=${ua_state}
  [ 4] Unnecessary services     : ${extra_svcs}
  [ 5] Open listening ports     : ${open_ports}
  [ 6] IPv6 status              : ${ipv6_info}
  [ 7] SSH key permissions      : ${ssh_perm_ok}
  [ 8] Sudo configuration       : visudo=${visudo_st}, sudo_user=${INITIAL_SETUP_ADMIN_USER:-none}
  [ 9] SSH cryptography         : hardened=${SSH_HARDENING_CRYPTO}, kex=${kex_v}...
  [10] Non-system users (>=1000): ${human_users}
  [11] System time & NTP        : NTPSynchronized=${ntp_st}
  [12] Logging                  : systemd-journald=${jrnl_st}
  [13] Free disk space (/)      : ${disk_free_mb:-0} MB
  [14] Swap memory              : ${swap_total_mb} MB
  [15] Kernel & reboot state    : kernel=$(uname -r), reboot_required=${rb_st}
  [16] OS kernel protections    : protected_symlinks=${psym}, protected_hardlinks=${phard}, ASLR=${aslr}
==============================================================================
EOF

    while true; do
        local opt=""
        read_tr "M_0490" opt
        if [[ "${LAST_READ_EOF}" -eq 1 || -z "${opt}" || "${opt}" == "0" ]]; then
            break
        fi
        case "${opt}" in
            1)
                local p_list="${SSH_CURRENT_PORTS// /,}"
                local c_f2b=""
                read_tr "M_0491" c_f2b "${p_list}"
                if [[ "${LAST_READ_EOF}" -eq 0 && "${c_f2b:-N}" =~ ^[Yy]$ ]]; then
                    if DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=l NEEDRESTART_SUSPEND=1 apt-get update -y -q \
                        && DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=l NEEDRESTART_SUSPEND=1 apt-get install -y -q fail2ban; then
                        install -d -m 0755 /etc/fail2ban/jail.d
                        cat > /etc/fail2ban/jail.d/smartdns-sshd.local <<F2B_EOF
[sshd]
enabled = true
port = ${p_list}
backend = systemd
maxretry = 5
findtime = 10m
bantime = 1h
F2B_EOF
                        chmod 0644 /etc/fail2ban/jail.d/smartdns-sshd.local
                        if systemctl enable --now fail2ban 2>/dev/null; then
                            initial_setup_record_action "fail2ban_enabled(ports=${p_list})"
                            printf_tr "M_0492" "${p_list}"
                        else
                            systemctl enable fail2ban 2>/dev/null || true
                            initial_setup_record_action "fail2ban_configured(ports=${p_list})"
                            printf_tr "M_0510"
                        fi
                        check_reboot_required 1 || true
                    fi
                fi
                ;;
            2)
                local c_ua=""
                read_tr "M_0493" c_ua
                if [[ "${LAST_READ_EOF}" -eq 0 && "${c_ua:-N}" =~ ^[Yy]$ ]]; then
                    if DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=l NEEDRESTART_SUSPEND=1 apt-get update -y -q \
                        && DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=l NEEDRESTART_SUSPEND=1 apt-get install -y -q unattended-upgrades; then
                        install -d -m 0755 /etc/apt/apt.conf.d
                        cat > /etc/apt/apt.conf.d/51smartdns-unattended-upgrades <<UA_EOF
APT::Periodic::Update-Package-Lists "1";
APT::Periodic::Unattended-Upgrade "1";
Unattended-Upgrade::Automatic-Reboot "false";
Unattended-Upgrade::Automatic-Reboot-WithUsers "false";
UA_EOF
                        chmod 0644 /etc/apt/apt.conf.d/51smartdns-unattended-upgrades
                        initial_setup_record_action "unattended_upgrades_enabled(no_reboot)"
                        printf_tr "M_0494"
                        check_reboot_required 1 || true
                    fi
                fi
                ;;
            3)
                local c_cr=""
                read_tr "M_0495" c_cr
                if [[ "${LAST_READ_EOF}" -eq 0 && "${c_cr:-N}" =~ ^[Yy]$ ]]; then
                    local prev_cr="${SSH_HARDENING_CRYPTO}"
                    SSH_HARDENING_CRYPTO="true"
                    if ssh_validate_and_apply; then
                        initial_setup_record_action "ssh_crypto_hardened"
                    else
                        SSH_HARDENING_CRYPTO="${prev_cr}"
                    fi
                fi
                ;;
            4)
                local u_fix
                for u_fix in "${users_to_chk[@]}"; do
                    id -u "${u_fix}" >/dev/null 2>&1 || continue
                    local hd ug
                    hd="$(getent passwd "${u_fix}" | cut -d: -f6)"
                    ug="$(id -gn "${u_fix}")"
                    if [[ -d "${hd}/.ssh" ]]; then
                        chown -R "${u_fix}:${ug}" "${hd}/.ssh"
                        chmod 0700 "${hd}/.ssh"
                        if [[ -f "${hd}/.ssh/authorized_keys" ]]; then
                            chmod 0600 "${hd}/.ssh/authorized_keys"
                        fi
                    fi
                done
                initial_setup_record_action "ssh_permissions_fixed"
                printf_tr "M_0496"
                ;;
            5)
                if command -v timedatectl >/dev/null 2>&1; then
                    timedatectl set-ntp true 2>/dev/null || true
                    initial_setup_record_action "ntp_enabled"
                    printf_tr "M_0497"
                fi
                ;;
            6)
                local cur_sw df_m
                cur_sw="$(free -m 2>/dev/null | awk '/^Swap:/ {print $2}')"
                df_m="$(df -Pm / 2>/dev/null | awk 'NR==2 {print $4}')"
                if [[ "${cur_sw:-0}" -gt 0 || "${df_m:-0}" -lt 3000 || -e /swapfile ]]; then
                    printf_tr "M_0498" "${cur_sw:-0}"
                else
                    local c_sw=""
                    read_tr "M_0499" c_sw
                    if [[ "${LAST_READ_EOF}" -eq 0 && "${c_sw:-N}" =~ ^[Yy]$ ]]; then
                        if dd if=/dev/zero of=/swapfile bs=1M count=1024 status=none \
                            && chmod 0600 /swapfile \
                            && mkswap /swapfile >/dev/null \
                            && swapon /swapfile; then
                            if ! grep -q '^/swapfile ' /etc/fstab 2>/dev/null; then
                                printf '/swapfile none swap sw 0 0\n' >> /etc/fstab
                            fi
                            initial_setup_record_action "swapfile_1024m_created"
                            printf_tr "M_0500"
                        fi
                    fi
                fi
                ;;
        esac
    done
    return 0
}

initial_setup_item_title() {
    local item_id="$1"
    if [[ "${SCRIPT_LANG:-ru}" == "en" ]]; then
        case "${item_id}" in
            1)  printf 'Full system update' ;;
            2)  printf 'Check / install sudo' ;;
            3)  printf 'Change root password' ;;
            4)  printf 'Create / select administrative user' ;;
            5)  printf 'SSH server audit & base setup' ;;
            6)  printf 'Configure SSH port' ;;
            7)  printf 'Configure SSH key authentication' ;;
            8)  printf 'Disable PasswordAuthentication' ;;
            9)  printf 'Disable Root Login over SSH' ;;
            10) printf 'Additional security measures' ;;
        esac
    else
        case "${item_id}" in
            1)  printf 'Полное обновление системы' ;;
            2)  printf 'Проверка / установка sudo' ;;
            3)  printf 'Изменение пароля root' ;;
            4)  printf 'Создание / выбор административного пользователя' ;;
            5)  printf 'Настройка и аудит SSH' ;;
            6)  printf 'Настройка SSH port' ;;
            7)  printf 'Настройка SSH key authentication' ;;
            8)  printf 'Отключение PasswordAuthentication' ;;
            9)  printf 'Отключение Root Login по SSH' ;;
            10) printf 'Дополнительные меры безопасности' ;;
        esac
    fi
}

print_initial_server_setup_menu() {
    ssh_detect_state
    local st_upd="[ ]" st_sudo="[ ]" st_rp="[ ]" st_usr="[ ]" st_ssh="[ ]"
    local st_port="[ ]" st_key="[ ]" st_pa="[ ]" st_rl="[ ]" st_ext="[ ]"

    if [[ "${INITIAL_SETUP_OS_UPDATED}" == "true" ]]; then st_upd="[x]"; fi
    if [[ "${INITIAL_SETUP_SUDO_OK}" == "true" ]] || command -v sudo >/dev/null 2>&1; then st_sudo="[x]"; fi
    if [[ "${INITIAL_SETUP_ROOT_PASS_CHANGED}" == "true" ]]; then st_rp="[x]"; fi
    if [[ -n "${INITIAL_SETUP_ADMIN_USER}" ]] && id -u "${INITIAL_SETUP_ADMIN_USER}" >/dev/null 2>&1; then st_usr="[x]"; fi
    if ssh_is_installed; then st_ssh="[x]"; fi
    if [[ -n "${INITIAL_SETUP_SSH_PORT}" && "${INITIAL_SETUP_SSH_PORT}" != "22" ]]; then st_port="[x]"; fi
    if [[ "${INITIAL_SETUP_SSH_KEY_OK}" == "true" ]]; then st_key="[x]"; fi
    if [[ "${INITIAL_SETUP_PASSAUTH_DISABLED}" == "true" ]]; then st_pa="[x]"; fi
    if [[ "${INITIAL_SETUP_ROOTLOGIN_DISABLED}" == "true" ]]; then st_rl="[x]"; fi
    if [[ "${INITIAL_SETUP_ACTIONS_DONE}" == *"fail2ban"* || "${INITIAL_SETUP_ACTIONS_DONE}" == *"unattended_upgrades"* || "${INITIAL_SETUP_ACTIONS_DONE}" == *"ssh_crypto"* ]]; then
        st_ext="[x]"
    fi

    if [[ "${SCRIPT_LANG:-ru}" == "en" ]]; then
        cat <<EOF

==============================================================================
  INITIAL SERVER SETUP & SECURITY HARDENING (v${INSTALLER_VERSION})
==============================================================================
Before installing the main SmartDNS + SNI Proxy stack, it is recommended
to perform initial server setup and SSH security hardening.
Reboot lock is ACTIVE (REBOOT_LOCKED=${REBOOT_LOCKED}) until SmartDNS passes checks.

  ${st_upd} [ 1] Full system update (non-interactive, no reboot)
  ${st_sudo} [ 2] Check / install sudo
  ${st_rp} [ 3] Change root password
  ${st_usr} [ 4] Create / select administrative user (current: ${INITIAL_SETUP_ADMIN_USER:-none}, sudo: ${INITIAL_SETUP_ADMIN_IN_SUDO})
  ${st_ssh} [ 5] SSH server audit & base setup
  ${st_port} [ 6] Configure SSH port (current: ${SSH_CURRENT_PORTS})
  ${st_key} [ 7] Configure SSH key authentication (confirmed: ${INITIAL_SETUP_SSH_KEY_CONFIRMED})
  ${st_pa} [ 8] Disable PasswordAuthentication (disabled: ${INITIAL_SETUP_PASSAUTH_DISABLED})
  ${st_rl} [ 9] Disable Root Login over SSH (disabled: ${INITIAL_SETUP_ROOTLOGIN_DISABLED})
  ${st_ext} [10] Additional security measures (16-point audit & optional tools)
==============================================================================
EOF
    else
        cat <<EOF

==============================================================================
  INITIAL SERVER SETUP & SECURITY HARDENING (v${INSTALLER_VERSION})
==============================================================================
Перед установкой основного функционала SmartDNS + SNI Proxy рекомендуется
выполнить первоначальную настройку и усиление безопасности сервера.
Запрет перезагрузки АКТИВЕН (REBOOT_LOCKED=${REBOOT_LOCKED}) до проверки SmartDNS.

  ${st_upd} [ 1] Полное обновление системы (non-interactive, без reboot)
  ${st_sudo} [ 2] Проверка / установка sudo
  ${st_rp} [ 3] Изменение пароля root
  ${st_usr} [ 4] Создание / выбор административного пользователя (текущий: ${INITIAL_SETUP_ADMIN_USER:-нет}, sudo: ${INITIAL_SETUP_ADMIN_IN_SUDO})
  ${st_ssh} [ 5] Настройка и аудит SSH
  ${st_port} [ 6] Настройка SSH port (активные: ${SSH_CURRENT_PORTS})
  ${st_key} [ 7] Настройка SSH key authentication (подтверждено: ${INITIAL_SETUP_SSH_KEY_CONFIRMED})
  ${st_pa} [ 8] Отключение PasswordAuthentication (отключено: ${INITIAL_SETUP_PASSAUTH_DISABLED})
  ${st_rl} [ 9] Отключение Root Login по SSH (отключено: ${INITIAL_SETUP_ROOTLOGIN_DISABLED})
  ${st_ext} [10] Дополнительные меры безопасности (аудит 16 пунктов и опции)
==============================================================================
EOF
    fi
}

run_initial_setup_item() {
    local item_id="$1"
    local rc=0
    case "${item_id}" in
        1) initial_setup_os_update || rc=$? ;;
        2) initial_setup_check_sudo || rc=$? ;;
        3) initial_setup_root_password || rc=$? ;;
        4) initial_setup_admin_user || rc=$? ;;
        5) initial_setup_ssh_base || rc=$? ;;
        6) initial_setup_ssh_port || rc=$? ;;
        7) initial_setup_ssh_keys || rc=$? ;;
        8) initial_setup_disable_password_auth || rc=$? ;;
        9) initial_setup_disable_root_login || rc=$? ;;
        10) initial_setup_extra_security || rc=$? ;;
    esac
    if [[ "${rc}" -eq 2 || "${INSTALL_PAUSED}" == "true" ]]; then
        exit 0
    fi
    return 0
}

run_initial_setup_selective_loop() {
    while true; do
        print_initial_server_setup_menu
        local sub_choice=""
        read_tr "M_0503" sub_choice
        if [[ "${LAST_READ_EOF}" -eq 1 ]]; then
            save_initial_setup_state
            return 0
        fi
        case "${sub_choice^^}" in
            D)
                INITIAL_SETUP_COMPLETED="true"
                save_initial_setup_state
                printf_tr "M_0505" "${INITIAL_SETUP_STATE_FILE}"
                return 0
                ;;
            Q)
                printf_tr "M_0507"
                exit 0
                ;;
            1|2|3|4|5|6|7|8|9|10)
                run_initial_setup_item "${sub_choice}"
                ;;
        esac
    done
}

run_initial_server_setup() {
    local call_context="${1:-install}"
    load_initial_setup_state
    ssh_detect_state
    log_info "installation.log" "Запуск этапа Initial Server Setup (context=${call_context}, completed=${INITIAL_SETUP_COMPLETED})."

    # Non-interactive / закрытый stdin: безопасно пропускаем интерактивное меню
    if [[ ! -t 0 ]]; then
        save_initial_setup_state
        return 0
    fi

    if [[ "${INITIAL_SETUP_COMPLETED}" == "true" ]]; then
        print_initial_server_setup_menu
        local prev_choice=""
        read_tr "M_0502" prev_choice "${INITIAL_SETUP_UPDATED_AT:-previous run}"
        if [[ "${LAST_READ_EOF}" -eq 1 || "${prev_choice^^}" == "S" || -z "${prev_choice}" ]]; then
            return 0
        elif [[ "${prev_choice^^}" == "Q" ]]; then
            printf_tr "M_0507"
            exit 0
        elif [[ "${prev_choice^^}" == "C" ]]; then
            run_initial_setup_selective_loop
            return 0
        fi
    fi

    while true; do
        print_initial_server_setup_menu
        local main_choice=""
        read_tr "M_0501" main_choice
        if [[ "${LAST_READ_EOF}" -eq 1 ]]; then
            save_initial_setup_state
            return 0
        fi
        main_choice="${main_choice:-A}"

        case "${main_choice^^}" in
            A)
                # Рекомендуемый безопасный порядок: сначала ключи (7), затем смена порта (6), затем отключение паролей (8) и root (9)
                local rec_steps=(1 2 3 4 5 7 6 8 9 10)
                local idx=0
                local total="${#rec_steps[@]}"
                while [[ "${idx}" -lt "${total}" ]]; do
                    local step_num=$((idx + 1))
                    local target_item="${rec_steps[${idx}]}"
                    local item_title
                    item_title="$(initial_setup_item_title "${target_item}")"
                    local nav=""
                    read_tr "M_0504" nav "${step_num}" "${target_item}" "${item_title}"
                    if [[ "${LAST_READ_EOF}" -eq 1 ]]; then
                        break
                    fi
                    case "${nav^^}" in
                        S)
                            idx=$((idx + 1))
                            continue
                            ;;
                        B)
                            if [[ "${idx}" -gt 0 ]]; then
                                idx=$((idx - 1))
                            fi
                            continue
                            ;;
                        Q)
                            printf_tr "M_0507"
                            exit 0
                            ;;
                        *)
                            run_initial_setup_item "${target_item}"
                            idx=$((idx + 1))
                            ;;
                    esac
                done
                INITIAL_SETUP_COMPLETED="true"
                save_initial_setup_state
                printf_tr "M_0505" "${INITIAL_SETUP_STATE_FILE}"
                return 0
                ;;
            S)
                save_initial_setup_state
                printf_tr "M_0506"
                return 0
                ;;
            C)
                run_initial_setup_selective_loop
                return 0
                ;;
            Q)
                printf_tr "M_0507"
                exit 0
                ;;
        esac
    done
}

print_initial_setup_report_summary() {
    load_initial_setup_state
    load_reboot_lock_state
    ssh_detect_state
    local pa_eff rl_eff
    pa_eff="$(ssh_get_effective_param "passwordauthentication")"
    rl_eff="$(ssh_get_effective_param "permitrootlogin")"
    cat <<EOF
------------------------------------------------------------------------------
Initial Server Setup & Security Hardening:
  Completed              : ${INITIAL_SETUP_COMPLETED}
  Admin user (sudo)      : ${INITIAL_SETUP_ADMIN_USER:-none} (in sudo: ${INITIAL_SETUP_ADMIN_IN_SUDO})
  Active SSH ports       : ${SSH_CURRENT_PORTS}
  SSH key auth confirmed : ${INITIAL_SETUP_SSH_KEY_CONFIRMED}
  PasswordAuthentication : ${pa_eff:-n/a}
  PermitRootLogin        : ${rl_eff:-n/a}
  Reboot lock state      : REBOOT_LOCKED=${REBOOT_LOCKED}, SMARTDNS_VERIFIED=${SMARTDNS_VERIFIED}
  Deferred reboot needed : ${REBOOT_REQUIRED} (${REBOOT_REASONS:-none})
------------------------------------------------------------------------------
EOF
}
