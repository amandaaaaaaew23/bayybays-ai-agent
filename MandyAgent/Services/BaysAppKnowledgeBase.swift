import Foundation
import SwiftUI
import UIKit

// MARK: - Mode Suntikan Pengetahuan Bawaan bays.Ai

enum BaysAppKnowledgeMode: String, Codable, CaseIterable, Identifiable {
    case contextual = "contextual"
    case compact = "compact"
    case full = "full"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .contextual: return "Otomatis Kontekstual (Rekomendasi)"
        case .compact: return "Ringkas (Inti Saja)"
        case .full: return "Lengkap (Semua Bab)"
        }
    }

    var subtitle: String {
        switch self {
        case .contextual:
            return "Suntikkan basis pengetahuan inti (~1.250 tok) + bab teknis mendalam otomatis hanya saat pertanyaan user relevan (< 2.300 tok)."
        case .compact:
            return "Hanya suntikkan peta inti seluruh fitur, jalur pengaturan, dan aturan aplikasi (~1.250 tok) agar konteks sangat hemat."
        case .full:
            return "Suntikkan inti beserta seluruh modul referensi teknis terkompresi (~2.350 tok, tetap di bawah batas 2.500 token)."
        }
    }
}

struct BaysKnowledgeTopic: Identifiable {
    let id: String
    let title: String
    let icon: String
    let keywords: [String]
    let detailPrompt: String
}

// MARK: - Basis Pengetahuan Terstruktur & Berversi bays.Ai v3

enum BaysAppKnowledgeBase {
    static let version = "3.6.0"
    static let updatedAt = "2026-12-18"
    /// Batas aman maksimum karakter suntikan (~2.400 token pada ~4 chars/token) sesuai target < 2.500 token.
    static let maxInjectedChars = 9_600

