#!/usr/bin/env bash
# SMARTDNS_MODULE_NAME=telegram
# SMARTDNS_MODULE_API=1
# SMARTDNS_MODULE_VERSION=5.0.0-stealth
# Isolated Owner-Only Telegram Bot (ctl.py, bot.py, SO_PEERCRED Unix socket)

tgbot_is_installed() {
    [[ -x "${TGBOT_LIB_DIR}/bot.py" && -x "${TGBOT_LIB_DIR}/ctl.py" && -f /etc/systemd/system/smartdns-tg-bot.service ]]
}

tgbot_validate_token_format() {
    local tok="$1"
    [[ "${tok}" =~ ^[0-9]{6,12}:[A-Za-z0-9_-]{20,}$ ]]
}

tgbot_validate_user_id() {
    local uid="$1"
    [[ "${uid}" =~ ^[1-9][0-9]{4,15}$ ]]
}

tgbot_ensure_python3() {
    if command -v python3 >/dev/null 2>&1; then
        return 0
    fi
    log_info "installation.log" "Installing python3 for SmartDNS Telegram Bot..."
    export DEBIAN_FRONTEND=noninteractive
    apt-get update -qq
    NEEDRESTART_MODE=l NEEDRESTART_SUSPEND=1 apt-get install -y -q python3
}

tgbot_ensure_user_and_dirs() {
    if ! id -u "${TGBOT_USER}" >/dev/null 2>&1; then
        useradd --system --no-create-home --shell /usr/sbin/nologin "${TGBOT_USER}"
    fi
    install -d -m 0755 -o root -g root "${TGBOT_LIB_DIR}"
    install -d -m 0750 -o root -g "${TGBOT_USER}" "${TGBOT_ETC_DIR}" "${TGBOT_VAR_DIR}" "${TGBOT_LOG_DIR}"
    install -d -m 0700 -o "${TGBOT_USER}" -g "${TGBOT_USER}" "${TGBOT_TMP_DIR}"
    install -d -m 0700 -o root -g root "${TGBOT_BACKUP_DIR}"

    touch "${TGBOT_LOG_DIR}/bot.log" "${TGBOT_LOG_DIR}/audit.log"
    chown "${TGBOT_USER}:${TGBOT_USER}" "${TGBOT_LOG_DIR}/bot.log"
    chmod 0640 "${TGBOT_LOG_DIR}/bot.log"
    chown "root:${TGBOT_USER}" "${TGBOT_LOG_DIR}/audit.log"
    chmod 0640 "${TGBOT_LOG_DIR}/audit.log"
}

