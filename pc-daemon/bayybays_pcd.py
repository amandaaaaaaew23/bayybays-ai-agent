#!/usr/bin/env python3
"""
BAYYBAYS PC Ubuntu Daemon v2.0 (Zero-Dependency Python 3.10+ Stdlib)
Melayani HTTP REST + RFC 6455 WebSocket PTY (/ws/pty), Telemetri Host, File Manager,
Screenshot Adaptif (Wayland/X11 + Lockscreen check), VM Orchestrator (Incus KVM/LXC & Docker),
Ephemeral Sandbox Reaper, dan Cron Scheduler 24/7.
"""

from __future__ import annotations

import argparse
import fnmatch
import base64
import datetime as dt
import fcntl
import hashlib
import hmac
import ipaddress
import json
import os
import pty
import select
import shutil
import signal
import socket
import socketserver
import struct
import subprocess
import sys
import tempfile
import termios
import threading
import time
import urllib.parse
import uuid
from pathlib import Path
from typing import Any

VERSION = "2.0.0"
WS_GUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"

CONFIG_DIR = Path.home() / ".config" / "bayybays-pcd"
STATE_DIR = Path.home() / ".local" / "state" / "bayybays-pcd"
CONFIG_FILE = CONFIG_DIR / "config.json"
CRON_FILE = CONFIG_DIR / "cron.json"
TTL_FILE = STATE_DIR / "ephemeral_ttls.json"
AUDIT_FILE = STATE_DIR / "audit.jsonl"

AUDIT_LOCK = threading.Lock()
CRON_LOCK = threading.Lock()
TTL_LOCK = threading.Lock()
AUTH_FAIL_LOCK = threading.Lock()
AUTH_FAILS: dict[str, list[float]] = {}

# Path sensitif yang DILARANG keras diakses oleh panggilan ber-origin "agent"
AGENT_DENIED_PREFIXES = [
    str(Path.home() / ".ssh"),
    str(Path.home() / ".gnupg"),
    str(Path.home() / ".aws"),
    str(Path.home() / ".kube"),
    str(CONFIG_DIR),
    "/etc/shadow",
    "/etc/gshadow",
    "/etc/sudoers",
    str(Path.home() / ".config" / "google-chrome"),
    str(Path.home() / ".config" / "chromium"),
    str(Path.home() / ".mozilla"),
    # RONDE32_C2_PROTECTED_SECRET_PATHS (daemon v2)
    str(Path.home() / ".local" / "share" / "bays-daemon"),
    str(Path.home() / ".local" / "share" / "bayybays-pcd"),
    str(Path.home() / ".config" / "bayybays-pcd"),
    str(Path.home() / ".config" / "BraveSoftware"),
    str(Path.home() / ".config" / "microsoft-edge"),
    str(Path.home() / ".local" / "share" / "keyrings"),
    str(Path.home() / ".password-store"),
    str(Path.home() / ".config" / "gh"),
    str(Path.home() / ".docker"),
    str(Path.home() / ".azure"),
    str(Path.home() / ".config" / "gcloud"),
]
AGENT_DENIED_NAME_PATTERNS = [
    ".env*", "*.pem", "*.key", "*.p12", "*.pfx", "id_rsa*",
    "id_ed25519*", "id_ecdsa*", "credentials*", ".git-credentials",
    ".npmrc", ".netrc",
]
AGENT_DENIED_COMPONENTS = {
    "google-chrome", "chromium", "bravesoftware", "microsoft-edge",
    ".mozilla", "keyrings", ".password-store", "bays-daemon",
    "bayybays-pcd",
}


def ensure_dirs() -> None:
    CONFIG_DIR.mkdir(parents=True, exist_ok=True, mode=0o700)
    STATE_DIR.mkdir(parents=True, exist_ok=True, mode=0o700)


def write_audit(origin: str, remote_ip: str, action: str, detail: str, decision: str) -> None:
    entry = {
        "ts": dt.datetime.now(dt.timezone.utc).isoformat(),
        "ip": remote_ip,
        "origin": origin,
        "action": action,
        "detail": detail[:240],
        "decision": decision,
    }
    with AUDIT_LOCK:
        try:
            if AUDIT_FILE.exists() and AUDIT_FILE.stat().st_size > 10 * 1024 * 1024:
                AUDIT_FILE.rename(STATE_DIR / "audit.jsonl.1")
            with open(AUDIT_FILE, "a", encoding="utf-8") as f:
                f.write(json.dumps(entry, ensure_ascii=False) + "\n")
            os.chmod(AUDIT_FILE, 0o600)
        except Exception:
            pass


def is_private_or_tailscale_host(host: str) -> bool:
    if host in ("127.0.0.1", "::1", "localhost"):
        return True
    try:
        ip = ipaddress.ip_address(host)
        if ip.is_unspecified or ip.is_reserved or ip.is_multicast:
            return False  # RONDE32_C1: wildcard/reserved bukan privat
        if ip.is_loopback or ip.is_private:
            return True
        # Tailscale CGNAT 100.64.0.0/10
        if isinstance(ip, ipaddress.IPv4Address) and ip in ipaddress.ip_network("100.64.0.0/10"):
            return True
        return False
    except ValueError:
        return False


def is_agent_path_denied(raw_path: str) -> bool:
    try:
        expanded = os.path.expanduser(raw_path or ".")
        real = os.path.realpath(expanded)
    except Exception:
        return True
    base_name = os.path.basename(real)
    if any(fnmatch.fnmatch(base_name.lower(), pat)
           for pat in AGENT_DENIED_NAME_PATTERNS):
        return True
    if any(part.lower() in AGENT_DENIED_COMPONENTS
           for part in Path(real).parts):
        return True
    for pref in AGENT_DENIED_PREFIXES:
        real_pref = os.path.realpath(pref)
        if real == real_pref or real.startswith(real_pref + os.sep):
            return True
    return False


def is_protected_ancestor(raw_path: str) -> bool:
    """RONDE32_C2_PROTECTED_ANCESTOR (daemon v2)."""
    real = os.path.realpath(os.path.expanduser(raw_path or "."))
    home = str(Path.home())
    if real in ("/", home, os.path.join(home, ".config"),
                os.path.join(home, ".local"),
                os.path.join(home, ".local", "share")):
        return True
    return any(os.path.realpath(pref) == real
               or os.path.realpath(pref).startswith(real + os.sep)
               for pref in AGENT_DENIED_PREFIXES)


def require_explicit_origin(body: dict, allow_agent: bool = True):
    """RONDE32_C4_ORIGIN_REQUIRED_MUTATION (daemon v2)."""
    if not isinstance(body, dict) or "origin" not in body:
        return "", (400, "ORIGIN_REQUIRED: origin wajib eksplisit untuk mutasi daemon.")
    origin = str(body.get("origin")).strip().lower()
    if origin not in ("user", "agent"):
        return "", (400, "ORIGIN_INVALID: origin harus 'user' atau 'agent'.")
    if origin == "agent" and not allow_agent:
        return origin, (403, "ORIGIN_AGENT_FORBIDDEN: aksi ini hanya untuk origin user.")
    return origin, None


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


