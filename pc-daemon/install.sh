#!/usr/bin/env bash
# Instalasi 1 perintah bays.Ai PC Ubuntu Daemon v3.0 (systemd --user + Tailscale ready)
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
INSTALL_DIR="$HOME/.local/share/bays-daemon"
SYSTEMD_USER_DIR="$HOME/.config/systemd/user"
SERVICE_FILE="$SYSTEMD_USER_DIR/bays-daemon.service"

if ! command -v python3 >/dev/null 2>&1; then
  echo "Error: python3 belum terpasang. Jalankan: sudo apt update && sudo apt install -y python3"
  exit 1
fi

mkdir -p "$INSTALL_DIR" "$SYSTEMD_USER_DIR"
cp "$SCRIPT_DIR/bays_daemon.py" "$INSTALL_DIR/bays_daemon.py"
chmod 700 "$INSTALL_DIR/bays_daemon.py"

cp "$SCRIPT_DIR/bays-daemon.service" "$SERVICE_FILE"

# Inisialisasi config + token 256-bit sebelum service menyala
TOKEN="$(python3 "$INSTALL_DIR/bays_daemon.py" --print-token)"

if command -v systemctl >/dev/null 2>&1; then
  systemctl --user daemon-reload || true
  systemctl --user enable --now bays-daemon.service || true
fi

# Aktifkan linger agar daemon tetap jalan 24/7 walau user logout atau baru nyala pasca mati lampu
if command -v loginctl >/dev/null 2>&1; then
  loginctl enable-linger "$USER" 2>/dev/null || true
fi

TAILSCALE_IP=""
if command -v tailscale >/dev/null 2>&1; then
  TAILSCALE_IP="$(tailscale ip -4 2>/dev/null | head -n 1 || true)"
fi
LAN_IP="$(hostname -I 2>/dev/null | awk '{print $1}' || echo '127.0.0.1')"

# RONDE32_C1_BIND_LOOPBACK_DEFAULT: daemon default 127.0.0.1;
# installer menulis bind_host eksplisit IP Tailscale (utama) atau
# LAN privat agar pairing iPhone sah tetap jalan tanpa 0.0.0.0.
BIND_IP="${TAILSCALE_IP:-$LAN_IP}"
if [ -n "$BIND_IP" ]; then
  BAYS_BIND_IP="$BIND_IP" python3 - <<'PYEOF'
import json, os, pathlib
cfg_path = pathlib.Path.home() / ".config" / "bays-daemon" / "config.json"
try:
    cfg = json.loads(cfg_path.read_text())
except Exception:
    cfg = {}
cfg["bind_host"] = os.environ["BAYS_BIND_IP"]
cfg_path.write_text(json.dumps(cfg, indent=2))
os.chmod(cfg_path, 0o600)
PYEOF
  if command -v systemctl >/dev/null 2>&1; then
    systemctl --user restart bays-daemon.service || true
  fi
fi

echo ""
echo "=========================================================="
echo "  bays.Ai PC Ubuntu Daemon v3.0 Berhasil Dipasang!"
echo "=========================================================="
if [ -n "$TAILSCALE_IP" ]; then
  echo "  Host Tailscale (Disarankan) : $TAILSCALE_IP"
fi
echo "  Host Wi-Fi / LAN Lokal      : $LAN_IP"
echo "  Port Daemon                 : 8788"
echo "  Token Pairing (Keychain)    : $TOKEN"
echo "=========================================================="
echo "Buka aplikasi bays.Ai di iPhone -> tab 'PC Saya' -> Pairing PC"
echo "Masukkan Host, Port 8788, dan tempel Token Pairing di atas."
echo "Cek log layanan kapan saja: journalctl --user -u bays-daemon -f"
