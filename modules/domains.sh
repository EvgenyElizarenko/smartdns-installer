#!/usr/bin/env bash
# SMARTDNS_MODULE_NAME=domains
# SMARTDNS_MODULE_API=1
# SMARTDNS_MODULE_VERSION=5.0.0-stealth
# GeoHideDNS classification, domain groups, custom lists and updaters

domain_group_label() {
    local gid="$1"
    if [[ "${SCRIPT_LANG:-ru}" == "en" ]]; then
        case "${gid}" in
            ai)         printf '%s' "AI Services (OpenAI, Claude, Gemini, Cursor, Grok, OpenRouter, etc.)" ;;
            microsoft)  printf '%s' "Microsoft & Xbox (Copilot, Designer, Xbox Live)" ;;
            dev_cloud)  printf '%s' "Dev, Cloud & SaaS (JetBrains, Atlassian, Notion, Slack, Tailscale, etc.)" ;;
            hardware)   printf '%s' "Hardware & Electronics (AMD, Intel, Nvidia, Dell, Arduino, Corsair, etc.)" ;;
            media)      printf '%s' "Media, Streaming & Design (Spotify, Twitch, Canva, Deezer, Crunchyroll, etc.)" ;;
            gaming)     printf '%s' "Gaming Platforms (Supercell, Chess, Guilded, Game8, Stumble Guys)" ;;
            tools)      printf '%s' "Browsers, Tools & Security (Brave, DeepL, Avast, Tuta, Web Archive, etc.)" ;;
            lifestyle)  printf '%s' "Social, Retail, Finance & Weather (Ikea, Lego, Strava, Aave, Weather, etc.)" ;;
            google_sys) printf '%s' "Google/Android Background Services (apis/clients/googleapis.com)" ;;
            other)      printf '%s' "Other & New Upstream Services (catch-all for remaining sections)" ;;
            *)          printf '%s' "${gid}" ;;
        esac
    else
        case "${gid}" in
            ai)         printf '%s' "AI-сервисы (OpenAI, Claude, Gemini, Cursor, Grok, OpenRouter и др.)" ;;
            microsoft)  printf '%s' "Microsoft и Xbox (Copilot, Designer, Xbox Live)" ;;
            dev_cloud)  printf '%s' "Разработка, облака и SaaS (JetBrains, Atlassian, Notion, Slack, Tailscale и др.)" ;;
            hardware)   printf '%s' "Железо, электроника и CAD (AMD, Intel, Nvidia, Dell, Arduino, Corsair и др.)" ;;
            media)      printf '%s' "Медиа, стриминг и дизайн (Spotify, Twitch, Canva, Deezer, Crunchyroll и др.)" ;;
            gaming)     printf '%s' "Игры и игровые сервисы (Supercell, Chess, Guilded, Game8, Stumble Guys)" ;;
            tools)      printf '%s' "Браузеры, инструменты и безопасность (Brave, DeepL, Avast, Tuta, Web Archive и др.)" ;;
            lifestyle)  printf '%s' "Соцсети, шопинг, финансы и погода (Ikea, Lego, Strava, Aave, Weather и др.)" ;;
            google_sys) printf '%s' "Фоновые сервисы Google/Android (apis/clients/googleapis.com)" ;;
            other)      printf '%s' "Остальное и новые секции upstream (авто-fallback)" ;;
            *)          printf '%s' "${gid}" ;;
        esac
    fi
}

cleanup_domain_index_tmp() {
    if [[ -n "${INDEXED_GEOHIDE_RAW:-}" && -f "${INDEXED_GEOHIDE_RAW}" ]]; then
        rm -f "${INDEXED_GEOHIDE_RAW}" "${INDEXED_GEOHIDE_RAW}.grouped" 2>/dev/null || true
    fi
    INDEXED_GEOHIDE_RAW=""
}

classify_geohide_to_tsv() {
    local src_hosts="$1"
    local out_tsv="$2"
    awk '
        function classify_section(sec,    s) {
            s = tolower(sec)
            gsub(/^[[:space:]]+|[[:space:]]+$/, "", s)
            if (s == "" || s ~ /^geohide\.ru/ || s ~ /^последнее обновление/ || s ~ /^регион серверов/ || s ~ /^эти ip-адреса/ || s ~ /^остальные ip-адреса/ || s ~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/) {
                return ""
            }
            if (s ~ /^работающие ip/ || s ~ /^остальное$/) {
                return "other"
            }
            if (s ~ /(^|[[:space:](])ai([[:space:])]|$)/ || s ~ /(chatgpt|openai|claude|gemini|grok|groq|cursor|elevenlabs|cerebras|genspark|hume|camel|dola|kaleido|manus|monica|opencode|openrouter|reve|trae\.ai|windsurf)/) {
                return "ai"
            }
            if (s ~ /(microsoft|xbox)/) {
                return "microsoft"
            }
            if (s ~ /(37signals|atlassian|autodesk|chaos|clickup|coreweave|framer|jetbrains|linear\.app|make|mongodb|notion|oracle|posthog|slack|sketchup|tableau|tailscale|teamviewer|wix|workos|zerossl)/) {
                return "dev_cloud"
            }
            if (s ~ /(amd|analog|arduino|arrow|broadcom|corsair|cummins|dell|digikey|dyson|elgato|fitbit|intel|makita|microchip|nvidia|xerox)/) {
                return "hardware"
            }
            if (s ~ /(affinity studio|canva|capcut|crunchyroll|deezer|formula 1|imgur|last\.fm|scribd|spotify|twitch)/) {
                return "media"
            }
            if (s ~ /(chess|game8|guilded|stumble guys|supercell)/) {
                return "gaming"
            }
            if (s ~ /(arkoselabs|avast|brave|deepl|fmhy|guidedhacking|qwant|tria\.ge|tuta|web archive)/) {
                return "tools"
            }
            if (s ~ /(aave|badoo|bestbuy|bike24|ikea|lego|modivo|naukri|pump\.fun|strava|truth social|weather\.com|weather underground)/) {
                return "lifestyle"
            }
            return "other"
        }
        BEGIN { cur_grp = "other" }
        {
            sub(/\r$/, "")
            if ($0 ~ /^[[:space:]]*$/) next
            if ($0 ~ /^[[:space:]]*#/) {
                hdr = $0
                sub(/^[[:space:]]*#+[[:space:]]*/, "", hdr)
                g = classify_section(hdr)
                if (g != "") cur_grp = g
                next
            }
            if ($1 ~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/ || $1 ~ /:/) {
                for (i = 2; i <= NF; i++) {
                    if ($i ~ /^#/) break
                    d = tolower($i)
                    sub(/^\*\./, "", d)
                    sub(/^\./, "", d)
                    if (d ~ /^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}$/) {
                        print cur_grp "\t" d
                    }
                }
            } else {
                d = tolower($1)
                sub(/^\*\./, "", d)
                sub(/^\./, "", d)
                if (d ~ /^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}$/) {
                    print cur_grp "\t" d
                }
            }
        }
    ' "${src_hosts}" | sort -u > "${out_tsv}"
}