def is_agent_command_denied(cmd: str) -> str | None:
    # RONDE32_C3_EXEC_BACKSLASH_VAR_NORMALIZE (daemon v2): normalisasi
    # salinan untuk policy saja; eksekusi memakai perintah asli.
    import re as _re
    norm = _re.sub(r"\$\{IFS[^}]*\}|\$IFS\b", " ", cmd)
    norm = _re.sub(r"\$\{HOME[^}]*\}", "<HOME>", norm)
    norm = _re.sub(r"\$\{[A-Za-z_][A-Za-z0-9_]*[^}]*\}", "<VAR>", norm)
    norm = _re.sub(r"\$[A-Za-z_][A-Za-z0-9_]*",
                   lambda m: "<HOME>" if m.group(0) == "$HOME" else "<VAR>", norm)
    norm = _re.sub(r"\\(.)", r"\1", norm)
    norm = _re.sub(r"(^|[\s=:(])~(?=/|\s|$|[;&|)`])", r"\1<HOME>", norm)
    lower = norm.lower()
    if _re.search(r"(?:^|[\s;&|(`])(?:\S*/)?find\b[^;&|]*\s-delete\b", lower):
        return "find -delete ditolak di jalur agent."
    if _re.search(r"(?:^|[\s;&|(`])(?:\S*/)?find\b[^;&|]*-exec(?:dir)?\s+(?:\S*/)?(?:rm|shred)\b", lower):
        return "find -exec rm/shred ditolak di jalur agent."
    if _re.search(r"(?:^|[;&|]\s*)<VAR>(?:\s|$)", norm):
        return "Command lewat variabel ditolak di jalur agent."
    for segment in _re.split(r"[;&|]+", norm):
        toks = [t.strip("()`\"\'") for t in segment.split() if t.strip("()`\"\'")]
        for idx, tok in enumerate(toks):
            if os.path.basename(tok).lower() != "rm":
                continue
            # RONDE34_C6_RM_TWO_PASS mirror Swift.
            args = toks[idx + 1:]
            recursive = False
            for nxt in args:
                if nxt == "--":
                    break
                if nxt == "--recursive" or (
                        nxt.startswith("-") and not nxt.startswith("--")
                        and len(nxt) > 1
                        and ("r" in nxt[1:] or "R" in nxt[1:])):
                    recursive = True
            seen_dashdash = False
            for nxt in args:
                if nxt == "--" and not seen_dashdash:
                    seen_dashdash = True
                    continue
                if not seen_dashdash and nxt.startswith("-") and len(nxt) > 1:
                    continue
                if nxt == "<VAR>" or nxt.startswith("<VAR>/"):
                    return "Target rm lewat variabel ditolak di jalur agent."
                if recursive and _rm34_dangerous_target(nxt):
                    return "rm rekursif root/home/induk/glob ditolak di jalur agent."
    tokens = norm.strip().split()
    if not tokens:
        return None
    first = os.path.basename(tokens[0].strip("\"'"))
    if first in ("sudo", "su", "pkexec", "doas"):
        return "Eskalasi privilese (sudo/su/pkexec) ditolak di jalur agent."
    for sens in ("/.ssh", ".ssh/", "/etc/shadow", "bayybays-pcd",
                 "bays-daemon", ".git-credentials", ".npmrc",
                 "google-chrome", "chromium", ".mozilla", "keyrings",
                 "id_rsa", "id_ed25519", ".env"):
        if sens in lower:
            return f"Akses ke objek sensitif ({sens}) ditolak di jalur agent."
    if _re.search(r"\.(?:pem|key|p12|pfx)(?:\s|$|[;&|)`])", lower):
        return "Akses file kunci (.pem/.key/.p12/.pfx) ditolak di jalur agent."
    return None


# MARK: - Host Telemetry (/status)

def sample_cpu_percent() -> float:
    def read_stat() -> tuple[int, int]:
        with open("/proc/stat", "r", encoding="utf-8") as f:
            parts = [int(x) for x in f.readline().split()[1:]]
        idle = parts[3] + (parts[4] if len(parts) > 4 else 0)
        total = sum(parts)
        return idle, total

    try:
        idle1, total1 = read_stat()
        time.sleep(0.12)
        idle2, total2 = read_stat()
        d_total = max(total2 - total1, 1)
        d_idle = max(idle2 - idle1, 0)
        return round(max(0.0, min(100.0, (1.0 - d_idle / d_total) * 100.0)), 1)
    except Exception:
        return 0.0


