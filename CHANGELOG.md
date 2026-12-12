# Changelog

Все значимые изменения проекта **Unified SmartDNS + Transparent SNI Proxy Installer** документируются в этом файле.
Формат основан на [Keep a Changelog](https://keepachangelog.com/ru/1.1.0/).

---

## [v5.0.0-stealth] — 2026-12-12 (dev/v5.0.0-stealth)

### Architecture & Modular GitHub Loader
- **Modular refactoring:** split the 17,000-line monolith into a thin verified bootstrap master (`install.sh`), 9 core libraries (`core/*.sh`), and 13 on-demand functional modules (`modules/*.sh`), while keeping `smartdns-installer.sh` as a backwards-compatible wrapper.
- **On-demand loading & SHA-256 integrity:** embedded `_SMARTDNS_MANIFEST_SHA256` and acyclic `_SMARTDNS_MODULE_DEPS` graph in `install.sh`; unused modules (`telegram`, `nspawn`, `init_server`, `adguardhome`, `uninstall`) are not downloaded until requested.
- **Supply-chain & bootstrap hardening:** blocked `curl | bash` pipe execution, pinned repository (`EvgenyElizarenko/smartdns-installer`), enforced HTTPS/TLS 1.2+, atomic `mktemp` staging, CRLF/HTML/`bash -n`/API-version/SHA-256 verification, and added `scripts/sync-manifest.sh --check` as a mandatory CI gate.

### Web Server Migration: Nginx -> Official Caddy (>= 2.7.0) & Native DoT
- **Official Caddy (>= 2.7.0):** replaced Nginx with official Caddy from the stable Cloudsmith APT repository (rejecting legacy Debian/Ubuntu 2.6.2 packages) with native `proxy_protocol` on `127.0.0.1:9444`, `auto_https off`, 5 security headers, and `format filter` JSON logging that strips `request>uri` so `DOH_PATH` is never written to disk.
- **Native DoT (Variant A):** moved internal DoT TLS termination (`127.0.0.1:8853`) to native DoT listeners in OxiDNS and AdGuardHome (via `ssl-smartdns` group; `xray` remains excluded from TLS keys), preserving Xray `dot-in` SNI filtering and `dot-ipset-watcher.sh`.
- **JSON `doh-ipset-watcher.sh`:** migrated DoH and `/auth/` IP authorization to a single long-lived `tail -n 0 -F | jq -r --unbuffered` pipeline with immediate `web_auth` authorization for both `smartdns_clients` and `dot_clients`.
- **Transactional migration & bidirectional rollback:** `run_update()` safely migrates live `v4.0.x` Nginx servers to Caddy (validating `Caddyfile` and Xray before stopping Nginx, preserving all secrets and Telegram Bot config) and `perform_rollback()` supports restoring both Caddy and legacy Nginx snapshots.

---

## [4.0.2-stealth] — 2026-11-22

### Безопасность, откат и CI
- **Транзакционный откат и права:** `TRANSACTION_ACTIVE=1` перенесён до `setup_users_and_dirs()` в `run_install()`; удалены глобальные `chmod 0755 / /etc /var ...` из `setup_users_and_dirs()` и `perform_rollback()`; в `perform_rollback()` добавлена проверка `checksums.sha256`, точечное восстановление только управляемых путей и фиксация ошибок `ipset`/`iptables-restore`.
- **Обязательный SHA-256 и пиннинг `acme.sh`:** `acme.sh` закреплён на теге `3.1.6` с обязательной проверкой `ACME_SH_SHA256`; в `install_oxidns_binary()` исключена тихая установка непроверенного релиза (обязательная сверка `OXIDNS_DEFAULT_SHA256` или checksum-ассета).
- **Безопасный временный файл в `--test`:** фиксированный `/tmp/bad-routing.json` заменён на `mktemp -d /run/smartdns-test.XXXXXX` (`chmod 0700`).
- **CI и тестирование:** `tests/test_nspawn_second_ip.py` нацелен на актуальный `smartdns-installer.sh`, добавлен `tests/test_v402_hardening.py`, а все 5 наборов Python-тестов и `ShellCheck` подключены в `.github/workflows/shellcheck.yml` и `.github/workflows/release.yml`.
- **Документация и метаданные:** синхронизированы `# Version:` и docstring Telegram-бота (`4.0.2-stealth`), а инструкции скачивания в `README.md` / `README_EN.md` переведены на проверку через `releases/latest/download/SHA256SUMS.txt`.

## [4.0.1-stealth] — 2026-11-22

### Исправлено и усилено (аудит стека)
- **Фильтрация доменов (`custom-deny.txt`):** небезопасный `grep -vFf` в `update-geohide-domains.sh` заменён на точный `awk`-фильтр по домену и поддоменам (игнорирует пустые строки и комментарии `#`, исключает ложные совпадения по подстроке вроде `x.com` -> `netflix.com`).
- **Xray-core (`00-base.json`):** `domainStrategy` перенесён из устаревшего `freedom.settings` в `streamSettings.sockopt.domainStrategy` (устранён warning в Xray 26.11+); `loglevel` снижен с `info` до `warning` для предотвращения роста `error.log`; включён `proxyProtocol: 1` для outbound `dot-backend`.
- **Nginx (`configure_nginx`):** включён `proxy_protocol` и `set_real_ip_from 127.0.0.1` для DoT (`127.0.0.1:8853`) для записи реальных IP клиентов в `dot-auth.log`; восстановлены все 5 security-заголовков (`HSTS`, `CSP`, `X-Frame-Options`, `X-Content-Type-Options`, `Referrer-Policy`) на `/auth/<DOH_PATH>`; добавлен `upstream doh_backend` с `keepalive 16` и префиксный regex в `$doh_verified`.
- **Ротация логов (`logrotate`):** добавлена автоматическая генерация `/etc/logrotate.d/smartdns-stealth` (`copytruncate`, `maxsize 10M`, сжатие) для логов Xray, Nginx auth, установщика и Telegram-бота с учётом манифеста и очистки при `--uninstall`.
- **Watchers (`doh-ipset-watcher` / `dot-ipset-watcher`):** устранена гонка записи `ipset-whitelist.save.tmp` через `flock` и per-PID временные файлы; расширена фильтрация частных/служебных сетей (`172.16.0.0/12`, CGNAT `100.64.0.0/10`, полный IPv6 ULA `fc00::/7` и multicast).
- **Целостность бинарников:** добавлена обязательная сверка SHA-256 при установке `AdGuardHome` по официальному `checksums.txt` и автоматическая проверка контрольных сумм для `OxiDNS` (при наличии checksum-ассета в релизе).
- **Регрессионные тесты:** добавлен набор `tests/test_v401_audit_fixes.py`.

## [4.0.0-stealth] — 2026-11-21

### Changed
- **Единое постоянное имя файла (`smartdns-installer.sh`):** начиная с релиза `v4.0.0-stealth` основной файл установщика в корне репозитория и в ассетах GitHub Releases имеет постоянное имя `smartdns-installer.sh` (версия фиксируется внутри скрипта `INSTALLER_VERSION="4.0.0-stealth"`, в Git-тегах и релизах GitHub); стабильный релиз `smartdns-installer-v3.1.0-stealth.sh` перенесён в `old/` без изменений.

### Added
- **Опциональный Telegram-бот управления SmartDNS (Python 3 stdlib, 0 `pip`-зависимостей):**
  - двухслойная изолированная архитектура: непривилегированный демон `smartdns-tg-bot.service` (`User=smartdns-tgbot`, `NoNewPrivileges=true`, исходящий HTTPS long polling без открытых входящих портов) и on-demand backend `smartdns-tg-ctl.socket` / `smartdns-tg-ctl@.service` (`/run/smartdns-tg-ctl/ctl.sock`, `0660`, проверка `SO_PEERCRED`, строгий allowlist типизированных JSON-действий без `eval` и `shell=True`);
  - **строгая авторизация Owner-Only:** доступ разрешён исключительно создателю бота (`primary_admin_id`) в приватном чате на уровне обоих слоёв (`bot.py` и `ctl.py`); любые сторонние пользователи получают отказ в авторизации, а групповые чаты блокируются;
  - **безопасное хранение токена:** скрытый ввод (`read -r -s`), хранение в `/etc/smartdns-tgbot/token.env` (`0600`, `smartdns-tgbot`), отсутствие токена в `argv`/переменных окружения/бэкапах и автоматическое маскирование во всех логах (`bot.log`, `audit.log`, `redact_secrets()`);
  - **управление проксируемыми доменами (единый конвейер):** добавление одного домена, массовое добавление текстовым списком (перенос строки, `,`, `;`, комментарии `#`), загрузка `.txt`-файлов (проверка расширения, размера до 256 КБ, UTF-8/BOM, защита от бинарных/архивов и path traversal, гарантированная очистка временных файлов), предварительный отчёт с пагинацией, одноразовое подтверждение с TTL и защитой от двойного клика, транзакционное применение через `custom-allow.txt` + `update-geohide-domains.sh` с автооткатом при ошибке;
  - **расширенное управление доменами, whitelist, службами и ботом:** поиск, удаление/массовое удаление из `custom-allow.txt`, экспорт/бэкап, история изменений, проверка DNS (`dig @127.0.0.1 -p 5353`) и SSRF-безопасная проверка маршрутизации Xray; просмотр, одиночное/массовое добавление и удаление IPv4/IPv6 в `ipset`, поиск, экспорт и история whitelist; фактические ссылки DoT/DoH/Web-Auth без утечки секретов; статус служб, CPU/RAM/диска и срока TLS-сертификата; перезапуск служб строго по allowlist, просмотр логов со скраббингом секретов, неразрушающая диагностика, включение/отключение модулей и журнал аудита `audit.log`;
  - **интеграция в меню `[0–19]` и CLI:** новый опциональный пункт `[19]` с подменю управления ботом и 8 флагов CLI (`--install-telegram-bot`, `--telegram-bot-config`, `--telegram-bot-check`, `--telegram-bot-status`, `--telegram-bot-start`, `--telegram-bot-stop`, `--telegram-bot-restart`, `--telegram-bot-remove`) с полной поддержкой `--target [auto|host|container]` и чистым удалением бота без затрагивания SmartDNS;
  - **автотесты и CI:** добавлен комплексный набор `tests/test_telegram_bot.py` (функциональные проверки, безопасность, AST-аудит, изоляция, откат и контроль неизменности `v3.1.0-stealth`), добавлен workflow автопубликации релизов `.github/workflows/release.yml` (`Latest`).

### Preserved
- Архитектура `v3.1.0-stealth` (выделенный сервер, изолированный контейнер `systemd-nspawn` на 2-м IP, `Provider Hostname Profile`, дизайн `/auth/`, `Initial Server Setup` и автопродление Cloudflare `v3.0`) сохранена полностью без изменений.

## [3.1.0-stealth] — 2026-11-21

### Added
- **Два режима установки в интерактивном меню (`[0–18]`):**
  - `[ 2]` **Установка SmartDNS + SNI Proxy на выделенный сервер (`--install`)** — штатный режим без `systemd-nspawn` с полным сохранением архитектуры `v3.0`/`v3.0.1`.
  - `[ 3]` **Установка SmartDNS + SNI Proxy на сервер с 2мя IP (`--install-on-second-IP`)** — полностью изолированное развёртывание в контейнер `systemd-nspawn` (`smartdns-v3.1.0`, rootfs `/var/lib/machines/smartdns-v3.1.0`) на второй публичный IPv4/IPv6 с автозапуском через `machines.target`.
- **Read-only предварительный аудит (`--preflight-second-IP`, пункт `[ 7]`):** проверка ОС/ядра/`cgroups`/namespaces, наличия `systemd-nspawn`/`debootstrap` (без автоустановки до подтверждения), глобальных IPv4/IPv6 (с исключением виртуальных интерфейсов `docker*`, `amn*`, `wg*`), портов `80`/`443`/`853` (включая wildcard `0.0.0.0` и `[::]`), активных служб хоста, firewall (`UFW`/`iptables`/`nftables`) и чужих контейнеров с итогом `INSTALLATION READY` / `INSTALLATION READY WITH WARNINGS` / `INSTALLATION BLOCKED`.
- **Изолированная сеть и неразрушающий firewall хоста (`/usr/local/bin/smartdns-nspawn-host-net.sh`):** выделенная `veth`-пара (`sdns-h0` <-> `host0`, транзит `10.203.110.0/30` + опц. `fd53:5300:310::/126`), автономный юнит `smartdns-container-net.service` на базе `iproute2` (совместимый с Debian 12/13 и Ubuntu 22.04/24.04 без `systemd-networkd`), точечный DNAT/SNAT `SMARTDNS_NSPAWN_*` строго для IP #2 (поддержка `iptables`/`UFW` и чистого `nftables` без сброса правил хоста) с сохранением исходного IP клиента для `ipset` и блокировкой доступа контейнера к IP #1 и хосту.
- **Разделённое обслуживание Host / Container (`--target [auto|host|container]`):** маршрутизация `--status`, `--test`, `--update`, `--domain-groups`, `--switch-engine`, `--whitelist-*`, `--sync-ip`, `--change-domain`, `--regenerate-cover`, `--backup`, `--rollback`, `--uninstall`, идемпотентный повторный запуск и точечное удаление только контейнера и правил `SMARTDNS_NSPAWN_*`.
- **Дизайн страницы быстрой веб-авторизации (`/auth/<DOH_PATH>`):** динамическая синхронизация с брендом, инициалами, городом и стилями процедурного Cover Site через `/etc/nginx/smartdns-web-auth.conf` (включая обновление при `--regenerate-cover` и миграцию при `--update`).
- **Автотесты:** добавлен набор `tests/test_nspawn_second_ip.py` (24 проверки меню `[0–18]`, CLI, матрицы конфликтов, сетевого скрипта, синхронизации `/auth/`, фильтра `amn*` и пустого `--second-ip`).

### Fixed
- Устранено сообщение `tr: write error: Broken pipe` при генерации `DOT_HOST` и `DOH_PATH` в окружении `systemd-run`.
- Исправлена загрузка `SECRETS_FILE` в `--regenerate-cover` и `configure_nginx()` при обновлении конфигурации Nginx.
- Скрыт хостовой блок `Initial Server Setup` / `Reboot lock` и скорректирована подпись firewall в итоговом отчёте при установке внутри контейнера (`CONTAINER_MODE=1`); убраны остаточные упоминания `Studio Nord` из шаблона `/auth/` и заголовка отчёта.
- Исключены виртуальные интерфейсы AmneziaVPN (`amn*`) из списка IP-кандидатов и добавлено отклонение пустого `--second-ip ""`.

### Preserved
- Режим выделенного сервера (`--install`), профиль `Provider Hostname` (`v3.0.1-stealth`) и исправленный в `v3.0-stealth` механизм автопродления Cloudflare (`acme.sh` + `smartdns-cert-renew.timer` + `smartdns-cert-deploy.sh`) сохранены полностью без изменений.

## [3.0.1-stealth] — 2026-11-21

### Added
- **Provider Hostname Profile (`--profile hostname`, без Cloudflare):** интегрирован альтернативный профиль установки по Pull Request #1 (`53631fb`, `ec1e4af`) для внешнего DNS-провайдера и существующего сертификата Certbot (HTTP-01) с поддержкой всех возможностей `v3.0` (`Initial Server Setup`, `SSH Hardening`, `Reboot Lock`, 10 групп доменов, `Initial Backup`, выборочный `--uninstall`).
- **Read-only проверка (`--hostname-check`):** 16-пунктовая проверка публичных DNS `A`/`AAAA` (`1.1.1.1`, `8.8.8.8`), существующего сертификата Certbot (срок, совпадение ключей, цепочка доверия, права), `webroot` и `renewal/*.conf`, занятых портов и конфликтующих служб без изменения системы.
- **Изолированный контур HTTP-01 и Certbot renewal:** маршрут `/.well-known/acme-challenge/` в Nginx (только для `hostname`-профиля), отдельный валидатор `/usr/local/bin/verify-hostname-tls-keys.sh` и lineage-специфичный deploy-хук `/etc/letsencrypt/renewal-hooks/deploy/smartdns-hostname.sh` (`smartdns-hostname-cert-deploy.sh`) с проверкой `TLS_MODE`, `RENEWED_LINEAGE`, `nginx -t`, `systemctl reload nginx` и автооткатом при сбое.
- **Автотесты и документация:** адаптирован и расширен набор `tests/test_hostname_profile.py` (регрессия неизменности функций Cloudflare renewal и защита от path traversal `..`), добавлен [HOSTNAME_SETUP.md](HOSTNAME_SETUP.md), обновлены `README.md` и `README_EN.md`.

### Security & Compatibility
- Усилена валидация путей (`validate_safe_abs_path` — запрет `..`, системных корней и метасимволов) и добавлен строгий pure-Bash валидатор IPv6 (`validate_strict_ipv6`).
- Для `Provider Hostname Profile` по умолчанию включена авторизация IP для DoT (`DOT_WHITELIST_ENABLED="true"`, режим `shared`) и блокировка установки поверх занятых портов или активных служб.
- **Cloudflare Profile & Renewal (`v3.0-stealth`):** существующий профиль Cloudflare DNS-01 и исправленный в `v3.0-stealth` механизм автопродления (`acme.sh`, `smartdns-cert-renew.timer`, `smartdns-cert-deploy.sh`, `verify-tls-keys.sh`) сохранены полностью без изменений.

## [v2.10.0-stealth] — 2026-11-15

### Новые возможности (Added)
* **Двуязычный интерфейс командной строки (`RU / EN`):** добавлен интерактивный выбор языка при запуске (`1) Русский`, `2) English`) с централизованным словарём сообщений (`MSG_RU` / `MSG_EN`, 274 ключа) и поддержкой переменной окружения `SCRIPT_LANG` для неинтерактивного запуска (`cron` / `systemd` / `EOF`).
* **Горячее переключение DNS-движков (`--switch-engine`):** добавлена транзакционная смена активного DNS-движка между **OxiDNS** (Rust) и **AdGuardHome** (Go) на работающем сервере с сохранением TLS-сертификатов, секретного пути `DOH_PATH` и правил firewall.
* **Быстрая смена основного домена (`--change-domain`):** добавлен мастер замены `ROOT_DOMAIN` с автоматической синхронизацией A/AAAA-записей в Cloudflare, перевыпуском wildcard-сертификата Let's Encrypt и сохранением префикса `DOT_HOST` и пути `DOH_PATH`.
* **Автоматическая синхронизация IP сервера (`--sync-ip`):** добавлено определение нового публичного IPv4/IPv6 после миграции или смены IP на VPS с обновлением конфигов, цепочек `iptables`/`ip6tables` и DNS-записей Cloudflare.
* **Процедурный уникальный Cover Site (`--regenerate-cover`):** реализована генерация индивидуального статического сайта-заглушки (HTML5 + CSS3) без технических маркеров и утечек IP сервера.
* **Гибкое управление белым списком DoT (`--whitelist-*`):** добавлены команды `--whitelist-status`, `--whitelist-toggle`, `--whitelist-mode [shared|separate]`, `--whitelist-add`, `--whitelist-remove` и `--whitelist-flush` с TTL 24 часа (`86400s`).
* **Расширенный комплекс самодиагностики (`--test`):** добавлено 25 функциональных и негативных автотестов (проверка DoH RFC 8484, DoT SNI, `NODATA` для `AAAA` и `HTTPS/TYPE65`, блокировка невалидных JSON в Xray и защита внутренних портов).
* **Документация и инфраструктура репозитория:** добавлена полная английская документация (`README_EN.md`), раздел устранения неполадок (проверка ТСПУ/DPI, DoH/DoT и утечек IPv6), CI-проверка `ShellCheck`, шаблоны Issue/PR, `SECURITY.md`, `SUPPORT.md` и `CONTRIBUTING.md`.

### Исправления ошибок (Fixed)
* Устранено расхождение версии в заголовке скрипта (`# Version: 2.10.0-stealth` синхронизировано с `INSTALLER_VERSION="2.10.0-stealth"`).
* Исправлены предупреждения статического анализатора `ShellCheck` (`SC2155`) путём разделения объявления локальных переменных и присваивания результатов подстановки команд.
* Исправлена обработка закрытого потока ввода (`EOF` / `</dev/null`) при старте скрипта в режиме `set -e`, исключающая зависание при вызове из планировщиков задач.

### Изменения безопасности (Security)
* Все рабочие службы (`xray`, `oxidns`, `adguardhome`, `nginx`) переведены на запуск от выделенных непривилегированных системных учётных записей с минимальными правами (`NoNewPrivileges`, `ProtectSystem`).
* Добавлена обязательная проверка контрольных сумм `SHA-256` для загружаемых релизов `Xray-core`, `OxiDNS` и `AdGuardHome`.
* Закрыт внешний доступ ко всем внутренним портам (`5353`, `8053`, `8444`, `8853`, `9443`, `9444`); доступ к веб-панели AdGuardHome ограничен исключительно интерфейсом `127.0.0.1:8053` (через SSH-туннель).
* Запрещено добавление широких CIDR-подсетей через `--whitelist-add` (разрешены только одиночные IPv4/IPv6-адреса с автоматическим истечением TTL 86400 сек).

### Изменения совместимости и миграции (Compatibility & Upgrade Notes)
* **Для уже установленных серверов (v2.9.x -> v2.10.0-stealth):** обновление выполняется командой `sudo ./smartdns-installer-v2.10.0-stealth.sh --update`. Существующий `Cover Site`, `DOH_PATH`, `DOT_HOST` и выпущенные сертификаты Let's Encrypt сохраняются без изменений.
* **Для автоматизации (`cron` / `systemd`):** при обновлении скрипта на сервере добавьте переменную окружения `SCRIPT_LANG=ru` (или `SCRIPT_LANG=en`) и перенаправление `</dev/null` в существующие задачи.
* **Архитектуры CPU:** `OxiDNS` поддерживается только на `x86_64` (`amd64`); для серверов `aarch64` (`arm64`) используйте движок `AdGuardHome`.

### Известные ограничения (Known Limitations)
* Сервер должен иметь выделенный статический публичный IPv4-адрес; работа за NAT провайдера (CG-NAT) не поддерживается.
* В панели Cloudflare для всех DNS-записей домена (`@`, `*`, `DOT_HOST`) должен быть активен режим **DNS Only (серое облако)** — включение Cloudflare Proxy (оранжевое облако) нарушает работу SNI-прокси и DoT.
* На клиентских устройствах и роутерах необходимо отключать резервный DNS провайдера (`peerdns = 0`) и ECH/ESNI для целевых доменов, чтобы исключить утечку запросов мимо SmartDNS.