fetch_and_index_domain_groups() {
    cleanup_domain_index_tmp
    local gid
    for gid in "${DOMAIN_GROUP_IDS[@]}"; do
        DOMAIN_GROUP_COUNTS["${gid}"]=0
    done
    DOMAIN_GROUP_COUNTS["google_sys"]=8

    printf_tr "M_0333"
    INDEXED_GEOHIDE_RAW="$(mktemp /tmp/geohide-index.XXXXXX)"
    local dl_ok=0
    local dl_reason="no curl/wget/python3"

    if command -v curl >/dev/null 2>&1; then
        local http_code
        http_code="$(curl -sSL --retry 2 --connect-timeout 10 --max-time 30 -w '%{http_code}' -o "${INDEXED_GEOHIDE_RAW}" "${GEOHIDE_RAW_URL}" 2>/dev/null || echo "000")"
        if [[ "${http_code}" == "200" && -s "${INDEXED_GEOHIDE_RAW}" ]]; then
            dl_ok=1
        else
            dl_reason="curl HTTP=${http_code}"
        fi
    fi
    if [[ "${dl_ok}" -eq 0 ]] && command -v wget >/dev/null 2>&1; then
        if wget -q --timeout=15 --tries=2 -O "${INDEXED_GEOHIDE_RAW}" "${GEOHIDE_RAW_URL}" 2>/dev/null && [[ -s "${INDEXED_GEOHIDE_RAW}" ]]; then
            dl_ok=1
        else
            dl_reason="wget failed"
        fi
    fi
    if [[ "${dl_ok}" -eq 0 ]] && command -v python3 >/dev/null 2>&1; then
        if python3 -c 'import urllib.request, sys; urllib.request.urlretrieve(sys.argv[1], sys.argv[2])' "${GEOHIDE_RAW_URL}" "${INDEXED_GEOHIDE_RAW}" 2>/dev/null && [[ -s "${INDEXED_GEOHIDE_RAW}" ]]; then
            dl_ok=1
        else
            dl_reason="python3 urllib failed"
        fi
    fi

    if [[ "${dl_ok}" -eq 1 ]]; then
        classify_geohide_to_tsv "${INDEXED_GEOHIDE_RAW}" "${INDEXED_GEOHIDE_RAW}.grouped"
        local g cnt
        while read -r cnt g; do
            [[ -n "${g}" ]] && DOMAIN_GROUP_COUNTS["${g}"]="${cnt}"
        done < <(awk -F'\t' '{print $1}' "${INDEXED_GEOHIDE_RAW}.grouped" | LC_ALL=C sort | uniq -c)
    else
        printf_tr "M_0334" "${dl_reason}"
        : > "${INDEXED_GEOHIDE_RAW}.grouped"
        if [[ -s "${DOMAIN_GROUPS_MAP_FILE}" ]]; then
            local g cnt
            while IFS=$'\t' read -r g cnt; do
                [[ -z "${g}" || "${g}" == \#* ]] && continue
                DOMAIN_GROUP_COUNTS["${g}"]="${cnt}"
            done < "${DOMAIN_GROUPS_MAP_FILE}"
        fi
    fi
}

domain_group_is_selected() {
    local target="$1"
    [[ "${DOMAIN_GROUP_SELECTED[${target}]:-0}" -eq 1 ]]
}

init_domain_group_selection_from_string() {
    local csv="${1:-}"
    local gid
    for gid in "${DOMAIN_GROUP_IDS[@]}"; do
        DOMAIN_GROUP_SELECTED["${gid}"]=0
    done
    if [[ "${csv}" == "ALL" ]]; then
        for gid in "${DOMAIN_GROUP_IDS[@]}"; do
            DOMAIN_GROUP_SELECTED["${gid}"]=1
        done
    elif [[ -n "${csv}" && "${csv}" != "NONE" ]]; then
        local tok
        for tok in ${csv//,/ }; do
            if [[ -n "${DOMAIN_GROUP_SELECTED[${tok}]+x}" ]]; then
                DOMAIN_GROUP_SELECTED["${tok}"]=1
            fi
        done
    fi
}

build_selected_groups_csv() {
    local all_on=1
    local any_on=0
    local out=""
    local gid
    for gid in "${DOMAIN_GROUP_IDS[@]}"; do
        if [[ "${DOMAIN_GROUP_SELECTED[${gid}]:-0}" -eq 1 ]]; then
            any_on=1
            out+="${out:+,}${gid}"
        else
            all_on=0
        fi
    done
    if [[ "${any_on}" -eq 0 ]]; then
        printf 'NONE'
    elif [[ "${all_on}" -eq 1 ]]; then
        printf 'ALL'
    else
        printf '%s' "${out}"
    fi
}

print_domain_groups_menu() {
    printf_tr "M_0335"
    printf_tr "M_0336"
    local i=0
    local gid mark cnt label
    for gid in "${DOMAIN_GROUP_IDS[@]}"; do
        i=$((i + 1))
        mark=" "
        [[ "${DOMAIN_GROUP_SELECTED[${gid}]:-0}" -eq 1 ]] && mark="x"
        cnt="${DOMAIN_GROUP_COUNTS[${gid}]:-0}"
        label="$(domain_group_label "${gid}")"
        printf '  [%s] [%2d] %s (%s)\n' "${mark}" "${i}" "${label}" "${cnt}"
    done
}

prompt_domain_groups_selection() {
    local initial_csv="${1:-}"
    fetch_and_index_domain_groups
    init_domain_group_selection_from_string "${initial_csv}"

    local choice=""
    local gid
    while true; do
        print_domain_groups_menu
        read_tr "M_0337" choice
        choice="${choice^^}"
        choice="${choice//$'\r'/}"

        case "${choice}" in
            A)
                for gid in "${DOMAIN_GROUP_IDS[@]}"; do
                    DOMAIN_GROUP_SELECTED["${gid}"]=1
                done
                break
                ;;
            N)
                for gid in "${DOMAIN_GROUP_IDS[@]}"; do
                    DOMAIN_GROUP_SELECTED["${gid}"]=0
                done
                break
                ;;
            Q)
                printf_tr "M_0340"
                cleanup_domain_index_tmp
                return 1
                ;;
            C)
                local custom_in=""
                while true; do
                    print_domain_groups_menu
                    printf '\n'
                    read_tr "M_0338" custom_in
                    custom_in="${custom_in//$'\r'/}"
                    case "${custom_in^^}" in
                        Q)
                            printf_tr "M_0340"
                            cleanup_domain_index_tmp
                            return 1
                            ;;
                        A)
                            for gid in "${DOMAIN_GROUP_IDS[@]}"; do
                                DOMAIN_GROUP_SELECTED["${gid}"]=1
                            done
                            ;;
                        N)
                            for gid in "${DOMAIN_GROUP_IDS[@]}"; do
                                DOMAIN_GROUP_SELECTED["${gid}"]=0
                            done
                            ;;
                        D)
                            break 2
                            ;;
                        *)
                            local tok idx target_gid
                            for tok in ${custom_in//,/ }; do
                                if [[ "${tok}" =~ ^[0-9]+$ ]] && [[ "${tok}" -ge 1 && "${tok}" -le "${#DOMAIN_GROUP_IDS[@]}" ]]; then
                                    idx=$((tok - 1))
                                    target_gid="${DOMAIN_GROUP_IDS[${idx}]}"
                                    if [[ "${DOMAIN_GROUP_SELECTED[${target_gid}]:-0}" -eq 1 ]]; then
                                        DOMAIN_GROUP_SELECTED["${target_gid}"]=0
                                    else
                                        DOMAIN_GROUP_SELECTED["${target_gid}"]=1
                                    fi
                                fi
                            done
                            ;;
                    esac
                done
                ;;
            *)
                printf_tr "M_0368"
                ;;
        esac
    done

    SELECTED_DOMAIN_GROUPS="$(build_selected_groups_csv)"
    if domain_group_is_selected "google_sys"; then
        EXCLUDE_GOOGLE_SYS="N"
    else
        EXCLUDE_GOOGLE_SYS="y"
    fi

    if domain_group_is_selected "microsoft"; then
        printf_tr "M_0064"
        printf_tr "M_0065"
        printf_tr "M_0066"
        local incl_xbox=""
        read_tr "M_0067" incl_xbox
        if [[ "${incl_xbox:-N}" =~ ^[Yy]$ ]]; then
            INCLUDE_XBOX_IPIFY="y"
        else
            INCLUDE_XBOX_IPIFY="N"
        fi
    else
        INCLUDE_XBOX_IPIFY="N"
    fi

    printf_tr "M_0339" "${SELECTED_DOMAIN_GROUPS}"
    return 0
}

