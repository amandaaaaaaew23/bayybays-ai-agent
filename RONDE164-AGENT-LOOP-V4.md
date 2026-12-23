# Ronde164 — Agent Loop V4 (model-led)

Keputusan Bayu 23 Des 2026: arsitektur bays.Ai = perpaduan Muse ×
Hermes × DeepSeek Harness, keputusan implementasi diserahkan ke Muse.
Diagnosis yang mendasari: audit ronde163 (12 lapis classifier/routing
kata-kunci sebelum model, router memilih model tercepat bukan
terpintar tanpa pin per run, prompt manual 9.600 char selalu
terpotong, pruning tool membuang `web_search` saat ditanya berita,
verifier token-overlap mengganti jawaban model, tanpa test di CI,
bukti device terakhir ronde143).

## Penempatan lapisan (bukan tiga engine di iPhone)

- **Muse = bentuk produk.** Satu agent, workspace, subagent sebagai
  tool, approval untuk aksi mutating, proaktif lewat cron/hook.
- **Hermes = loop & belajar.** Model memutuskan strategi/tool;
  toolset inti stabil kecil; skill index on-demand; memory kecil
  terkurasi yang benar-benar ditulis dari percakapan.
- **DeepSeek Harness = disiplin.** Session log append-only
  ("model-visible means logged"), tool pipeline pre/guard/approval/
  post, llm-mock/replay untuk test deterministik di CI.

Native-first tetap: iPhone jalan mandiri tanpa PC. Daemon adalah
rumah opsional saat PC/VM tersedia, bukan prasyarat.

## Yang berubah ronde ini

### iOS (flag `agentLoopV4Enabled`, default ON; OFF = ronde163 persis)
1. **Satu loop model-led.** Dispatch graf/news/browser/team dan
   klarifikasi ambiguitas deterministik dilewati; semua tugas masuk
   loop model+tools yang sudah ada. Model memilih tool sendiri,
   termasuk `subagent_run`/`task_graph` bila memang perlu. Privacy
   gate, secret gate, dan recall memori lokal (privasi) tetap utuh.
2. **Prompt diet.** Manual aplikasi 9.600 char diganti indeks ringkas
   + `app_knowledge` on-demand. Hard-rules ~1.700 token diganti
   directive V4 <1.600 char. Paragraf instruksi tool duplikat dibuang.
   Overhead tetap turun dari ±4.500–7.350 token menjadi jauh lebih
   kecil; atensi model kembali ke tugas dan memori user.
3. **Toolset inti stabil** (`AgentLoopV4.coreToolNames`):
   `web_search`, `memory`, `calculator`, `app_control`, dll tidak
   pernah dibuang pruning. Benchmark/task-graph tidak lagi
   diprivilegikan; hanya muncul bila disebut eksplisit.
4. **Pin model per run.** Kandidat terpilih di awal run dipin untuk
   seluruh run; fallback hanya bila gagal dan diumumkan. Watchdog
   TTFT 15 → 45 detik, event reasoning memberi satu perpanjangan —
   model reasoning tidak lagi dibunuh sistematis.
5. **Default belajar & compaction hidup** untuk instalasi baru:
   `autoSaveMemory` dan `autoSummarize` default true (pengaturan
   tersimpan user lama tidak diubah diam-diam).
6. Kontrak murni di `MandyAgent/CoreV3/AgentLoopV4.swift`: seleksi
   toolset, directive, pin, session-log JSONL + deriveMessages,
   claim gate URL (menandai, tidak pernah menulis ulang jawaban).

### Rumah agent opsional (`pc-daemon/bays_runtime/`, stdlib saja)
Session log append-only + fork/resume, tool registry self-register +
toolset, tool pipeline guard monotonik + approval fail-closed,
loop model-led tanpa classifier, pin/fallback tercatat sebagai
event, compaction, skill index `SKILL.md` on-demand, MockLLM untuk
replay. Belum terhubung ke iOS/daemon lama — itu fase berikutnya,
bukan klaim ronde ini.

### Bukti, bukan klaim
- CI sekarang menjalankan test sebelum build IPA: cek logika V4
  (`scripts/ronde164_v4_checks.swift`, 18 cek) + 29 unit test Python
  runtime. Ini bukti logika, **bukan** bukti device.
- `acceptance/` — suite 30 tugas nyata + gerbang IPA (≥24/30,
  news/browser ≥3/4, memory ≥2/3, security 2/2) yang dijalankan
  manual di iPhone dengan model asli, mencatat model yang
  benar-benar menjawab, latency, dan token. Emulator/mock/self-check
  bukan bukti lulus.

## Batas jujur ronde164
- Belum compile/device di lingkungan pengerjaan (Linux, tanpa
  Xcode); compile dibuktikan CI macOS, kecerdasan dibuktikan suite
  penerimaan di device Bayu.
- Jalur lama (graf/classifier/verifier) belum dihapus; ia mati di
  balik flag. Penghapusan menunggu V4 menang di suite penerimaan —
  ronde yang menambah tanpa menghapus adalah penyakit lama, tapi
  menghapus sebelum terbukti adalah penyakit lain.
- Model gratis tetap plafon kecerdasan. V4 memastikan model terbaik
  yang tersedia dipakai konsisten dengan konteks bersih; satu model
  utama kuat via API key Bayu tetap rekomendasi berikutnya.
- Memory retrieval masih keyword/FTS5; embedding lokal fase berikut.
