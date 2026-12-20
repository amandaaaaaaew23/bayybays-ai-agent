# bays.Ai PC Ubuntu Daemon v3.0 (`pc-daemon/`)

Daemon pendamping 24/7 untuk aplikasi iOS **`bays.Ai v3.0`**. Ditulis 100% menggunakan **Python 3 stdlib** (`sqlite3` WAL, `pty`, `http.server`, RFC 6455 WebSocket, `imaplib`, `smtplib`) — **nol `pip install`**, langsung berjalan di Ubuntu 22.04 / 24.04 baru tanpa gagal dependensi.

> Catatan build IPA: Folder `pc-daemon/` berada di luar target Xcode (`MandyAgent`), sehingga tidak menambah ukuran file `.ipa` iOS sama sekali.

---

## 1. Pasang dalam 1 Perintah di PC Ubuntu

```bash
cd pc-daemon
chmod +x install.sh
./install.sh
```

Skrip `install.sh` otomatis:
1. Menyalin `bays_daemon.py` ke `~/.local/share/bays-daemon/` (permission `0700`).
2. Membuat token acak kriptografis **256-bit** di `~/.config/bays-daemon/config.json` (`0600`).
3. Memasang & menyalakan `systemd --user` service (`bays-daemon.service`, `Restart=always`) + `loginctl enable-linger` agar daemon langsung jalan saat PC menyala tanpa perlu login desktop.
4. Mencetak **IP Tailscale / LAN**, **Port (`8788`)**, dan **Token Pairing** siap ditempel di tab **PC Saya** pada `bays.Ai`.

---

## 2. Koneksi Aman dari Mana Saja via Tailscale ($0 Gratis, Tanpa Buka Port Router)

Jangan pernah mem-port-forward port daemon ke internet publik secara telanjang. Gunakan **Tailscale Personal** (gratis selamanya):

1. Di PC Ubuntu:
   ```bash
   curl -fsSL https://tailscale.com/install.sh | sh
   sudo tailscale up
   tailscale ip -4
   ```
2. Pasang aplikasi resmi **Tailscale** dari App Store di iPhone dan login ke akun yang sama.
3. Masukkan IP Tailscale (`100.x.y.z`) dan Port `8788` di aplikasi `bays.Ai` -> tab **PC Saya**.
4. Daemon default bind `127.0.0.1` (ronde32); installer menulis `"bind_host"` eksplisit IP Tailscale/LAN privat di `~/.config/bays-daemon/config.json`. Bind `0.0.0.0`/publik ditolak tanpa opt-in eksplisit `BAYS_ALLOW_PUBLIC_BIND=1` / `--allow-public-bind` (plaintext, tidak disarankan). Sesudah ubah bind_host: `systemctl --user restart bays-daemon`.

---

## 3. Ollama Lokal (Otak Gratis 100% Privat untuk Chat Mode 🔒 Secret)

Saat chat di `bays.Ai` disetel ke privasi **🔒 Secret**, Privacy Gate iOS memblokir semua gateway gratis publik dan merutekan chat ke Ollama lokal di PC ini lewat endpoint terautentikasi `/ollama/v1/chat/completions`.

```bash
curl -fsSL https://ollama.com/install.sh | sh
# Pilih model sesuai kapasitas RAM/VRAM PC kamu:
ollama pull gemma4:e4b       # RAM 8-12 GB
# atau: ollama pull gemma4:26b    # RAM 16-24 GB
# atau: ollama pull qwen4:35b-a3b # RAM 32 GB+
```

Kamu juga bisa menarik (*pull*) model Ollama langsung dari layar iPhone di tab **PC Saya**.

---

## 4. VM, Container & Sandbox Sekali Pakai (Incus / Docker)

Tab **VM** dan tool agent `vm_*` otomatis mendeteksi engine yang terpasang di Ubuntu:

- **Docker** (container cepat & sandbox sekali pakai airgap):
  ```bash
  sudo apt update && sudo apt install -y docker.io
  sudo usermod -aG docker "$USER"
  # Logout/login atau restart service sesudahnya
  systemctl --user restart bays-daemon
  ```
- **Incus** (LXC system container & full VM KVM):
  ```bash
  sudo apt install -y incus
  sudo usermod -aG incus-admin "$USER"
  incus admin init --auto
  systemctl --user restart bays-daemon
  ```

---

## 5. Jobs 24/7, Push Notification ke iPhone (Telegram / ntfy), & Tahan Mati Lampu

Karena aplikasi iOS sideload (Apple ID gratis / AltStore) tidak diberikan entitlement berbayar APNs oleh Apple:
1. Semua cron & job 24/7 disimpan tahan-crash di **SQLite WAL** (`~/.local/share/bays-daemon/bays.db`) lengkap dengan `action_ledger` dan `reconcile_stale_leases()`.
2. Untuk menerima push notifikasi real-time saat layar iPhone terkunci, buka **Jobs 24/7 -> Atur Notifikasi 24/7** di `bays.Ai` lalu isi:
   - **Telegram Bot Token + Chat ID** (push instan via aplikasi resmi Telegram iOS), dan/atau
   - **ntfy** (aplikasi resmi ntfy iOS dengan deep-link `baysai://job/<id>`).
3. **Tips Tahan Mati Lampu:** Masuk ke BIOS/UEFI PC Ubuntu dan setel **`Restore on AC Power Loss = Power On`**. Begitu listrik menyala kembali, Ubuntu otomatis booting dan `systemd` langsung menyalakan ulang `tailscaled`, `ollama`, dan `bays-daemon`.

---

## 6. Konektor Gmail Permanen (Tanpa Kedaluwarsa OAuth 7 Hari)

1. Aktifkan Verifikasi 2 Langkah di akun Google kamu -> buka **Sandi Aplikasi (App Passwords)** -> buat sandi 16 huruf untuk Mail.
2. Di aplikasi `bays.Ai`, buka **Pengaturan > Katalog Konektor 1-Klik > Gmail (via PC Ubuntu Daemon)** -> masukkan alamat Gmail dan 16 karakter App Password tersebut.
3. Kredensial disimpan lokal terproteksi di PC Daemon dan siap diakses lewat tool `gmail_pc`.