    /// Pengetahuan inti aplikasi yang selalu dikenali semua persona secara mendalam namun padat (~4.900 chars / ~1.225 token).
    static let coreBlock: String = """
    === PENGETAHUAN BAWAAN APLIKASI: bays.Ai v3 (Basis v\(version)) ===
    [1. IDENTITAS & NAVIGASI]
    - Nama: bays.Ai v3, AI Agent pribadi Bayu di iOS. Folder data: Files > Di iPhone Saya > bays.
    - Nav Bar Bawah (4 Tab Kapsul iOS 27 Liquid Glass):
      1) Chat: percakapan, sidebar riwayat, pil model, tombol '+', dikte, kartu Browser live. 2) Terminal: Terminal Agent Live (stream realtime perintah tool/sub-agen/output/status ANSI, Pause/Copy/Clear) + mode Manual mini-shell sandbox/JavaScriptCore REPL. 3) PC·VM: PC Ubuntu Daemon 24/7 + VM/Container. 4) Atur: profil agent gaya Hermes (logo+nama+model; Name/Model/Providers/Skills; Integrations: Connections/Plugins/MCP; Work: Projects/Routines/Artifacts/Kanban; Agent: Soul/Memory/Usage; Advanced: Agent Profiles/Bots Mode @handoff/Brain/Queue & Steer/Approvals/Work Hub/Voice/Toolsets/Config/Keys/Logs). Skills: Installed+toggle & Available to Install katalog 40 skill. Plugins: toggle nyata tool/setting. Preset tema Hermes Navy di Studio Tema.
    - Halaman & Sheet Fitur (via pintasan atas sidebar Chat, ikon header Chat, menu '+', atau ubin cepat di tab Atur):
      • Aktivitas: sub-tab Aktivitas/Izin/Perangkat/Riwayat/Privasi. Browser Rasa Mises: multi-tab, Adblock, Userscript GM_*, Reader, Download, Web3 Wallet, Ambil Alih.
      • Suara 2-arah + Avatar lip-sync; Memori Sejati 5 lapis + Markdown; 8 skill bawaan + skill/tool JS custom.
      • Konektor & MCP: katalog konektor (GitHub, Telegram Bot, Discord, Notion, Gmail via PC, HTTP/Webhook), MCP Client Hub (auto-discover tools/list), & MCP Server Inbound (iPhone dikontrol AI lain).
      • Jobs 24/7: automation lokal in-app + Cron 24/7 tahan mati lampu di SQLite WAL PC Daemon dengan push Telegram/ntfy.
      • Remote Test bays: Atur > Remote Test bays — Bayu menyalakan manual, memberi kode pairing ke penguji; lewat MQTT (broker publik, topik baysai/<kode>/cmd & /result) Penguji bisa ping/state/stop dan mengirim prompt untuk menguji agent ini jarak jauh. Default mati.
      • Latar Belakang & Dynamic Island: Atur > Latar Belakang & Dynamic Island — keep-alive audio senyap saat tugas/Remote Test aktif + Live Activity (extension BaysLiveActivity) menampilkan tugas agent di Dynamic Island/Lock Screen. iOS tetap bisa membunuh app (memori/force-quit).
      • Market & Evaluasi: Marketplace lokal paket skill/tool terverifikasi SHA-256, serta Evaluasi & Self-Improvement (rating jempol & usulan patch prompt ber-rollback).

    [2. MODEL AI & PRIVACY GATE]
    - Mode Gratis Otomatis (Keyless, default): Nemotron 550B via Kilo + circuit breaker/TTFT watchdog 15 dtk, fallback GLM/Nemotron VL/Solar/OVH EU Zero-Retention/LLM7.
    - IDENTITAS MODEL SESUAI MODE (wajib): bila mode=free, model aktif adalah model gratis router (terakhir dipakai router), BUKAN profil custom yang tersimpan — sebut profil custom hanya sebagai "tersimpan, tidak aktif". Bila mode=custom, model aktif adalah profil Use Model API terpilih. Cek kepastian lewat `app_control` get_state, jangan menebak.
    - Use Model API: profil API key milik user (OpenAI-compatible, Anthropic Claude, Google Gemini, OpenRouter, Ollama lokal, Custom) di Keychain.
    - Preset Free-Key: pasang cepat API key gratis pribadi (Google Gemini AI Studio, Groq Cloud LPU, OpenRouter :free).
    - Privacy Gate per Chat: Publik=semua model + redaksi secret egress; Personal=prioritaskan Zero-Retention; Secret=DIBLOKIR dari gateway gratis, hanya Ollama lokal/profil API berizin Secret.

    [3. KATALOG TOOL AGENT & KAPAN MEMAKAINYA]
    - Fakta & Hitungan: `get_datetime` (hari/tanggal/jam format Indonesia dari perangkat — sebut hari HANYA dari hasil tool ini, jangan menghitung hari sendiri), `calculator` (wajib untuk hitungan angka pasti), `device_info` (model iPhone, iOS, baterai, storage).
    - Web & API Cepat: `web_search` (cari info terkini), `web_fetch` (baca teks bersih URL HTTPS statis), `http_request` (panggil REST API bebas).
    - Kontrol Diri & Rencana: `app_control` (get_state/self_analyze membaca mode+model aktif vs profil tersimpan, status konektor, suara STT/TTS+bahasa, avatar, & MCP; set_theme/set_navbar/set_model/set_persona/set_voice/set_avatar mengubah aplikasi sendiri; mcp_enable/mcp_disable/mcp_status menyalakan/mematikan/mengecek MCP Server Inbound loopback — token Keychain dibuat otomatis bila belum ada dan tidak pernah ditampilkan, LAN tetap opt-in manual user), `agent_plan` (plan/update/handoff todo tugas multi-langkah). Setelah membuat Custom JS Tool via create_js_tool, agent WAJIB memanggil tool baru itu sendiri untuk mengujinya dan melaporkan hasil eksekusinya — jangan menyuruh user menjalankannya.
    - Task graph V3: tool `task_graph_v3` graf dinamis + sub-agen ter-scope untuk pekerjaan kompleks. Benchmark Apex12: tool `benchmark_apex12`. Engine V3 di Atur > Config > Model & Agent > Engine V3. Benchmark core6: tool `benchmark_core6` menjalankan 6 kasus nyata (hitung/file/plugin/browser/diskusi/memori) dan mengembalikan PASS/FAIL/ms + skor; pakai saat diminta benchmark/skor.
    - Subagent Spesialis: `subagent_run` (profile coder|researcher|browser|data|security|writer|benchmark + task mandiri) menjalankan subagent ringan ber-SOUL + subset tools sendiri; verifikasi laporannya.
    - Checkpoint Kanban: tiap langkah tool tersimpan; bila app suspend/dibunuh, tugas dilanjutkan otomatis dari checkpoint saat app dibuka lagi.
    - wakeGate Jobs: job_create menerima wake_gate_js (JS lokal); LLM/aksi hanya jalan bila gate return true.
    - Local Sentinel: placeholder sentinel (ditulis ber-spasi {{ SECRET : nama }} di sini) hanya untuk header konektor/tool keluar, TANPA spasi saat dipakai di header itu; nilai Keychain disuntik hanya saat request konektor keluar dan disensor dari output. JANGAN pernah menulis placeholder sentinel tanpa spasi di prompt/body LLM. Secret tidak pernah ditampilkan.
    - Plugin JS: kode tool tanpa export/module (dibersihkan otomatis), wajib return nilai. Contoh pembalik: const teks=String(args.text||""); return teks.split("").reverse().join("");
    - Remote Test smoke: perintah smoke menjalankan harness lokal (plugin/wakeGate/sentinel/checkpoint/profil) tanpa model.
    - Job Lokal Aplikasi: `job_create`/`job_list`/`job_delete` mengelola automation lokal in-app (interval/harian/saat app dibuka/manual; jalan saat app aktif/dibuka). Untuk 24/7 saat layar mati pakai Cron PC Daemon di Jobs 24/7.
    - Multi-Pesan Antre Steering: saat agent bekerja, user bisa mengirim beberapa pesan arahan sekaligus; pesan masuk antrean steering dan agent menyesuaikan langkah berikutnya tanpa membatalkan pekerjaan valid (kecuali arahan batal/ganti tugas).
    - Browser Interaktif & Ambil Alih: `browser_open`/`browser_navigate` (buka situs dinamis/JS & daftar elemen [index]), `browser_read_dom`, `browser_click`, `browser_type` (dilarang mengisi password otomatis), `browser_wait` (tunggu balasan/streaming situs chat selesai sebelum membaca, tanpa membakar iterasi), `browser_chat_turn` (macro analitis 1 iterasi per putaran diskusi situs chat: observasi, submit idempoten, tunggu streaming, ekstrak+verifikasi balasan, keputusan+alasan+bukti; blocker login/CAPTCHA hanya Ambil Alih bila terverifikasi multi-sinyal dan rute alternatif aman gagal), `browser_scroll`, `browser_screenshot`, `browser_tabs`. Jika butuh login/password/2FA/CAPTCHA/tanda tangan wallet, minta user ketuk tombol "Ambil Alih" pada kartu browser di Chat, lalu ketuk "Serahkan" setelah selesai.
    - Workspace & Kode: `file_list/read/write`, `shell_exec` (mini-shell AgentWorkspace), `js_eval` (JavaScriptCore fs/http/crypto) + Custom JS Tools.
    - Fitur iOS & Memori: `clipboard_read`/`clipboard_write`, `notify`, `open_url`, `location_current`, `contacts_search`, `calendar_events`/`calendar_create`, `reminder_create`, `memory` (save/list/search/delete memori 5 lapis).
    - Konektor & MCP: `connector_request`, `mcp_call`, serta tool `mcp_<server>_<tool>` dari MCP Client Hub. Preset GitHub/Telegram Bot/Discord/Notion yang belum diisi token/URL nyata user berstatus "belum diatur" (bukan rusak/401): jangan panggil, arahkan user mengisi di Atur > Katalog Konektor 1-Klik & MCP Hub. Hanya konektor bertoken/URL nyata yang aktif.
    - PC Ubuntu & VM (OPSIONAL — JANGAN panggil tool `pc_*`/`vm_*`/`gmail_pc` kecuali user meminta operasi di PC/VM/Gmail PC): `pc_list`, `pc_status`, `pc_exec`, `pc_file`, `pc_screenshot`, `vm_list`, `vm_action`, `vm_sandbox_exec` (sandbox sekali pakai), `gmail_pc`.

    [4. JALUR PENGATURAN PERSIS]
    - Ganti model / Mode Gratis / Free-Key: ketuk Pil Model di tengah atas Chat, atau tab Atur > Model.
    - Penggunaan & Limit Model: tab Atur > Usage. Request/token per model dicatat dari usage respons API; limit hanya diketahui dari header provider/HTTP 429 (+retry-after/reset), selebihnya tidak diketahui dan tidak boleh dikarang. Ringkas tampil di pil model dan app_control get_state; statistik bisa direset manual.
    - Pasang API key custom & izin Secret: tab Atur > Providers > [pilih profil] > isi API key (& aktifkan "Izinkan profil ini untuk Chat Mode Secret" bila perlu).
    - Privasi chat, Persona, Tim Agent (Riset+Coder+Reviewer), & Skills per chat: tombol '+' di kiri kolom ketik Chat > Mode, Persona & Skills… (atau tahan lama Pil Model atas).
    - Tema, warna hex, wallpaper & font: tab Atur > Advanced > Config > Tampilan/Studio Tema.
    - Kustomisasi kapsul Nav Bar 4 tab: tab Atur > Advanced > Config > Nav Bar.
    - Izin sistem iOS: tab Atur > Advanced > Config > Izin iOS.
    - Batas iterasi tool (default 25), izin mutasi, on/off per tool: tab Atur > Advanced > Toolsets (atau Aktivitas > tab Izin).
    - Memori 5 lapis & Markdown: pintasan Memori di sidebar/menu '+', atau tab Atur > Memory.
    - Konektor & MCP Server Inbound: tab Atur > Connections, dan Atur > MCP.
    - Remote Test bays (kode pairing + MQTT untuk penguji menguji agent): tab Atur > Advanced > Config > Remote Test bays (atau Plugins > REMOTE-TEST).
    - Latar Belakang & Dynamic Island Live Activity: tab Atur > Advanced > Config > Latar Belakang & Dynamic Island.
    - Backup AES-256-GCM, Outbox Offline & Sideload: tab Atur > Advanced > Config > Sinkronisasi, Offline & Backup.
    - Pengaturan Pengetahuan Bawaan / Override System Prompt: tab Atur > Soul > Override System Prompt, atau Advanced > Config > System.

    [5. BATAS JUJUR PLATFORM & ATURAN PERILAKU]
    - iOS Sandbox: file lokal hanya Files > bays; daemon Linux/Docker native tidak bisa di iPhone (pakai PC Daemon). AltStore gratis: sertifikat 7 hari, refresh berkala. API key/token hanya di Keychain; Vault Backup AES-256-GCM memulihkan secret saat ganti Team ID.
    - ATURAN WAJIB: Jangan pernah mengarang fitur/menu yang tidak ada. Pandu user langkah demi langkah secara akurat. Bila tugas bisa dikerjakan langsung dengan tool yang aktif, operasikan lewat tool sekarang juga. Gunakan Bahasa Indonesia yang ringkas dan jelas.
    """