tgbot_deploy_code() {
    local tmp_ctl="${TGBOT_LIB_DIR}/ctl.py.tmp"
    local tmp_bot="${TGBOT_LIB_DIR}/bot.py.tmp"

    cat > "${tmp_ctl}" <<'EOF_SMARTDNS_TGBOT_CTL_PY'
#!/usr/bin/env python3
"""Privileged on-demand backend for SmartDNS Telegram Bot (v5.0.0-stealth).
Invoked via systemd socket activation (smartdns-tg-ctl.socket).
Zero third-party dependencies (Python 3 stdlib only). No shell=True, no eval.
"""

from __future__ import annotations

import datetime as dt
import fcntl
import ipaddress
import json
import os
import pwd
import re
import shutil
import socket
import struct
import subprocess
import sys
import tempfile
import time
from pathlib import Path
from typing import Any

# ------------------------------ Paths & Constants ------------------------------
ROOT_PREFIX = Path(os.environ.get("TGBOT_TEST_ROOT", "/")) if os.geteuid() != 0 else Path("/")

def _p(abs_path: str) -> Path:
    return ROOT_PREFIX / abs_path.lstrip("/")

STATE_DIR = _p("/var/lib/oxidns-installer")
SETTINGS_FILE = STATE_DIR / "settings"
SECRETS_FILE = STATE_DIR / "secrets.env"
IPSET_SAVE_FILE = STATE_DIR / "ipset-whitelist.save"
DNS_ASSETS_DIR = _p("/var/lib/dns-assets")
GEOHIDE_LIST_FILE = DNS_ASSETS_DIR / "geohide-domains.txt"
CUSTOM_ALLOW_FILE = DNS_ASSETS_DIR / "custom-allow.txt"
CUSTOM_DENY_FILE = DNS_ASSETS_DIR / "custom-deny.txt"
XRAY_ROUTING_JSON = _p("/etc/xray/rules.d/10-smartdns-routing.json")
XRAY_CONF_DIR = _p("/etc/xray/conf.d")
CERT_FULLCHAIN = _p("/etc/ssl/smartdns/fullchain.pem")
UPDATE_GEOHIDE_BIN = _p("/usr/local/bin/update-geohide-domains.sh")
XRAY_BIN = _p("/usr/local/bin/xray")
SMARTDNS_LOG_DIR = _p("/var/log/oxidns-installer")

BOT_ETC_DIR = _p("/etc/smartdns-tgbot")
BOT_CONFIG_FILE = BOT_ETC_DIR / "config.json"
BOT_TOKEN_FILE = BOT_ETC_DIR / "token.env"
BOT_VAR_DIR = _p("/var/lib/smartdns-tgbot")
BOT_BACKUP_DIR = BOT_VAR_DIR / "backups"
BOT_LOCK_FILE = _p("/run/lock/smartdns-tgbot-ctl.lock")
BOT_LOG_DIR = _p("/var/log/smartdns-tgbot")
BOT_AUDIT_LOG = BOT_LOG_DIR / "audit.log"
BOT_SERVICE_LOG = BOT_LOG_DIR / "bot.log"
DOMAIN_HISTORY_FILE = BOT_VAR_DIR / "history-domains.jsonl"
WHITELIST_HISTORY_FILE = BOT_VAR_DIR / "history-whitelist.jsonl"

BOT_SYSTEM_USER = "smartdns-tgbot"
MAX_REQUEST_BYTES = 524288  # 512 KiB JSON frame cap
MAX_BATCH_DOMAINS_CAP = 500
MAX_BATCH_IPS_CAP = 100

DOMAIN_RE = re.compile(r"^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}$")
BOT_TOKEN_RE = re.compile(r"\b\d{6,12}:[A-Za-z0-9_-]{20,}\b")

SYSTEM_EXCLUDED_EXACT = {
    "x.com",
    "meta.ai",
    "connectivitycheck.gstatic.com",
    "connectivitycheck.android.com",
    "captive.apple.com",
    "connect.rom.miui.com",
    "msftconnecttest.com",
    "msftncsi.com",
}
SYSTEM_EXCLUDED_SUFFIXES = (".x.com", ".meta.ai", ".msftconnecttest.com", ".msftncsi.com")
CLIENTS_GOOGLE_RE = re.compile(r"^clients[0-9]*\.google\.com$")

ALLOWED_SERVICES = (
    "oxidns",
    "adguardhome",
    "xray",
    "caddy",
    "doh-ipset-watcher",
    "dot-ipset-watcher",
    "smartdns-firewall",
    "smartdns-tg-bot",
)

ALLOWED_LOG_FILES = {
    "installation.log": SMARTDNS_LOG_DIR / "installation.log",
    "dns.log": SMARTDNS_LOG_DIR / "dns.log",
    "firewall.log": SMARTDNS_LOG_DIR / "firewall.log",
    "update.log": SMARTDNS_LOG_DIR / "update.log",
    "rollback.log": SMARTDNS_LOG_DIR / "rollback.log",
    "bot.log": BOT_SERVICE_LOG,
    "audit.log": BOT_AUDIT_LOG,
}

ALL_MODULES = ("domains", "whitelist", "links", "status", "services", "logs")


# ------------------------------ Utility Helpers ------------------------------
def utc_now_iso() -> str:
    return dt.datetime.now(dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def parse_kv_file(path: Path) -> dict[str, str]:
    data: dict[str, str] = {}
    if not path.is_file():
        return data
    try:
        for raw in path.read_text(encoding="utf-8", errors="replace").splitlines():
            line = raw.strip()
            if not line or line.startswith("#") or "=" not in line:
                continue
            key, val = line.split("=", 1)
            key = key.strip()
            val = val.strip()
            if len(val) >= 2 and val[0] == val[-1] and val[0] in ("'", '"'):
                val = val[1:-1]
            data[key] = val
    except OSError:
        return {}
    return data


def load_bot_config() -> dict[str, Any]:
    default_cfg: dict[str, Any] = {
        "primary_admin_id": 0,
        "owner_only": True,
        "allowed_user_ids": [],
        "language": "ru",
        "max_file_bytes": 262144,
        "max_batch_domains": 500,
        "confirm_ttl_sec": 300,
        "enabled_modules": {m: True for m in ALL_MODULES},
    }
    if not BOT_CONFIG_FILE.is_file():
        return default_cfg
    try:
        loaded = json.loads(BOT_CONFIG_FILE.read_text(encoding="utf-8"))
        if isinstance(loaded, dict):
            default_cfg.update(loaded)
    except Exception:
        pass
    mods = default_cfg.get("enabled_modules")
    if not isinstance(mods, dict):
        mods = {}
    default_cfg["enabled_modules"] = {m: bool(mods.get(m, True)) for m in ALL_MODULES}
    return default_cfg


def get_authorized_user_ids(cfg: dict[str, Any]) -> set[int]:
    primary_id = int(cfg.get("primary_admin_id") or 0)
    if bool(cfg.get("owner_only", True)):
        return {primary_id} if primary_id > 0 else set()
    allowed = {int(x) for x in cfg.get("allowed_user_ids", []) if str(x).isdigit() and int(x) > 0}
    if primary_id > 0:
        allowed.add(primary_id)
    return allowed


def collect_secret_values() -> list[str]:
    vals: list[str] = []
    sec = parse_kv_file(SECRETS_FILE)
    for k in ("CF_API_TOKEN", "DOH_PATH", "AGH_ADMIN_PASS"):
        v = sec.get(k, "")
        if len(v) >= 6:
            vals.append(v)
    tok = parse_kv_file(BOT_TOKEN_FILE).get("TELEGRAM_BOT_TOKEN", "")
    if len(tok) >= 12:
        vals.append(tok)
    return vals


def scrub_secrets(text: str) -> str:
    out = BOT_TOKEN_RE.sub("[REDACTED_TG_TOKEN]", text)
    for secret_val in collect_secret_values():
        out = out.replace(secret_val, "[REDACTED]")
    return out


def write_audit(user_id: int, action: str, result: str, detail: str = "") -> None:
    try:
        BOT_LOG_DIR.mkdir(parents=True, exist_ok=True)
        entry = {
            "ts": utc_now_iso(),
            "user_id": int(user_id),
            "action": str(action),
            "result": str(result),
            "detail": scrub_secrets(str(detail))[:300],
        }
        with open(BOT_AUDIT_LOG, "a", encoding="utf-8") as fh:
            fh.write(json.dumps(entry, ensure_ascii=False) + "\n")
        try:
            os.chmod(BOT_AUDIT_LOG, 0o640)
        except OSError:
            pass
    except OSError:
        pass


def append_history(hist_file: Path, record: dict[str, Any]) -> None:
    try:
        BOT_VAR_DIR.mkdir(parents=True, exist_ok=True)
        rec = dict(record)
        rec["ts"] = utc_now_iso()
        with open(hist_file, "a", encoding="utf-8") as fh:
            fh.write(json.dumps(rec, ensure_ascii=False) + "\n")
        try:
            os.chmod(hist_file, 0o600)
        except OSError:
            pass
    except OSError:
        pass


def read_jsonl_tail(hist_file: Path, limit: int = 20) -> list[dict[str, Any]]:
    if not hist_file.is_file():
        return []
    limit = max(1, min(int(limit), 50))
    items: list[dict[str, Any]] = []
    try:
        lines = hist_file.read_text(encoding="utf-8", errors="replace").splitlines()
        for raw in lines[-limit:]:
            try:
                obj = json.loads(raw)
                if isinstance(obj, dict):
                    items.append(obj)
            except json.JSONDecodeError:
                continue
    except OSError:
        return []
    items.reverse()
    return items


def run_cmd(args: list[str], timeout: int = 30) -> tuple[int, str, str]:
    try:
        proc = subprocess.run(
            args,
            stdin=subprocess.DEVNULL,
            capture_output=True,
            text=True,
            timeout=timeout,
            shell=False,
        )
        return proc.returncode, proc.stdout, proc.stderr
    except FileNotFoundError:
        return 127, "", f"Command not found: {args[0]}"
    except subprocess.TimeoutExpired:
        return 124, "", f"Command timed out: {args[0]}"
    except Exception as exc:
        return 1, "", str(exc)


class CtlLock:
    def __init__(self) -> None:
        self.fd: int | None = None

    def __enter__(self) -> "CtlLock":
        BOT_LOCK_FILE.parent.mkdir(parents=True, exist_ok=True)
        self.fd = os.open(str(BOT_LOCK_FILE), os.O_CREAT | os.O_RDWR, 0o600)
        try:
            fcntl.flock(self.fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            os.close(self.fd)
            self.fd = None
            raise RuntimeError("Another configuration operation is currently in progress. Please retry in a few seconds.")
        return self

    def __exit__(self, exc_type: Any, exc: Any, tb: Any) -> None:
        if self.fd is not None:
            try:
                fcntl.flock(self.fd, fcntl.LOCK_UN)
            finally:
                os.close(self.fd)
                self.fd = None


def verify_peer_credentials() -> tuple[bool, str]:
    """Verify SO_PEERCRED on Unix socket stdin when running under systemd socket activation."""
    if os.geteuid() != 0 and os.environ.get("TGBOT_TEST_ROOT"):
        return True, "test-mode"
    try:
        sock = socket.fromfd(0, socket.AF_UNIX, socket.SOCK_STREAM)
        try:
            creds = sock.getsockopt(socket.SOL_SOCKET, socket.SO_PEERCRED, struct.calcsize("3i"))
            _pid, uid, _gid = struct.unpack("3i", creds)
        finally:
            sock.close()
    except OSError:
        # Non-socket stdin allowed only when invoked by root directly (e.g. CLI --telegram-bot-check)
        if os.geteuid() == 0:
            return True, "local-root"
        return False, "Unable to verify peer credentials"

    allowed_uids = {0}
    try:
        allowed_uids.add(pwd.getpwnam(BOT_SYSTEM_USER).pw_uid)
    except KeyError:
        pass
    if uid in allowed_uids:
        return True, f"uid={uid}"
    return False, f"Unauthorized peer uid={uid}"


def backup_file(src: Path, tag: str) -> Path | None:
    if not src.is_file():
        return None
    BOT_BACKUP_DIR.mkdir(parents=True, exist_ok=True)
    try:
        os.chmod(BOT_BACKUP_DIR, 0o700)
    except OSError:
        pass
    ts = dt.datetime.now(dt.timezone.utc).strftime("%Y%m%d-%H%M%S-%f")
    dst = BOT_BACKUP_DIR / f"{tag}-{ts}.bak"
    shutil.copy2(src, dst)
    try:
        os.chmod(dst, 0o600)
    except OSError:
        pass
    # Retain at most 30 recent backups per tag
    old = sorted(BOT_BACKUP_DIR.glob(f"{tag}-*.bak"), reverse=True)
    for stale in old[30:]:
        try:
            stale.unlink()
        except OSError:
            pass
    return dst


def atomic_write_text(path: Path, content: str, mode: int = 0o640, owner_user: str = "", owner_group: str = "") -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp_name = tempfile.mkstemp(prefix=f".{path.name}.", suffix=".tmp", dir=str(path.parent))
    tmp_path = Path(tmp_name)
    try:
        with os.fdopen(fd, "w", encoding="utf-8", newline="\n") as fh:
            fh.write(content)
        os.chmod(tmp_path, mode)
        if os.geteuid() == 0 and (owner_user or owner_group):
            try:
                uid = pwd.getpwnam(owner_user).pw_uid if owner_user else -1
                import grp
                gid = grp.getgrnam(owner_group).gr_gid if owner_group else -1
                os.chown(tmp_path, uid, gid)
            except (KeyError, OSError):
                pass
        os.replace(tmp_path, path)
    except Exception:
        try:
            tmp_path.unlink(missing_ok=True)
        except OSError:
            pass
        raise


# ------------------------------ Domain Validation ------------------------------
def normalize_domain_token(raw: str) -> str:
    s = raw.strip().lower()
    for prefix in ("domain:", "full:"):
        if s.startswith(prefix):
            s = s[len(prefix):]
    if s.startswith("*."):
        s = s[2:]
    s = s.strip(".")
    return s


def is_valid_domain(domain: str) -> bool:
    if not domain or len(domain) > 253:
        return False
    return bool(DOMAIN_RE.match(domain))


def is_system_excluded_domain(domain: str, custom_deny: set[str]) -> bool:
    if domain in SYSTEM_EXCLUDED_EXACT or domain in custom_deny:
        return True
    if any(domain.endswith(sfx) for sfx in SYSTEM_EXCLUDED_SUFFIXES):
        return True
    if CLIENTS_GOOGLE_RE.match(domain):
        return True
    return False


def read_domain_set(path: Path) -> list[str]:
    if not path.is_file():
        return []
    res: list[str] = []
    seen: set[str] = set()
    try:
        for raw in path.read_text(encoding="utf-8", errors="replace").splitlines():
            line = raw.split("#", 1)[0].strip().lower()
            if line and is_valid_domain(line) and line not in seen:
                seen.add(line)
                res.append(line)
    except OSError:
        return []
    return res


def classify_domain_candidates(raw_items: list[str], max_batch: int) -> dict[str, Any]:
    existing_geohide = set(read_domain_set(GEOHIDE_LIST_FILE))
    existing_custom = set(read_domain_set(CUSTOM_ALLOW_FILE))
    existing_all = existing_geohide | existing_custom
    custom_deny = set(read_domain_set(CUSTOM_DENY_FILE))

    received_count = len(raw_items)
    if received_count > max_batch:
        raise ValueError(f"Too many entries ({received_count}); maximum allowed per operation is {max_batch}.")

    valid_list: list[str] = []
    duplicates: list[str] = []
    already_present: list[str] = []
    excluded: list[str] = []
    invalid: list[str] = []
    to_add: list[str] = []

    seen_input: set[str] = set()
    for item in raw_items:
        raw_s = str(item).strip()
        if not raw_s:
            continue
        norm = normalize_domain_token(raw_s)
        if not is_valid_domain(norm):
            invalid.append(raw_s[:120])
            continue
        valid_list.append(norm)
        if norm in seen_input:
            duplicates.append(norm)
            continue
        seen_input.add(norm)
        if is_system_excluded_domain(norm, custom_deny):
            excluded.append(norm)
            continue
        if norm in existing_all:
            already_present.append(norm)
            continue
        to_add.append(norm)

    return {
        "received": received_count,
        "valid_total": len(valid_list),
        "valid_unique": len(seen_input),
        "duplicates_count": len(duplicates),
        "duplicates": duplicates[:100],
        "already_present_count": len(already_present),
        "already_present": sorted(already_present),
        "excluded_count": len(excluded),
        "excluded": sorted(excluded),
        "invalid_count": len(invalid),
        "invalid": invalid[:100],
        "to_add_count": len(to_add),
        "to_add": sorted(to_add),
    }


def apply_geohide_update_and_verify(expected_present: list[str], expected_absent: list[str]) -> tuple[bool, str]:
    settings = parse_kv_file(SETTINGS_FILE)
    dns_engine = settings.get("DNS_ENGINE", "oxidns")
    if dns_engine not in ("oxidns", "adguardhome"):
        dns_engine = "oxidns"

    if not UPDATE_GEOHIDE_BIN.is_file():
        return False, f"SmartDNS update script not found: {UPDATE_GEOHIDE_BIN}"

    rc, _out, err = run_cmd([str(UPDATE_GEOHIDE_BIN)], timeout=90)
    if rc != 0:
        return False, f"update-geohide-domains.sh exited with code {rc}: {scrub_secrets(err.strip())[:200]}"

    # Wait briefly for xray-reload.path -> xray-reload.service and DNS reload
    for _ in range(8):
        rc_dns, out_dns, _ = run_cmd(["systemctl", "is-active", dns_engine], timeout=5)
        rc_xr, out_xr, _ = run_cmd(["systemctl", "is-active", "xray"], timeout=5)
        if rc_dns == 0 and out_dns.strip() == "active" and rc_xr == 0 and out_xr.strip() == "active":
            break
        time.sleep(0.5)
    else:
        return False, f"Services not active after update ({dns_engine}/xray)"

    active_domains = set(read_domain_set(GEOHIDE_LIST_FILE))
    missing = [d for d in expected_present if d not in active_domains]
    if missing:
        return False, f"Domains missing in active geohide-domains.txt after update: {', '.join(missing[:5])}"
    still_present = [d for d in expected_absent if d in active_domains]
    if still_present:
        # Note: a domain removed from custom-allow.txt may still exist in upstream GeoHideDNS
        return True, f"Removed from custom-allow.txt (still present in upstream GeoHideDNS: {', '.join(still_present[:5])})"

    return True, "ok"


# ------------------------------ Whitelist Helpers ------------------------------
def get_active_ipset_names(settings: dict[str, str]) -> tuple[str, str, str, bool]:
    enabled = settings.get("DOT_WHITELIST_ENABLED", "false").lower() == "true"
    mode = settings.get("DOT_WHITELIST_MODE", "shared").lower()
    if mode == "separate":
        return "dot_clients", "dot_clients6", "separate", enabled
    return "smartdns_clients", "smartdns_clients6", "shared", enabled


def parse_ipset_members(set_name: str) -> list[dict[str, Any]]:
    rc, out, _err = run_cmd(["ipset", "list", set_name], timeout=8)
    if rc != 0:
        return []
    members: list[dict[str, Any]] = []
    in_members = False
    for line in out.splitlines():
        s = line.strip()
        if s == "Members:":
            in_members = True
            continue
        if not in_members or not s:
            continue
        parts = s.split()
        ip_str = parts[0]
        ttl = None
        if len(parts) >= 3 and parts[1] == "timeout":
            try:
                ttl = int(parts[2])
            except ValueError:
                ttl = None
        members.append({"ip": ip_str, "timeout": ttl})
    return members


def validate_single_public_ip(raw: str) -> tuple[bool, str, str]:
    s = raw.strip()
    if not s or "/" in s:
        return False, "", "CIDR notation or empty input is not supported"
    try:
        addr = ipaddress.ip_address(s)
    except ValueError:
        return False, "", "Invalid IPv4/IPv6 syntax"
    if addr.is_loopback or addr.is_private or addr.is_link_local or addr.is_multicast or addr.is_unspecified:
        return False, "", "Private, loopback, link-local, or multicast IPs are not allowed"
    family = "ipv4" if addr.version == 4 else "ipv6"
    return True, str(addr), family


def persist_ipset_atomic() -> tuple[bool, str]:
    rc, out, err = run_cmd(["ipset", "save"], timeout=10)
    if rc != 0:
        return False, f"ipset save failed: {err.strip()}"
    atomic_write_text(IPSET_SAVE_FILE, out, mode=0o600)
    return True, "ok"


# ------------------------------ Action Handlers ------------------------------
def action_ping(_params: dict[str, Any], _uid: int) -> dict[str, Any]:
    return {"ok": True, "ts": utc_now_iso()}


def action_get_status(_params: dict[str, Any], _uid: int) -> dict[str, Any]:
    settings = parse_kv_file(SETTINGS_FILE)
    dns_engine = settings.get("DNS_ENGINE", "oxidns")
    profile = settings.get("INSTALL_PROFILE", "cloudflare")
    services_to_check = [
        dns_engine if dns_engine in ("oxidns", "adguardhome") else "oxidns",
        "xray",
        "caddy",
        "doh-ipset-watcher",
        "dot-ipset-watcher",
        "smartdns-firewall",
        "smartdns-tg-bot",
    ]
    svc_states: dict[str, str] = {}
    for svc in services_to_check:
        rc, out, _ = run_cmd(["systemctl", "is-active", svc], timeout=5)
        state = out.strip() or ("active" if rc == 0 else "unknown")
        svc_states[svc] = state

    # Component availability derived factually from service states + config presence
    secrets_kv = parse_kv_file(SECRETS_FILE)
    doh_ready = svc_states.get("caddy") == "active" and svc_states.get(services_to_check[0]) == "active" and bool(secrets_kv.get("DOH_PATH"))
    dot_ready = svc_states.get("xray") == "active" and svc_states.get("caddy") == "active" and bool(settings.get("DOT_HOST"))
    sni_ready = svc_states.get("xray") == "active" and svc_states.get("smartdns-firewall") == "active"

    # Domain counts
    geohide_cnt = len(read_domain_set(GEOHIDE_LIST_FILE))
    custom_cnt = len(read_domain_set(CUSTOM_ALLOW_FILE))

    # Whitelist counts
    set_v4, set_v6, wl_mode, wl_enabled = get_active_ipset_names(settings)
    wl_v4_cnt = len(parse_ipset_members(set_v4))
    wl_v6_cnt = len(parse_ipset_members(set_v6))

    # CPU / RAM / Disk
    try:
        load1, load5, load15 = os.getloadavg()
        cpu_cores = os.cpu_count() or 1
    except OSError:
        load1 = load5 = load15 = 0.0
        cpu_cores = 1

    mem_total_mb = mem_avail_mb = 0
    try:
        meminfo: dict[str, int] = {}
        for line in Path("/proc/meminfo").read_text(encoding="utf-8").splitlines():
            parts = line.split()
            if len(parts) >= 2 and parts[1].isdigit():
                meminfo[parts[0].rstrip(":")] = int(parts[1])
        mem_total_mb = meminfo.get("MemTotal", 0) // 1024
        mem_avail_mb = meminfo.get("MemAvailable", meminfo.get("MemFree", 0)) // 1024
    except OSError:
        pass

    try:
        du = shutil.disk_usage("/")
        disk_total_gb = round(du.total / (1024 ** 3), 2)
        disk_free_gb = round(du.free / (1024 ** 3), 2)
    except OSError:
        disk_total_gb = disk_free_gb = 0.0

    # Certificate expiry (factual via openssl)
    cert_info: dict[str, Any] = {"present": CERT_FULLCHAIN.is_file(), "not_after": None, "days_left": None}
    if CERT_FULLCHAIN.is_file():
        rc_c, out_c, _ = run_cmd(["openssl", "x509", "-in", str(CERT_FULLCHAIN), "-noout", "-enddate"], timeout=5)
        if rc_c == 0 and "notAfter=" in out_c:
            end_str = out_c.strip().split("notAfter=", 1)[1].strip()
            cert_info["not_after"] = end_str
            try:
                end_dt = dt.datetime.strptime(end_str, "%b %d %H:%M:%S %Y %Z").replace(tzinfo=dt.timezone.utc)
                cert_info["days_left"] = (end_dt - dt.datetime.now(dt.timezone.utc)).days
            except ValueError:
                pass

    return {
        "ok": True,
        "dns_engine": dns_engine,
        "profile": profile,
        "container_mode": settings.get("CONTAINER_MODE", "0") == "1",
        "server_ipv4": settings.get("SERVER_IPV4", ""),
        "root_domain": settings.get("ROOT_DOMAIN", ""),
        "services": svc_states,
        "components": {"doh": doh_ready, "dot": dot_ready, "sni_proxy": sni_ready},
        "domains": {"active_total": geohide_cnt, "custom_total": custom_cnt},
        "whitelist": {
            "enabled": wl_enabled,
            "mode": wl_mode,
            "ipv4_count": wl_v4_cnt,
            "ipv6_count": wl_v6_cnt,
        },
        "system": {
            "cpu_cores": cpu_cores,
            "loadavg": [round(load1, 2), round(load5, 2), round(load15, 2)],
            "ram_used_mb": max(0, mem_total_mb - mem_avail_mb),
            "ram_total_mb": mem_total_mb,
            "disk_free_gb": disk_free_gb,
            "disk_total_gb": disk_total_gb,
        },
        "certificate": cert_info,
    }


def action_get_links(_params: dict[str, Any], _uid: int) -> dict[str, Any]:
    if not SETTINGS_FILE.is_file():
        return {"ok": True, "configured": False, "reason": "SmartDNS settings file not found."}
    settings = parse_kv_file(SETTINGS_FILE)
    secrets_kv = parse_kv_file(SECRETS_FILE)
    root_domain = settings.get("ROOT_DOMAIN", "").strip()
    dot_host = settings.get("DOT_HOST", "").strip()
    doh_path = secrets_kv.get("DOH_PATH", "").strip()

    if not root_domain:
        return {"ok": True, "configured": False, "reason": "ROOT_DOMAIN is missing in SmartDNS configuration."}

    doh_url = f"https://{root_domain}/resolve/{doh_path}" if doh_path else ""
    auth_url = f"https://{root_domain}/auth/{doh_path}" if doh_path else ""

    return {
        "ok": True,
        "configured": True,
        "root_domain": root_domain,
        "dot": {
            "configured": bool(dot_host),
            "hostname": dot_host,
            "port": 853,
            "tls": "TLS 1.2 / TLS 1.3 (SNI required)",
            "whitelist_enabled": settings.get("DOT_WHITELIST_ENABLED", "false") == "true",
            "whitelist_mode": settings.get("DOT_WHITELIST_MODE", "shared"),
        },
        "doh": {
            "configured": bool(doh_url),
            "url": doh_url,
            "path": f"/resolve/{doh_path}" if doh_path else "",
            "protocol": "RFC 8484 (HTTPS GET/POST)",
        },
        "web_auth": {
            "configured": bool(auth_url),
            "url": auth_url,
            "ttl_hours": 24,
        },
    }


def action_list_domains(params: dict[str, Any], _uid: int) -> dict[str, Any]:
    source = str(params.get("source", "all")).lower()
    query = str(params.get("query", "")).strip().lower()
    page = max(1, int(params.get("page", 1)))
    per_page = max(5, min(int(params.get("per_page", 30)), 50))

    custom_list = read_domain_set(CUSTOM_ALLOW_FILE)
    custom_set = set(custom_list)
    if source == "custom":
        items = sorted(custom_list)
    else:
        items = sorted(read_domain_set(GEOHIDE_LIST_FILE))

    if query:
        items = [d for d in items if query in d]

    total = len(items)
    total_pages = max(1, (total + per_page - 1) // per_page)
    page = min(page, total_pages)
    start = (page - 1) * per_page
    slice_items = [{"domain": d, "custom": d in custom_set} for d in items[start : start + per_page]]

    return {
        "ok": True,
        "source": source,
        "query": query,
        "total": total,
        "custom_total": len(custom_list),
        "page": page,
        "total_pages": total_pages,
        "items": slice_items,
    }


def action_preview_domains(params: dict[str, Any], _uid: int) -> dict[str, Any]:
    raw_items = params.get("domains")
    if not isinstance(raw_items, list):
        return {"ok": False, "error": "domains must be a list"}
    cfg = load_bot_config()
    max_batch = min(int(cfg.get("max_batch_domains", 500)), MAX_BATCH_DOMAINS_CAP)
    try:
        report = classify_domain_candidates([str(x) for x in raw_items], max_batch)
    except ValueError as exc:
        return {"ok": False, "error": str(exc)}
    return {"ok": True, "report": report}


def action_apply_domains(params: dict[str, Any], uid: int) -> dict[str, Any]:
    raw_items = params.get("domains")
    source_label = str(params.get("source", "manual"))[:64]
    if not isinstance(raw_items, list) or not raw_items:
        return {"ok": False, "error": "Empty domain list"}

    cfg = load_bot_config()
    max_batch = min(int(cfg.get("max_batch_domains", 500)), MAX_BATCH_DOMAINS_CAP)
    with CtlLock():
        try:
            report = classify_domain_candidates([str(x) for x in raw_items], max_batch)
        except ValueError as exc:
            return {"ok": False, "error": str(exc)}

        to_add: list[str] = report["to_add"]
        if not to_add:
            return {"ok": True, "added": [], "added_count": 0, "message": "No new domains to add."}

        settings = parse_kv_file(SETTINGS_FILE)
        dns_user = settings.get("DNS_USER", "oxidns")
        had_file = CUSTOM_ALLOW_FILE.is_file()
        bak_path = backup_file(CUSTOM_ALLOW_FILE, "custom-allow")

        existing_custom = read_domain_set(CUSTOM_ALLOW_FILE)
        merged = sorted(set(existing_custom) | set(to_add))
        try:
            atomic_write_text(
                CUSTOM_ALLOW_FILE,
                "\n".join(merged) + "\n",
                mode=0o640,
                owner_user=dns_user,
                owner_group="xray",
            )
            ok, msg = apply_geohide_update_and_verify(expected_present=to_add, expected_absent=[])
            if not ok:
                raise RuntimeError(msg)
        except Exception as exc:
            # Rollback custom-allow.txt cleanly
            if bak_path and bak_path.is_file():
                shutil.copy2(bak_path, CUSTOM_ALLOW_FILE)
                try:
                    os.chmod(CUSTOM_ALLOW_FILE, 0o640)
                except OSError:
                    pass
            elif not had_file:
                CUSTOM_ALLOW_FILE.unlink(missing_ok=True)
            write_audit(uid, "apply_domains", "FAIL_ROLLED_BACK", str(exc))
            return {"ok": False, "error": f"Failed to apply changes (rolled back): {scrub_secrets(str(exc))}"}

        append_history(
            DOMAIN_HISTORY_FILE,
            {"user_id": uid, "op": "add", "source": source_label, "count": len(to_add), "domains": to_add[:30]},
        )
        write_audit(uid, "apply_domains", "OK", f"added={len(to_add)} source={source_label}")
        return {
            "ok": True,
            "added_count": len(to_add),
            "added": to_add[:50],
            "custom_total": len(merged),
            "active_total": len(read_domain_set(GEOHIDE_LIST_FILE)),
        }


def action_remove_custom_domains(params: dict[str, Any], uid: int) -> dict[str, Any]:
    raw_items = params.get("domains")
    if not isinstance(raw_items, list) or not raw_items:
        return {"ok": False, "error": "Empty domain list"}
    if len(raw_items) > MAX_BATCH_DOMAINS_CAP:
        return {"ok": False, "error": f"Maximum {MAX_BATCH_DOMAINS_CAP} domains per removal"}

    targets = sorted({normalize_domain_token(str(x)) for x in raw_items if is_valid_domain(normalize_domain_token(str(x)))})
    if not targets:
        return {"ok": False, "error": "No valid domains provided"}

    with CtlLock():
        existing_custom = read_domain_set(CUSTOM_ALLOW_FILE)
        existing_set = set(existing_custom)
        removable = [d for d in targets if d in existing_set]
        not_in_custom = [d for d in targets if d not in existing_set]
        if not removable:
            return {
                "ok": False,
                "error": "None of the specified domains exist in custom-allow.txt (upstream GeoHideDNS domains are managed by domain groups).",
                "not_in_custom": not_in_custom[:20],
            }

        settings = parse_kv_file(SETTINGS_FILE)
        dns_user = settings.get("DNS_USER", "oxidns")
        bak_path = backup_file(CUSTOM_ALLOW_FILE, "custom-allow")
        remaining = [d for d in existing_custom if d not in set(removable)]
        try:
            content = ("\n".join(remaining) + "\n") if remaining else ""
            atomic_write_text(CUSTOM_ALLOW_FILE, content, mode=0o640, owner_user=dns_user, owner_group="xray")
            ok, msg = apply_geohide_update_and_verify(expected_present=[], expected_absent=removable)
            if not ok:
                raise RuntimeError(msg)
        except Exception as exc:
            if bak_path and bak_path.is_file():
                shutil.copy2(bak_path, CUSTOM_ALLOW_FILE)
            write_audit(uid, "remove_custom_domains", "FAIL_ROLLED_BACK", str(exc))
            return {"ok": False, "error": f"Removal failed (rolled back): {scrub_secrets(str(exc))}"}

        append_history(
            DOMAIN_HISTORY_FILE,
            {"user_id": uid, "op": "remove", "count": len(removable), "domains": removable[:30]},
        )
        write_audit(uid, "remove_custom_domains", "OK", f"removed={len(removable)}")
        return {
            "ok": True,
            "removed_count": len(removable),
            "removed": removable[:50],
            "not_in_custom": not_in_custom[:20],
            "note": msg if msg != "ok" else "",
            "custom_total": len(remaining),
        }


def action_export_domains(params: dict[str, Any], uid: int) -> dict[str, Any]:
    scope = str(params.get("scope", "custom")).lower()
    create_bak = bool(params.get("backup", False))
    src = CUSTOM_ALLOW_FILE if scope == "custom" else GEOHIDE_LIST_FILE
    items = read_domain_set(src)
    bak_name = ""
    if create_bak and src.is_file():
        bak = backup_file(src, f"export-{scope}")
        bak_name = bak.name if bak else ""
    write_audit(uid, "export_domains", "OK", f"scope={scope} count={len(items)}")
    return {
        "ok": True,
        "scope": scope,
        "filename": f"smartdns-{scope}-domains.txt",
        "count": len(items),
        "backup_file": bak_name,
        "content": ("\n".join(items) + "\n") if items else "",
    }


def action_check_domain_dns(params: dict[str, Any], uid: int) -> dict[str, Any]:
    dom = normalize_domain_token(str(params.get("domain", "")))
    if not is_valid_domain(dom):
        return {"ok": False, "error": "Invalid domain format"}
    settings = parse_kv_file(SETTINGS_FILE)
    server_ip = settings.get("SERVER_IPV4", "")
    rc_a, out_a, _ = run_cmd(["dig", "+time=3", "+tries=1", "+short", "@127.0.0.1", "-p", "5353", dom, "A"], timeout=6)
    rc_4a, out_4a, _ = run_cmd(["dig", "+time=3", "+tries=1", "+short", "@127.0.0.1", "-p", "5353", dom, "AAAA"], timeout=6)
    a_records = [x.strip() for x in out_a.splitlines() if x.strip()]
    aaaa_records = [x.strip() for x in out_4a.splitlines() if x.strip()]
    in_active = dom in set(read_domain_set(GEOHIDE_LIST_FILE))
    in_custom = dom in set(read_domain_set(CUSTOM_ALLOW_FILE))
    spoofed = bool(server_ip and server_ip in a_records)
    write_audit(uid, "check_domain_dns", "OK", f"domain={dom} spoofed={spoofed}")
    return {
        "ok": True,
        "domain": dom,
        "server_ipv4": server_ip,
        "a_records": a_records[:10],
        "aaaa_records": aaaa_records[:10],
        "dig_a_rc": rc_a,
        "dig_aaaa_rc": rc_4a,
        "in_active_list": in_active,
        "in_custom_list": in_custom,
        "spoofed_to_proxy": spoofed,
    }


def action_check_domain_proxy(params: dict[str, Any], uid: int) -> dict[str, Any]:
    """SSRF-safe proxy routing verification: verifies local DNS spoofing, Xray routing JSON, and Xray service without making outbound requests."""
    dom = normalize_domain_token(str(params.get("domain", "")))
    if not is_valid_domain(dom):
        return {"ok": False, "error": "Invalid domain format"}
    dns_res = action_check_domain_dns({"domain": dom}, uid)
    if not dns_res.get("ok"):
        return dns_res
    in_xray_json = False
    if XRAY_ROUTING_JSON.is_file():
        try:
            rj = json.loads(XRAY_ROUTING_JSON.read_text(encoding="utf-8"))
            rules = rj.get("routing", {}).get("rules", [])
            needle = f"domain:{dom}"
            for rule in rules:
                doms = rule.get("domain", [])
                if isinstance(doms, list) and (needle in doms or dom in doms):
                    in_xray_json = True
                    break
        except Exception:
            in_xray_json = False
    rc_x, out_x, _ = run_cmd(["systemctl", "is-active", "xray"], timeout=5)
    xray_active = rc_x == 0 and out_x.strip() == "active"
    ready = bool(dns_res["spoofed_to_proxy"] and in_xray_json and xray_active and not dns_res["aaaa_records"])
    return {
        "ok": True,
        "domain": dom,
        "proxied_ready": ready,
        "dns_spoofed": dns_res["spoofed_to_proxy"],
        "aaaa_blocked": len(dns_res["aaaa_records"]) == 0,
        "in_xray_routing": in_xray_json,
        "xray_active": xray_active,
        "a_records": dns_res["a_records"],
    }


def action_get_domain_history(params: dict[str, Any], _uid: int) -> dict[str, Any]:
    limit = int(params.get("limit", 15))
    return {"ok": True, "items": read_jsonl_tail(DOMAIN_HISTORY_FILE, limit)}


def action_list_whitelist(params: dict[str, Any], _uid: int) -> dict[str, Any]:
    settings = parse_kv_file(SETTINGS_FILE)
    set_v4, set_v6, wl_mode, wl_enabled = get_active_ipset_names(settings)
    query = str(params.get("query", "")).strip().lower()
    v4 = parse_ipset_members(set_v4)
    v6 = parse_ipset_members(set_v6)
    if query:
        v4 = [m for m in v4 if query in m["ip"].lower()]
        v6 = [m for m in v6 if query in m["ip"].lower()]
    return {
        "ok": True,
        "enabled": wl_enabled,
        "mode": wl_mode,
        "set_v4": set_v4,
        "set_v6": set_v6,
        "query": query,
        "ipv4": v4,
        "ipv6": v6,
    }


def action_preview_whitelist_ips(params: dict[str, Any], _uid: int) -> dict[str, Any]:
    raw_ips = params.get("ips")
    if not isinstance(raw_ips, list):
        return {"ok": False, "error": "ips must be a list"}
    if len(raw_ips) > MAX_BATCH_IPS_CAP:
        return {"ok": False, "error": f"Maximum {MAX_BATCH_IPS_CAP} IPs per operation"}

    settings = parse_kv_file(SETTINGS_FILE)
    set_v4, set_v6, _mode, _enabled = get_active_ipset_names(settings)
    cur_v4 = {m["ip"] for m in parse_ipset_members(set_v4)}
    cur_v6 = {m["ip"] for m in parse_ipset_members(set_v6)}

    seen: set[str] = set()
    to_add: list[dict[str, str]] = []
    already_present: list[str] = []
    duplicates: list[str] = []
    invalid: list[dict[str, str]] = []

    for raw in raw_ips:
        s = str(raw).strip()
        if not s:
            continue
        ok, norm, fam_or_err = validate_single_public_ip(s)
        if not ok:
            invalid.append({"raw": s[:80], "reason": fam_or_err})
            continue
        if norm in seen:
            duplicates.append(norm)
            continue
        seen.add(norm)
        if (fam_or_err == "ipv4" and norm in cur_v4) or (fam_or_err == "ipv6" and norm in cur_v6):
            already_present.append(norm)
            continue
        to_add.append({"ip": norm, "family": fam_or_err})

    return {
        "ok": True,
        "report": {
            "received": len(raw_ips),
            "to_add": to_add,
            "to_add_count": len(to_add),
            "already_present": already_present,
            "already_present_count": len(already_present),
            "duplicates_count": len(duplicates),
            "invalid": invalid[:50],
            "invalid_count": len(invalid),
        },
    }


def action_apply_whitelist_ips(params: dict[str, Any], uid: int) -> dict[str, Any]:
    raw_ips = params.get("ips")
    if not isinstance(raw_ips, list) or not raw_ips:
        return {"ok": False, "error": "Empty IP list"}
    if len(raw_ips) > MAX_BATCH_IPS_CAP:
        return {"ok": False, "error": f"Maximum {MAX_BATCH_IPS_CAP} IPs per operation"}

    with CtlLock():
        settings = parse_kv_file(SETTINGS_FILE)
        set_v4, set_v6, _mode, _enabled = get_active_ipset_names(settings)
        bak_path = backup_file(IPSET_SAVE_FILE, "ipset-whitelist")

        added: list[str] = []
        try:
            for raw in raw_ips:
                ok, norm, fam_or_err = validate_single_public_ip(str(raw))
                if not ok:
                    raise ValueError(f"{raw}: {fam_or_err}")
                sets = [set_v4, "smartdns_clients"] if fam_or_err == "ipv4" else [set_v6, "smartdns_clients6"]
                for sname in dict.fromkeys(sets):
                    rc, _, err = run_cmd(["ipset", "add", sname, norm, "timeout", "86400", "-exist"], timeout=8)
                    if rc != 0:
                        raise RuntimeError(f"ipset add {sname} {norm} failed: {err.strip()}")
                rc_t, _, _ = run_cmd(["ipset", "test", sets[0], norm], timeout=5)
                if rc_t != 0:
                    raise RuntimeError(f"Verification failed: {norm} not found in {sets[0]}")
                added.append(norm)

            p_ok, p_msg = persist_ipset_atomic()
            if not p_ok:
                raise RuntimeError(p_msg)
        except Exception as exc:
            if bak_path and bak_path.is_file():
                try:
                    data = bak_path.read_text(encoding="utf-8")
                    subprocess.run(["ipset", "restore", "-!"], input=data, text=True, timeout=10, shell=False)
                    shutil.copy2(bak_path, IPSET_SAVE_FILE)
                except Exception:
                    pass
            write_audit(uid, "apply_whitelist_ips", "FAIL_ROLLED_BACK", str(exc))
            return {"ok": False, "error": f"Whitelist update failed (rolled back): {scrub_secrets(str(exc))}"}

        append_history(WHITELIST_HISTORY_FILE, {"user_id": uid, "op": "add", "ips": added[:30], "count": len(added)})
        write_audit(uid, "apply_whitelist_ips", "OK", f"added={len(added)}")
        return {"ok": True, "added": added, "added_count": len(added)}


def action_remove_whitelist_ip(params: dict[str, Any], uid: int) -> dict[str, Any]:
    raw_ip = str(params.get("ip", "")).strip()
    ok, norm, fam_or_err = validate_single_public_ip(raw_ip)
    if not ok:
        return {"ok": False, "error": fam_or_err}
    with CtlLock():
        settings = parse_kv_file(SETTINGS_FILE)
        set_v4, set_v6, _mode, _enabled = get_active_ipset_names(settings)
        bak_path = backup_file(IPSET_SAVE_FILE, "ipset-whitelist")
        sets = [set_v4, "smartdns_clients"] if fam_or_err == "ipv4" else [set_v6, "smartdns_clients6"]
        try:
            for sname in dict.fromkeys(sets):
                rc, _, err = run_cmd(["ipset", "del", sname, norm, "-exist"], timeout=8)
                if rc != 0:
                    raise RuntimeError(f"ipset del {sname} {norm} failed: {err.strip()}")
            p_ok, p_msg = persist_ipset_atomic()
            if not p_ok:
                raise RuntimeError(p_msg)
        except Exception as exc:
            if bak_path and bak_path.is_file():
                shutil.copy2(bak_path, IPSET_SAVE_FILE)
            write_audit(uid, "remove_whitelist_ip", "FAIL", str(exc))
            return {"ok": False, "error": scrub_secrets(str(exc))}

        append_history(WHITELIST_HISTORY_FILE, {"user_id": uid, "op": "remove", "ips": [norm], "count": 1})
        write_audit(uid, "remove_whitelist_ip", "OK", f"removed={norm}")
        return {"ok": True, "removed": norm}


def action_export_whitelist(_params: dict[str, Any], uid: int) -> dict[str, Any]:
    wl = action_list_whitelist({}, uid)
    lines = ["# SmartDNS Active IP Whitelist", f"# Exported: {utc_now_iso()}", ""]
    lines.append("# IPv4")
    for m in wl["ipv4"]:
        lines.append(f"{m['ip']}  # ttl={m['timeout']}s")
    lines.append("")
    lines.append("# IPv6")
    for m in wl["ipv6"]:
        lines.append(f"{m['ip']}  # ttl={m['timeout']}s")
    write_audit(uid, "export_whitelist", "OK", f"v4={len(wl['ipv4'])} v6={len(wl['ipv6'])}")
    return {"ok": True, "filename": "smartdns-whitelist.txt", "content": "\n".join(lines) + "\n"}


def action_get_whitelist_history(params: dict[str, Any], _uid: int) -> dict[str, Any]:
    return {"ok": True, "items": read_jsonl_tail(WHITELIST_HISTORY_FILE, int(params.get("limit", 15)))}


def action_restart_service(params: dict[str, Any], uid: int) -> dict[str, Any]:
    target = str(params.get("service", "")).strip()
    settings = parse_kv_file(SETTINGS_FILE)
    dns_engine = settings.get("DNS_ENGINE", "oxidns")
    if dns_engine not in ("oxidns", "adguardhome"):
        dns_engine = "oxidns"

    if target == "stack":
        units = [dns_engine, "xray", "caddy"]
    elif target in ALLOWED_SERVICES:
        units = [target]
    else:
        write_audit(uid, "restart_service", "DENIED", f"disallowed_service={target}")
        return {"ok": False, "error": f"Service '{target}' is not in the allowed list."}

    # Self-restart of smartdns-tg-bot must be asynchronous so reply can reach Telegram first
    if units == ["smartdns-tg-bot"]:
        write_audit(uid, "restart_service", "OK", "scheduled=smartdns-tg-bot")
        subprocess.Popen(
            ["systemd-run", "--on-active=2s", "--unit=smartdns-tgbot-restart", "/bin/systemctl", "restart", "smartdns-tg-bot.service"],
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            shell=False,
        )
        return {"ok": True, "restarted": units, "states": {"smartdns-tg-bot": "restarting"}}

    with CtlLock():
        states: dict[str, str] = {}
        for u in units:
            rc, _, err = run_cmd(["systemctl", "restart", u], timeout=25)
            if rc != 0:
                write_audit(uid, "restart_service", "FAIL", f"unit={u} err={err.strip()}")
                return {"ok": False, "error": f"Failed to restart {u}: {scrub_secrets(err.strip())[:160]}"}
            _, out_st, _ = run_cmd(["systemctl", "is-active", u], timeout=5)
            states[u] = out_st.strip() or "unknown"
        write_audit(uid, "restart_service", "OK", f"units={','.join(units)}")
        return {"ok": True, "restarted": units, "states": states}


def action_get_logs(params: dict[str, Any], uid: int) -> dict[str, Any]:
    log_name = str(params.get("log", "audit.log")).strip()
    lines_cnt = max(5, min(int(params.get("lines", 30)), 60))
    if log_name not in ALLOWED_LOG_FILES:
        return {"ok": False, "error": "Log file is not in allowlist"}
    path = ALLOWED_LOG_FILES[log_name]
    if not path.is_file():
        return {"ok": True, "log": log_name, "lines": [], "note": "Log file is empty or not created yet."}
    try:
        all_lines = path.read_text(encoding="utf-8", errors="replace").splitlines()
        tail = [scrub_secrets(l)[:260] for l in all_lines[-lines_cnt:]]
    except OSError as exc:
        return {"ok": False, "error": str(exc)}
    write_audit(uid, "get_logs", "OK", f"log={log_name} lines={len(tail)}")
    return {"ok": True, "log": log_name, "lines": tail}


def action_run_diagnostics(_params: dict[str, Any], uid: int) -> dict[str, Any]:
    """Read-only, non-destructive diagnostics."""
    checks: list[dict[str, Any]] = []
    settings = parse_kv_file(SETTINGS_FILE)
    dns_engine = settings.get("DNS_ENGINE", "oxidns")
    if dns_engine not in ("oxidns", "adguardhome"):
        dns_engine = "oxidns"

    for svc in (dns_engine, "xray", "caddy", "doh-ipset-watcher", "dot-ipset-watcher"):
        rc, out, _ = run_cmd(["systemctl", "is-active", svc], timeout=5)
        checks.append({"name": f"service:{svc}", "ok": rc == 0 and out.strip() == "active", "detail": out.strip() or "inactive"})

    caddy_bin = next((p for p in ("/usr/bin/caddy", "/usr/local/bin/caddy") if os.path.isfile(p) and os.access(p, os.X_OK)), "/usr/bin/caddy")
    rc_cd, _, err_cd = run_cmd([caddy_bin, "validate", "--config", "/etc/caddy/Caddyfile", "--adapter", "caddyfile"], timeout=10)
    checks.append({"name": "caddy validate", "ok": rc_cd == 0, "detail": "ok" if rc_cd == 0 else scrub_secrets(err_cd.strip())[:140]})

    if XRAY_BIN.is_file() and XRAY_CONF_DIR.is_dir():
        rc_xr, _, err_xr = run_cmd([str(XRAY_BIN), "run", "-test", "-confdir", str(XRAY_CONF_DIR)], timeout=10)
        checks.append({"name": "xray -test", "ok": rc_xr == 0, "detail": "ok" if rc_xr == 0 else scrub_secrets(err_xr.strip())[:140]})

    rc_ip, _, _ = run_cmd(["ipset", "list", "smartdns_clients", "-name"], timeout=5)
    checks.append({"name": "ipset:smartdns_clients", "ok": rc_ip == 0, "detail": "ok" if rc_ip == 0 else "missing"})

    rc_fw, _, _ = run_cmd(["iptables", "-t", "nat", "-C", "PREROUTING", "-j", "SMARTDNS_PREROUTING"], timeout=5)
    checks.append({"name": "iptables:SMARTDNS_PREROUTING", "ok": rc_fw == 0, "detail": "active" if rc_fw == 0 else "missing"})

    rc_dig, out_dig, _ = run_cmd(["dig", "+time=2", "+tries=1", "+short", "@127.0.0.1", "-p", "5353", "example.com", "A"], timeout=5)
    first_ip = out_dig.splitlines()[0].strip() if out_dig.splitlines() else ""
    checks.append({"name": "dns:example.com", "ok": rc_dig == 0 and bool(first_ip), "detail": first_ip or "no answer"})

    write_audit(uid, "run_diagnostics", "OK", f"passed={sum(1 for c in checks if c['ok'])}/{len(checks)}")
    return {"ok": True, "checks": checks}


def action_get_bot_config(_params: dict[str, Any], _uid: int) -> dict[str, Any]:
    cfg = load_bot_config()
    return {
        "ok": True,
        "primary_admin_id": cfg.get("primary_admin_id", 0),
        "owner_only": bool(cfg.get("owner_only", True)),
        "allowed_user_ids": sorted(get_authorized_user_ids(cfg)),
        "language": cfg.get("language", "ru"),
        "enabled_modules": cfg.get("enabled_modules", {}),
        "limits": {
            "max_file_bytes": cfg.get("max_file_bytes", 262144),
            "max_batch_domains": cfg.get("max_batch_domains", 500),
            "confirm_ttl_sec": cfg.get("confirm_ttl_sec", 300),
        },
    }


def action_update_bot_config(params: dict[str, Any], uid: int) -> dict[str, Any]:
    op = str(params.get("op", "")).strip()
    with CtlLock():
        cfg = load_bot_config()
        primary_id = int(cfg.get("primary_admin_id", 0))
        admins = [int(x) for x in cfg.get("allowed_user_ids", []) if isinstance(x, int) or str(x).isdigit()]
        if primary_id and primary_id not in admins:
            admins.insert(0, primary_id)

        if op in ("add_admin", "remove_admin") and bool(cfg.get("owner_only", True)):
            return {"ok": False, "error": "Owner-only mode is active: only the bot creator is authorized."}
        if op == "add_admin":
            if primary_id and uid != primary_id:
                return {"ok": False, "error": "Only the primary administrator can manage admin users."}
            raw_id = str(params.get("target_user_id", "")).strip()
            if not raw_id.isdigit() or int(raw_id) <= 0:
                return {"ok": False, "error": "Telegram User ID must be a positive integer."}
            new_id = int(raw_id)
            if new_id in admins:
                return {"ok": False, "error": f"User {new_id} is already an administrator."}
            if len(admins) >= 10:
                return {"ok": False, "error": "Maximum 10 administrators allowed."}
            admins.append(new_id)
            cfg["allowed_user_ids"] = admins
            detail = f"add_admin={new_id}"
        elif op == "remove_admin":
            if primary_id and uid != primary_id:
                return {"ok": False, "error": "Only the primary administrator can manage admin users."}
            raw_id = str(params.get("target_user_id", "")).strip()
            if not raw_id.isdigit():
                return {"ok": False, "error": "Invalid User ID."}
            rem_id = int(raw_id)
            if rem_id == primary_id:
                return {"ok": False, "error": "Cannot remove the primary administrator."}
            if rem_id not in admins:
                return {"ok": False, "error": f"User {rem_id} is not in admin list."}
            admins = [x for x in admins if x != rem_id]
            cfg["allowed_user_ids"] = admins
            detail = f"remove_admin={rem_id}"
        elif op == "toggle_module":
            mod = str(params.get("module", "")).strip()
            if mod not in ALL_MODULES:
                return {"ok": False, "error": "Unknown module"}
            mods = dict(cfg.get("enabled_modules", {}))
            mods[mod] = not bool(mods.get(mod, True))
            cfg["enabled_modules"] = mods
            detail = f"module={mod}:{mods[mod]}"
        else:
            return {"ok": False, "error": "Unsupported config operation"}

        backup_file(BOT_CONFIG_FILE, "bot-config")
        atomic_write_text(
            BOT_CONFIG_FILE,
            json.dumps(cfg, indent=2, ensure_ascii=False) + "\n",
            mode=0o640,
            owner_user="root",
            owner_group=BOT_SYSTEM_USER,
        )
        write_audit(uid, "update_bot_config", "OK", detail)
        return {"ok": True, "config": action_get_bot_config({}, uid)}


def action_get_audit_log(params: dict[str, Any], _uid: int) -> dict[str, Any]:
    return {"ok": True, "items": read_jsonl_tail(BOT_AUDIT_LOG, int(params.get("limit", 20)))}


ACTION_TABLE = {
    "ping": action_ping,
    "get_status": action_get_status,
    "get_links": action_get_links,
    "list_domains": action_list_domains,
    "preview_domains": action_preview_domains,
    "apply_domains": action_apply_domains,
    "remove_custom_domains": action_remove_custom_domains,
    "export_domains": action_export_domains,
    "check_domain_dns": action_check_domain_dns,
    "check_domain_proxy": action_check_domain_proxy,
    "get_domain_history": action_get_domain_history,
    "list_whitelist": action_list_whitelist,
    "preview_whitelist_ips": action_preview_whitelist_ips,
    "apply_whitelist_ips": action_apply_whitelist_ips,
    "remove_whitelist_ip": action_remove_whitelist_ip,
    "export_whitelist": action_export_whitelist,
    "get_whitelist_history": action_get_whitelist_history,
    "restart_service": action_restart_service,
    "get_logs": action_get_logs,
    "run_diagnostics": action_run_diagnostics,
    "get_bot_config": action_get_bot_config,
    "update_bot_config": action_update_bot_config,
    "get_audit_log": action_get_audit_log,
}


def dispatch_request(req: dict[str, Any]) -> dict[str, Any]:
    action = str(req.get("action", "")).strip()
    params = req.get("params") if isinstance(req.get("params"), dict) else {}
    uid = req.get("user_id", 0)
    try:
        uid_int = int(uid)
    except (ValueError, TypeError):
        return {"ok": False, "error": "Invalid user_id"}

    if action not in ACTION_TABLE:
        write_audit(uid_int, action or "empty", "DENIED", "unknown_action")
        return {"ok": False, "error": "Action not allowed"}

    # Defense-in-depth: re-verify Telegram user_id against config.json on backend too (except CLI local ping uid=0)
    if action != "ping" or uid_int != 0:
        cfg = load_bot_config()
        allowed = get_authorized_user_ids(cfg)
        if uid_int not in allowed:
            write_audit(uid_int, action, "DENIED", "unauthorized_user_id")
            return {"ok": False, "error": "Unauthorized user"}

    try:
        return ACTION_TABLE[action](params, uid_int)
    except Exception as exc:
        write_audit(uid_int, action, "ERROR", str(exc))
        return {"ok": False, "error": scrub_secrets(str(exc))}


def main() -> int:
    ok_peer, peer_info = verify_peer_credentials()
    if not ok_peer:
        sys.stdout.write(json.dumps({"ok": False, "error": peer_info}) + "\n")
        sys.stdout.flush()
        return 1

    raw = sys.stdin.buffer.read(MAX_REQUEST_BYTES + 1)
    if len(raw) > MAX_REQUEST_BYTES:
        sys.stdout.write(json.dumps({"ok": False, "error": "Request exceeds size limit"}) + "\n")
        sys.stdout.flush()
        return 1

    try:
        req = json.loads(raw.decode("utf-8"))
        if not isinstance(req, dict):
            raise ValueError("JSON root must be an object")
    except Exception as exc:
        sys.stdout.write(json.dumps({"ok": False, "error": f"Malformed request: {exc}"}) + "\n")
        sys.stdout.flush()
        return 1

    resp = dispatch_request(req)
    sys.stdout.write(json.dumps(resp, ensure_ascii=False) + "\n")
    sys.stdout.flush()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
EOF_SMARTDNS_TGBOT_CTL_PY

    cat > "${tmp_bot}" <<'EOF_SMARTDNS_TGBOT_BOT_PY'
#!/usr/bin/env python3
"""Unprivileged Telegram Bot daemon for SmartDNS (v5.0.0-stealth).
Runs as smartdns-tgbot with NoNewPrivileges=true.
Uses HTTPS long polling (0 open inbound ports) and communicates with root ctl.py
exclusively via the local Unix socket /run/smartdns-tg-ctl/ctl.sock.
"""

from __future__ import annotations

import html
import json
import logging
import os
import re
import secrets
import signal
import socket
import ssl
import sys
import tempfile
import time
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path
from typing import Any

# ------------------------------ Configuration Paths ------------------------------
BOT_ETC_DIR = Path(os.environ.get("TGBOT_ETC_DIR", "/etc/smartdns-tgbot"))
BOT_CONFIG_FILE = BOT_ETC_DIR / "config.json"
BOT_TOKEN_FILE = BOT_ETC_DIR / "token.env"
BOT_TMP_DIR = Path(os.environ.get("TGBOT_TMP_DIR", "/var/lib/smartdns-tgbot/tmp"))
BOT_LOG_FILE = Path(os.environ.get("TGBOT_LOG_FILE", "/var/log/smartdns-tgbot/bot.log"))
CTL_SOCKET_PATH = os.environ.get("TGBOT_CTL_SOCKET", "/run/smartdns-tg-ctl/ctl.sock")

TG_API_BASE = "https://api.telegram.org"
TOKEN_MASK_RE = re.compile(r"\b\d{6,12}:[A-Za-z0-9_-]{20,}\b")
SPLIT_RE = re.compile(r"[,;\s]+")

STOP_REQUESTED = False


def _handle_signal(_signum: int, _frame: Any) -> None:
    global STOP_REQUESTED
    STOP_REQUESTED = True


# ------------------------------ Secret-Safe Logging ------------------------------
class TokenScrubFilter(logging.Filter):
    def __init__(self, token: str) -> None:
        super().__init__()
        self._token = token

    def filter(self, record: logging.LogRecord) -> bool:
        msg = record.getMessage()
        if self._token:
            msg = msg.replace(self._token, "[REDACTED_TG_TOKEN]")
        msg = TOKEN_MASK_RE.sub("[REDACTED_TG_TOKEN]", msg)
        record.msg = msg
        record.args = ()
        return True


def setup_logger(token: str) -> logging.Logger:
    logger = logging.getLogger("smartdns-tgbot")
    logger.setLevel(logging.INFO)
    logger.handlers.clear()
    fmt = logging.Formatter("[%(asctime)s] [%(levelname)s] %(message)s", "%Y-%m-%d %H:%M:%S")
    scrub = TokenScrubFilter(token)

    sh = logging.StreamHandler(sys.stderr)
    sh.setFormatter(fmt)
    sh.addFilter(scrub)
    logger.addHandler(sh)

    try:
        BOT_LOG_FILE.parent.mkdir(parents=True, exist_ok=True)
        fh = logging.FileHandler(str(BOT_LOG_FILE), encoding="utf-8")
        fh.setFormatter(fmt)
        fh.addFilter(scrub)
        logger.addHandler(fh)
    except OSError:
        pass
    return logger


def load_bot_token() -> str:
    if not BOT_TOKEN_FILE.is_file():
        raise RuntimeError(f"Token file missing: {BOT_TOKEN_FILE}")
    for line in BOT_TOKEN_FILE.read_text(encoding="utf-8").splitlines():
        s = line.strip()
        if s.startswith("TELEGRAM_BOT_TOKEN="):
            val = s.split("=", 1)[1].strip().strip('"').strip("'")
            if val:
                return val
    raise RuntimeError("TELEGRAM_BOT_TOKEN not found in token.env")


# ------------------------------ Text & File Parsing ------------------------------
def parse_domain_text(text: str) -> list[str]:
    """Parse domains from newline / comma / semicolon separated text, ignoring comments and blank lines."""
    items: list[str] = []
    for raw_line in text.splitlines():
        line = raw_line.split("#", 1)[0].strip()
        if not line:
            continue
        for tok in SPLIT_RE.split(line):
            tok = tok.strip()
            if tok:
                items.append(tok)
    return items


def parse_ip_text(text: str) -> list[str]:
    items: list[str] = []
    for raw_line in text.splitlines():
        line = raw_line.split("#", 1)[0].strip()
        if not line:
            continue
        for tok in SPLIT_RE.split(line):
            tok = tok.strip()
            if tok:
                items.append(tok)
    return items


def decode_and_validate_txt_bytes(raw_bytes: bytes, max_bytes: int) -> tuple[bool, str]:
    """Strict validation of uploaded .txt file content (size, non-binary, UTF-8 + BOM)."""
    if not raw_bytes:
        return False, "File is empty."
    if len(raw_bytes) > max_bytes:
        return False, f"File exceeds size limit ({max_bytes // 1024} KB)."
    if b"\x00" in raw_bytes:
        return False, "Binary content detected (NUL bytes)."
    # Reject common archive/executable magic headers even if renamed to .txt
    magic_sigs = (b"PK\x03\x04", b"\x1f\x8b", b"BZh", b"\xfd7zXZ\x00", b"\x7fELF", b"MZ", b"%PDF-")
    if any(raw_bytes.startswith(sig) for sig in magic_sigs):
        return False, "Unsupported binary or archive format."
    try:
        text = raw_bytes.decode("utf-8-sig")
    except UnicodeDecodeError:
        return False, "Invalid encoding: file must be valid UTF-8 text."
    # Check excessive non-printable control characters
    bad_ctrl = sum(1 for ch in text if ord(ch) < 32 and ch not in ("\n", "\r", "\t"))
    if bad_ctrl > 0:
        return False, "Unsupported control characters detected in file."
    return True, text


# ------------------------------ Backend IPC Client ------------------------------
class CtlClient:
    def __init__(self, sock_path: str = CTL_SOCKET_PATH) -> None:
        self.sock_path = sock_path

    def call(self, user_id: int, action: str, params: dict[str, Any] | None = None, timeout: int = 95) -> dict[str, Any]:
        payload = json.dumps({"user_id": int(user_id), "action": action, "params": params or {}}, ensure_ascii=False).encode("utf-8")
        sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        sock.settimeout(timeout)
        try:
            sock.connect(self.sock_path)
            sock.sendall(payload)
            sock.shutdown(socket.SHUT_WR)
            chunks: list[bytes] = []
            total = 0
            while True:
                buf = sock.recv(65536)
                if not buf:
                    break
                total += len(buf)
                if total > 4 * 1024 * 1024:
                    return {"ok": False, "error": "Backend response too large"}
                chunks.append(buf)
            raw = b"".join(chunks).decode("utf-8", errors="replace").strip()
            if not raw:
                return {"ok": False, "error": "Empty response from backend"}
            return json.loads(raw)
        except OSError as exc:
            return {"ok": False, "error": f"Backend socket unavailable: {exc}"}
        except json.JSONDecodeError:
            return {"ok": False, "error": "Invalid JSON from backend"}
        finally:
            sock.close()


# ------------------------------ Telegram Bot API Client ------------------------------
class TelegramAPI:
    def __init__(self, token: str, logger: logging.Logger) -> None:
        self._token = token
        self._logger = logger
        self._ssl_ctx = ssl.create_default_context()

    def _request(self, method: str, data: dict[str, Any] | None = None, timeout: int = 35) -> dict[str, Any]:
        url = f"{TG_API_BASE}/bot{self._token}/{method}"
        body = json.dumps(data).encode("utf-8") if data is not None else None
        headers = {"Content-Type": "application/json"} if body is not None else {}
        req = urllib.request.Request(url, data=body, headers=headers, method="POST" if body is not None else "GET")
        try:
            with urllib.request.urlopen(req, timeout=timeout, context=self._ssl_ctx) as resp:
                return json.loads(resp.read().decode("utf-8"))
        except urllib.error.HTTPError as exc:
            try:
                err_body = exc.read().decode("utf-8", errors="replace")
                parsed = json.loads(err_body)
                return {"ok": False, "error_code": exc.code, "description": parsed.get("description", str(exc))}
            except Exception:
                return {"ok": False, "error_code": exc.code, "description": f"HTTP {exc.code}"}
        except Exception as exc:
            safe_err = str(exc).replace(self._token, "[REDACTED]")
            return {"ok": False, "description": safe_err}

    def get_me(self) -> dict[str, Any]:
        return self._request("getMe", timeout=15)

    def get_updates(self, offset: int, timeout: int = 25) -> dict[str, Any]:
        return self._request(
            "getUpdates",
            {"offset": offset, "timeout": timeout, "allowed_updates": ["message", "callback_query"]},
            timeout=timeout + 10,
        )

    def send_message(self, chat_id: int, text: str, reply_markup: dict[str, Any] | None = None) -> dict[str, Any]:
        payload: dict[str, Any] = {
            "chat_id": chat_id,
            "text": text[:4096],
            "parse_mode": "HTML",
            "disable_web_page_preview": True,
        }
        if reply_markup:
            payload["reply_markup"] = reply_markup
        return self._request("sendMessage", payload, timeout=20)

    def edit_message(self, chat_id: int, msg_id: int, text: str, reply_markup: dict[str, Any] | None = None) -> dict[str, Any]:
        payload: dict[str, Any] = {
            "chat_id": chat_id,
            "message_id": msg_id,
            "text": text[:4096],
            "parse_mode": "HTML",
            "disable_web_page_preview": True,
        }
        if reply_markup:
            payload["reply_markup"] = reply_markup
        res = self._request("editMessageText", payload, timeout=20)
        if not res.get("ok") and "message is not modified" not in str(res.get("description", "")).lower():
            return self.send_message(chat_id, text, reply_markup)
        return res

    def answer_callback(self, callback_id: str, text: str = "", show_alert: bool = False) -> None:
        self._request(
            "answerCallbackQuery",
            {"callback_query_id": callback_id, "text": text[:180], "show_alert": show_alert},
            timeout=10,
        )

    def send_document_bytes(self, chat_id: int, filename: str, content_bytes: bytes, caption: str = "") -> dict[str, Any]:
        boundary = f"----SmartDnsTgBot{secrets.token_hex(12)}"
        parts: list[bytes] = []
        parts.append(f"--{boundary}\r\nContent-Disposition: form-data; name=\"chat_id\"\r\n\r\n{chat_id}\r\n".encode("utf-8"))
        if caption:
            parts.append(f"--{boundary}\r\nContent-Disposition: form-data; name=\"caption\"\r\n\r\n{caption[:1000]}\r\n".encode("utf-8"))
        parts.append(
            f"--{boundary}\r\nContent-Disposition: form-data; name=\"document\"; filename=\"{filename}\"\r\n"
            f"Content-Type: text/plain; charset=utf-8\r\n\r\n".encode("utf-8")
            + content_bytes
            + b"\r\n"
        )
        parts.append(f"--{boundary}--\r\n".encode("utf-8"))
        body = b"".join(parts)

        url = f"{TG_API_BASE}/bot{self._token}/sendDocument"
        req = urllib.request.Request(
            url,
            data=body,
            headers={"Content-Type": f"multipart/form-data; boundary={boundary}"},
            method="POST",
        )
        try:
            with urllib.request.urlopen(req, timeout=30, context=self._ssl_ctx) as resp:
                return json.loads(resp.read().decode("utf-8"))
        except Exception as exc:
            return {"ok": False, "description": str(exc).replace(self._token, "[REDACTED]")}

    def download_file_safely(self, file_id: str, max_bytes: int) -> tuple[bool, bytes | str]:
        info = self._request("getFile", {"file_id": file_id}, timeout=15)
        if not info.get("ok"):
            return False, f"Telegram getFile failed: {info.get('description', 'unknown')}"
        result = info.get("result", {})
        file_path = str(result.get("file_path", ""))
        declared_size = int(result.get("file_size", 0) or 0)
        if not file_path or ".." in file_path or file_path.startswith("/"):
            return False, "Unsafe Telegram file path."
        if declared_size > max_bytes:
            return False, f"File exceeds limit ({max_bytes // 1024} KB)."

        BOT_TMP_DIR.mkdir(parents=True, exist_ok=True)
        try:
            os.chmod(BOT_TMP_DIR, 0o700)
        except OSError:
            pass

        fd, tmp_name = tempfile.mkstemp(prefix="upload-", suffix=".tmp", dir=str(BOT_TMP_DIR))
        tmp_path = Path(tmp_name)
        try:
            os.chmod(tmp_path, 0o600)
            url = f"{TG_API_BASE}/file/bot{self._token}/{file_path}"
            req = urllib.request.Request(url, method="GET")
            downloaded = 0
            with os.fdopen(fd, "wb") as out_fh:
                fd = -1
                with urllib.request.urlopen(req, timeout=25, context=self._ssl_ctx) as resp:
                    while True:
                        chunk = resp.read(16384)
                        if not chunk:
                            break
                        downloaded += len(chunk)
                        if downloaded > max_bytes:
                            return False, f"File exceeds size limit ({max_bytes // 1024} KB)."
                        out_fh.write(chunk)
            return True, tmp_path.read_bytes()
        except Exception as exc:
            return False, f"Download error: {str(exc).replace(self._token, '[REDACTED]')}"
        finally:
            if fd != -1:
                try:
                    os.close(fd)
                except OSError:
                    pass
            try:
                tmp_path.unlink(missing_ok=True)
            except OSError:
                pass


# ------------------------------ Core Bot Engine ------------------------------
class SmartDnsBot:
    def __init__(self, api: TelegramAPI, ctl: CtlClient, logger: logging.Logger) -> None:
        self.api = api
        self.ctl = ctl
        self.logger = logger
        self._cfg_mtime: float = -1.0
        self.cfg: dict[str, Any] = {}
        self.user_states: dict[int, dict[str, Any]] = {}
        self.pending_ops: dict[str, dict[str, Any]] = {}
        self.reload_config()

    def reload_config(self) -> None:
        try:
            st = BOT_CONFIG_FILE.stat()
            if st.st_mtime == self._cfg_mtime:
                return
            loaded = json.loads(BOT_CONFIG_FILE.read_text(encoding="utf-8"))
            if isinstance(loaded, dict):
                self.cfg = loaded
                self._cfg_mtime = st.st_mtime
        except Exception as exc:
            self.logger.error("Failed to load config.json: %s", exc)

    def is_authorized(self, user_id: int) -> bool:
        self.reload_config()
        primary_id = int(self.cfg.get("primary_admin_id") or 0)
        if bool(self.cfg.get("owner_only", True)):
            return primary_id > 0 and int(user_id) == primary_id
        allowed = {int(x) for x in self.cfg.get("allowed_user_ids", []) if str(x).isdigit() and int(x) > 0}
        if primary_id > 0:
            allowed.add(primary_id)
        return int(user_id) in allowed

    def module_enabled(self, module: str) -> bool:
        mods = self.cfg.get("enabled_modules", {})
        if not isinstance(mods, dict):
            return True
        return bool(mods.get(module, True))

    def lang(self) -> str:
        return "en" if str(self.cfg.get("language", "ru")).lower() == "en" else "ru"

    def tr(self, ru: str, en: str) -> str:
        return en if self.lang() == "en" else ru

    def cleanup_expired_ops(self) -> None:
        now = time.time()
        expired = [k for k, v in self.pending_ops.items() if now > v.get("expires_at", 0)]
        for k in expired:
            self.pending_ops.pop(k, None)

    def create_op(self, user_id: int, kind: str, data: dict[str, Any]) -> str:
        self.cleanup_expired_ops()
        ttl = int(self.cfg.get("confirm_ttl_sec", 300))
        op_id = secrets.token_hex(6)
        self.pending_ops[op_id] = {
            "user_id": int(user_id),
            "kind": kind,
            "data": data,
            "status": "pending",
            "expires_at": time.time() + max(30, ttl),
        }
        return op_id

    # ---- Keyboards ----
    def kb_main(self) -> dict[str, Any]:
        return {
            "inline_keyboard": [
                [{"text": self.tr("➕ Добавить домены", "➕ Add Domains"), "callback_data": "m:dom_menu"}],
                [{"text": self.tr("📋 Список проксируемых доменов", "📋 Proxied Domains"), "callback_data": "dom:list:all:1"}],
                [{"text": self.tr("🔗 Ссылки SmartDNS", "🔗 SmartDNS Links"), "callback_data": "m:links"}],
                [{"text": self.tr("🛡 Whitelist IP", "🛡 Whitelist IP"), "callback_data": "m:wl_menu"}],
                [{"text": self.tr("📊 Статус сервера", "📊 Server Status"), "callback_data": "m:status"}],
                [{"text": self.tr("⚙️ Управление", "⚙️ Management"), "callback_data": "m:mgmt"}],
            ]
        }

    def kb_cancel_home(self) -> dict[str, Any]:
        return {
            "inline_keyboard": [
                [
                    {"text": self.tr("❌ Отмена", "❌ Cancel"), "callback_data": "op:cancel"},
                    {"text": self.tr("🏠 Главное меню", "🏠 Main Menu"), "callback_data": "m:home"},
                ]
            ]
        }

    def kb_home_only(self) -> dict[str, Any]:
        return {"inline_keyboard": [[{"text": self.tr("🏠 Главное меню", "🏠 Main Menu"), "callback_data": "m:home"}]]}

    def show_home(self, chat_id: int, msg_id: int | None = None, notice: str = "") -> None:
        title = self.tr("<b>SmartDNS — Панель управления</b>", "<b>SmartDNS — Control Panel</b>")
        body = f"{notice}\n\n{title}" if notice else title
        if msg_id:
            self.api.edit_message(chat_id, msg_id, body, self.kb_main())
        else:
            self.api.send_message(chat_id, body, self.kb_main())

    # ---- Entry Point ----
    def handle_update(self, update: dict[str, Any]) -> None:
        self.reload_config()
        self.cleanup_expired_ops()

        if "callback_query" in update:
            cb = update["callback_query"]
            user = cb.get("from") or {}
            uid = int(user.get("id", 0) or 0)
            cb_id = str(cb.get("id", ""))
            chat_type = str(((cb.get("message") or {}).get("chat") or {}).get("type", "private"))
            if not self.is_authorized(uid) or (chat_type and chat_type != "private"):
                self.logger.warning("Unauthorized callback blocked: user_id=%s chat_type=%s", uid, chat_type)
                self.api.answer_callback(
                    cb_id,
                    self.tr("⛔ Отказано в авторизации. Доступ разрешён только создателю бота.", "⛔ Authorization denied. Owner access only."),
                    show_alert=True,
                )
                return
            self.handle_callback(cb, uid)
            return

        msg = update.get("message") or update.get("edited_message")
        if not msg:
            return
        user = msg.get("from") or {}
        uid = int(user.get("id", 0) or 0)
        chat = msg.get("chat") or {}
        chat_id = int(chat.get("id", 0) or 0)
        chat_type = str(chat.get("type", "private"))
        if not self.is_authorized(uid):
            self.logger.warning("Unauthorized message blocked: user_id=%s chat_type=%s", uid, chat_type)
            if chat_id and chat_type == "private":
                self.api.send_message(
                    chat_id,
                    self.tr(
                        "⛔ <b>Отказано в авторизации.</b>\nДоступ к этому боту разрешён только его создателю.",
                        "⛔ <b>Authorization denied.</b>\nAccess to this bot is restricted to its creator only.",
                    ),
                )
            return
        if chat_type and chat_type != "private":
            self.logger.warning("Non-private chat blocked: user_id=%s chat_type=%s", uid, chat_type)
            return
        self.handle_message(msg, uid, chat_id)

    # ---- Message Handler ----
    def handle_message(self, msg: dict[str, Any], uid: int, chat_id: int) -> None:
        if not self.is_authorized(uid):
            return
        text = str(msg.get("text", "") or "").strip()
        doc = msg.get("document")

        if text.startswith("/start") or text.startswith("/menu"):
            self.user_states.pop(uid, None)
            self.show_home(chat_id)
            return
        if text.startswith("/cancel"):
            self.user_states.pop(uid, None)
            self.show_home(chat_id, notice=self.tr("Операция отменена.", "Operation cancelled."))
            return

        state = self.user_states.get(uid)
        if not state:
            self.show_home(chat_id, notice=self.tr("Выберите действие в меню:", "Choose an action from the menu:"))
            return

        mode = state.get("mode", "")

        # Document upload (.txt domains)
        if doc is not None:
            if mode != "await_domain_file":
                self.api.send_message(
                    chat_id,
                    self.tr("Сначала выберите «📁 Загрузить файл (.txt)» в меню добавления доменов.", "Select '📁 Upload file (.txt)' first."),
                    self.kb_cancel_home(),
                )
                return
            self.process_domain_file_upload(uid, chat_id, doc)
            return

        if not text:
            self.api.send_message(chat_id, self.tr("Ожидается текстовый ввод.", "Text input expected."), self.kb_cancel_home())
            return

        if mode == "await_domain_single":
            items = parse_domain_text(text)
            if len(items) != 1:
                self.api.send_message(
                    chat_id,
                    self.tr("Введите ровно один домен (например: <code>example.com</code>) или используйте массовое добавление.", "Enter a single domain (e.g. <code>example.com</code>) or use batch add."),
                    self.kb_cancel_home(),
                )
                return
            self.user_states.pop(uid, None)
            self.present_domain_preview(uid, chat_id, items, source=self.tr("одиночный ввод", "single input"))
        elif mode == "await_domain_batch":
            items = parse_domain_text(text)
            if not items:
                self.api.send_message(chat_id, self.tr("Список пуст. Отправьте домены или нажмите Отмена.", "Empty list."), self.kb_cancel_home())
                return
            self.user_states.pop(uid, None)
            self.present_domain_preview(uid, chat_id, items, source=self.tr("текстовый список", "text list"))
        elif mode == "await_domain_file":
            self.api.send_message(
                chat_id,
                self.tr("Отправьте файл с расширением <code>.txt</code> как документ.", "Send a <code>.txt</code> file as a document."),
                self.kb_cancel_home(),
            )
        elif mode == "await_domain_search":
            self.user_states.pop(uid, None)
            self.render_domain_list(uid, chat_id, None, "all", 1, query=text)
        elif mode == "await_domain_remove":
            items = parse_domain_text(text)
            self.user_states.pop(uid, None)
            if not items:
                self.show_home(chat_id, notice=self.tr("Пустой ввод.", "Empty input."))
                return
            op_id = self.create_op(uid, "remove_domains", {"domains": items})
            preview = "\n".join(f"• <code>{html.escape(d)}</code>" for d in items[:20])
            more = f"\n... +{len(items) - 20}" if len(items) > 20 else ""
            kb = {
                "inline_keyboard": [
                    [{"text": self.tr(f"🗑 Удалить ({len(items)}) из custom-allow", f"🗑 Remove ({len(items)}) from custom-allow"), "callback_data": f"cf:yes:{op_id}"}],
                    [{"text": self.tr("❌ Отмена", "❌ Cancel"), "callback_data": f"cf:no:{op_id}"}],
                ]
            }
            self.api.send_message(chat_id, self.tr(f"<b>Подтвердите удаление доменов:</b>\n{preview}{more}", f"<b>Confirm domain removal:</b>\n{preview}{more}"), kb)
        elif mode == "await_domain_check":
            items = parse_domain_text(text)
            self.user_states.pop(uid, None)
            if not items:
                self.show_home(chat_id)
                return
            dom = items[0]
            res = self.ctl.call(uid, "check_domain_proxy", {"domain": dom})
            if not res.get("ok"):
                self.api.send_message(chat_id, f"❌ {html.escape(str(res.get('error', 'error')))}", self.kb_home_only())
                return
            status_icon = "✅" if res.get("proxied_ready") else "⚠️"
            msg_txt = (
                f"{status_icon} <b>DNS &amp; Proxy: <code>{html.escape(res['domain'])}</code></b>\n\n"
                f"• A: <code>{html.escape(', '.join(res.get('a_records') or ['-']))}</code>\n"
                f"• DNS -> Proxy IP: {'✅' if res.get('dns_spoofed') else '❌'}\n"
                f"• AAAA NODATA: {'✅' if res.get('aaaa_blocked') else '⚠️'}\n"
                f"• Xray routing JSON: {'✅' if res.get('in_xray_routing') else '❌'}\n"
                f"• Xray service: {'✅' if res.get('xray_active') else '❌'}"
            )
            self.api.send_message(chat_id, msg_txt, self.kb_home_only())
        elif mode in ("await_wl_single", "await_wl_batch"):
            ips = parse_ip_text(text)
            if mode == "await_wl_single" and len(ips) != 1:
                self.api.send_message(chat_id, self.tr("Введите один IPv4 или IPv6 адрес.", "Enter a single IPv4 or IPv6 address."), self.kb_cancel_home())
                return
            self.user_states.pop(uid, None)
            self.present_whitelist_preview(uid, chat_id, ips)
        elif mode == "await_wl_remove":
            ips = parse_ip_text(text)
            self.user_states.pop(uid, None)
            if len(ips) != 1:
                self.show_home(chat_id, notice=self.tr("Укажите ровно один IP-адрес.", "Specify exactly one IP."))
                return
            op_id = self.create_op(uid, "remove_wl_ip", {"ip": ips[0]})
            kb = {
                "inline_keyboard": [
                    [{"text": self.tr(f"🗑 Удалить {ips[0]}", f"🗑 Remove {ips[0]}"), "callback_data": f"cf:yes:{op_id}"}],
                    [{"text": self.tr("❌ Отмена", "❌ Cancel"), "callback_data": f"cf:no:{op_id}"}],
                ]
            }
            self.api.send_message(chat_id, self.tr(f"Удалить IP <code>{html.escape(ips[0])}</code> из whitelist?", f"Remove IP <code>{html.escape(ips[0])}</code> from whitelist?"), kb)
        elif mode == "await_wl_search":
            self.user_states.pop(uid, None)
            self.render_whitelist(uid, chat_id, None, query=text)
        elif mode == "await_admin_add":
            self.user_states.pop(uid, None)
            res = self.ctl.call(uid, "update_bot_config", {"op": "add_admin", "target_user_id": text})
            if res.get("ok"):
                self.reload_config()
                self.show_home(chat_id, notice=self.tr(f"✅ Администратор <code>{html.escape(text)}</code> добавлен.", f"✅ Admin <code>{html.escape(text)}</code> added."))
            else:
                self.api.send_message(chat_id, f"❌ {html.escape(str(res.get('error', 'error')))}", self.kb_home_only())
        elif mode == "await_admin_remove":
            self.user_states.pop(uid, None)
            res = self.ctl.call(uid, "update_bot_config", {"op": "remove_admin", "target_user_id": text})
            if res.get("ok"):
                self.reload_config()
                self.show_home(chat_id, notice=self.tr(f"✅ Администратор <code>{html.escape(text)}</code> удалён.", f"✅ Admin <code>{html.escape(text)}</code> removed."))
            else:
                self.api.send_message(chat_id, f"❌ {html.escape(str(res.get('error', 'error')))}", self.kb_home_only())
        else:
            self.user_states.pop(uid, None)
            self.show_home(chat_id)

    # ---- Domain File Upload & Preview ----
    def process_domain_file_upload(self, uid: int, chat_id: int, doc: dict[str, Any]) -> None:
        if not self.module_enabled("domains"):
            self.show_home(chat_id, notice=self.tr("Модуль доменов отключён.", "Domains module is disabled."))
            return
        fname = str(doc.get("file_name", "") or "")
        file_id = str(doc.get("file_id", "") or "")
        file_size = int(doc.get("file_size", 0) or 0)
        max_bytes = int(self.cfg.get("max_file_bytes", 262144))

        if not fname.lower().endswith(".txt"):
            self.api.send_message(
                chat_id,
                self.tr("❌ Поддерживаются только текстовые файлы <code>.txt</code>.", "❌ Only <code>.txt</code> files are supported."),
                self.kb_cancel_home(),
            )
            return
        if file_size > max_bytes:
            self.api.send_message(
                chat_id,
                self.tr(f"❌ Файл слишком большой ({file_size // 1024} КБ). Лимит: {max_bytes // 1024} КБ.", f"❌ File too large. Limit: {max_bytes // 1024} KB."),
                self.kb_cancel_home(),
            )
            return

        ok_dl, dl_data = self.api.download_file_safely(file_id, max_bytes)
        if not ok_dl or not isinstance(dl_data, bytes):
            self.api.send_message(chat_id, f"❌ {html.escape(str(dl_data))}", self.kb_cancel_home())
            return

        ok_txt, text_or_err = decode_and_validate_txt_bytes(dl_data, max_bytes)
        if not ok_txt:
            self.api.send_message(chat_id, f"❌ {html.escape(text_or_err)}", self.kb_cancel_home())
            return

        items = parse_domain_text(text_or_err)
        if not items:
            self.api.send_message(chat_id, self.tr("❌ В файле не найдено ни одной записи.", "❌ No entries found in file."), self.kb_cancel_home())
            return

        self.user_states.pop(uid, None)
        self.present_domain_preview(uid, chat_id, items, source=fname[:64])

    def present_domain_preview(self, uid: int, chat_id: int, items: list[str], source: str) -> None:
        res = self.ctl.call(uid, "preview_domains", {"domains": items})
        if not res.get("ok"):
            self.api.send_message(chat_id, f"❌ {html.escape(str(res.get('error', 'error')))}", self.kb_home_only())
            return
        rep = res["report"]
        to_add = rep["to_add"]
        op_id = self.create_op(uid, "add_domains", {"report": rep, "source": source})

        msg_txt = self.tr(
            f"📋 <b>Результат проверки списка</b>\n\n"
            f"Источник: <code>{html.escape(source)}</code>\n\n"
            f"Получено записей: <b>{rep['received']}</b>\n"
            f"Корректных доменов: <b>{rep['valid_total']}</b>\n"
            f"Дубликатов в списке: <b>{rep['duplicates_count']}</b>\n"
            f"Уже присутствуют: <b>{rep['already_present_count']}</b>\n"
            f"Системные исключения: <b>{rep['excluded_count']}</b>\n"
            f"Некорректных записей: <b>{rep['invalid_count']}</b>\n\n"
            f"Будет добавлено: <b>{rep['to_add_count']}</b>",
            f"📋 <b>Domain List Check Result</b>\n\n"
            f"Source: <code>{html.escape(source)}</code>\n\n"
            f"Received entries: <b>{rep['received']}</b>\n"
            f"Valid domains: <b>{rep['valid_total']}</b>\n"
            f"Duplicates in input: <b>{rep['duplicates_count']}</b>\n"
            f"Already present: <b>{rep['already_present_count']}</b>\n"
            f"System exclusions: <b>{rep['excluded_count']}</b>\n"
            f"Invalid entries: <b>{rep['invalid_count']}</b>\n\n"
            f"Will be added: <b>{rep['to_add_count']}</b>",
        )

        rows: list[list[dict[str, str]]] = []
        if rep["to_add_count"] > 0:
            rows.append([{"text": self.tr("📋 Просмотреть добавляемые", "📋 View domains to add"), "callback_data": f"pv:{op_id}:add:1"}])
        if rep["invalid_count"] > 0 or rep["already_present_count"] > 0:
            rows.append([{"text": self.tr("⚠️ Некорректные / существующие", "⚠️ Invalid / existing"), "callback_data": f"pv:{op_id}:issues:1"}])
        if rep["to_add_count"] > 0:
            rows.append([{"text": self.tr(f"✅ Добавить {rep['to_add_count']} доменов", f"✅ Add {rep['to_add_count']} domains"), "callback_data": f"cf:yes:{op_id}"}])
        rows.append([{"text": self.tr("❌ Отмена", "❌ Cancel"), "callback_data": f"cf:no:{op_id}"}])
        self.api.send_message(chat_id, msg_txt, {"inline_keyboard": rows})

    def present_whitelist_preview(self, uid: int, chat_id: int, ips: list[str]) -> None:
        res = self.ctl.call(uid, "preview_whitelist_ips", {"ips": ips})
        if not res.get("ok"):
            self.api.send_message(chat_id, f"❌ {html.escape(str(res.get('error', 'error')))}", self.kb_home_only())
            return
        rep = res["report"]
        op_id = self.create_op(uid, "add_wl_ips", {"ips": [x["ip"] for x in rep["to_add"]]})

        lines = [self.tr("🛡 <b>Проверка IP для Whitelist</b>\n", "🛡 <b>Whitelist IP Check</b>\n")]
        lines.append(self.tr(f"Будет добавлено: <b>{rep['to_add_count']}</b>", f"To add: <b>{rep['to_add_count']}</b>"))
        for item in rep["to_add"][:15]:
            lines.append(f"• <code>{html.escape(item['ip'])}</code> ({item['family'].upper()})")
        if rep["already_present_count"]:
            lines.append(self.tr(f"\nУже в whitelist: <b>{rep['already_present_count']}</b> ({', '.join(rep['already_present'][:5])})", f"\nAlready present: <b>{rep['already_present_count']}</b>"))
        if rep["invalid_count"]:
            inv_s = ", ".join(f"{html.escape(x['raw'])} ({html.escape(x['reason'])})" for x in rep["invalid"][:5])
            lines.append(self.tr(f"\nНекорректные ({rep['invalid_count']}): {inv_s}", f"\nInvalid ({rep['invalid_count']}): {inv_s}"))

        rows: list[list[dict[str, str]]] = []
        if rep["to_add_count"] > 0:
            rows.append([{"text": self.tr(f"✅ Добавить ({rep['to_add_count']})", f"✅ Add ({rep['to_add_count']})"), "callback_data": f"cf:yes:{op_id}"}])
        rows.append([{"text": self.tr("❌ Отмена", "❌ Cancel"), "callback_data": f"cf:no:{op_id}"}])
        self.api.send_message(chat_id, "\n".join(lines), {"inline_keyboard": rows})

    # ---- Views ----
    def render_domain_list(self, uid: int, chat_id: int, msg_id: int | None, source: str, page: int, query: str = "") -> None:
        if not self.module_enabled("domains"):
            self.show_home(chat_id, msg_id, self.tr("Модуль доменов отключён.", "Domains module is disabled."))
            return
        res = self.ctl.call(uid, "list_domains", {"source": source, "page": page, "per_page": 25, "query": query})
        if not res.get("ok"):
            self.show_home(chat_id, msg_id, f"❌ {html.escape(str(res.get('error', 'error')))}")
            return
        total = res["total"]
        p_cur = res["page"]
        p_max = res["total_pages"]
        hdr = self.tr(
            f"📋 <b>Проксируемые домены</b> ({'пользовательские' if source == 'custom' else 'все активные'})\n"
            f"Всего: <b>{total}</b> (свои: {res['custom_total']}) | Стр. {p_cur}/{p_max}",
            f"📋 <b>Proxied Domains</b> ({source})\nTotal: <b>{total}</b> (custom: {res['custom_total']}) | Page {p_cur}/{p_max}",
        )
        if query:
            hdr += f"\n🔍 <code>{html.escape(query)}</code>"
        if not res["items"]:
            body = self.tr("\n\n<i>Список пуст.</i>", "\n\n<i>List is empty.</i>")
        else:
            lines = [f"{'★ ' if it['custom'] else '• '}<code>{html.escape(it['domain'])}</code>" for it in res["items"]]
            body = "\n\n" + "\n".join(lines)

        nav: list[dict[str, str]] = []
        if p_cur > 1 and not query:
            nav.append({"text": "◀️", "callback_data": f"dom:list:{source}:{p_cur - 1}"})
        if p_cur < p_max and not query:
            nav.append({"text": "▶️", "callback_data": f"dom:list:{source}:{p_cur + 1}"})
        rows: list[list[dict[str, str]]] = []
        if nav:
            rows.append(nav)
        other_src = "custom" if source == "all" else "all"
        rows.append([
            {"text": self.tr("★ Только свои", "★ Custom only") if other_src == "custom" else self.tr("🌐 Все домены", "🌐 All domains"), "callback_data": f"dom:list:{other_src}:1"},
            {"text": self.tr("🔍 Поиск", "🔍 Search"), "callback_data": "dom:search"},
        ])
        rows.append([
            {"text": self.tr("🔄 Обновить", "🔄 Refresh"), "callback_data": f"dom:list:{source}:{p_cur}"},
            {"text": self.tr("🏠 Главное меню", "🏠 Main Menu"), "callback_data": "m:home"},
        ])
        if msg_id:
            self.api.edit_message(chat_id, msg_id, hdr + body, {"inline_keyboard": rows})
        else:
            self.api.send_message(chat_id, hdr + body, {"inline_keyboard": rows})

    def render_links(self, uid: int, chat_id: int, msg_id: int | None) -> None:
        if not self.module_enabled("links"):
            self.show_home(chat_id, msg_id, self.tr("Модуль ссылок отключён.", "Links module is disabled."))
            return
        res = self.ctl.call(uid, "get_links")
        if not res.get("ok"):
            self.show_home(chat_id, msg_id, f"❌ {html.escape(str(res.get('error', 'error')))}")
            return
        if not res.get("configured"):
            txt = f"⚠️ {html.escape(str(res.get('reason', 'Not configured')))}"
        else:
            dot = res["dot"]
            doh = res["doh"]
            wa = res["web_auth"]
            dot_txt = (
                f"• Hostname: <code>{html.escape(dot['hostname'])}</code>\n"
                f"• Порт / TLS: <code>{dot['port']}/TCP</code> ({html.escape(dot['tls'])})\n"
                f"• Whitelist: <b>{'ON' if dot['whitelist_enabled'] else 'OFF'}</b> ({html.escape(dot['whitelist_mode'])})"
                if dot["configured"]
                else self.tr("• Не настроен", "• Not configured")
            )
            doh_txt = (
                f"• URL: <code>{html.escape(doh['url'])}</code>\n• Протокол: {html.escape(doh['protocol'])}"
                if doh["configured"]
                else self.tr("• Не настроен", "• Not configured")
            )
            wa_txt = (
                f"• URL: <code>{html.escape(wa['url'])}</code>\n"
                + self.tr("• Откройте ссылку в браузере для авторизации текущего IP на 24ч.", "• Open in browser to authorize current IP for 24h.")
                if wa["configured"]
                else self.tr("• Не настроена", "• Not configured")
            )
            txt = (
                self.tr("🔗 <b>Параметры подключения SmartDNS</b>\n<i>(нажмите на код для копирования)</i>\n\n", "🔗 <b>SmartDNS Connection Parameters</b>\n<i>(tap code to copy)</i>\n\n")
                + f"<b>DoT (DNS-over-TLS):</b>\n{dot_txt}\n\n"
                + f"<b>DoH (DNS-over-HTTPS):</b>\n{doh_txt}\n\n"
                + f"<b>{self.tr('Страница веб-авторизации', 'Web-Auth Page')}:</b>\n{wa_txt}"
            )
        kb = {"inline_keyboard": [[{"text": self.tr("🔄 Обновить", "🔄 Refresh"), "callback_data": "m:links"}, {"text": self.tr("🏠 Главное меню", "🏠 Main Menu"), "callback_data": "m:home"}]]}
        if msg_id:
            self.api.edit_message(chat_id, msg_id, txt, kb)
        else:
            self.api.send_message(chat_id, txt, kb)

    def render_whitelist(self, uid: int, chat_id: int, msg_id: int | None, query: str = "") -> None:
        if not self.module_enabled("whitelist"):
            self.show_home(chat_id, msg_id, self.tr("Модуль Whitelist отключён.", "Whitelist module is disabled."))
            return
        res = self.ctl.call(uid, "list_whitelist", {"query": query})
        if not res.get("ok"):
            self.show_home(chat_id, msg_id, f"❌ {html.escape(str(res.get('error', 'error')))}")
            return
        lines = [
            f"🛡 <b>Whitelist IP</b> (DoT: <b>{'ON' if res['enabled'] else 'OFF'}</b>, {html.escape(res['mode'])})",
        ]
        if query:
            lines.append(f"🔍 <code>{html.escape(query)}</code>")
        lines.append(f"\n<b>IPv4 ({len(res['ipv4'])}):</b>")
        if res["ipv4"]:
            for m in res["ipv4"][:25]:
                ttl_s = f" ({m['timeout']}s)" if m["timeout"] is not None else ""
                lines.append(f"• <code>{html.escape(m['ip'])}</code>{ttl_s}")
        else:
            lines.append("<i>—</i>")
        lines.append(f"\n<b>IPv6 ({len(res['ipv6'])}):</b>")
        if res["ipv6"]:
            for m in res["ipv6"][:15]:
                ttl_s = f" ({m['timeout']}s)" if m["timeout"] is not None else ""
                lines.append(f"• <code>{html.escape(m['ip'])}</code>{ttl_s}")
        else:
            lines.append("<i>—</i>")
        kb = {
            "inline_keyboard": [
                [{"text": self.tr("🔄 Обновить", "🔄 Refresh"), "callback_data": "wl:show"}, {"text": self.tr("⬅️ Назад", "⬅️ Back"), "callback_data": "m:wl_menu"}],
                [{"text": self.tr("🏠 Главное меню", "🏠 Main Menu"), "callback_data": "m:home"}],
            ]
        }
        if msg_id:
            self.api.edit_message(chat_id, msg_id, "\n".join(lines), kb)
        else:
            self.api.send_message(chat_id, "\n".join(lines), kb)

    def render_status(self, uid: int, chat_id: int, msg_id: int | None) -> None:
        if not self.module_enabled("status"):
            self.show_home(chat_id, msg_id, self.tr("Модуль статуса отключён.", "Status module is disabled."))
            return
        res = self.ctl.call(uid, "get_status")
        if not res.get("ok"):
            self.show_home(chat_id, msg_id, f"❌ {html.escape(str(res.get('error', 'error')))}")
            return
        svcs = res["services"]
        comp = res["components"]
        sys_i = res["system"]
        cert = res["certificate"]

        svc_lines = "\n".join(
            f"• {html.escape(k)}: {'🟢' if v == 'active' else '🔴'} <code>{html.escape(v)}</code>"
            for k, v in svcs.items()
        )
        cert_s = (
            f"<code>{html.escape(str(cert['not_after']))}</code> ({cert['days_left']}d)"
            if cert.get("not_after")
            else self.tr("не найден", "not found")
        )
        txt = (
            f"📊 <b>{self.tr('Статус SmartDNS и сервера', 'SmartDNS & Server Status')}</b>\n\n"
            f"• Engine: <code>{html.escape(res['dns_engine'])}</code> ({html.escape(res['profile'])})\n"
            f"• IPv4: <code>{html.escape(res['server_ipv4'] or '-')}</code> | Container: <code>{'yes' if res['container_mode'] else 'no'}</code>\n"
            f"• DoH: {'🟢' if comp['doh'] else '🔴'} | DoT: {'🟢' if comp['dot'] else '🔴'} | SNI Proxy: {'🟢' if comp['sni_proxy'] else '🔴'}\n\n"
            f"<b>{self.tr('Службы systemd', 'Systemd Services')}:</b>\n{svc_lines}\n\n"
            f"• {self.tr('Домены', 'Domains')}: <b>{res['domains']['active_total']}</b> ({self.tr('свои', 'custom')}: {res['domains']['custom_total']})\n"
            f"• Whitelist: IPv4=<b>{res['whitelist']['ipv4_count']}</b>, IPv6=<b>{res['whitelist']['ipv6_count']}</b>\n"
            f"• CPU load: <code>{sys_i['loadavg'][0]} / {sys_i['loadavg'][1]} / {sys_i['loadavg'][2]}</code> ({sys_i['cpu_cores']}c)\n"
            f"• RAM: <code>{sys_i['ram_used_mb']} / {sys_i['ram_total_mb']} MB</code>\n"
            f"• Disk free: <code>{sys_i['disk_free_gb']} / {sys_i['disk_total_gb']} GB</code>\n"
            f"• TLS cert: {cert_s}"
        )
        kb = {"inline_keyboard": [[{"text": self.tr("🔄 Обновить", "🔄 Refresh"), "callback_data": "m:status"}, {"text": self.tr("🏠 Главное меню", "🏠 Main Menu"), "callback_data": "m:home"}]]}
        if msg_id:
            self.api.edit_message(chat_id, msg_id, txt, kb)
        else:
            self.api.send_message(chat_id, txt, kb)

    # ---- Callback Handler ----
    def handle_callback(self, cb: dict[str, Any], uid: int) -> None:
        if not self.is_authorized(uid):
            return
        cb_id = str(cb.get("id", ""))
        data = str(cb.get("data", ""))
        msg = cb.get("message") or {}
        chat_id = int((msg.get("chat") or {}).get("id", 0) or 0)
        msg_id = int(msg.get("message_id", 0) or 0)
        self.api.answer_callback(cb_id)

        if data == "m:home":
            self.user_states.pop(uid, None)
            self.show_home(chat_id, msg_id)
            return
        if data == "op:cancel":
            self.user_states.pop(uid, None)
            self.show_home(chat_id, msg_id, self.tr("Операция отменена.", "Operation cancelled."))
            return

        # Menus
        if data == "m:dom_menu":
            if not self.module_enabled("domains"):
                self.show_home(chat_id, msg_id, self.tr("Модуль доменов отключён.", "Domains module is disabled."))
                return
            kb = {
                "inline_keyboard": [
                    [{"text": self.tr("🔹 Добавить один домен", "🔹 Add single domain"), "callback_data": "dom:add_one"}],
                    [{"text": self.tr("📝 Добавить списком (текст)", "📝 Add text list"), "callback_data": "dom:add_batch"}],
                    [{"text": self.tr("📁 Загрузить файл со списком доменов", "📁 Upload domains file (.txt)"), "callback_data": "dom:add_file"}],
                    [
                        {"text": self.tr("🗑 Удалить домены", "🗑 Remove domains"), "callback_data": "dom:rm"},
                        {"text": self.tr("🔍 Проверка DNS/Прокси", "🔍 DNS/Proxy Check"), "callback_data": "dom:check"},
                    ],
                    [
                        {"text": self.tr("📤 Экспорт / Бэкап", "📤 Export / Backup"), "callback_data": "dom:export"},
                        {"text": self.tr("📜 История", "📜 History"), "callback_data": "dom:hist"},
                    ],
                    [{"text": self.tr("🏠 Главное меню", "🏠 Main Menu"), "callback_data": "m:home"}],
                ]
            }
            self.api.edit_message(chat_id, msg_id, self.tr("<b>Управление проксируемыми доменами</b>", "<b>Proxied Domains Management</b>"), kb)
            return

        if data == "m:links":
            self.render_links(uid, chat_id, msg_id)
            return

        if data == "m:status":
            self.render_status(uid, chat_id, msg_id)
            return

        if data == "m:wl_menu":
            if not self.module_enabled("whitelist"):
                self.show_home(chat_id, msg_id, self.tr("Модуль Whitelist отключён.", "Whitelist module is disabled."))
                return
            kb = {
                "inline_keyboard": [
                    [{"text": self.tr("📋 Показать текущий Whitelist", "📋 Show Whitelist"), "callback_data": "wl:show"}],
                    [
                        {"text": self.tr("➕ Добавить IP", "➕ Add IP"), "callback_data": "wl:add_one"},
                        {"text": self.tr("📝 Массовое добавление", "📝 Batch Add"), "callback_data": "wl:add_batch"},
                    ],
                    [
                        {"text": self.tr("➖ Удалить IP", "➖ Remove IP"), "callback_data": "wl:rm"},
                        {"text": self.tr("🔍 Поиск IP", "🔍 Search IP"), "callback_data": "wl:search"},
                    ],
                    [
                        {"text": self.tr("📤 Экспорт", "📤 Export"), "callback_data": "wl:export"},
                        {"text": self.tr("📜 История", "📜 History"), "callback_data": "wl:hist"},
                    ],
                    [{"text": self.tr("🏠 Главное меню", "🏠 Main Menu"), "callback_data": "m:home"}],
                ]
            }
            self.api.edit_message(chat_id, msg_id, self.tr("<b>Управление Whitelist IP</b>", "<b>Whitelist IP Management</b>"), kb)
            return

        if data == "m:mgmt":
            kb = {
                "inline_keyboard": [
                    [{"text": self.tr("🔄 Перезапуск служб SmartDNS", "🔄 Restart Services"), "callback_data": "mg:svc"}],
                    [
                        {"text": self.tr("🩺 Диагностика", "🩺 Diagnostics"), "callback_data": "mg:diag"},
                        {"text": self.tr("📄 Логи", "📄 Logs"), "callback_data": "mg:logs"},
                    ],
                    [
                        {"text": self.tr("👥 Админы бота", "👥 Bot Admins"), "callback_data": "mg:admins"},
                        {"text": self.tr("🧩 Модули бота", "🧩 Bot Modules"), "callback_data": "mg:mods"},
                    ],
                    [{"text": self.tr("🧾 Журнал операций (Audit)", "🧾 Audit Log"), "callback_data": "mg:audit"}],
                    [{"text": self.tr("🏠 Главное меню", "🏠 Main Menu"), "callback_data": "m:home"}],
                ]
            }
            self.api.edit_message(chat_id, msg_id, self.tr("⚙️ <b>Управление сервером и ботом</b>", "⚙️ <b>Server & Bot Management</b>"), kb)
            return

        # Domain actions
        if data.startswith("dom:list:"):
            _, _, src, pg = data.split(":")
            self.render_domain_list(uid, chat_id, msg_id, src, int(pg))
            return
        if data == "dom:add_one":
            self.user_states[uid] = {"mode": "await_domain_single"}
            self.api.edit_message(chat_id, msg_id, self.tr("Отправьте один домен (например: <code>example.com</code>):", "Send one domain (e.g. <code>example.com</code>):"), self.kb_cancel_home())
            return
        if data == "dom:add_batch":
            self.user_states[uid] = {"mode": "await_domain_batch"}
            self.api.edit_message(chat_id, msg_id, self.tr("Отправьте список доменов (по одному на строку, через запятую или <code>;</code>; строки с <code>#</code> игнорируются):", "Send domain list (newline, comma, or semicolon separated; <code>#</code> comments ignored):"), self.kb_cancel_home())
            return
        if data == "dom:add_file":
            self.user_states[uid] = {"mode": "await_domain_file"}
            self.api.edit_message(chat_id, msg_id, self.tr("Отправьте текстовый файл <code>.txt</code> со списком доменов (UTF-8, до 256 КБ, до 500 доменов):", "Upload a UTF-8 <code>.txt</code> file (max 256 KB, max 500 domains):"), self.kb_cancel_home())
            return
        if data == "dom:search":
            self.user_states[uid] = {"mode": "await_domain_search"}
            self.api.edit_message(chat_id, msg_id, self.tr("Введите часть имени домена для поиска:", "Enter substring to search domains:"), self.kb_cancel_home())
            return
        if data == "dom:rm":
            self.user_states[uid] = {"mode": "await_domain_remove"}
            self.api.edit_message(chat_id, msg_id, self.tr("Отправьте один или несколько доменов для удаления из <code>custom-allow.txt</code>:", "Send one or more domains to remove from <code>custom-allow.txt</code>:"), self.kb_cancel_home())
            return
        if data == "dom:check":
            self.user_states[uid] = {"mode": "await_domain_check"}
            self.api.edit_message(chat_id, msg_id, self.tr("Введите домен для проверки DNS и SNI-маршрутизации:", "Enter domain to check DNS & proxy routing:"), self.kb_cancel_home())
            return
        if data == "dom:export":
            res = self.ctl.call(uid, "export_domains", {"scope": "custom", "backup": True})
            if not res.get("ok"):
                self.show_home(chat_id, msg_id, f"❌ {html.escape(str(res.get('error', 'error')))}")
                return
            content = res.get("content", "") or "# Empty custom-allow.txt\n"
            self.api.send_document_bytes(chat_id, res["filename"], content.encode("utf-8"), caption=f"Custom domains: {res['count']} | Backup: {res.get('backup_file') or '-'}")
            return
        if data == "dom:hist":
            res = self.ctl.call(uid, "get_domain_history", {"limit": 12})
            items = res.get("items", []) if res.get("ok") else []
            lines = [self.tr("📜 <b>История изменений доменов</b>\n", "📜 <b>Domain Change History</b>\n")]
            if not items:
                lines.append("<i>—</i>")
            for it in items:
                lines.append(f"• <code>{html.escape(str(it.get('ts', '')))}</code> | <b>{html.escape(str(it.get('op', '')))}</b> ({it.get('count', 0)}) by <code>{it.get('user_id')}</code>")
            self.api.edit_message(chat_id, msg_id, "\n".join(lines), self.kb_home_only())
            return

        # Whitelist actions
        if data == "wl:show":
            self.render_whitelist(uid, chat_id, msg_id)
            return
        if data == "wl:add_one":
            self.user_states[uid] = {"mode": "await_wl_single"}
            self.api.edit_message(chat_id, msg_id, self.tr("Введите публичный IPv4 или IPv6 адрес:", "Enter a public IPv4 or IPv6 address:"), self.kb_cancel_home())
            return
        if data == "wl:add_batch":
            self.user_states[uid] = {"mode": "await_wl_batch"}
            self.api.edit_message(chat_id, msg_id, self.tr("Введите список публичных IPv4/IPv6 адресов (по одному на строку или через запятую):", "Enter public IPv4/IPv6 addresses (newline or comma separated):"), self.kb_cancel_home())
            return
        if data == "wl:rm":
            self.user_states[uid] = {"mode": "await_wl_remove"}
            self.api.edit_message(chat_id, msg_id, self.tr("Введите IPv4 или IPv6 адрес для удаления из whitelist:", "Enter IPv4 or IPv6 to remove from whitelist:"), self.kb_cancel_home())
            return
        if data == "wl:search":
            self.user_states[uid] = {"mode": "await_wl_search"}
            self.api.edit_message(chat_id, msg_id, self.tr("Введите часть IP для поиска в whitelist:", "Enter IP substring to search:"), self.kb_cancel_home())
            return
        if data == "wl:export":
            res = self.ctl.call(uid, "export_whitelist")
            if res.get("ok"):
                self.api.send_document_bytes(chat_id, res["filename"], res["content"].encode("utf-8"), caption="SmartDNS Active Whitelist")
            return
        if data == "wl:hist":
            res = self.ctl.call(uid, "get_whitelist_history", {"limit": 12})
            items = res.get("items", []) if res.get("ok") else []
            lines = [self.tr("📜 <b>История Whitelist</b>\n", "📜 <b>Whitelist History</b>\n")]
            if not items:
                lines.append("<i>—</i>")
            for it in items:
                lines.append(f"• <code>{html.escape(str(it.get('ts', '')))}</code> | <b>{html.escape(str(it.get('op', '')))}</b>: <code>{html.escape(', '.join(it.get('ips', [])[:5]))}</code>")
            self.api.edit_message(chat_id, msg_id, "\n".join(lines), self.kb_home_only())
            return

        # Management actions (S1, S2, B1)
        if data == "mg:svc":
            if not self.module_enabled("services"):
                self.show_home(chat_id, msg_id, self.tr("Модуль служб отключён.", "Services module is disabled."))
                return
            kb = {
                "inline_keyboard": [
                    [{"text": self.tr("🔄 Перезапустить стек (DNS + Xray + Caddy)", "🔄 Restart Stack (DNS + Xray + Caddy)"), "callback_data": "svc:ask:stack"}],
                    [
                        {"text": "OxiDNS", "callback_data": "svc:ask:oxidns"},
                        {"text": "AdGuardHome", "callback_data": "svc:ask:adguardhome"},
                    ],
                    [
                        {"text": "Xray", "callback_data": "svc:ask:xray"},
                        {"text": "Caddy", "callback_data": "svc:ask:caddy"},
                    ],
                    [
                        {"text": "doh-watcher", "callback_data": "svc:ask:doh-ipset-watcher"},
                        {"text": "dot-watcher", "callback_data": "svc:ask:dot-ipset-watcher"},
                    ],
                    [{"text": self.tr("🔁 Перезапустить Telegram-бота", "🔁 Restart Telegram Bot"), "callback_data": "svc:ask:smartdns-tg-bot"}],
                    [{"text": self.tr("🏠 Главное меню", "🏠 Main Menu"), "callback_data": "m:home"}],
                ]
            }
            self.api.edit_message(chat_id, msg_id, self.tr("Выберите службу для безопасного перезапуска:", "Select an allowlisted service to restart:"), kb)
            return

        if data.startswith("svc:ask:"):
            svc = data.split(":", 2)[2]
            op_id = self.create_op(uid, "restart_service", {"service": svc})
            kb = {
                "inline_keyboard": [
                    [{"text": self.tr(f"✅ Перезапустить {svc}", f"✅ Restart {svc}"), "callback_data": f"cf:yes:{op_id}"}],
                    [{"text": self.tr("❌ Отмена", "❌ Cancel"), "callback_data": f"cf:no:{op_id}"}],
                ]
            }
            self.api.edit_message(chat_id, msg_id, self.tr(f"Подтвердите перезапуск <code>{html.escape(svc)}</code>:", f"Confirm restarting <code>{html.escape(svc)}</code>:"), kb)
            return

        if data == "mg:diag":
            res = self.ctl.call(uid, "run_diagnostics")
            if not res.get("ok"):
                self.show_home(chat_id, msg_id, f"❌ {html.escape(str(res.get('error', 'error')))}")
                return
            lines = [self.tr("🩺 <b>Диагностика SmartDNS</b>\n", "🩺 <b>SmartDNS Diagnostics</b>\n")]
            for c in res["checks"]:
                lines.append(f"{'✅' if c['ok'] else '❌'} <code>{html.escape(c['name'])}</code>: {html.escape(str(c['detail']))}")
            self.api.edit_message(chat_id, msg_id, "\n".join(lines), self.kb_home_only())
            return

        if data == "mg:logs":
            if not self.module_enabled("logs"):
                self.show_home(chat_id, msg_id, self.tr("Модуль логов отключён.", "Logs module is disabled."))
                return
            kb = {
                "inline_keyboard": [
                    [{"text": "dns.log", "callback_data": "log:dns.log"}, {"text": "firewall.log", "callback_data": "log:firewall.log"}],
                    [{"text": "update.log", "callback_data": "log:update.log"}, {"text": "rollback.log", "callback_data": "log:rollback.log"}],
                    [{"text": "bot.log", "callback_data": "log:bot.log"}, {"text": "audit.log", "callback_data": "log:audit.log"}],
                    [{"text": self.tr("🏠 Главное меню", "🏠 Main Menu"), "callback_data": "m:home"}],
                ]
            }
            self.api.edit_message(chat_id, msg_id, self.tr("📄 Выберите журнал (секреты маскируются):", "📄 Select log file (secrets redacted):"), kb)
            return

        if data.startswith("log:"):
            log_name = data.split(":", 1)[1]
            res = self.ctl.call(uid, "get_logs", {"log": log_name, "lines": 25})
            if not res.get("ok"):
                self.show_home(chat_id, msg_id, f"❌ {html.escape(str(res.get('error', 'error')))}")
                return
            lines = res.get("lines", [])
            body = "\n".join(html.escape(l) for l in lines) if lines else html.escape(str(res.get("note", "empty")))
            self.api.edit_message(chat_id, msg_id, f"📄 <b>{html.escape(log_name)}</b>\n<pre>{body[-3600:]}</pre>", self.kb_home_only())
            return

        if data == "mg:admins":
            res = self.ctl.call(uid, "get_bot_config")
            if not res.get("ok"):
                self.show_home(chat_id, msg_id, f"❌ {html.escape(str(res.get('error', 'error')))}")
                return
            prim = res.get("primary_admin_id", 0)
            if res.get("owner_only", True):
                txt = self.tr(
                    f"🔒 <b>Доступ к боту (Owner-Only)</b>\n\nВладелец (создатель): <code>{prim}</code>\nЛюбые другие пользователи Telegram автоматически получают отказ в авторизации.",
                    f"🔒 <b>Bot Access (Owner-Only)</b>\n\nOwner (creator): <code>{prim}</code>\nAll other Telegram users are automatically denied authorization.",
                )
                self.api.edit_message(chat_id, msg_id, txt, self.kb_home_only())
                return
            adm_lines = "\n".join(f"• <code>{a}</code>{' (primary)' if a == prim else ''}" for a in res.get("allowed_user_ids", []))
            kb = {
                "inline_keyboard": [
                    [
                        {"text": self.tr("➕ Добавить админа", "➕ Add Admin"), "callback_data": "adm:add"},
                        {"text": self.tr("➖ Удалить админа", "➖ Remove Admin"), "callback_data": "adm:rm"},
                    ],
                    [{"text": self.tr("🏠 Главное меню", "🏠 Main Menu"), "callback_data": "m:home"}],
                ]
            }
            self.api.edit_message(chat_id, msg_id, f"👥 <b>{self.tr('Администраторы бота', 'Bot Administrators')}</b>\n\n{adm_lines}", kb)
            return

        if data == "adm:add":
            self.user_states[uid] = {"mode": "await_admin_add"}
            self.api.edit_message(chat_id, msg_id, self.tr("Введите Telegram User ID нового администратора (число):", "Enter new admin Telegram User ID (integer):"), self.kb_cancel_home())
            return
        if data == "adm:rm":
            self.user_states[uid] = {"mode": "await_admin_remove"}
            self.api.edit_message(chat_id, msg_id, self.tr("Введите Telegram User ID администратора для удаления:", "Enter admin Telegram User ID to remove:"), self.kb_cancel_home())
            return

        if data == "mg:mods":
            res = self.ctl.call(uid, "get_bot_config")
            if not res.get("ok"):
                self.show_home(chat_id, msg_id, f"❌ {html.escape(str(res.get('error', 'error')))}")
                return
            mods = res.get("enabled_modules", {})
            rows = [
                [{"text": f"{'✅' if enabled else '⛔'} {name}", "callback_data": f"mod:tog:{name}"}]
                for name, enabled in mods.items()
            ]
            rows.append([{"text": self.tr("🏠 Главное меню", "🏠 Main Menu"), "callback_data": "m:home"}])
            self.api.edit_message(chat_id, msg_id, self.tr("🧩 <b>Модули бота</b> (нажмите для переключения):", "🧩 <b>Bot Modules</b> (tap to toggle):"), {"inline_keyboard": rows})
            return

        if data.startswith("mod:tog:"):
            mod = data.split(":", 2)[2]
            res = self.ctl.call(uid, "update_bot_config", {"op": "toggle_module", "module": mod})
            self.reload_config()
            if res.get("ok"):
                self.handle_callback({"id": cb_id, "data": "mg:mods", "message": msg}, uid)
            else:
                self.show_home(chat_id, msg_id, f"❌ {html.escape(str(res.get('error', 'error')))}")
            return

        if data == "mg:audit":
            res = self.ctl.call(uid, "get_audit_log", {"limit": 15})
            items = res.get("items", []) if res.get("ok") else []
            lines = [self.tr("🧾 <b>Журнал операций бота</b>\n", "🧾 <b>Bot Audit Log</b>\n")]
            for it in items:
                lines.append(f"• <code>{html.escape(str(it.get('ts', '')))}</code> | <code>{it.get('user_id')}</code> | {html.escape(str(it.get('action', '')))} -> <b>{html.escape(str(it.get('result', '')))}</b>")
            if not items:
                lines.append("<i>—</i>")
            self.api.edit_message(chat_id, msg_id, "\n".join(lines), self.kb_home_only())
            return

        # Preview pagination for pending domain operations
        if data.startswith("pv:"):
            _, op_id, tab, pg_s = data.split(":")
            op = self.pending_ops.get(op_id)
            if not op or op["user_id"] != uid:
                self.api.edit_message(chat_id, msg_id, self.tr("⏳ Время подтверждения истекло.", "⏳ Operation expired."), self.kb_home_only())
                return
            rep = op["data"]["report"]
            pg = max(1, int(pg_s))
            per = 25
            if tab == "add":
                lst = rep["to_add"]
                title = self.tr("📋 Добавляемые домены", "📋 Domains to add")
            else:
                lst = [f"[INVALID] {x}" for x in rep["invalid"]] + [f"[EXISTS] {x}" for x in rep["already_present"]] + [f"[EXCL] {x}" for x in rep["excluded"]]
                title = self.tr("⚠️ Некорректные и существующие", "⚠️ Invalid & existing")
            pages = max(1, (len(lst) + per - 1) // per)
            pg = min(pg, pages)
            chunk = lst[(pg - 1) * per : pg * per]
            body = "\n".join(f"• <code>{html.escape(x)}</code>" for x in chunk) or "<i>—</i>"
            nav: list[dict[str, str]] = []
            if pg > 1:
                nav.append({"text": "◀️", "callback_data": f"pv:{op_id}:{tab}:{pg - 1}"})
            if pg < pages:
                nav.append({"text": "▶️", "callback_data": f"pv:{op_id}:{tab}:{pg + 1}"})
            rows: list[list[dict[str, str]]] = []
            if nav:
                rows.append(nav)
            if rep["to_add_count"] > 0:
                rows.append([{"text": self.tr(f"✅ Добавить {rep['to_add_count']} доменов", f"✅ Add {rep['to_add_count']} domains"), "callback_data": f"cf:yes:{op_id}"}])
            rows.append([{"text": self.tr("❌ Отмена", "❌ Cancel"), "callback_data": f"cf:no:{op_id}"}])
            self.api.edit_message(chat_id, msg_id, f"<b>{title}</b> ({len(lst)}, {pg}/{pages})\n\n{body}", {"inline_keyboard": rows})
            return

        # Confirmation execution (double-click & expiry protected)
        if data.startswith("cf:"):
            _, decision, op_id = data.split(":")
            op = self.pending_ops.get(op_id)
            if not op or op["user_id"] != uid:
                self.api.edit_message(chat_id, msg_id, self.tr("⏳ Операция устарела или уже выполнена.", "⏳ Operation expired or already processed."), self.kb_home_only())
                return
            if decision == "no":
                self.pending_ops.pop(op_id, None)
                self.show_home(chat_id, msg_id, self.tr("❌ Операция отменена. Изменения не внесены.", "❌ Cancelled. No changes made."))
                return
            if op["status"] != "pending":
                return  # Protect against duplicate click
            op["status"] = "running"
            self.api.edit_message(chat_id, msg_id, self.tr("⏳ Применение изменений и проверка конфигурации...", "⏳ Applying changes and verifying configuration..."))

            try:
                kind = op["kind"]
                if kind == "add_domains":
                    rep = op["data"]["report"]
                    res = self.ctl.call(uid, "apply_domains", {"domains": rep["to_add"], "source": op["data"]["source"]})
                    if res.get("ok"):
                        txt = self.tr(
                            f"✅ Добавлено доменов: <b>{res['added_count']}</b>\nВсего пользовательских: <b>{res['custom_total']}</b> | Активных: <b>{res['active_total']}</b>",
                            f"✅ Added domains: <b>{res['added_count']}</b>\nCustom total: <b>{res['custom_total']}</b> | Active total: <b>{res['active_total']}</b>",
                        )
                    else:
                        txt = f"❌ {html.escape(str(res.get('error', 'error')))}"
                elif kind == "remove_domains":
                    res = self.ctl.call(uid, "remove_custom_domains", {"domains": op["data"]["domains"]})
                    if res.get("ok"):
                        note = f"\nℹ️ {html.escape(res['note'])}" if res.get("note") else ""
                        txt = self.tr(f"✅ Удалено из custom-allow: <b>{res['removed_count']}</b>{note}", f"✅ Removed from custom-allow: <b>{res['removed_count']}</b>{note}")
                    else:
                        txt = f"❌ {html.escape(str(res.get('error', 'error')))}"
                elif kind == "add_wl_ips":
                    res = self.ctl.call(uid, "apply_whitelist_ips", {"ips": op["data"]["ips"]})
                    if res.get("ok"):
                        txt = self.tr(f"✅ Добавлено IP в whitelist (TTL 24ч): <b>{res['added_count']}</b>", f"✅ Added IPs to whitelist (24h TTL): <b>{res['added_count']}</b>")
                    else:
                        txt = f"❌ {html.escape(str(res.get('error', 'error')))}"
                elif kind == "remove_wl_ip":
                    res = self.ctl.call(uid, "remove_whitelist_ip", {"ip": op["data"]["ip"]})
                    if res.get("ok"):
                        txt = self.tr(f"✅ IP <code>{html.escape(res['removed'])}</code> удалён из whitelist.", f"✅ IP <code>{html.escape(res['removed'])}</code> removed.")
                    else:
                        txt = f"❌ {html.escape(str(res.get('error', 'error')))}"
                elif kind == "restart_service":
                    res = self.ctl.call(uid, "restart_service", {"service": op["data"]["service"]})
                    if res.get("ok"):
                        st_s = ", ".join(f"{k}={v}" for k, v in res.get("states", {}).items())
                        txt = self.tr(f"✅ Перезапуск выполнен: <code>{html.escape(st_s)}</code>", f"✅ Restart completed: <code>{html.escape(st_s)}</code>")
                    else:
                        txt = f"❌ {html.escape(str(res.get('error', 'error')))}"
                else:
                    txt = "❌ Unknown operation"
            finally:
                self.pending_ops.pop(op_id, None)

            self.api.edit_message(chat_id, msg_id, txt, self.kb_home_only())
            return

    def run_forever(self) -> int:
        me = self.api.get_me()
        if not me.get("ok"):
            self.logger.error("Telegram API getMe failed on startup: %s", me.get("description", "unknown"))
        else:
            uname = (me.get("result") or {}).get("username", "unknown")
            self.logger.info("SmartDNS Telegram Bot started (@%s)", uname)

        offset = 0
        backoff = 2
        while not STOP_REQUESTED:
            resp = self.api.get_updates(offset=offset, timeout=25)
            if not resp.get("ok"):
                self.logger.warning("getUpdates error: %s (retry in %ss)", resp.get("description", "network"), backoff)
                time.sleep(backoff)
                backoff = min(backoff * 2, 60)
                continue
            backoff = 2
            for upd in resp.get("result") or []:
                try:
                    uid_num = int(upd.get("update_id", 0))
                    if uid_num >= offset:
                        offset = uid_num + 1
                    self.handle_update(upd)
                except Exception as exc:
                    self.logger.error("Unhandled update error: %s", exc)
        self.logger.info("SmartDNS Telegram Bot stopped cleanly.")
        return 0


def main() -> int:
    signal.signal(signal.SIGTERM, _handle_signal)
    signal.signal(signal.SIGINT, _handle_signal)

    token = load_bot_token()
    logger = setup_logger(token)
    api = TelegramAPI(token, logger)

    if "--check-token" in sys.argv:
        res = api.get_me()
        if res.get("ok"):
            uname = (res.get("result") or {}).get("username", "")
            print(json.dumps({"ok": True, "username": uname}))
            return 0
        print(json.dumps({"ok": False, "error": res.get("description", "getMe failed")}))
        return 1

    ctl = CtlClient()
    bot = SmartDnsBot(api, ctl, logger)
    return bot.run_forever()


if __name__ == "__main__":
    raise SystemExit(main())
EOF_SMARTDNS_TGBOT_BOT_PY

    python3 -m py_compile "${tmp_ctl}" "${tmp_bot}"
    chown root:root "${tmp_ctl}"
    chmod 0750 "${tmp_ctl}"
    mv -f "${tmp_ctl}" "${TGBOT_LIB_DIR}/ctl.py"

    chown "root:${TGBOT_USER}" "${tmp_bot}"
    chmod 0750 "${tmp_bot}"
    mv -f "${tmp_bot}" "${TGBOT_LIB_DIR}/bot.py"
}

tgbot_write_token_secure() {
    local tok_val="$1"
    local tmp_tok="${TGBOT_TOKEN_FILE}.tmp"
    (
        umask 077
        printf 'TELEGRAM_BOT_TOKEN=%s\n' "${tok_val}" > "${tmp_tok}"
    )
    chown "${TGBOT_USER}:${TGBOT_USER}" "${tmp_tok}"
    chmod 0600 "${tmp_tok}"
    mv -f "${tmp_tok}" "${TGBOT_TOKEN_FILE}"
}

tgbot_read_current_primary_admin() {
    if [[ ! -f "${TGBOT_CONFIG_FILE}" ]]; then
        printf ''
        return 0
    fi
    python3 - "${TGBOT_CONFIG_FILE}" <<'EOF_READ_ADM' 2>/dev/null || true
import json, sys
try:
    d = json.loads(open(sys.argv[1], encoding="utf-8").read())
    pid = int(d.get("primary_admin_id") or 0)
    if not pid and isinstance(d.get("allowed_user_ids"), list) and d["allowed_user_ids"]:
        pid = int(d["allowed_user_ids"][0])
    if pid > 0:
        print(pid)
except Exception:
    pass
EOF_READ_ADM
}

tgbot_write_config_safe() {
    local primary_id="$1"
    local bot_lang="${2:-${SCRIPT_LANG:-ru}}"

    if [[ -f "${TGBOT_CONFIG_FILE}" ]]; then
        local ts_bak
        ts_bak="$(date -u +%Y%m%d-%H%M%S)"
        cp -p "${TGBOT_CONFIG_FILE}" "${TGBOT_BACKUP_DIR}/config-${ts_bak}.json.bak"
        chmod 0600 "${TGBOT_BACKUP_DIR}/config-${ts_bak}.json.bak"
    fi

    local tmp_cfg="${TGBOT_CONFIG_FILE}.tmp"
    python3 - "${TGBOT_CONFIG_FILE}" "${tmp_cfg}" "${primary_id}" "${bot_lang}" <<'EOF_WRITE_CFG'
import json, sys
from pathlib import Path

cur_path, tmp_path, prim_s, lang = Path(sys.argv[1]), Path(sys.argv[2]), sys.argv[3], sys.argv[4]
prim = int(prim_s)
cfg = {
    "primary_admin_id": prim,
    "owner_only": True,
    "allowed_user_ids": [prim],
    "language": "en" if lang.lower() == "en" else "ru",
    "max_file_bytes": 262144,
    "max_batch_domains": 500,
    "confirm_ttl_sec": 300,
    "enabled_modules": {
        "domains": True,
        "whitelist": True,
        "links": True,
        "status": True,
        "services": True,
        "logs": True,
    },
}
if cur_path.is_file():
    try:
        old = json.loads(cur_path.read_text(encoding="utf-8"))
        if isinstance(old, dict):
            cfg.update(old)
            cfg["primary_admin_id"] = prim
            cfg["owner_only"] = True
            cfg["allowed_user_ids"] = [prim]
            cfg["language"] = "en" if lang.lower() == "en" else "ru"
    except Exception:
        pass
tmp_path.write_text(json.dumps(cfg, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
EOF_WRITE_CFG

    chown "root:${TGBOT_USER}" "${tmp_cfg}"
    chmod 0640 "${tmp_cfg}"
    mv -f "${tmp_cfg}" "${TGBOT_CONFIG_FILE}"
}

tgbot_install_systemd_units() {
    local hardening_block=""
    if [[ "${CONTAINER_MODE:-0}" != "1" ]]; then
        hardening_block="ProtectSystem=strict
ProtectHome=true
PrivateTmp=true
ProtectKernelTunables=true
ProtectKernelModules=true
ProtectControlGroups=true
ReadWritePaths=${TGBOT_TMP_DIR} ${TGBOT_LOG_DIR} -/run/smartdns-tg-ctl"
    fi

    cat > /etc/systemd/system/smartdns-tg-ctl.socket <<EOF_CTL_SOCK
[Unit]
Description=SmartDNS Telegram Bot Privileged Control Socket
Documentation=man:systemd.socket(5)

[Socket]
ListenStream=${TGBOT_SOCKET_PATH}
SocketMode=0660
SocketUser=root
SocketGroup=${TGBOT_USER}
DirectoryMode=0755
Accept=yes

[Install]
WantedBy=sockets.target
EOF_CTL_SOCK

    cat > /etc/systemd/system/smartdns-tg-ctl@.service <<EOF_CTL_SVC
[Unit]
Description=SmartDNS Telegram Bot Control Request Handler

[Service]
Type=simple
User=root
Group=root
ExecStart=/usr/bin/python3 ${TGBOT_LIB_DIR}/ctl.py
StandardInput=socket
StandardOutput=socket
StandardError=journal
TimeoutStartSec=95
UMask=0077
EOF_CTL_SVC

    cat > /etc/systemd/system/smartdns-tg-bot.service <<EOF_BOT_SVC
[Unit]
Description=SmartDNS Telegram Management Bot (v4.0.0)
After=network-online.target smartdns-tg-ctl.socket
Wants=network-online.target
Requires=smartdns-tg-ctl.socket

[Service]
Type=simple
User=${TGBOT_USER}
Group=${TGBOT_USER}
ExecStart=/usr/bin/python3 ${TGBOT_LIB_DIR}/bot.py
Restart=on-failure
RestartSec=5
StartLimitIntervalSec=300
StartLimitBurst=5
NoNewPrivileges=true
UMask=0077
${hardening_block}

[Install]
WantedBy=multi-user.target
EOF_BOT_SVC

    chmod 0644 /etc/systemd/system/smartdns-tg-ctl.socket \
               /etc/systemd/system/smartdns-tg-ctl@.service \
               /etc/systemd/system/smartdns-tg-bot.service
    install -d -m 0755 -o root -g root "$(dirname "${TGBOT_SOCKET_PATH}")"
    systemctl daemon-reload
    systemctl enable smartdns-tg-ctl.socket
    systemctl restart smartdns-tg-ctl.socket
}

tgbot_verify_api_as_bot_user() {
    if command -v runuser >/dev/null 2>&1; then
        runuser -u "${TGBOT_USER}" -- /usr/bin/python3 "${TGBOT_LIB_DIR}/bot.py" --check-token
    else
        su -s /bin/sh -c "/usr/bin/python3 ${TGBOT_LIB_DIR}/bot.py --check-token" "${TGBOT_USER}"
    fi
}

tgbot_ping_ctl_socket() {
    if command -v runuser >/dev/null 2>&1; then
        runuser -u "${TGBOT_USER}" -- /usr/bin/python3 - "${TGBOT_SOCKET_PATH}" <<'EOF_SOCK_PING'
import json, socket, sys
s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
s.settimeout(5)
try:
    s.connect(sys.argv[1])
    s.sendall(b'{"user_id": 0, "action": "ping", "params": {}}')
    s.shutdown(socket.SHUT_WR)
    data = s.recv(4096).decode("utf-8", errors="replace").strip()
    obj = json.loads(data)
    sys.exit(0 if obj.get("ok") else 1)
finally:
    s.close()
EOF_SOCK_PING
    else
        python3 - "${TGBOT_SOCKET_PATH}" <<'EOF_SOCK_PING_FALLBACK'
import json, socket, sys
s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
s.settimeout(5)
try:
    s.connect(sys.argv[1])
    s.sendall(b'{"user_id": 0, "action": "ping", "params": {}}')
    s.shutdown(socket.SHUT_WR)
    data = s.recv(4096).decode("utf-8", errors="replace").strip()
    obj = json.loads(data)
    sys.exit(0 if obj.get("ok") else 1)
finally:
    s.close()
EOF_SOCK_PING_FALLBACK
    fi
}

tgbot_prompt_and_configure() {
    local mode="${1:-full}"
    local has_token=0
    [[ -s "${TGBOT_TOKEN_FILE}" ]] && has_token=1

    local new_token=""
    if [[ -n "${TGBOT_TOKEN:-}" ]]; then
        new_token="${TGBOT_TOKEN}"
        if ! tgbot_validate_token_format "${new_token}"; then
            printf_err_tr "TG_BAD_TOKEN"
            return 1
        fi
    elif [[ -t 0 ]]; then
        while true; do
            local prompt_key="TG_PROMPT_TOKEN"
            [[ "${has_token}" -eq 1 ]] && prompt_key="TG_PROMPT_TOKEN_KEEP"
            printf '%s' "$(tr_msg "${prompt_key}")"
            IFS= read -r -s new_token || true
            printf '\n'
            new_token="${new_token//$'\r'/}"
            if [[ -z "${new_token}" && "${has_token}" -eq 1 ]]; then
                break
            fi
            if tgbot_validate_token_format "${new_token}"; then
                break
            fi
            printf_err_tr "TG_BAD_TOKEN"
        done
    elif [[ "${has_token}" -eq 0 ]]; then
        printf_err_tr "TG_BAD_TOKEN"
        return 1
    fi

    if [[ -n "${new_token}" ]]; then
        TG_BOT_TOKEN="${new_token}"
        tgbot_write_token_secure "${new_token}"
    fi

    if [[ "${mode}" == "token_only" ]]; then
        return 0
    fi

    local cur_admin
    cur_admin="$(tgbot_read_current_primary_admin)"
    local new_admin=""
    if [[ -n "${TGBOT_ADMIN_ID:-}" ]]; then
        new_admin="${TGBOT_ADMIN_ID}"
        if ! tgbot_validate_user_id "${new_admin}"; then
            printf_err_tr "TG_BAD_ADMIN"
            return 1
        fi
    elif [[ -t 0 ]]; then
        while true; do
            if [[ -n "${cur_admin}" ]]; then
                read_tr "TG_PROMPT_ADMIN_KEEP" new_admin "${cur_admin}"
                new_admin="${new_admin:-${cur_admin}}"
            else
                read_tr "TG_PROMPT_ADMIN" new_admin
            fi
            new_admin="${new_admin//$'\r'/}"
            if tgbot_validate_user_id "${new_admin}"; then
                break
            fi
            printf_err_tr "TG_BAD_ADMIN"
        done
    elif [[ -n "${cur_admin}" ]]; then
        new_admin="${cur_admin}"
    else
        printf_err_tr "TG_BAD_ADMIN"
        return 1
    fi

    tgbot_write_config_safe "${new_admin}" "${SCRIPT_LANG:-ru}"

    local want_autostart="${TGBOT_AUTOSTART:-}"
    if [[ -z "${want_autostart}" && -t 0 ]]; then
        read_tr "TG_PROMPT_AUTOSTART" want_autostart
    fi
    want_autostart="${want_autostart:-Y}"
    if [[ "${want_autostart}" =~ ^[Yy1]$ ]]; then
        systemctl enable smartdns-tg-bot.service >/dev/null 2>&1 || true
    else
        systemctl disable smartdns-tg-bot.service >/dev/null 2>&1 || true
    fi
    return 0
}

run_telegram_bot_check() {
    if ! tgbot_is_installed; then
        printf_err_tr "TG_NOT_INSTALLED"
        return 1
    fi

    local failures=0
    local tok_perm cfg_perm
    tok_perm="$(stat -c '%a' "${TGBOT_TOKEN_FILE}" 2>/dev/null || echo 'missing')"
    cfg_perm="$(stat -c '%a' "${TGBOT_CONFIG_FILE}" 2>/dev/null || echo 'missing')"

    if [[ "${tok_perm}" == "600" ]]; then
        printf '[ PASS ] Token file permissions: 0600 (%s)\n' "${TGBOT_TOKEN_FILE}"
    else
        printf '[ FAIL ] Token file permissions invalid: %s (expected 600)\n' "${tok_perm}"
        failures=$((failures + 1))
    fi

    if [[ "${cfg_perm}" == "640" ]] && python3 -c 'import json,sys; d=json.loads(open(sys.argv[1]).read()); assert d.get("allowed_user_ids")' "${TGBOT_CONFIG_FILE}" 2>/dev/null; then
        printf '[ PASS ] Bot config valid (0640, admin IDs configured)\n'
    else
        printf '[ FAIL ] Bot config missing, invalid JSON, or empty allowed_user_ids\n'
        failures=$((failures + 1))
    fi

    if python3 -m py_compile "${TGBOT_LIB_DIR}/ctl.py" "${TGBOT_LIB_DIR}/bot.py" 2>/dev/null; then
        printf '[ PASS ] Python syntax check (ctl.py, bot.py)\n'
    else
        printf '[ FAIL ] Python syntax check failed\n'
        failures=$((failures + 1))
    fi

    if systemctl is-active --quiet smartdns-tg-ctl.socket && tgbot_ping_ctl_socket; then
        printf '[ PASS ] Control socket active & responding (%s)\n' "${TGBOT_SOCKET_PATH}"
    else
        printf '[ FAIL ] Control socket unavailable (%s)\n' "${TGBOT_SOCKET_PATH}"
        failures=$((failures + 1))
    fi

    local api_out=""
    if api_out="$(tgbot_verify_api_as_bot_user 2>/dev/null)"; then
        printf '[ PASS ] Telegram API getMe reachable (%s)\n' "${api_out}"
    else
        printf '[ FAIL ] Telegram API check failed (invalid token or no internet access to api.telegram.org)\n'
        failures=$((failures + 1))
    fi

    return "${failures}"
}

run_telegram_bot_status() {
    if ! tgbot_is_installed; then
        printf_err_tr "TG_NOT_INSTALLED"
        return 1
    fi
    local st_bot st_sock en_bot
    st_bot="$(systemctl is-active smartdns-tg-bot.service 2>/dev/null || echo inactive)"
    st_sock="$(systemctl is-active smartdns-tg-ctl.socket 2>/dev/null || echo inactive)"
    en_bot="$(systemctl is-enabled smartdns-tg-bot.service 2>/dev/null || echo disabled)"

    printf '==============================================================================\n'
    printf '  SmartDNS Telegram Bot Status (v%s)\n' "${INSTALLER_VERSION}"
    printf '==============================================================================\n'
    printf '  smartdns-tg-bot.service : %s (autostart: %s)\n' "${st_bot}" "${en_bot}"
    printf '  smartdns-tg-ctl.socket  : %s (%s)\n' "${st_sock}" "${TGBOT_SOCKET_PATH}"
    printf '  System user             : %s\n' "${TGBOT_USER}"
    printf '  Token file              : %s (mode %s, redacted)\n' "${TGBOT_TOKEN_FILE}" "$(stat -c '%a' "${TGBOT_TOKEN_FILE}" 2>/dev/null || echo missing)"
    if [[ -f "${TGBOT_CONFIG_FILE}" ]]; then
        python3 - "${TGBOT_CONFIG_FILE}" <<'EOF_ST_CFG'
import json, sys
try:
    d = json.loads(open(sys.argv[1], encoding="utf-8").read())
    print(f"  Primary Admin ID        : {d.get('primary_admin_id', '-')}")
    print(f"  Allowed User IDs        : {', '.join(str(x) for x in d.get('allowed_user_ids', []))}")
    print(f"  Language                : {d.get('language', 'ru')}")
except Exception:
    print("  Config                  : unreadable")
EOF_ST_CFG
    fi
    printf '==============================================================================\n'
}

run_telegram_bot_start() {
    if ! tgbot_is_installed; then
        printf_err_tr "TG_NOT_INSTALLED"
        return 1
    fi
    systemctl start smartdns-tg-ctl.socket
    systemctl start smartdns-tg-bot.service
    log_info "installation.log" "SmartDNS Telegram Bot started."
    run_telegram_bot_status
}

run_telegram_bot_stop() {
    if ! tgbot_is_installed; then
        printf_err_tr "TG_NOT_INSTALLED"
        return 1
    fi
    systemctl stop smartdns-tg-bot.service
    log_info "installation.log" "SmartDNS Telegram Bot stopped."
    run_telegram_bot_status
}

run_telegram_bot_restart() {
    if ! tgbot_is_installed; then
        printf_err_tr "TG_NOT_INSTALLED"
        return 1
    fi
    systemctl restart smartdns-tg-ctl.socket
    systemctl restart smartdns-tg-bot.service
    log_info "installation.log" "SmartDNS Telegram Bot restarted."
    run_telegram_bot_status
}

run_telegram_bot_config() {
    if ! tgbot_is_installed; then
        printf_err_tr "TG_NOT_INSTALLED"
        return 1
    fi
    tgbot_prompt_and_configure "full" || return 1
    systemctl restart smartdns-tg-ctl.socket
    systemctl restart smartdns-tg-bot.service
    run_telegram_bot_check || true
}

run_install_telegram_bot() {
    detect_environment
    if tgbot_is_installed && [[ -t 0 && -z "${TGBOT_TOKEN:-}" ]]; then
        local ex_choice=""
        read_tr "TG_ALREADY" ex_choice
        case "${ex_choice:-0}" in
            1)
                tgbot_ensure_python3
                tgbot_ensure_user_and_dirs
                tgbot_deploy_code
                tgbot_install_systemd_units
                systemctl restart smartdns-tg-bot.service
                run_telegram_bot_check || true
                return 0
                ;;
            2)
                run_telegram_bot_config
                return $?
                ;;
            3)
                run_telegram_bot_check
                return $?
                ;;
            4)
                run_telegram_bot_restart
                return $?
                ;;
            *)
                return 0
                ;;
        esac
    fi

    if [[ ! -f "${SETTINGS_FILE}" && -t 0 && -z "${TGBOT_TOKEN:-}" ]]; then
        local cont_nosmart=""
        read_tr "TG_WARN_NOSMART" cont_nosmart "${SETTINGS_FILE}"
        if [[ ! "${cont_nosmart:-N}" =~ ^[Yy]$ ]]; then
            return 0
        fi
    fi

    tgbot_ensure_python3
    tgbot_ensure_user_and_dirs
    tgbot_deploy_code
    tgbot_install_systemd_units
    tgbot_prompt_and_configure "full" || return 1

    systemctl restart smartdns-tg-ctl.socket
    systemctl restart smartdns-tg-bot.service
    sleep 1
    log_info "installation.log" "SmartDNS Telegram Bot installed and configured."
    run_telegram_bot_check || true
    run_telegram_bot_status
}

run_telegram_bot_remove() {
    if ! tgbot_is_installed && [[ ! -d "${TGBOT_ETC_DIR}" && ! -d "${TGBOT_VAR_DIR}" ]]; then
        printf_err_tr "TG_NOT_INSTALLED"
        return 0
    fi

    if [[ -t 0 ]]; then
        local confirm_rm=""
        read_tr "TG_REMOVE_CONFIRM" confirm_rm
        if [[ "${confirm_rm^^}" != "YES" ]]; then
            printf_tr "TG_REMOVE_CANCEL"
            return 0
        fi
    fi

    systemctl disable --now smartdns-tg-bot.service 2>/dev/null || true
    systemctl disable --now smartdns-tg-ctl.socket 2>/dev/null || true
    systemctl stop 'smartdns-tg-ctl@*.service' 2>/dev/null || true

    rm -f /etc/systemd/system/smartdns-tg-bot.service \
          /etc/systemd/system/smartdns-tg-ctl.socket \
          /etc/systemd/system/smartdns-tg-ctl@.service \
          /run/lock/smartdns-tgbot-ctl.lock
    systemctl daemon-reload 2>/dev/null || true

    rm -rf "${TGBOT_LIB_DIR}" "${TGBOT_TMP_DIR}"

    local remove_data="N"
    if [[ "${TGBOT_PURGE_DATA:-0}" == "1" ]]; then
        remove_data="y"
    elif [[ -t 0 ]]; then
        read_tr "TG_REMOVE_DATA" remove_data
    fi

    if [[ "${remove_data:-N}" =~ ^[Yy]$ ]]; then
        rm -rf "${TGBOT_ETC_DIR}" "${TGBOT_VAR_DIR}" "${TGBOT_LOG_DIR}"
        if id -u "${TGBOT_USER}" >/dev/null 2>&1; then
            userdel "${TGBOT_USER}" 2>/dev/null || true
        fi
    fi

    log_info "installation.log" "SmartDNS Telegram Bot removed (SmartDNS stack preserved)."
    printf_tr "TG_REMOVE_DONE"
}
