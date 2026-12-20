#!/usr/bin/env python3
"""
bays.Ai PC Ubuntu Daemon v3.0 (Nol dependensi eksternal — 100% Python 3 stdlib)
Fitur:
- HTTP REST + RFC 6455 WebSocket PTY (/ws/pty) dengan Bearer token 256-bit constant-time
- Metrik sistem (/health, /status), eksekusi bash (/exec), file browser (/files), screenshot (/screenshot)
- VM & Container Orchestrator (/vm/list, /vm/create, /vm/action, /vm/snapshot, /vm/sandbox) untuk Incus & Docker
- SQLite WAL Job Engine 24/7 + Cron + Action Ledger + Stale-Lease Recovery (/jobs, /jobs/runs, /cron)
- Push Notifier 24/7 via Telegram Bot API & ntfy (/notifier/config, /notifier/test)
- Memory Store SQLite FTS5 + Sync (/memory/sync, /memory/search)
- Ollama Lokal Manager & Reverse Proxy SSE (/ollama/status, /ollama/pull, /ollama/v1/*)
- Gmail IMAP/SMTP Proxy dengan Google App Password (/connectors/gmail)
- App Backup Vault (/sync/backup, /sync/latest) & MCP Server Aggregator (/mcp)
"""

from __future__ import annotations

import base64
import datetime
import email
from email.header import decode_header
from email.message import EmailMessage
import fcntl
import hashlib
import hmac
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import fnmatch
import imaplib
import ipaddress
import json
import os
from pathlib import Path
import platform
import pty
import re
import secrets
import select
import shutil
import signal
import smtplib
import socket
import sqlite3
import struct
import subprocess
import sys
import tempfile
import termios
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
import uuid

APP_VERSION = "3.0.0"
DATA_DIR = Path(os.environ.get("BAYS_DATA_DIR", str(Path.home() / ".local" / "share" / "bays-daemon")))
CONFIG_DIR = Path(os.environ.get("BAYS_CONFIG_DIR", str(Path.home() / ".config" / "bays-daemon")))
DB_PATH = DATA_DIR / "bays.db"
BACKUP_DIR = DATA_DIR / "backups"
CONFIG_PATH = CONFIG_DIR / "config.json"

DB_LOCK = threading.Lock()
PULL_STATUS_LOCK = threading.Lock()
OLLAMA_PULL_STATUS = ""


def now_iso() -> str:
    return datetime.datetime.now(datetime.timezone.utc).astimezone().isoformat(timespec="seconds")


# RONDE32_C1_BIND_LOOPBACK_DEFAULT: bind plaintext hanya loopback/
# privat/Tailscale secara default; wildcard/publik butuh opt-in
# eksplisit BAYS_ALLOW_PUBLIC_BIND=1 atau --allow-public-bind.
def is_private_or_tailscale_bind(host: str) -> bool:
    h = str(host).strip().strip("[]").lower()
    if h in ("localhost",):
        return True
    try:
        ip = ipaddress.ip_address(h)
    except ValueError:
        return False
    if ip.is_unspecified or ip.is_reserved or ip.is_multicast:
        return False  # 0.0.0.0 / :: wildcard & reserved, bukan privat
    if ip.is_loopback or ip.is_link_local:
        return True
    if isinstance(ip, ipaddress.IPv4Address):
        return ip in ipaddress.ip_network("100.64.0.0/10") or ip.is_private
    return ip.is_private


def allow_public_bind() -> bool:
    return (os.environ.get("BAYS_ALLOW_PUBLIC_BIND", "").strip() == "1"
            or "--allow-public-bind" in sys.argv)


def resolve_bind_host(cfg: dict) -> str:
    """Host dari --bind/BAYS_BIND_HOST (eksplisit: publik tanpa
    opt-in = error) atau config (warisan 0.0.0.0 lama: turun ke
    loopback + peringatan, bukan crash-loop systemd). LAN sah
    Bayu tetap jalan bila IP privat/Tailscale ditulis eksplisit."""
    explicit = ""
    if "--bind" in sys.argv:
        idx = sys.argv.index("--bind")
        if idx + 1 < len(sys.argv):
            explicit = sys.argv[idx + 1]
    explicit = explicit or os.environ.get("BAYS_BIND_HOST", "").strip()
    host = explicit or str(cfg.get("bind_host", "127.0.0.1")).strip()
    if is_private_or_tailscale_bind(host):
        return host
    if allow_public_bind():
        print(f"PERINGATAN: bind publik/wildcard {host} atas opt-in eksplisit (plaintext!).")
        return host
    if explicit:
        raise SystemExit(
            f"ERROR KEAMANAN: menolak bind '{host}' (publik/0.0.0.0) tanpa "
            "--allow-public-bind / BAYS_ALLOW_PUBLIC_BIND=1. Pakai 127.0.0.1, "
            "IP LAN privat, atau IP Tailscale 100.x.")
    print(f"PERINGATAN KEAMANAN: bind_host config '{host}' publik/0.0.0.0 "
          "tanpa opt-in; diturunkan ke 127.0.0.1. Isi IP LAN/Tailscale "
          "eksplisit di config/env untuk akses iPhone.")
    return "127.0.0.1"


# RONDE32_C1_AUTH_LOCKOUT: maks 8 gagal auth / 5 menit per IP.
AUTH_FAIL_LOCK = threading.Lock()
AUTH_FAILS: dict[str, list[float]] = {}


def auth_ip_locked(ip: str) -> bool:
    now = time.time()
    with AUTH_FAIL_LOCK:
        recent = [t for t in AUTH_FAILS.get(ip, []) if now - t < 300]
        if recent:
            AUTH_FAILS[ip] = recent
        else:
            AUTH_FAILS.pop(ip, None)
        return len(recent) >= 8


def record_auth_fail(ip: str) -> None:
    with AUTH_FAIL_LOCK:
        if len(AUTH_FAILS) > 512:
            AUTH_FAILS.clear()
        AUTH_FAILS.setdefault(ip, []).append(time.time())


def clear_auth_fails(ip: str) -> None:
    with AUTH_FAIL_LOCK:
        AUTH_FAILS.pop(ip, None)


def ensure_dirs_and_config() -> dict:
    DATA_DIR.mkdir(parents=True, exist_ok=True)
    BACKUP_DIR.mkdir(parents=True, exist_ok=True)
    CONFIG_DIR.mkdir(parents=True, exist_ok=True)
    try:
        os.chmod(CONFIG_DIR, 0o700)
        os.chmod(DATA_DIR, 0o700)
    except OSError:
        pass

    cfg = {}
    if CONFIG_PATH.exists():
        try:
            cfg = json.loads(CONFIG_PATH.read_text(encoding="utf-8"))
        except Exception:
            cfg = {}

    changed = False
    if not cfg.get("token") or len(str(cfg.get("token", ""))) < 32:
        cfg["token"] = secrets.token_hex(32)
        changed = True
    if "bind_host" not in cfg:
        cfg["bind_host"] = os.environ.get("BAYS_BIND_HOST", "127.0.0.1")
        changed = True
    if "port" not in cfg:
        cfg["port"] = int(os.environ.get("BAYS_PORT", "8788"))
        changed = True

    if changed or not CONFIG_PATH.exists():
        CONFIG_PATH.write_text(json.dumps(cfg, indent=2), encoding="utf-8")
        try:
            os.chmod(CONFIG_PATH, 0o600)
        except OSError:
            pass
    return cfg


# MARK: - SQLite WAL Database & Crash-Safe Job Ledger

def get_db() -> sqlite3.Connection:
    conn = sqlite3.connect(str(DB_PATH), timeout=20.0, check_same_thread=False)
    conn.row_factory = sqlite3.Row
    conn.execute("PRAGMA journal_mode=WAL;")
    conn.execute("PRAGMA synchronous=NORMAL;")
    return conn


def init_db() -> None:
    with DB_LOCK:
        conn = get_db()
        try:
            conn.executescript(
                """
                CREATE TABLE IF NOT EXISTS jobs (
                    id TEXT PRIMARY KEY,
                    name TEXT NOT NULL,
                    schedule TEXT NOT NULL,
                    kind TEXT NOT NULL DEFAULT 'shell',
                    command TEXT NOT NULL,
                    tier TEXT NOT NULL DEFAULT 'auto',
                    enabled INTEGER NOT NULL DEFAULT 1,
                    status TEXT NOT NULL DEFAULT 'idle',
                    notify_on_finish INTEGER NOT NULL DEFAULT 1,
                    last_run_at TEXT,
                    last_exit_code INTEGER,
                    last_output_preview TEXT,
                    next_run_epoch REAL DEFAULT 0,
                    heartbeat_epoch REAL DEFAULT 0
                );

                CREATE TABLE IF NOT EXISTS job_runs (
                    id TEXT PRIMARY KEY,
                    job_id TEXT NOT NULL,
                    started_at TEXT NOT NULL,
                    finished_at TEXT,
                    status TEXT NOT NULL,
                    exit_code INTEGER NOT NULL DEFAULT 0,
                    output TEXT NOT NULL DEFAULT ''
                );

                CREATE TABLE IF NOT EXISTS action_ledger (
                    action_key TEXT PRIMARY KEY,
                    job_id TEXT NOT NULL,
                    created_at TEXT NOT NULL,
                    state TEXT NOT NULL
                );

                CREATE TABLE IF NOT EXISTS memories (
                    id TEXT PRIMARY KEY,
                    category TEXT NOT NULL DEFAULT 'fact',
                    content TEXT NOT NULL,
                    sensitivity TEXT NOT NULL DEFAULT 'personal',
                    pinned INTEGER NOT NULL DEFAULT 0,
                    source_ref TEXT NOT NULL DEFAULT 'pc',
                    created_at TEXT NOT NULL,
                    updated_at TEXT NOT NULL
                );

                CREATE TABLE IF NOT EXISTS kv_config (
                    key TEXT PRIMARY KEY,
                    value TEXT NOT NULL
                );
                """
            )
            try:
                conn.execute("CREATE VIRTUAL TABLE IF NOT EXISTS memories_fts USING fts5(id UNINDEXED, content);")
            except sqlite3.OperationalError:
                pass
            conn.commit()
        finally:
            conn.close()


def reconcile_stale_leases() -> None:
    """Saat startup setelah mati lampu/crash, pulihkan job yang tertinggal berstatus running."""
    with DB_LOCK:
        conn = get_db()
        try:
            stale = conn.execute("SELECT id, name, tier FROM jobs WHERE status = 'running'").fetchall()
            for row in stale:
                jid = row["id"]
                tier = row["tier"]
                new_status = "awaiting_approval" if tier == "approval" else "interrupted"
                conn.execute(
                    "UPDATE jobs SET status = ?, last_output_preview = ? WHERE id = ?",
                    (new_status, f"[{now_iso()}] Dipulihkan pasca restart daemon.", jid),
                )
            conn.commit()
        finally:
            conn.close()


def kv_get(key: str, default: dict) -> dict:
    with DB_LOCK:
        conn = get_db()
        try:
            row = conn.execute("SELECT value FROM kv_config WHERE key = ?", (key,)).fetchone()
            if not row:
                return default
            return json.loads(row["value"])
        except Exception:
            return default
        finally:
            conn.close()


def kv_set(key: str, val: dict) -> None:
    with DB_LOCK:
        conn = get_db()
        try:
            conn.execute(
                "INSERT INTO kv_config(key, value) VALUES(?, ?) ON CONFLICT(key) DO UPDATE SET value=excluded.value",
                (key, json.dumps(val)),
            )
            conn.commit()
        finally:
            conn.close()


# MARK: - Push Notifier (Telegram Bot API & ntfy)