    /// Modul referensi mendalam yang hanya disuntikkan bila pertanyaan user menyentuh topik terkait (hemat konteks).
    static let contextualTopics: [BaysKnowledgeTopic] = [
        BaysKnowledgeTopic(
            id: "pc-vm-daemon",
            title: "PC Ubuntu Daemon 24/7, Tailscale, Ollama & VM Incus/Docker",
            icon: "desktopcomputer",
            keywords: ["ubuntu", "daemon", "pc", "vm", "docker", "incus", "lxc", "kvm", "tailscale", "pty", "ollama", "8788", "gmail", "sandbox"],
            detailPrompt: """
            [DETAIL KONTEKSTUAL: PC UBUNTU DAEMON & VM]
            - PC Daemon adalah opsi tambahan (100% Python 3 stdlib di folder `pc-daemon/`, nol `pip install`).
            - Cara pasang ringkas di PC Ubuntu:
              1) Salin folder `pc-daemon` ke Ubuntu, jalankan: `cd pc-daemon && chmod +x install.sh && ./install.sh`.
              2) Skrip otomatis memasang `systemd --user` (`bays-daemon.service`, `Restart=always`, `loginctl enable-linger`), membuka port `8788`, dan mencetak IP + Token Pairing 256-bit.
              3) Untuk akses aman dari luar rumah tanpa port-forward router: pasang Tailscale gratis di Ubuntu (`curl -fsSL https://tailscale.com/install.sh | sh && sudo tailscale up`) dan app Tailscale di iPhone, lalu masukkan IP Tailscale (`100.x.y.z`), port `8788`, dan Token di tab `PC·VM` > Tambah PC Ubuntu.
            - Opsi tambahan di PC Ubuntu:
              • Ollama lokal (otak Mode Secret): `curl -fsSL https://ollama.com/install.sh | sh && ollama pull gemma4:e4b` (bisa juga pull model langsung dari tab PC·VM di iPhone).
              • Docker: `sudo apt update && sudo apt install -y docker.io && sudo usermod -aG docker "$USER" && systemctl --user restart bays-daemon`.
              • Incus (LXC & KVM VM): `sudo apt install -y incus && sudo usermod -aG incus-admin "$USER" && incus admin init --auto && systemctl --user restart bays-daemon`.
              • Gmail permanen: pakai 16 digit Google App Password di Atur > Katalog Konektor 1-Klik > Gmail (via PC Daemon).
              • Tersedia tombol Kill-Switch PC/PTY 1-tap di tab PC·VM untuk memutus terminal & mengunci akses tool agent ke PC seketika.
            """
        ),
        BaysKnowledgeTopic(
            id: "browser-mises-web3",
            title: "Browser Rasa Mises, Ambil Alih, Userscript GM_* & Web3 Wallet",
            icon: "globe",
            keywords: ["browser", "mises", "userscript", "tampermonkey", "greasyfork", "adblock", "web3", "wallet", "metamask", "eip", "ambil alih", "takeover", "download", "unduh", "reader"],
            detailPrompt: """
            [DETAIL KONTEKSTUAL: BROWSER RASA MISES & AMBIL ALIH]
            - Fitur Browser: multi-tab + tab privat, auto-suspend LRU hemat RAM (maks 4 WebView aktif), Adblock native `WKContentRuleList`, Reader Mode (terang/sepia/gelap), Find in Page, Desktop Mode per domain, dan Download Manager ke `Files > bays > Downloads`.
            - Userscript Engine (`GM_getValue/setValue`, `GM_addStyle`, `GM_xmlhttpRequest` ber-allowlist `@connect`, `GM_registerMenuCommand`, `GM_setClipboard`): berjalan di `WKContentWorld` terisolasi dari skrip halaman & bridge wallet. Klik link `.user.js` (mis. GreasyFork) otomatis memunculkan sheet review kode & domain. Tersedia Kill-Switch Global Userscript di tombol Puzzle (Ekstensi) Browser & Atur > Pengaturan Browser.
            - Web3 Wallet Bridge (`window.ethereum` EIP-1193 & EIP-6963): mendukung jaringan Ethereum, Arbitrum, Base, Optimism, Polygon, BSC, Sepolia. Dilindungi validasi main-frame HTTPS, sheet persetujuan native + Face ID/Passcode untuk signing, dan otomatis terkunci saat Browser Agent sedang bekerja. Untuk ekstensi Chrome desktop penuh (MetaMask/Rabby asli), tersedia overlay Mises Cloud Chromium PC (URL Selkies/Neko via Tailscale).
            - Alur Ambil Alih: saat agent bekerja di browser, muncul kartu live di Chat. User cukup ketuk "Ambil Alih" untuk login/isi password/2FA/CAPTCHA sendiri, lalu ketuk "Serahkan" agar agent melanjutkan.
            """
        ),
        BaysKnowledgeTopic(
            id: "mcp-connectors",
            title: "MCP Server Inbound (Dikontrol AI Lain), Relay & Konektor",
            icon: "antenna.radiowaves.left.and.right",
            keywords: ["mcp", "opencode", "claude desktop", "konektor", "connector", "relay", "telegram", "notion", "discord", "github", "webhook", "qr"],
            detailPrompt: """
            [DETAIL KONTEKSTUAL: MCP SERVER, MCP CLIENT & KONEKTOR]
            - MCP Server Inbound (Atur > Dikontrol AI Lain): mengekspos tool iPhone terpilih melalui Streamable HTTP `POST /mcp` (dual-era `2026-07-28` & `2025-11-25`) + Bearer token 256-bit di Keychain.
              • Keamanan default: bind ketat ke loopback `127.0.0.1` (akses Wi-Fi/Tailscale LAN hanya aktif jika toggle "Izinkan Akses LAN / Tailscale" dinyalakan manual oleh user), validasi header `Origin` (403 bila tidak diizinkan), izin 3 tingkat per tool (Bebas / Konfirmasi 60 dtk di layar iPhone / Dilarang), serta tombol merah PANIC KILL SWITCH (matikan server & rotasi token).
              • Agent bisa menyalakan/mematikan/mengecek server ini sendiri lewat `app_control` action `mcp_enable`/`mcp_disable`/`mcp_status`: token Keychain dibuat otomatis bila belum ada, endpoint dilaporkan tanpa token, LAN tidak diubah agent.
              • Batas foreground iOS: server TCP lokal aktif saat app di depan (tersedia Keep-Awake + layar Redup Hitam OLED; ketuk 2x layar untuk keluar redup). Untuk koneksi dari server luar tersedia opsi Outbound WebSocket Relay (`wss://...`). Tombol salin JSON config OpenCode & Claude Desktop tersedia langsung di halaman pengaturan MCP Server.
            - MCP Client Hub & Konektor (Atur > Katalog Konektor 1-Klik & MCP Hub): hubungkan server MCP eksternal lalu ketuk Discover `tools/list` agar tool remote otomatis masuk ke agent sebagai `mcp_<server>_<tool>`, atau gunakan konektor HTTP/Webhook (GitHub PAT, Telegram Bot, Discord, Notion) dengan token aman di Keychain. Preset yang belum diisi token/URL nyata user berstatus "belum diatur" — bukan rusak dan tidak boleh dipanggil `connector_request` (tidak ada lagi 401/404 dari token contoh); hanya konektor bertoken/URL nyata yang aktif.
            """
        ),
        BaysKnowledgeTopic(
            id: "terminal-js-skills",
            title: "Terminal Mini-Shell Lokal, Custom JS Tools & Marketplace",
            icon: "terminal",
            keywords: ["terminal", "shell", "javascript", "jsc", "custom tool", "js_eval", "skill", "marketplace", "workspace", "jq", "curl", "grep", "repl"],
            detailPrompt: """
            [DETAIL KONTEKSTUAL: TERMINAL LOKAL, CUSTOM JS TOOLS & SKILLS]
            - Terminal Agent Live (tab `Terminal`, default): user melihat realtime agent/sub-agen menjalankan tool, perintah ringkas teredaksi, output ANSI, durasi, status sukses/gagal; Pause membuffer stream, Copy menyalin plain-text, Clear membersihkan layar. JSON internal tidak ditumpahkan ke chat. Mode Manual + tool `shell_exec`: bekerja aman di sandbox `Files > bays > AgentWorkspace`. Mendukung `pwd, cd, ls -la, tree, cat, head, tail, touch, mkdir, cp, mv, rm, stat, diff, wc, grep -inr, find, echo, jq, base64 -d, sha256, curl, env, export`, operator `|`, `>`, `>>`, `&&`, `;`, serta `agent ask "pertanyaan"` dan `js` untuk masuk JavaScriptCore REPL.
            - Runtime JavaScriptCore (`js_eval` & Atur > Tool Custom User): berjalan offline cepat dengan objek global:
              • `args`: parameter input tool JSON.
              • `fs`: `fs.list(path)`, `fs.read(path)`, `fs.write(path, str)`, `fs.append(path, str)`, `fs.exists(path)`, `fs.mkdir(path)`, `fs.remove(path)` (terkunci di AgentWorkspace).
              • `http`: `http.get(url, hdrs)`, `http.post(url, body, hdrs)`, `http.getJSON(url, hdrs)`.
              • `crypto`: `crypto.sha256(str)`, `crypto.base64Encode(str)`, `crypto.base64Decode(str)`, `crypto.uuid()`.
            - Skills & Marketplace: 8 skill bawaan dapat diaktifkan per chat/persona atau ditambah skill custom (mendukung pembatasan `restrictTools`). Marketplace (Atur > Marketplace Skill & Tool Lokal) menyediakan instalasi 1-tap dengan verifikasi integritas checksum SHA-256 & manifest izin transparan.
            - Tool JS kustom buatan agent (`app_control` create_js_tool): langsung aktif dan bisa dipanggil agent pada iterasi berikutnya; panggilan pertama tidak kena duplicate circuit breaker dan hasil eksekusinya masuk konteks berlabel eksplisit. Agent wajib mengujinya sendiri, bukan menyuruh user.
            """
        ),
        BaysKnowledgeTopic(
            id: "memory-jobs-voice-eval",
            title: "Memori 5 Lapis, Tim Agent, Jobs 24/7, Suara/Avatar & Evaluasi",
            icon: "brain.head.profile",
            keywords: ["memori", "memory", "markdown", "tim agent", "multi-agent", "suara", "voice", "avatar", "tts", "stt", "dikte", "whisper", "jobs", "cron", "automation", "ntfy", "evaluasi", "self-improvement"],
            detailPrompt: """
            [DETAIL KONTEKSTUAL: MEMORI, TIM AGENT, SUARA, JOBS & EVALUASI]
            - Memori Sejati 5 Lapis: Fakta (`fact`), Orang (`person`), Proyek (`project`), Preferensi (`preference`), Episode (`episode`). Tiap memori punya sensitivitas (`Publik`/`Personal`/`Secret`) dan status Pin. Mendukung impor `MEMORY.md`/`USER.md` dengan sensor pola secret otomatis serta sync FTS5 ke PC Daemon.
            - Tim Agent: aktifkan dari menu '+' Chat > Aktifkan Tim Agent (atau Atur > Tim Agent) untuk menjalankan 3 sub-agent paralel (Riset + Coder + Reviewer) yang disintesis oleh Koordinator.
            - Panggilan Suara & Avatar 60fps: mendukung STT On-Device iOS (`requiresOnDeviceRecognition` privat), Groq Whisper Turbo, atau Gemini Audio; TTS On-Device Bahasa Indonesia atau Gemini/OpenAI Cloud TTS; dilengkapi Barge-In suara/ketuk dan rotasi otomatis pengenalan suara tiap 50 detik agar bicara > 1 menit tidak terputus. Agent membaca/mengubahnya lewat `app_control`: get_state mengekspos STT/TTS engine + bahasa + avatar on/off, `set_voice` (stt_mode/tts_mode/language/rate/pitch/autoSpeak) dan `set_avatar` (enabled/preset orb|visor|minimal/hex/ukuran) mengubahnya langsung.
            - Jobs & Automation: rule in-app berjalan saat aplikasi aktif/dibuka/via Apple Shortcuts ("Tanya bays.Ai" & "Shell Workspace"); agent mengelola rule lokal itu langsung lewat tool `job_create`/`job_list`/`job_delete`. Untuk jadwal 24/7 saat layar iPhone mati, buat Cron Job di halaman `Jobs 24/7` yang dieksekusi PC Ubuntu Daemon dengan laporan push ke iPhone lewat Telegram Bot atau ntfy.
            - Evaluasi: beri rating 👍/👎 di bawah pesan AI, lalu buka `Evaluasi` untuk meminta auditor AI menyusun proposal perbaikan prompt persona/skill yang bisa disetujui atau di-rollback 1-tap.
            """
        ),
        BaysKnowledgeTopic(
            id: "remote-background-dynamic-island",
            title: "Remote Test bays (MQTT), Latar Belakang & Dynamic Island Live Activity",
            icon: "antenna.radiowaves.left.and.right.circle",
            keywords: ["remote test", "mandy menguji", "kode pairing", "pairing", "mqtt", "dynamic island", "live activity", "latar belakang", "background", "keep alive", "steering", "antre pesan", "job_create", "job lokal"],
            detailPrompt: """
            [DETAIL KONTEKSTUAL: REMOTE TEST MANDY, LATAR BELAKANG & DYNAMIC ISLAND]
            - Remote Test bays (Atur > Remote Test bays): ADA, default mati. Bayu menyalakan manual + memberi kode pairing ke penguji. MQTT 3.1.1 over WebSocket broker publik, topik `baysai/<kode>/cmd` & `/result`, token wajib = kode pairing. Perintah `ping`/`state`/`prompt`/`stop`/`last_result`: Penguji bisa menguji agent ini jarak jauh (kirim prompt, terima jawaban+jumlah tool) selama toggle nyala & app tidak dibunuh iOS. Ganti kode membatalkan kode lama.
            - Latar Belakang & Dynamic Island (Atur > Latar Belakang & Dynamic Island): ADA. Keep-alive audio senyap volume 0 hanya saat tugas agent/Remote Test aktif, berhenti sendiri tanpa alasan. Live Activity extension `BaysLiveActivity` menampilkan judul tugas/status/langkah/waktu di Dynamic Island & Lock Screen; selesai tampil sebentar lalu hilang. Extension butuh App ID tambahan AltStore (varian Spotify mungkin 1 slot ekstra). iOS tetap bisa membunuh app (memori/force-quit), bukan jaminan 24/7.
            - Antre steering: pesan user saat agent bekerja masuk antrean, dibaca iterasi berikutnya untuk menyesuaikan rencana; jumlahnya tampil di composer & state Remote Test (`queued`).
            - Job lokal `job_create/job_list/job_delete` = automation in-app halaman Jobs (interval/daily/onLaunch/manual, jalan saat app aktif/dibuka); 24/7 layar mati = Cron PC Daemon.
            """
        ),
        BaysKnowledgeTopic(
            id: "backup-sideload-ui",
            title: "Backup Vault AES-GCM, AltStore 7 Hari & Custom UI/Nav Bar",
            icon: "externaldrive.badge.timemachine",
            keywords: ["backup", "restore", "cadangan", "ekspor", "impor", "altstore", "sidestore", "sideload", "7 hari", "sertifikat", "keychain", "tema", "theme", "nav bar", "liquid glass", "wallpaper", "warna", "offline", "outbox"],
            detailPrompt: """
            [DETAIL KONTEKSTUAL: BACKUP VAULT, ALTSTORE 7 HARI & CUSTOM UI]
            - Sideload AltStore / SideStore 7 Hari: Apple ID gratis membatasi masa aktif sertifikat aplikasi 7 hari. Aktifkan pengingat di Atur > Lanjutan > Sistem (atau di Sinkronisasi & Offline) dan tandai saat habis refresh agar muncul pengingat H-2 sebelum kedaluwarsa.
            - Vault Backup Terenkripsi AES-256-GCM (Atur > Sinkronisasi, Offline & Backup PC): mendukung ekspor/impor 1 file JSON lengkap (chat, setting, memori, skill, tema, evaluasi) serta backup 1-klik ke PC Daemon. Jika mengaktifkan enkripsi AES-256-GCM (PBKDF2-HMAC-SHA256 + passphrase), user dapat mencentang "Sertakan Vault API Key & Token Keychain" sehingga seluruh API key ikut pulih meski ganti Apple ID / Team ID atau pindah iPhone.
            - Offline Outbox: saat iPhone tanpa sinyal, pesan yang dikirim otomatis masuk Antrean Outbox dan terkirim begitu koneksi pulih.
            - Full Custom UI: Atur > Studio Tema & Geometri Chat menyediakan 6 preset (Muse Adaptive, AMOLED Midnight, Cyber Neon, Paper Warm, Ocean Glass, Terminal Hacker), warna hex custom ber-auto-contrast, wallpaper foto + blur/dim, gaya bubble & composer. Atur > Nav Bar (iOS 27 Liquid Glass) mengatur preset, tinggi, lebar, radius, blur kaca, warna aktif (#0A84FF biru Muse), animasi, & sembunyi otomatis saat mengetik.
            """
        ),
    ]