build_selected_baseline_domains_file() {
    local out_file="$1"
    local tmp_base
    tmp_base="$(mktemp /tmp/smartdns-base-doms.XXXXXX)"

    if [[ "${SELECTED_DOMAIN_GROUPS}" != "NONE" && -n "${INDEXED_GEOHIDE_RAW:-}" && -s "${INDEXED_GEOHIDE_RAW}.grouped" ]]; then
        awk -F'\t' -v sel="${SELECTED_DOMAIN_GROUPS}" '
            BEGIN {
                if (sel == "ALL") {
                    all_mode = 1
                } else {
                    n = split(sel, arr, ",")
                    for (i = 1; i <= n; i++) want[arr[i]] = 1
                }
            }
            all_mode || ($1 in want) { print $2 }
        ' "${INDEXED_GEOHIDE_RAW}.grouped" >> "${tmp_base}"
    fi

    if domain_group_is_selected "google_sys"; then
        cat >> "${tmp_base}" <<'GDOMS'
apis.google.com
suggestqueries.google.com
clients6.google.com
clients.google.com
withgoogle.com
o.pki.goog
googleapis.com
generativelanguage.googleapis.com
GDOMS
    fi
    if domain_group_is_selected "ai"; then
        printf 'generativelanguage.googleapis.com\n' >> "${tmp_base}"
    fi
    if domain_group_is_selected "microsoft" && [[ "${INCLUDE_XBOX_IPIFY:-N}" == "y" ]]; then
        cat >> "${tmp_base}" <<'XDOMS'
xboxlive.com
xbox.com
sfx.ms
msgamestudios.com
XDOMS
    fi
    if [[ -s "${CUSTOM_ALLOW_FILE}" ]]; then
        grep -E '^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}$' "${CUSTOM_ALLOW_FILE}" >> "${tmp_base}" || true
    fi
    if [[ -n "${PENDING_CUSTOM_DOMAINS_FILE:-}" && -s "${PENDING_CUSTOM_DOMAINS_FILE}" ]]; then
        cat "${PENDING_CUSTOM_DOMAINS_FILE}" >> "${tmp_base}"
    fi

    sort -u "${tmp_base}" > "${out_file}"
    rm -f "${tmp_base}"
}