def send_notification(title: str, message: str, job_id: str = "") -> str:
    cfg = kv_get("notifier", {})
    results = []

    if cfg.get("telegramEnabled") and cfg.get("telegramBotToken") and cfg.get("telegramChatId"):
        tok = cfg["telegramBotToken"].strip()
        chat_id = cfg["telegramChatId"].strip()
        text = f"*{title}*\n{message}"
        if job_id:
            text += f"\n\nBuka: `baysai://job/{job_id}`"
        url = f"https://api.telegram.org/bot{tok}/sendMessage"
        payload = json.dumps({"chat_id": chat_id, "text": text[:3900]}).encode("utf-8")
        req = urllib.request.Request(url, data=payload, headers={"Content-Type": "application/json"}, method="POST")
        try:
            with urllib.request.urlopen(req, timeout=12) as resp:
                results.append(f"Telegram HTTP {resp.status}")
        except Exception as exc:
            results.append(f"Telegram gagal: {exc}")

    if cfg.get("ntfyEnabled") and cfg.get("ntfyTopic"):
        srv = (cfg.get("ntfyServerUrl") or "https://ntfy.sh").rstrip("/")
        topic = cfg["ntfyTopic"].strip().lstrip("/")
        headers = {"Title": title[:120]}
        if job_id:
            headers["Click"] = f"baysai://job/{job_id}"
        if cfg.get("ntfyToken"):
            headers["Authorization"] = f"Bearer {cfg['ntfyToken'].strip()}"
        req = urllib.request.Request(f"{srv}/{topic}", data=message[:3500].encode("utf-8"), headers=headers, method="POST")
        try:
            with urllib.request.urlopen(req, timeout=12) as resp:
                results.append(f"ntfy HTTP {resp.status}")
        except Exception as exc:
            results.append(f"ntfy gagal: {exc}")

    return ", ".join(results) if results else "Belum ada kanal notifikasi aktif."


# MARK: - Metrik Sistem Ubuntu

def read_cpu_percent() -> float:
    try:
        def snap():
            parts = Path("/proc/stat").read_text().splitlines()[0].split()[1:]
            vals = [int(x) for x in parts]
            idle = vals[3] + (vals[4] if len(vals) > 4 else 0)
            return idle, sum(vals)

        i1, t1 = snap()
        time.sleep(0.12)
        i2, t2 = snap()
        dt = max(t2 - t1, 1)
        return round(max(0.0, min(100.0, (1.0 - (i2 - i1) / dt) * 100.0)), 1)
    except Exception:
        return 0.0


