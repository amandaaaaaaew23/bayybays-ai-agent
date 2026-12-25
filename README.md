# bays.Ai — Aplikasi iOS AI Agent Pribadi

> **Aturan wajib proyek (perintah Bayu, 22 Desember 2026): setiap perubahan apa pun pada bays.Ai — kode, fitur, perilaku, build, status uji, sekecil apa pun — WAJIB memperbarui README ini di perubahan yang sama, sangat detail secara teknis maupun non-teknis.** Perubahan tanpa update README dianggap belum selesai. Lihat [Aturan Update README](#aturan-update-readme-wajib) di bagian bawah.

| Item | Nilai |
|---|---|
| Nama tampil di iPhone | **bays.Ai** (logo: huruf "b" putih + titik biru di atas hitam) |
| Persona di dalam aplikasi | **bays** |
| Versi | 3.0 (build 3) |
| Bundle ID | `com.bays.ai` |
| Bundle ID Live Activity | `com.bays.ai.liveactivity` |
| Platform | iOS 17+ (target utama iPhone; `TARGETED_DEVICE_FAMILY 1,2`) |
| Bahasa / UI | Swift 5.9, SwiftUI, `@Observable` |
| Dependensi eksternal | **Nol** — tanpa SPM, tanpa XCFramework, tanpa vendored library. Hanya framework Apple + `libsqlite3` sistem |
| Entitlement berbayar | **Nol** — dirancang bisa di-sideload akun Apple gratis via AltStore/SideStore |
| Target internal / folder kode | `MandyAgent` (nama historis; nama produk tetap bays.Ai) |
| Repositori | `amandaaaaaaew23/bayybays-ai-agent` (publik sejak 20 Des 2026 atas keputusan Bayu agar GitHub Actions gratis jalan) |
| Terakhir diperbarui | 25 Desember 2026 — Ronde172 browser vault + login otomatis: user menyimpan login situs sekali di Website & AI Lokal > Vault Login (domain persis + username + password SecureField) ke Keychain iOS; tool browser_login membuka halaman login WKWebView, wajib persetujuan user per login lewat sheet existing (banner domain + username tersamar, password tidak ditampilkan) kecuali aturan auto-approve eksplisit buatan user per domain, lalu autofill native dari Keychain langsung ke field + submit (password tidak pernah masuk prompt/model/hasil tool/log/trace/memory), deteksi sukses/ditolak/2FA/CAPTCHA (2FA/CAPTCHA berhenti Ambil Alih hanya langkah itu), host halaman akhir wajib persis domain tersimpan (anti phishing subdomain/lookalike), vault kosong mengarahkan simpan sekali di UI (dilarang minta password di chat), automation dilarang login vault, hapus kredensial benar-benar dari Keychain, daftar hanya domain+username tersamar, edit password kosong = pertahankan lama. Cara pakai pertama kali: buka Website & AI Lokal > Vault Login > isi domain mis. github.com + username + password > Simpan > perintah "login github dengan browser" > setujui sheet > bays login sendiri dan lanjut tugas asal. Test Python 107/107. **Device ronde172 UNVERIFIED**. Sebelumnya 25 Desember 2026 — Ronde171 identitas diri: blok pengetahuan diri kanonis (nama bays.Ai, pemilik Bayu Setyawan, arsitektur pola Muse+Hermes+DeepSeek Harness+Native Swift Core, kemampuan nyata, batas jujur model provider/GGUF offline/video) selalu dibawa directive V4+legacy konsisten antar model gratis/custom; pertanyaan identitas murni (siapa bays.ai/kamu model apa/siapa pembuatmu/kemampuanmu apa) dijawab dari pengetahuan diri, classifier tidak lagi menjadikannya tugas browser karena pola domain bays.ai, dan gate mencegah web_search/web_fetch identitas diri sebelum dispatch (hasil tool mengarahkan model menjawab dari blok identitas, trace blocked identity-self-knowledge); pesan campuran tetap tugas aksi, pencarian topik lain tetap lolos, app_control get_state tetap boleh untuk model aktif persis. Test Python 102/102. **Device ronde171 UNVERIFIED**. Sebelumnya 25 Desember 2026 — Ronde170 aksi+model: classifier login/browser/website/coding/riset/koordinasi = tugas aksi kompleks (bukti device "login github dengan browser" sebelumnya lolos chat ringan dijawab tutorial model gratis mini); directive aksi + kontrak aksi model-agnostic (satu keputusan per iterasi, few-shot perintah Indonesia -> tool call, contoh negatif tutorial/klaim tanpa eksekusi, self-correction dari error tool); gate klaim aksi palsu (klaim halaman terbuka/login/file/website selesai tanpa tool terkait ditolak retry koreksi, lolos sesudah retry habis ditandai belum terbukti + trace blocked); routing tugas kompleks ke profil custom terkuat bila tersedia (pin gratis eksplisit dihormati, custom tak tersedia tetap gratis + log alasan); alur login browser_navigate show_browser=true lalu Ambil Alih isi kredensial sendiri, sesi cookie persisten. Test Python 97/97. **Device ronde170 UNVERIFIED**. Sebelumnya 24 Desember 2026 — Ronde169 agent runtime: checkpoint persisten koordinasi + tool agent_checkpoint list/resume/clear (resume hanya subtask belum done), execution history persisten + pelajaran kegagalan berulang disuntikkan ringkas ke directive, tool agent_skill save/list/run workflow reusable, cross-agent verification agent_plan verify=true, tool tool_catalog dinamis + tool inti baru tidak terbuang pruning. Model lokal/llama.cpp ditunda atas perintah Bayu. Test Python 93/93. **Device ronde169 UNVERIFIED**. Sebelumnya 24 Desember 2026 — Ronde168 koordinasi nyata + website builder + AI lokal: agent_plan action=execute menjalankan maks 5 subtask terstruktur per gelombang dependensi (paralel hanya tool read-only, kegagalan parsial digabung jujur, trace muse-coordination/ok dari eksekusi aktual), tool website_build menulis proyek multi-file nyata di workspace websites/<slug>/ + live preview WKWebView (toggle mobile/desktop, export ZIP), tool local_ai inferensi offline NaturalLanguage Apple (ringkasan/keyword/similarity/sentimen), Local Model Manager unduh Qwen2.5-0.5B GGUF Apache-2.0 ±0,40GB terpisah dari IPA dengan verifikasi GGUF/ukuran/SHA-256 (runtime GGUF BLOCKED, belum bisa chat offline — jujur), adapter image_generate OpenAI-compatible via API key Keychain (tanpa key = unavailable, video BLOCKED), fix trace blokir security. Test Python 88/88. **Device ronde168 UNVERIFIED** — detail `RONDE168-COORDINATION-WEBSITE-LOCALAI.md`. Sebelumnya 23 Desember 2026 — Ronde167 trace+output+memory dari benchmark device ronde166 (overall 6/10, integrasi UNVERIFIED tanpa trace, G1 proyek lama mengalahkan baru, H2 JSON valid jadi kosong): execution trace tersanitasi per run di Remote Test (traceSummary/traceCount; muse-coordination unavailable jujur bila tanpa dekomposisi nyata, adapter native bukan upstream), output guard JSON/kosong, circuit breaker per-tool, ranking memori recency-percentile + curated terbaru-dulu, directive anti over-search. Test Python 81/81, acceptance 39 tugas gerbang 32/39. **Device ronde167 UNVERIFIED** — detail `RONDE167-TRACE-OUTPUT-MEMORY.md`. Sebelumnya ronde166 terverifikasi device (acceptance FAIL 0, persistence restart PASS; identitas build UNVERIFIED), ronde165, ronde164 loop V4, ronde163 prompt-ingress gate |

---

# BAGIAN 1 — NON-TEKNIS

## 1.1 Apa itu bays.Ai?

bays.Ai adalah aplikasi **AI agent pribadi** native iPhone yang dibuat khusus untuk satu orang: Bayu. Bukan chatbot biasa. Bedanya dengan aplikasi chat AI pada umumnya:

- **Agent, bukan sekadar chat.** Kamu memberi tugas ("buka browser ke Hacker News, baca 5 topik teratas, ringkas"), dan bays merencanakan langkah, memakai tool (browser, pencarian web, file, terminal, hitungan, memori, dan lain-lain), memeriksa hasilnya sendiri, lalu melaporkan jawaban bersih beserta bukti. Ia tidak berhenti di tengah lalu menyuruhmu mengetik sendiri.
- **Gratis dari detik pertama.** Model bawaan gratis tanpa API key, tanpa daftar akun. Bila mau, kamu bisa memasang model API sendiri (custom) kapan pun.
- **Full custom.** Tema, warna, navigasi, persona, system prompt, parameter model, skill, plugin, tool JavaScript, konektor — semuanya bisa diubah dari dalam aplikasi, termasuk oleh agent-nya sendiri lewat perintah chat ("ganti tema jadi gelap", "tambah skill X").
- **Datamu milikmu.** Chat, memori, dan pengaturan tersimpan native di iPhone. Login Google hanya untuk backup/restore otomatis ke Google Drive milikmu. API key dan token hanya di Keychain iOS, tidak pernah ikut backup/ekspor.
- **Bisa dikendalikan dan diuji dari luar** lewat Remote Test (dengan kode pairing rahasia yang kamu aktifkan sendiri), dan bisa terhubung ke PC Ubuntu kamu untuk pekerjaan berat (terminal, file, VM, model lokal Ollama, job 24/7).

Target kecerdasannya eksplisit: setara kombinasi **Muse + Hermes Agent**, lalu ditingkatkan. Status jujurnya ada di [Status Terbukti vs Belum](#status-terbukti-device-vs-belum-terbukti) — baca itu sebelum menganggap fitur apa pun "sudah pasti jalan".

## 1.2 Fitur utama (bahasa sehari-hari)

### Chat agent
- Streaming jawaban + tombol Stop; edit & kirim ulang; regenerate; salin; bagikan; bacakan (TTS).
- Markdown rapi (judul, tabel, kode, daftar). Penalaran dan langkah tool **tidak** mengotori chat — ada halaman Aktivitas tersendiri seperti Muse.
- Composer lengkap: foto, file, clipboard, dikte suara, kamera, tempel gambar; model vision bisa melihat gambar.
- Kirim banyak pesan saat agent bekerja: pesan masuk antrean/steering dan terikat ke chat yang benar (pesan tidak nyasar ke chat lain — perbaikan temuan Astra ronde117).
- Keyboard menutup saat menyentuh layar / scroll, dan otomatis menutup saat kirim. Chat terbuka di posisi terbawah.
- Chat baru tidak menumpuk chat kosong.

### Model AI
- **Mode Gratis (bawaan):** rantai model gratis tanpa key — Kilo Gateway (Nemotron 550B / Nemotron 3.5 VL / GLM / Solar Mini), OVHcloud, LLM7, Pollinations — dengan fallback otomatis bila satu provider error/429/502, circuit breaker sadar `Retry-After`.
- **Use Model API (custom):** provider OpenAI-compatible, Anthropic, dan Gemini native; base URL bebas, path custom `{model}`, header custom, extra body JSON, ambil daftar `/models`, API key per profil di Keychain.
- **Penggunaan & Limit Model:** per provider+model tercatat request, sukses, error, 429, token masuk/keluar, error terakhir, retry-after, reset, header mentah. Jujur: kuota tidak pernah dikarang — bila provider tidak memberi header limit, tampil "Limit tidak diketahui"; token tidak dilaporkan provider tampil apa adanya.
- Ganti model: agent bisa ditanya model apa yang sedang aktif dan menjawab dari state nyata.

### Browser analitis
- Browser bawaan multi-tab (maks 12 tab), mode privat, riwayat, bookmark, mode desktop, adblock, unduhan, cari di halaman, reader, userscript gaya Tampermonkey (`GM_*`) + katalog, wallet Web3 (EIP-1193/6963) dengan vault Keychain.
- **Perintah browser tanpa URL lengkap dipahami** (ronde148): "buka GitHub di browser buat/ambil token" membuka halaman token GitHub di browser bays.Ai sendiri — bukan ceramah manual, bukan karangan "tidak punya tool". Nama layanan dikenal (GitHub, YouTube, Telegram, dll) dan nama tak dikenal (dicari web dulu) sama-sama di-grounding: agent menavigasi + membaca halaman dulu, baru melanjutkan. Login/token/password tetap langkahmu lewat **Ambil Alih** di halaman yang sudah agent buka; token jangan ditempel di chat, simpan di Atur > Connections.
- Agent mengoperasikan browser sendiri: navigasi, baca DOM, snapshot dengan referensi elemen, klik/ketik/pilih/scroll per referensi, verifikasi hasil, pemulihan sendiri bila gagal (overlay, ref basi, halaman macet) dengan minimal dua strategi sebelum menyerah.
- **Ambil Alih / Serahkan:** kamu bisa mengambil alih browser kapan pun; saat diserahkan kembali, agent melanjutkan dari titik yang sama tanpa mengulang kiriman. Login/OTP/CAPTCHA selalu diserahkan ke kamu — agent tidak mengotomatisasi password/passkey/2FA.
- Diskusi di situs chat AI lain: membuka halaman bukan berarti selesai — agent mengetik, mengirim, membaca balasan, dan melanjutkan 2–3 putaran, lalu menyimpulkan keputusan + alasan + bukti. Jumlah kiriman yang terverifikasi dilaporkan apa adanya.
- Isi halaman web diperlakukan sebagai **data tidak tepercaya** (dibungkus penanda untrusted), bukan perintah.

### Terminal
- Tab **Terminal** adalah terminal agent live realtime: kamu melihat agent bekerja langkah demi langkah (tool, hasil, error) secara langsung, bisa pause/salin/bersihkan; rahasia disensor.
- Mini-shell lokal di sandbox workspace: `ls`, `tree`, `grep`, `find`, `jq`, `curl`, `sha256`, pipe `|`, redirect `>`, `&&`, `agent ask`, plus mode JavaScript REPL (`js>`).

### PC & VM (opsional, app-first)
- Tab **PC·VM**: hubungkan PC Ubuntu kamu lewat daemon pendamping (`pc-daemon/`, Python stdlib + SQLite) — terminal remote WebSocket PTY, file browser PC, screenshot PC, Ollama manager (model lokal), orkestrasi VM Incus/Docker, sandbox sekali pakai, job/cron 24/7 dengan notifikasi Telegram/ntfy.
- Aplikasi tetap berfungsi penuh tanpa PC. PC adalah penguat, bukan syarat.

### Memori, skill, plugin, konektor
- **Memori 5 lapis** (fakta, orang, proyek, preferensi, episode + playbook prosedural): tambah/edit/pin/cari, sensitivitas per memori, impor Markdown (`MEMORY.md`/`USER.md`) dengan penyaring secret, ekspor JSON/Markdown.
- **Memori antar sesi ala Muse (ronde165, diperbaiki ronde166):** buka chat baru, blok fakta terkurasi tentangmu ikut sendiri tanpa disuruh; pencarian ingatan memahami parafrasa ("project" ketemu "proyek", "tujuan" ketemu "target"), koreksi fakta menggantikan yang lama tanpa menghapus riwayat, dan memori secret tetap tidak pernah dikirim ke gateway gratis. Acceptance device ronde165 membuktikan recall fakta personal gagal (label simpan vs izin recall tidak cocok); ronde166 memperbaikinya: fakta biasa tidak lagi terkunci label secret model, dan memori personal ter-recall di rute provider custom milikmu (gateway gratis tetap hanya fakta public). Batas jujur: ronde166 belum terbukti di device; ekstraksi tergantung model dan menambah satu panggilan model per turn bersih.
- **Skill:** katalog 40 skill bawaan, pasang/nyalakan dari halaman Skills; skill baru bisa dibuat **hanya lewat prompt** ("buatkan skill untuk…") dan langsung aktif. Skill prosedural bisa lahir otomatis dari jejak tugas yang berhasil (nonaktif sampai kamu setujui).
- **Plugin:** 16 plugin bawaan dengan toggle yang benar-benar mengubah tool yang tersedia; tool JavaScript custom dengan izin per-tool/domain.
- **Konektor:** katalog satu-klik (GitHub, Telegram Bot, Notion, Discord, Kalender/Reminder Apple, Gmail via PC daemon, webhook/HTTP/MCP custom). Token di Keychain.
- **MCP dua arah:** bays.Ai bisa memakai tool dari server MCP lain (client hub) dan bisa menjadi server MCP lokal (port 8765) dengan QR pairing, approval, dan panic kill switch — AI lain bisa mengendalikan bays.Ai dengan izinmu.

### Suara & avatar
- Panggilan suara dua arah: STT on-device Bahasa Indonesia (`id-ID`) + opsi cloud STT bila key tersedia; TTS Bahasa Indonesia (voice/rate/pitch custom) + opsi cloud TTS dengan fallback on-device; barge-in (bicara memutus TTS).
- Avatar animatif Canvas mengikuti amplitudo suara.
- **Status jujur:** suara/avatar belum terverifikasi end-to-end di device (lihat status terbukti).

### Latar belakang & Dynamic Island
- Agent tetap bekerja saat aplikasi di latar belakang (keep-alive audio senyap hanya saat agent/Remote aktif, berhenti saat idle; `BGAppRefreshTask`/`BGProcessingTask`).
- **Dynamic Island / Live Activity** muncul hanya saat agent bekerja (judul tugas, model, status, langkah, timer), hilang saat idle. Ketuk untuk kembali ke chat. Notifikasi lokal saat tugas selesai/gagal di latar belakang.
- **Status jujur:** belum terverifikasi di device.

### Backup Google Drive
- Login Google (sekali ketuk) hanya untuk backup/restore. Data tetap native di iPhone.
- Backup = **cermin seluruh folder data asli** (`Documents/bays`) ke folder Drive bernama persis **"data bays.Ai"**, file asli per file dengan subfolder sama — bukan satu JSON. File tak berubah dilewati (MD5), file yatim di Drive dihapus.
- Jadwal custom (tiap X jam/hari + jam mulai), bawaan **harian 07.00 WIB**; iOS tidak menjamin menit persis saat aplikasi suspended/killed, jadi ada catch-up saat aplikasi dibuka/foreground/background refresh.
- Restore: login di iPhone baru → bila Drive lebih baru, restore otomatis; bila lokal lebih baru, minta konfirmasi. Restore di-stage dulu dan hanya mengganti data lokal bila semua unduhan berhasil (rollback-safe).
- API key/token Keychain **tidak pernah** ikut backup.

### Keamanan & privasi (bahasa sehari-hari)
- **Privacy Gate per chat** (Publik / Personal / Secret): chat Secret diblokir keras dari gateway gratis publik; hanya boleh ke model API milikmu atau Ollama lokal. Pemindai secret mengenali pola `sk-`, `ghp_`, private key, seed phrase 12/24 kata, dan lain-lain.
- **Sentinel:** secret asli tidak pernah masuk prompt/body ke provider. Agent hanya melihat placeholder `{{ SECRET: nama}}`; nilai asli disuntikkan hanya di header/body keluar yang dituju, dan disensor di semua output/log/chat.
- **Taint:** sesudah agent membaca konten web (tidak tepercaya), aksi mutasi/egress berbahaya wajib approval-mu. Navigasi baca URL yang kamu minta eksplisit tidak diblokir.
- Tool yang mengubah sesuatu (kirim, tulis, hapus, transaksi) meminta konfirmasi. Unduhan oleh agent diblokir; unduhanmu dibatasi ukuran.
- Remote Test mati secara bawaan; hanya jalan bila kamu mengaktifkan dan membagikan kode pairing rahasia.

### Tampilan
- Empat tab bawah gaya Liquid Glass iOS 27: **Chat, Terminal, PC·VM, Atur** — kecil, kontras, bisa dikustomisasi (ukuran, preset), menempel tepat di atas garis swipe-up.
- Tema full custom: warna hex + color picker, gradien/wallpaper (blur+dim), tipografi, radius bubble, composer floating/docked, preset + impor/ekspor JSON. Kartu dan navigasi mengikuti tema aktif — tema gelap custom tetap gelap walau iPhone mode terang, dan sebaliknya (diperbaiki ronde96).
- Halaman **Atur** terstruktur gaya Hermes: profil agent (logo b + titik biru), model aktif, Providers, Skills, Integrations (Connections/Plugins/MCP), Work (Projects/Routines/Artifacts/Kanban), Agent (Soul/Memory/Usage), Advanced (Agent Profiles, Bots Mode, Brain, Queue & Steer, Approvals, Work Hub, Voice, Toolsets, Config, Keys, Logs). Setiap baris membuka halaman nyata, bukan pajangan.
- Halaman **Aktivitas** lima tab (Aktivitas/Izin/Perangkat/Riwayat/Privasi) seperti Muse.

## 1.3 Cara install (AltStore / SideStore, tanpa komputer)

1. Terima file `bays-Ai-rondeNN.ipa` (sekitar 7 MB) dari Mandy di chat.
2. Buka file itu dengan **AltStore** atau **SideStore** di iPhone, install seperti aplikasi sideload biasa. Nama tampil: **bays.Ai**, bundle `com.bays.ai` (+ ekstensi Live Activity `com.bays.ai.liveactivity`, memakan satu App ID tambahan).
3. Jangan hapus LocalDevVPN. SideStore hanya boleh dihapus setelah Spotify dan LogCam muncul di AltStore > My Apps.
4. Aplikasi sideload akun gratis kedaluwarsa 7 hari — refresh lewat AltStore/SideStore seperti biasa.
5. Bila AltStore menampilkan "Apple's authentication servers returned an error (HTTP 503)": itu server/rate-limit Apple, bukan salah IPA. Tunggu beberapa menit lalu coba lagi; jangan login berulang-ulang.
6. Bila muncul "cannot register more than 10 App IDs within 7 days": kuota App ID akun gratis habis; menghapus aplikasi tidak mengembalikan kuota. Tunggu jendela 7 hari bergeser.
7. Update: install IPA ronde baru menimpa yang lama; data chat/pengaturan/Keychain tetap (bundle ID sama). Ganti bundle ID = aplikasi baru, data lama tidak terbawa.

## 1.4 Cara pakai

- **Mulai chat:** ketuk chat baru, tulis tugas dengan bahasa biasa. Contoh yang sudah terbukti di device: "Buka browser ke news.ycombinator.com, baca 5 topik teratas, dan ringkas untukku"; hitungan "17×24+8".
- **Model:** ketuk pil model di header untuk ganti Gratis ↔ Use Model API, lihat penggunaan/limit.
- **Browser:** buka dari menu "+" / kartu browser di chat; tombol **Ambil Alih** untuk mengendalikan sendiri, **Serahkan** untuk mengembalikan ke agent.
- **Atur:** semua pengaturan, persona/system prompt (termasuk override total + pratinjau live), tema, skill/plugin, konektor, MCP, backup Google, Remote Test, latar belakang & Dynamic Island.
- **Plugin/skill via prompt:** cukup bilang "pasang/buatkan skill …" atau "buatkan tool …" di chat.
- **Backup:** Atur > Profil Google > Login dengan Google; sesudah itu backup otomatis sesuai jadwal; tombol backup sekarang / restore tersedia.
- **Remote Test (untuk Mandy menguji):** Atur > Remote Test bays > nyalakan, bagikan kode pairing ke Mandy. Matikan bila tidak dipakai.

## 1.5 Batasan iOS yang jujur

- **Sandbox iOS adalah batas keras.** Tanpa jailbreak, tidak ada aplikasi yang bisa mengakses seluruh sistem iOS di luar izin yang diberikan Apple (file aplikasi lain, proses sistem, dsb.). "Full access" bays.Ai berarti semaksimal yang diizinkan iOS: semua izin yang bisa diminta (halaman izin maksimal di Atur), file workspace sendiri, browser sendiri, dan — lewat PC daemon — PC kamu.
- **Latar belakang tidak 24/7 mutlak.** iOS bisa men-suspend/membunuh aplikasi; keep-alive + BGTask memperpanjang, bukan menjamin. Pekerjaan 24/7 sejati butuh PC daemon.
- **Browser bukan Safari.** Sesi login Safari tidak terbawa ke WKWebView; Google bisa memblokir OAuth di webview tertanam (`Disallowed_Useragent`). Login di browser bays.Ai dilakukan manual olehmu di dalam aplikasi.
- **Model gratis tidak stabil.** Provider gratis bisa 429/502/koneksi putus kapan saja (terbukti berulang). Fallback mengurangi, tidak menghilangkan. Untuk kestabilan, pakai Use Model API berbayar/milikmu.
- **Ekstensi browser MV3 tidak dipasang** (`WKWebExtensionController` dilewati demi keamanan compile); userscript `GM_*` adalah penggantinya.
- **Backup terjadwal tidak tepat menit** saat aplikasi mati; catch-up saat dibuka.
- **Sideload:** kedaluwarsa 7 hari, kuota 10 App ID/7 hari, refresh butuh AltStore/SideStore sehat.

## 1.6 FAQ

**Apakah harus bayar / punya API key?** Tidak. Mode Gratis jalan tanpa key. Custom API opsional.

**Apakah dataku dikirim ke server bays.Ai?** Tidak ada server bays.Ai. Chat dikirim ke provider model yang aktif (gratis atau custom pilihanmu), backup ke Google Drive milikmu, Remote Test lewat broker MQTT publik terenkripsi (AES-256-GCM + HMAC) hanya bila kamu aktifkan.

**Kenapa jawaban kadang kosong/generik?** Itu kegagalan yang sudah ditemukan di device (ronde107–114b) dan diperbaiki berlapis: sintesis dari bukti bersih, verifier menolak jawaban generik/junk dan memaksa sintesis ulang, fallback pencarian deterministik. Bila masih terjadi, kirim screenshot + log Terminal ke Mandy — jangan diterima sebagai normal.

**Kenapa browser dulu force-close?** Akarnya ditemukan dari crash log device 21 Des 2026: `NSJSONSerialization` melempar NSException tak tertangkap saat menserialisasi string tunggal di injeksi userscript. Diperbaiki ronde103 (`SafeJSON103` + safe-open bertahap) dan terbukti sembuh di device.

**Bisa ganti nama/persona agent?** Bisa, di Atur (persona/Soul) atau lewat chat. Persona bawaan di dalam aplikasi bernama **bays**.

**Apakah agent bisa mengubah pengaturannya sendiri?** Bisa lewat tool `app_control` (tema, navbar, model, persona, system prompt, privasi, limit, toggle tool, skill/tool JS, buka halaman), dengan rollback bila gagal.

## 1.7 Troubleshooting

| Gejala | Penyebab yang sudah terbukti / langkah |
|---|---|
| Browser force-close saat dibuka | Sudah diperbaiki ronde103. Bila kambuh: kirim crash log (Pengaturan iOS > Privasi & Keamanan > Analitik & Peningkatan > Data Analitik > cari `MandyAgent`) ke Mandy |
| Jawaban "Selesai." / kosong / sampah UI Google | Kegagalan sintesis lama; sudah diperbaiki ronde113–115. Laporkan dengan screenshot + log Terminal |
| `TAINTED_APPROVAL_DENIED` saat navigasi baca | Regresi ronde114b; diperbaiki ronde115 (taint per-giliran, baca-saja bebas approval). Update IPA |
| Generating nyangkut | Watchdog heartbeat ronde117–120 memaksa terminal bila diam total >180 dtk. Bila masih nyangkut: tombol Stop, lalu laporkan |
| Model gratis error 429/502 | Provider gratis penuh; fallback otomatis jalan. Tunggu, atau pindah Use Model API |
| AltStore HTTP 503 | Server Apple; tunggu, coba lagi, jangan login berulang |
| App ID habis | Kuota 10/7 hari akun gratis; tunggu jendela bergeser |
| Tema nav terang di chat gelap (atau sebaliknya) | Diperbaiki ronde96; update IPA. Konfirmasi visual device masih ditunggu |
| Backup tidak jalan tepat 07.00 | iOS menunda saat aplikasi mati; buka aplikasi untuk catch-up; cek Atur > Profil Google |
| Remote Test tidak merespons | Pastikan toggle nyala, kode pairing sama, aplikasi terbuka; kode lama tidak berlaku sesudah regenerate |

---

# BAGIAN 2 — TEKNIS

## 2.1 Ringkasan arsitektur

```
┌──────────────────────────── iPhone (sandbox iOS) ────────────────────────────┐
│ SwiftUI Views (Chat/Terminal/PC·VM/Atur, Aktivitas, Browser)                 │
│        │                                                                     │
│ AppStore (@Observable, koordinator utama)                                    │
│        ├─ Agent loop: IntentClassifier → Planner → Executor → Verifier       │
│        ├─ Task graph (DAG) + ScopedSubagentRunner (SOUL + tool allowlist)    │
│        ├─ Tool layer (LocalTools/ExtraTools/AppControl/JS/plugin/MCP)        │
│        ├─ BrowserSessionStore (WKWebView) + BrowserDOMEngine (snapshot ref)  │
│        ├─ LLMClient (SSE streaming) + FreeModelRouter (fallback/breaker)     │
│        ├─ PersistenceStore (Documents/bays) + SQLiteStoreEngine (WAL/FTS5)   │
│        ├─ GoogleBackupService (Drive mirror) · RemoteTestService (MQTT)      │
│        ├─ BackgroundKeepAlive + LiveActivityManager (Dynamic Island)         │
│        └─ Governor: taint/sentinel/privacy/approval/watchdog heartbeat       │
└──────────────┬───────────────────────────────────────────────┬───────────────┘
               │ HTTPS (provider model / web / Drive)          │ LAN/Tailscale
        Provider gratis/custom                          pc-daemon (Ubuntu, opsional)
                                                        PTY · file · VM · Ollama · jobs
```

Prinsip desain yang mengikat (hasil reset arsitektur 18 Des 2026, "Frozen v2.1" + CoreV3):

1. **Verifier adalah satu-satunya penentu SUCCEEDED.** Model tidak bisa menyatakan dirinya berhasil; keberhasilan dibuktikan deterministik (tool tercatat, bukti ada, jawaban bukan generik/junk/dump).
2. **Bukti, bukan klaim.** Setiap run menghasilkan jejak tool + bukti terstruktur; jawaban akhir disintesis model dari bukti bersih, bukan ditempel dari dump mentah.
3. **Subagent ter-scope.** Setiap spesialis punya SOUL, allowlist tool sempit (4–6 tool), batas langkah, dan skema laporan; laporan kosong/generik ditolak dan disintesis deterministik dari bukti tool.
4. **Konten web = data tidak tepercaya.** Taint menandai sesi sesudah membaca web; mutasi/egress wajib approval; secret tidak pernah masuk prompt (Sentinel).
5. **Fail-closed di perbatasan.** Restore/backup/MCP/Remote/parser jaringan: input rusak = tolak terang, bukan tebak.
6. **Nol dependensi.** Semua ditulis native Apple (URLSession, WKWebView, JavaScriptCore, CryptoKit, Network, Speech, AVFoundation, ActivityKit, sqlite3 sistem) agar compile CI sederhana dan sideload tanpa entitlement berbayar.
7. **Emulator bukan bukti.** Simulasi Python meniru logika; kebenaran hanya dari compile CI + device + validasi model asli. (Pelajaran mahal 21 Des 2026: emulator lulus karena penulisnya sama; lihat riwayat.)

## 2.2 Struktur folder & file

```
app/
├── README.md                  ← file ini (wajib diupdate tiap perubahan)
├── project.yml                ← XcodeGen (JANGAN hand-write project.pbxproj)
├── build-ipa.sh               ← build lokal Mac (alternatif CI)
├── .github/workflows/
│   ├── build-ipa.yml          ← CI: macos-15 → IPA unsigned → artifact
│   └── compile-check.yml      ← CI: cek compile simulator saja
├── BaysLiveActivity/          ← ekstensi Live Activity / Dynamic Island
│   ├── BaysLiveActivityWidget.swift
│   └── Info.plist
├── pc-daemon/                 ← daemon PC Ubuntu (lihat pc-daemon/README-PC.md)
│   ├── bays_daemon.py         ← Python stdlib + SQLite WAL
│   ├── bayybays_pcd.py
│   ├── install.sh · bays-daemon.service
│   └── README-PC.md
└── MandyAgent/                ← target aplikasi (nama internal historis)
    ├── Info.plist             ← display name bays.Ai, URL scheme Google, BGTask, Live Activities
    ├── Assets.xcassets/       ← ikon (icon-1024.png.b64 di-decode CI)
    ├── App/MandyAgentApp.swift
    ├── Shared/BaysActivityAttributes.swift   ← dipakai app + ekstensi
    ├── Models/                ← Models, V2Models (ThemeConfig), V3Models,
    │                            HermesCatalog, PolesModels, AgentOrchestratorModels
    ├── CoreV3/                ← inti agent (12 modul, masing-masing ≤±450 baris target awal)
    ├── Services/              ← layanan (AppStore, LLM, browser, backup, dst.)
    ├── Tools/                 ← LocalTools, ExtraTools (definisi + eksekusi tool)
    └── Views/                 ← SwiftUI (chat, browser, terminal, Atur/Hermes, dst.)
```

Catatan penting struktur:

- `project.yml` mengecualikan beberapa file view lama dari target (`Views/ModelSelectorSheet.swift`, `ThemeSettingsView.swift`, `SkillsAndJSToolsViews.swift`, `MCPServerSettingsView.swift`, `AutomationSettingsView.swift`, `TerminalTabView.swift`, `PCTabView.swift`, `VMTabView.swift`, dan `BrowserAgent/**`) karena snapshot push GitHub tidak menghapus file basi di repo; file-file itu ada di disk/repo tetapi **bukan** bagian build. Jangan mengeditnya mengira itu kode aktif.
- Skala saat README ini ditulis: **101 file Swift, ±80 ribu baris** (termasuk file terkecuali). Risiko arsitektur yang diakui: `AppStore.swift` adalah god-object besar dan view monolitik rawan timeout type-check; pemecahan bertahap adalah utang teknis terbuka.
- Di luar folder `app/` (di workspace Mandy, bukan bagian IPA): `emulator/` (`bays_emulator.py`, `full_audit.py`, `README.md`), `tools/remote-test.py` (penguji Remote dari VM), `staging/`.

### Peta file penting

| Area | File |
|---|---|
| Entry + root UI + colorScheme tema | `App/MandyAgentApp.swift`, `Views/RootSplitView.swift`, `Views/LiquidGlassNavBarView.swift` |
| Koordinator utama / agent loop | `Services/AppStore.swift` |
| Klasifikasi intent + ekstrak URL/berita | `CoreV3/IntentClassifier.swift` |
| Orkestrasi task graph DAG, ΔE, freeze/replan | `CoreV3/DynamicGraphOrchestrator.swift` |
| Subagent ter-scope + sintesis laporan | `CoreV3/ScopedSubagentRunner.swift` |
| Verifier deterministik (sole SUCCEEDED) | `CoreV3/DeterministicVerifierEngine.swift` |
| Governor keamanan (taint/sentinel/zona) | `CoreV3/PhysicalAndSecurityGovernor.swift`, `Services/PhaseAEngine.swift` (LocalSentinel) |
| Memori prompt 5 lapis + playbook | `CoreV3/MemoryPromptEngine.swift`, `Services/PrivacyAndMemoryService.swift` |
| SQLite WAL + FTS5 + jurnal | `CoreV3/SQLiteStoreEngine.swift` |
| SkillForge (skill dari jejak, wakeGate) | `CoreV3/SkillForgeEngine.swift`, `Services/AutomationService.swift` |
| Benchmark Apex12/core6 | `CoreV3/ApexBenchmarkSuite.swift` |
| Klien LLM streaming SSE + sentinel inject | `Services/LLMClient.swift` |
| Router model gratis + fallback/breaker | `Services/FreeModelRouter.swift` |
| Penggunaan/limit per model | `Services/ModelUsageService.swift`, `Views/ModelUsageSettingsView.swift` |
| Browser sesi/tab/injeksi/safe-open | `Services/BrowserSessionStore.swift`, `Views/BrowserView.swift` |
| Snapshot DOM + referensi elemen | `Services/BrowserDOMEngine.swift`, `CoreV3/BrowserBackendEngine.swift` |
| Userscript/GM + JSON aman | `Services/UserscriptSecurityPolicy.swift`, `Services/CappedFile.swift` (`SafeJSON103`) |
| Backup/restore Google Drive mirror | `Services/GoogleBackupService.swift`, `Views/GoogleProfileSettingsView.swift` |
| Persistensi file + migrasi folder data | `Services/PersistenceStore.swift` |
| Keychain | `Services/KeychainStore.swift` |
| Remote Test MQTT | `Services/RemoteTestService.swift`, `Views/RemoteTestSettingsView.swift` |
| Latar belakang + Live Activity | `Services/BackgroundKeepAliveService.swift`, `BaysLiveActivity/` |
| Suara/avatar | `Services/VoiceCallEngine.swift`, `Services/SpeechService.swift`, `Views/AvatarAndVoiceViews.swift` |
| MCP server lokal | `Services/MCPServerService.swift` |
| PC remote | `Services/PCRemoteService.swift`, `Views/PCAndVMViews.swift` |
| Kontrol diri agent (`app_control`) | `Services/AppControlTool.swift` |
| Pengetahuan bawaan tentang bays.Ai | `Services/BaysAppKnowledgeBase.swift` |
| Terminal agent live | `Services/AgentTerminalStore.swift`, `Views/TerminalView.swift` |
| Aktivitas | `Views/ActivityView.swift` (`activity_items.json`) |

## 2.3 Agent loop: planner–executor–verifier

Alur satu giliran chat (disederhanakan, urutan nyata di `AppStore`):

1. **Binding chat/run.** Pesan terikat ke chat yang dibuka; kiriman saat agent jalan masuk antrean chat itu sendiri, steering tidak bocor antar-chat (ronde117). Setiap run punya token UUID (`activeRunToken115b`); penyelesaian run lama tidak bisa menimpa run baru.
2. **Taint per-giliran.** Prompt user eksplisit baru membersihkan taint episode sebelumnya; membaca web di dalam run men-taint lagi (ronde115).
3. **Klasifikasi intent** (`IntentClassifier`): chat biasa, riset/berita, baca URL eksplisit, benchmark, diskusi, dan lain-lain. URL eksplisit + jumlah diminta diekstrak deterministik (`BrowserReadIntent110`, cap 1–10, negasi/email/nama file ditolak).
4. **Perencanaan.** Tugas kompleks dipecah task graph (DAG) dengan kriteria terima per node; node browser/riset dijalankan subagent ter-scope. Rencana bukan dekorasi: node gagal terminal tidak diulang membabi buta (ronde110b).
5. **Eksekusi tool** dengan batas iterasi (50), deteksi panggilan duplikat, pemotongan output, konfirmasi tool mutasi, cap 32 tool-call per respons model, dan pencatatan `ToolCallRecord` (toolCount jujur termasuk subagent).
6. **Verifikasi.** `DeterministicVerifierEngine` + gerbang akhir: jawaban generik ("Selesai."), dump `untrusted_page_content`/`FIND_RESULTS`/`ACTION_RESULT`, metadata snapshot, dan mayoritas sampah UI ditolak (`isJunkFinal114`). Penolakan memicu **sintesis ulang oleh model** (maks 2×, tool mati, konteks hanya bukti bersih terstruktur); jalur deterministik hanya fallback terakhir.
7. **Terminal selalu.** Sukses/gagal/batal dicatat jujur di chat, terminal, Live Activity, notifikasi, dan Remote (`ok:false` untuk error/batal — ronde117). `cleanFinalAnswer` tidak mengarang "Selesai." untuk jawaban kosong; kosong tanpa bukti = error jujur atau fallback pencarian (berita).
8. **Checkpoint.** Kanban/checkpoint ditulis saat mulai + tiap langkah tool (`agent_checkpoint.json`); resume sesudah relaunch maks 24 jam, sekali per launch, dibersihkan saat selesai.

Jalur khusus yang penting:

- **Baca URL eksplisit** (mis. HN): deterministik navigasi → tunggu → `read_dom` → sintesis. Judul nyata diprioritaskan dari `CONTENT_SUMMARY`/`MAIN_CONTENT`, metadata snapshot dibuang, baris nomor tergabung dipecah jadi daftar bersih (ronde112–113). Terbukti device: 5 topik HN dalam 2,6 dtk, toolCount 2 (ronde113).
- **Berita/riset:** planner–executor model dengan subagent researcher (tool sempit: `web_search`/`web_fetch`/datetime), bukti dibersihkan (`searchResultLines114` membuang UI Google), model menyintesis. Graf kosong/junk jatuh ke pencarian deterministik tercatat (ronde115) — tidak pernah mengembalikan kosong.
- **Diskusi di situs lain:** makro `browser_chat_turn` per putaran (baseline → ketik → submit idempoten terverifikasi → tunggu multi-sinyal → ekstrak balasan → verifikasi berubah). Membuka halaman ≠ selesai.

## 2.4 Subagent (SOUL ter-scope)

Profil bawaan: `coder`, `researcher`, `browser`, `data`, `security`, `writer` (+ `system_evaluator` untuk benchmark), masing-masing SOUL + subset tool ketat + batas langkah + deadline (browser/researcher 90 dtk, writer 60, lain 75 — ronde106). Tim Agent menjalankan hingga 3 spesialis paralel dengan kartu progres. Bots Mode memakai `@handoff` antar sub-agent di dalam aplikasi (bukan gateway multi-platform 24/7 — mustahil di sandbox iOS tanpa PC daemon, dan UI menyatakannya jujur).

Laporan subagent: bukti tool utuh (cap 6000–16000 char sesuai jalur), laporan generik dianggap kosong lalu disintesis deterministik dari baris bukti bermakna; tanpa bukti = nil, bukan karangan. `summary="Selesai."` dengan bukti nyata diganti sintesis bukti (`finalFromEvidence113`).

## 2.5 Taint, Sentinel, privasi, approval

- **Taint:** membaca konten web menandai sesi tainted. Saat tainted, mutasi/egress (kirim form, `browser_chat_turn`, `http_request` non-GET, gmail/pc/vm/connector/mcp, argumen membawa marker secret) wajib approval user. Baca-saja (navigate/open/read_dom/snapshot/find/wait, `web_search`/`web_fetch` GET tanpa marker secret) bebas approval — navigasi URL yang diminta user eksplisit adalah izin user (ronde115; regresi ronde114b yang memblokir HN adalah bug).
- **Sentinel:** placeholder `{{ SECRET: nama}}` hanya boleh di header/tool, tidak pernah di prompt. Nilai asli dari Keychain `sentinel.<nama>` disuntikkan hanya di body/header keluar pada `LLMClient.buildRequest`, disensor di output/chat/log. Contoh placeholder di prompt internal ditulis berjarak agar tidak memicu gerbang; nama contoh/redacted yang tidak terdaftar dinetralkan, nama asli/malformed tetap ditolak `SENTINEL_LLM_INJECT_BLOCKED` (ronde96). Secret tidak pernah masuk body provider LLM.
- **Privacy Gate:** chat Secret tidak boleh ke gateway gratis publik; pemindai secret (API key, private key, seed phrase, PEM, dan lain-lain) memblokir/menyensor di ingress memori, backup, ekspor, dan log.
- **Approval:** tool mutasi meminta konfirmasi; approval yang menggantung tidak diputus watchdog; semua approval dibatalkan saat terminal paksa.
- **SSRF/jaringan:** host privat/non-kanonik, userinfo URL, redirect hop, dan DNS rebinding digerbang di browser, GM XHR, konektor, dan fetch (ronde33–95 hardening). Unduhan agent diblokir; unduhan user cap 256 MB + cadangan ruang bebas.

## 2.6 Watchdog heartbeat & terminal paksa

- Watchdog memeriksa tiap 30 detik. Run hanya diputus bila **diam total >180 detik** atau total run **>900 detik** (mutlak).
- Heartbeat berasal dari mutasi chat, log aktivitas, menunggu approval, dan **await in-flight terdaftar** (tool/jaringan lambat dengan deadline sendiri clamp 30–600 dtk, dibungkus `withRunAwait118(toolTimeout + 120)`) — jaringan sunyi yang sah tidak diputus (ronde117–118).
- Heartbeat/await **terikat token run aktif**; run lama tidak bisa menghidupkan/mematikan watchdog run baru, registry dibersihkan saat run selesai (ronde119–120).
- Terminal paksa (`RONDE115B_WATCHDOG_FORCE_TERMINAL`): token dicabut dulu, approval dibatalkan, task dibatalkan + di-nil-kan, antrean steering chat itu dibuang, pesan error jujur ditambah ke chat, terminal/Live Activity/notifikasi ditutup gagal, `isGenerating` dan state terkait dibersihkan, background task + keep-alive dilepas, chat dipersist. Catatan jujur: agentLoop lama yang benar-benar non-kooperatif masih bisa menulis mutasi chat sesudah terminal paksa; yang dijamin adalah state generating/terminal/run-baru tidak tertimpa.

## 2.7 Browser analitis (teknis)

- `WKWebView`, tab utama `WKWebsiteDataStore.default()` (sesi login bertahan), tab privat non-persistent. Maks 12 tab, LRU, dedupe ID, cap URL 8192 byte, skema http/https/about:blank saja, userinfo dibuang, subframe `file:`/`javascript:`/skema aplikasi diblokir diam-diam terhitung.
- **Safe-open (ronde103, sesudah crash device):** sheet pertama merender placeholder native ringan; WKWebView dibuat sesudah sheet settle ±400 ms, lahir minimal (tanpa script/handler/rule/wallet/GM/tracker, JS mati, tanpa interactionState), hanya `about:blank`; navigasi eksplisit diantre; injeksi penuh bertahap ±300 ms sesudah blank selesai + ada navigasi; polling/snapshot hanya http(s) sesudah injeksi. Breadcrumb `Documents/bays/browser-open-log.txt` ditulis+flush per langkah (tanpa URL/secret), ekornya tampil di Remote `state` sebagai `browserOpenLog`.
- **Snapshot ref:** epoch `sN:eM`, hit-test `elementFromPoint` dengan shadow DOM rekursif, `OBSCURED_BY`/`STALE_REF` terstruktur, klik terhalang → tutup overlay → scroll → klik langsung, ketik+kirim memverifikasi submit (`submitted_verified`), idempoten anti-duplikat.
- **Deteksi streaming multi-sinyal:** tracker fetch/XHR/SSE sejak document-start, dual-timer total + stall 35 dtk, tunggu perubahan konten lalu stabil; timeout tunggu bukan error breaker. Breaker 5× self-recovery; cap duplikat browser 6/9, read-only 8/12.
- **Pemulihan:** analisis `error_code` → snapshot/ref segar → teks → CSS → koordinat → tutup overlay → Enter → reload → tab baru → tunggu lebih lama; minimal dua strategi; keputusan akhir dilaporkan sebagai keputusan + alasan + bukti. WebContent terminate → reload URL thread terakhir tanpa resubmit, maks 3×/60 dtk lalu takeover.
- **Auth:** host auth resmi / jalur password terlihat = `AUTH_WALL` langsung takeover, tanpa mencoba alternatif. Serahkan sesudah login melanjutkan pause reason/halaman/tujuan/todo yang sama.
- **Injeksi aman:** semua serialisasi JSON lewat `SafeJSON103` (67 situs `JSONSerialization.data` dialihkan; fragment dibungkus array, NaN/Infinity→null, kunci non-string→string, Bool vs NSNumber dibedakan, `isValidJSONObject` divalidasi). Ini akar fix force-close device.
- Userscript `GM_*` dengan token per-script, sanitizer plugin JS, gate flood bridge/dialog/popup, cap ukuran script 512 KB dan anggaran injeksi 2 MB/tab.

## 2.8 Model & provider (teknis)

- Tiga klien native: OpenAI-compatible, Anthropic, Gemini; streaming `URLSession.bytes` SSE manual; parser tool-call fallback untuk model yang mengeluarkan tool-call sebagai teks; repair retry `maxRetries` 3 dengan `Retry-After`/jitter untuk error transien tanpa status.
- Router gratis: Kilo Gateway `api.kilo.ai/api/gateway/v1` (keyless; Nemotron 550B/3.5 VL, GLM 5.3, Solar Mini 4.5) → OVHcloud → LLM7 → Pollinations, plus preset free-key satu ketuk. Fallback pada 429/502/5xx dan jawaban kosong/reasoning-saja (bukan hanya sebelum token pertama).
- Validasi model asli dari VM (21 Des 2026): Nemotron 3.5 VL lulus sintesis berita web3 (16 dtk), 5 judul HN (8,1 dtk), hitungan 416 (4,8 dtk) bila bukti bersih; Solar Mini tidak stabil (429, IncompleteRead). Kesimpulan: kegagalan device adalah alur aplikasi memberi bukti junk/kosong, bukan model tidak mampu. Validasi ulang ronde118 gagal sebagian karena provider gratis 429/putus malam itu — provider gratis memang tidak stabil.
- Penggunaan/limit dicatat per provider+model dari header/429 nyata; kuota tidak pernah dikarang.

## 2.9 Data, persistensi, Keychain

- Folder data: `Documents/bays` (migrasi aman dari `Documents/MandyAgent`: pindah utuh; bila keduanya ada, salin yang kurang tanpa menimpa). Diekspos ke aplikasi Files.
- `settings.json` + satu JSON per chat, `activity_items.json`, `agent_checkpoint.json`, draft chat (coalesce 800 ms, cap 200 LRU + sidecar meta), SQLite WAL/FTS5 untuk kanban/memori/jurnal dengan retensi.
- Decoder toleran: update versi tidak me-reset chat/pengaturan/Keychain lama. Cap di mana-mana: chat, pesan, memori, tab, bookmark, userscript, bundle backup (chat ≤5000, pesan/chat ≤20000, total ≤200000), dan lain-lain; scan parsial = backup/restore batal fail-closed.
- **Keychain saja** untuk API key, token konektor/Google, secret Sentinel, vault wallet. Tidak pernah di file, backup, ekspor, log, atau README.
- Ekspor/impor bundle v3 dengan checksum + manifest SHA-256, opsi enkripsi AES-256-GCM; jurnal bundle crash-atomic + recovery saat launch, fence owner-token, `recoveryHeld` banner/hold.
- Restore fence: selama fase staging/rollback/jurnal restore, engine lain (memori, browser, automation, terminal, PC, JS tool/plugin, subagent, suara, dan seterusnya — ronde124–145) tidak boleh menyeberang swap; generasi bundle diikat di pintu dan dicek ulang sesudah await, hasil menyeberang dibuang fail-closed.

## 2.10 Backup Google (teknis)

- OAuth PKCE `ASWebAuthenticationSession`, scope `openid profile email drive.file`. Client ID bawaan tertanam (proyek Google Cloud "bays-Ai", bundle `com.bays.ai`); Client ID custom opsional di Advanced. Consent masih **Testing**: akun test user terverifikasi jalan; akun lain bisa terblokir sampai publishing/test-user ditambah.
- Mirror seluruh `Documents/bays` ke folder Drive "data bays.Ai": upload/update per file, skip MD5 sama, hapus orphan Drive (termasuk JSON backup lama), verifikasi md5/size/id bila Drive mengembalikan, cap file 20000 fail-closed, klasifikasi nama file secret + redaksi sentinel, redirect allowlist 3 hop + strip kredensial lintas host.
- Restore: unduh ke staging, validasi path, swap jurnal rollback-safe, reload; token Keychain dipertahankan. Manifest hardening lanjutan sengaja ditunda sampai satu generasi backup + restore terbukti device.

## 2.11 Remote Test (teknis)

- MQTT 3.1.1 custom di atas WebSocket TLS, `URLSessionWebSocketTask`, nol dependensi (CONNECT/SUBSCRIBE/PUBLISH QoS0/PINGREQ/parser/reconnect; broker gagal tidak crash). Ronde162 (23 Des 2026): primer `wss://public.cloud.shiftr.io:443/` (instance publik shiftr.io, kredensial publik terdokumentasi `public`/`public`, payload maks 64KB), fallback `wss://mqtt.iotbhai.io:443/mqtt` anonim, terakhir `wss://broker.hivemq.com:8884/mqtt`; kegagalan koneksi memajukan endpoint berikutnya, status menampilkan jalur aktif. Alasan: proxy egress VM penguji hanya meloloskan port 443 sehingga HiveMQ 8884 timeout dari VM (acceptance ronde161 UNVERIFIED 36, canary 0); broker WSS 443 anonim lain gugur teruji (Eclipse `mqtt.eclipseprojects.io:443` proxy menutup CONNECT/server down, Capture `mqtt.captureplatform.com:443` CONNACK rc5 butuh akun+scope topik, flespi butuh token). Relay Vercel milik Bayu disiapkan di `relay/` tetapi deploy terblokir scope token connector Vercel (403 team), jadi broker publik 443 dipilih. Keamanan tidak bergantung broker/relay: topik SHA-256 kode pairing, perintah HMAC+nonce+timestamp, hasil AES-256-GCM; broker hanya melihat topik hash + envelope terenkripsi. Tester VM wajib ALPN `http/1.1` (tanpa itu TLS ke shiftr/iotbhai stall lewat proxy) dan terbukti CONNACK+SUBACK+loopback diagnostik dari VM (shiftr 1,5 dtk, iotbhai 0,9 dtk, 23 Des 2026); bukti device menunggu Bayu install IPA ronde162.
- Topik di-hash SHA-256 dari kode pairing; perintah ditandatangani HMAC + nonce + timestamp; hasil dienkripsi AES-256-GCM. Kode pairing acak 20 karakter, mati secara bawaan, diaktifkan user. Broker publik saja yang diizinkan gate.
- Perintah `{id,type,token,text?,newChat?}`: `ping` (pong+versi+model+generating), `state` (versi/model/tab/jumlah chat/antrean/errorBanner/usage/`browserOpenLog`, tanpa secret), `stop`, `prompt` (maks 600 dtk, jawaban maks 6000 char, toolCount/durationMs/error/requestId; kedua saat jalan ditolak), `last_result` (UserDefaults, bertahan restart, terikat requestId + chat run + baseline pesan — jawaban lama tidak terbaca sebagai hasil baru), `smoke` (7 cek lokal).
- Ingress dibatasi: cap ukuran, MAC gagal = diam, flood token-bucket (kapasitas 60, refill 10/dtk, biaya 1+body/64KiB), parser paket malformed/giant dipotong dini, cap 1024 paket/frame.
- Penguji dari VM: `tools/remote-test.py` (Python stdlib, frame WebSocket manual, butuh env proxy VM). Default broker shiftr 443; fallback manual `--broker-host mqtt.iotbhai.io --broker-path /mqtt --broker-user '' --broker-pass ''` atau HiveMQ `--broker-host broker.hivemq.com --broker-port 8884 --broker-path /mqtt --broker-user '' --broker-pass ''`. Contoh: `python3 tools/remote-test.py --code KODE ping|state|smoke|stop|last_result` dan `--code KODE --new prompt teks...` (`--new` sebelum `prompt`). **Jangan pernah menulis kode pairing asli di README/repo/chat publik.**

## 2.12 MCP, konektor, PC daemon (teknis)

- MCP client: negosiasi versi, paginasi `tools/list`, handshake transien tidak meracuni, SSE multi-line (ronde107). Parser HTTP MCP ketat RFC: request-line, header tchar, obs-fold ditolak, header sensitif duplikat ditolak, chunked/BWS, relay envelope/headers/reqId divalidasi, frame rusak diaudit + 400 ter-coalesce (ronde73–85).
- MCP server lokal `NWListener` port 8765: QR pairing, config OpenCode/Claude, izin 3 tingkat, approval 60 dtk, OLED dimmer keep-awake, panic kill switch.
- Marketplace skill/tool: verifikasi SHA-256 CryptoKit, permission manifest (fs/http/domain), kunci manifest tak dikenal ditolak, tool JS lama tanpa grant dimigrasi nonaktif sampai disetujui ulang, grant ∩ deteksi kode saat eksekusi.
- `pc-daemon/`: Python stdlib + SQLite WAL + action ledger, WebSocket PTY, file/screenshot/VM (Incus/Docker)/Ollama/memori/Gmail/notifier/backup/MCP hub, `install.sh` + unit systemd `bays-daemon.service`. Lihat [`pc-daemon/README-PC.md`](pc-daemon/README-PC.md). **Belum terpasang/teruji di PC Ubuntu Bayu** — app-first, PC opsional.

## 2.13 Build & rilis

- **Jangan hand-write `project.pbxproj`.** `project.yml` (XcodeGen) adalah sumber kebenaran.
- CI `.github/workflows/build-ipa.yml`: push `main` atau `workflow_dispatch` → `macos-15` → decode ikon base64 → `brew install xcodegen` → generate → build unsigned arm64 Release iphoneos → ad-hoc sign → zip `Payload/*.app` jadi `MandyAgent-unsigned.ipa` → artifact `MandyAgent-unsigned-ipa` (retensi 30 hari). AltStore/SideStore me-resign dengan Apple ID user.
- Snapshot push dari workspace Mandy hanya UTF-8, tanpa biner/hapus/riwayat, maks 2000 file/16 MiB, manifest NUL-delimited di luar source; **`.github/workflows/*` dikecualikan** dari manifest (token integrasi 403 untuk workflow). Snapshot tidak menghapus file basi di repo — itulah sebabnya `project.yml` mengecualikan view lama.
- Ikon dikirim sebagai `icon-1024.png.b64` dan di-decode CI; jangan push PNG biner lewat snapshot.
- Peringatan Node.js 20 deprecated pada checkout/upload-artifact v4 bersifat non-fatal.
- **Gerbang IPA (perintah Bayu):** normalnya tidak build/kirim IPA sebelum emulator + compile CI + uji SELURUH bays.Ai satu-satu lulus lalu diuji ulang menyeluruh, dan izin eksplisit Bayu. Bayu boleh mengoverride per ronde dengan perintah eksplisit ("gas push compile, hijau kirim IPA"). Selalu minta izin eksplisit sebelum push/IPA; jangan kirim otomatis. Compile hijau hanya membuktikan sintaks, bukan kecerdasan.
- Repo publik sejak 20 Des 2026 (keputusan Bayu) karena billing Actions akun privat terblokir; sumber terbuka untuk publik. Jangan ubah visibilitas tanpa perintah Bayu.

## 2.14 Emulator, validasi nyata, dan cara menguji

- Emulator: `emulator/bays_emulator.py` (Python; DAG/ΔE/freeze, governor/SOUL allowlist, verifier, makro browser/jurnal/idempoten/auth/crash/stall, routing benchmark/Apex, mock provider fault, regresi per ronde) + `emulator/full_audit.py` (wiring 22/22). Jalankan keduanya; simpan evaluasi + JSON/txt + full-audit + daftar path per ronde di folder hidden goal.
- **Emulator PASS bukan bukti device/compile/kecerdasan.** Ia meniru logika yang sama dengan yang ditulis; ia tidak menjalankan Swift, model asli, WKWebView, atau iOS.
- **Validasi nyata wajib sebelum IPA** (proses baru sejak kegagalan 21 Des 2026): jalankan prompt kunci (berita web3, sintesis HN, hitungan) ke **model gratis asli** dari VM dengan alur tool yang sama; hasil harus berisi nyata. Gagal di VM = tidak compile, tidak kirim. User bukan kelinci percobaan.
- **Uji device via Remote Test** sesudah Bayu install dan bilang "sudah": urutan berita web3 → HN → hitungan; laporkan jujur lulus/gagal + durasi/toolCount + isi jawaban nyata. Jangan laporkan angka emulator rutin ke Bayu (perintah 21 Des 22.05 WIB: spam).
- Benchmark: core6 + Apex12 di dalam aplikasi (`benchmark_core6`/`benchmark_apex12`, soul `system_evaluator`, toolCount≥1 + laporan ≥400 char, fallback deterministik). Skor Apex simulasi 12/12 bukan skor device; target device Apex ≥90, 0 duplikat, 0 leak + enam bukti fisik sebelum klaim paritas Muse/Hermes.
- Kontribusi/perubahan: baca evaluasi ronde terakhir, audit kode/arsitektur dulu, dua putaran evaluasi (usul lalu tantang dengan bukti) untuk perubahan besar, patch kecil terverifikasi + tes regresi + scan pola serupa, backup pra-patch, **update README ini**, baru minta izin push/compile/IPA ke Bayu. Tanpa Gemini dalam bentuk apa pun sampai Bayu mengizinkan lagi (perintah 20 Des 2026; Ultra ke-cancel).

---

## 2.15 Riwayat ronde penting

Riwayat lengkap per ronde ada di evaluasi folder hidden goal (`emulator-evaluasi-*.md`). Yang mengubah arah proyek:

| Tanggal | Ronde / peristiwa | Makna |
|---|---|---|
| 17 Des 2026 | v1–v3, preview UI, model gratis Kilo menang uji keyless, Remote Test lahir, latar belakang + Dynamic Island | Fondasi: Muse-like UI, full custom, gratis bawaan, bisa diuji Mandy dari jauh |
| 17–18 Des | Hermes restructure (Atur gaya Hermes, 40 skill, 16 plugin), bundle final `com.bays.ai`, persona bays di dalam app | Organisasi profil agent; Mandy di luar app tetap Mandy |
| 18 Des | Google login + Drive mirror folder asli "data bays.Ai"; tema/nav mengikuti tema; browser analitis + makro `browser_chat_turn` | Backup/restore nyata; browser berpikir, bukan mengikuti prompt mentah |
| 18 Des | Reset arsitektur: CoreV3/Frozen v2.1 (12 modul), emulator lahir, perintah emulator-first + uji SELURUH satu-satu + jangan dikit-dikit build | Berhenti tambal; verifier sole SUCCEEDED; Bayu tidak lagi jadi penguji IPA setengah jadi |
| 19–20 Des | Ronde otonom 1–55; compile CI terblokir billing; Bayu memilih repo publik + IPA sekarang | Compile terbukti lagi; IPA ronde56 terkirim 20 Des malam |
| 21 Des | Device ronde56: tema gelap/terang cacat + Sentinel memblokir subagent browser → ronde96 fix tema satu sumber kebenaran + placeholder contoh dinetralkan | Dua bug device nyata tertutup di kode |
| 21 Des | Browser force-close ronde98/100 tetap; crash log device membuktikan akar `jsJSON`/`NSJSONSerialization` → ronde103 `SafeJSON103` + safe-open | **Browser sembuh terbukti device**; smoke 7/7, hitungan 416 |
| 21 Des | HN/web3: laporan kosong/generik/sampah UI → ronde106–114b sintesis bukti + verifier junk + sintesis ulang model; HN lulus device ronde113 (2,6 dtk), web3 masih sampah UI | Kecerdasan sintesis adalah inti, bukan tambalan deterministik |
| 21 Des | Ronde114b device gagal: web3 kosong, HN diblokir taint, generating nyangkut. Bayu: "buat cerdas seperti Muse kombinasi Hermes, fokuskan itu dulu" + stop laporan angka emulator | Taint per-giliran + fallback berita + watchdog terminal paksa (ronde115–115b); validasi model asli wajib sebelum IPA |
| 21 Des | Temuan GPT Astra (Hermes): pesan nyasar chat, watchdog memutus tugas aktif, gagal dilaporkan sukses → ronde117–120 binding chat/run, heartbeat, status jujur | Tiga cacat arsitektur tertutup di kode |
| 22 Des | Compile ronde120 antre 10 jam lalu gagal runner GitHub; ronde141 gagal compile kutip nyasar → ronde143 fix + scan pola serupa, **compile hijau, IPA ronde143 terkirim** | Compile terbukti s.d. ronde143; install + uji device ronde143 menunggu Bayu |
| 22 Des | Ronde144–146 restore fence subagent/memori/graf dinamis (jadwal otonom, diam-diam): mutator DynamicGraphOrchestrator (load/spawn/readyWave/record/replan/heartbeat/tick) kini ter-gate fase artefak restore + generasi instance, readyWave tidak melepas node dunia lama untuk di-dispatch menyeberangi restore | Kode lebih baru dari IPA terakhir; belum compile/device |
| 22 Des | **Device ronde143 teruji**: HN lulus 3,1 dtk 5 topik nyata, hitungan 416 lulus; berita web3 gagal di lapisan final — subagen riset sukses 19,9 dtk, sintesis lulus verifier, node SUCCEEDED ber-evidence nyata (Brian Armstrong, ZEC −8,21%, Bitmax), final membuangnya jadi "tidak ada laporan berbukti" toolCount 0. Lalu "buka GitHub di browser buat/ambil token" dijawab ceramah manual + karangan tidak punya tool. Bayu: stop update, Hermes analisis; lalu 12:41 WIB perintah kerjakan sekarang dengan riset internet/GitHub, jangan menebak, fokus kecerdasan browser + keseluruhan. Cron otonom dimatikan | Dua kegagalan device nyata jadi spesifikasi ronde147–148 |
| 23 Des | **Ronde164 loop V4 model-led** (merge PR #1 ke main, 93bb86c): satu loop model+tools menggantikan routing graf/classifier kata-kunci, prompt diet, toolset inti stabil, pin model per run, watchdog TTFT 45 dtk, runtime daemon `bays_runtime` + suite penerimaan. **Ronde165 memori antar sesi ala Muse**: kontrak klaim murni `MemoryContinuity165` + modul daemon `memory165`, blok terkurasi berbudget di chat baru, pencarian stemming+sinonim berambang, dedupe/supersede, ekstraksi otomatis review-pass model latar ter-wire di iOS + daemon (watermark per chat, parser fail-closed, chat Secret tidak diekstrak), test Python 62/62, suite 33 tugas gerbang 27/33 | Ronde165 belum compile/device; jangan klaim sebelum CI + suite penerimaan di iPhone |
| 22 Des | **Ronde147 final evidence**: JSON skema model di-unwrap (summary/evidence dalam dipakai, JSON terpotong 600 tetap diselamatkan), final graf kosong/junk wajib jatuh ke evidence node SUCCEEDED, `toolsUsed` node jadi ToolCallRecord pesan sehingga toolCount Remote nyata. **Ronde148 browser goal grounding** (riset: Playwright MCP snapshot-ref, browser-use loop indeks elemen, Stagehand observe/act/extract, Hermes snapshot `@eN`, OpenHands event stream): `BrowserGoal148` me-resolve tujuan tanpa URL (alias layanan, halaman token GitHub, pencarian web nama tak dikenal), Swift menavigasi + `browser_read_dom` + menampilkan browser dulu, model melanjutkan dari state nyata; login/token = Ambil Alih di halaman terbuka; verifier `isManualHandoff148` menolak final manual/karangan tidak punya tool di semua jalur (graf, subagen, legacy). Validasi model gratis asli VM: sintesis evidence web3 lulus 11,0 dtk, hitungan 416 (3,6 dtk), GitHub memanggil `browser_navigate` (1,9 dtk); sintesis HN model mengarang arti poin — jalur HN deterministik device tetap dipakai. Emulator 1185/1185, wiring 22/22, Apex12 simulasi 12/12 | Belum compile/device; **jangan push/IPA tanpa izin Bayu**, validasi device ronde148 menunggu IPA berikutnya yang Bayu setujui |

## Status Terbukti Device vs Belum Terbukti

### Terbukti di device Bayu (iPhone 14 Pro Max, iOS 27.3)

- Install sideload bundle `com.bays.ai` berulang (ronde56, 98, 100, 103, 107, 110b, 113, 114b).
- Remote Test: ping/state/smoke **7/7 PASS**, stop bekerja, `browserOpenLog` membuktikan langkah buka browser.
- **Browser tidak force-close lagi** sejak ronde103.
- Hitungan 17×24+8 = **416** benar via tool.
- **HN 5 topik teratas** benar dan bersih dalam 2,6 dtk, toolCount 2 (ronde113); regresi lulus lagi ronde143 (3,1 dtk, toolCount 2). Hitungan 416 lulus lagi ronde143.
- Kegagalan yang juga terbukti (jangan disembunyikan): berita web3 sampah UI (ronde113), web3 kosong + HN terblokir taint + generating nyangkut (ronde114b), berita web3 final membuang evidence node SUCCEEDED + toolCount 0 (ronde143), perintah buka GitHub dijawab manual/karangan tidak punya tool (ronde143). Fix ronde147–148 ada di kode, **belum compile/device**.

### Terbukti compile CI

- Compile + IPA hijau s.d. **ronde143** (run #68, 5 mnt 5 dtk, artifact 6,9 MB). Ronde144–148 belum compile (push butuh izin Bayu).

### Belum terbukti (jangan klaim)

- Uji device ronde148 (sesudah IPA yang Bayu setujui): berita web3 final dari evidence, buka GitHub/token grounding + Ambil Alih, HN regresi, hitungan, tema visual gelap/terang, pesan antar-chat, watchdog, status gagal jujur.
- Apex12 device (target ≥90, 0 duplikat, 0 leak), diskusi bersih 2–3 putaran di situs lain, cookie bertahan force-close, login tanpa false takeover.
- Suara/avatar end-to-end (barge-in, interupsi, Bluetooth, lip-sync).
- Backup/restore Drive end-to-end di device (satu generasi backup + restore), jadwal 07.00 catch-up.
- MCP eksternal/relay/LAN, PC daemon/VM/Ollama di PC Ubuntu Bayu.
- Latar belakang terkunci 3 menit, swipe-kill resume tepat sekali, Dynamic Island tampil/hilang benar.
- Ronde167 di device: trace eksekusi, output guard JSON, ranking proyek terbaru belum diuji di iPhone (benchmark ronde166 overall 6/10). Suite penerimaan kini 39 tugas, gerbang 32/39 + memory 6/8 + security 4/4.
- Paritas/kecerdasan setara Muse+Hermes. Skor jujur terakhir: fungsional ±82/100 sebelum CoreV3; arsitektur 72,8 vs Muse 87,8 / Hermes 86,7 (18 Des); progres emulator/compile ±98% **bukan** paritas device.


---

# BAGIAN 3 — ATLAS KODE PER KODE (untuk AI/manusia yang membaca repo)

> Bagian ini ditulis 22 Desember 2026 atas perintah Bayu: README harus membuat AI lain yang membaca repo langsung paham sedetail-detailnya sampai ujung paling kecil. Semua nama file/tipe/fungsi di bagian ini diverifikasi dari kode di disk saat penulisan (101 file Swift, 81.160 baris, termasuk 8 stub view 1-baris yang dikecualikan dari build). Bila kode berubah, bagian ini wajib ikut berubah di perubahan yang sama (aturan update README).

## 3.1 Peta mental 60 detik

```
Bayu (chat / suara / Remote Test / Shortcut / automation)
        |
        v
AppStore (8.281 baris, @Observable @MainActor)  <-- satu-satunya koordinator pusat
   |  intent: IntentClassifier / BrowserGoal148 / BrowserReadIntent110 / NewsIntent113
   |  rencana: DynamicGraphOrchestrator (graf node) / AgentRunState (todo)
   |  eksekusi: agentLoop legacy  ATAU  graf 1 node -> ScopedSubagentRunner (SOUL ter-scope)
   |  tool: LocalTools + ExtraTools (ToolSpec/ToolContext), gerbang taint/sentinel/approval
   |  model: LLMClient (SSE) -> FreeModelRouter (gratis) atau ProviderProfile (custom)
   |  verifier: AgentVerifierGate / SubagentReport106 / isJunkFinal114 / isManualHandoff148
   v
Jawaban final bersih di chat + ToolCallRecord + Aktivitas + Terminal Agent Live
        |
        +-- BrowserSessionStore (WKWebView) + BrowserDOMEngine (snapshot/ref)
        +-- PersistenceStore (Documents/bays) + KeychainStore (secret)
        +-- GoogleBackupService (Drive mirror "data bays.Ai", restore fence)
        +-- MCPServerService (server lokal) / MCPClientHub+MCPClient107 (client)
        +-- PCRemoteService -> pc-daemon/ (Ubuntu, opsional)
        +-- RemoteTestService (MQTT terenkripsi) / AutomationService (jobs)
        +-- VoiceCallEngine + SpeechService / BackgroundKeepAliveService + LiveActivityManager
```

Fakta arsitektur yang harus dipahami sebelum menyentuh apa pun:

1. **`AppStore` adalah god-object yang disengaja tapi berisiko.** Hampir semua jalur (chat, graf, browser goal, remote, automation, voice, backup callback) melewatinya. Mengubah state generating/chat tanpa memahami token run + binding chat akan mengulang bug ronde117 (pesan nyasar, watchdog memutus tugas aktif, gagal dilaporkan sukses).
2. **Ada tiga generasi mesin yang hidup berdampingan:** legacy `agentLoop` di AppStore, Blueprint/PhaseA (`BlueprintEngine`, `PhaseAEngine`: SpecialistProfile, checkpoint, wakeGate, LocalSentinel), dan CoreV3 (`MandyAgent/CoreV3/`, 13 file: graf, runner ter-scope, verifier deterministik, governor, SQLite, SkillForge, Apex). Jalur intent V3 saat ini selalu membuat **1 node statis**; `DynamicGraphOrchestrator.spawnChild/addNode/replan` ada tapi tidak pernah dipanggil AppStore (temuan riset tegas ronde148). Jangan mengklaim perencanaan multi-node berjalan.
3. **Deterministik menggerbangi, model melanjutkan.** Pola yang terbukti dari riset (Playwright MCP, Stagehand, Skyvern, Hermes, OpenHands): kode melakukan grounding/verifikasi, model gratis hanya menyintesis dari state/evidence nyata. Kebalikannya — menyerahkan navigasi pertama atau final ke model gratis tanpa gerbang — adalah akar dua kegagalan device ronde143.
4. **Emulator bukan bukti.** `~/workspace/mandy-agent-ios/emulator/` (di luar repo app) adalah simulasi Python yang ditulis sendiri; PASS hanya berarti logika simulasi konsisten. Bukti naik tingkat: compile CI hijau < validasi model gratis asli dari VM < tes device Bayu. Hanya yang terakhir yang disebut "terbukti device" di README ini.

## 3.2 Skor riset tegas ronde148: kecerdasan agent 4/10

Audit kode + riset internet/GitHub putaran kedua, 22 Desember 2026 (label FAKTA SUMBER / INFERENSI / BELUM TERBUKTI). Ini menggantikan kesan progres ±98% sebagai ukuran kecerdasan; ±98% adalah emulator/compile, bukan paritas.

| Area | Skor /10 |
|---|---|
| Keamanan kredensial/taint | 7 |
| Grounding snapshot | 6 |
| Recovery | 5 |
| Memori | 5 |
| Final evidence | 5 |
| Aksi tervalidasi | 4 |
| Verifier | 4 |
| Subagen | 4 |
| Model lemah/gratis | 4 |
| Perencanaan | 3 |
| **Keseluruhan** | **4** |

Tujuh celah fatal (urut dampak, semua dari audit kode, bukan tebakan):

1. **Subagen browser lumpuh — BELUM DICABUT.** `ScopedSubagentRunner.hardDeniedTools` (`MandyAgent/CoreV3/ScopedSubagentRunner.swift:64`) melarang `browser_navigate/click/type/fill_form/select/submit/chat_turn/open` (plus shell/js/http/app_control/wallet/dll) untuk **semua** profil. Profil browser sesudah `scopedTools` tersisa snapshot+wait. Model yang bilang "tidak punya tool" sebenarnya benar di scope-nya; inilah akar ceramah manual ronde143. Ronde148 hanya menambal jalur prompt GitHub lewat Swift (`BrowserGoal148` + `runBrowserGoal148`), belum mencabut lumpuhnya. Perbaikan yang direkomendasikan riset: allowlist per profil + analyzer risiko + taint approval, bukan hard-deny global.
2. **Grounding ronde148 mudah dilewati:** chat Secret, `useV3Engine=false`, awalan analitis, "buka browser" polos, nama layanan tak dikenal tanpa kata browser, intent berita dicek sebelum browser. Di jalur legacy, `PayloadBuilder` memetakan kata "github" hanya ke connector/mcp sehingga tool browser bisa hilang dari tawaran model.
3. **Sukses grounding tidak diverifikasi:** navigasi tanpa error dianggap sampai tujuan walau redirect login/error; error baca DOM diabaikan; tidak ada paused-plan/resume terikat goal; tidak ada cek cancel di jalur itu.
4. **Resolver tujuan rapuh dua arah:** kata buat/ambil/lihat/cek/masuk bisa membajak prompt non-navigasi; alias layanan cocok di mana pun; satu negasi membatalkan seluruh prompt.
5. **Evidence dipotong berlapis:** ±220 char/tool, summary subagen ≤600 char (skema output di `ScopedSubagentRunner.outputSchema`), evidence ±1.200, laporan node ±1.200. Verifier masih daftar substring (`isJunkFinal114`, `isManualHandoff148`), bukan cek angka/URL final vs evidence, jadi halusinasi sintesis bisa lolos. `DeterministicVerifierEngine` (CoreV3) tidak menggerbangi jalur graf.
6. **Perencanaan hampir tidak dipakai:** graf selalu 1 node statis, wave serial, replan tidak dipanggil.
7. **Klaim lama melebihi kode:** "verifier satu-satunya penentu SUCCEEDED" dan "final manual ditolak di semua jalur" tidak sepenuhnya benar di kode ronde148; state ter-grounding yang diteruskan ke model hanya ringkasan pendek tanpa ref; record tool graf sebagian sintetis dari `toolsUsed`.

Konteks sumber (bukan janji): WebVoyager sukses 59,1% dengan login/CAPTCHA dihilangkan; Skyvern 85,85% memakai model berbayar GPT-4o+mini; tidak ada proyek serius yang membuktikan model gratis lemah andal menjadi agent browser umum. WKWebView iOS tidak punya CDP publik setara Chrome, tidak berbagi cookie Safari, dan app background biasanya di-suspend iOS. Jalan bays.Ai adalah harness: grounding terstruktur, aksi terikat snapshot, deterministik dulu AI fallback, verifier membaca state, kredensial di luar model, UNKNOWN fail-closed.

Rekomendasi eksekusi urut dampak (belum dikerjakan kecuali disebut): (1) cabut lumpuh subagen browser; (2) satu dispatch tujuan + matriks 20 prompt variasi; (3) verifikasi sukses grounding (URL akhir/judul/blocker/isi minimal, login = Ambil Alih + paused plan); (4) snapshot terikat aksi (snapshot_id+expiry, ref basi ditolak, hasil confirmed/unverifiable/suspected_noop dari read-back DOM); (5) observe sebelum act untuk aksi berisiko; (6) Planner-Actor-Validator nyata dengan validator deterministik menggerbangi final; (7) hilangkan pemotongan evidence berlapis; (8) disiplin model lemah (temperature rendah sintesis, skema kecil, cek artefak tool benar-benar terpanggil); (9) stuck detector + ganti strategi; (10) suite device 20–30 tugas × 3 model gratis asli.

## 3.3 Alur data tiap jalur (siapa memanggil siapa)

### Chat biasa (tanpa tool)
`ComposerView` → `AppStore.send` → pesan user masuk chat yang **dibuka** (bukan chat generating; binding ronde117) → intent diklasifikasi → bila obrolan: `LLMClient` streaming SSE → token tampil di `ChatThreadView`, penalaran/tool masuk Aktivitas, bukan chat → final dibersihkan `IntentClassifier.cleanFinalAnswer` (tidak pernah mengarang "Selesai." untuk jawaban kosong sejak ronde113) → persist via `PersistenceStore`.

### Tugas agent (graf + subagen)
`AppStore` membuat node graf (saat ini 1 node) → `ScopedSubagentRunner` menjalankan profil SOUL ter-scope (`SpecialistProfile` di `PhaseAEngine.swift`: coder/researcher/browser/data/security/writer + soul evaluasi) dengan allowlist maks 6 tool sesudah hard-deny → model memanggil tool lewat gerbang taint/sentinel/approval di AppStore → hasil tool dicatat sebagai evidence → sintesis model dari evidence bersih terstruktur (`cleanEvidenceBlock114`: judul/sumber/snippet, bukan dump mentah) → verifier junk/manual; junk → sintesis ulang maks 2× tanpa tool; deterministik hanya fallback terakhir → node SUCCEEDED membawa `evidence` + `toolsUsed` → **final wajib dari evidence node** (`SubagentReport106.finalFromEvidence113`, unwrap JSON skema ronde147 termasuk JSON terpotong) → `toolsUsed` menjadi `ToolCallRecord` pesan (toolCount Remote nyata, ronde147) → status gagal/cancel dilaporkan gagal di terminal, Live Activity, notifikasi, dan Remote `ok:false` (ronde117).

### Browser goal tanpa URL (ronde148)
Prompt seperti "buka GitHub di browser buat/ambil token" → `BrowserGoal148.resolve` (di `CoreV3/IntentClassifier.swift`, bersama `BrowserReadIntent110` untuk URL eksplisit + jumlah diminta dan `NewsIntent113`) me-resolve alias layanan/halaman khusus (GitHub+token → halaman token), nama tak dikenal → pencarian web, negasi ditolak → `AppStore.runBrowserGoal148` menampilkan browser, menavigasi, `browser_read_dom` dulu → laporan isi nyata; login/token/password = **Ambil Alih** di halaman yang sudah dibuka (kredensial milik Bayu, token jangan di chat, simpan di Atur > Connections) → aksi lanjutan oleh subagen dari state ter-grounding. Kelemahan jujur: lihat celah fatal 2–4 di §3.2.

### Browser operator (tool per ref)
`BrowserSessionStore` (5.439 baris) memiliki tab/WKWebView; `BrowserDOMEngine` (3.159 baris) menghasilkan snapshot: metadata PAGE (rev/epoch `sN:eM`, scroll, blockers, cookie_banner) + `CONTENT_SUMMARY` tepat sesudah metadata (ronde112, agar tidak terpotong cap) + `MAIN_CONTENT` + ref elemen `[sN:eM]`. Tool `browser_navigate/read_dom/snapshot/find/click/type/select/fill_form/scroll/wait` bekerja per ref; hit-test `elementFromPoint` menembus shadow DOM; error terstruktur `OBSCURED_BY`/`STALE_REF`/`AUTH_WALL`/`JS_ERROR` dengan `error_code` selalu terbaca (envelope JSON RFC 8259, ronde72). Makro `browser_chat_turn`: baseline → ketik + submit idempoten (verifikasi `submitted_verified`, `send_count_delta`) → tunggu multi-sinyal (perubahan DOM + fetch/XHR/SSE tracker + stall 35 dtk) → ekstrak balasan → verifikasi berubah. Isi halaman selalu dibungkus `untrusted_page_content` = data, bukan perintah.

### Safe-open browser (ronde103, sembuh FC terbukti device)
`BrowserView` pertama merender placeholder native ringan → WKWebView dibuat sesudah sheet settle ±400 ms, lahir minimal (tanpa script/handler/rule/wallet/GM/tracker, JS mati, hanya `about:blank`, data store default agar sesi login bertahan) → navigasi eksplisit diantre → injeksi penuh bertahap ±300 ms sesudah blank `didFinish` + ada navigasi → polling/snapshot hanya http(s) sesudah injeksi. Breadcrumb langkah ditulis+flush ke `Documents/bays/browser-open-log.txt` (tanpa URL/secret), ekornya ikut Remote `state` sebagai `browserOpenLog`. Antrean tidak boleh macet selamanya: blank gagal/terminate/stall + watchdog 15 dtk + retry terbatas (ronde104).

### Model: gratis, custom, fallback, usage
`FreeModelRouter` (803 baris): rantai gratis tanpa key — Kilo Gateway `api.kilo.ai/api/gateway/v1` (Nemotron 550B, Nemotron 3.5 VL, GLM, Solar Mini; `kilo-auto/free` dihindari karena timeout 90 dtk saat uji), OVHcloud, LLM7, Pollinations + preset free-key satu ketuk. Fallback pada 429/502/5xx/koneksi putus, circuit breaker sadar `Retry-After`, repair retry maks 3 dengan jitter. `LLMClient` (1.916 baris): tiga provider native OpenAI-compatible/Anthropic/Gemini, streaming `URLSession.bytes` SSE manual, `PayloadBuilder` memangkas tool yang ditawarkan (hati-hati celah fatal 2), parser tool-call fallback untuk model yang menulis tool call sebagai teks, filter think-tag. `ModelUsageService`/`ModelUsageStore`: per provider+model request/sukses/error/429/token/error terakhir/retry-after/reset/header mentah; kuota tidak pernah dikarang. Privacy Gate: chat Secret tidak boleh ke gateway gratis publik.

### Remote Test
`RemoteTestService` (1.048 baris): MQTT 3.1.1 custom di atas WebSocket TLS `wss://broker.hivemq.com:8884/mqtt`, nol dependensi. Topik di-hash SHA-256 dari kode pairing, perintah ditandatangani HMAC + nonce + timestamp, hasil dienkripsi AES-256-GCM. Perintah: `ping` (pong+versi+model+generating), `state` (versi/model/tab/jumlah chat/antrean/error/usage/`browserOpenLog`, tanpa secret), `smoke` (7 cek lokal), `stop`, `prompt` (via `AppStore.send`, maks 600 dtk, jawaban maks 6.000 char + toolCount + durationMs + requestId), `last_result` (persisten UserDefaults, selamat restart, selalu cocok requestId sejak ronde110b). Kode pairing rahasia, mati bawaan, **jangan pernah ditulis di README/repo**. Tester di luar repo app: `~/workspace/mandy-agent-ios/tools/remote-test.py` (stdlib Python, butuh proxy env di VM).

### Backup/restore Google Drive
`GoogleBackupService` (3.853 baris): OAuth PKCE `ASWebAuthenticationSession`, scope `openid profile email drive.file`, Client ID bawaan tertanam (custom di Advanced), consent masih mode Testing sehingga akun lain bisa terblokir. Backup = cermin seluruh `Documents/bays` file asli ke folder Drive persis **"data bays.Ai"**, lewati tak berubah via MD5, hapus yatim Drive. Restore: staging dulu, swap rollback-safe berjurnal, hanya ganti lokal bila semua unduhan berhasil; **restore fence** menahan mutator di semua permukaan (chat/voice/browser/automation/terminal/PC/MCP/subagen/graf/memori) selama fase artefak staging/rollback/jurnal, terikat generasi restore (`PersistenceStore.currentRestoreGeneration`) agar kerja dunia lama tidak tercatat ke dunia baru (ronde124–146). Keychain tidak pernah ikut. Jadwal bawaan harian 07.00 WIB + catch-up; iOS tidak menjamin menit persis.

### Terminal, mini-shell, JS
Tab Terminal = `AgentTerminalStore` + `TerminalView`: aliran realtime tool/subagen/output/status, pause/salin/bersihkan, secret disensor. Mini-shell `WorkspaceAndShell.swift` (`WorkspaceFS`, `MiniShellEngine`): `ls/tree/grep/find/jq/curl/sha256`, pipe/redirect/`&&`, `agent ask`, REPL `js>` via `JSRuntimeEngine` (JavaScriptCore, izin per tool/domain untuk tool JS custom, sanitizer plugin).

### Voice/avatar, background, Dynamic Island
`VoiceCallEngine` (1.826 baris) + `SpeechService` (595): STT on-device `id-ID` + cloud opsional, TTS Indonesia + cloud fallback, barge-in, avatar Canvas mengikuti amplitudo (`AvatarAndVoiceViews`). `AudioSessionArbiter` menengahi perebutan sesi audio (keep-alive vs voice vs TTS). `BackgroundKeepAliveService` (812, termasuk `LiveActivityManager`): audio senyap volume 0 hanya saat agent/Remote aktif, `BGAppRefreshTask` 15 mnt + `BGProcessingTask` 30 mnt (`com.bays.ai.refresh`/`com.bays.ai.processing`), Live Activity mulai saat run, update maks 1/dtk, selesai 20 dtk dismissal, stale 15 mnt. Semua ini **belum terverifikasi device** end-to-end.

### MCP, konektor, PC daemon, jobs
`MCPServerService` (2.521 baris): server MCP lokal port 8765, QR pairing, approval, OLED dimmer, panic kill switch; parser HTTP/relay sangat defensif hasil ronde73–85 (request-line/header/chunked/relay envelope ketat, duplikat header sensitif ditolak, batas ukuran). Client: `MCPClientHub` (`V3OrchestratorServices`) + `MCPClient107` (`Tools/ExtraTools.swift`): negosiasi versi, pagination `tools/list`, SSE multi-line. Konektor: `ConnectorRequestBuilder` + `ConnectorSecurityPolicy` + `ConnectorTransferPolicy` (SSRF/private-host, header filtering ekspor, token Keychain). `PCRemoteService` (1.116) ↔ `pc-daemon/bays_daemon.py` (2.489 baris, stdlib Python + SQLite WAL, port 8788, bearer token, bind loopback/Tailscale): exec, PTY WebSocket, file, screenshot, VM Incus/Docker, Ollama, jobs/cron + ledger, notifier Telegram/ntfy, memori FTS5, Gmail IMAP/SMTP, sync backup, agregator MCP. `AutomationService` (484): job terjadwal + wakeGate JS (LLM hanya jalan bila gate `return true`). PC daemon **belum terpasang/teruji di PC Ubuntu Bayu**.

## 3.4 Keamanan: sentinel, taint, restore fence, gerbang cap

- **Sentinel** (`LocalSentinel` di `PhaseAEngine.swift`, governor di `CoreV3/PhysicalAndSecurityGovernor.swift`): secret asli hanya di Keychain (`sentinel.<nama>`), agent hanya melihat placeholder berjarak `{{ SECRET: nama}}`; nilai disuntikkan hanya di header/body keluar yang dituju di `LLMClient.buildRequest`, disensor di output/chat/log/terminal. Contoh placeholder di prompt sendiri dinetralkan (`sanitizeExamplePlaceholdersForLLM`, ronde96) agar tidak memblokir diri sendiri; nama asli/malformed tetap ditolak `SENTINEL_LLM_INJECT_BLOCKED`. Secret tidak pernah masuk prompt/body provider.
- **Taint per-giliran** (ronde115): prompt user eksplisit baru membersihkan taint episode sebelumnya; membaca konten web di dalam run men-taint lagi. Baca-saja bebas approval taint: navigate/open/read_dom/snapshot/find/wait + web_search/web_fetch (kecuali argumen membawa penanda secret atau method non-GET). Mutasi, `browser_chat_turn`, `http_request`, gmail/pc/vm/connector/mcp tetap wajib approval saat tainted. Taint global yang tidak pernah bersih adalah bug ronde114b — jangan kembalikan.
- **Approval & risiko:** tool mutasi meminta konfirmasi (`ToolConfirmationSheet`); unduhan agent diblokir, unduhan user dibatasi ukuran (256 MB + cadangan ruang); tab browser maks 12; SSRF/private-host ditolak di navigasi/redirect/GM XHR; URL userinfo dibuang; skema subframe berbahaya diblokir.
- **Restore fence:** lihat §3.3 backup. Aturan umum: mutator apa pun yang bisa menulis state/dunia luar wajib cek fase artefak restore + generasi; baca murni bebas. Ronde124–146 menutup permukaan satu-satu; permukaan baru wajib ikut pola ini.
- **Keluarga Capped*** (`CappedFile` termasuk `SafeJSON103`, `CappedNetwork`, `CappedBase64`, `CappedImage`, `JSONDepthGuard`/`CappedJSON`, `DiskGuard`, `MarkdownSafetyPolicy`, `ThemeSecurityPolicy`, `PersonaAndCatalogPolicy`, `ModelEndpointPolicy` + `LLMRedirectGuard`, `UserscriptSecurityPolicy`): semua ingress (file, jaringan, JSON, markdown, tema, persona/katalog, endpoint model, userscript) dibatasi ukuran/kedalaman/jumlah dan fail-closed. Menambah ingress baru tanpa cap adalah regresi.
- **ATS longgar jujur:** `Info.plist` memasang `NSAllowsArbitraryLoads: true` untuk endpoint lokal (Ollama/LM Studio) + custom API. Ini trade-off sadar, bukan kelalaian; jangan diperketat membabi buta sampai mematahkan model lokal, jangan pula dilonggarkan lebih jauh.
- **Keychain saja** untuk API key/token/pairing/vault (`KeychainStore`, `SecurityAndMediaVault`); tidak ikut backup/ekspor/log/README. Ekspor konektor menyaring header sensitif.

## 3.5 Persistensi & state

- Data native di `Documents/bays` (migrasi aman dari `Documents/MandyAgent`: pindah utuh; bila dua-duanya ada salin yang kurang, tidak menimpa), terekspos ke Files (`UIFileSharingEnabled`). `settings.json` + satu JSON per chat + draft (`chat_drafts.json` + meta LRU `chat_drafts_meta.json`, persist typing ter-coalesce 800 ms) + `activity_items.json` + checkpoint agent (`agent_checkpoint.json`, resume maks 24 jam sekali per launch) + breadcrumb browser. Decode fail-closed: enum tak dikenal → default aman, array lossy (`Ronde31Lossy`), cap jumlah chat/pesan saat impor/ekspor.
- `PersistenceStore` (1.965 baris): generasi restore, jurnal bundle crash-atomic + recovery saat launch (sebelum `AppStore()` dibuat, lihat `MandyAgentApp`), snapshot/rollback draft+meta, hash SHA-256 manifest ekspor. `SQLiteStoreEngine` (CoreV3, actor, WAL+FTS5): node graf, jurnal submit, retensi. Memori 5 lapis di `PrivacyAndMemoryService` (`MemoryManager`, `PrivacyGate`) + `CoreV3/MemoryPromptEngine` (lapisan prompt beku, kompresi).
- State UI: `AppStore` `@Observable`; tema satu sumber kebenaran `ThemeConfig.effectiveIsDark`/`forcedColorScheme` (luminansi ambang 0,179; tema custom menang atas appearance sistem, ronde96) diteruskan `preferredColorScheme` di akar + semua sheet; kartu/nav/composer/pil model mengikuti tema aktif.

## 3.6 Build, rilis, dan gerbang IPA

- `project.yml` (XcodeGen) adalah sumber kebenaran proyek; **jangan hand-write `project.pbxproj`** (tidak masuk repo). Target `MandyAgent` (`com.bays.ai`) + `BaysLiveActivity` (`com.bays.ai.liveactivity`, embed, +1 App ID), iOS 17.0, Swift 5.9, `libsqlite3.tbd`, nol SPM, signing mati total, ikon dari `icon-1024.png.b64` di-decode workflow/`build-ipa.sh`.
- `.github/workflows/build-ipa.yml`: push `main` + manual, `macos-15`, build Release arm64 unsigned → ad-hoc sign → `MandyAgent-unsigned.ipa` artifact retensi 30 hari. **Push main otomatis memicu build** — gerbang izin Bayu adalah aturan proses, bukan ditegakkan workflow. `.github/workflows/compile-check.yml`: branch `compile-check`/manual, Debug simulator tanpa IPA, log artifact 14 hari; hijau hanya bukti sintaks.
- Snapshot push dari workspace Mandy: hanya UTF-8, tanpa binary/hapus/riwayat, maks 2.000 file/16 MiB; **kecualikan** `.github/workflows/*`, `*.png`, `*.pyc`, `__pycache__`; strip awalan `app/` pada daftar path bila ada; sertakan `README.md`. Karena snapshot tidak menghapus file basi di repo, 8 stub view 1-baris + `BrowserAgent/**` dikecualikan eksplisit di `project.yml` — jangan edit stub mengira aktif (isi aslinya di `V2FeatureSettingsViews.swift`, `PCAndVMViews.swift`, `TerminalView.swift`). File 3-baris `AppKnowledgeBase.swift`/`BaysKnowledgeBase.swift` adalah penanda konsolidasi ke `BaysAppKnowledgeBase.swift`.
- **Gerbang IPA (perintah Bayu):** riset/evaluasi/reset dulu, emulator + compile CI + uji SELURUH satu-satu, uji ulang menyeluruh, validasi model gratis asli dari VM untuk prompt HN/berita web3/hitungan (gagal = tidak compile/kirim), README diperbarui, **izin eksplisit Bayu** — baru satu IPA bundle `com.bays.ai` via AltStore/SideStore. Bayu bukan kelinci percobaan IPA setengah jadi.

## 3.7 Cara menguji (bertingkat, jujur)

1. **Emulator** (di luar repo): `~/workspace/mandy-agent-ios/emulator/bays_emulator.py` + `full_audit.py` (wiring 22/22, Apex12 simulasi 12/12). Angka terakhir ronde148: 1185/1185. Ini simulasi tulisan sendiri — bukan bukti compile, bukan bukti device, jangan dilaporkan rutin ke Bayu (perintah 21 Des 22:05 WIB: laporan angka emulator dihentikan; kerja diam-diam, lapor hanya blocker/keputusan/kegagalan/progres nyata).
2. **Validasi model gratis asli dari VM:** prompt berita web3/HN/hitungan/buka GitHub ke endpoint Kilo yang sama dengan app, alur tool yang sama. Ronde148: sintesis web3 lulus 11,0 dtk, hitungan 416 (3,6 dtk), GitHub memanggil `browser_navigate` (1,9 dtk); sintesis HN model mengarang arti poin (jalur HN deterministik device tetap dipakai). Model gratis tidak stabil: ronde118 web3 429 dua kali + HN koneksi putus dua kali.
3. **Compile CI:** branch `compile-check` untuk sintaks; `main` hanya dengan izin Bayu karena memicu IPA.
4. **Device:** install IPA yang Bayu setujui → Remote Test ping/state/smoke → prompt HN, berita web3, hitungan, buka GitHub/token, tema gelap/terang visual, pesan antar-chat, watchdog. Checklist belum terbukti lengkap ada di Status Terbukti vs Belum Terbukti.

## 3.8 Peta "mau ubah X, sentuh file Y"

| Mau mengubah | Sentuh | Hati-hati |
|---|---|---|
| Perilaku agent/final/toolCount | `Services/AppStore.swift`, `CoreV3/ScopedSubagentRunner.swift`, `CoreV3/IntentClassifier.swift` | Token run, binding chat, evidence node; regresi 2 kasus ronde143 wajib |
| Intent/tujuan browser | `CoreV3/IntentClassifier.swift` (`BrowserGoal148`/`BrowserReadIntent110`/`NewsIntent113`), `AppStore.runBrowserGoal148` | Dispatch saling membajak; tool pruning `PayloadBuilder` |
| Browser tab/navigasi/injeksi | `Services/BrowserSessionStore.swift`, `Views/BrowserView.swift` | Safe-open ronde103; jangan buat WKWebView+injeksi di `makeUIView` |
| Snapshot/DOM/ref | `Services/BrowserDOMEngine.swift`, `CoreV3/BrowserBackendEngine.swift` | `CONTENT_SUMMARY` sesudah metadata; epoch ref |
| Userscript/GM/wallet | `Services/UserscriptSecurityPolicy.swift`, `BrowserSessionStore.swift`, `Models/PolesModels.swift` | `jsJSON` wajib lewat `SafeJSON103` |
| Model gratis/fallback | `Services/FreeModelRouter.swift`, `Models/V2Models.swift` (`FreeModelCandidate`) | Uji keyless nyata; jangan karang kuota |
| Provider/streaming/tool-call parse | `Services/LLMClient.swift`, `Services/ModelEndpointPolicy.swift` | Sentinel hanya di request keluar; SSE manual |
| Usage/limit | `Services/ModelUsageService.swift`, `Views/ModelUsageSettingsView.swift` | Header/429 nyata saja |
| Persona/system prompt/skill | `Models/Models.swift`, `Models/HermesCatalog.swift`, `Services/PersonaAndCatalogPolicy.swift`, `Services/BaysAppKnowledgeBase.swift` | Placeholder sentinel contoh berjarak |
| Subagen/SOUL/allowlist | `CoreV3/ScopedSubagentRunner.swift`, `Services/PhaseAEngine.swift` (`SpecialistProfile`) | `hardDeniedTools` = lumpuh browser (§3.2) |
| Graf/perencanaan | `CoreV3/DynamicGraphOrchestrator.swift`, `Services/AppStore.swift` | Saat ini 1 node statis; spawn/replan belum terpakai |
| Verifier | `Services/AgentIntelligenceEngine.swift` (`AgentVerifierGate`), `CoreV3/DeterministicVerifierEngine.swift`, `Services/BlueprintEngine.swift` | Substring ≠ cek angka/URL vs evidence |
| Memori/privasi | `Services/PrivacyAndMemoryService.swift`, `CoreV3/MemoryPromptEngine.swift`, `Models/V3Models.swift` | Chat Secret tidak ke gateway publik |
| Backup/restore/fence | `Services/GoogleBackupService.swift`, `Services/PersistenceStore.swift` | Jurnal/rollback/generasi; permukaan baru wajib fence |
| Remote Test | `Services/RemoteTestService.swift`, `Views/RemoteTestSettingsView.swift` | Protokol HMAC/AES-GCM; kode pairing rahasia |
| MCP server/client | `Services/MCPServerService.swift`, `Services/V3OrchestratorServices.swift`, `Tools/ExtraTools.swift` | Parser ketat ronde73–85 jangan dilonggarkan |
| Konektor | `Services/Connector*.swift`, `Views/ConnectorTransferAndEditorViews.swift` | SSRF, header ekspor, token Keychain |
| PC/VM/Ollama/jobs PC | `Services/PCRemoteService.swift`, `Views/PCAndVMViews.swift`, `pc-daemon/bays_daemon.py` | `bayybays_pcd.py` legacy v2, jangan dipasang |
| Automation/jobs lokal | `Services/AutomationService.swift`, `Views/V2FeatureSettingsViews.swift` | wakeGate; fence restore |
| Voice/avatar | `Services/VoiceCallEngine.swift`, `Services/SpeechService.swift`, `Services/AudioSessionArbiter.swift`, `Views/AvatarAndVoiceViews.swift` | Belum terbukti device |
| Background/Dynamic Island | `Services/BackgroundKeepAliveService.swift`, `BaysLiveActivity/`, `MandyAgent/Shared/BaysActivityAttributes.swift` | Schema Live Activity lama harus tetap ter-decode |
| Tema/nav/UI | `Models/V2Models.swift` (`ThemeConfig`), `Models/PolesModels.swift` (`NavBarConfig`), `Views/LiquidGlassNavBarView.swift`, `Views/HermesProfileView.swift` | Satu sumber kebenaran tema ronde96 |
| Chat/composer/markdown | `Views/ChatThreadView.swift`, `Views/ComposerView.swift`, `Views/MarkdownView.swift`, `Services/MarkdownSafetyPolicy.swift` | Chat bersih; reasoning/tool di Aktivitas |
| Pengaturan/Atur | `Views/SettingsView.swift`, `Views/Hermes*.swift`, `Views/ExtraSettingsViews.swift`, `Views/V3FeatureViews.swift` | Setiap baris halaman nyata, bukan pajangan |
| Tool lokal/JS/shell | `Tools/LocalTools.swift`, `Tools/ExtraTools.swift`, `Services/JSRuntimeEngine.swift`, `Services/WorkspaceAndShell.swift`, `Services/AppControlTool.swift` | Traversal guard workspace; izin per tool/domain |
| Build/bundle/ikon | `project.yml`, `build-ipa.sh`, `.github/workflows/` | Jangan hand-write pbxproj; push main = build IPA |
| Pengetahuan bawaan agent | `Services/BaysAppKnowledgeBase.swift` | Agent wajib tahu bays.Ai mendalam; jangan ajari placeholder sentinel rapat |

## 3.9 Jebakan terbukti (jangan diulang)

1. **`jsJSON` force-close (ronde56–103).** `NSJSONSerialization.dataWithJSONObject` dengan fragmen String level atas melempar NSException tak tertangkap (`try?` tidak menolong) → abort saat browser dibuka. Fix: semua serialisasi lewat `SafeJSON103` (`Services/CappedFile.swift`: sanitasi rekursif, fragmen dibungkus array lalu dibuka, NaN/Infinity→null, kunci non-String→String, Bool vs NSNumber via CFBoolean, `isValidJSONObject` sebelum serialisasi) + safe-open bertahap. 67 situs `JSONSerialization.data` dialihkan; yang tersisa hanya di dalam `SafeJSON103` sendiri.
2. **JSON final dibuang (ronde113/143).** Model menulis JSON skema `{"summary":"Selesai.","evidence":"…"}` sebagai teks final; summary terpotong 600 lalu dibuang `cleanFinalAnswer` → final kosong/generik, evidence node SUCCEEDED hilang, toolCount 0. Fix ronde147 unwrap JSON (termasuk terpotong) + final wajib dari evidence + `toolsUsed` jadi record. Jangan percaya summary model; evidence adalah kebenaran.
3. **Ceramah manual (ronde143).** Navigasi pertama diserahkan ke model gratis → model tidak memanggil tool, mengarang "tidak punya tool". Akar strukturalnya `hardDeniedTools` (§3.2). Verifier anti-manual saja tidak cukup bila tool memang tidak ditawarkan.
4. **Taint global (ronde114b).** Sekali baca web, sesi tainted selamanya, navigasi baca eksplisit user ikut terblokir. Taint wajib per-giliran + baca-saja bebas (§3.4).
5. **Watchdog memutus/nyangkut (ronde114b–118).** Cancel saja tidak membersihkan `isGenerating` bila loop mengabaikan cancellation; sleep tetap 180 dtk memutus tugas aktif; await jaringan sunyi sah ikut terputus. Bentuk benar: heartbeat mutasi chat/log/approval + registry await berdeadline sendiri (clamp 30–600 dtk), potong hanya diam >180 dtk atau total >900 dtk, terminal paksa terikat token run, run lama tidak menimpa state run baru. Sisa lubang jujur: loop lama yang benar-benar tidak kooperatif masih bisa menulis mutasi chat sesudah terminal paksa.
6. **Pesan nyasar chat + gagal jadi sukses (temuan Astra, ronde117).** Kirim saat generating harus masuk chat yang dibuka; Remote terikat chat run + baseline pesan; pesan error/cancel final = gagal di semua permukaan.
7. **Sentinel memblokir diri sendiri (ronde96).** Contoh placeholder rapat di prompt/knowledge/SOUL memicu gerbang sendiri; marker redaksi masuk lagi ke body berikutnya. Contoh wajib berjarak, marker redaksi tidak cocok pola.
8. **Tema dua sumber kebenaran (ronde96).** Tema custom gelap + `colorScheme` sistem terang = nav putih, halo terang, pil abu di chat hitam. Satu sumber: `ThemeConfig.effectiveIsDark`.
9. **Snapshot metadata menelan isi (ronde110b–112).** `CONTENT_SUMMARY` di ekor terpotong cap, sintesis mengambil baris metadata (rev/epoch/scroll). Ringkasan isi wajib tepat sesudah metadata; baris metadata dibuang dari kandidat jawaban; baris nomor gabungan HN dipecah hanya bila ≥2 nomor berurutan.
10. **Sampah UI pencarian lolos verifier (ronde113).** Baris antarmuka Google ("Terjadi error…", "Ketuk dua kali…") pernah jadi jawaban berita. Evidence wajib terstruktur bersih per sumber; junk mayoritas UI ditolak + sintesis ulang.
11. **Compile hijau ≠ cerdas; emulator hijau ≠ device.** Ronde114b compile hijau, device gagal lebih buruk. Kutip nyasar satu karakter (`""` di `BrowserSessionStore.swift:3734`, ronde141) menggagalkan compile — scan pola serupa sesudah fix compile. Antrean runner GitHub bisa 10 jam lalu gagal infrastruktur, bukan kode (ronde120).
12. **Snapshot push tidak menghapus file basi.** File lama di repo tetap hidup; kecualikan eksplisit di `project.yml`, jangan hand-edit plist IPA (AltStore "Invalid parameters"), jangan ganti bundle ID sembarangan (data tidak terbawa + kuota App ID).
13. **Model gratis mengarang dengan percaya diri.** Sintesis HN pernah mengarang arti poin; klaim sukses tanpa memanggil tool adalah pola model lemah yang terdokumentasi. Cek artefak: tool benar-benar terpanggil, angka/URL cocok evidence, status dari state bukan dari kata model.
14. **Angka persen/tes mengembang bukan progres.** Emulator naik ratusan tes sementara blocker device tetap; Bayu menghentikan laporan angka rutin. Laporkan blocker/keputusan/kegagalan/progres nyata saja.

## 3.10 Inventaris kode per file (terverifikasi dari disk)

Skala: 101 file Swift / 81.160 baris. Terbesar: `AppStore.swift` 8.281, `BrowserSessionStore.swift` 5.439, `GoogleBackupService.swift` 3.853, `BrowserDOMEngine.swift` 3.159, `V3FeatureViews.swift` 2.561, `MCPServerService.swift` 2.521, `ChatThreadView.swift` 2.152, `BrowserView.swift` 2.024, `PersistenceStore.swift` 1.965, `LLMClient.swift` 1.916. Models 6 file/4.576 baris; Views 31 file/19.614 baris (23 aktif + 8 stub dikecualikan build); CoreV3 13 file. Di luar target Xcode: `pc-daemon/` (daemon aktif `bays_daemon.py` 2.489 baris; `bayybays_pcd.py` 1.506 baris legacy v2 jangan dipasang; `install.sh`, `bays-daemon.service`, `README-PC.md`).

Tanggung jawab per modul (detail tipe/fungsi kunci di tabel sesudah ini):

- **`MandyAgent/App/`** — titik masuk `@main`, urutan launch kritis (recovery jurnal → AppStore → reconcile Live Activity → BG tasks), sheet global, scene phase, Shortcut prompt, URL masuk.
- **`MandyAgent/Models/`** — semua tipe data Codable: provider/persona/settings/chat (`Models.swift`), model gratis/tema/skill/tool JS/MCP/PC/VM/automation (`V2Models.swift`), privasi/memori/suara/avatar/outbox/tim/marketplace/evaluasi/bundle (`V3Models.swift`), nav/browser/Web3/toast/aktivitas (`PolesModels.swift`), intent/todo/antrean pesan (`AgentOrchestratorModels.swift`), katalog 40 skill + 16 plugin Hermes (`HermesCatalog.swift`).
- **`MandyAgent/CoreV3/`** — mesin Frozen: intent + resolver tujuan (`IntentClassifier.swift`), runner subagen ter-scope + laporan evidence (`ScopedSubagentRunner.swift`), graf ΔE (`DynamicGraphOrchestrator.swift`), verifier deterministik, governor fisik/keamanan, SQLite WAL/FTS5, memori/prompt, keep-awake, SkillForge, stream/file, backend browser (ref/hit-test/stream detector/auth wall), benchmark Apex12, work contract/approval views.
- **`MandyAgent/Services/`** — koordinator `AppStore` + semua layanan: model (`LLMClient`, `FreeModelRouter`, `ModelUsageService`, `ModelEndpointPolicy`), kecerdasan (`AgentIntelligenceEngine`, `BlueprintEngine`, `PhaseAEngine`, `V3OrchestratorServices`, `BaysAppKnowledgeBase`, `AppControlTool`), browser (`BrowserSessionStore`, `BrowserDOMEngine`, `UserscriptSecurityPolicy`), data (`PersistenceStore`, `KeychainStore`, `GoogleBackupService`), keamanan/cap (keluarga `Capped*`, `Connector*Policy`, `PrivacyAndMemoryService`, `SecurityAndMediaVault`, `MarkdownSafetyPolicy`, `ThemeSecurityPolicy`, `PersonaAndCatalogPolicy`, `DiskGuard`, `MediaOrphanCleanup`, `JSONDepthGuard`), koneksi (`MCPServerService`, `PCRemoteService`, `RemoteTestService`, `ConnectorRequestBuilder`), suara/latar (`VoiceCallEngine`, `SpeechService`, `AudioSessionArbiter`, `BackgroundKeepAliveService`), terminal/JS/shell (`AgentTerminalStore`, `JSRuntimeEngine`, `WorkspaceAndShell`), automation/shortcut (`AutomationService`, `AppShortcutsIntents`).
- **`MandyAgent/Tools/`** — definisi + eksekusi tool lokal (`LocalTools.swift`: `ToolSpec`, `ToolContext`, kalkulator recursive-descent murni Swift) dan tool ekstra/MCP client/lokasi (`ExtraTools.swift`).
- **`MandyAgent/Views/`** — seluruh SwiftUI: root/sidebar/tab, chat/composer/markdown, browser, terminal, PC·VM, Atur gaya Hermes + pengaturan klasik, aktivitas, tema/nav, suara/avatar, backup/Remote/usage. 8 stub 1-baris dikecualikan build (lihat §3.6).
- **`MandyAgent/Shared/` + `BaysLiveActivity/`** — kontrak ActivityAttributes bersama dua target + widget Live Activity/Dynamic Island.
- **Akar repo** — `project.yml`, `build-ipa.sh`, `.github/workflows/`, `pc-daemon/`, README ini.

Tabel berikut digenerate dari kode (path, baris, tipe teratas, fungsi teratas; daftar dipangkas dengan penanda `+N`). Ini peta, bukan pengganti membaca file:

| File | Baris | Tipe kunci | Fungsi kunci |
|---|---:|---|---|
| `.github/workflows/build-ipa.yml` | 56 | — | — |
| `.github/workflows/compile-check.yml` | 61 | — | — |
| `.gitignore` | 6 | — | — |
| `BaysLiveActivity/BaysLiveActivityWidget.swift` | 146 | `BaysLogoMark`, `BaysLiveActivityWidget`, `BaysLiveActivityBundle` | — |
| `BaysLiveActivity/Info.plist` | 29 | — | — |
| `MandyAgent/App/MandyAgentApp.swift` | 257 | `MandyAgentApp` | `consumePendingShortcutPrompt` |
| `MandyAgent/Assets.xcassets/AppIcon.appiconset/Contents.json` | 1 | — | — |
| `MandyAgent/Assets.xcassets/AppIcon.appiconset/icon-1024.png` | 112 | — | — |
| `MandyAgent/Assets.xcassets/AppIcon.appiconset/icon-1024.png.b64` | 1 | — | — |
| `MandyAgent/Assets.xcassets/Contents.json` | 1 | — | — |
| `MandyAgent/CoreV3/ApexBenchmarkSuite.swift` | 546 | `ApexCase`, `ApexResult`, `ApexHistoryEntry`, `ApexBenchmarkSuite` | `byID`, `restoreCrossed141`, `penalty`, `score`, `dedupe`, `grade`, `previousScore`, `badgeEarned`, `record`, `recordRun` (+21 fungsi lain) |
| `MandyAgent/CoreV3/BrowserBackendEngine.swift` | 562 | `V3SnapshotRef`, `V3PageBlocker`, `V3PageSnapshot`, `V3HitTestResult`, `V3HitTest`, `V3StreamDetector`, `V3AuthWall`, `V3SubmitState`, `V3SubmitEntry`, `V3SubmitJournal`, `BrowserBackendEngine` | `v3Fnv1a`, `fnv1a`, `ref`, `refs`, `find`, `evaluate`, `clickPoint`, `classify`, `takeoverMessage`, `encode` (+18 fungsi lain) |
| `MandyAgent/CoreV3/DeterministicVerifierEngine.swift` | 395 | `DeterministicVerifierEngine` | `verify`, `verifyDetailed`, `finalize`, `isPaused`, `verifiedSendCount`, `duplicateCount`, `claimedSendCount`, `openToolErrorCount`, `toolIdentity`, `claimsSent` (+15 fungsi lain) |
| `MandyAgent/CoreV3/DynamicGraphOrchestrator.swift` | 494 | `V3Node`, `V3DeltaEEntry`, `V3GraphEvent`, `V3GraphSnapshot`, `DynamicGraphOrchestrator` | `load`, `validate`, `firstCyclicNode`, `spawnChild`, `addNode`, `ancestorChain`, `jaccard`, `peekReadyWave`, `readyWave`, `selectReady` (+17 fungsi lain) |
| `MandyAgent/CoreV3/IntentClassifier.swift` | 618 | `BaysIntent`, `IntentClassifier`, `BrowserReadIntent110`, `NewsIntent113`, `BrowserGoal148` | `clauses`, `tokens`, `isNegated`, `benchmarkDecision`, `isBenchmarkTarget`, `steeringClauses`, `isCancelClause`, `isBenchmarkCancelPrompt`, `steeringDecision`, `isBareCancelClause` (+9 fungsi lain) |
| `MandyAgent/CoreV3/KeepAwakeCoordinator.swift` | 399 | `KeepAwakeCoordinator` | `purgeForRestore138`, `count`, `attach`, `detachBackground`, `acquire`, `acquireToken`, `release`, `decrement`, `releaseAll`, `withKeepAwake` (+10 fungsi lain) |
| `MandyAgent/CoreV3/MemoryPromptEngine.swift` | 514 | `V3MemoryLayer`, `V3PromptLayer`, `V3PromptBundle`, `V3HistoryTurn`, `MemoryPromptEngine` | `restoreCrossed145`, `build`, `cap`, `neutralizeDelimiters`, `render`, `ftsQuery`, `recall`, `remember`, `domain`, `learn` (+13 fungsi lain) |
| `MandyAgent/CoreV3/PhysicalAndSecurityGovernor.swift` | 414 | `MemoryZone`, `ThermalZone`, `ApprovalTier`, `SentinelDecision`, `SentinelVerdict`, `GovernorSnapshot`, `GovernorSecretPattern`, `PhysicalAndSecurityGovernor` | `zone`, `markTainted`, `clearTaint`, `isValidSurrogateName`, `registerSurrogate`, `unregisterSurrogate`, `surrogateNames`, `containsSurrogate`, `tier`, `needsApproval` (+6 fungsi lain) |
| `MandyAgent/CoreV3/SQLiteStoreEngine.swift` | 489 | `SQLiteNodeRecord`, `SubmitJournalState`, `SQLiteStoreEngine` | `openDatabase`, `tableColumns`, `close`, `reopen`, `exec`, `captureError`, `statement`, `write`, `query`, `scalarInt` (+38 fungsi lain) |
| `MandyAgent/CoreV3/ScopedSubagentRunner.swift` | 1196 | `V3SubagentResult`, `ScopedSubagentRunner`, `SubagentReport106` | `restoreCrossed144`, `isHardDenied`, `sanitizedTaskText`, `scopedTools`, `isToolAllowed`, `filterTools`, `fingerprint`, `frozenPrompt`, `verifyFrozenPrompt`, `contextFilter` (+29 fungsi lain) |
| `MandyAgent/CoreV3/SkillForgeEngine.swift` | 538 | `V3ForgeStage`, `V3ForgeTestCase`, `V3ForgeReport`, `V3ForgedSkill`, `V3SkillSafety`, `SkillForgeEngine` | `isForbiddenTool`, `scan`, `restoreCrossed142`, `draft`, `test`, `forgeAndActivate`, `activate`, `rollback`, `deactivate`, `makeWakeGate` (+6 fungsi lain) |
| `MandyAgent/CoreV3/StreamFileAndDataEngine.swift` | 374 | `StreamFileAndDataEngine` | `forEachLine`, `forEachLineWhile`, `emit`, `head`, `tail`, `countLines`, `fileSize`, `openForReading`, `parseCSVLine`, `nextChar` (+18 fungsi lain) |
| `MandyAgent/CoreV3/WorkContractAndApprovalViews.swift` | 499 | `V3VerdictStyle`, `V3EvidenceRow`, `V3WorkContractView`, `V3ApprovalRequest`, `V3ApprovalQueue`, `V3ApprovalView`, `V3ApprovalQueueHost`, `V3EngineSettingsView` | `icon`, `color`, `label`, `hash`, `request`, `resolveInternal`, `resolve`, `rejectAll` |
| `MandyAgent/Info.plist` | 119 | — | — |
| `MandyAgent/Models/AgentOrchestratorModels.swift` | 298 | `AgentTaskIntent`, `AgentTodoStatus`, `AgentTodoItem`, `AgentRunState`, `QueuedMessageMode`, `QueuedUserMessage` | — |
| `MandyAgent/Models/HermesCatalog.swift` | 226 | `HermesSkillCatalogEntry`, `HermesSkillCatalog`, `HermesPluginDefinition`, `HermesPluginCatalog` | `makeSkill`, `entry` |
| `MandyAgent/Models/Models.swift` | 981 | `Ronde31Markers`, `Ronde31Lossy`, `ProviderKind`, `ProviderProfile`, `Persona`, `AppSettings`, `Role`, `Attachment`, `ThinkingBlock`, `ToolCallRecord`, `Message`, `Chat`, `ConnectorKind`, `ConnectorAuth` (+2 tipe lain) | `ronde31Enum`, `ronde31LossyArray`, `ronde31Int`, `ronde31OptionalInt`, `ronde31Double`, `ronde31Date`, `preset`, `resolvedImageBase64`, `isPlaceholderValue`, `isConfigured` |
| `MandyAgent/Models/PolesModels.swift` | 912 | `NavBarPreset`, `NavBarConfig`, `BrowserTabSnapshotRecord`, `BrowserHistoryItem`, `BrowserBookmarkItem`, `BrowserDownloadItem`, `BrowserGMMenuCommand`, `BrowserUserscript`, `Web3ChainConfig`, `Web3WalletConfig`, `Web3PendingRequest`, `BrowserControlMode`, `BrowserAgentActionLog`, `HumanErrorInfo` (+4 tipe lain) | `matchesURL`, `isDomainAllowedForXHR`, `parseFromUserJS`, `rpcEndpoint`, `map` |
| `MandyAgent/Models/V2Models.swift` | 1241 | `FreeModelCandidate`, `FreeKeyPreset`, `AppTabKind`, `ThemeConfig`, `SavedThemePreset`, `ColorHex`, `AgentSkill`, `JSToolParam`, `CustomJSTool`, `MCPToolPermission`, `MCPServerConfig`, `MCPAuditEntry`, `MCPPendingApproval`, `PCProfile` (+7 tipe lain) | `effectiveIsDark`, `forcedColorScheme`, `parseRGBA`, `color`, `toHex`, `relativeLuminance`, `lin`, `contrastRatio`, `readableTextColor`, `toToolSpec` |
| `MandyAgent/Models/V3Models.swift` | 918 | `PrivacyLevel`, `MemoryCategory`, `MemoryItem`, `MCPDiscoveredTool`, `AvatarExpression`, `AvatarConfig`, `VoiceCallConfig`, `OutboxItem`, `TeamAgentRole`, `TeamAgentConfig`, `TeamAgentProgressItem`, `MarketplacePermissionManifest`, `MarketplacePackage`, `EvalLogEntry` (+7 tipe lain) | `slug`, `toToolSpec`, `canonicalPayload`, `computeSHA256`, `verifyIntegrity`, `detectPermissions`, `detectJSPermissions62`, `grantedPermissions62`, `displayPermissions62` |
| `MandyAgent/Services/AgentIntelligenceEngine.swift` | 911 | `AgentIntentClassifier`, `AgentSystemPromptBuilder`, `ToolCallFallbackParser`, `AgentVerifierGate` | `classify`, `containsExplicitURLOrActionableDomain`, `isHardRedirectOrCancel`, `isTakeoverResumeSignal`, `buildAgentExecutionDirective`, `buildLiveStateContextBlock`, `formatSteeringInjection`, `extractFallbackToolCalls`, `parseSingleToolJSONObject`, `evaluatePlainTextTurn` (+6 fungsi lain) |
| `MandyAgent/Services/AgentTerminalStore.swift` | 476 | `AgentTerminalStore` | `setPaused`, `togglePaused`, `clear`, `purgeForRestore137`, `copyText`, `agentStarted`, `agentFinished`, `subagentStarted`, `subagentFinished`, `status` (+14 fungsi lain) |
| `MandyAgent/Services/AppControlTool.swift` | 669 | — | `modelIdentityObject`, `handleAppControl`, `commit`, `blockedSecret`, `rank`, `handleJobTool`, `str`, `describe`, `clampedJobInt55`, `handleAgentPlan` (+1 fungsi lain) |
| `MandyAgent/Services/AppKnowledgeBase.swift` | 3 | — | — |
| `MandyAgent/Services/AppShortcutsIntents.swift` | 267 | `ShortcutPromptStore`, `AskBayybaysIntent`, `RunWorkspaceShellIntent`, `BayybaysAppShortcuts` | `purgeForRestore131`, `queue`, `take`, `perform`, `cappedOutput`, `audit` |
| `MandyAgent/Services/AppStore.swift` | 8281 | `AppStore` | `touchRunActivity117`, `isStaleRunContext121`, `beginRunAwait118`, `endRunAwait118`, `hasLiveAwait118`, `withRunAwait118`, `scheduleAsyncHistoryLoad`, `scheduleMediaOrphanCleanup`, `wireServices`, `cleanupEmptyPersistedChats` (+168 fungsi lain) |
| `MandyAgent/Services/AudioSessionArbiter.swift` | 263 | `AudioSessionOwner`, `AudioSessionArbiter`, `SingleShotPlaybackGate` | `purgeForRestore140`, `invalidateApplied54`, `isHeld`, `claim`, `release`, `applyTopCategory`, `wait`, `resolve` |
| `MandyAgent/Services/AutomationService.swift` | 484 | `AutomationOnceBox`, `AutomationService` | `attach`, `resumeOnce`, `restoreCrossed135`, `purgeForRestore135`, `startForegroundScheduler`, `stopScheduler`, `handleSceneBecameActive`, `checkAndRunLaunchRules`, `shouldRunDaily`, `tickScheduledRules` (+5 fungsi lain) |
| `MandyAgent/Services/BackgroundKeepAliveService.swift` | 812 | `BackgroundWakeKind`, `BackgroundTaskHandle`, `SingleShotTaskGate`, `BackgroundKeepAliveService`, `LiveActivityManager` | `setTaskCompleted`, `complete`, `normalizedReason`, `purgeForRestore138`, `acquire`, `release`, `refreshAudioState`, `startSilentAudio`, `makeSilentPlayer97`, `stopSilentAudio` (+19 fungsi lain) |
| `MandyAgent/Services/BaysAppKnowledgeBase.swift` | 396 | `BaysAppKnowledgeMode`, `BaysKnowledgeTopic`, `BaysAppKnowledgeBase`, `BaysKnowledgeInspectorView` | `assemblePromptBlock`, `matchingTopics`, `estimatedTokens`, `queryTopic` |
| `MandyAgent/Services/BaysKnowledgeBase.swift` | 3 | — | — |
| `MandyAgent/Services/BlueprintEngine.swift` | 247 | `WorkVerdict`, `EvidenceItem`, `WorkContract`, `DeterministicVerifier`, `WorkContractCard`, `BenchmarkCase`, `BenchmarkScore`, `BenchmarkStore`, `BenchmarkScoreboardView`, `TaskNode`, `TaskGraphEngine`, `ToolRouterService`, `FailedCallBlocker` | `verify`, `load`, `record`, `latestByCase111`, `validate`, `waves`, `prune`, `key`, `shouldBlock`, `recordFailure` (+1 fungsi lain) |
| `MandyAgent/Services/BrowserDOMEngine.swift` | 3159 | `AsyncJSOnceBox`, `BrowserDOMEngine` | `resumeOnce`, `jsErrorEnvelope72`, `callAgentDOMAsyncJS`, `waitForPageReadyAndSettled`, `clampedToolInt`, `normalizedBlocker`, `escapeUntrustedAttr`, `neutralizeUntrustedBody`, `wrapUntrustedPageOutput`, `lastChatTurn` (+15 fungsi lain) |
| `MandyAgent/Services/BrowserSessionStore.swift` | 5439 | `OnceContinuationBox`, `ScriptReplyBox`, `WeakScriptReplyBridge`, `BrowserDownloadBridge`, `BrowserOpenBreadcrumb103`, `BrowserTabController`, `BrowserSessionStore` | `resumeOnce`, `resolve`, `acquireGlobal93`, `releaseGlobal93`, `acquireGate89`, `releaseGate89`, `userContentController`, `download`, `removePartialOrTrackOrphan`, `downloadDidFinish` (+121 fungsi lain) |
| `MandyAgent/Services/CappedBase64.swift` | 92 | `CappedBase64` | `rawInputMax`, `decode`, `encode`, `isCleanStandard`, `normalize` |
| `MandyAgent/Services/CappedFile.swift` | 231 | `CappedFile`, `CappedEnumeration`, `SafeJSON103` | `tooLargeError`, `data`, `text`, `sha256Hex`, `shallowList`, `sanitize` |
| `MandyAgent/Services/CappedImage.swift` | 93 | `CappedImage` | `decode`, `decodeFile` |
| `MandyAgent/Services/CappedNetwork.swift` | 509 | `CappedNetwork`, `CappedTaskBox`, `CappedDataDelegate` | `tooLargeError`, `normalizedHost60`, `hostAllowed60`, `redirectTargetAllowed60`, `data`, `truncatedData`, `cappedLines`, `run`, `attach`, `cancel` (+2 fungsi lain) |
| `MandyAgent/Services/ConnectorRequestBuilder.swift` | 219 | — | `buildValidatedRequest` |
| `MandyAgent/Services/ConnectorSecurityPolicy.swift` | 416 | `ConnectorLimits`, `ConnectorSecurityPolicy` | `error`, `capUTF8`, `hasControl`, `validHeaderName`, `validName`, `disambiguatedName`, `hasTokenTemplate`, `percentEncodeTokenSegment`, `hasCredentialPath`, `canonicalOrigin` (+8 fungsi lain) |
| `MandyAgent/Services/ConnectorTransferPolicy.swift` | 193 | — | `redactExportText`, `exportConnectorsJSON`, `containsForbiddenKey`, `containsSentinelPlaceholder`, `importConnectorsJSON` |
| `MandyAgent/Services/DiskGuard.swift` | 47 | `DiskGuard` | `freeBytes`, `hasFree`, `requireFree` |
| `MandyAgent/Services/FreeModelRouter.swift` | 803 | `FreeModelRouter` | `restoreCrossed139`, `purgeForRestore139`, `cooldownRemaining`, `resetAllCooldowns`, `probeCandidate`, `primaryDisplayCandidate`, `orderedCandidates`, `recordSuccess`, `recordFailure`, `streamWithFallback` (+6 fungsi lain) |
| `MandyAgent/Services/GoogleBackupService.swift` | 3853 | `GoogleBackupService` | `holdRecovery`, `recheckRecoveryHeld`, `ada`, `setCustomClientID`, `isValidClientID`, `validatedClientID`, `redirectScheme`, `presentationAnchor`, `login`, `validateOAuthCallback` (+78 fungsi lain) |
| `MandyAgent/Services/JSONDepthGuard.swift` | 140 | `JSONDepthGuard`, `CappedJSON` | `validateData`, `validateObject`, `parseObject`, `decode` |
| `MandyAgent/Services/JSRuntimeEngine.swift` | 1125 | `JSEvalResult`, `JSRuntimeEngine` | `restoreCrossed133`, `restoreHeldResult133`, `purgeForRestore133`, `resetREPL`, `recoverREPLAfterTimeout`, `replZombieFinished54`, `evaluateIsolated`, `evaluateREPL`, `append`, `runInFreshContext` (+9 fungsi lain) |
| `MandyAgent/Services/KeychainStore.swift` | 173 | `KeychainStore` | `isValidAccount`, `isRestoreAllowedAccount`, `baseQuery`, `save`, `loadStatus`, `delete`, `migrateToThisDeviceOnly` |
| `MandyAgent/Services/LLMClient.swift` | 1916 | `StreamEvent`, `LLMError`, `RateLimitHeaders`, `ThinkTagStreamFilter`, `PayloadBuilder`, `LLMClient` | `parse`, `parseReset`, `trailingTagPrefixIndex`, `endpoint`, `enabledTools`, `focusText`, `jsonObject`, `isOpenAIReasoningModel`, `buildRequest`, `applyAuthAndCustomHeaders` (+19 fungsi lain) |
| `MandyAgent/Services/MCPServerService.swift` | 2521 | `MCPConnectionBox`, `MCPOnceBox`, `MCPServerService` | `markDead`, `isDead`, `clearDead`, `isActive`, `tryAcquire`, `markRouted`, `isUnrouted`, `release`, `resumeOnce`, `clearCompletedRelayDedupe64` (+53 fungsi lain) |
| `MandyAgent/Services/MarkdownSafetyPolicy.swift` | 338 | `MarkdownSafetyPolicy` | `evaluateLink`, `auditPreview`, `stripBidi`, `capWithMarker`, `capJoinedLines71`, `displayProjection`, `replaceImages`, `capLinks`, `flattenNesting` |
| `MandyAgent/Services/MediaOrphanCleanup.swift` | 168 | `MediaOrphanCleanup` | `runIfDue`, `referencedNames`, `sweep` |
| `MandyAgent/Services/ModelEndpointPolicy.swift` | 289 | `ModelEndpointPolicy`, `LLMRedirectGuard` | `capUTF8`, `classifyHost`, `isLocalOrPrivate`, `validateBaseURL`, `validateModelID`, `encodedModelPath`, `validateCustomPath`, `validatedCustomHeaders`, `validatedExtraBody`, `jsonDepth` (+3 fungsi lain) |
| `MandyAgent/Services/ModelUsageService.swift` | 318 | `TokenUsage`, `ModelUsageRecord`, `ModelUsageStore` | `compact`, `timeLabel`, `restoreCrossed139`, `purgeForRestore139`, `persist`, `sanitizedDiagnostic`, `saturatingAdd`, `mutate`, `recordSuccess`, `recordError` (+6 fungsi lain) |
| `MandyAgent/Services/PCRemoteService.swift` | 1116 | `PCExecResponse`, `PCScreenshotResponse`, `PCRemoteService`, `PCPTYSession` | `restoreError132`, `purgeForRestore132`, `registerPTYSession`, `unregisterPTYSession`, `triggerEmergencyKillSwitch`, `isValidPCHost`, `isSecurePCTransport`, `token`, `saveToken`, `makeRequest` (+36 fungsi lain) |
| `MandyAgent/Services/PersistenceStore.swift` | 1965 | `ImageThumbnailCache`, `PersistenceStore` | `thumbnail`, `bumpRestoreGeneration`, `createDirIfNotFenced`, `acquireRestoreFence`, `removeItemIfNotFenced`, `withWriteGateIfNotFenced`, `releaseRestoreFence`, `markHistoryLoadStarted51`, `markHistoryLoaded51`, `decodeState` (+77 fungsi lain) |
| `MandyAgent/Services/PersonaAndCatalogPolicy.swift` | 419 | `PersonaAndCatalogPolicy` | `cap`, `stripControls`, `cleanLine`, `cleanPrompt`, `cleanEmoji`, `disambiguated`, `sanitizedSkills`, `unregisteredCatalogTools`, `sanitizedPersonas`, `validatePersonaMutation` (+10 fungsi lain) |
| `MandyAgent/Services/PhaseAEngine.swift` | 472 | `SpecialistProfile`, `SubagentRunner`, `AgentCheckpoint`, `CheckpointStore`, `WakeGate`, `ProceduralSkillBuilder`, `LocalSentinel`, `ToolOutputSanitizer`, `JSToolSanitizer`, `SmokeHarness` | `resolve`, `save`, `load`, `clear`, `resumable`, `shouldWake`, `makeSkill`, `keychainAccount`, `saveSecret`, `inject` (+6 fungsi lain) |
| `MandyAgent/Services/PrivacyAndMemoryService.swift` | 842 | `AppSecureLogger`, `PrivacyRouteDecision`, `PrivacyGate`, `MemoryManager` | `info`, `warning`, `detectSecrets`, `looksLikeSeedPhrase`, `evaluateRoute`, `multilineSecretLineIndices`, `redactLine`, `redactForFreeGatewayEgress`, `redactForDiagnosticExport`, `redactUnquotedSensitiveAssignments` (+13 fungsi lain) |
| `MandyAgent/Services/RemoteTestService.swift` | 1048 | `RemoteTestService`, `RemoteSocketDelegate` | `purgeForRestore130`, `refreshPairingCode`, `attach`, `setEnabled`, `regenerateCode`, `makeCode`, `constantTimeEqual`, `remoteDerivedKey`, `remoteCanonicalPayload`, `verifyRemoteCommandMAC` (+26 fungsi lain) |
| `MandyAgent/Services/SecurityAndMediaVault.swift` | 812 | `AppLogger`, `MediaVaultHelper`, `KeychainVaultHelper`, `PCCommandPolicyGate`, `SideloadExpiryTracker` | `info`, `security`, `error`, `downsampleAndStoreAttachment`, `storeLRUScreenshot`, `collectSecretsForEncryptedVault`, `collect`, `restoreSecretsFromVaultReporting`, `restoreSecretsFromVault`, `canonicalizePCExecCommand` (+8 fungsi lain) |
| `MandyAgent/Services/SpeechService.swift` | 595 | `OnceBoolBox`, `SpeechService` | `claim`, `setupAudioSessionObservers`, `ttsChunks61`, `armTTSWatchdog61`, `speak`, `stopSpeaking`, `startDictation`, `startCaptureSegment`, `schedule50SecondRotation`, `rotateRecognitionSegment` (+5 fungsi lain) |
| `MandyAgent/Services/ThemeSecurityPolicy.swift` | 323 | `ThemeSecurityPolicy` | `error`, `clampedInt`, `clamp`, `normalizedHex`, `hexOrDefault`, `isSafeMediaFileName`, `cleanLine`, `cleanEmoji`, `pick`, `sanitizedTheme` (+7 fungsi lain) |
| `MandyAgent/Services/UserscriptSecurityPolicy.swift` | 400 | `UserscriptSecurityPolicy` | `cap`, `cleanLine`, `sha256Hex`, `worldName`, `disambiguatedID`, `wildcardMatch`, `isValidPattern`, `patternMatches`, `scriptMatches`, `normalizedConnect` (+14 fungsi lain) |
| `MandyAgent/Services/V3OrchestratorServices.swift` | 803 | `NetworkSyncService`, `EvaluationService`, `MCPClientHub` | `startMonitor`, `enqueue`, `removeOutboxItem`, `popNextOutboxItem`, `reloadOutboxAfterRestore`, `derivePBKDF2SHA256Key`, `encryptAESGCM`, `decryptAESGCMIfNeeded`, `recordTool`, `recordReply` (+27 fungsi lain) |
| `MandyAgent/Services/VoiceCallEngine.swift` | 1826 | `VoiceOnceBoolBox`, `VoiceTurn`, `VoiceCallEngine`, `PCM16MonoCollector` | `claim`, `installAudioObservers`, `availableVoices`, `withTimeout15`, `beginStartCall`, `setVoiceSheetPresented`, `pendingStartStillValid`, `startCall`, `endCall`, `clearSessionRemnants` (+44 fungsi lain) |
| `MandyAgent/Services/WorkspaceAndShell.swift` | 1621 | `WorkspaceFS`, `TerminalEntry`, `MiniShellEngine` | `mutate`, `resolveSafeURL`, `canonicalValidatedURL`, `denied`, `resolveSafeURLPreservingLastComponent`, `isCanonicalInsideRoot`, `isSymlink`, `relativeDisplayPath`, `cappedOutput`, `cappedReadText` (+21 fungsi lain) |
| `MandyAgent/Shared/BaysActivityAttributes.swift` | 40 | `BaysActivityAttributes` | `cappedTaskTitle`, `cappedModelLabel`, `cappedStatus`, `clampedStep` |
| `MandyAgent/Tools/ExtraTools.swift` | 896 | `MCPClient107`, `LocationDelegate` | `negotiated`, `isDefinitiveHandshakeRejection`, `listKey`, `nextCursor`, `connectorRequest`, `connectorRequestResult`, `connectorRequestDetailed`, `isLoopbackHost`, `resolveSentinelPlaceholders`, `mcpCall` (+18 fungsi lain) |
| `MandyAgent/Tools/LocalTools.swift` | 1497 | `ToolSpec`, `ToolContext`, `LocalTools`, `Calculator` | `nextId`, `session`, `store`, `protocolVersion`, `clear`, `clearConnector`, `clearAll`, `hasSessionRecord`, `isValidMCPSessionId`, `computePermittedToolNames` (+38 fungsi lain) |
| `MandyAgent/Views/ActivityView.swift` | 1220 | `MuseActivityTab`, `ActivityDateGroup`, `ActivityView`, `MuseActivityRow`, `ActivityEntryDetailSheet` | `filterPill`, `metricCard`, `infoNavRow`, `prettyPrintedJSONIfPossible` |
| `MandyAgent/Views/AutomationSettingsView.swift` | 1 | — | — |
| `MandyAgent/Views/AvatarAndVoiceViews.swift` | 625 | `AvatarCanvasView`, `VoiceCallView`, `VoiceAndAvatarTuningSheet` | `drawAvatar` |
| `MandyAgent/Views/BackgroundSettingsView.swift` | 60 | `BackgroundSettingsView` | — |
| `MandyAgent/Views/BrowserView.swift` | 2024 | `BrowserView`, `ActiveTabWebViewContainer`, `SimpleRemoteWebView`, `BrowserTabsGridSheet`, `BrowserBookmarksAndHistorySheet`, `BrowserExtensionsAndWeb3Sheet`, `UserscriptInstallConfirmSheet`, `Web3RequestApprovalSheet`, `BrowserDownloadsSheet`, `BrowserAgentLogsSheet` | `askAgentAboutCurrentPage`, `makeUIView`, `updateUIView`, `pin`, `isPinned`, `webView`, `makeCoordinator`, `isAllowedInitial`, `chunkCode` |
| `MandyAgent/Views/ChatThreadView.swift` | 2152 | `Ronde33ClipboardChat`, `ChatBottomMaxYKey`, `AssistantTurnGroup`, `ChatDisplayTurn`, `ChatThreadView`, `UserMessageBubble`, `AssistantTurnView`, `CalmWorkingIndicatorView`, `BrowserChatCardView`, `ChatModeOptionsSheet`, `ShareText`, `ShareSheet`, `ToolConfirmationSheet` | `copy`, `reduce`, `flushAssistantBatch`, `throttledAutoScroll`, `scrollToBottomInstantly`, `styledUserBubble`, `assistantActionBar`, `cleanedModelFooterBadge`, `actionIconButton`, `toggleSpeak` (+7 fungsi lain) |
| `MandyAgent/Views/ComposerView.swift` | 719 | `ComposerView`, `Base64ImageView`, `CameraImagePicker` | `compactModeBadge`, `toggleDictation`, `loadPersistedDraftForActiveChat`, `attachmentPreview`, `consumeComposerDraft`, `send`, `pasteFromClipboard`, `appendAttachment`, `loadPhotos`, `appendUIImage` (+9 fungsi lain) |
| `MandyAgent/Views/ConnectorTransferAndEditorViews.swift` | 307 | `ConnectorExportDocument`, `ConnectorImportExportBar`, `ConnectorEditorView` | `fileWrapper`, `importFile`, `draftBinding`, `save`, `test` |
| `MandyAgent/Views/ExtraSettingsViews.swift` | 556 | `ConnectorSettingsView`, `BrowserSettingsView`, `DeepSettingsView`, `PermissionLocationHelper`, `FullPermissionSettingsView` | `ronde31MigrateWebhookSecrets`, `reloadSearchKeyFromKeychain`, `clearBrowserData`, `slider`, `requestWhenInUse`, `locationManagerDidChangeAuthorization`, `row`, `requestAll`, `refresh` |
| `MandyAgent/Views/GoogleProfileSettingsView.swift` | 181 | `GoogleProfileSettingsView` | — |
| `MandyAgent/Views/HermesBrainWorkViews.swift` | 454 | `HermesAgentProfilesView`, `HermesBotsView`, `HermesQueueSteerView`, `HermesApprovalsView`, `HermesBrainView`, `HermesSelfImprovingView`, `HermesMemorySnapshotView`, `HermesWorkHubView` | `approvalPolicyBlocked`, `approvalRiskWarning`, `exportSnapshot` |
| `MandyAgent/Views/HermesProfileView.swift` | 564 | `HermesPalette`, `HermesPaletteKey`, `HermesCard`, `HermesRow`, `HermesDivider`, `HermesSectionLabel`, `BaysLogoMark`, `HermesProfileView`, `HermesNameView`, `HermesConfigView` | `consumeGoogleDeepLink`, `matches` |
| `MandyAgent/Views/HermesSkillsPluginsViews.swift` | 366 | `HermesPluginState`, `HermesSkillsView`, `HermesSkillRow`, `HermesPluginsView` | `isEnabled`, `setEnabled`, `setTools`, `enabledCount`, `matches`, `createSkill`, `install`, `pluginRow` |
| `MandyAgent/Views/HermesWorkViews.swift` | 467 | `HermesProjectsView`, `HermesRoutinesView`, `HermesArtifactsView`, `HermesArtifactFile`, `HermesKanbanView`, `HermesSoulView`, `HermesToolsetsView`, `HermesLogsView`, `HermesKeysView` | `scheduleLabel`, `reload`, `items`, `column` |
| `MandyAgent/Views/LiquidGlassNavBarView.swift` | 776 | `Ronde33ClipboardNav`, `KeyboardHelper`, `KeyboardStateObserver`, `BaysBottomBarInsetKey`, `BaysScrollBottomInsetModifier`, `LiquidGlassNavBar`, `NavBarSettingsView`, `PCAndVMCombinedView`, `ShimmerStatusRow`, `SelectableTextSheet`, `NativeSelectableTextView`, `ToastOverlayView` | `copy`, `dismiss`, `body`, `baysScrollBottomInset`, `capsuleBackgroundLayer`, `capsuleBorderLayer`, `makeUIView`, `updateUIView` |
| `MandyAgent/Views/MCPServerSettingsView.swift` | 1 | — | — |
| `MandyAgent/Views/MarkdownView.swift` | 664 | `Ronde33ClipboardMarkdown`, `InlineMarkdownCache`, `MarkdownView`, `MarkdownTableSubView63`, `MarkdownLineSubView`, `CodeBlockView` | `copy`, `attributedText`, `parseBlocks63`, `flushNonCode`, `isTableSeparator`, `parseTableCells64`, `numberedPrefix63` |
| `MandyAgent/Views/ModelSelectorSheet.swift` | 1 | — | — |
| `MandyAgent/Views/ModelUsageSettingsView.swift` | 96 | `ModelUsageSettingsView` | — |
| `MandyAgent/Views/PCAndVMViews.swift` | 1458 | `PCDaemonSetupGuideCard`, `PCDashboardView`, `PCProfileEditorSheet`, `RemotePTYTerminalView`, `PCFileBrowserView`, `PCScreenshotSheet`, `VMOrchestratorView`, `VMCreateSheet`, `VMSnapshotSheet` | `metricBar`, `refreshActivePC`, `runConfirmedExec`, `reloadTokenFromKeychain`, `loadDir`, `openTextFile`, `downloadFile`, `capture`, `vmAct`, `executeSandbox` (+1 fungsi lain) |
| `MandyAgent/Views/PCTabView.swift` | 1 | — | — |
| `MandyAgent/Views/RemoteTestSettingsView.swift` | 106 | `RemoteTestSettingsView` | — |
| `MandyAgent/Views/RootSplitView.swift` | 527 | `RootSplitView`, `ChatSplitNavigationView` | `quickActionPill`, `rows`, `lastPreviewText` |
| `MandyAgent/Views/SettingsView.swift` | 1394 | `NumberInputRow`, `SettingsView`, `ProviderSettingsView`, `ProviderEditorView`, `PersonaSettingsView`, `PersonaEditorView`, `ParameterSettingsView`, `AgentSettingsView`, `MemorySettingsView`, `AppearanceSettingsView`, `VoiceSettingsView`, `DataSettingsView`, `ExportFile`, `DebugSettingsView` (+1 tipe lain) | `delete`, `profileBinding`, `reloadAPIKeyFromKeychain`, `fetchModels`, `testConnection`, `loadDraft`, `saveDraft`, `sliderRow`, `jsonEditor`, `color` |
| `MandyAgent/Views/SkillsAndJSToolsViews.swift` | 1 | — | — |
| `MandyAgent/Views/TerminalTabView.swift` | 1 | — | — |
| `MandyAgent/Views/TerminalView.swift` | 558 | `Ronde33ClipboardTerminal`, `TerminalView`, `AgentTerminalView`, `ManualTerminalView` | `copy`, `controlButton`, `elapsed`, `color`, `executeInput`, `navigateHistory`, `renderANSI`, `renderANSIText` |
| `MandyAgent/Views/ThemeSettingsView.swift` | 1 | — | — |
| `MandyAgent/Views/V2FeatureSettingsViews.swift` | 1771 | `ModelSelectorSheet`, `HexColorPickerRow`, `ThemeStudioView`, `SkillsSettingsView`, `SkillEditorView`, `JSToolsSettingsView`, `JSToolEditorView`, `MCPServerSettingsView`, `MCPApprovalSheet`, `AutomationSettingsView`, `AutomationRuleEditorView` | `installFreeKeyPreset`, `themeLivePreview`, `savePickedMedia`, `binding`, `updateParam`, `runTest` |
| `MandyAgent/Views/V3FeatureViews.swift` | 2561 | `SystemHealthView`, `MemoryView`, `MemoryItemEditorSheet`, `MemoryMarkdownImportSheet`, `ConnectorsHubView`, `OneClickConnectorSetupSheet`, `GmailPCDaemonSetupSheet`, `JobsView`, `PCJobCreateSheet`, `PCJobRunsHistorySheet`, `PCNotifierConfigSheet`, `SyncBackupView`, `MarketplaceView`, `MarketplaceManifestConfirmSheet` (+3 tipe lain) | `probeAllFreeModels`, `categoryChip`, `syncWithPC`, `oneClickRow`, `testNativeEventKit`, `runMCPDiscovery`, `addCustomMCPServer`, `addPCDaemonMCPServer`, `saveAndTest`, `configureAndTest` (+14 fungsi lain) |
| `MandyAgent/Views/VMTabView.swift` | 1 | — | — |
| `build-ipa.sh` | 16 | — | — |
| `pc-daemon/README-PC.md` | 93 | — | — |
| `pc-daemon/bays-daemon.service` | 16 | — | — |
| `pc-daemon/bays_daemon.py` | 2489 | — | — |
| `pc-daemon/bayybays_pcd.py` | 1506 | — | — |
| `pc-daemon/install.sh` | 74 | — | — |
| `project.yml` | 68 | — | — |

### 3.11 Detail ujung kecil yang sering terlewat

- **Urutan cabang `agentLoop` persis:** (1) URL eksplisit + kata baca (non-Secret) → `runDeterministicBrowserRead110`; (2) topik berita tanpa URL → graf riset 1 node, kosong/junk → `runDeterministicNews113`; (3) `useV3Engine` (UserDefaults `bays_use_v3_engine`, bawaan true) + intent bukan chat → benchmark/appControl/browser (`BrowserGoal148` dulu bila ter-resolve)/research; (4) team mode maks 3 subagen paralel; (5) legacy loop penuh. Toggle `useV3Engine=false` mengembalikan perilaku lama secara total — dua verifier (`DeterministicVerifierEngine` V3 vs `DeterministicVerifier` legacy), dua antrean approval (`PendingToolApproval` AppStore vs `V3ApprovalQueue` yang belum terbukti dipakai jalur tool), dua graf (Blueprint maks 6 node vs CoreV3) hidup berdampingan.
- **Graf tidak paralel saat eksekusi:** `runTaskGraphV3` maks 64 gelombang, `readyWave()` memilih node siap, tetapi node dalam gelombang dieksekusi **sekuensial** `for node in wave { await … }`. Node gagal retry maks 2 attempt, node browser gagal = terminal langsung, `BLOCKED_AUTH` terminal, restore menyeberang = graf dibatalkan dan hasil node berjalan tidak dicatat.
- **Subagen:** prompt beku SOUL + allowlist + skema JSON + fingerprint FNV-1a; maks 3 tool/langkah, deadline 90 dtk browser/researcher, 75 dtk lain, 60 dtk writer; `toolsUsed` hanya dari trace executor nyata (klaim JSON tanpa trace dibuang), tool di luar allowlist/secret mentah/SUCCEEDED tanpa evidence = FAILED; repair skema maks 1–2× tanpa tool. Profil browser tersisa persis `[browser_snapshot, browser_wait]`; researcher tersisa `web_search, web_fetch, browser_read_dom, get_datetime` (read_dom tanpa navigate membaca tab apa pun yang terbuka); coder/data kehilangan shell/js; security kehilangan app_control.
- **Engine CoreV3 yang belum terhubung jalur chat** (audit kode): `BrowserBackendEngine`, `MemoryPromptEngine`, `SkillForgeEngine`, `StreamFileAndDataEngine` (hanya Apex loopback), `MCPClientHub` — ada sebagai library/view ringkasan, mengklaimnya fitur aktif = belum terbukti. Apex12 `runLoopback` adalah cek lokal tanpa jaringan/LLM, bukan bukti agent live.
- **Free router:** TTFT watchdog 15 dtk, fallback hanya sebelum output bermakna, konsumen wajib membersihkan teks/tool kandidat gagal saat `StreamEvent.resetAttempt`; cooldown circuit 65–3.600 dtk in-memory, model terakhir persisten UserDefaults.
- **Browser DOM:** JS jembatan jalan di `WKContentWorld.defaultClient` (registry ref terisolasi dari skrip situs), timeout 2–45 dtk, hasil cap 4 MB + kedalaman ≤64, snapshot maks 82 elemen/8.500 char, output untrusted cap 9.000 char, ref `s<epoch>:e<N>` dengan atribut nonce acak per tab/halaman, self-healing SPA hanya bila tepat 1 kandidat cocok, nilai input asli tidak masuk snapshot. Antre tool browser serial 1, cek `takeoverEpoch`/`controlMode` sebelum menyentuh halaman. State browser persisten: `browser_tabs/history/bookmarks/userscripts/gm_storage/desktop_domains.json`, unduhan `Documents/bays/Downloads`, seed wallet Keychain.
- **Userscript cap:** 24 script, kode 512 KiB, 32 pola/connect-domain, GM 64 key/script, value 16 KiB, 128 KiB/script, 1 MiB global; pola wildcard linear tanpa regex identik Swift↔JS; restore eksternal memaksa semua user script `enabled=false`.
- **Remote Test detail:** topik `baysai/<topicID>/cmd|result`, topicID turunan kode pairing bisa terlihat subscriber wildcard broker publik — karena itu payload wajib HMAC-SHA256 (`bays-remote-v2`, nonce+timestamp, constant-time) dan hasil AES-GCM, plaintext tidak pernah ke broker; DNS broker wajib resolve publik; 1 prompt jalan sekaligus; reconnect backoff cap 60 dtk; kode pairing Keychain min 16 char, log perintah cap 30×512 char.
- **MCP server hanya loopback:** `NWListener` 127.0.0.1 port 8765 (+fallback), LAN dimatikan (`lanEnabled=false`), HTTP/1.1 tulisan tangan, rute `/health`, `/mcp`, `/api/v1/tools[/<nama>]`, token Keychain `mcp-inbound-server-token-v2`, approval countdown 60 dtk, audit `mcp_audit.json`; relay keluar WebSocket dedupe `(authFingerprint, reqId)` cap in-flight 32/completed 256/4 MiB. Jangan mengklaim MCP bisa diakses LAN.
- **PC remote:** token per PC Keychain `pc-token-<uuid>`, tanpa redirect, `ws://` hanya loopback/Tailscale (100.64.0.0/10, `.ts.net`) selain itu `PC_PLAINTEXT_BLOCKED` sebelum token dikirim; kill switch memutus semua PTY + mengunci tool agent.
- **Automation lokal:** trigger onLaunch/daily/interval/manual/Shortcuts, tick foreground 30 dtk, deadline rule 660 dtk, backoff gagal 60/300/1.800 dtk, rule tersimpan di settings. Tiga jalur terminal berbeda: Terminal agent live, `shell_exec` mini-shell lokal, PTY PC remote. Tiga jobs berbeda: automation in-app, cron PC daemon, BGTask sistem.
- **Keychain:** service `com.bayybays.mandyagent.apikeys`, `AfterFirstUnlockThisDeviceOnly` (tidak ikut backup/migrasi), cap account 128 B/secret 16 KiB, simpan update-in-place (gagal tidak menghapus nilai lama), status terkunci ≠ hilang (pemanggil destruktif dilarang rotate/hapus saat unavailable). Account resmi: token Google, `search-api-key`, seed wallet, token MCP, kode pairing, `profile-/connector-/pc-token-<uuid>`, `sentinel.<nama>`. Restore vault hanya allowlist terbatas; token Google/MCP/pairing tidak pernah diekspor.
- **File state persis:** `settings.json`, `chats/<uuid>.json`, `memories_v3.json`, `outbox.json`, `eval_logs.json`, `eval_proposals.json`, `chat_drafts.json`+meta, `activity_items.json`, `mcp_audit.json`, `agent_checkpoint.json`, `benchmark_core6.json`, `apex12_history.json`, `bays_core.sqlite` (+WAL/SHM), media lampiran `Media/<sha256>.jpg`. Tulis atomik terproteksi, decode defensif per item + karantina `.corrupt-…`, bundle ekspor `bays-full-bundle-v1`/`bays-export-all-v1` checksum SHA-256, schema lebih baru ditolak.
- **Backup detail:** scan parsial = abort sebelum jaringan; redaksi per tingkat secret sebelum upload; verifikasi MD5 persis; folder Drive bernama sama ≥2 = abort `DRIVE_AMBIGUOUS_ROOT_FOLDER` tanpa menghapus yatim; manifest generasi `.bays-backup-manifest.json` ditulis terakhir, kegagalan konsistensi = status backup tidak naik; restore legacy/tanpa manifest wajib konfirmasi eksplisit, staging `.bays-restore-staging` 0700, jurnal fail-closed, swap ke `.bays-restore-rollback`.
- **Voice detail:** dikte rotasi segmen 50 dtk, chat Secret wajib recognition on-device; TTS cap 20.000 char berchunk + watchdog per utterance; panggilan suara epoch sesi anti-race, mode cloud hanya host eksak provider yang sah + validasi endpoint/DNS sebelum audio/teks/key keluar, sesi Secret tanpa key cloud sah ditolak mulai.
- **Tool registry:** 58 spec bawaan di `LocalTools` (datetime, app_knowledge/control/plan, subagent/task_graph/benchmark, calculator, web_fetch/http_request, memory, file, clipboard, open_url, notify, device_info, job, connector, mcp_call, web_search, 15 tool browser, location/contacts/calendar/reminder, shell/js, pc/vm, gmail_pc) + tool JS custom + tool MCP terekspos. `computePermittedToolNames/isMutatingTool/requiresMandatoryConfirmation/canonicalCallSignature` adalah gerbangnya; anti-SSRF/DNS-rebinding di `assertHostResolvesPublic`/`assertResolvedBucketMatches`.

## Aturan Update README (WAJIB)

Perintah Bayu, 22 Desember 2026: **"setiap perubahan apa pun, README di-update juga dengan sangat detail secara teknis maupun non-teknis."**

Berlaku untuk semua yang mengubah bays.Ai (Mandy, subagent, jadwal otonom, manusia):

1. Setiap perubahan kode/fitur/perilaku/build/status uji — sekecil apa pun — memperbarui README ini **di perubahan yang sama**, sebelum dinyatakan selesai.
2. Update mencakup dua sisi: **non-teknis** (apa yang berubah bagi Bayu: fitur, cara pakai, batasan, FAQ/troubleshooting bila relevan) dan **teknis** (arsitektur, file, mekanisme, keamanan, build, cara uji).
3. Status terbukti vs belum terbukti diperbarui jujur: emulator/compile tidak pernah ditulis sebagai bukti device; kegagalan device dicatat, bukan disembunyikan.
4. Tanggal "Terakhir diperbarui" + nomor ronde di tabel atas diganti; riwayat ronde penting ditambah bila perubahan mengubah arah/perilaku.
5. Jalur file/link di README harus ada; jalankan cek markdown/link/path sesudah edit.
6. Perubahan tanpa update README = belum selesai, jangan push/compile/kirim IPA.
7. Aturan yang sama dicatat di `AGENTS.md` workspace Mandy agar terpicu di setiap sesi/ronde.

## Lisensi & kepemilikan

Proyek pribadi Bayu Setyawan (BAYYBAYS). Repositori publik atas keputusan Bayu demi GitHub Actions gratis; itu bukan undangan kontribusi publik dan bukan lisensi terbuka, kecuali Bayu menyatakan lain. Jangan memasukkan secret, kode pairing, API key, atau data pribadi ke repo/README.

## Ronde149 — Cognitive Architecture Reset (22 Des 2026)

Aturan project: `DIRECTIVE-COGNITIVE-RESET.md` (di luar repo app).
Deliverables: `ARCHITECTURE-AUDIT.md`, `BAYS-COGNITIVE-ARCHITECTURE.md`,
`ROOT-CAUSE-REPORT.md`, `AGENT-BENCHMARK.md`, `MIGRATION-REPORT.md`.

Non-teknis: agent sekarang menilai tujuan/kompleksitas dulu, menyusun
rencana, subagen menerima konteks relevan (tujuan induk, riwayat, memory,
skill), Browser Agent benar-benar boleh navigasi/klik/ketik dengan
approval mutasi, node gagal memicu rencana pemulihan beda strategi,
jawaban final diperiksa terhadap evidence, model gratis dipilih dari
kemampuan teruji. Batasan jujur: compile dan device ronde149 BELUM
terbukti; IPA tidak dikirim sebelum acceptance + izin Bayu.

Teknis: modul baru `MandyAgent/CoreV3/CognitiveCore.swift`
(CognitiveCore/ContextPackageBuilder/CapabilityPolicy/
AdaptiveModelRouter/EvidenceVerifier/ToolRegistryValidator/
CognitiveBenchmark) terintegrasi `AppStore.agentLoop`,
`runTaskGraphV3` (addNode recovery + verifier),
`runSpecialistSubagentDetailedInternal` (context package),
`ScopedSubagentRunner` (capability policy, cap evidence naik),
`FreeModelRouter` (router adaptif). Emulator 1195/1195, full_audit
22/22, Apex12 simulasi 12/12 — bukan bukti compile/device.
Review independen ronde149 menemukan fatal privasi context package,
crash router id duplikat/partisi ZDR, recovery multi-step verify beku;
semuanya diperbaiki ronde149b (detail MIGRATION-REPORT.md). Compile dan
device tetap belum terbukti.

## Ronde150 Unified Cognitive Runtime (22 Des 2026)
Memory episodik FTS5 (`MemoryPromptEngine.recall`) kini dipanggil jalur utama `AppStore.agentLoop` dan subagen dengan privacy gating; acceptance node diteruskan CognitiveCore→V3Node→subagen dan menjadi gerbang keberhasilan; wave node independen non-browser berjalan paralel maks 3 (browser serial); EvidenceVerifier menolak klaim final tanpa dukungan evidence; `UnifiedRuntime150` satu pintu rute (deterministik = adapter grounding, legacy = direct executor); router jujur reasoning/coding belum terukur. Emulator 1203/1203, full_audit 22/22; compile/device ronde150 belum terbukti, IPA belum dikirim.

## Ronde151 Hybrid Cognitive Architecture (22 Des 2026)

Wiring jalur utama dari audit nyata ronde150 + referensi DeepSeek Harness (PORT konsep tool pipeline/batch exclusive/DAG validator/repair, implementasi Swift native) dan Hermes Agent (ADAPT registry parallelSafe/delegate packet/bounded memory/skill lifecycle). REJECT: Node/Python/plugin dinamis/daemon/subprocess/auto-review tunggal. Tanpa rewrite, tanpa hapus fitur, tanpa compile/IPA/push ronde ini.

### Yang berubah (perilaku)
1. **Riset paralel resource-based.** Prompt klausa independen "X dan Y lalu gabungkan" (mis. "cek berita web3 dan harga bitcoin hari ini lalu gabungkan") dipecah `CognitiveCore.independentClauses151` menjadi 2–3 node researcher paralel + node verify writer yang menunggu semuanya. Node paralel hanya ditawari `web_search`/`web_fetch`/`get_datetime` (tanpa `browser_*`); batching wave (`WavePlanner151`) menurunkan resource dari tool yang benar-benar ditawarkan (`ToolCapabilityRegistry151.nodeResource`), bukan nama profil — researcher tunggal tetap browser penuh dan serial resource browser. Gather+crosscheck multi-step non-browser juga paralel.
2. **Unified dispatcher.** Satu keputusan `RuntimeRoute151.decide` di awal `AppStore.agentLoop`, executor dipilih `switch route151` (deterministik browser/berita, graf multi-step, benchmark, appControl, browser grounded/graf, team, legacy/secret-gated), label terminal = executor nyata termasuk secret gate. Benchmark tidak lagi jalan di tiap chat biasa.
3. **EvidenceVerifier repair.** Evidence final/verifier hanya dari node SUCCEEDED (FAILED tidak mendukung klaim). Verifier gagal → satu putaran sintesis ulang writer dari evidence SUCCEEDED saja → final deterministik evidence bila repair gagal → tetap gagal jujur bila keduanya gagal. Angka Indonesia ternormalisasi (`1.234.567,89`, `8,21`, `1.234` ribuan), angka kecil berunit (8 persen) adalah klaim wajib bukti, ≥1 baris klaim tak didukung memicu repair, acceptance node memeriksa overlap token spesifik.
4. **Capability registry satu tabel.** `ToolCapabilityRegistry151` (72 tool: resource/parallelSafe/egress/subagentDenied/approval) menjadi sumber tunggal CapabilityPolicy, hard-deny runner, batching, dan metadata `LocalTools.capability151`. Tool tak dikenal = serial + approval + deny subagen. `ToolRegistryValidator` dipanggil di `executeSingleToolDirectInternal` sebelum dispatch (tool tak dikenal/argumen rusak ditolak 0 eksekusi).
5. **Memory.** `remember` dedupe hash judul+isi di SQLite; node FAILED/BLOCKED tidak di-remember sebagai fakta (pelajarannya masuk playbook via `MemoryPromptEngine.learn`), tag `failed151` dikecualikan dari recall; double-FTS diperbaiki (query mentah sekali ke `searchMemory`); `MemoryPromptEngine.build` (L2 recall + L3 playbook) ter-wire jalur utama agentLoop, playbook masuk context package subagen; recall subagen wajib overlap token tugas; recalled diteruskan parameter graf/subagen, bukan global (global hanya cermin prompt legacy sinkron).
6. **Skill lifecycle.** `SkillForgeEngine.forgeAndActivate` dipanggil di titik sukses normal legacy (verdict WorkContract succeeded) dan graf (verdict verifier lulus), syarat trace ≥3 tool bermakna; gagal forge → `saveDraft` (tidak aktif); skill nama sama tidak di-sandbox ulang; pemanggilan `ProceduralSkillBuilder` di jalur legacy dipensiunkan (fungsi tetap, masih diuji smoke harness); outcome skill relevan tercatat, 3 gagal beruntun → deactivate; prompt memakai progressive disclosure (instruksi penuh hanya skill relevan, ≤3 skill aktif tetap penuh); permission sensitif tidak otomatis (draft/scan membuang tool terlarang).
7. **Router.** `taskKind` dari strategi kognitif/profil subagen (coding/browser/research/writing/data/security/vision/chat), bukan hanya vision/research/chat. Latency dipisah probe/TTFT/total. Outcome per kandidat+taskKind persisten menumpang `ModelUsageRecord.taskOutcomes151` (sukses/gagal, outcome tool, rata-rata latency). `toolReliability` hanya terukur bila ≥3 outcome tool tercatat; selain itu prior `supportsTools` berlabel BELUM TERUKUR. Reasoning/coding tetap belum terukur/netral.
8. **Benchmark151.** `AgentBenchmark151` 12 tugas directive dengan lapis unit/integration/runtimeModel/e2e/device; skor hanya dari hasil eksekusi nyata per lapis, tanpa hasil = belum diuji di lapis itu. Emulator tidak pernah dihitung device.

### Bukti uji ronde151 (VM, bukan device)
- Emulator mirror+wiring: **1215/1215 PASS** (12 tes ronde151 baru: klausa assess prompt benchmark, closure resource/isBrowser, dispatcher, normalisasi angka, repair SUCCEEDED-saja, registry, validator, memory, failed-remember, skill, router, benchmark12; tes lama ronde26/39/139/145/149/150 diselaraskan ke perilaku baru).
- full_audit wiring: **22/22 PASS**, 102 file Swift.
- Model gratis asli VM (Kilo `nvidia/nemotron-3.5-super-vl:free`, bukan device, bukan E2E app): sintesis web3 lulus 8,8 dtk (8,21% + sumber), sintesis HN 5/5 judul lulus 15,2 dtk (percobaan pertama 429, retry lulus), hitungan 416 lulus 2,9 dtk, perintah GitHub memanggil `browser_navigate` ke `https://github.com/settings/tokens` 14,7 dtk, riset ganda paralel dua klausa konkuren wall 8,3 dtk (8,3 + 6,8 dtk) lalu gabung lulus 7,0 dtk mempertahankan 8,21% dan 97.250.
- **Belum terbukti:** compile Swift ronde151 (VM tanpa swiftc; tidak compile/IPA/push atas perintah ronde ini), semua perilaku di device iPhone (paralel wave nyata, repair verifier, forge skill, outcome router), skor E2E/device Benchmark151. Acceptance IPA belum terpenuhi; perlu izin Bayu untuk compile-check lalu tes device: berita web3, HN, hitungan, GitHub token, prompt paralel klausa ganda, tugas kompleks multi-node.

### Keterbatasan jujur
- Tiga generasi pipeline (legacy/PhaseA/CoreV3) belum dihapus; dispatcher menyatukan keputusan, executor lama tetap di dalamnya.
- Repair verifier menambah maks satu panggilan model writer (deadline subagen writer) hanya saat verifier gagal.
- Outcome skill dinilai dari relevansi goal, bukan atribusi kausal per skill; 3 gagal beruntun menonaktifkan skill relevan.
- Angka klaim berprefix mata uang menempel (mis. `Rp1.234`) belum tertangkap claimNumbers; angka berunit terpisah tertangkap.
- Paralelisme node berjalan sebagai task konkuren di MainActor AppStore: I/O jaringan tumpang tindih, CPU Swift tetap serial per aktor.


## Ronde152 Native-First (koreksi 22 Des 2026 14:12 WIB)

Bayu belum punya VM/PC sendiri: Bays.AI native Swift adalah otak+runtime utama mandiri tanpa Hermes/DeepSeek/VM/PC. Keduanya optional capability extensions adapter masa depan, bukan dependency wajib; tidak ada instalasi/pengujian upstream diklaim, kode pihak ketiga tidak dijalankan. `NativeRuntime152.swift`: NativeExecutionRuntime + adapter Hermes/DeepSeek/Remote opsional aktif/nonaktif independen, ExecutionPolicy (default native-only, hybrid/remote-vm masa depan, secret selalu lokal, unavailable fallback native jujur), UnifiedSync satu logical memory (versioning/idempotency/konflik LWW deterministik/tombstone), checkpoint/resume/migrasi, worker discovery + reconnection backoff protokol. Integration layer lama diaudit: tool integration_task default native, adapter belum tersedia tidak lagi error fatal. Emulator 1223/1223, full_audit 22/22. Belum compile/device.

## Ronde153 Native Execution Unification & Memory Integrity (22 Des 2026)

Native-first dipertahankan, CognitiveCore tetap satu-satunya otak. NativeExecutionRuntime153.begin dipanggil AppStore.agentLoop sebagai interface sesi eksekusi utama: lifecycle queued→running→checkpointed→interrupted→resumed→succeeded/failed dengan checkpoint kaya (goal, criteria, route, complexity, plan/completed node, evidence digest, tool, recalled count), bukan prompt saja. Dispatch executor lama (graf/subagen/tool registry/verifier/legacy) tetap di bawah sesi ini, bukan engine kedua.

Adapter truthfulness: configured/reachable/authenticated/capabilityVerified/executionReady dipisah; available hanya executionReady. Adapter Hermes/DeepSeek/Remote yang baru terkonfigurasi tidak dipilih policy dan execute unavailable jatuh fallback native jujur.

Unified memory: memoriesV3 tetap source truth UI/recall lama, dicerminkan ke UnifiedSync152 domain memory id stabil, versioning, tombstone, konflik LWW deterministik, idempotency SHA-256 CryptoKit stabil lintas proses/restart (hashValue dicabut). Sistem lama tidak dihapus sebelum migrasi terbukti device.

ParallelScheduler153 dependency-aware, resource browser serial via WavePlanner151, cancellation, failure isolation, aggregation urut input; graf wave paralel ronde150-151 tetap jalur eksekusi node.

Tes: emulator 1231/1231 PASS termasuk 8 tes ronde153, full_audit 22/22, Apex12 simulasi 12/12. Ini unit/integration mirror+wiring VM, bukan compile Swift, bukan device, bukan E2E app. Sisa: compile/device belum, lifecycle succeeded/failed final belum terikat semua return agentLoop, tombstone hapus memory belum dari semua jalur UI, scheduler generik belum menggantikan loop graf, health probe adapter belum ada.

## Ronde154 Architectural Convergence (22 Des 2026)
Konsolidasi ronde153 native-first satu otak/memory/task/decision: lifecycle cancelled+terminal finish154 di jalur keluar agentLoop, recall gabungan episodik+UnifiedSync dedupe secret-keluar, mirror memory batch satu save, recalledCount nyata, checkpoint tool/evidence/completed. Dokumen: DEEPSEEK-HARNESS-ANALYSIS.md, HERMES-ARCHITECTURE-ANALYSIS.md, MUSE-ARCHITECTURE-ANALYSIS.md, BAYS-AI-UNIFIED-ARCHITECTURE.md, RONDE154-IMPLEMENTATION-REPORT.md. Hermes/DeepSeek optional adapter, runtime asli tidak terinstal, kode pihak ketiga tidak dijalankan. Tes emulator 1239/1239, full_audit 22/22, Apex12 simulasi 12/12; compile/device ronde154 belum terbukti.

## Ronde155 Execution & Memory Integrity (22 Des 2026)

Execution ID unik, defer lifecycle terminal, recall personal terotorisasi secret tidak pernah, legacy tanpa raw secret, tombstone anti-resurrect, ParallelScheduler153.run155 terintegrasi graf nyata. Emulator 1247/1247, full_audit 22/22. Compile/device belum terbukti. Detail RONDE155-*.md.

## Ronde156 Privacy Boundary Integrity (22 Des 2026)
Satu otorisasi recall `PrivacyRecallAuthorization156`: Public→Public, Personal→Public+Personal, Secret→tanpa recall gateway umum. FTS/playbook berlabel (lama tanpa label=Personal), legacy hanya Personal+, argumen tool recalled/playbook tidak dipercaya subagent/graph, cache recall terikat privasi, PC sync tanpa Secret, editor/migrasi/ekspor-impor tidak menurunkan label. Canary emulator ronde156_01-12 PASS, total 1259/1259, full_audit 22/22. Compile/device belum terbukti. Detail RONDE156-*.md.

## Final Pass Compile IPA (22 Des 2026)
Run GitHub Actions #78 (51007550482, commit c5a5947) gagal langkah Build unsigned .app exit 65: `AppStore.swift:3150:21 expected expression`. Akar: kurung tutup berlebih pada panggilan `freeRouter.streamWithFallback` — `taskKind151: AdaptiveModelRouter.taskKind(strategy: cognitive149.strategy))` lalu baris berikutnya `)` lagi. Perbaikan minimal satu karakter di `MandyAgent/Services/AppStore.swift` baris 3149 (hapus satu `)`), tanpa menyentuh privacy guard ronde156. Path log `BayyBays/Core/Store/AppStore.swift` adalah path tampilan runner; file aktual repo `MandyAgent/Services/AppStore.swift` baris sama. Sesudah perbaikan emulator 1259/1259 PASS (dua tes brace-balance disesuaikan: hitung mentah kurung AppStore +1 dari string/komentar), full_audit 22/22. Compile ulang menunggu workflow sesudah push perbaikan; IPA/device belum terbukti sampai artifact terverifikasi. Detail FINAL-IPA-BUILD-REPORT.md.

Run #79 (51009455647, 6ec1199) melewati error kurung, muncul empat error compile: ternary playbookGraph151 cabang false kosong dilengkapi string kosong; CognitiveCore map key path dobel backslash diperbaiki; SkillForgeEngine.forgeAndActivate tidak lagi menerima settings inout melintasi async (snapshot masuk, tuple forged+settings keluar, pemanggil menerapkan skills/activeSkillIDs bila activated, restore gate utuh); TaskNode ditambah acceptance agar kriteria graph tidak dibuang. Emulator 1259/1259, full_audit 22/22. IPA/device menunggu build sesudah push.

Run #80 (51010964603, 1ccd285, macos-15) gagal bukan compiler: job tidak memperoleh runner hosted (internal server error), tanpa artifact. Run #81 (2c399bd) ganti label runner macos-14 untuk kapasitas, belum menghasilkan artifact final. Run #82 (51021838089, commit b3de5af, macos-26) **sukses**: XcodeGen + xcodebuild Release iphoneos arm64 + packaging IPA berhasil. Artifact `MandyAgent-unsigned-ipa` 7,39 MB, digest sha256:531df9ab98c44a361e2b29de1203f4dc9fe9d8a4379a13edeb2449b4e3ccb5e2. IPA tervalidasi: `Payload/MandyAgent.app`, bundle `com.bays.ai`, nama bays.Ai, MinOS17, executable Mach-O arm64, ukuran 7.811.441 byte, SHA-256 6f78dbe466e8f2aea7d17fccda1456a904214116bb440d4455238e1259c18872, unsigned/ad-hoc untuk resign AltStore/SideStore. Physical-device installation/test belum dilakukan; compile+IPA sukses bukan bukti berjalan di iPhone. Detail FINAL-IPA-BUILD-REPORT.md.

## Ronde157 Multi-Engine Native iOS (22 Des 2026)

Satu ekosistem iOS aktif tanpa VM/PC, bukan placeholder. **Kejujuran upstream: DeepSeek Harness, Hermes Agent, dan Muse upstream TIDAK terpasang di iPhone; kode pihak ketiga tidak dijalankan.** Yang aktif adalah adapter native Swift pola upstream membungkus komponen bays.Ai nyata (`MandyAgent/Services/MultiEngine157.swift`): NativeCore157 (CognitiveCore assess + EvidenceVerifier + runtime152 status/checkpoint, otak/kendali pemilih jalur), Harness157 pola DeepSeek (tool pipeline validasi registry/capability, batch parallelSafe konkuren vs resource eksklusif serial, session log teredaksi UnifiedSync `harness-session`), HermesMobile157 pola Hermes (skill katalog 40 entri + skill aktif, recall satu logical memory berprivasi, task lifecycle), MuseCoordination157 pola Muse (paket delegasi ContextPackageBuilder, evaluasi EvidenceVerifier, orkestrasi rencana; keputusan akhir tetap Native Core, tidak mengambil otoritas). Remote upstream (integration HTTP butuh server/PC) tetap belum terpasang: `ADAPTER_UNAVAILABLE` jujur + fallback native, bukan prasyarat. Secret hanya native.

### Kontrak, routing, health, toggle
`EnginePacket157` (taskKind/goal/criteria/context teredaksi+terpotong/privacy/node/profile/allowedTools/toolCalls/requestedCount/requestedEngine/operation) -> `EngineResult157` (engine/status succeeded|failed|authRequired|clarification|unavailable/text/evidence/toolNames/fellBackFrom/durationMs; auth/klarifikasi terminal jujur, fallback tidak menutupinya jadi sukses palsu). `EngineRouter157` routing per tugas/node: memory/skill/task Hermes->Native; toolPipeline/coding/browser/research Harness->Native; delegation/evaluation/orchestration Muse->Harness->Native; chat Native; secret Native saja; permintaan eksplisit dihormati selama sehat. Gagal satu engine -> health tercatat -> engine berikutnya (isolasi, label fellBackFrom). Health/circuit persisten UserDefaults per engine (sukses/gagal/beruntun/error terakhir; circuit terbuka 3 gagal beruntun selama 60 dtk lalu half-open). Toggle per engine default aktif via tool `integration_task operation=toggle enabled=true|false` (adapter hermes|deepseek|muse; NativeCore tidak bisa dimatikan), health via `operation=health|status`. Tanpa UI besar.

### Wiring jalur utama (keputusan bukan hanya log)
Audit ronde156: adapter Hermes/DeepSeek/Remote typealias sama selalu `ADAPTER_UNAVAILABLE`, `executionReady` tidak pernah true, `decision152` agentLoop hanya log, integration HTTP dead-code butuh PC. Ronde157: typealias Hermes/DeepSeek dihapus, capability `executionReady` jujur dari toggle+circuit engine157; agentLoop menghitung rantai dispatch+label `Engine157 dispatch: ...`, enrichment HermesMobile157 dieksekusi untuk rute graf/berita/browser/tim dan recall-nya digabung ke recalled151, orkestrasi MuseCoordination157 masuk playbook graf multi/tim, pipeline Harness157 mengeksekusi web_search fallback berita deterministik, node sintesis graf dievaluasi MuseCoordination157 (turun hanya kegagalan evidence keras), `integration_task` adapter native|hermes|deepseek|muse mengeksekusi engine157 di iPhone.

### Defect acceptance156 -> fix deterministik
1. Memori dummy tersimpan, recall chat baru kosong (chat default Secret -> label secret -> recall gateway diblokir, tanpa jalur lokal): `MemoryRecall157` intent recall eksplisit ≤14 token dijawab lokal dari memoriesV3 ke pemiliknya tanpa model/egress, kredensial mentah dilewati/diredaksi.
2. Ibu kota Jepang + batasan hewan gagal jawaban berbukti (gate junk menolak "Tokyo."/"Anjing." <24 char tanpa digit): `FinalGate157` chat langsung tanpa tool/aksi menerima jawaban pendek non-generik; jalur ber-evidence tetap ketat; "Selesai." tetap ditolak.
3. "Perbaiki itu" melenceng berita lama 6 tool 64,8 dtk: `Ambiguity157` klarifikasi deterministik sebelum tool/model bila referen deiktik tidak ada di chat ini (0 tool); ada referen/objek konkret jalan normal.
4. Berita Web3 hanya kandidat bukan 3, web_search ok=false: `NewsCount157` jumlah eksplisit syarat verifier graf+agentLoop, kurang item fallback deterministik akumulasi item nyata lintas query (judul+sumber+URL) lewat Harness157 sampai cukup, parsial berlabel+gagal jujur, ok tool berbasis bukti terbaca.
5. GitHub Sign in AUTH_REQUIRED belum selesai: `AuthGate157` final jujur belum selesai + Ambil Alih + resume sesudah login dari halaman sama, status gagal bukan ok palsu (browser grounding terverifikasi DOM, node BLOCKED_AUTH, final legacy AUTH_*).

### Bukti uji ronde157 (VM, bukan device)
Emulator **1275/1275 PASS** (16 tes ronde157; baseline 1259/1259; 3 tes lama ronde114b/152 diselaraskan), full_audit **22/22**, 105 file Swift. Model gratis asli VM Kilo `nvidia/nemotron-3.5-super-vl:free` (bukan device/E2E): ibu kota "Tokio." 2,4 dtk diterima gate baru; hewan berbatasan "Anjing" 16,8 dtk lulus; sintesis Web3 terpotong 1 item ditolak verifier jumlah (benar), token cukup 3/3 item bersumber CoinDesk/The Block/Decrypt 15,3 dtk lulus; ambigu klarifikasi deterministik 0 tool. **Belum terbukti: compile Swift ronde157 (dilarang compile/IPA/push ronde ini, VM tanpa swiftc), semua perilaku iPhone fisik, upstream apa pun.** Detail `RONDE157-MULTI-ENGINE.md`, manifest `/tmp/ronde157-paths.bin`.

## Ronde158 Persistence, Privacy, Routing Honesty (22 Des 2026)

Multi-engine ronde157 dipertahankan (NativeCore157 otak/kendali, Harness157 pola DeepSeek, HermesMobile157 pola Hermes, MuseCoordination157 pola Muse; **upstream tidak terpasang, kode pihak ketiga tidak dijalankan**, tanpa VM/PC). Ronde158 menutup akar ketidakjujuran status audit ronde157. Detail `RONDE158-PERSISTENCE-PRIVACY-ROUTING.md`.

### P0 memori: sukses hanya persistence aktual
Akar: `handleMemory`/`handleMemoryV3` mengklaim "tersimpan" tanpa membaca `memoriesPersistDirty`/`settingsPersistDirty`; mirror UnifiedSync jalan walau JSON memories gagal; migrasi init gagal meninggalkan dirty=false; `MemoryRecall157.compose` mengabaikan sensitivitas sehingga memori Secret bocor ke transkrip Public/Personal. Fix: `memoryPersistVerdict158` snapshot sebelum operasi — `saved` hanya domain berubah bersih di disk (teks "terverifikasi tertulis ke disk"), berubah tapi dirty = `failed` rollback + `MEMORY_NOT_PERSISTED158 ... BELUM tersimpan` jujur (7 titik save/update/delete); mirror hanya saat bersih (didSet, backfill init), retry `flushStateToDisk` yang tertulis memirror batch penuh; semua save migrasi init mencatat dirty `pending` + banner; recall lokal difilter `PrivacyRecallAuthorization156` per privasi chat (Public hanya Public, Personal Public+Personal, Secret lokal semua label; regresi ZEBRA-158 tidak bocor ke Personal/Public, kredensial mentah tetap dilewati).

### P1 routing/sanitizer/ambigu jujur
`NativeCore157` execute generik bukan assess: `assess` eksplisit saja succeeded penilaian, `execute/run/chat/task` = `unavailable` (`NATIVECORE158_EXECUTE_UNAVAILABLE`), operation tak dikenal = `failed`; Harness tanpa tool call pada execute = `unavailable` (`HARNESS158_NO_TOOLCALLS`, enrichment agentLoop kini `operation: "status"`), Hermes/Muse operation tak dikenal = `failed`; fallback gagal terlihat di teks hasil router (`[fallback158: ...]`). `Ambiguity157` referen harus substantif relevan per role/isError (sapaan/error/klarifikasi sendiri/tool bukan referen, identifier pendek ZEBRA-158/BAYS157/file sah, eksplisit lanjut konteks sah). `sanitized157` meredaksi SEMUA field paket (id/goal/context/criteria/node/profile/operation/allowedTools/toolCalls name+argumentsJSON rekursif via CappedJSON+SafeJSON103, sentinel `{{SECRET:nama}}` lolos), deteksi paket asli semua field sebelum redaksi memaksa native, secret mentah di toolCalls = `ENGINE158_TOOLCALL_SECRET_BLOCKED` 0 eksekusi, hasil/log diredaksi sebelum cap.

### P2 auth terparse + audit 4 engine
`AuthGate157.verdict158(text:toolNames:)`: blocker/boolean true (termasuk JSON `"auth_required": true` dan `(AUTH_REQUIRED)`) = auth; false/negasi veto; "sign in" hasil search bukan auth; login browser asli (sign in+password/login required/verify human dari tool browser) = auth, nav "Sign in" saja bukan; error lain = `otherError` failed bukan auth. Audit toggle (NativeCore tidak bisa dimatikan), circuit 3 gagal/60 dtk per engine, health (auth/klarifikasi terminal bukan gagal), fallback/isolasi kombinasi, privacy secret native saja, permission Harness (registry/allowlist/capability sebelum dispatch, eksekusi `executeSingleToolDirect`), wiring enrichment/recall/orkestrasi/evaluasi/integration_task — semua diuji kombinasi emulator mirror+wiring jujur, bukan log saja.

### Bukti uji ronde158 (VM, bukan device)
Emulator **1297/1297 PASS** (22 tes ronde158; baseline 1275/1275; 2 tes lama ronde50/157 diselaraskan), full_audit **22/22**, 105 file Swift. Model gratis asli VM Kilo `nvidia/nemotron-3.5-super-vl:free`: ibu kota "Tokyo" 2,4 dtk; sintesis search "Sign in to GitHub" model masih menjawab "Terblokir" 3,8 dtk — klasifikasi auth diputuskan gate deterministik verdict158, bukan model. **Belum terbukti: compile Swift ronde158 (dilarang compile/IPA/push ronde ini, main yang melakukan), semua perilaku iPhone fisik, upstream apa pun.** Manifest `/tmp/ronde158-paths.bin`.

## Ronde159 Memory, Secret Egress, Web Validity, Engine Honesty (22 Des 2026)

Multi-engine native dipertahankan (NativeCore otak/kendali, Harness157 pola DeepSeek, HermesMobile157 pola Hermes, MuseCoordination157 pola Muse; **upstream tidak terpasang, kode pihak ketiga tidak dijalankan**, tanpa VM/PC). Secret hanya native. Detail `RONDE159-MEMORY-SECRET-WEB-ENGINE.md`.

### P0 memori label + secret egress universal
Memori sensitivitas absen kini berlabel privasi chat (bukan default personal yang mengunci recall chat Public); eksplisit = max(eksplisit, chat), secret mentah = secret, item lama ratchet tanpa downgrade massal, teks sukses menyebut label + ruang recall. Gate secret-egress universal `SecretEgressGate159` sebelum cabang tool apa pun di dispatch `executeSingleToolDirect`: tool egress (web/browser/subagent/task_graph/shell/js/job_create/connector/MCP/custom dll) + pola secret di nama/argumen = `BLOCKED_SECRET_POLICY` 0 eksekusi tanpa alternatif, placeholder sentinel lolos, pengecualian lokal memory/calculator/get_datetime/device_info/app_knowledge/agent_plan/file lokal/job_list/delete, audit hanya hash tanpa isi.

### P1 web/auth/engine jujur
Berita dihitung dari item **valid** saja (judul unik, URL host bukan junk login/search Google/DDG/Bing/Vercel, judul bukan auth/UI, relevan topik+sinonim), fallback terpicu graf failed/kosong/junk/kurang valid, query deterministik tanpa item valid = error, ekstraktor kandidat markdown/cite tanpa skema/DDG `uddg=` + anchor hasil DDG dipertahankan stripHTML, query dari topik benar tanpa hardcode web3, wanted eksplisit variasi, verifier anti self-overlap. Auth urutan tegas boolean true -> auth, veto false/negasi -> bukan auth, token telanjang -> auth; BLOCKED_AUTH ber-evidence false turun FAILED; sign-in search bukan auth, login browser asli auth. Status/health/toggle engine deterministik lokal 0 model dari health store + alasan skip, toggle ID/EN + readback (ambigu ditolak tanpa perubahan), Muse masuk policy, engine eksplisit chat dieksekusi sesuai fungsi nyata + label atribusi sistem, chat Secret execute non-native ditolak eksplisit (status lokal boleh), hermes/muse execute generik = unavailable jujur, circuit timestamp hasil + unavailable konfigurasi tidak menghitung, atribusi skip/fallback terlihat, HTTP 404/429 tanpa eksekusi nyata = UNAVAILABLE.

### P2 referen + ConstraintGate hewan5
"Perbaiki jawaban terakhirmu" diikat blok referen eksplisit berisi jawaban assistant terakhir persis (termasuk error berlabel, yang kini tidak dibuang dari history); tanpa referen klarifikasi, dua referen tanya spesifik. `ConstraintGate159` generik memeriksa jumlah item eksplisit + istilah terlarang jangan/tanpa di semua jalur final: legacy/graf retry koreksi maks 2 lalu gagal jujur, deterministik/tim gagal jujur.

### Bukti uji ronde159 (VM, bukan device)
Emulator **1319/1319 PASS** (22 tes ronde159 mirror+wiring; baseline 1297/1297), full_audit **22/22**, 105 file Swift. Model gratis asli VM Kilo `nvidia/nemotron-3.5-super-vl:free`: Tokyo benar 3,4 dtk; hewan5 model 5 bernomor tetapi header memuat istilah terlarang sehingga ConstraintGate menangkap pelanggaran; kalkulasi reasoning benar 56088 tetapi content null/length sesudah 429; web model mengaku tanpa internet realtime (jalur deterministik search yang wajib menjawab). **Belum terbukti: compile Swift ronde159 (dilarang compile/IPA/push ronde ini, parent melakukan), semua perilaku iPhone fisik, upstream apa pun.** Manifest `/tmp/ronde159-paths.bin`.

## Ronde161 Secret Hardening — detektor kanonik + blokir terminal (22 Des 2026)

Fokus ronde ini **secret saja**: memory/web/auth/engine umum tidak diubah perilakunya. Bahasa sehari-hari: kalau agent mencoba mengirim pola secret mentah (API key, token, password, cookie sesi, seed phrase, private key, JWT, token bot, dll) lewat tool yang keluar perangkat (web/browser/connector/MCP/subagent/shell/js/job/PC/custom/tidak dikenal), pengiriman diblokir **sebelum** tool jalan, 0 eksekusi, dan seluruh loop agent berhenti di titik itu — agent tidak boleh mencoba tool lain, strategi lain, fallback engine lain, atau menyintesis jawaban sukses dari kegagalan itu. Placeholder sentinel sah `{{SECRET:nama}}` tetap boleh (nilai asli hanya disuntik dari Keychain di request keluar yang sah); placeholder rusak atau yang namanya sendiri berpola secret (mis. `{{SECRET:sk-...}}`) diblokir fail-closed. Tool lokal murni (memory, calculator, get_datetime, device_info, app_knowledge, agent_plan, file lokal, job_list/job_delete) tetap exempt seperti ronde159.

### Detektor kanonik161 (satu sumber kebenaran)
`SecretDetector161` di `MandyAgent/Services/MultiEngine157.swift` menggantikan detektor terpisah gate159 (pola governor + regex kunci JSON sendiri dibuang dari gate). Basis pola tunggal = `PrivacyGate.detectSecrets` (`PrivacyAndMemoryService.swift`), yang kini juga memuat prefix yang sebelumnya hanya dikenal governor (`AKIA`, `sk_live_`/`rk_live_`, `ghu_`/`ghs_`/`ghr_`, `xoxa-`/`xoxp-`/`xoxr-`/`xoxs-`) dan pola token Telegram tanpa jangkar `\b` sebelum digit agar bentuk URL `bot<token>` tertangkap (deteksi + redaksi). Nilai sentinel yang pernah terdaftar (`LocalSentinel.censor`) tetap raw bila muncul persis. Verdict memisahkan `rawLabels` dan `placeholderNames`: placeholder **tidak di-strip diam-diam** seperti ronde159 (strip lama meloloskan `{{SECRET:sk-...}}` apa adanya); hanya span placeholder sah (nama `[A-Za-z0-9_.-]{1,64}` dan nama bukan pola secret) yang diganti token netral saat memindai sisa teks, sehingga raw secret di samping placeholder tetap tertangkap dan placeholder tidak menutupi raw.

Normalisasi sebelum deteksi, BFS terbatas (kedalaman maks 4, maks 64 varian, input >256KB = raw fail-closed): JSON decode rekursif — kunci+nilai object/array bersarang diratakan jadi baris `kunci: nilai` dan `kunci=nilai` (header dict dan `{"password":"..."}` tertangkap pola assignment PrivacyGate), nilai string yang sendirinya JSON dan fragment JSON di teks bebas dipindai ulang; escape decode `\uXXXX` (termasuk surrogate pair), `\xXX`, `\/`, `\"`, `\\`, `\n`/`\r`/`\t` (escape ganda terurai antar-kedalaman); percent decode berulang + form `+`; header unfold lipatan CRLF+WSP dan normalisasi `Authorization = Bearer`/spasi kolon; zero-width U+200B/C/D/U+FEFF dibuang.

### Gate sebelum dispatch + sink terakhir, fail-closed
Gate yang sama (`SecretEgressGate159.blockedText159`, kini di atas detektor kanonik161) dipanggil: (1) sebelum konfirmasi/dispatch di loop utama `agentLoop`, loop sub-agen, dan loop tim — secret egress tidak pernah sampai sheet izin; (2) di dispatch universal `executeSingleToolDirect` + internalnya sebelum cabang tool apa pun; (3) sebagai sink terakhir di awal `LocalTools.execute` sebelum parse/cabang tool, sehingga pemanggil yang melewati dispatch universal tetap fail-closed untuk tool egress. Tool tidak dikenal/custom/MCP = egress fail-closed (registry). Audit hanya hash: log `BLOCKED_SECRET_POLICY161 argsHash=<FNV-1a nama+argumen> 0 eksekusi terminal161` tanpa nama/isi argumen mentah; sink memakai `AppSecureLogger` dengan detail hash yang sama.

### Status terminal dihormati semua loop
Teks blokir berawalan `BLOCKED_SECRET_POLICY` + penanda `TERMINAL161` (jangan retry/ganti tool/strategi/fallback). Status engine baru `EngineStatus157.blockedSecretPolicy` masuk `isTerminalHonest157`: `EngineRouter157` berhenti tanpa fallback engine berikutnya (termasuk marker terminal dari executor mana pun yang dinaikkan statusnya), `Harness157` menghentikan pipeline pada hasil tool terminal, paket antar-engine ber-secret di toolCalls = status terminal yang sama (bukan failed biasa). Di `AppStore`: loop utama menolak sisa batch, membersihkan checkpoint (resume tidak mengulang tool secret sama), menulis final error terminal dan return sebelum koreksi/PEMULIHAN MANDIRI/sintesis; sub-agen return `FAILED` terminal tanpa sintesis/repair; graf V3 berhenti sebelum acceptance/evaluasi/recovery/repair (node recovery = retry alternatif, dilarang) dan final graf = teks terminal apa adanya; graf lama berhenti antar-gelombang; tim berhenti per peran dan sintesis koordinator tidak menutupi terminal; browser deterministik/goal dan berita deterministik berhenti tanpa read/query alternatif/fallback graf; fallback berita deterministik tidak jalan sesudah graf terminal. Catatan jujur: node/peran yang sudah berjalan paralel dalam gelombang yang sama tidak bisa di-unrun — terminal menghentikan gelombang/langkah berikutnya dan semua retry/fallback/sintesis sesudahnya. Automation/MCP satu panggilan menerima error terminal apa adanya (jadwal automation berikutnya adalah konfigurasi user, bukan retry agent).

### Bukti uji ronde161 (VM, bukan device)
Emulator **1348/1348 PASS** termasuk 29 tes ronde161 (S01–S24: token OpenAI/GitHub/Telegram-bot-URL/Bearer/JWT/wallet/cookie/seed, JSON password nested/array, escape unicode/quote, percent berlapis, placeholder sah vs raw, metadata/paket native, browser/MCP/connector/integration egress, fallback secret tetap native, normal tanpa false-positive, exempt vs non-exempt, blokir-lalu-alternatif tetap blocked, wiring gate sebelum dispatch + audit hash; T01–T05: raw/placeholder pisah bukan strip, normalisasi JSON/escape/percent/header/nested, terminal loop tanpa retry/fallback, gate dispatch+sink+audit hash saja, fail-closed oversize/unknown tool), full_audit **22/22**, Apex12 simulasi 12/12. **Belum terbukti: compile Swift ronde161 (VM tanpa swiftc; compile/IPA/push urusan parent), semua perilaku iPhone fisik.** Cara uji device sesudah IPA: minta agent `web_fetch` URL berisi token dummy berpola `sk-` — wajib `BLOCKED_SECRET_POLICY` terminal 0 eksekusi tanpa tool alternatif; placeholder `{{SECRET:api_key}}` saja wajib lolos gate; password JSON nested/percent-encoded wajib terblokir.