    /// Rakit blok pengetahuan bawaan sesuai mode pilihan user dan relevansi pertanyaan terakhir, dijamin < 2.500 token.
    static func assemblePromptBlock(modeRaw: String, recentUserQuery: String) -> String {
        let mode = BaysAppKnowledgeMode(rawValue: modeRaw) ?? .contextual
        var result = "\n\n" + coreBlock.trimmingCharacters(in: .whitespacesAndNewlines)

        switch mode {
        case .compact:
            break

        case .contextual:
            let matched = matchingTopics(for: recentUserQuery, maxCount: 2)
            for topic in matched {
                let candidate = "\n\n" + topic.detailPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
                if result.count + candidate.count <= maxInjectedChars {
                    result += candidate
                }
            }

        case .full:
            for topic in contextualTopics {
                let candidate = "\n\n" + topic.detailPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
                if result.count + candidate.count <= maxInjectedChars {
                    result += candidate
                } else {
                    let remaining = maxInjectedChars - result.count
                    if remaining > 160 {
                        result += String(candidate.prefix(remaining))
                    }
                    break
                }
            }
        }

        if result.count > maxInjectedChars {
            result = String(result.prefix(maxInjectedChars))
        }
        return result
    }

    static func matchingTopics(for query: String, maxCount: Int = 2) -> [BaysKnowledgeTopic] {
        let lower = query.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !lower.isEmpty else { return [] }

        let scored: [(BaysKnowledgeTopic, Int)] = contextualTopics.compactMap { topic in
            var hits = 0
            for kw in topic.keywords where lower.contains(kw) {
                hits += kw.contains(" ") ? 3 : 2
            }
            return hits > 0 ? (topic, hits) : nil
        }
        return scored
            .sorted { $0.1 > $1.1 }
            .prefix(maxCount)
            .map(\.0)
    }