def read_ram_mb() -> tuple[int, int]:
    try:
        info = {}
        for line in Path("/proc/meminfo").read_text().splitlines():
            if ":" in line:
                k, v = line.split(":", 1)
                info[k.strip()] = int(v.strip().split()[0])
        total_kb = info.get("MemTotal", 1024)
        avail_kb = info.get("MemAvailable", info.get("MemFree", 0))
        used_mb = max(0, (total_kb - avail_kb) // 1024)
        return used_mb, max(1, total_kb // 1024)
    except Exception:
        return 0, 1024


def collect_system_status() -> dict:
    uptime_sec = 0
    try:
        uptime_sec = int(float(Path("/proc/uptime").read_text().split()[0]))
    except Exception:
        pass
    hours, rem = divmod(uptime_sec, 3600)
    days, hours = divmod(hours, 24)
    mins = rem // 60
    uptime_human = f"{days}h {hours}j {mins}m" if days > 0 else f"{hours}j {mins}m"

    os_name = platform.system() + " " + platform.release()
    os_rel = Path("/etc/os-release")
    if os_rel.exists():
        for line in os_rel.read_text(errors="ignore").splitlines():
            if line.startswith("PRETTY_NAME="):
                os_name = line.split("=", 1)[1].strip().strip('"')
                break

    ram_used, ram_total = read_ram_mb()
    du = shutil.disk_usage(str(Path.home()))
    disk_total_gb = round(du.total / (1024 ** 3), 2)
    disk_used_gb = round((du.total - du.free) / (1024 ** 3), 2)
    try:
        la = os.getloadavg()
        load_str = f"{la[0]:.2f}, {la[1]:.2f}, {la[2]:.2f}"
    except Exception:
        load_str = "0.00"

    top_procs = []
    try:
        out = subprocess.check_output(
            ["ps", "-eo", "pid,comm,%cpu,%mem", "--sort=-%cpu"],
            text=True,
            timeout=4,
        )
        for line in out.splitlines()[1:9]:
            cols = line.split(None, 3)
            if len(cols) == 4:
                top_procs.append({
                    "pid": int(cols[0]),
                    "name": cols[1],
                    "cpuPercent": float(cols[2]),
                    "memPercent": float(cols[3]),
                })
    except Exception:
        pass

    return {
        "hostname": socket.gethostname(),
        "osName": os_name,
        "uptimeSeconds": uptime_sec,
        "uptimeHuman": uptime_human,
        "cpuPercent": read_cpu_percent(),
        "cpuCores": os.cpu_count() or 1,
        "ramUsedMB": ram_used,
        "ramTotalMB": ram_total,
        "diskUsedGB": disk_used_gb,
        "diskTotalGB": max(disk_total_gb, 0.1),
        "loadAvg": load_str,
        "hasIncus": shutil.which("incus") is not None,
        "hasDocker": shutil.which("docker") is not None,
        "hasTmux": shutil.which("tmux") is not None,
        "topProcesses": top_procs,
    }


# MARK: - Exec, Files, Screenshot (dengan Policy Gate Deterministik untuk Origin Agent)

AGENT_BLOCKED_COMMAND_PATTERNS = [
    "rm -rf /",
    "rm -rf /*",
    "rm -rf ~",
    "rm -rf $home",
    ":(){:|:&};:",
    "mkfs.",
    "dd of=/dev/",
    "/etc/shadow",
    "/etc/sudoers",
    ".config/bays-daemon",
    ".ssh/id_",
    ".ssh/authorized_keys",
]

# Ronde 30 (C2): prefix terproteksi file agent disamakan dengan exec
# (sebelumnya hanya .ssh/bays-daemon/shadow/sudoers, jadi agent bisa
# membaca .aws/.gnupg/dll lewat op file). Dipakai bersama oleh policy
# exec (cwd) dan policy file.
_HOME = Path.home()
AGENT_PROTECTED_PATH_PREFIXES = [
    str((_HOME / ".config" / "bays-daemon").resolve()),
    str((_HOME / ".ssh").resolve()),
    str((_HOME / ".aws").resolve()),
    str((_HOME / ".gnupg").resolve()),
    str((_HOME / ".kube").resolve()),
    str((_HOME / ".docker").resolve()),
    str((_HOME / ".azure").resolve()),
    str((_HOME / ".config" / "gcloud").resolve()),
    str((_HOME / ".config" / "systemd").resolve()),
    # RONDE32_C2_PROTECTED_SECRET_PATHS: data daemon sendiri, profil
    # browser (cookie/session), keyring, gh/git credential store.
    str((_HOME / ".local" / "share" / "bays-daemon").resolve()),
    str((_HOME / ".local" / "share" / "bayybays-pcd").resolve()),
    str((_HOME / ".config" / "bayybays-pcd").resolve()),
    str((_HOME / ".config" / "google-chrome").resolve()),
    str((_HOME / ".config" / "chromium").resolve()),
    str((_HOME / ".config" / "BraveSoftware").resolve()),
    str((_HOME / ".config" / "microsoft-edge").resolve()),
    str((_HOME / ".mozilla").resolve()),
    str((_HOME / ".local" / "share" / "keyrings").resolve()),
    str((_HOME / ".password-store").resolve()),
    str((_HOME / ".config" / "gh").resolve()),
    str((_HOME / ".bashrc").resolve()),
    str((_HOME / ".profile").resolve()),
    str((_HOME / ".zshrc").resolve()),
    str((_HOME / ".env").resolve()),
    str((_HOME / ".netrc").resolve()),
    str((_HOME / "credentials").resolve()),
    "/etc/shadow",
    "/etc/sudoers",
]
# Nama file sensitif di mana pun (mis. project/.env) juga tertutup
# untuk op file agent.
AGENT_PROTECTED_FILE_NAMES = {
    ".env", ".netrc", "credentials", ".bashrc", ".profile", ".zshrc",
    ".git-credentials", ".npmrc", ".pypirc", ".dockercfg",
}
# RONDE32_C2_PROTECTED_SECRET_PATHS: pola nama di mana pun.
AGENT_PROTECTED_NAME_PATTERNS = [
    ".env*", "*.pem", "*.key", "*.p12", "*.pfx", "*.keystore",
    "id_rsa*", "id_ed25519*", "id_ecdsa*", "id_dsa*",
    "credentials*", "*_credentials", ".git-credentials",
]
AGENT_PROTECTED_COMPONENTS = {
    "google-chrome", "chromium", "bravesoftware", "microsoft-edge",
    ".mozilla", "keyrings", ".password-store", "bays-daemon",
    "bayybays-pcd",
}


def is_protected_agent_path(target: Path) -> bool:
    t_str = str(target)
    if target.name.lower() in AGENT_PROTECTED_FILE_NAMES:
        return True
    if any(fnmatch.fnmatch(target.name.lower(), pat)
           for pat in AGENT_PROTECTED_NAME_PATTERNS):
        return True
    if any(part.lower() in AGENT_PROTECTED_COMPONENTS
           for part in target.parts):
        return True
    return any(t_str == pref or t_str.startswith(pref + "/")
               for pref in AGENT_PROTECTED_PATH_PREFIXES)


def is_protected_ancestor(target: Path) -> bool:
    """RONDE32_C2_PROTECTED_ANCESTOR: target adalah induk (atau
    sama) dari path terproteksi, mis. hapus ~/.config ikut
    menghapus .config/bays-daemon + profil browser."""
    t_str = str(target)
    if t_str in ("/", str(_HOME.resolve()),
                 str((_HOME / ".config").resolve()),
                 str((_HOME / ".local").resolve()),
                 str((_HOME / ".local" / "share").resolve())):
        return True
    return any(pref == t_str or pref.startswith(t_str + "/")
               for pref in AGENT_PROTECTED_PATH_PREFIXES)


def normalize_origin(raw) -> str:
    """Ronde 30 (C2): normalisasi origin strip+lower di semua jalur
    (sebelumnya hanya lower, jadi ' agent ' lolos sebagai user)."""
    return str(raw).strip().lower()


def require_explicit_origin(body: dict, allow_agent: bool = True):
    """RONDE32_C4_ORIGIN_REQUIRED_MUTATION: origin wajib eksplisit
    (user|agent) untuk semua mutasi daemon; tanpa origin / origin
    tak dikenal ditolak, agent ditolak untuk approve/configure/
    delete-VM (allow_agent=False). Return (origin, error|None)."""
    if not isinstance(body, dict) or "origin" not in body:
        return "", (400, {"error": "ORIGIN_REQUIRED: origin wajib eksplisit untuk mutasi daemon."})
    origin = normalize_origin(body.get("origin"))
    if origin not in ("user", "agent"):
        return "", (400, {"error": "ORIGIN_INVALID: origin harus 'user' atau 'agent'."})
    if origin == "agent" and not allow_agent:
        return origin, (403, {"error": "ORIGIN_AGENT_FORBIDDEN: aksi approve/configure/delete ini hanya untuk origin user."})
    return origin, None


def canonicalize_pc_exec_command(raw: str) -> str:
    """Ronde 29 (C8): normalisasi salinan perintah sebelum regex —
    sama persis dengan PCCommandPolicyGate di iOS. Buka kutip
    pembungkus, ~/$HOME/${HOME}/"/Users/<u>"/"/home/<u>" menjadi
    <HOME>, // menjadi /, selesaikan /./ dan /../."""
    cmd = str(raw).strip()
    # RONDE32_C3_EXEC_BACKSLASH_VAR_NORMALIZE: r\m, \rm, rm\ -rf,
    # $IFS/${IFS} sebagai pemisah, ${HOME:-..} -> <HOME>, variabel
    # lain -> <VAR> agar rm/command lewat variabel terdeteksi.
    cmd = re.sub(r"\$\{IFS[^}]*\}|\$IFS\b", " ", cmd)
    cmd = re.sub(r"\$\{HOME[^}]*\}", "<HOME>", cmd)
    cmd = re.sub(r"\$\{[A-Za-z_][A-Za-z0-9_]*[^}]*\}", "<VAR>", cmd)
    cmd = re.sub(r"\$[A-Za-z_][A-Za-z0-9_]*",
                 lambda m: "<HOME>" if m.group(0) == "$HOME" else "<VAR>", cmd)
    cmd = re.sub(r"\\(.)", r"\1", cmd)
    for _ in range(3):
        if len(cmd) >= 2 and ((cmd[0] == '"' and cmd[-1] == '"')
                              or (cmd[0] == "'" and cmd[-1] == "'")):
            cmd = cmd[1:-1].strip()
        else:
            break
    cmd = cmd.replace('"', "").replace("'", "")
    cmd = cmd.replace("${HOME}", "<HOME>").replace("$HOME", "<HOME>")
    cmd = re.sub(r"/(?:Users|home)/[^/\s;|&()<>`]+", "<HOME>", cmd)
    cmd = re.sub(r"(^|[\s=:(])~(?=/|\s|$|[;&|)`])", r"\1<HOME>", cmd)
    while "//" in cmd:
        cmd = cmd.replace("//", "/")
    for _ in range(16):
        before = cmd
        cmd = cmd.replace("/./", "/")
        # RONDE34_C2_CANON_DOT_COMPONENT: komponen ./.. tidak
        # ikut teresolusi (a/../.. bukan a).
        cmd = re.sub(r"/(?!\.\.?(?:/|\s|$|[;&|)`]))[^/\s;|&()<>`]+/\.\.(?=/|\s|$|[;&|)`])", "", cmd)
        if cmd.endswith("/."):
            cmd = cmd[:-2]
        if cmd == before:
            break
    return cmd


def _rm34_dangerous_target(tok: str) -> bool:
    """RONDE34_C1_RM_PARENT_GLOB mirror Swift: induk/glob cwd,
    net-depth, escapes>=2, stack absolut, ~user, glob .*//**."""
    if tok.startswith("~"):
        return True
    system_roots = {"etc", "usr", "var", "bin", "sbin", "system",
                    "library", "applications", "private", "opt",
                    "boot", "dev", "proc", "sys"}
    if tok.startswith("/") or tok.startswith("<HOME>"):
        stack, escapes = [], 0
        for part in tok.lower().split("/"):
            if part in ("", ".", "<home>"):
                continue
            elif part == "..":
                if stack:
                    stack.pop()
                else:
                    escapes += 1
            else:
                stack.append(part)
        if escapes > 0:
            return True
        if tok.startswith("<HOME>"):
            return not stack or stack in (["*"], [".*"], ["**"])
        if not stack:
            return True
        return (stack[0] in system_roots
                and (len(stack) == 1
                     or (len(stack) == 2 and stack[1] in ("*", "."))))
    stack, escapes = [], 0
    for part in tok.split("/"):
        if part in ("", "."):
            continue
        elif part == "..":
            if stack:
                stack.pop()
            else:
                escapes += 1
        else:
            stack.append(part)
    if not stack:
        return True
    if escapes >= 2:
        return True
    return len(stack) == 1 and stack[0] in ("*", "**", ".*")


def pc_exec_forbidden_target(canonical: str) -> bool:
    """Target sensitif hard-block PC_EXEC_FORBIDDEN_TARGET:
    direktori kredensial <HOME> dan rm rekursif / atau <HOME>
    (termasuk di dalam $(...)/backtick)."""
    sensitive = (
        r"<HOME>/\.(?:ssh|aws|gnupg|kube|docker|azure)(?:/|\s|$|[;&|)`])"
        r"|<HOME>/\.config/(?:bays-daemon|bayybays-pcd|gcloud|google-chrome|chromium|BraveSoftware|microsoft-edge|gh)(?:/|\s|$|[;&|)`])"
        r"|<HOME>/\.local/share/(?:bays-daemon|bayybays-pcd|keyrings)(?:/|\s|$|[;&|)`])"
        r"|<HOME>/(?:\.mozilla|\.password-store)(?:/|\s|$|[;&|)`])"
        r"|(?:^|[\s/])(?:\.git-credentials|\.npmrc|\.env[^/\s]*|id_(?:rsa|ed25519|ecdsa)[^/\s]*|[^/\s]*\.(?:pem|key|p12|pfx))(?:\s|$|[;&|)`])"
        r"|/etc/(?:shadow|sudoers)(?:\s|$|[;&|)`])"
    )
    if re.search(sensitive, canonical, re.IGNORECASE):
        return True
    # RONDE32_C3_FIND_DELETE_VAR_RM: find -delete/-exec rm, command
    # atau target rm lewat variabel (<VAR>), rm rekursif home/root/./*
    lower = canonical.lower()
    if re.search(r"(?:^|[\s;&|(`])(?:\S*/)?find\b[^;&|]*\s-delete\b", lower):
        return True
    if re.search(r"(?:^|[\s;&|(`])(?:\S*/)?find\b[^;&|]*-exec(?:dir)?\s+(?:\S*/)?(?:rm|shred)\b", lower):
        return True
    if re.search(r"(?:^|[;&|]\s*)<VAR>(?:\s|$)", canonical):
        return True
    for segment in re.split(r"[;&|]+", canonical):
        tokens = [t.strip("()`") for t in segment.split()]
        tokens = [t for t in tokens if t]
        for idx, tok in enumerate(tokens):
            if tok.rsplit("/", 1)[-1].lower() != "rm":
                continue
            # RONDE34_C6_RM_TWO_PASS mirror Swift.
            args = tokens[idx + 1:]
            recursive = False
            for nxt in args:
                if nxt == "--":
                    break
                if nxt == "--recursive":
                    recursive = True
                elif nxt.startswith("-") and not nxt.startswith("--") \
                        and len(nxt) > 1 and ("r" in nxt[1:] or "R" in nxt[1:]):
                    recursive = True
            seen_dashdash = False
            for nxt in args:
                if nxt == "--" and not seen_dashdash:
                    seen_dashdash = True
                    continue
                if not seen_dashdash and nxt.startswith("-") and len(nxt) > 1:
                    continue
                if nxt == "<VAR>" or nxt.startswith("<VAR>/"):
                    return True
                if recursive and _rm34_dangerous_target(nxt):
                    return True
    return False


def check_agent_command_policy(command: str, cwd: str, origin: str) -> str | None:
    if normalize_origin(origin) != "agent":
        return None
    canonical = canonicalize_pc_exec_command(command)
    if pc_exec_forbidden_target(canonical):
        return ("PC_EXEC_FORBIDDEN_TARGET: perintah menyentuh target sensitif "
                "(kredensial <HOME> atau rm rekursif / / <HOME>) dan diblokir "
                "keras oleh Policy Engine Daemon.")
    lower_cmd = canonical.lower().strip()
    compact = " ".join(lower_cmd.split())
    for pat in AGENT_BLOCKED_COMMAND_PATTERNS:
        if pat in compact:
            return f"Ditolak oleh Policy Engine Daemon: perintah agent menyentuh pola terlarang ('{pat}')."
    if cwd:
        resolved_cwd = str(resolve_user_path(cwd))
        for pref in AGENT_PROTECTED_PATH_PREFIXES:
            if resolved_cwd == pref or resolved_cwd.startswith(pref + "/"):
                return f"Ditolak oleh Policy Engine Daemon: direktori kerja '{resolved_cwd}' terlindungi dari agent."
    return None


def check_agent_file_policy(op: str, target: Path, origin: str) -> str | None:
    t_str = str(target)
    # RONDE32_C2_PROTECTED_ANCESTOR: hapus induk terproteksi
    # ditolak untuk SEMUA origin (termasuk user via agent tool).
    if op == "delete" and is_protected_ancestor(target):
        return (f"PROTECTED_ANCESTOR_DELETE_BLOCKED: '{t_str}' adalah "
                "induk path terproteksi, penghapusan ditolak.")
    if normalize_origin(origin) != "agent":
        return None
    if is_protected_agent_path(target):
        return f"Ditolak oleh Policy Engine Daemon: path '{t_str}' terlindungi dari akses otomatis agent."
    if op in ("write", "delete", "mkdir", "upload") and is_protected_ancestor(target):
        return (f"PROTECTED_ANCESTOR_WRITE_BLOCKED: '{t_str}' adalah "
                "induk path terproteksi, mutasi agent ditolak.")
    if op in ("write", "delete", "upload") and t_str.startswith("/etc"):
        return "Ditolak oleh Policy Engine Daemon: agent tidak diizinkan memodifikasi /etc."
    return None


def run_capped(cmd: list, timeout_sec: float, max_bytes: int = 131072,
               cwd: str | None = None, env: dict | None = None) -> dict:
    """Ronde 30 (C3): jalankan subprocess dengan output streaming
    ber-cap. stdout/stderr dibaca per chunk di thread terpisah dan
    hanya disimpan sampai max_bytes per stream; process group
    dibunuh begitu cap atau timeout tercapai, jadi output raksasa
    tidak pernah ditampung utuh di RAM (capture_output lama).
    Hasil: {returncode, stdout: bytes, stderr: bytes, truncated,
    timed_out}. returncode 124 bila timeout."""
    proc = subprocess.Popen(
        cmd, cwd=cwd, env=env,
        stdout=subprocess.PIPE, stderr=subprocess.PIPE,
        start_new_session=True,
    )
    bufs: dict[str, bytearray] = {"stdout": bytearray(), "stderr": bytearray()}
    totals = {"stdout": 0, "stderr": 0}
    cap_hit = threading.Event()

    def reader(stream, key: str) -> None:
        try:
            while True:
                chunk = stream.read1(8192) if hasattr(stream, "read1") else stream.read(8192)
                if not chunk:
                    break
                totals[key] += len(chunk)
                room = max_bytes - len(bufs[key])
                if room > 0:
                    bufs[key].extend(chunk[:room])
                if totals[key] > max_bytes:
                    cap_hit.set()
        except (OSError, ValueError):
            pass

    threads = [
        threading.Thread(target=reader, args=(proc.stdout, "stdout"), daemon=True),
        threading.Thread(target=reader, args=(proc.stderr, "stderr"), daemon=True),
    ]
    for t in threads:
        t.start()
    deadline = time.monotonic() + max(0.1, float(timeout_sec))
    timed_out = False
    while proc.poll() is None:
        if cap_hit.is_set():
            break
        if time.monotonic() >= deadline:
            timed_out = True
            break
        time.sleep(0.02)
    if proc.poll() is None:
        # Cap/timeout: bunuh seluruh process group agar anak proses
        # tidak terus menulis / menggantung.
        try:
            os.killpg(os.getpgid(proc.pid), signal.SIGKILL)
        except (OSError, ProcessLookupError):
            try:
                proc.kill()
            except OSError:
                pass
    try:
        returncode = proc.wait(timeout=5)
    except subprocess.TimeoutExpired:
        returncode = proc.poll() if proc.poll() is not None else -9
    for t in threads:
        t.join(timeout=2)
    if timed_out:
        returncode = 124
    return {
        "returncode": returncode,
        "stdout": bytes(bufs["stdout"]),
        "stderr": bytes(bufs["stderr"]),
        "truncated": totals["stdout"] > max_bytes or totals["stderr"] > max_bytes,
        "timed_out": timed_out,
    }


def run_bash_command(command: str, cwd: str = "", timeout_sec: int = 30, max_bytes: int = 131072, origin: str = "user") -> dict:
    policy_err = check_agent_command_policy(command, cwd, origin)
    if policy_err:
        return {"exitCode": 126, "stdout": "", "stderr": policy_err, "truncated": False}
    work_dir = str(Path(cwd).expanduser()) if cwd else str(Path.home())
    if not os.path.isdir(work_dir):
        work_dir = str(Path.home())
    try:
        # Ronde 30 (C3): streaming ber-cap, bukan capture_output utuh.
        res = run_capped(
            ["/bin/bash", "-lc", command],
            timeout_sec=max(2, min(timeout_sec, 300)),
            max_bytes=max_bytes,
            cwd=work_dir,
        )
        if res["timed_out"]:
            return {
                "exitCode": 124,
                "stdout": res["stdout"].decode("utf-8", errors="replace"),
                "stderr": f"Timeout melewati {timeout_sec} detik.",
                "truncated": res["truncated"],
            }
        return {
            "exitCode": res["returncode"],
            "stdout": res["stdout"].decode("utf-8", errors="replace"),
            "stderr": res["stderr"].decode("utf-8", errors="replace"),
            "truncated": res["truncated"],
        }
    except Exception as exc:
        return {"exitCode": -1, "stdout": "", "stderr": str(exc), "truncated": False}


def resolve_user_path(raw_path: str) -> Path:
    if not raw_path or raw_path.strip() in ("", "~"):
        return Path.home().resolve()
    p = Path(raw_path).expanduser()
    if not p.is_absolute():
        p = Path.home() / p
    return p.resolve()


def handle_files_op(body: dict) -> tuple[int, dict]:
    op = str(body.get("op", "list")).strip().lower()
    # Ronde 30 (C2): origin wajib eksplisit untuk semua op file;
    # tanpa origin tidak bisa dibedakan agent vs user, jadi ditolak
    # (sebelumnya default "user" sehingga agent lolos policy).
    if "origin" not in body or not normalize_origin(body.get("origin", "")):
        return 400, {"error": "ORIGIN_REQUIRED: origin wajib eksplisit untuk operasi file."}
    origin = normalize_origin(body.get("origin"))
    target = resolve_user_path(str(body.get("path", "")))
    policy_err = check_agent_file_policy(op, target, origin)
    if policy_err:
        return 403, {"error": policy_err}

    if op == "list":
        if not target.exists() or not target.is_dir():
            return 404, {"error": f"Direktori tidak ditemukan: {target}"}
        items = []
        for entry in sorted(target.iterdir(), key=lambda x: (not x.is_dir(), x.name.lower()))[:300]:
            try:
                st = entry.stat()
                mtime = datetime.datetime.fromtimestamp(st.st_mtime).strftime("%Y-%m-%d %H:%M")
                items.append({
                    "name": entry.name,
                    "path": str(entry),
                    "isDir": entry.is_dir(),
                    "size": int(st.st_size),
                    "modifiedAt": mtime,
                })
            except OSError:
                continue
        return 200, {"cwd": str(target), "items": items}

    if op == "read":
        if not target.is_file():
            return 404, {"error": f"File tidak ditemukan: {target}"}
        if target.stat().st_size > 2 * 1024 * 1024:
            return 413, {"error": "File teks > 2 MB, gunakan fitur unduh."}
        return 200, {"content": target.read_text(encoding="utf-8", errors="replace")}

    if op == "write":
        content = str(body.get("content", ""))
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text(content, encoding="utf-8")
        return 200, {"message": f"Tersimpan: {target} ({len(content)} chars)"}

    if op == "mkdir":
        target.mkdir(parents=True, exist_ok=True)
        return 200, {"message": f"Folder dibuat: {target}"}

    if op == "delete":
        if target in (Path("/"), Path.home().resolve()):
            return 403, {"error": "Dilarang menghapus root atau home utama."}
        if not target.exists():
            return 404, {"error": "Target tidak ditemukan."}
        if target.is_dir():
            shutil.rmtree(target)
        else:
            target.unlink()
        return 200, {"message": f"Dihapus: {target.name}"}

    if op == "upload":
        raw_b64 = str(body.get("base64", ""))
        data = base64.b64decode(raw_b64)
        if len(data) > 10 * 1024 * 1024:
            return 413, {"error": "Maksimal upload 10 MB."}
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_bytes(data)
        return 200, {"message": f"Terunggah ke {target} ({len(data)} byte)"}

    if op == "download":
        if not target.is_file():
            return 404, {"error": "File tidak ditemukan."}
        if target.stat().st_size > 10 * 1024 * 1024:
            return 413, {"error": "File > 10 MB."}
        data = target.read_bytes()
        return 200, {"name": target.name, "base64": base64.b64encode(data).decode("ascii")}

    return 400, {"error": f"Operasi file tidak dikenal: {op}"}


def downscale_jpeg_if_needed(img_path: str, max_width: int = 1280, quality: int = 75) -> None:
    clamped_w = max(320, min(int(max_width), 2560))
    clamped_q = max(40, min(int(quality), 90))
    resized_path = img_path + ".resized.jpg"
    try:
        if shutil.which("ffmpeg"):
            fv_q = max(2, min(int((100 - clamped_q) / 4), 18))
            cmd = [
                "ffmpeg", "-y", "-loglevel", "error", "-i", img_path,
                "-vf", f"scale='min({clamped_w},iw)':-2",
                "-frames:v", "1", "-q:v", str(fv_q), resized_path,
            ]
            r = subprocess.run(cmd, capture_output=True, timeout=8)
            if r.returncode == 0 and os.path.exists(resized_path) and os.path.getsize(resized_path) > 0:
                os.replace(resized_path, img_path)
                return
        if shutil.which("convert"):
            cmd = ["convert", img_path, "-resize", f"{clamped_w}x>", "-quality", str(clamped_q), resized_path]
            r = subprocess.run(cmd, capture_output=True, timeout=8)
            if r.returncode == 0 and os.path.exists(resized_path) and os.path.getsize(resized_path) > 0:
                os.replace(resized_path, img_path)
                return
        try:
            from PIL import Image  # type: ignore
            with Image.open(img_path) as im:
                rgb = im.convert("RGB")
                if rgb.width > clamped_w:
                    new_h = max(1, int(rgb.height * (clamped_w / float(rgb.width))))
                    rgb = rgb.resize((clamped_w, new_h))
                rgb.save(resized_path, format="JPEG", quality=clamped_q, optimize=True)
            if os.path.exists(resized_path) and os.path.getsize(resized_path) > 0:
                os.replace(resized_path, img_path)
        except Exception:
            pass
    finally:
        if os.path.exists(resized_path):
            try:
                os.remove(resized_path)
            except OSError:
                pass


def capture_desktop_screenshot(max_width: int = 1280) -> dict:
    with tempfile.NamedTemporaryFile(suffix=".jpg", delete=False) as tmp:
        tmp_path = tmp.name
    try:
        env = os.environ.copy()
        env.setdefault("DISPLAY", ":0")
        commands = []
        if shutil.which("grim"):
            commands.append(["grim", "-t", "jpeg", "-q", "75", tmp_path])
        if shutil.which("scrot"):
            commands.append(["scrot", "-o", "-q", "75", tmp_path])
        if shutil.which("gnome-screenshot"):
            commands.append(["gnome-screenshot", "-f", tmp_path])
        if shutil.which("import"):
            commands.append(["import", "-window", "root", "-quality", "75", tmp_path])

        if not commands:
            return {
                "ok": False,
                "status": "NO_TOOL",
                "error": "Tool screenshot belum terpasang di Ubuntu (sudo apt install scrot atau grim).",
            }

        last_err = ""
        for cmd in commands:
            res = subprocess.run(cmd, env=env, capture_output=True, text=True, timeout=10)
            if res.returncode == 0 and os.path.exists(tmp_path) and os.path.getsize(tmp_path) > 0:
                downscale_jpeg_if_needed(tmp_path, max_width=max_width, quality=75)
                b64 = base64.b64encode(Path(tmp_path).read_bytes()).decode("ascii")
                return {"ok": True, "status": "OK", "imageBase64": b64}
            last_err = (res.stderr or res.stdout or "").strip()

        return {
            "ok": False,
            "status": "HEADLESS_OR_LOCKED",
            "error": last_err or "Layar desktop terkunci atau sesi headless tanpa X11/Wayland.",
        }
    finally:
        try:
            os.remove(tmp_path)
        except OSError:
            pass


# MARK: - VM & Container Orchestrator (Incus KVM/LXC + Docker)

DOCKER_TEMPLATE_IMAGES = {
    "ubuntu": "ubuntu:24.04",
    "debian": "debian:12",
    "alpine": "alpine:latest",
    "python": "python:3.12-slim",
    "node": "node:22-alpine",
}

INCUS_TEMPLATE_IMAGES = {
    "ubuntu": "images:ubuntu/24.04",
    "debian": "images:debian/12",
    "alpine": "images:alpine/3.20",
}


def list_vms() -> list[dict]:
    instances = []
    if shutil.which("incus"):
        try:
            out = subprocess.check_output(["incus", "list", "--format=json"], text=True, timeout=12)
            for item in json.loads(out):
                itype = item.get("type", "container")
                eng = "incus-vm" if itype == "virtual-machine" else "incus-lxc"
                ipv4 = "—"
                st_net = (item.get("state") or {}).get("network") or {}
                for net_name, net_val in st_net.items():
                    if net_name == "lo":
                        continue
                    for addr in net_val.get("addresses", []):
                        if addr.get("family") == "inet":
                            ipv4 = addr.get("address", "—")
                            break
                cfg = item.get("config") or {}
                instances.append({
                    "name": item.get("name", "incus-inst"),
                    "engine": eng,
                    "status": str(item.get("status", "unknown")).lower(),
                    "ipv4": ipv4,
                    "image": cfg.get("image.description", cfg.get("image.os", "")),
                    "cpuLimit": cfg.get("limits.cpu", "auto"),
                    "ramLimit": cfg.get("limits.memory", "auto"),
                    "diskLimit": "auto",
                    "isEphemeral": bool(item.get("ephemeral", False)),
                })
        except Exception:
            pass

    if shutil.which("docker"):
        try:
            out = subprocess.check_output(
                ["docker", "ps", "-a", "--format", "{{.Names}}\t{{.State}}\t{{.Image}}"],
                text=True,
                timeout=10,
            )
            for line in out.splitlines():
                parts = line.split("\t")
                if len(parts) >= 3:
                    instances.append({
                        "name": parts[0],
                        "engine": "docker",
                        "status": parts[1],
                        "ipv4": "bridge",
                        "image": parts[2],
                        "cpuLimit": "host",
                        "ramLimit": "host",
                        "diskLimit": "overlay2",
                        "isEphemeral": False,
                    })
        except Exception:
            pass
    return instances


def create_vm(body: dict) -> tuple[int, dict]:
    engine = str(body.get("engine", "auto")).lower()
    name = "".join(c for c in str(body.get("name", "bays-vm")) if c.isalnum() or c in "-_")[:40] or "bays-vm"
    template = str(body.get("template", "ubuntu")).lower()
    custom_img = str(body.get("customImage", "")).strip()
    # Ronde 30 (C4): customImage masuk sebagai argumen posisi ke
    # incus/docker; nilai berawalan "-" adalah injeksi flag.
    # Validasi referensi image (registry/path:tag@digest) fail-closed.
    if custom_img and (
        custom_img.startswith("-")
        or len(custom_img) > 255
        or ".." in custom_img
        or not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9._\-/:@]*", custom_img)
    ):
        return 400, {"error": "INVALID_IMAGE_REF: referensi image kustom tidak valid."}
    cpus = max(1, min(int(body.get("cpus", 2)), 16))
    ram_mb = max(256, min(int(body.get("ramMB", 2048)), 65536))
    net_mode = str(body.get("networkMode", "bridge")).lower()

    if engine == "auto":
        engine = "incus-lxc" if shutil.which("incus") else ("docker" if shutil.which("docker") else "none")

    if engine.startswith("incus") and shutil.which("incus"):
        img = custom_img if (template == "custom" and custom_img) else INCUS_TEMPLATE_IMAGES.get(template, "images:ubuntu/24.04")
        cmd = ["incus", "launch", img, name]
        if engine == "incus-vm":
            cmd.append("--vm")
        cmd += ["-c", f"limits.cpu={cpus}", "-c", f"limits.memory={ram_mb}MiB"]
        if net_mode == "none":
            cmd += ["--no-profiles"]
        res = subprocess.run(cmd, capture_output=True, text=True, timeout=110)
        if res.returncode != 0:
            return 500, {"error": (res.stderr or res.stdout).strip()}
        return 200, {"message": f"Instance {engine} '{name}' berhasil dibuat."}

    if engine == "docker" and shutil.which("docker"):
        img = custom_img if (template == "custom" and custom_img) else DOCKER_TEMPLATE_IMAGES.get(template, "ubuntu:24.04")
        cmd = [
            "docker", "run", "-dit",
            "--name", name,
            f"--cpus={cpus}",
            f"--memory={ram_mb}m",
        ]
        if net_mode == "none":
            cmd += ["--network", "none"]
        cmd += [img, "sh", "-c", "while true; do sleep 3600; done"]
        res = subprocess.run(cmd, capture_output=True, text=True, timeout=110)
        if res.returncode != 0:
            return 500, {"error": (res.stderr or res.stdout).strip()}
        return 200, {"message": f"Container Docker '{name}' berhasil dibuat."}

    return 400, {"error": "Incus maupun Docker belum terpasang di PC Ubuntu ini."}


def vm_action(body: dict) -> tuple[int, dict]:
    engine = str(body.get("engine", "docker")).lower()
    name = str(body.get("name", "")).strip()
    action = str(body.get("action", "start")).lower()
    if not name:
        return 400, {"error": "Nama instance kosong."}

    if engine.startswith("incus"):
        cmd_map = {
            "start": ["incus", "start", name],
            "stop": ["incus", "stop", "-f", name],
            "restart": ["incus", "restart", name],
            "delete": ["incus", "delete", "-f", name],
        }
    else:
        cmd_map = {
            "start": ["docker", "start", name],
            "stop": ["docker", "stop", name],
            "restart": ["docker", "restart", name],
            "delete": ["docker", "rm", "-f", name],
        }

    cmd = cmd_map.get(action)
    if not cmd:
        return 400, {"error": f"Aksi tidak dikenal: {action}"}
    res = subprocess.run(cmd, capture_output=True, text=True, timeout=50)
    if res.returncode != 0:
        return 500, {"error": (res.stderr or res.stdout).strip()}
    return 200, {"message": f"{action} pada '{name}' berhasil."}


def vm_snapshot(body: dict) -> tuple[int, dict]:
    engine = str(body.get("engine", "docker")).lower()
    name = str(body.get("name", "")).strip()
    op = str(body.get("op", "list")).lower()
    snap_name = "".join(c for c in str(body.get("snapshotName", "snap1")) if c.isalnum() or c in "-_") or "snap1"

    if engine.startswith("incus") and shutil.which("incus"):
        if op == "create":
            r = subprocess.run(["incus", "snapshot", "create", name, snap_name], capture_output=True, text=True, timeout=45)
            if r.returncode != 0:
                return 500, {"error": r.stderr.strip()}
        elif op == "restore":
            r = subprocess.run(["incus", "snapshot", "restore", name, snap_name], capture_output=True, text=True, timeout=45)
            if r.returncode != 0:
                return 500, {"error": r.stderr.strip()}
        info = subprocess.run(["incus", "query", f"/1.0/instances/{name}/snapshots?recursion=1"], capture_output=True, text=True, timeout=15)
        snaps = []
        if info.returncode == 0:
            for item in json.loads(info.stdout or "[]"):
                snaps.append({"name": item.get("name", ""), "createdAt": item.get("created_at", "")})
        return 200, {"snapshots": snaps, "message": f"Operasi snapshot {op} selesai."}

    if engine == "docker" and shutil.which("docker"):
        tag_prefix = f"bays-snap-{name}:"
        if op == "create":
            subprocess.run(["docker", "commit", name, f"{tag_prefix}{snap_name}"], check=False, timeout=45)
        out = subprocess.run(["docker", "images", f"bays-snap-{name}", "--format", "{{.Tag}}\t{{.CreatedAt}}"], capture_output=True, text=True, timeout=15)
        snaps = []
        for line in (out.stdout or "").splitlines():
            parts = line.split("\t")
            snaps.append({"name": parts[0], "createdAt": parts[1] if len(parts) > 1 else ""})
        return 200, {"snapshots": snaps, "message": f"Snapshot image Docker {op} selesai."}

    return 400, {"error": "Engine snapshot tidak tersedia."}


def run_ephemeral_sandbox(body: dict) -> tuple[int, dict]:
    template = str(body.get("template", "alpine")).lower()
    command = str(body.get("command", "uname -a"))
    cpus = max(1, min(int(body.get("cpus", 1)), 4))
    ram_mb = max(256, min(int(body.get("ramMB", 1024)), 8192))
    airgap = bool(body.get("airgap", True))
    timeout_sec = max(5, min(int(body.get("timeoutSec", 45)), 120))
    box_name = f"bays-ephem-{secrets.token_hex(4)}"

    if shutil.which("docker"):
        img = DOCKER_TEMPLATE_IMAGES.get(template, "alpine:latest")
        cmd = [
            "docker", "run", "--rm",
            "--name", box_name,
            f"--cpus={cpus}",
            f"--memory={ram_mb}m",
        ]
        if airgap:
            cmd += ["--network", "none"]
        cmd += [img, "sh", "-lc", command]
        # Ronde 30 (C3): run_capped streaming ber-cap (stdout 32K /
        # stderr 16K seperti format lama; cap gabungan per stream
        # 32000 lalu dipotong per field saat dikembalikan).
        res = run_capped(cmd, timeout_sec=timeout_sec, max_bytes=32000)
        if res["timed_out"]:
            subprocess.run(["docker", "rm", "-f", box_name], capture_output=True, timeout=15)
            return 200, {"engineUsed": "docker", "exitCode": 124,
                         "stdout": res["stdout"].decode("utf-8", errors="replace")[:32000],
                         "stderr": "Sandbox timeout.", "destroyed": True}
        return 200, {
            "engineUsed": "docker",
            "exitCode": res["returncode"],
            "stdout": res["stdout"].decode("utf-8", errors="replace")[:32000],
            "stderr": res["stderr"].decode("utf-8", errors="replace")[:16000],
            "destroyed": True,
        }

    if shutil.which("incus"):
        img = INCUS_TEMPLATE_IMAGES.get(template, "images:alpine/3.20")
        destroyed = False
        try:
            launch_cmd = ["incus", "launch", img, box_name, "--ephemeral", "-c", f"limits.cpu={cpus}", "-c", f"limits.memory={ram_mb}MiB"]
            if airgap:
                launch_cmd.append("--no-profiles")
            lr = subprocess.run(launch_cmd, capture_output=True, text=True, timeout=60)
            if lr.returncode != 0:
                return 500, {"error": lr.stderr.strip()}
            time.sleep(1.2)
            er = run_capped(["incus", "exec", box_name, "--", "sh", "-lc", command],
                            timeout_sec=timeout_sec, max_bytes=32000)
            return 200, {
                "engineUsed": "incus-lxc",
                "exitCode": er["returncode"],
                "stdout": er["stdout"].decode("utf-8", errors="replace")[:32000],
                "stderr": er["stderr"].decode("utf-8", errors="replace")[:16000],
                "destroyed": True,
            }
        finally:
            dr = subprocess.run(["incus", "delete", "-f", box_name], capture_output=True, timeout=25)
            destroyed = (dr.returncode == 0)

    return 400, {"error": "Docker maupun Incus belum terpasang untuk sandbox sekali pakai."}


# MARK: - Ollama Lokal Manager & Proxy

def get_ollama_status() -> dict:
    _, ram_total = read_ram_mb()
    if ram_total >= 30000:
        rec = "qwen4:35b-a3b"
    elif ram_total >= 15000:
        rec = "gemma4:26b"
    else:
        rec = "gemma4:e4b"

    installed = shutil.which("ollama") is not None
    running = False
    models = []
    try:
        with urllib.request.urlopen("http://127.0.0.1:11434/api/tags", timeout=3) as resp:
            if resp.status == 200:
                running = True
                data = json.loads(resp.read().decode("utf-8"))
                models = [m.get("name", "") for m in data.get("models", []) if m.get("name")]
    except Exception:
        pass

    with PULL_STATUS_LOCK:
        pull_st = OLLAMA_PULL_STATUS

    return {
        "installed": installed,
        "running": running,
        "endpoint": "http://127.0.0.1:11434",
        "models": models,
        "ramTotalMB": ram_total,
        "recommendedModel": rec,
        "pullStatus": pull_st,
    }


def start_ollama_pull(model_name: str) -> str:
    global OLLAMA_PULL_STATUS
    clean = model_name.strip()
    if not clean:
        return "Nama model kosong."
    if not shutil.which("ollama"):
        return "CLI ollama belum terpasang di Ubuntu."

    def worker():
        global OLLAMA_PULL_STATUS
        with PULL_STATUS_LOCK:
            OLLAMA_PULL_STATUS = f"Menarik {clean}…"
        # Ronde 30 (C3): pull diberi timeout 1 jam + output ber-cap
        # (sebelumnya tanpa timeout dan ditampung utuh di RAM).
        res = run_capped(["ollama", "pull", clean], timeout_sec=3600, max_bytes=65536)
        with PULL_STATUS_LOCK:
            if res["timed_out"]:
                OLLAMA_PULL_STATUS = f"Gagal pull {clean}: timeout 3600 detik."
            elif res["returncode"] == 0:
                OLLAMA_PULL_STATUS = f"Selesai menarik {clean} ({now_iso()})"
            else:
                err_text = (res["stderr"] or res["stdout"]).decode("utf-8", errors="replace")
                OLLAMA_PULL_STATUS = f"Gagal pull {clean}: {err_text[:140]}"

    threading.Thread(target=worker, daemon=True).start()
    return f"Proses pull '{clean}' berjalan di background PC."


def ask_local_ollama_sync(prompt: str) -> str:
    st = get_ollama_status()
    model = st["models"][0] if st["models"] else st["recommendedModel"]
    payload = json.dumps({
        "model": model,
        "prompt": prompt,
        "stream": False,
    }).encode("utf-8")
    req = urllib.request.Request(
        "http://127.0.0.1:11434/api/generate",
        data=payload,
        headers={"Content-Type": "application/json"},
        method="POST",
    )
    with urllib.request.urlopen(req, timeout=180) as resp:
        obj = json.loads(resp.read().decode("utf-8"))
        return str(obj.get("response", "")).strip()


# MARK: - Jobs & Cron 24/7 Engine

def compute_next_run(schedule: str, now_ts: float) -> float:
    s = schedule.strip().lower()
    if s.startswith("every:"):
        val = s.split(":", 1)[1].strip()
        if val.endswith("h"):
            mins = max(1, int(val[:-1] or "1")) * 60
        elif val.endswith("m"):
            mins = max(1, int(val[:-1] or "60"))
        else:
            mins = max(1, int(val or "60"))
        return now_ts + mins * 60.0
    if s.startswith("daily:"):
        hm = s.split(":", 1)[1].strip()
        parts = hm.split(":")
        hour = int(parts[0]) if parts else 8
        minute = int(parts[1]) if len(parts) > 1 else 0
        now_dt = datetime.datetime.now()
        candidate = now_dt.replace(hour=max(0, min(23, hour)), minute=max(0, min(59, minute)), second=0, microsecond=0)
        if candidate.timestamp() <= now_ts + 5:
            candidate += datetime.timedelta(days=1)
        return candidate.timestamp()
    if s == "once":
        return 0.0
    return now_ts + 3600.0


def list_jobs_from_db() -> list[dict]:
    with DB_LOCK:
        conn = get_db()
        try:
            rows = conn.execute("SELECT * FROM jobs ORDER BY rowid DESC").fetchall()
            return [
                {
                    "id": r["id"],
                    "name": r["name"],
                    "schedule": r["schedule"],
                    "kind": r["kind"],
                    "command": r["command"],
                    "tier": r["tier"],
                    "enabled": bool(r["enabled"]),
                    "status": r["status"],
                    "notifyOnFinish": bool(r["notify_on_finish"]),
                    "lastRunAt": r["last_run_at"],
                    "lastExitCode": r["last_exit_code"],
                    "lastOutputPreview": r["last_output_preview"],
                    "lastStatus": r["status"],
                }
                for r in rows
            ]
        finally:
            conn.close()


def execute_job_by_id(job_id: str, bypass_approval: bool = False) -> str:
    with DB_LOCK:
        conn = get_db()
        try:
            row = conn.execute("SELECT * FROM jobs WHERE id = ?", (job_id,)).fetchone()
            if not row:
                return "Job tidak ditemukan."
            job = dict(row)
            if job["tier"] == "approval" and not bypass_approval:
                conn.execute("UPDATE jobs SET status = 'awaiting_approval' WHERE id = ?", (job_id,))
                conn.commit()
                send_notification(
                    f"Butuh Izin: {job['name']}",
                    f"Perintah Tier-2 menunggu persetujuan:\n{job['command'][:300]}",
                    job_id=job_id,
                )
                return "Job masuk status awaiting_approval & notifikasi dikirim."

            # Action ledger check untuk job 'once' non-idempoten
            if job["schedule"].strip().lower() == "once" and not bypass_approval:
                ledger_key = f"once:{job_id}"
                exists = conn.execute("SELECT 1 FROM action_ledger WHERE action_key = ?", (ledger_key,)).fetchone()
                if exists:
                    return "Dilewati oleh action_ledger (mencegah eksekusi ganda)."
                conn.execute(
                    "INSERT INTO action_ledger(action_key, job_id, created_at, state) VALUES(?, ?, ?, 'reserved')",
                    (ledger_key, job_id, now_iso()),
                )

            conn.execute(
                "UPDATE jobs SET status = 'running', heartbeat_epoch = ? WHERE id = ?",
                (time.time(), job_id),
            )
            conn.commit()
        finally:
            conn.close()

    started = now_iso()
    run_id = str(uuid.uuid4())
    if job["kind"] == "ollama_prompt":
        try:
            out_text = ask_local_ollama_sync(job["command"])
            exit_code = 0
        except Exception as exc:
            out_text = f"Gagal memanggil Ollama lokal: {exc}"
            exit_code = 1
    else:
        res = run_bash_command(job["command"], timeout_sec=180)
        exit_code = res["exitCode"]
        out_text = (res["stdout"] + ("\n[STDERR]\n" + res["stderr"] if res["stderr"] else "")).strip()

    finished = now_iso()
    final_status = "succeeded" if exit_code == 0 else "failed"
    preview = (out_text[:220] if out_text else "(selesai tanpa output)")
    still_enabled = 0 if job["schedule"].strip().lower() == "once" else job["enabled"]
    next_ep = compute_next_run(job["schedule"], time.time()) if still_enabled else 0.0

    with DB_LOCK:
        conn = get_db()
        try:
            conn.execute(
                """
                UPDATE jobs SET status = ?, enabled = ?, last_run_at = ?, last_exit_code = ?,
                last_output_preview = ?, next_run_epoch = ?, heartbeat_epoch = 0 WHERE id = ?
                """,
                (final_status, still_enabled, finished, exit_code, preview, next_ep, job_id),
            )
            conn.execute(
                """
                INSERT INTO job_runs(id, job_id, started_at, finished_at, status, exit_code, output)
                VALUES(?, ?, ?, ?, ?, ?, ?)
                """,
                (run_id, job_id, started, finished, final_status, exit_code, out_text[:16000]),
            )
            conn.commit()
        finally:
            conn.close()

    if job["notify_on_finish"]:
        send_notification(
            f"Job {final_status}: {job['name']}",
            f"Exit {exit_code}\n{preview}",
            job_id=job_id,
        )
    return preview


def scheduler_loop() -> None:
    while True:
        time.sleep(15)
        now_ts = time.time()
        due_ids = []
        with DB_LOCK:
            conn = get_db()
            try:
                rows = conn.execute(
                    "SELECT id FROM jobs WHERE enabled = 1 AND status != 'running' AND status != 'awaiting_approval' AND next_run_epoch > 0 AND next_run_epoch <= ?",
                    (now_ts,),
                ).fetchall()
                due_ids = [r["id"] for r in rows]
            finally:
                conn.close()
        for jid in due_ids:
            try:
                execute_job_by_id(jid, bypass_approval=False)
            except Exception:
                pass


# MARK: - Memory Store & Gmail IMAP/SMTP

# RONDE32_C9_MEMORY_SYNC_CAPS_SECRET_FILTER
MEMORY_SYNC_MAX_ITEMS = 1000
MEMORY_CONTENT_MAX_CHARS = 8000
_SECRET_CONTENT_RE = re.compile(
    r"(?i)(api[_-]?key|secret|password|passwd|bearer\s+[A-Za-z0-9._-]{12,}"
    r"|-----BEGIN [A-Z ]*PRIVATE KEY-----|sk-[A-Za-z0-9]{16,}"
    r"|ghp_[A-Za-z0-9]{16,}|xox[baprs]-[A-Za-z0-9-]{10,})")


def _clamp_memory_timestamp(raw, now_dt) -> str:
    """Timestamp invalid / masa depan (>5 mnt) di-clamp ke sekarang
    agar item poisoned tidak menang sync selamanya."""
    try:
        dt = datetime.datetime.fromisoformat(str(raw).replace("Z", "+00:00"))
        if dt.tzinfo is None:
            dt = dt.replace(tzinfo=datetime.timezone.utc)
    except Exception:
        return now_dt.isoformat(timespec="seconds")
    if dt > now_dt + datetime.timedelta(minutes=5):
        return now_dt.isoformat(timespec="seconds")
    return dt.astimezone().isoformat(timespec="seconds")


def sync_memories_db(incoming: list[dict]) -> list[dict]:
    with DB_LOCK:
        conn = get_db()
        try:
            now_dt = datetime.datetime.now(datetime.timezone.utc).astimezone()
            if not isinstance(incoming, list):
                incoming = []
            for m in incoming[:MEMORY_SYNC_MAX_ITEMS]:
                if not isinstance(m, dict):
                    continue
                mid = str(m.get("id") or uuid.uuid4())[:128]
                cat = str(m.get("category") or "fact")
                if cat not in ("fact", "person", "project", "preference", "episode"):
                    cat = "fact"
                content = str(m.get("content") or "").strip()
                if not content or len(content) > MEMORY_CONTENT_MAX_CHARS:
                    continue
                sens = str(m.get("sensitivity") or "personal")
                if sens not in ("public", "personal", "secret"):
                    sens = "personal"
                pinned = 1 if m.get("pinned") else 0
                src = str(m.get("sourceRef") or "ios")[:64]
                c_at = _clamp_memory_timestamp(m.get("createdAt") or now_iso(), now_dt)
                u_at = _clamp_memory_timestamp(m.get("updatedAt") or now_iso(), now_dt)

                existing = conn.execute("SELECT updated_at FROM memories WHERE id = ?", (mid,)).fetchone()
                if not existing or u_at >= existing["updated_at"]:
                    conn.execute(
                        """
                        INSERT INTO memories(id, category, content, sensitivity, pinned, source_ref, created_at, updated_at)
                        VALUES(?, ?, ?, ?, ?, ?, ?, ?)
                        ON CONFLICT(id) DO UPDATE SET
                            category=excluded.category, content=excluded.content,
                            sensitivity=excluded.sensitivity, pinned=excluded.pinned,
                            source_ref=excluded.source_ref, updated_at=excluded.updated_at
                        """,
                        (mid, cat, content, sens, pinned, src, c_at, u_at),
                    )
                    try:
                        conn.execute("DELETE FROM memories_fts WHERE id = ?", (mid,))
                        conn.execute("INSERT INTO memories_fts(id, content) VALUES(?, ?)", (mid, content))
                    except sqlite3.OperationalError:
                        pass
            conn.commit()
            rows = conn.execute(
                "SELECT * FROM memories ORDER BY pinned DESC, updated_at DESC LIMIT ?",
                (MEMORY_SYNC_MAX_ITEMS,)).fetchall()
            return [
                {
                    "id": r["id"],
                    "category": r["category"],
                    "content": r["content"],
                    "sensitivity": r["sensitivity"],
                    "pinned": bool(r["pinned"]),
                    "sourceRef": r["source_ref"],
                    "createdAt": r["created_at"],
                    "updatedAt": r["updated_at"],
                }
                for r in rows
            ]
        finally:
            conn.close()


def search_memories_db(query: str) -> list[dict]:
    q = query.strip()
    with DB_LOCK:
        conn = get_db()
        try:
            rows = []
            if q:
                try:
                    fts_q = " OR ".join(f'"{w}"' for w in q.split() if w.isalnum())
                    if fts_q:
                        rows = conn.execute(
                            """
                            SELECT m.* FROM memories_fts f
                            JOIN memories m ON m.id = f.id
                            WHERE memories_fts MATCH ?
                            ORDER BY m.pinned DESC, rank LIMIT 50
                            """,
                            (fts_q,),
                        ).fetchall()
                except sqlite3.OperationalError:
                    pass
                if not rows:
                    rows = conn.execute(
                        "SELECT * FROM memories WHERE content LIKE ? ORDER BY pinned DESC, updated_at DESC LIMIT 50",
                        (f"%{q}%",),
                    ).fetchall()
            else:
                rows = conn.execute("SELECT * FROM memories ORDER BY pinned DESC, updated_at DESC LIMIT 50").fetchall()
            # RONDE32_C9: sensitivity=secret & konten berbau secret
            # tidak pernah keluar lewat search/MCP.
            safe = [r for r in rows
                    if str(r["sensitivity"]).lower() != "secret"
                    and not _SECRET_CONTENT_RE.search(r["content"])]
            return [{"id": r["id"], "category": r["category"], "content": r["content"], "pinned": bool(r["pinned"])} for r in safe[:15]]
        finally:
            conn.close()


def decode_mime_str(raw_val: str) -> str:
    if not raw_val:
        return ""
    parts = decode_header(raw_val)
    out = []
    for text, enc in parts:
        if isinstance(text, bytes):
            out.append(text.decode(enc or "utf-8", errors="replace"))
        else:
            out.append(str(text))
    return "".join(out)


def handle_gmail_proxy(body: dict) -> tuple[int, dict]:
    op = str(body.get("op", "recent")).lower()
    if op == "configure":
        addr = str(body.get("email", "")).strip()
        pw = str(body.get("appPassword", "")).replace(" ", "").strip()
        # RONDE32_C8_IMAP_QUERY_ESCAPE: CRLF di kredensial/header ditolak.
        if any(c in addr + pw for c in "\r\n\x00"):
            return 400, {"error": "IMAP_CRLF_REJECTED: email/password mengandung CRLF."}
        if not addr or not pw:
            return 400, {"error": "Email dan Google App Password wajib diisi."}
        kv_set("gmail", {"email": addr, "appPassword": pw})
        return 200, {"message": f"Kredensial Gmail {addr} tersimpan lokal di PC Daemon."}

    cfg = kv_get("gmail", {})
    addr = cfg.get("email", "")
    pw = cfg.get("appPassword", "")
    if not addr or not pw:
        return 400, {"error": "Gmail belum dikonfigurasi di PC Daemon. Isi App Password di halaman Konektor."}

    if op in ("recent", "search"):
        try:
            limit = max(1, min(int(body.get("limit", 5)), 15))
        except (TypeError, ValueError):
            limit = 5
        query = str(body.get("query", "")).strip()[:200]
        # RONDE32_C8_IMAP_QUERY_ESCAPE: tolak CRLF/kontrol, escape
        # backslash+quote agar tidak keluar dari string IMAP TEXT.
        if any(ord(c) < 0x20 or ord(c) == 0x7F for c in query):
            return 400, {"error": "IMAP_CRLF_REJECTED: query mengandung karakter kontrol/CRLF."}
        query_esc = query.replace("\\", "\\\\").replace('"', '\\"')
        mail = imaplib.IMAP4_SSL("imap.gmail.com", 993)
        try:
            mail.login(addr, pw)
            mail.select("INBOX", readonly=True)
            crit = f'(TEXT "{query_esc}")' if (op == "search" and query) else "ALL"
            _, data = mail.search(None, crit)
            ids = (data[0] or b"").split()
            recent_ids = list(reversed(ids[-limit:]))
            lines = []
            for mid in recent_ids:
                _, msg_data = mail.fetch(mid, "(RFC822.HEADER)")
                if msg_data and isinstance(msg_data[0], tuple):
                    msg = email.message_from_bytes(msg_data[0][1])
                    subj = decode_mime_str(msg.get("Subject", "(tanpa subjek)"))
                    frm = decode_mime_str(msg.get("From", ""))
                    dt = msg.get("Date", "")
                    lines.append(f"- Dari: {frm}\n  Subjek: {subj}\n  Tanggal: {dt}")
            return 200, {"result": "\n".join(lines) if lines else "(Tidak ada email cocok.)"}
        finally:
            try:
                mail.logout()
            except Exception:
                pass

    if op == "send":
        to_addr = str(body.get("to", "")).strip()
        subj = str(body.get("subject", "")).strip()
        if any(c in to_addr + subj for c in "\r\n\x00"):
            return 400, {"error": "IMAP_CRLF_REJECTED: to/subject mengandung CRLF."}
        msg_body = str(body.get("body", ""))
        if not to_addr:
            return 400, {"error": "Alamat penerima (to) kosong."}
        em = EmailMessage()
        em["From"] = addr
        em["To"] = to_addr
        em["Subject"] = subj
        em.set_content(msg_body)
        with smtplib.SMTP_SSL("smtp.gmail.com", 465, timeout=20) as smtp:
            smtp.login(addr, pw)
            smtp.send_message(em)
        return 200, {"result": f"Email terkirim ke {to_addr}."}

    return 400, {"error": f"Operasi gmail tidak dikenal: {op}"}


# MARK: - RFC 6455 WebSocket + Linux PTY Session (/ws/pty)

WS_GUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"


def ws_send_frame(sock: socket.socket, payload: bytes, opcode: int = 0x1) -> None:
    header = bytearray([0x80 | (opcode & 0x0F)])
    length = len(payload)
    if length < 126:
        header.append(length)
    elif length < 65536:
        header.append(126)
        header.extend(struct.pack("!H", length))
    else:
        header.append(127)
        header.extend(struct.pack("!Q", length))
    sock.sendall(bytes(header) + payload)


def ws_recv_frame(sock: socket.socket) -> tuple[int, bytes] | None:
    def read_exact(n: int) -> bytes | None:
        buf = bytearray()
        while len(buf) < n:
            chunk = sock.recv(n - len(buf))
            if not chunk:
                return None
            buf.extend(chunk)
        return bytes(buf)

    first2 = read_exact(2)
    if not first2:
        return None
    opcode = first2[0] & 0x0F
    masked = (first2[1] & 0x80) != 0
    length = first2[1] & 0x7F
    if length == 126:
        ext = read_exact(2)
        if not ext:
            return None
        length = struct.unpack("!H", ext)[0]
    elif length == 127:
        ext = read_exact(8)
        if not ext:
            return None
        length = struct.unpack("!Q", ext)[0]
    if length > 2 * 1024 * 1024:
        return None
    mask_key = read_exact(4) if masked else b""
    if masked and not mask_key:
        return None
    data = read_exact(length) if length > 0 else b""
    if data is None:
        return None
    if masked:
        data = bytes(b ^ mask_key[i % 4] for i, b in enumerate(data))
    return opcode, data


def set_pty_winsize(fd: int, rows: int, cols: int) -> None:
    try:
        winsize = struct.pack("HHHH", max(rows, 5), max(cols, 20), 0, 0)
        fcntl.ioctl(fd, termios.TIOCSWINSZ, winsize)
    except OSError:
        pass


def run_websocket_pty(sock: socket.socket, cols: int, rows: int, target: str) -> None:
    master_fd, slave_fd = pty.openpty()
    set_pty_winsize(master_fd, rows, cols)

    if target and ":" in target:
        eng, inst = target.split(":", 1)
        if eng == "docker":
            argv = ["docker", "exec", "-it", inst, "/bin/sh"]
        else:
            argv = ["incus", "exec", inst, "--", "/bin/sh"]
    else:
        shell_bin = os.environ.get("SHELL", "/bin/bash")
        argv = [shell_bin, "-l"]

    env = os.environ.copy()
    env["TERM"] = "xterm-256color"

    proc = subprocess.Popen(
        argv,
        stdin=slave_fd,
        stdout=slave_fd,
        stderr=slave_fd,
        cwd=str(Path.home()),
        env=env,
        preexec_fn=os.setsid,
        close_fds=True,
    )
    os.close(slave_fd)
    stop_event = threading.Event()

    def pty_to_ws():
        while not stop_event.is_set():
            try:
                rlist, _, _ = select.select([master_fd], [], [], 0.2)
                if master_fd in rlist:
                    chunk = os.read(master_fd, 4096)
                    if not chunk:
                        break
                    ws_send_frame(sock, chunk.decode("utf-8", errors="replace").encode("utf-8"), opcode=0x1)
            except Exception:
                break
        stop_event.set()

    reader_thread = threading.Thread(target=pty_to_ws, daemon=True)
    reader_thread.start()

    try:
        while not stop_event.is_set():
            frame = ws_recv_frame(sock)
            if frame is None:
                break
            opcode, data = frame
            if opcode == 0x8:  # Close
                break
            if opcode == 0x9:  # Ping
                ws_send_frame(sock, data, opcode=0xA)
                continue
            if opcode in (0x1, 0x2):
                text = data.decode("utf-8", errors="replace")
                if text.startswith("\x00RESIZE:"):
                    try:
                        rc = text.split(":", 1)[1].split(",")
                        set_pty_winsize(master_fd, int(rc[1]), int(rc[0]))
                    except Exception:
                        pass
                else:
                    os.write(master_fd, data)
    finally:
        stop_event.set()
        try:
            os.close(master_fd)
        except OSError:
            pass
        if proc.poll() is None:
            try:
                os.killpg(os.getpgid(proc.pid), signal.SIGTERM)
            except Exception:
                proc.terminate()


# MARK: - HTTP & MCP Server Handler

class BaysDaemonHandler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    # Ronde 30 (C5): timeout socket handler 30 detik (anti slowloris
    # saat baca header/body). Ini timeout per operasi recv/send,
    # bukan deadline total handler: exec/jobs/proxy streaming yang
    # lama tidak terputus selama tidak ada operasi socket yang
    # menggantung >30 detik. PTY WebSocket dikecualikan eksplisit
    # di bawah (settimeout(None)) agar sesi terminal idle sah tidak
    # diputus; frame WS tetap dibatasi 2 MB oleh ws_recv_frame.
    timeout = 30
    auth_token = ""

    def log_message(self, fmt, *args):
        sys.stdout.write(f"[{now_iso()}] {self.address_string()} - {fmt % args}\n")
        sys.stdout.flush()

    def check_bearer(self) -> bool:
        hdr = self.headers.get("Authorization", "")
        if not hdr.lower().startswith("bearer "):
            return False
        provided = hdr[7:].strip()
        return hmac.compare_digest(provided.encode("utf-8"), self.auth_token.encode("utf-8"))

    def send_json(self, code: int, obj: dict) -> None:
        raw = json.dumps(obj).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(raw)))
        self.send_header("Connection", "close")
        self.end_headers()
        self.wfile.write(raw)

    def _read_body_capped(self, clen: int, deadline_sec: float = 30.0) -> bytes:
        """Baca body persis clen byte dengan deadline total (anti
        slowloris drip): timeout socket disesuaikan sisa deadline
        sebelum tiap chunk, lalu dipulihkan ke 30 detik."""
        deadline = time.monotonic() + deadline_sec
        chunks: list[bytes] = []
        remaining = clen
        try:
            while remaining > 0:
                left = deadline - time.monotonic()
                if left <= 0:
                    raise TimeoutError("Deadline baca body terlampaui.")
                self.connection.settimeout(max(0.1, min(30.0, left)))
                chunk = self.rfile.read(min(65536, remaining))
                if not chunk:
                    break
                chunks.append(chunk)
                remaining -= len(chunk)
        finally:
            try:
                self.connection.settimeout(30)
            except OSError:
                pass
        return b"".join(chunks)

    def read_json_body(self, max_len: int = 16 * 1024 * 1024) -> dict:
        try:
            clen = int(self.headers.get("Content-Length", "0") or "0")
        except ValueError:
            raise ValueError("Content-Length tidak valid.")
        if clen <= 0:
            return {}
        if clen > max_len:
            raise ValueError("Payload terlalu besar.")
        raw = self._read_body_capped(clen)
        return json.loads(raw.decode("utf-8"))

    def do_GET(self):
        parsed = urllib.parse.urlparse(self.path)
        path = parsed.path
        qs = urllib.parse.parse_qs(parsed.query)

        if path == "/health":
            self.send_json(200, {"ok": True, "service": "bays-daemon", "version": APP_VERSION})
            return

        # RONDE32_C1_AUTH_LOCKOUT (GET)
        if auth_ip_locked(self.client_address[0]):
            self.send_json(429, {"error": "AUTH_LOCKED_OUT: terlalu banyak kegagalan auth, tunggu 5 menit."})
            return
        if not self.check_bearer():
            record_auth_fail(self.client_address[0])
            self.send_json(401, {"error": "Bearer token daemon tidak valid."})
            return
        clear_auth_fails(self.client_address[0])

        # WebSocket PTY Upgrade
        if path == "/ws/pty" and self.headers.get("Upgrade", "").lower() == "websocket":
            ws_key = self.headers.get("Sec-WebSocket-Key", "").strip()
            if not ws_key:
                self.send_json(400, {"error": "Sec-WebSocket-Key hilang."})
                return
            accept_val = base64.b64encode(hashlib.sha1((ws_key + WS_GUID).encode("ascii")).digest()).decode("ascii")
            self.send_response(101, "Switching Protocols")
            self.send_header("Upgrade", "websocket")
            self.send_header("Connection", "Upgrade")
            self.send_header("Sec-WebSocket-Accept", accept_val)
            self.end_headers()
            cols = int((qs.get("cols") or ["82"])[0])
            rows = int((qs.get("rows") or ["28"])[0])
            target = (qs.get("target") or [""])[0]
            self.close_connection = True
            # Ronde 30 (C5): PTY aktif dikecualikan dari timeout
            # handler 30 detik; tanpa ini terminal idle >30 detik
            # terputus. Idle-timeout WS tidak dipasang karena recv
            # yang timeout juga akan memutus sesi yang sedang
            # menerima output PTY tetapi tidak mengetik.
            self.connection.settimeout(None)
            run_websocket_pty(self.connection, cols=cols, rows=rows, target=target)
            return

        if path == "/status":
            self.send_json(200, collect_system_status())
            return

        if path == "/screenshot":
            try:
                max_w = int((qs.get("maxWidth") or ["1280"])[0])
            except Exception:
                max_w = 1280
            self.send_json(200, capture_desktop_screenshot(max_width=max_w))
            return

        if path == "/vm/list":
            self.send_json(200, {"instances": list_vms()})
            return

        if path in ("/jobs", "/cron"):
            self.send_json(200, {"jobs": list_jobs_from_db()})
            return

        if path == "/jobs/runs":
            job_id = (qs.get("jobId") or [""])[0].strip()
            with DB_LOCK:
                conn = get_db()
                try:
                    if job_id:
                        rows = conn.execute("SELECT * FROM job_runs WHERE job_id = ? ORDER BY started_at DESC LIMIT 30", (job_id,)).fetchall()
                    else:
                        rows = conn.execute("SELECT * FROM job_runs ORDER BY started_at DESC LIMIT 40").fetchall()
                    runs = [
                        {
                            "id": r["id"],
                            "jobId": r["job_id"],
                            "startedAt": r["started_at"],
                            "finishedAt": r["finished_at"],
                            "status": r["status"],
                            "exitCode": r["exit_code"],
                            "output": r["output"],
                        }
                        for r in rows
                    ]
                finally:
                    conn.close()
            self.send_json(200, {"runs": runs})
            return

        if path == "/notifier/config":
            self.send_json(200, kv_get("notifier", {}))
            return

        if path == "/ollama/status":
            self.send_json(200, get_ollama_status())
            return

        if path == "/ollama/v1/models":
            st = get_ollama_status()
            self.send_json(200, {"object": "list", "data": [{"id": m, "object": "model"} for m in st["models"]]})
            return

        if path == "/sync/latest":
            latest_meta = BACKUP_DIR / "latest.json"
            if not latest_meta.exists():
                self.send_json(404, {"error": "Belum ada cadangan tersimpan di PC."})
                return
            self.send_json(200, json.loads(latest_meta.read_text(encoding="utf-8")))
            return

        self.send_json(404, {"error": f"Endpoint tidak ditemukan: GET {path}"})

    def do_POST(self):
        parsed = urllib.parse.urlparse(self.path)
        path = parsed.path

        # RONDE32_C1_AUTH_LOCKOUT (POST)
        if auth_ip_locked(self.client_address[0]):
            self.send_json(429, {"error": "AUTH_LOCKED_OUT: terlalu banyak kegagalan auth, tunggu 5 menit."})
            return
        if not self.check_bearer():
            record_auth_fail(self.client_address[0])
            self.send_json(401, {"error": "Bearer token daemon tidak valid."})
            return
        clear_auth_fails(self.client_address[0])

        # Proxy streaming SSE langsung ke Ollama Lokal (/ollama/v1/chat/completions)
        if path == "/ollama/v1/chat/completions":
            self.proxy_ollama_chat_completions()
            return

        try:
            body = self.read_json_body()
        except Exception as exc:
            self.send_json(400, {"error": f"JSON tidak valid: {exc}"})
            return

        if path == "/exec":
            cmd = str(body.get("command", ""))
            cwd = str(body.get("cwd", ""))
            tsec = int(body.get("timeoutSec", 30))
            orig, oerr = require_explicit_origin(body)
            if oerr:
                self.send_json(oerr[0], oerr[1])
                return
            self.send_json(200, run_bash_command(cmd, cwd=cwd, timeout_sec=tsec, origin=orig))
            return

        if path == "/files":
            code, resp = handle_files_op(body)
            self.send_json(code, resp)
            return

        if path == "/vm/create":
            _, oerr = require_explicit_origin(body)
            if oerr:
                self.send_json(oerr[0], oerr[1]); return
            code, resp = create_vm(body)
            self.send_json(code, resp)
            return

        if path == "/vm/action":
            # delete VM: user saja
            _, oerr = require_explicit_origin(
                body, allow_agent=str(body.get("action", "")).lower() != "delete")
            if oerr:
                self.send_json(oerr[0], oerr[1]); return
            code, resp = vm_action(body)
            self.send_json(code, resp)
            return

        if path == "/vm/snapshot":
            _, oerr = require_explicit_origin(
                body, allow_agent=str(body.get("op", "list")).lower() == "list")
            if oerr:
                self.send_json(oerr[0], oerr[1]); return
            code, resp = vm_snapshot(body)
            self.send_json(code, resp)
            return

        if path == "/vm/sandbox":
            _, oerr = require_explicit_origin(body)
            if oerr:
                self.send_json(oerr[0], oerr[1]); return
            code, resp = run_ephemeral_sandbox(body)
            self.send_json(code, resp)
            return

        if path in ("/jobs", "/cron"):
            self.handle_jobs_mutation(body)
            return

        if path == "/notifier/config":
            _, oerr = require_explicit_origin(body, allow_agent=False)
            if oerr:
                self.send_json(oerr[0], oerr[1]); return
            kv_set("notifier", {k: v for k, v in body.items() if k != "origin"})
            self.send_json(200, {"message": "Konfigurasi notifikasi Telegram/ntfy disimpan."})
            return

        if path == "/notifier/test":
            _, oerr = require_explicit_origin(body)
            if oerr:
                self.send_json(oerr[0], oerr[1]); return
            msg = send_notification("Tes bays.Ai 24/7", "Notifikasi dari PC Ubuntu Daemon berhasil terhubung ke iPhone!")
            self.send_json(200, {"message": msg})
            return

        if path == "/ollama/pull":
            _, oerr = require_explicit_origin(body)
            if oerr:
                self.send_json(oerr[0], oerr[1]); return
            msg = start_ollama_pull(str(body.get("model", "")))
            self.send_json(200, {"message": msg})
            return

        if path == "/memory/sync":
            _, oerr = require_explicit_origin(body, allow_agent=False)
            if oerr:
                self.send_json(oerr[0], oerr[1]); return
            merged = sync_memories_db(body.get("items") or [])
            self.send_json(200, {"count": len(merged), "items": merged})
            return

        if path == "/memory/search":
            hits = search_memories_db(str(body.get("query", "")))
            self.send_json(200, {"items": hits})
            return

        if path == "/connectors/gmail":
            _, oerr = require_explicit_origin(
                body, allow_agent=str(body.get("op", "")).lower() != "configure")
            if oerr:
                self.send_json(oerr[0], oerr[1]); return
            code, resp = handle_gmail_proxy(body)
            self.send_json(code, resp)
            return

        if path == "/sync/backup":
            _, oerr = require_explicit_origin(body, allow_agent=False)
            if oerr:
                self.send_json(oerr[0], oerr[1]); return
            b64 = str(body.get("payloadBase64", ""))
            if not b64:
                self.send_json(400, {"error": "payloadBase64 kosong."})
                return
            stamp = datetime.datetime.now().strftime("%Y%m%d-%H%M%S")
            record = {
                "savedAt": now_iso(),
                "encrypted": bool(body.get("encrypted", False)),
                "appVersion": str(body.get("appVersion", "3.0")),
                "payloadBase64": b64,
            }
            (BACKUP_DIR / f"backup-{stamp}.json").write_text(json.dumps(record), encoding="utf-8")
            (BACKUP_DIR / "latest.json").write_text(json.dumps(record), encoding="utf-8")
            # Backup SQLite aman tanpa korup WAL
            try:
                src_db = get_db()
                dst_db = sqlite3.connect(str(BACKUP_DIR / "bays-db-latest.sqlite"))
                src_db.backup(dst_db)
                dst_db.close()
                src_db.close()
            except Exception:
                pass
            self.send_json(200, {"message": f"Cadangan tersimpan di PC ({stamp})."})
            return

        if path == "/mcp":
            self.handle_mcp_rpc(body)
            return

        self.send_json(404, {"error": f"Endpoint tidak ditemukan: POST {path}"})

    def handle_jobs_mutation(self, body: dict) -> None:
        op = str(body.get("op", "list")).lower()
        if op != "list":
            _, oerr = require_explicit_origin(
                body, allow_agent=op not in ("approve", "reject", "delete"))
            if oerr:
                self.send_json(oerr[0], oerr[1])
                return
        jid = str(body.get("id", "")).strip()

        if op in ("create", "add"):
            new_id = jid or str(uuid.uuid4())[:8]
            name = str(body.get("name", "Job Baru")).strip() or "Job Baru"
            sched = str(body.get("schedule", "every:60m")).strip()
            kind = str(body.get("kind", "shell")).strip()
            cmd = str(body.get("command", "")).strip()
            tier = str(body.get("tier", "auto")).strip()
            enabled = 1 if body.get("enabled", True) else 0
            notify = 1 if body.get("notifyOnFinish", True) else 0
            next_ep = compute_next_run(sched, time.time())
            with DB_LOCK:
                conn = get_db()
                try:
                    conn.execute(
                        """
                        INSERT INTO jobs(id, name, schedule, kind, command, tier, enabled, status, notify_on_finish, next_run_epoch)
                        VALUES(?, ?, ?, ?, ?, ?, ?, 'idle', ?, ?)
                        """,
                        (new_id, name, sched, kind, cmd, tier, enabled, notify, next_ep),
                    )
                    conn.commit()
                finally:
                    conn.close()
            if sched.lower() == "once":
                threading.Thread(target=execute_job_by_id, args=(new_id, False), daemon=True).start()
            self.send_json(200, {"message": f"Job '{name}' dibuat.", "jobs": list_jobs_from_db()})
            return

        if op in ("pause", "resume", "toggle"):
            with DB_LOCK:
                conn = get_db()
                try:
                    row = conn.execute("SELECT enabled, schedule FROM jobs WHERE id = ?", (jid,)).fetchone()
                    if row:
                        new_en = 0 if op == "pause" else (1 if op == "resume" else (0 if row["enabled"] else 1))
                        next_ep = compute_next_run(row["schedule"], time.time()) if new_en else 0.0
                        conn.execute("UPDATE jobs SET enabled = ?, next_run_epoch = ? WHERE id = ?", (new_en, next_ep, jid))
                        conn.commit()
                finally:
                    conn.close()
            self.send_json(200, {"message": "Status jadwal diperbarui.", "jobs": list_jobs_from_db()})
            return

        if op in ("run_now", "run", "approve"):
            out = execute_job_by_id(jid, bypass_approval=(op == "approve"))
            self.send_json(200, {"message": out, "output": out, "jobs": list_jobs_from_db()})
            return

        if op == "reject":
            with DB_LOCK:
                conn = get_db()
                try:
                    conn.execute("UPDATE jobs SET status = 'rejected' WHERE id = ?", (jid,))
                    conn.commit()
                finally:
                    conn.close()
            self.send_json(200, {"message": "Job ditolak.", "jobs": list_jobs_from_db()})
            return

        if op == "delete":
            with DB_LOCK:
                conn = get_db()
                try:
                    conn.execute("DELETE FROM jobs WHERE id = ?", (jid,))
                    conn.commit()
                finally:
                    conn.close()
            self.send_json(200, {"message": "Job dihapus.", "jobs": list_jobs_from_db()})
            return

        self.send_json(200, {"jobs": list_jobs_from_db()})

    def proxy_ollama_chat_completions(self) -> None:
        # Ronde 30 (C5): body proxy Ollama di-cap sama seperti
        # read_json_body (16 MB) + deadline baca body.
        try:
            clen = int(self.headers.get("Content-Length", "0") or "0")
        except ValueError:
            clen = -1
        if clen < 0:
            self.send_json(400, {"error": "Content-Length tidak valid."})
            return
        if clen > 16 * 1024 * 1024:
            self.send_json(413, {"error": "PROXY_BODY_TOO_LARGE: body proxy melebihi 16 MB."})
            return
        try:
            raw_req = self._read_body_capped(clen) if clen > 0 else b"{}"
        except (TimeoutError, OSError) as exc:
            self.send_json(408, {"error": f"Baca body proxy gagal: {exc}"})
            return
        req = urllib.request.Request(
            "http://127.0.0.1:11434/v1/chat/completions",
            data=raw_req,
            headers={"Content-Type": "application/json"},
            method="POST",
        )
        try:
            with urllib.request.urlopen(req, timeout=300) as upstream:
                ctype = upstream.headers.get("Content-Type", "application/json")
                self.send_response(upstream.status)
                self.send_header("Content-Type", ctype)
                self.send_header("Cache-Control", "no-cache")
                self.send_header("Connection", "close")
                self.end_headers()
                while True:
                    line = upstream.readline()
                    if not line:
                        break
                    self.wfile.write(line)
                    self.wfile.flush()
                self.close_connection = True
        except urllib.error.HTTPError as he:
            err_body = he.read().decode("utf-8", errors="replace")
            self.send_json(he.code, {"error": {"message": f"Ollama HTTP {he.code}: {err_body}"}})
        except Exception as exc:
            self.send_json(502, {"error": {"message": f"Ollama di PC tidak aktif (jalankan 'ollama serve'): {exc}"}})

    def handle_mcp_rpc(self, rpc: dict) -> None:
        rpc_id = rpc.get("id")
        method = str(rpc.get("method", ""))
        params = rpc.get("params") or {}

        if method == "notifications/initialized":
            self.send_response(202)
            self.send_header("Content-Length", "0")
            self.end_headers()
            return

        if method == "initialize":
            self.send_json(200, {
                "jsonrpc": "2.0",
                "id": rpc_id,
                "result": {
                    "protocolVersion": "2026-07-28",
                    "capabilities": {"tools": {"listChanged": False}},
                    "serverInfo": {"name": "bays-pc-mcp-hub", "version": APP_VERSION},
                },
            })
            return

        if method == "tools/list":
            self.send_json(200, {
                "jsonrpc": "2.0",
                "id": rpc_id,
                "result": {
                    "tools": [
                        {
                            "name": "pc_system_metrics",
                            "description": "Ambil status CPU, RAM, Disk, Uptime, dan proses teratas PC Ubuntu.",
                            "inputSchema": {"type": "object", "properties": {}},
                        },
                        {
                            "name": "pc_memory_search",
                            "description": "Cari memori tersinkron di SQLite FTS5 PC Ubuntu.",
                            "inputSchema": {
                                "type": "object",
                                "properties": {"query": {"type": "string"}},
                                "required": ["query"],
                            },
                        },
                        {
                            "name": "pc_ollama_models",
                            "description": "Lihat daftar model Ollama lokal yang tersedia di PC Ubuntu.",
                            "inputSchema": {"type": "object", "properties": {}},
                        },
                    ]
                },
            })
            return

        if method == "tools/call":
            tname = str(params.get("name", ""))
            targs = params.get("arguments") or {}
            if tname == "pc_system_metrics":
                out_str = json.dumps(collect_system_status(), indent=2)
            elif tname == "pc_memory_search":
                out_str = json.dumps(search_memories_db(str(targs.get("query", ""))), indent=2)
            elif tname == "pc_ollama_models":
                out_str = json.dumps(get_ollama_status(), indent=2)
            else:
                self.send_json(200, {
                    "jsonrpc": "2.0",
                    "id": rpc_id,
                    "result": {"content": [{"type": "text", "text": f"Tool tidak dikenal: {tname}"}], "isError": True},
                })
                return
            self.send_json(200, {
                "jsonrpc": "2.0",
                "id": rpc_id,
                "result": {"content": [{"type": "text", "text": out_str}], "isError": False},
            })
            return

        self.send_json(200, {"jsonrpc": "2.0", "id": rpc_id, "error": {"code": -32601, "message": f"Method unknown: {method}"}})


def main() -> None:
    cfg = ensure_dirs_and_config()
    init_db()
    reconcile_stale_leases()

    if "--print-token" in sys.argv:
        print(cfg["token"])
        return
    if "--print-config" in sys.argv:
        print(json.dumps(cfg))
        return

    BaysDaemonHandler.auth_token = str(cfg["token"])
    host = resolve_bind_host(cfg)
    port = int(cfg.get("port", 8788))

    sched_thread = threading.Thread(target=scheduler_loop, daemon=True)
    sched_thread.start()

    server = ThreadingHTTPServer((host, port), BaysDaemonHandler)
    print(f"=== bays.Ai Ubuntu Daemon v{APP_VERSION} ===")
    print(f"Listening : http://{host}:{port}")
    print(f"Config    : {CONFIG_PATH}")
    print(f"Database  : {DB_PATH}")
    sys.stdout.flush()
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        print("\nDaemon dihentikan.")
        server.server_close()


if __name__ == "__main__":
    main()
