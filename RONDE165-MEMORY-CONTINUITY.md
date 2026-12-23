# Ronde165 — Memori Antar Sesi ala Muse

Tanggal: 23 Desember 2026. Branch lokal `ronde165-memory-continuity`
(dari ronde164). Status: **belum compile, belum device** — lihat
"Batas jujur".

## Masalahnya

Di Muse, buka chat baru pun konteks penting ikut sendiri: ada sistem
di belakang layar yang mengekstrak fakta durable dari tiap percakapan,
mengurasi memori jangka panjang, dan mencari lintas semua chat.
bays.Ai ronde164 baru punya fondasi: autoSave + recall episodik
kata-persis, tergantung model rajin memanggil tool `memory`, tanpa
kurasi dan tanpa pencarian parafrasa. Ronde165 menutup celah itu.

## Keputusan desain

1. **Model yang memutuskan, kode menjaga pagar.** Ekstraksi fakta
   adalah review pass model (`extractionPrompt`/`extraction_prompt`)
   yang mengembalikan JSON ketat; kode hanya memvalidasi format,
   privasi, dan budget. Tidak ada classifier kata-kunci baru.
2. **Tanpa store baru di iOS.** Klaim diturunkan dari `memoriesV3`
   (`MemoryItem`) yang sudah ada. Di daemon, klaim hidup di
   `memory/claims.jsonl` append-only (event claim/supersede, pola
   session log DeepSeek Harness) dan dirender jadi `USER.md`/
   `MEMORY.md` terkurasi.
3. **Tanpa embedding sejati ronde ini.** Pencarian lintas sesi =
   stemming Indonesia ringan + grup sinonim terkurasi + TF-IDF
   cosine (daemon) / overlap terbobot IDF (iOS) + recency +
   confidence + ambang relevansi. Alasan: `NLEmbedding` bahasa
   Indonesia tidak terjamin tersedia, risiko compile tanpa bukti
   device, dan kegagalan historis parafrasa (MEM-02) tertutup
   dengan biaya nol. Embedding lokal kandidat ronde berikut bila
   suite penerimaan membuktikan ini kurang.
4. **Riwayat tidak dihapus.** Koreksi/konflik menjadikan klaim lama
   `superseded` (dengan `supersededBy`), bukan hilang. Duplikat
   memperkuat confidence klaim lama.
5. **Privasi tidak diturunkan.** Public hanya melihat public;
   personal melihat public+personal; secret hanya di rute secret
   terotorisasi dan tidak pernah ke gateway gratis. Ekstraksi tidak
   melahirkan klaim secret; secret mentah ditolak di pintu masuk;
   isi chat secret tidak diekstrak ke store umum (daemon).

## Perubahan

### iOS

- Baru `MandyAgent/CoreV3/MemoryContinuity165.swift` (pure
  Foundation): model `Claim` (teks, kategori
  profil/preferensi/proyek/orang/keputusan/episode, sumber chat,
  timestamp, privacy, confidence, status aktif/superseded, pinned),
  `extractionPrompt` + `parseExtraction` toleran-fail-closed,
  `mergeClaims` (dedupe/supersede/konflik angka), `backgroundReview`,
  `searchClaims` + `rankRecallTexts` (stemming+sinonim+ambang),
  `renderCuratedBlock` berbudget berlabel DATA.
- `Models.swift`: flag `memoryContinuity165Enabled` default ON,
  decode toleran. OFF = perilaku ronde164 persis.
- `AppStore.swift` wiring, hanya saat V4+165 hidup:
  blok memori terkurasi (dari `memoriesV3`, sesudah background
  review, budget `memoryMaxChars`) menggantikan blok
  `MemoryManager` lama di system prompt; ranking recall episodik
  memakai `rankRecallTexts` menggantikan overlap kata persis.
  Gate privasi/secret yang ada tidak diubah.
- `AppStore.swift` ekstraksi otomatis ter-wire: sesudah turn
  asisten selesai bersih (bukan batal/gagal, tidak ada run
  susulan), review pass berjalan sebagai Task latar terpisah —
  tidak memblokir UI/turn utama, gagal diam-diam tanpa banner.
  Panggilan model memakai jalur headless yang sama persis dengan
  autoSummarize (`quickHeadlessAskDetailed`: tools mati, retry 0,
  gate secret/eskalasi fail-closed), bukan client HTTP baru.
  Syarat jalan: flag V4+165+memory hidup, chat bukan Secret,
  rute lolos `PrivacyGate.evaluateRoute` (gate yang sama dengan
  blok terkurasi), dan ada pesan user baru sesudah watermark.
  Watermark per chat (`Chat.memoryExtractedCount165` +
  `memoryExtractedAt165`, decode toleran pola `summarizedCount`)
  mencegah ekstraksi ulang; jeda minimum 30 detik antar
  panggilan (menunggu, bukan membuang), maks 1 ekstraksi aktif
  per chat, maks 3 putaran untuk pesan yang masuk di tengah.
  Transkrip yang dikirim hanya pesan user/asisten sesudah
  watermark (cap 600 char/pesan); pesan berisi secret mentah
  (`PrivacyGate.detectSecrets` + `containsRawSecret`) dan klaim
  lama di atas level privasi chat tidak pernah masuk prompt.
  Hasil di-parse fail-closed (`parseExtraction`, lantai privasi
  = level chat, tidak melahirkan klaim secret), di-merge
  dedupe/supersede, lalu diterapkan ke `memoriesV3`: klaim baru
  jadi `MemoryItem` (cap 2.000, kategori keputusan ditandai
  `sourceRef ronde165:keputusan:<chatID>` karena tidak ada
  `MemoryCategory` untuknya), klaim superseded dikeluarkan dari
  store, duplikat menyegarkan `updatedAt`. Watermark hanya maju
  sesudah respons model non-error; privasi yang naik ke Secret
  di tengah panggilan membuang hasil fail-closed.

