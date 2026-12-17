# bays.Ai v3.0 — Aplikasi iOS AI Agent Pribadi + Otak 24/7 PC Ubuntu

Aplikasi AI Agent native iPhone (**SwiftUI iOS 17+, Swift 5.9, NOL dependensi SPM, nol entitlement berbayar**) yang dibangun khusus untuk Bayu: gratis jalan dari detik pertama, full custom tampilan & parameter, punya **Smart Privacy Gate**, **Memori 5 Lapis**, **Panggilan Suara 2-Arah + Avatar 60fps**, **Multi-Agent Paralel**, **MCP 2-Arah**, serta terhubung ke **PC Ubuntu Daemon 24/7**.

---

## Fitur Utama v3.0

1. **Model Gratis Bawaan + Smart Privacy Router + Health Dashboard**
   - Mode bawaan **✦ Gratis (Otomatis)** keyless dengan rantai fallback multi-provider (Kilo, OVH Zero-Retention EU, LLM7), circuit breaker sadar `Retry-After`, dan TTFT watchdog 15 detik (hanya fallback sebelum token pertama).
   - **Privacy Gate per Chat (`Publik` / `Personal` / `Secret`)**: chat berstatus **🔒 Secret** diblokir keras dari gateway gratis publik dan hanya boleh menuju **Ollama Lokal di PC Ubuntu** atau **Use Model API milikmu**. Dilengkapi pemindai rahasia (`sk-`, `ghp_`, private key, hingga **seed phrase 12/24 kata**).
   - **Health Dashboard Provider** di Pengaturan untuk memantau status circuit breaker & uji latensi.

2. **Memori Sejati 5 Lapis (`Fakta`, `Orang`, `Proyek`, `Preferensi`, `Episode`)**
   - Tambah, edit, pin, ubah sensitivitas (`Secret` tidak pernah bocor ke cloud gratis), dan cari teks instan.
   - **Impor Markdown (`MEMORY.md` / `USER.md`)** dengan penyaring pola secret otomatis & deduplikasi.
   - Injeksi memori relevan ke system prompt dengan batas karakter custom, ekspor JSON/Markdown, & sinkronisasi dengan SQLite FTS5 di PC Daemon.

3. **Panggilan Suara Dua Arah & Avatar Animatif 60fps**
   - STT on-device (`SFSpeechRecognizer` `id-ID`) dengan auto-endpointing jeda bicara + opsi Cloud STT (**Groq Whisper Turbo** / **Gemini Audio**) otomatis saat key tersedia di Keychain.
   - TTS `AVSpeechSynthesizer` suara Bahasa Indonesia (pilihan voice, rate, pitch custom) + opsi Cloud TTS (**Gemini TTS** / **OpenAI TTS**) dengan fallback instan ke on-device.
   - **Barge-in** (ketuk avatar atau mulai bicara memutus TTS) + **Avatar 2D `Canvas` + `TimelineView` 60fps** dengan lip-sync mengikuti amplitudo audio.

4. **Multi-Agent Ringan ("Tim Agent") & Self-Improvement (Halaman Evaluasi)**
   - Mode **Tim Agent** menjalankan hingga 3 sub-agent spesialis paralel (`🔎 Riset`, `💻 Coder`, `🛡️ Reviewer`) dengan model sama/berbeda per peran, batas langkah & token custom, serta kartu progres live.
   - Halaman **Evaluasi**: log keberhasilan/gagal tool & rating 👍/👎 jawaban, tombol **"Minta Agent Meninjau"** yang membuat usulan perbaikan prompt/skill untuk **disetujui manual** lengkap dengan **Rollback 1-Tap**.

5. **Katalog Konektor Satu-Klik, MCP 2-Arah & Marketplace SHA-256**
   - Katalog 1-klik: **GitHub PAT**, **Telegram Bot**, **Notion**, **Discord**, **Kalender & Reminder Apple EventKit** native, serta **Gmail IMAP/SMTP via PC Daemon** (App Password, bebas expired 7 hari). Semua token disimpan di **Keychain**.
   - **MCP Client Hub** (`tools/list` otomatis masuk ke agent) + **MCP Inbound Server Lokal (`NWListener` port 8765)** lengkap dengan QR Pairing, config OpenCode/Claude, izin 3-tingkat, approval 60 detik, keep-awake OLED dimmer, dan **Panic Kill Switch**.
   - **Marketplace Skill & Tool Lokal**: pasang paket Skill + JavaScriptCore Tool 1-tap, impor URL JSON custom, verifikasi integritas **SHA-256 (`CryptoKit`)**, dialog Permission Manifest, dan terbitkan paket JSON.

6. **Terminal Lokal, Remote PC Ubuntu, VM Incus/Docker, Jobs 24/7 & Offline Sync**
   - **Tab Terminal Lokal**: mini-shell workspace sandbox (`ls`, `tree`, `grep`, `find`, `jq`, `curl`, `sha256`, pipe `|`, redirect `>`, `&&`, `agent ask`) + mode **JavaScriptCore REPL (`js>`)**.
   - **Tab PC Saya & Tab VM**: status CPU/RAM/disk/uptime, Terminal Remote **WebSocket PTY** (extra keys `Esc`/`Ctrl`/`Tab`/Panah), File Browser PC, Screenshot PC, Ollama Manager, orkestrasi **Incus (KVM/LXC) & Docker**, dan **Sandbox Sekali Pakai**.
   - **Jobs 24/7 (`pc-daemon/`)**: cron tahan-crash di SQLite WAL + notifikasi **Telegram Bot / ntfy**.
   - **Mode Offline & Backup E2E**: antrean **Offline Outbox** terkirim otomatis saat sinyal kembali, ekspor/impor seluruh data app dalam 1 file JSON (opsional enkripsi **AES-256-GCM**), dan backup 1-tap ke PC.

7. **Full Custom UI (`ThemeConfig`) & Data v1 Aman**
   - Warna hex custom + `ColorPicker`, background solid/gradien/wallpaper foto (blur + dim), tipografi, radius & lebar bubble, composer floating/docked, 6 preset tema + simpan/impor/ekspor JSON, dan pengatur urutan/visibilitas **Tab Bar Custom**.
   - Decoder toleran penuh: update dari v1/v2 ke **`bays.Ai 3.0`** tidak pernah me-reset chat, API key Keychain, atau pengaturan lama.

---

## Cara Build IPA (GitHub Actions / Mac)

1. Push isi folder `app/` ke repositori GitHub -> jalankan workflow **Build IPA** (`macos-15`).
2. Unduh artifact `MandyAgent-unsigned-ipa`, ekstrak `MandyAgent-unsigned.ipa`, lalu install melalui **AltStore / SideStore** (nama tampil di layar iPhone: **`bays.Ai`** v3.0, Bundle ID tetap `com.bayybays.mandyagent`).
3. Untuk memasang daemon PC Ubuntu 24/7, lihat panduan lengkap di [`pc-daemon/README-PC.md`](pc-daemon/README-PC.md).