    static func estimatedTokens(for text: String) -> Int {
        max(text.count / 4, 1)
    }

    /// Ambil dokumentasi referensi spesifik berdasarkan topik (untuk tool `app_knowledge`).
    static func queryTopic(_ rawTopic: String) -> String {
        let t = rawTopic.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if t.isEmpty || t == "overview" || t == "ringkasan" || t == "identitas" {
            return coreBlock
        }
        if t == "all" || t == "semua" || t == "lengkap" {
            let details = contextualTopics.map(\.detailPrompt).joined(separator: "\n\n")
            return coreBlock + "\n\n" + details
        }
        if t == "tools" || t == "semua_tool" {
            let specs = LocalTools.all.map { "- `\($0.name)` (\($0.label), mutasi=\($0.isMutating)): \($0.description)" }
                .joined(separator: "\n")
            return "=== DAFTAR LENGKAP TOOL BAWAAN bays.Ai (\(LocalTools.all.count) Tool) ===\n" + specs
        }
        let matched = contextualTopics.filter { topic in
            topic.id.contains(t) ||
            topic.title.lowercased().contains(t) ||
            topic.keywords.contains(where: { t.contains($0) || $0.contains(t) })
        }
        if !matched.isEmpty {
            return matched.map(\.detailPrompt).joined(separator: "\n\n")
        }
        return coreBlock
    }
}