prompt_custom_domains_import() {
    local want_custom=""
    read_tr "M_0341" want_custom
    if [[ ! "${want_custom:-N}" =~ ^[Yy]$ ]]; then
        return 0
    fi

    if [[ -z "${PENDING_CUSTOM_DOMAINS_FILE:-}" || ! -f "${PENDING_CUSTOM_DOMAINS_FILE}" ]]; then
        PENDING_CUSTOM_DOMAINS_FILE="$(mktemp /tmp/smartdns-custom-import.XXXXXX)"
        chmod 0600 "${PENDING_CUSTOM_DOMAINS_FILE}"
        PENDING_CUSTOM_DOMAINS_COUNT=0
    fi

    while true; do
        local src_input=""
        read_tr "M_0342" src_input
        src_input="${src_input//$'\r'/}"
        src_input="${src_input#"${src_input%%[![:space:]]*}"}"
        src_input="${src_input%"${src_input##*[![:space:]]}"}"

        if [[ -z "${src_input}" ]]; then
            break
        fi

        local raw_src=""
        local tmp_dl=""
        if [[ "${src_input}" =~ ^https?:// ]]; then
            printf_tr "M_0343" "${src_input}"
            tmp_dl="$(mktemp /tmp/smartdns-custom-dl.XXXXXX)"
            local c_dl_ok=0
            if command -v curl >/dev/null 2>&1; then
                if curl -fsSL --retry 2 --connect-timeout 10 --max-time 30 --max-filesize 10485760 -o "${tmp_dl}" "${src_input}" 2>/dev/null && [[ -s "${tmp_dl}" ]]; then
                    c_dl_ok=1
                fi
            fi
            if [[ "${c_dl_ok}" -eq 0 ]] && command -v wget >/dev/null 2>&1; then
                if wget -q --timeout=15 --tries=2 -O "${tmp_dl}" "${src_input}" 2>/dev/null && [[ -s "${tmp_dl}" ]]; then
                    local dl_sz
                    dl_sz="$(stat -c%s "${tmp_dl}" 2>/dev/null || echo 0)"
                    if [[ "${dl_sz}" -le 10485760 ]]; then c_dl_ok=1; fi
                fi
            fi
            if [[ "${c_dl_ok}" -ne 1 ]]; then
                rm -f "${tmp_dl}"
                printf_err_tr "M_0344" "${src_input}"
                continue
            fi
            raw_src="${tmp_dl}"
        else
            if [[ ! -f "${src_input}" || ! -r "${src_input}" ]]; then
                printf_err_tr "M_0345" "${src_input}"
                continue
            fi
            raw_src="${src_input}"
        fi

        local tmp_parsed tmp_valid_all tmp_valid_uniq tmp_safe_uniq tmp_base tmp_new_uniq
        tmp_parsed="$(mktemp /tmp/smartdns-cparse.XXXXXX)"
        tmp_valid_all="$(mktemp /tmp/smartdns-cvalid.XXXXXX)"
        tmp_valid_uniq="$(mktemp /tmp/smartdns-cuniq.XXXXXX)"
        tmp_safe_uniq="$(mktemp /tmp/smartdns-csafe.XXXXXX)"
        tmp_base="$(mktemp /tmp/smartdns-cbase.XXXXXX)"
        tmp_new_uniq="$(mktemp /tmp/smartdns-cnew.XXXXXX)"

        local invalid_cnt=0
        awk '
            {
                sub(/\r$/, "")
                sub(/#.*$/, "")
                gsub(/^[[:space:]]+|[[:space:]]+$/, "")
                if ($0 == "") next
                n = split($0, f, /[[:space:]]+/)
                start_i = 1
                if (f[1] ~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/ || (f[1] ~ /^[0-9a-fA-F:]+$/ && f[1] ~ /:/)) {
                    start_i = 2
                }
                if (start_i > n) {
                    print "INVALID"
                    next
                }
                for (i = start_i; i <= n; i++) {
                    d = tolower(f[i])
                    sub(/^(domain:|full:)/, "", d)
                    sub(/^\*\./, "", d)
                    sub(/^\./, "", d)
                    sub(/\.$/, "", d)
                    if (d ~ /^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}$/ && length(d) <= 253) {
                        print "OK\t" d
                    } else {
                        print "INVALID"
                    }
                }
            }
        ' "${raw_src}" > "${tmp_parsed}"

        invalid_cnt="$(grep -c '^INVALID$' "${tmp_parsed}" || true)"
        invalid_cnt="${invalid_cnt:-0}"
        awk -F'\t' '$1 == "OK" { print $2 }' "${tmp_parsed}" > "${tmp_valid_all}"
        LC_ALL=C sort -u "${tmp_valid_all}" > "${tmp_valid_uniq}"

        local valid_all_cnt valid_uniq_cnt internal_dups
        valid_all_cnt="$(wc -l < "${tmp_valid_all}" | tr -d ' ')"
        valid_uniq_cnt="$(wc -l < "${tmp_valid_uniq}" | tr -d ' ')"
        internal_dups=$((valid_all_cnt - valid_uniq_cnt))

        # Фильтруем безусловные системные исключения и custom-deny.txt
        awk '
            $0 == "x.com" || $0 ~ /\.x\.com$/ { next }
            $0 == "meta.ai" || $0 ~ /\.meta\.ai$/ { next }
            $0 == "connectivitycheck.gstatic.com" || $0 == "connectivitycheck.android.com" { next }
            $0 ~ /^clients[0-9]*\.google\.com$/ { next }
            $0 == "captive.apple.com" || $0 == "connect.rom.miui.com" { next }
            $0 == "msftconnecttest.com" || $0 ~ /\.msftconnecttest\.com$/ { next }
            $0 == "msftncsi.com" || $0 ~ /\.msftncsi\.com$/ { next }
            { print }
        ' "${tmp_valid_uniq}" > "${tmp_safe_uniq}.1"

        if [[ -s "${CUSTOM_DENY_FILE}" ]]; then
            grep -vFf "${CUSTOM_DENY_FILE}" "${tmp_safe_uniq}.1" | LC_ALL=C sort -u > "${tmp_safe_uniq}" || true
        else
            LC_ALL=C sort -u "${tmp_safe_uniq}.1" > "${tmp_safe_uniq}"
        fi
        rm -f "${tmp_safe_uniq}.1"

        local safe_uniq_cnt blocked_sys_cnt
        safe_uniq_cnt="$(wc -l < "${tmp_safe_uniq}" | tr -d ' ')"
        blocked_sys_cnt=$((valid_uniq_cnt - safe_uniq_cnt))

        # Сравнение с выбранными группами + существующим custom-allow + уже подготовленными доменами
        build_selected_baseline_domains_file "${tmp_base}"
        LC_ALL=C sort -u "${tmp_base}" -o "${tmp_base}"
        LC_ALL=C comm -23 "${tmp_safe_uniq}" "${tmp_base}" > "${tmp_new_uniq}"

        local new_uniq_cnt overlap_cnt
        new_uniq_cnt="$(wc -l < "${tmp_new_uniq}" | tr -d ' ')"
        overlap_cnt=$((safe_uniq_cnt - new_uniq_cnt))

        printf_tr "M_0346"
        printf_tr "M_0347" "${src_input}"
        printf_tr "M_0348" "${valid_uniq_cnt}"
        printf_tr "M_0349" "${internal_dups}"
        printf_tr "M_0350" "${invalid_cnt}"
        printf_tr "M_0351" "${overlap_cnt}"
        printf_tr "M_0352" "${blocked_sys_cnt}"
        printf_tr "M_0353" "${new_uniq_cnt}"
        printf_tr "M_0354"

        if [[ "${new_uniq_cnt}" -eq 0 ]]; then
            printf_tr "M_0355"
        else
            local confirm_add=""
            read_tr "M_0356" confirm_add "${new_uniq_cnt}"
            if [[ "${confirm_add:-Y}" =~ ^[Yy]$ ]]; then
                cat "${tmp_new_uniq}" >> "${PENDING_CUSTOM_DOMAINS_FILE}"
                sort -u "${PENDING_CUSTOM_DOMAINS_FILE}" -o "${PENDING_CUSTOM_DOMAINS_FILE}"
                PENDING_CUSTOM_DOMAINS_COUNT="$(wc -l < "${PENDING_CUSTOM_DOMAINS_FILE}" | tr -d ' ')"
                printf_tr "M_0357" "${PENDING_CUSTOM_DOMAINS_COUNT}"
            fi
        fi

        rm -f "${tmp_parsed}" "${tmp_valid_all}" "${tmp_valid_uniq}" "${tmp_safe_uniq}" "${tmp_base}" "${tmp_new_uniq}"
        if [[ -n "${tmp_dl}" ]]; then rm -f "${tmp_dl}"; fi

        local add_more=""
        read_tr "M_0358" add_more
        if [[ ! "${add_more:-N}" =~ ^[Yy]$ ]]; then
            break
        fi
    done
}

apply_pending_custom_domains() {
    if [[ -z "${PENDING_CUSTOM_DOMAINS_FILE:-}" || ! -s "${PENDING_CUSTOM_DOMAINS_FILE}" ]]; then
        rm -f "${PENDING_CUSTOM_DOMAINS_FILE:-}" 2>/dev/null || true
        PENDING_CUSTOM_DOMAINS_FILE=""
        PENDING_CUSTOM_DOMAINS_COUNT=0
        return 0
    fi

    local added_cnt
    added_cnt="$(wc -l < "${PENDING_CUSTOM_DOMAINS_FILE}" | tr -d ' ')"
    local tmp_merge="${CUSTOM_ALLOW_FILE}.merge.tmp"
    touch "${CUSTOM_ALLOW_FILE}"
    cat "${CUSTOM_ALLOW_FILE}" "${PENDING_CUSTOM_DOMAINS_FILE}" | \
        grep -E '^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}$' | sort -u > "${tmp_merge}" || true
    chown "${DNS_USER}:xray" "${tmp_merge}"
    chmod 0640 "${tmp_merge}"
    mv -f "${tmp_merge}" "${CUSTOM_ALLOW_FILE}"

    local total_cnt
    total_cnt="$(wc -l < "${CUSTOM_ALLOW_FILE}" | tr -d ' ')"
    rm -f "${PENDING_CUSTOM_DOMAINS_FILE}"
    PENDING_CUSTOM_DOMAINS_FILE=""
    PENDING_CUSTOM_DOMAINS_COUNT=0
    log_info_tr "dns.log" "M_0359" "${CUSTOM_ALLOW_FILE}" "${added_cnt}" "${total_cnt}"
}

get_test_proxied_domain() {
    if [[ ! -s "${GEOHIDE_LIST_FILE}" ]]; then
        printf ''
        return 0
    fi
    if grep -qx 'generativelanguage.googleapis.com' "${GEOHIDE_LIST_FILE}" 2>/dev/null; then
        printf 'generativelanguage.googleapis.com'
        return 0
    fi
    grep -E '^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}$' "${GEOHIDE_LIST_FILE}" | sed -n '1p' || true
}

install_domain_update_scripts() {
    log_info_tr "dns.log" "M_0125"

    cat > /usr/local/bin/update-geosite.sh <<'EOF'
#!/usr/bin/env bash
set -Eeuo pipefail
umask 027

exec 9>/run/lock/update-geosite.lock
if ! flock -n 9; then
    exit 0
fi

# shellcheck disable=SC1091
source /var/lib/oxidns-installer/settings
LOG_FILE="/var/log/oxidns-installer/update.log"
TMP_DAT="/var/lib/dns-assets/geosite.dat.download"
FINAL_DAT="/var/lib/dns-assets/geosite.dat"

log() {
    printf '[%s] [GEOSITE] %s\n' "$(date '+%Y-%m-%d %H:%M:%S %z')" "$*" >> "${LOG_FILE}"
}

log "Начало загрузки свежего geosite.dat..."
if ! curl -fsSL --retry 3 --connect-timeout 15 --max-time 120 \
    -o "${TMP_DAT}" "https://github.com/Loyalsoldier/v2ray-rules-dat/releases/latest/download/geosite.dat"; then
    rm -f "${TMP_DAT}"
    log "ОШИБКА: Не удалось скачать geosite.dat. Сохранена предыдущая версия."
    exit 1
fi

FILE_SIZE="$(stat -c%s "${TMP_DAT}" 2>/dev/null || echo 0)"
if [[ "${FILE_SIZE}" -lt 100000 ]]; then
    rm -f "${TMP_DAT}"
    log "ОШИБКА: Размер geosite.dat подозрительно мал (${FILE_SIZE} байт). Отмена обновления."
    exit 1
fi

chown "${DNS_USER}:xray" "${TMP_DAT}"
chmod 0640 "${TMP_DAT}"
mv -f "${TMP_DAT}" "${FINAL_DAT}"
log "Файл geosite.dat успешно обновлён (${FILE_SIZE} байт)."

if [[ "${DNS_ENGINE}" == "oxidns" ]] && systemctl is-active --quiet oxidns; then
    systemctl reload-or-restart oxidns
    log "Выполнена перезагрузка провайдера OxiDNS."
fi
EOF
    chmod 0755 /usr/local/bin/update-geosite.sh

    cat > /usr/local/bin/update-geohide-domains.sh <<'EOF'
#!/usr/bin/env bash
set -Eeuo pipefail
umask 027

exec 9>/run/lock/update-geohide-domains.lock
if ! flock -n 9; then
    echo "Обновление GeoHideDNS уже выполняется." >&2
    exit 0
fi

# shellcheck disable=SC1091
source /var/lib/oxidns-installer/settings
# shellcheck disable=SC1091
source /var/lib/dns-assets/xray-routing-vars.env

LOG_FILE="/var/log/oxidns-installer/update.log"
ASSETS_DIR="/var/lib/dns-assets"
RAW_URL="https://raw.githubusercontent.com/Internet-Helper/GeoHideDNS/refs/heads/main/hosts/hosts"

TMP_DOWNLOAD="${ASSETS_DIR}/hosts.download"
TMP_DOMAINS="${ASSETS_DIR}/geohide-domains.new"
FINAL_DOMAINS="${ASSETS_DIR}/geohide-domains.txt"
AGH_RULES_NEW="${ASSETS_DIR}/ag-smartdns-rules.new"
AGH_RULES_FINAL="${ASSETS_DIR}/ag-smartdns-rules.txt"
XRAY_JSON_NEW="/etc/xray/rules.d/10-smartdns-routing.json.new"
XRAY_JSON_FINAL="/etc/xray/rules.d/10-smartdns-routing.json"
STATS_FILE="/var/lib/oxidns-installer/geohide-stats.env"

log() {
    printf '[%s] [GEOHIDE] %s\n' "$(date '+%Y-%m-%d %H:%M:%S %z')" "$*" >> "${LOG_FILE}"
}

cleanup_tmp() {
    rm -f "${TMP_DOWNLOAD}" "${TMP_DOMAINS}" "${AGH_RULES_NEW}" "${XRAY_JSON_NEW}" "${ASSETS_DIR}/geohide-hosts.txt.new"
}
trap cleanup_tmp EXIT

log "Загрузка исходного списка GeoHideDNS из ${RAW_URL}..."
HTTP_CODE="$(curl -sSL --retry 3 --connect-timeout 15 --max-time 60 -w '%{http_code}' -o "${TMP_DOWNLOAD}" "${RAW_URL}" || echo "000")"
if [[ "${HTTP_CODE}" != "200" || ! -s "${TMP_DOWNLOAD}" ]]; then
    log "ОШИБКА: Код ответа HTTP=${HTTP_CODE} или пустой файл. Рабочая конфигурация не изменена."
    exit 1
fi

SELECTED_GROUPS="${SELECTED_DOMAIN_GROUPS:-ALL}"
GROUPS_MAP_FILE="${ASSETS_DIR}/domain-groups.map"

group_enabled() {
    local target="$1"
    [[ "${SELECTED_GROUPS}" == "ALL" ]] && return 0
    [[ "${SELECTED_GROUPS}" == "NONE" ]] && return 1
    [[ ",${SELECTED_GROUPS}," == *",${target},"* ]]
}

awk '
    function classify_section(sec,    s) {
        s = tolower(sec)
        gsub(/^[[:space:]]+|[[:space:]]+$/, "", s)
        if (s == "" || s ~ /^geohide\.ru/ || s ~ /^последнее обновление/ || s ~ /^регион серверов/ || s ~ /^эти ip-адреса/ || s ~ /^остальные ip-адреса/ || s ~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/) {
            return ""
        }
        if (s ~ /^работающие ip/ || s ~ /^остальное$/) {
            return "other"
        }
        if (s ~ /(^|[[:space:](])ai([[:space:])]|$)/ || s ~ /(chatgpt|openai|claude|gemini|grok|groq|cursor|elevenlabs|cerebras|genspark|hume|camel|dola|kaleido|manus|monica|opencode|openrouter|reve|trae\.ai|windsurf)/) {
            return "ai"
        }
        if (s ~ /(microsoft|xbox)/) {
            return "microsoft"
        }
        if (s ~ /(37signals|atlassian|autodesk|chaos|clickup|coreweave|framer|jetbrains|linear\.app|make|mongodb|notion|oracle|posthog|slack|sketchup|tableau|tailscale|teamviewer|wix|workos|zerossl)/) {
            return "dev_cloud"
        }
        if (s ~ /(amd|analog|arduino|arrow|broadcom|corsair|cummins|dell|digikey|dyson|elgato|fitbit|intel|makita|microchip|nvidia|xerox)/) {
            return "hardware"
        }
        if (s ~ /(affinity studio|canva|capcut|crunchyroll|deezer|formula 1|imgur|last\.fm|scribd|spotify|twitch)/) {
            return "media"
        }
        if (s ~ /(chess|game8|guilded|stumble guys|supercell)/) {
            return "gaming"
        }
        if (s ~ /(arkoselabs|avast|brave|deepl|fmhy|guidedhacking|qwant|tria\.ge|tuta|web archive)/) {
            return "tools"
        }
        if (s ~ /(aave|badoo|bestbuy|bike24|ikea|lego|modivo|naukri|pump\.fun|strava|truth social|weather\.com|weather underground)/) {
            return "lifestyle"
        }
        return "other"
    }
    BEGIN { cur_grp = "other" }
    {
        sub(/\r$/, "")
        if ($0 ~ /^[[:space:]]*$/) next
        if ($0 ~ /^[[:space:]]*#/) {
            hdr = $0
            sub(/^[[:space:]]*#+[[:space:]]*/, "", hdr)
            g = classify_section(hdr)
            if (g != "") cur_grp = g
            next
        }
        if ($1 ~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/ || $1 ~ /:/) {
            for (i = 2; i <= NF; i++) {
                if ($i ~ /^#/) break
                d = tolower($i)
                sub(/^\*\./, "", d)
                sub(/^\./, "", d)
                if (d ~ /^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}$/) {
                    print cur_grp "\t" d
                }
            }
        } else {
            d = tolower($1)
            sub(/^\*\./, "", d)
            sub(/^\./, "", d)
            if (d ~ /^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}$/) {
                print cur_grp "\t" d
            }
        }
    }
' "${TMP_DOWNLOAD}" | sort -u > "${TMP_DOMAINS}.grouped"

RAW_COUNT="$(awk -F'\t' '{print $2}' "${TMP_DOMAINS}.grouped" | sort -u | wc -l | tr -d ' ')"
if [[ "${RAW_COUNT}" -lt 10 ]]; then
    log "ОШИБКА: Слишком мало валидных доменов в загруженном файле (${RAW_COUNT}). Отмена обновления."
    rm -f "${TMP_DOMAINS}.grouped"
    exit 1
fi

{
    printf '# UPDATED_AT=%s\n' "$(date -Is)"
    awk -F'\t' '{print $1}' "${TMP_DOMAINS}.grouped" | sort | uniq -c | awk '{printf "%s\t%s\n", $2, $1}'
    printf 'google_sys\t8\n'
} > "${GROUPS_MAP_FILE}.new"
chown "${DNS_USER}:xray" "${GROUPS_MAP_FILE}.new"
chmod 0640 "${GROUPS_MAP_FILE}.new"
mv -f "${GROUPS_MAP_FILE}.new" "${GROUPS_MAP_FILE}"

: > "${TMP_DOMAINS}.raw"
if [[ "${SELECTED_GROUPS}" != "NONE" ]]; then
    awk -F'\t' -v sel="${SELECTED_GROUPS}" '
        BEGIN {
            if (sel == "ALL") {
                all_mode = 1
            } else {
                n = split(sel, arr, ",")
                for (i = 1; i <= n; i++) want[arr[i]] = 1
            }
        }
        all_mode || ($1 in want) { print $2 }
    ' "${TMP_DOMAINS}.grouped" | sort -u > "${TMP_DOMAINS}.raw"
fi
rm -f "${TMP_DOMAINS}.grouped"

if group_enabled "google_sys" && [[ "${EXCLUDE_GOOGLE_SYS}" == "N" ]]; then
    cat >> "${TMP_DOMAINS}.raw" <<'GDOMS'
apis.google.com
suggestqueries.google.com
clients6.google.com
clients.google.com
withgoogle.com
o.pki.goog
googleapis.com
generativelanguage.googleapis.com
GDOMS
fi

if group_enabled "microsoft" && [[ "${INCLUDE_XBOX_IPIFY}" == "y" ]]; then
    cat >> "${TMP_DOMAINS}.raw" <<'XDOMS'
xboxlive.com
xbox.com
sfx.ms
msgamestudios.com
XDOMS
fi

if [[ -s "${ASSETS_DIR}/custom-allow.txt" ]]; then
    grep -E '^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}$' "${ASSETS_DIR}/custom-allow.txt" >> "${TMP_DOMAINS}.raw" || true
fi

KEEP_GENLANG="0"
if group_enabled "ai" || { group_enabled "google_sys" && [[ "${EXCLUDE_GOOGLE_SYS}" == "N" ]]; }; then
    KEEP_GENLANG="1"
fi

awk -v excl_google="${EXCLUDE_GOOGLE_SYS}" -v incl_xbox="${INCLUDE_XBOX_IPIFY}" -v keep_gen="${KEEP_GENLANG}" '
    $0 == "generativelanguage.googleapis.com" { if (keep_gen == "1") print; next }

    # Unconditional exclusions (x.com, meta.ai + Wi-Fi Captive Portal detection domains)
    $0 == "x.com" || $0 ~ /\.x\.com$/ { next }
    $0 == "meta.ai" || $0 ~ /\.meta\.ai$/ { next }
    $0 == "connectivitycheck.gstatic.com" || $0 == "connectivitycheck.android.com" { next }
    $0 ~ /^clients[0-9]*\.google\.com$/ { next }
    $0 == "captive.apple.com" || $0 == "connect.rom.miui.com" { next }
    $0 == "msftconnecttest.com" || $0 ~ /\.msftconnecttest\.com$/ { next }
    $0 == "msftncsi.com" || $0 ~ /\.msftncsi\.com$/ { next }

    excl_google == "y" && ( \
        $0 == "apis.google.com" || \
        $0 == "suggestqueries.google.com" || \
        $0 == "o.pki.goog" || \
        $0 == "clients6.google.com" || $0 ~ /\.clients6\.google\.com$/ || \
        $0 == "clients.google.com" || $0 ~ /\.clients\.google\.com$/ || \
        $0 == "withgoogle.com" || $0 ~ /\.withgoogle\.com$/ || \
        $0 == "googleapis.com" || $0 ~ /\.googleapis\.com$/ \
    ) { next }

    incl_xbox == "N" && ( \
        $0 == "xboxlive.com" || $0 ~ /\.xboxlive\.com$/ || \
        $0 == "xbox.com" || $0 ~ /\.xbox\.com$/ \
    ) { next }

    { print }
' "${TMP_DOMAINS}.raw" > "${TMP_DOMAINS}.filtered"

if [[ "${KEEP_GENLANG}" == "1" ]]; then
    printf 'generativelanguage.googleapis.com\n' >> "${TMP_DOMAINS}.filtered"
fi

if [[ -s "${ASSETS_DIR}/custom-deny.txt" ]]; then
    awk '
        NR == FNR {
            sub(/\r$/, "")
            sub(/#.*$/, "")
            gsub(/^[[:space:]]+|[[:space:]]+$/, "")
            d = tolower($0)
            sub(/^\*\./, "", d)
            sub(/^\./, "", d)
            if (d != "" && d ~ /^[a-z0-9.-]+$/ && index(d, ".") > 0) {
                deny[d] = 1
            }
            next
        }
        {
            cur = tolower($0)
            blocked = 0
            if (cur in deny) {
                blocked = 1
            } else {
                pos = index(cur, ".")
                while (pos > 0) {
                    parent = substr(cur, pos + 1)
                    if (parent in deny) {
                        blocked = 1
                        break
                    }
                    rel = index(parent, ".")
                    pos = (rel > 0) ? (pos + rel) : 0
                }
            }
            if (!blocked) print $0
        }
    ' "${ASSETS_DIR}/custom-deny.txt" "${TMP_DOMAINS}.filtered" | sort -u > "${TMP_DOMAINS}"
else
    sort -u "${TMP_DOMAINS}.filtered" > "${TMP_DOMAINS}"
fi
rm -f "${TMP_DOMAINS}.raw" "${TMP_DOMAINS}.filtered"

FINAL_COUNT="$(wc -l < "${TMP_DOMAINS}" | tr -d ' ')"
if [[ "${SELECTED_GROUPS}" != "NONE" && "${FINAL_COUNT}" -lt 1 ]]; then
    log "ОШИБКА: Итоговый список доменов пуст при активных группах (${SELECTED_GROUPS})."
    exit 1
fi

jq -Rn --arg root_dom "${ROOT_DOMAIN}" --arg dot_dom "${DOT_HOST}" \
       --arg srv_ip4 "${SERVER_IPV4}" --arg srv_ip6 "${SERVER_IPV6:-::1}" '
  [inputs | select(length > 0) | "domain:" + .] as $allowed |
  {
    "routing": {
      "domainStrategy": "AsIs",
      "rules": (
        [
          {
            "type": "field",
            "inboundTag": ["dot-in"],
            "domain": ["full:" + $dot_dom],
            "outboundTag": "dot-backend"
          },
          {
            "type": "field",
            "inboundTag": ["dot-in"],
            "port": "0-65535",
            "outboundTag": "block"
          },
          {
            "type": "field",
            "inboundTag": ["https-in"],
            "domain": [
              "full:" + $root_dom,
              "full:www." + $root_dom,
              "full:" + $dot_dom
            ],
            "outboundTag": "nginx-local"
          }
        ]
        + (if ($allowed | length) > 0 then [
          {
            "type": "field",
            "inboundTag": ["https-in"],
            "domain": $allowed,
            "outboundTag": "direct-v4"
          }
        ] else [] end)
        + [
          {
            "type": "field",
            "inboundTag": ["https-in"],
            "ip": (
              [
                $srv_ip4,
                "127.0.0.0/8",
                "10.0.0.0/8",
                "172.16.0.0/12",
                "192.168.0.0/16",
                "100.64.0.0/10",
                "169.254.0.0/16",
                "::1/128",
                "fc00::/7",
                "fe80::/10"
              ] + (if ($srv_ip6 != "" and $srv_ip6 != "::1") then [$srv_ip6] else [] end)
            ),
            "outboundTag": "block"
          },
          {
            "type": "field",
            "inboundTag": ["https-in"],
            "port": "0-65535",
            "outboundTag": "nginx-local"
          }
        ]
      )
    }
  }
' < "${TMP_DOMAINS}" > "${XRAY_JSON_NEW}"

TEST_DIR="$(mktemp -d /tmp/xray-validate.XXXXXX)"
cp -a /etc/xray/conf.d/00-base.json "${TEST_DIR}/00-base.json"
cp -a "${XRAY_JSON_NEW}" "${TEST_DIR}/10-smartdns-routing.json"
chmod -R 0755 "${TEST_DIR}"

if ! /usr/local/bin/xray run -test -confdir "${TEST_DIR}" >> "${LOG_FILE}" 2>&1; then
    rm -rf "${TEST_DIR}"
    log "КРИТИЧЕСКАЯ ОШИБКА: Сгенерированный 10-smartdns-routing.json не прошёл проверку xray run -test! Отказ от применения."
    exit 1
fi
rm -rf "${TEST_DIR}"

awk -v ip="${SERVER_IPV4}" 'NF > 0 {print "domain:" $1, ip}' "${TMP_DOMAINS}" > "${ASSETS_DIR}/geohide-hosts.txt.new"
chown "${DNS_USER}:xray" "${ASSETS_DIR}/geohide-hosts.txt.new"
chmod 0640 "${ASSETS_DIR}/geohide-hosts.txt.new"
mv -f "${ASSETS_DIR}/geohide-hosts.txt.new" "${ASSETS_DIR}/geohide-hosts.txt"

awk -v ip="${SERVER_IPV4}" 'NF > 0 {
    printf "||%s^$dnstype=A,dnsrewrite=NOERROR;A;%s\n", $0, ip
    printf "||%s^$dnstype=AAAA,dnsrewrite=NOERROR\n", $0
    printf "||%s^$dnstype=HTTPS|SVCB,dnsrewrite=NOERROR\n", $0
}' "${TMP_DOMAINS}" > "${AGH_RULES_NEW}"
chown "${DNS_USER}:xray" "${AGH_RULES_NEW}"
chmod 0640 "${AGH_RULES_NEW}"
mv -f "${AGH_RULES_NEW}" "${AGH_RULES_FINAL}"

chown "${DNS_USER}:xray" "${TMP_DOMAINS}" "${XRAY_JSON_NEW}"
chmod 0640 "${TMP_DOMAINS}" "${XRAY_JSON_NEW}"
mv -f "${TMP_DOMAINS}" "${FINAL_DOMAINS}"
mv -f "${XRAY_JSON_NEW}" "${XRAY_JSON_FINAL}"
ln -sf "${XRAY_JSON_FINAL}" /etc/xray/conf.d/10-smartdns-routing.json

cat > "${STATS_FILE}.tmp" <<STATS
LAST_UPDATE="$(date -Is)"
RAW_DOMAIN_COUNT="${RAW_COUNT}"
FINAL_DOMAIN_COUNT="${FINAL_COUNT}"
XRAY_RULES_STATUS="VERIFIED_OK"
STATS
mv -f "${STATS_FILE}.tmp" "${STATS_FILE}"

if systemctl is-active --quiet "${DNS_ENGINE}"; then
    systemctl reload-or-restart "${DNS_ENGINE}" || true
fi

log "Обновление успешно завершено: исходных=${RAW_COUNT}, итоговых=${FINAL_COUNT}."
EOF
    chmod 0755 /usr/local/bin/update-geohide-domains.sh
}

render_dns_domain_lists_from_cache() {
    if [[ ! -f "${GEOHIDE_LIST_FILE}" ]] || { [[ ! -s "${GEOHIDE_LIST_FILE}" ]] && [[ "${SELECTED_DOMAIN_GROUPS:-ALL}" != "NONE" ]]; }; then
        /usr/local/bin/update-geohide-domains.sh
        return 0
    fi

    awk -v ip="${SERVER_IPV4}" 'NF > 0 {print "domain:" $1, ip}' "${GEOHIDE_LIST_FILE}" > "${GEOHIDE_HOSTS_FILE}.new"
    chown "${DNS_USER}:xray" "${GEOHIDE_HOSTS_FILE}.new"
    chmod 0640 "${GEOHIDE_HOSTS_FILE}.new"
    mv -f "${GEOHIDE_HOSTS_FILE}.new" "${GEOHIDE_HOSTS_FILE}"

    awk -v ip="${SERVER_IPV4}" 'NF > 0 {
        printf "||%s^$dnstype=A,dnsrewrite=NOERROR;A;%s\n", $0, ip
        printf "||%s^$dnstype=AAAA,dnsrewrite=NOERROR\n", $0
        printf "||%s^$dnstype=HTTPS|SVCB,dnsrewrite=NOERROR\n", $0
    }' "${GEOHIDE_LIST_FILE}" > "${AGH_RULES_FILE}.new"
    chown "${DNS_USER}:xray" "${AGH_RULES_FILE}.new"
    chmod 0640 "${AGH_RULES_FILE}.new"
    mv -f "${AGH_RULES_FILE}.new" "${AGH_RULES_FILE}"
}

run_manage_domain_groups() {
    detect_environment
    if [[ ! -f "${SETTINGS_FILE}" || ! -f "${SECRETS_FILE}" ]]; then
        printf_err_tr "M_0212"
        exit 1
    fi
    # shellcheck disable=SC1090
    source "${SETTINGS_FILE}"
    # shellcheck disable=SC1090
    source "${SECRETS_FILE}"

    local current_groups="${SELECTED_DOMAIN_GROUPS:-ALL}"
    local current_custom_cnt=0
    if [[ -s "${CUSTOM_ALLOW_FILE}" ]]; then
        current_custom_cnt="$(wc -l < "${CUSTOM_ALLOW_FILE}" | tr -d ' ')"
    fi

    printf_tr "M_0362" "${current_groups}"
    printf_tr "M_0363" "${current_custom_cnt}"

    if ! prompt_domain_groups_selection "${current_groups}"; then
        return 0
    fi
    prompt_custom_domains_import
    cleanup_domain_index_tmp

    local confirm_apply=""
    read_tr "M_0364" confirm_apply "${SELECTED_DOMAIN_GROUPS}"
    if [[ ! "${confirm_apply:-N}" =~ ^[Yy]$ ]]; then
        rm -f "${PENDING_CUSTOM_DOMAINS_FILE:-}" 2>/dev/null || true
        printf_tr "M_0225"
        return 0
    fi

    create_system_backup
    TRANSACTION_ACTIVE=1

    apply_pending_custom_domains
    save_persistent_settings
    install_domain_update_scripts
    /usr/local/bin/update-geohide-domains.sh

    systemctl restart "${DNS_ENGINE}" xray
    wait_for_dns_backend_ready "${DNS_ENGINE}" || true
    verify_dns_backend_isolated
    record_full_install_manifest

    TRANSACTION_ACTIVE=0
    log_info_tr "dns.log" "M_0365" "${SELECTED_DOMAIN_GROUPS}"
}