### Daemon Python (`pc-daemon/bays_runtime/`)

- Baru `memory165.py` (stdlib saja): cermin kontrak iOS +
  `ClaimStore` JSONL append-only (`ingest`/`review`/`search`/
  `curated_block`), `render_user_md`/`render_memory_md`.
- `loop.py`: parameter opsional `memory_store` + `extractor_llm` +
  `chat_id`/`chat_privacy`. Blok terkurasi ikut system prompt chat
  baru; sesudah jawaban final, review pass ekstraksi menyimpan
  fakta baru (gagal ekstraksi dicatat ke session log, tidak pernah
  menggagalkan jawaban; chat secret tidak diekstrak). Tanpa
  parameter ini perilaku ronde164 persis.
- `tools.py`: `memory_search` mencari klaim antar sesi dulu
  (stemming+sinonim+TF-IDF berambang), baris `MEMORY.md`/`USER.md`
  lama sebagai pelengkap.
- `__init__.py`: ekspor API memori 165.

### Test & penerimaan

- `pc-daemon/tests/test_memory165.py`: 33 test baru (stemming/
  sinonim, ekstraksi+parser+privasi, dedupe/supersede/konflik,
  background review, pencarian parafrasa+ambang+privasi, render
  budget/secret/pinned, claim store append-only, integrasi loop).
  Total suite daemon: **62 test, semua lulus** (29 lama + 33 baru),
  `cd pc-daemon && python3 -m unittest discover -s tests`.
- `scripts/ronde165_memory_checks.swift`: cek logika murni Swift
  pola ronde164 (dijalankan CI macOS dengan `cat` modul + script).
  **Belum dijalankan** — lingkungan kerja Linux tanpa swiftc.
- `acceptance/`: +3 tugas memory antar sesi (MEM-04 ekstraksi tanpa
  disuruh + supersede jadwal, MEM-05 blok terkurasi di chat baru,
  MEM-06 koreksi menggantikan fakta lama). Total 30 → **33 tugas**;
  gerbang total 24/30 → **27/33** (rasio 80% sama), kategori memory
  2/3 → **4/6**, security tetap wajib 2/2. `score.py`, README, dan
  contoh hasil disesuaikan bersamaan.

## Batas jujur

- **Belum compile Swift, belum device.** Titik rawan compile:
  wiring `AppStore.swift` (pemetaan kategori `MemoryItem` → claim,
  `routeCanHandleSecret`/`PrivacyGate.evaluateRoute` dipakai ulang
  dari blok lama), `CodingKeys` sintetis untuk field flag baru di
  `AppSettings`, dan `MemoryContinuity165.swift` sendiri (regex
  `range(of:options:.regularExpression)`, `JSONSerialization`
  casting). Modulnya pure Foundation dan konservatif, tapi itu
  bukan bukti.
- **Ekstraksi otomatis iOS ter-wire, belum terbukti di device.**
  Review pass latar jalan sesudah tiap turn bersih (lihat
  wiring di atas), tapi belum ada bukti compile apalagi bukti
  fakta benar-benar terekstrak dan muncul di chat baru — itu
  yang dibuktikan MEM-04 di iPhone. Titik rawan compile
  tambahan: fungsi ekstraksi di `AppStore.swift`
  (`scheduleMemoryExtraction165`/`runMemoryExtraction165`/
  `applyMergedClaims165`, pola `blockedSecret(_)`, tuple
  `quickHeadlessAskDetailed`) dan field watermark baru di
  `Chat` (CodingKeys sintetis + decode toleran).
- **Ekstraksi tergantung model.** Model gratis kecil bisa
  mengembalikan JSON rusak (parser fail-closed: tidak ada yang
  disimpan, watermark tetap maju agar tidak dicoba ulang
  selamanya — fakta di potongan itu bisa hilang) atau fakta
  sampah (confidence + ambang + kurasi membatasi dampaknya,
  bukan menghilangkannya). Satu panggilan model ekstra per
  turn bersih adalah biaya latensi/kuota nyata di gateway
  gratis, dibatasi watermark + jeda 30 detik + 1 aktif/chat.
- **Supersede di iOS menghapus item lama dari `memoriesV3`**
  (tidak ada field status di `MemoryItem`); riwayat klaim
  penuh hanya dipertahankan claim store daemon. Watermark
  berbasis jumlah pesan: edit/hapus pesan lama bisa membuat
  potongan terlewat atau terekstrak ulang (dedupe menahan
  duplikatnya).
- **Bukan embedding.** Parafrasa jauh di luar grup sinonim tetap
  bisa meleset. Itu trade-off sadar, bukan klaim semantik penuh.
- Daemon tetap belum terhubung ke iOS (transport pekerjaan
  berikutnya, sama seperti ronde164).