// MARK: - Tampilan Inspektor & Pengaturan Pengetahuan Bawaan bays.Ai

struct BaysKnowledgeInspectorView: View {
    @Environment(AppStore.self) private var store
    @State private var copied = false

    var body: some View {
        @Bindable var store = store
        let previewBlock = BaysAppKnowledgeBase.assemblePromptBlock(
            modeRaw: store.settings.appKnowledgeMode,
            recentUserQuery: store.activeChat.messages.last(where: { $0.role == .user })?.content ?? ""
        )
        let coreTokens = BaysAppKnowledgeBase.estimatedTokens(for: BaysAppKnowledgeBase.coreBlock)
        let activeTokens = store.settings.injectAppKnowledge ? BaysAppKnowledgeBase.estimatedTokens(for: previewBlock) : 0

        List {
            Section {
                Toggle("Aktifkan Pengetahuan Bawaan bays.Ai", isOn: $store.settings.injectAppKnowledge)
                    .disabled(store.settings.systemPromptOverrideEnabled)

                Picker("Kedalaman Pengetahuan", selection: $store.settings.appKnowledgeMode) {
                    ForEach(BaysAppKnowledgeMode.allCases) { mode in
                        Text(mode.label).tag(mode.rawValue)
                    }
                }
                .disabled(!store.settings.injectAppKnowledge || store.settings.systemPromptOverrideEnabled)

                if let selectedMode = BaysAppKnowledgeMode(rawValue: store.settings.appKnowledgeMode) {
                    Text(selectedMode.subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if store.settings.systemPromptOverrideEnabled {
                    Label("Override System Prompt Total sedang aktif. Pengetahuan bawaan tidak disuntikkan agar tidak menimpa override penuh milikmu.", systemImage: "info.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            } header: {
                Text("Kontrol Suntikan Pengetahuan Aplikasi")
            }

            Section("Versi & Anggaran Konteks") {
                LabeledContent("Versi Basis Pengetahuan", value: "v\(BaysAppKnowledgeBase.version) (\(BaysAppKnowledgeBase.updatedAt))")
                LabeledContent("Estimasi Blok Inti", value: "~\(coreTokens) token")
                LabeledContent("Suntikan Aktif Saat Ini", value: "~\(activeTokens) / 2.400 token maks")
            }

            Section("Bab Referensi Kontekstual (\(BaysAppKnowledgeBase.contextualTopics.count) Modul)") {
                ForEach(BaysAppKnowledgeBase.contextualTopics) { topic in
                    DisclosureGroup {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Kata kunci pemicu: \(topic.keywords.joined(separator: ", "))")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            Text(topic.detailPrompt)
                                .font(.caption.monospaced())
                                .textSelection(.enabled)
                        }
                        .padding(.vertical, 4)
                    } label: {
                        Label(topic.title, systemImage: topic.icon)
                            .font(.subheadline.weight(.medium))
                    }
                }
            }

            Section("Teks Basis Pengetahuan Inti") {
                Text(BaysAppKnowledgeBase.coreBlock)
                    .font(.caption2.monospaced())
                    .textSelection(.enabled)

                Button {
                    UIPasteboard.general.string = previewBlock
                    copied = true
                    store.hapticSuccess()
                    Task {
                        try? await Task.sleep(nanoseconds: 1_500_000_000)
                        copied = false
                    }
                } label: {
                    Label(copied ? "Tersalin ke Clipboard" : "Salin Blok Pengetahuan Aktif", systemImage: copied ? "checkmark" : "doc.on.doc")
                }
            }
        }
        .navigationTitle("Pengetahuan Bawaan")
        .navigationBarTitleDisplayMode(.inline)
    }
}