def collect_system_status() -> dict[str, Any]:
    hostname = socket.gethostname()
    os_name = "Linux"
    try:
        with open("/etc/os-release", "r", encoding="utf-8") as f:
            for line in f:
                if line.startswith("PRETTY_NAME="):
                    os_name = line.split("=", 1)[1].strip().strip('"')
                    break
    except Exception:
        pass

    uptime_sec = 0
    try:
        with open("/proc/uptime", "r", encoding="utf-8") as f:
            uptime_sec = int(float(f.read().split()[0]))
    except Exception:
        pass
    days, rem = divmod(uptime_sec, 86400)
    hours, rem = divmod(rem, 3600)
    mins, _ = divmod(rem, 60)
    uptime_human = f"{days}h {hours}j {mins}m" if days > 0 else f"{hours}j {mins}m"

    ram_total_kb = 1024
    ram_avail_kb = 0
    try:
        with open("/proc/meminfo", "r", encoding="utf-8") as f:
            for line in f:
                if line.startswith("MemTotal:"):
                    ram_total_kb = int(line.split()[1])
                elif line.startswith("MemAvailable:"):
                    ram_avail_kb = int(line.split()[1])
    except Exception:
        pass
    ram_total_mb = max(ram_total_kb // 1024, 1)
    ram_used_mb = max((ram_total_kb - ram_avail_kb) // 1024, 0)

    st = os.statvfs(str(Path.home()))
    disk_total_gb = round((st.f_blocks * st.f_frsize) / (1024 ** 3), 1)
    disk_free_gb = round((st.f_bavail * st.f_frsize) / (1024 ** 3), 1)
    disk_used_gb = round(max(disk_total_gb - disk_free_gb, 0.0), 1)

    try:
        la = os.getloadavg()
        load_str = f"{la[0]:.2f}, {la[1]:.2f}, {la[2]:.2f}"
    except Exception:
        load_str = "0.00"

    top_procs: list[dict[str, Any]] = []
    try:
        out = subprocess.check_output(
            ["ps", "-eo", "pid,pcpu,pmem,comm", "--sort=-pcpu", "--no-headers"],
            text=True,
            timeout=4,
        )
        for line in out.strip().splitlines()[:10]:
            cols = line.split(None, 3)
            if len(cols) == 4:
                top_procs.append({
                    "pid": int(cols[0]),
                    "cpuPercent": float(cols[1]),
                    "memPercent": float(cols[2]),
                    "name": cols[3],
                })
    except Exception:
        pass

    return {
        "hostname": hostname,
        "osName": os_name,
        "uptimeSeconds": uptime_sec,
        "uptimeHuman": uptime_human,
        "cpuPercent": sample_cpu_percent(),
        "cpuCores": os.cpu_count() or 1,
        "ramUsedMB": ram_used_mb,
        "ramTotalMB": ram_total_mb,
        "diskUsedGB": disk_used_gb,
        "diskTotalGB": max(disk_total_gb, 0.1),
        "loadAvg": load_str,
        "hasIncus": shutil.which("incus") is not None,
        "hasDocker": shutil.which("docker") is not None,
        "hasTmux": shutil.which("tmux") is not None,
        "topProcesses": top_procs,
    }


# MARK: - Screenshot Adaptif (Wayland / X11 / Lockscreen)

def check_screen_locked() -> bool:
    try:
        sessions = subprocess.check_output(["loginctl", "list-sessions", "--no-legend"], text=True, timeout=3)
        uid_str = str(os.getuid())
        for line in sessions.splitlines():
            parts = line.split()
            if len(parts) >= 2 and parts[1] == uid_str:
                sid = parts[0]
                prop = subprocess.check_output(
                    ["loginctl", "show-session", sid, "-p", "LockedHint", "-p", "Active"],
                    text=True,
                    timeout=3,
                )
                if "Active=yes" in prop and "LockedHint=yes" in prop:
                    return True
    except Exception:
        pass
    return False


def capture_screenshot(max_width: int = 1280) -> dict[str, Any]:
    if check_screen_locked():
        return {"ok": False, "status": "SCREEN_LOCKED", "error": "Layar PC sedang terkunci (LockedHint=true)."}

    env = os.environ.copy()
    if "DISPLAY" not in env and "WAYLAND_DISPLAY" not in env:
        # Coba deteksi socket Wayland/X11 milik user
        runtime_dir = f"/run/user/{os.getuid()}"
        if os.path.exists(f"{runtime_dir}/wayland-0"):
            env["WAYLAND_DISPLAY"] = "wayland-0"
            env["XDG_RUNTIME_DIR"] = runtime_dir
        elif os.path.exists("/tmp/.X11-unix/X0"):
            env["DISPLAY"] = ":0"
        else:
            return {"ok": False, "status": "NO_DISPLAY", "error": "Tidak ada sesi grafis X11/Wayland aktif (headless)."}

    with tempfile.TemporaryDirectory() as tmpdir:
        raw_png = os.path.join(tmpdir, "shot.png")
        final_jpg = os.path.join(tmpdir, "shot.jpg")

        commands = []
        if shutil.which("grim") and env.get("WAYLAND_DISPLAY"):
            commands.append(["grim", raw_png])
        if shutil.which("gnome-screenshot"):
            commands.append(["gnome-screenshot", "-f", raw_png])
        if shutil.which("spectacle"):
            commands.append(["spectacle", "-b", "-n", "-o", raw_png])
        if shutil.which("scrot"):
            commands.append(["scrot", raw_png])
        if shutil.which("import"):
            commands.append(["import", "-window", "root", raw_png])

        if not commands:
            return {
                "ok": False,
                "status": "NO_TOOL",
                "error": "Tool screenshot belum terpasang. Pasang salah satu: sudo apt install gnome-screenshot scrot grim",
            }

        captured = False
        for cmd in commands:
            try:
                res = subprocess.run(cmd, env=env, timeout=10, capture_output=True)
                if res.returncode == 0 and os.path.exists(raw_png) and os.path.getsize(raw_png) > 0:
                    captured = True
                    break
            except Exception:
                continue

        if not captured:
            return {"ok": False, "status": "CAPTURE_FAILED", "error": "Gagal menangkap layar (mungkin sesi Wayland butuh izin atau terkunci)."}

        target_file = raw_png
        if shutil.which("ffmpeg"):
            try:
                subprocess.run(
                    ["ffmpeg", "-y", "-loglevel", "error", "-i", raw_png,
                     "-vf", f"scale='min({max_width},iw)':-2", "-q:v", "5", final_jpg],
                    timeout=8,
                    check=True,
                )
                if os.path.exists(final_jpg):
                    target_file = final_jpg
            except Exception:
                pass
        elif shutil.which("convert"):
            try:
                subprocess.run(
                    ["convert", raw_png, "-resize", f"{max_width}x>", "-quality", "78", final_jpg],
                    timeout=8,
                    check=True,
                )
                if os.path.exists(final_jpg):
                    target_file = final_jpg
            except Exception:
                pass

        with open(target_file, "rb") as f:
            b64 = base64.b64encode(f.read()).decode("ascii")
        return {
            "ok": True,
            "status": "OK",
            "format": "jpeg" if target_file.endswith(".jpg") else "png",
            "imageBase64": b64,
        }


# MARK: - VM Orchestrator (Incus KVM/LXC & Docker) + Ephemeral TTL Reaper

def load_ttls() -> dict[str, dict[str, Any]]:
    with TTL_LOCK:
        if not TTL_FILE.exists():
            return {}
        try:
            return json.loads(TTL_FILE.read_text(encoding="utf-8"))
        except Exception:
            return {}


def save_ttls(data: dict[str, dict[str, Any]]) -> None:
    with TTL_LOCK:
        TTL_FILE.write_text(json.dumps(data, indent=2), encoding="utf-8")


def register_ttl(engine: str, name: str, ttl_minutes: int) -> None:
    if ttl_minutes <= 0:
        return
    data = load_ttls()
    data[f"{engine}:{name}"] = {
        "engine": engine,
        "name": name,
        "expiresAt": time.time() + ttl_minutes * 60,
    }
    save_ttls(data)


def force_destroy_vm(engine: str, name: str) -> None:
    try:
        if engine.startswith("incus") and shutil.which("incus"):
            subprocess.run(["incus", "delete", "--force", name], timeout=30, capture_output=True)
        elif engine == "docker" and shutil.which("docker"):
            subprocess.run(["docker", "rm", "-f", name], timeout=30, capture_output=True)
    except Exception:
        pass


def ttl_reaper_loop() -> None:
    while True:
        time.sleep(20)
        data = load_ttls()
        if not data:
            continue
        now = time.time()
        changed = False
        for key, info in list(data.items()):
            if now >= float(info.get("expiresAt", 0)):
                force_destroy_vm(info.get("engine", "docker"), info.get("name", ""))
                data.pop(key, None)
                changed = True
        if changed:
            save_ttls(data)


def list_all_vms() -> dict[str, Any]:
    has_incus = shutil.which("incus") is not None
    has_docker = shutil.which("docker") is not None
    ttls = load_ttls()
    instances: list[dict[str, Any]] = []

    if has_incus:
        try:
            out = subprocess.check_output(["incus", "list", "--format", "json"], text=True, timeout=15)
            arr = json.loads(out)
            for item in arr:
                name = item.get("name", "")
                inst_type = item.get("type", "container")
                eng = "incus-vm" if inst_type == "virtual-machine" else "incus-lxc"
                status = item.get("status", "Unknown")
                cfg = item.get("config", {}) or {}
                ipv4 = "—"
                st_net = ((item.get("state") or {}).get("network") or {})
                for net_name, net_val in st_net.items():
                    if net_name == "lo":
                        continue
                    for addr in net_val.get("addresses", []):
                        if addr.get("family") == "inet":
                            ipv4 = addr.get("address", "—")
                            break
                    if ipv4 != "—":
                        break
                devices = item.get("expanded_devices", {}) or {}
                disk_size = ((devices.get("root") or {}).get("size")) or "default"
                instances.append({
                    "name": name,
                    "engine": eng,
                    "status": status,
                    "ipv4": ipv4,
                    "image": cfg.get("image.description", inst_type),
                    "cpuLimit": cfg.get("limits.cpu", "unlimited"),
                    "ramLimit": cfg.get("limits.memory", "unlimited"),
                    "diskLimit": disk_size,
                    "isEphemeral": bool(item.get("ephemeral")) or (f"{eng}:{name}" in ttls),
                })
        except Exception:
            pass

    if has_docker:
        try:
            out = subprocess.check_output(
                ["docker", "ps", "-a", "--format", "{{json .}}"],
                text=True,
                timeout=12,
            )
            for line in out.strip().splitlines():
                if not line.strip():
                    continue
                d = json.loads(line)
                name = d.get("Names", "")
                instances.append({
                    "name": name,
                    "engine": "docker",
                    "status": d.get("State", d.get("Status", "unknown")),
                    "ipv4": "docker-net",
                    "image": d.get("Image", ""),
                    "cpuLimit": "custom",
                    "ramLimit": "custom",
                    "diskLimit": "overlay2",
                    "isEphemeral": f"docker:{name}" in ttls,
                })
        except Exception:
            pass

    return {"ok": True, "hasIncus": has_incus, "hasDocker": has_docker, "instances": instances}


def sanitize_vm_name(raw: str) -> str:
    cleaned = "".join(c for c in raw.lower() if c.isalnum() or c == "-").strip("-")
    return cleaned[:40] or f"vm-{uuid.uuid4().hex[:6]}"


def create_vm_instance(body: dict[str, Any]) -> dict[str, Any]:
    engine = body.get("engine", "incus-lxc")
    name = sanitize_vm_name(str(body.get("name", "box-01")))
    template = body.get("template", "ubuntu")
    custom_img = str(body.get("customImage", "")).strip()
    cpus = max(1, min(int(body.get("cpus", 2)), 32))
    ram_mb = max(128, min(int(body.get("ramMB", 2048)), 131072))
    disk_gb = max(2, min(int(body.get("diskGB", 16)), 1000))
    net_mode = body.get("networkMode", "nat")
    ttl_min = max(0, int(body.get("ttlMinutes", 0)))

    if engine.startswith("incus"):
        if not shutil.which("incus"):
            raise RuntimeError("Incus belum terpasang di PC Ubuntu. Jalankan: sudo apt install incus && sudo incus admin init --auto")
        img_map = {
            "ubuntu": "images:ubuntu/24.04",
            "debian": "images:debian/12",
            "alpine": "images:alpine/3.20",
            "quick-container": "images:alpine/3.20",
        }
        img = custom_img if (template == "custom" and custom_img) else img_map.get(template, "images:ubuntu/24.04")
        cmd = ["incus", "launch", img, name]
        if engine == "incus-vm":
            cmd.append("--vm")
        cmd += ["-c", f"limits.cpu={cpus}", "-c", f"limits.memory={ram_mb}MiB"]
        if net_mode == "airgap":
            cmd += ["--no-profiles"]
        res = subprocess.run(cmd, text=True, capture_output=True, timeout=110)
        if res.returncode != 0:
            raise RuntimeError(f"Gagal incus launch: {res.stderr.strip() or res.stdout.strip()}")
        if net_mode != "airgap":
            subprocess.run(
                ["incus", "config", "device", "override", name, "root", f"size={disk_gb}GiB"],
                capture_output=True,
                timeout=20,
            )
    elif engine == "docker":
        if not shutil.which("docker"):
            raise RuntimeError("Docker belum terpasang di PC Ubuntu.")
        img_map = {
            "ubuntu": "ubuntu:24.04",
            "debian": "debian:12-slim",
            "alpine": "alpine:latest",
            "quick-container": "python:3.12-alpine",
        }
        img = custom_img if (template == "custom" and custom_img) else img_map.get(template, "alpine:latest")
        net_arg = "none" if net_mode == "airgap" else ("host" if net_mode == "bridge" else "bridge")
        cmd = [
            "docker", "run", "-d", "--name", name,
            f"--cpus={cpus}", f"--memory={ram_mb}m",
            f"--network={net_arg}",
            img, "sh", "-c", "while true; do sleep 3600; done",
        ]
        res = subprocess.run(cmd, text=True, capture_output=True, timeout=110)
        if res.returncode != 0:
            raise RuntimeError(f"Gagal docker run: {res.stderr.strip() or res.stdout.strip()}")
    else:
        raise RuntimeError(f"Engine tidak dikenal: {engine}")

    if ttl_min > 0:
        register_ttl(engine, name, ttl_min)
    return {"ok": True, "message": f"Instance {name} ({engine}) berhasil dibuat."}


def perform_vm_action(body: dict[str, Any]) -> dict[str, Any]:
    engine = body.get("engine", "docker")
    name = sanitize_vm_name(str(body.get("name", "")))
    action = body.get("action", "start")

    if engine.startswith("incus"):
        if action == "start":
            cmd = ["incus", "start", name]
        elif action == "stop":
            cmd = ["incus", "stop", "--force", name]
        elif action == "restart":
            cmd = ["incus", "restart", name]
        elif action == "delete":
            cmd = ["incus", "delete", "--force", name]
        else:
            raise RuntimeError(f"Aksi tidak dikenal: {action}")
    elif engine == "docker":
        if action == "start":
            cmd = ["docker", "start", name]
        elif action == "stop":
            cmd = ["docker", "stop", "-t", "3", name]
        elif action == "restart":
            cmd = ["docker", "restart", name]
        elif action == "delete":
            cmd = ["docker", "rm", "-f", name]
        else:
            raise RuntimeError(f"Aksi tidak dikenal: {action}")
    else:
        raise RuntimeError(f"Engine tidak dikenal: {engine}")

    res = subprocess.run(cmd, text=True, capture_output=True, timeout=55)
    if res.returncode != 0:
        raise RuntimeError(res.stderr.strip() or res.stdout.strip() or f"Gagal {action}")
    return {"ok": True, "message": f"{action} pada {name} berhasil."}


def manage_vm_snapshots(body: dict[str, Any]) -> dict[str, Any]:
    name = sanitize_vm_name(str(body.get("name", "")))
    op = body.get("op", "list")
    snap = sanitize_vm_name(str(body.get("snapshotName", "snap")))
    if not shutil.which("incus"):
        raise RuntimeError("Snapshot hanya didukung untuk instance Incus.")

    msg = "OK"
    if op == "create":
        r = subprocess.run(["incus", "snapshot", "create", name, snap], text=True, capture_output=True, timeout=45)
        if r.returncode != 0:
            raise RuntimeError(r.stderr.strip())
        msg = f"Snapshot {snap} dibuat."
    elif op == "restore":
        r = subprocess.run(["incus", "snapshot", "restore", name, snap], text=True, capture_output=True, timeout=45)
        if r.returncode != 0:
            raise RuntimeError(r.stderr.strip())
        msg = f"Direstore ke {snap}."
    elif op == "delete":
        r = subprocess.run(["incus", "snapshot", "delete", name, snap], text=True, capture_output=True, timeout=45)
        if r.returncode != 0:
            raise RuntimeError(r.stderr.strip())
        msg = f"Snapshot {snap} dihapus."

    info_out = subprocess.check_output(["incus", "query", f"/1.0/instances/{name}/snapshots?recursion=1"], text=True, timeout=15)
    raw_snaps = json.loads(info_out)
    snaps = [{"name": s.get("name", ""), "createdAt": s.get("created_at", "")} for s in raw_snaps]
    return {"ok": True, "snapshots": snaps, "message": msg}


def run_ephemeral_sandbox(body: dict[str, Any]) -> dict[str, Any]:
    req_engine = body.get("engine", "auto")
    template = body.get("template", "alpine")
    command = str(body.get("command", "echo ok"))
    cpus = max(1, min(int(body.get("cpus", 1)), 8))
    ram_mb = max(256, min(int(body.get("ramMB", 1024)), 8192))
    airgap = bool(body.get("airgap", True))
    timeout_sec = max(5, min(int(body.get("timeoutSec", 45)), 180))

    sbx_name = f"bb-sbx-{uuid.uuid4().hex[:8]}"

    if req_engine == "auto":
        if shutil.which("docker"):
            engine_used = "docker"
        elif shutil.which("incus"):
            engine_used = "incus-lxc"
        else:
            raise RuntimeError("Tidak ada Docker maupun Incus di PC untuk menjalankan sandbox.")
    else:
        engine_used = req_engine

    destroyed = False
    exit_code = -1
    stdout_str = ""
    stderr_str = ""

    if engine_used == "docker":
        img = "ubuntu:24.04" if template == "ubuntu" else "alpine:latest"
        net_arg = "none" if airgap else "bridge"
        try:
            res = subprocess.run(
                [
                    "docker", "run", "--rm", "--name", sbx_name,
                    f"--cpus={cpus}", f"--memory={ram_mb}m",
                    "--pids-limit=128",
                    f"--network={net_arg}",
                    img, "sh", "-c", command,
                ],
                text=True,
                capture_output=True,
                timeout=timeout_sec,
            )
            exit_code = res.returncode
            stdout_str = res.stdout[:16000]
            stderr_str = res.stderr[:8000]
        except subprocess.TimeoutExpired:
            stderr_str = f"Timeout setelah {timeout_sec} detik."
        finally:
            subprocess.run(["docker", "rm", "-f", sbx_name], capture_output=True, timeout=15)
            destroyed = True
    else:
        img = "images:ubuntu/24.04" if template == "ubuntu" else "images:alpine/3.20"
        try:
            launch_cmd = [
                "incus", "launch", img, sbx_name, "--ephemeral",
                "-c", f"limits.cpu={cpus}", "-c", f"limits.memory={ram_mb}MiB",
            ]
            if engine_used == "incus-vm":
                launch_cmd.append("--vm")
            if airgap:
                launch_cmd.append("--no-profiles")
            lr = subprocess.run(launch_cmd, text=True, capture_output=True, timeout=60)
            if lr.returncode != 0:
                raise RuntimeError(lr.stderr.strip() or "Gagal membuat sandbox Incus")
            time.sleep(1.5)
            er = subprocess.run(
                ["incus", "exec", sbx_name, "--", "sh", "-c", command],
                text=True,
                capture_output=True,
                timeout=timeout_sec,
            )
            exit_code = er.returncode
            stdout_str = er.stdout[:16000]
            stderr_str = er.stderr[:8000]
        except subprocess.TimeoutExpired:
            stderr_str = f"Timeout setelah {timeout_sec} detik."
        finally:
            subprocess.run(["incus", "delete", "--force", sbx_name], capture_output=True, timeout=25)
            destroyed = True

    return {
        "ok": True,
        "engineUsed": engine_used,
        "exitCode": exit_code,
        "stdout": stdout_str,
        "stderr": stderr_str,
        "destroyed": destroyed,
    }


# MARK: - Cron Scheduler 24/7 (/cron)

def load_cron_jobs() -> list[dict[str, Any]]:
    with CRON_LOCK:
        if not CRON_FILE.exists():
            return []
        try:
            return json.loads(CRON_FILE.read_text(encoding="utf-8"))
        except Exception:
            return []


def save_cron_jobs(jobs: list[dict[str, Any]]) -> None:
    with CRON_LOCK:
        CRON_FILE.write_text(json.dumps(jobs, indent=2, ensure_ascii=False), encoding="utf-8")


def execute_cron_job(job: dict[str, Any]) -> str:
    cmd = str(job.get("command", "")).strip()
    if not cmd:
        return "command kosong"
    try:
        res = subprocess.run(cmd, shell=True, cwd=str(Path.home()), text=True, capture_output=True, timeout=120)
        status = f"exit={res.returncode}: {(res.stdout or res.stderr).strip()[:120]}"
    except Exception as exc:
        status = f"error: {exc}"
    job["lastRunAt"] = dt.datetime.now().strftime("%Y-%m-%d %H:%M:%S")
    job["lastRunEpoch"] = time.time()
    job["lastStatus"] = status
    return status


def cron_scheduler_loop() -> None:
    while True:
        time.sleep(30)
        jobs = load_cron_jobs()
        if not jobs:
            continue
        now = time.time()
        now_dt = dt.datetime.now()
        changed = False
        for job in jobs:
            if not job.get("enabled", True):
                continue
            sched = str(job.get("schedule", "every:60m")).strip().lower()
            last_epoch = float(job.get("lastRunEpoch", 0))
            should_run = False

            if sched.startswith("every:"):
                raw_val = sched.split(":", 1)[1].rstrip("m")
                mins = max(1, int(raw_val)) if raw_val.isdigit() else 60
                if now - last_epoch >= mins * 60:
                    should_run = True
            elif sched.startswith("daily:"):
                hm = sched.split(":", 1)[1]
                cur_hm = now_dt.strftime("%H:%M")
                last_day = str(job.get("lastRunAt", ""))[:10]
                today = now_dt.strftime("%Y-%m-%d")
                if cur_hm == hm and last_day != today:
                    should_run = True

            if should_run:
                execute_cron_job(job)
                changed = True

        if changed:
            save_cron_jobs(jobs)


# MARK: - RFC 6455 WebSocket Frame Helpers (Zero External Dependencies)

def ws_send_frame(sock: socket.socket, lock: threading.Lock, payload: bytes, opcode: int = 0x1) -> None:
    length = len(payload)
    header = bytearray([0x80 | (opcode & 0x0F)])
    if length < 126:
        header.append(length)
    elif length < 65536:
        header.append(126)
        header.extend(struct.pack("!H", length))
    else:
        header.append(127)
        header.extend(struct.pack("!Q", length))
    with lock:
        sock.sendall(bytes(header) + payload)


def ws_recv_exact(sock: socket.socket, n: int) -> bytes | None:
    buf = bytearray()
    while len(buf) < n:
        chunk = sock.recv(n - len(buf))
        if not chunk:
            return None
        buf.extend(chunk)
    return bytes(buf)


def ws_read_frame(sock: socket.socket) -> tuple[int, bytes] | None:
    head = ws_recv_exact(sock, 2)
    if not head:
        return None
    b1, b2 = head[0], head[1]
    opcode = b1 & 0x0F
    masked = (b2 & 0x80) != 0
    length = b2 & 0x7F
    if length == 126:
        ext = ws_recv_exact(sock, 2)
        if not ext:
            return None
        length = struct.unpack("!H", ext)[0]
    elif length == 127:
        ext = ws_recv_exact(sock, 8)
        if not ext:
            return None
        length = struct.unpack("!Q", ext)[0]
    if length > 2 * 1024 * 1024:
        return None
    mask_key = ws_recv_exact(sock, 4) if masked else b""
    if masked and not mask_key:
        return None
    data = ws_recv_exact(sock, length) if length > 0 else b""
    if data is None:
        return None
    if masked and data:
        unmasked = bytearray(length)
        for i in range(length):
            unmasked[i] = data[i] ^ mask_key[i & 3]
        data = bytes(unmasked)
    return opcode, data


def set_pty_winsize(fd: int, rows: int, cols: int) -> None:
    try:
        winsize = struct.pack("HHHH", max(rows, 5), max(cols, 20), 0, 0)
        fcntl.ioctl(fd, termios.TIOCSWINSZ, winsize)
    except Exception:
        pass


# MARK: - HTTP + WebSocket Request Handler

class ThreadingDaemonServer(socketserver.ThreadingTCPServer):
    allow_reuse_address = True
    daemon_threads = True

    def __init__(self, server_address: tuple[str, int], handler_cls: Any, auth_token: str):
        super().__init__(server_address, handler_cls)
        self.auth_token = auth_token


class DaemonTCPHandler(socketserver.BaseRequestHandler):
    def handle(self) -> None:
        self.request.settimeout(30)
        raw_head = bytearray()
        while b"\r\n\r\n" not in raw_head:
            try:
                chunk = self.request.recv(16384)
            except Exception:
                return
            if not chunk:
                return
            raw_head.extend(chunk)
            if len(raw_head) > 32768:
                return

        sep_idx = raw_head.index(b"\r\n\r\n")
        head_bytes = bytes(raw_head[:sep_idx])
        rem_body = bytearray(raw_head[sep_idx + 4:])

        lines = head_bytes.decode("utf-8", errors="replace").split("\r\n")
        if not lines:
            return
        parts = lines[0].split()
        if len(parts) < 2:
            return
        method = parts[0].upper()
        full_target = parts[1]
        parsed_url = urllib.parse.urlsplit(full_target)
        path = parsed_url.path
        query = urllib.parse.parse_qs(parsed_url.query)

        headers: dict[str, str] = {}
        for ln in lines[1:]:
            if ":" in ln:
                k, v = ln.split(":", 1)
                headers[k.strip().lower()] = v.strip()

        remote_ip = self.client_address[0]

        # Publik: GET /health
        if method == "GET" and path == "/health":
            self.send_json(200, {"ok": True, "version": VERSION, "hostname": socket.gethostname()})
            return

        # Rate-limit kegagalan auth (maks 8 gagal dalam 5 menit)
        if self.is_ip_locked(remote_ip):
            self.send_json(429, {"ok": False, "error": "Terlalu banyak kegagalan autentikasi. Tunggu 5 menit."})
            return

        # Cek Bearer Token
        expected_token: str = self.server.auth_token  # type: ignore[attr-defined]
        auth_hdr = headers.get("authorization", "")
        provided = auth_hdr[7:].strip() if auth_hdr.lower().startswith("bearer ") else ""
        if not provided or not hmac.compare_digest(provided, expected_token):
            self.record_auth_fail(remote_ip)
            write_audit("unknown", remote_ip, path, "invalid token", "401")
            self.send_json(401, {"ok": False, "error": "Token pairing tidak valid."})
            return

        # WebSocket Upgrade untuk /ws/pty
        if path == "/ws/pty" and headers.get("upgrade", "").lower() == "websocket":
            ws_key = headers.get("sec-websocket-key", "")
            if not ws_key:
                self.send_json(400, {"ok": False, "error": "Sec-WebSocket-Key kosong."})
                return
            cols = int((query.get("cols") or ["80"])[0])
            rows = int((query.get("rows") or ["24"])[0])
            target = (query.get("target") or [""])[0]
            write_audit("pty", remote_ip, "/ws/pty", f"target={target or 'host'}", "connected")
            self.handle_websocket_pty(ws_key, cols=cols, rows=rows, target=target)
            return

        # Baca HTTP Body sesuai Content-Length (maks 12 MB)
        content_len = int(headers.get("content-length", "0") or "0")
        if content_len > 12 * 1024 * 1024:
            self.send_json(413, {"ok": False, "error": "Body melebihi 12 MB."})
            return
        while len(rem_body) < content_len:
            chunk = self.request.recv(min(65536, content_len - len(rem_body)))
            if not chunk:
                break
            rem_body.extend(chunk)

        body_obj: dict[str, Any] = {}
        if content_len > 0:
            try:
                body_obj = json.loads(bytes(rem_body[:content_len]).decode("utf-8"))
            except Exception:
                self.send_json(400, {"ok": False, "error": "Body JSON tidak valid."})
                return

        try:
            self.route_authenticated(method, path, query, body_obj, remote_ip)
        except Exception as exc:
            self.send_json(500, {"ok": False, "error": str(exc)})

    def is_ip_locked(self, ip: str) -> bool:
        now = time.time()
        with AUTH_FAIL_LOCK:
            recent = [t for t in AUTH_FAILS.get(ip, []) if now - t < 300]
            AUTH_FAILS[ip] = recent
            return len(recent) >= 8

    def record_auth_fail(self, ip: str) -> None:
        with AUTH_FAIL_LOCK:
            AUTH_FAILS.setdefault(ip, []).append(time.time())

    def send_json(self, code: int, obj: dict[str, Any]) -> None:
        status_map = {200: "OK", 400: "Bad Request", 401: "Unauthorized", 403: "Forbidden",
                      404: "Not Found", 413: "Payload Too Large", 429: "Too Many Requests", 500: "Internal Server Error"}
        payload = json.dumps(obj, ensure_ascii=False).encode("utf-8")
        head = (
            f"HTTP/1.1 {code} {status_map.get(code, 'OK')}\r\n"
            f"Content-Type: application/json; charset=utf-8\r\n"
            f"Content-Length: {len(payload)}\r\n"
            f"Connection: close\r\n\r\n"
        ).encode("ascii")
        try:
            self.request.sendall(head + payload)
        except Exception:
            pass

    def route_authenticated(self, method: str, path: str, query: dict[str, list[str]],
                            body: dict[str, Any], remote_ip: str) -> None:
        if method == "GET" and path == "/status":
            self.send_json(200, collect_system_status())
            return

        if method == "POST" and path == "/exec":
            cmd = str(body.get("command", "")).strip()
            cwd_raw = str(body.get("cwd", "")).strip()
            timeout_sec = max(2, min(int(body.get("timeoutSec", 30)), 90))
            origin, oerr = require_explicit_origin(body)
            if oerr:
                self.send_json(oerr[0], {"ok": False, "error": oerr[1]})
                return
            if origin == "agent":
                deny_reason = is_agent_command_denied(cmd)
                if deny_reason:
                    write_audit(origin, remote_ip, "/exec", cmd, "403_denied")
                    self.send_json(403, {"ok": False, "error": deny_reason})
                    return
            cwd = os.path.realpath(os.path.expanduser(cwd_raw)) if cwd_raw else str(Path.home())
            if origin == "agent" and is_agent_path_denied(cwd):
                self.send_json(403, {"ok": False, "error": "Direktori kerja sensitif ditolak untuk agent."})
                return

            write_audit(origin, remote_ip, "/exec", cmd, "allowed")
            try:
                res = subprocess.run(cmd, shell=True, cwd=cwd, text=True, capture_output=True, timeout=timeout_sec)
                max_cap = 32000
                truncated = len(res.stdout) > max_cap or len(res.stderr) > max_cap
                self.send_json(200, {
                    "ok": True,
                    "exitCode": res.returncode,
                    "stdout": res.stdout[:max_cap],
                    "stderr": res.stderr[:max_cap],
                    "truncated": truncated,
                })
            except subprocess.TimeoutExpired:
                self.send_json(200, {
                    "ok": True,
                    "exitCode": 124,
                    "stdout": "",
                    "stderr": f"Perintah melewati timeout {timeout_sec} detik.",
                    "truncated": False,
                })
            return

        if method == "POST" and path == "/files":
            self.handle_files(body, remote_ip)
            return

        if method == "GET" and path == "/screenshot":
            max_w = int((query.get("maxWidth") or ["1280"])[0])
            write_audit("user", remote_ip, "/screenshot", f"maxWidth={max_w}", "allowed")
            self.send_json(200, capture_screenshot(max_width=max(320, min(max_w, 2560))))
            return

        if method == "GET" and path == "/vm/list":
            self.send_json(200, list_all_vms())
            return

        if method == "POST" and path == "/vm/create":
            origin, oerr = require_explicit_origin(body)
            if oerr:
                self.send_json(oerr[0], {"ok": False, "error": oerr[1]}); return
            write_audit(origin, remote_ip, "/vm/create", str(body.get("name", "")), "allowed")
            self.send_json(200, create_vm_instance(body))
            return

        if method == "POST" and path == "/vm/action":
            origin, oerr = require_explicit_origin(
                body, allow_agent=str(body.get("action", "")).lower() != "delete")
            if oerr:
                self.send_json(oerr[0], {"ok": False, "error": oerr[1]}); return
            write_audit(origin, remote_ip, "/vm/action", f"{body.get('action')}:{body.get('name')}", "allowed")
            self.send_json(200, perform_vm_action(body))
            return

        if method == "POST" and path == "/vm/snapshot":
            _, oerr = require_explicit_origin(
                body, allow_agent=str(body.get("op", "list")).lower() == "list")
            if oerr:
                self.send_json(oerr[0], {"ok": False, "error": oerr[1]}); return
            self.send_json(200, manage_vm_snapshots(body))
            return

        if method == "POST" and path == "/vm/sandbox":
            origin, oerr = require_explicit_origin(body)
            if oerr:
                self.send_json(oerr[0], {"ok": False, "error": oerr[1]}); return
            write_audit(origin, remote_ip, "/vm/sandbox", str(body.get("command", "")), "allowed")
            self.send_json(200, run_ephemeral_sandbox(body))
            return

        if path == "/cron":
            if method == "GET":
                self.send_json(200, {"ok": True, "jobs": load_cron_jobs()})
                return
            if method == "POST":
                self.handle_cron_mutation(body, remote_ip)
                return

        self.send_json(404, {"ok": False, "error": f"Endpoint tidak ditemukan: {method} {path}"})

    def handle_files(self, body: dict[str, Any], remote_ip: str) -> None:
        op = str(body.get("op", "list")).lower()
        raw_path = str(body.get("path", "")).strip()
        origin, oerr = require_explicit_origin(body)
        if oerr:
            self.send_json(oerr[0], {"ok": False, "error": oerr[1]})
            return
        target = os.path.realpath(os.path.expanduser(raw_path)) if raw_path else str(Path.home())

        if op == "delete" and is_protected_ancestor(target):
            self.send_json(403, {"ok": False, "error": "PROTECTED_ANCESTOR_DELETE_BLOCKED: induk path terproteksi tidak boleh dihapus."})
            return
        if origin == "agent" and op in ("write", "mkdir", "upload") and is_protected_ancestor(target):
            self.send_json(403, {"ok": False, "error": "PROTECTED_ANCESTOR_WRITE_BLOCKED: induk path terproteksi."})
            return
        if origin == "agent" and is_agent_path_denied(target):
            write_audit(origin, remote_ip, f"/files:{op}", target, "403_denied")
            self.send_json(403, {"ok": False, "error": f"Path sensitif ditolak untuk agent: {raw_path}"})
            return

        write_audit(origin, remote_ip, f"/files:{op}", target, "allowed")

        if op == "list":
            if not os.path.isdir(target):
                self.send_json(400, {"ok": False, "error": f"Bukan direktori: {target}"})
                return
            items = []
            for entry in os.scandir(target):
                try:
                    st = entry.stat(follow_symlinks=False)
                    mtime = dt.datetime.fromtimestamp(st.st_mtime).strftime("%Y-%m-%d %H:%M")
                    items.append({
                        "name": entry.name,
                        "path": os.path.join(target, entry.name),
                        "isDir": entry.is_dir(follow_symlinks=False),
                        "size": int(st.st_size),
                        "modifiedAt": mtime,
                    })
                except Exception:
                    continue
            self.send_json(200, {"ok": True, "cwd": target, "items": items})
        elif op == "read":
            if os.path.getsize(target) > 2 * 1024 * 1024:
                self.send_json(413, {"ok": False, "error": "File teks > 2 MB. Gunakan unduh atau terminal."})
                return
            content = Path(target).read_text(encoding="utf-8", errors="replace")
            self.send_json(200, {"ok": True, "path": target, "content": content})
        elif op == "write":
            content = str(body.get("content", ""))
            Path(target).parent.mkdir(parents=True, exist_ok=True)
            Path(target).write_text(content, encoding="utf-8")
            self.send_json(200, {"ok": True, "message": f"Tersimpan ke {target} ({len(content)} karakter)."})
        elif op == "mkdir":
            Path(target).mkdir(parents=True, exist_ok=True)
            self.send_json(200, {"ok": True, "message": f"Folder dibuat: {target}"})
        elif op == "delete":
            if target in ("/", str(Path.home())):
                self.send_json(403, {"ok": False, "error": "Dilarang menghapus root atau $HOME."})
                return
            if os.path.isdir(target) and not os.path.islink(target):
                shutil.rmtree(target)
            elif os.path.exists(target):
                os.remove(target)
            self.send_json(200, {"ok": True, "message": f"Dihapus: {target}"})
        elif op == "upload":
            b64 = str(body.get("base64", ""))
            raw = base64.b64decode(b64)
            Path(target).parent.mkdir(parents=True, exist_ok=True)
            Path(target).write_bytes(raw)
            self.send_json(200, {"ok": True, "message": f"Upload selesai: {target} ({len(raw)} B)."})
        elif op == "download":
            if os.path.getsize(target) > 8 * 1024 * 1024:
                self.send_json(413, {"ok": False, "error": "Unduh cepat maksimal 8 MB."})
                return
            raw = Path(target).read_bytes()
            self.send_json(200, {
                "ok": True,
                "name": os.path.basename(target),
                "base64": base64.b64encode(raw).decode("ascii"),
            })
        else:
            self.send_json(400, {"ok": False, "error": f"Operasi file tidak dikenal: {op}"})

    def handle_cron_mutation(self, body: dict[str, Any], remote_ip: str) -> None:
        op = str(body.get("op", "create")).lower()
        _, oerr = require_explicit_origin(body, allow_agent=op != "delete")
        if oerr:
            self.send_json(oerr[0], {"ok": False, "error": oerr[1]})
            return
        jobs = load_cron_jobs()
        out_msg = "OK"

        if op == "create":
            new_job = {
                "id": uuid.uuid4().hex[:10],
                "name": str(body.get("name", "Cron Job")),
                "schedule": str(body.get("schedule", "every:60m")),
                "command": str(body.get("command", "")),
                "enabled": bool(body.get("enabled", True)),
                "lastRunAt": None,
                "lastStatus": None,
            }
            jobs.append(new_job)
            save_cron_jobs(jobs)
            write_audit("cron", remote_ip, "/cron:create", new_job["command"], "allowed")
            out_msg = "Cron job ditambahkan."
        elif op == "toggle":
            jid = str(body.get("id", ""))
            for j in jobs:
                if j.get("id") == jid:
                    j["enabled"] = bool(body.get("enabled", True))
            save_cron_jobs(jobs)
        elif op == "delete":
            jid = str(body.get("id", ""))
            jobs = [j for j in jobs if j.get("id") != jid]
            save_cron_jobs(jobs)
        elif op == "run":
            jid = str(body.get("id", ""))
            for j in jobs:
                if j.get("id") == jid:
                    out_msg = execute_cron_job(j)
            save_cron_jobs(jobs)

        self.send_json(200, {"ok": True, "jobs": jobs, "output": out_msg})

    # MARK: - Interactive PTY over WebSocket

    def handle_websocket_pty(self, ws_key: str, cols: int, rows: int, target: str) -> None:
        accept_val = base64.b64encode(hashlib.sha1((ws_key + WS_GUID).encode("ascii")).digest()).decode("ascii")
        handshake = (
            "HTTP/1.1 101 Switching Protocols\r\n"
            "Upgrade: websocket\r\n"
            "Connection: Upgrade\r\n"
            f"Sec-WebSocket-Accept: {accept_val}\r\n\r\n"
        ).encode("ascii")
        self.request.sendall(handshake)
        self.request.settimeout(None)

        master_fd, slave_fd = pty.openpty()
        set_pty_winsize(master_fd, rows=rows, cols=cols)

        if target.startswith("incus-vm:") or target.startswith("incus-lxc:") or target.startswith("incus:"):
            vm_name = sanitize_vm_name(target.split(":", 1)[1])
            spawn_cmd = ["incus", "exec", vm_name, "--", "/bin/sh", "-l"]
        elif target.startswith("docker:"):
            c_name = sanitize_vm_name(target.split(":", 1)[1])
            spawn_cmd = ["docker", "exec", "-it", c_name, "/bin/sh"]
        else:
            if shutil.which("tmux"):
                spawn_cmd = ["tmux", "new-session", "-A", "-s", "bayybays-main"]
            else:
                shell_bin = os.environ.get("SHELL", "/bin/bash")
                spawn_cmd = [shell_bin, "-l"]

        env = os.environ.copy()
        env["TERM"] = "xterm-256color"

        proc = subprocess.Popen(
            spawn_cmd,
            stdin=slave_fd,
            stdout=slave_fd,
            stderr=slave_fd,
            cwd=str(Path.home()),
            env=env,
            preexec_fn=os.setsid,
        )
        os.close(slave_fd)

        send_lock = threading.Lock()
        stop_event = threading.Event()

        def pty_reader() -> None:
            while not stop_event.is_set():
                try:
                    rlist, _, _ = select.select([master_fd], [], [], 0.25)
                    if master_fd in rlist:
                        data = os.read(master_fd, 8192)
                        if not data:
                            break
                        ws_send_frame(self.request, send_lock, data.decode("utf-8", errors="replace").encode("utf-8"), opcode=0x1)
                except Exception:
                    break
            stop_event.set()

        reader_thread = threading.Thread(target=pty_reader, daemon=True)
        reader_thread.start()

        try:
            while not stop_event.is_set():
                frame = ws_read_frame(self.request)
                if frame is None:
                    break
                opcode, payload = frame
                if opcode == 0x8:  # Close
                    break
                elif opcode == 0x9:  # Ping -> Pong
                    ws_send_frame(self.request, send_lock, payload, opcode=0xA)
                elif opcode in (0x1, 0x2):
                    text = payload.decode("utf-8", errors="replace")
                    if text.startswith("\x00RESIZE:"):
                        try:
                            dims = text.split(":", 1)[1].split(",")
                            c_new, r_new = int(dims[0]), int(dims[1])
                            set_pty_winsize(master_fd, rows=r_new, cols=c_new)
                        except Exception:
                            pass
                    else:
                        os.write(master_fd, payload)
        except Exception:
            pass
        finally:
            stop_event.set()
            try:
                os.close(master_fd)
            except Exception:
                pass
            if proc.poll() is None and not spawn_cmd[0] == "tmux":
                try:
                    os.killpg(os.getpgid(proc.pid), signal.SIGTERM)
                except Exception:
                    pass


# MARK: - Entrypoint

def main() -> None:
    ensure_dirs()
    parser = argparse.ArgumentParser(description="BAYYBAYS PC Ubuntu Daemon v2.0")
    parser.add_argument("--bind", default="", help="Alamat IP bind (default dari config.json atau 127.0.0.1)")
    parser.add_argument("--port", type=int, default=0, help="Port daemon (default 8788)")
    parser.add_argument("--allow-public-bind", action="store_true", help="Paksa izinkan bind non-privat (TIDAK DISARANKAN)")
    args = parser.parse_args()

    cfg: dict[str, Any] = {}
    if CONFIG_FILE.exists():
        try:
            cfg = json.loads(CONFIG_FILE.read_text(encoding="utf-8"))
        except Exception:
            cfg = {}

    bind_host = args.bind or cfg.get("bind", "127.0.0.1")
    port = args.port or int(cfg.get("port", 8788))
    token = str(cfg.get("token", "")).strip()

    if len(token) < 24:
        print("ERROR: Token belum dikonfigurasi di ~/.config/bayybays-pcd/config.json. Jalankan bash install.sh dulu.", file=sys.stderr)
        sys.exit(1)

    # RONDE32_C1_BIND_LOOPBACK_DEFAULT (daemon v2): wildcard/publik
    # hanya dengan opt-in eksplisit --allow-public-bind/env.
    allow_public = args.allow_public_bind or os.environ.get("BAYS_ALLOW_PUBLIC_BIND", "").strip() == "1"
    if not is_private_or_tailscale_host(bind_host) and not allow_public:
        print(
            f"ERROR KEAMANAN: Menolak bind ke '{bind_host}' (publik/0.0.0.0). "
            "Gunakan IP Tailscale (100.x.y.z), IP LAN privat (192.168.x.y), atau 127.0.0.1!",
            file=sys.stderr,
        )
        sys.exit(2)

    threading.Thread(target=ttl_reaper_loop, daemon=True).start()
    threading.Thread(target=cron_scheduler_loop, daemon=True).start()

    srv = ThreadingDaemonServer((bind_host, port), DaemonTCPHandler, auth_token=token)
    print(f"[bayybays-pcd v{VERSION}] Aktif di http://{bind_host}:{port} (PID {os.getpid()})", flush=True)
    try:
        srv.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        srv.server_close()


if __name__ == "__main__":
    main()
