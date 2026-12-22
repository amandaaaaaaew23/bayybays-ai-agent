# Bays.AI Unified Architecture (Ronde154)

Satu identitas, satu otak (CognitiveCore), satu logical memory (memoriesV3 source truth UI + UnifiedSync152 sync/recall), satu task system (NativeTaskSession153 lifecycle), satu decision authority (RuntimeRoute151+ExecutionPolicy152). Native Swift/iOS mandiri; Hermes/DeepSeek/Remote optional adapter default mati, hanya executionReady yang dipilih.

## Diagram alur runtime
```
USER
 └─ AppStore.agentLoop (entry point aktual)
     ├─ CognitiveCore.assess (tujuan/kompleksitas/rencana/kriteria)
     ├─ RuntimeRoute151.decide (satu keputusan executor)
     ├─ ExecutionPolicy152.decide (native/remote, privasi, paralel)
     ├─ NativeExecutionRuntime153.begin (lifecycle+checkpoint kaya)
     ├─ Recall gabungan: MemoryPromptEngine episodik + UnifiedSync152.recallMemory154 (dedupe, secret keluar)
     ├─ Executor: grounding adapter | graph wave paralel resource | team | legacy direct
     │    └─ Subagen context package+playbook+memory, tool registry capability+validator
     ├─ EvidenceVerifier (+repair ronde151) → final / gagal jujur
     └─ session.finish154 (succeeded/failed/cancelled + tool/evidence/completed) → UnifiedSync checkpoint
Adapter opsional (Hermes/DeepSeek/Remote): configured→reachable→authenticated→capabilityVerified→executionReady; selain executionReady = fallback native.
```

## Sub-sistem
A Cognitive Core: assess, rencana node, kriteria, strategi. B Unified Memory: working/episodik/semantik/prosedural, mirror batch ronde154, tombstone, SHA-256 idempotency, konflik LWW deterministik, recall gabungan. C Agent Lifecycle: queued→running→checkpointed→interrupted→resumed→succeeded/failed/cancelled, skill forge/outcome. D Execution Engine: tool native, scheduler dependency/resource, cancel, failure isolation, aggregation. E Orchestration: dispatcher satu keputusan, router outcome, jobs, terminal observability. F Verification: claim-evidence, acceptance, repair. G Runtime Abstraction: native default, adapter opsional.

## Validasi level (jujur)
Source: ada. Main-path: ter-wire agentLoop. Unit/integration: emulator mirror+wiring. Simulator: Apex12 simulasi. Device: terakhir ronde143, ronde154 belum. Compile Swift ronde154 belum terbukti.

# Mapping Gabungan Adopt / Adapt / Reject / Defer per Mekanisme

Definisi: **Adopt** = ambil pola apa adanya, implementasi Swift native.
**Adapt** = ambil pola dengan perubahan wajib yang disebut. **Reject** =
tidak diambil, alasan disebut. **Defer** = tunda sampai prasyarat disebut
terpenuhi; bukan penolakan permanen. Tidak ada mekanisme yang berarti
"jalankan kode upstream" kecuali baris Defer yang eksplisit.

| # | Mekanisme | Sumber | Keputusan | Bentuk di bays / alasan |
|---|---|---|---|---|
| 1 | Session log append-only + deriveMessages + "model-visible means logged" | DeepSeek | Adopt | Fondasi audit/replay; evidence store ber-ID+hash (integration layer ronde152 sudah membuktikan bentuk JSONL+sha256, 27/27 tes) |
| 2 | Tool pipeline pre/guards/approval/execute/post/finalize/result, guard monotonik | DeepSeek (+Muse permission gate) | Adopt | Perkuat satu pintu executor AppStore; guard di kode, tak bisa dilompati prompt |
| 3 | llm-mock / llm-replay / testkit deterministik | DeepSeek | Adopt | Tes runtime tanpa bakar model gratis; replay regresi ronde143/148 |
| 4 | Fase turn eksplisit preflight→request→tool→recovery→finalizer | Hermes | Adopt | State machine turn teruji per fase |
| 5 | Tool registry self-register + toolset per sesi/peran | Hermes, DeepSeek, Muse | Adopt | Registry Swift satu tabel (sudah ada ronde151); skema terkirim = toolset aktif saja |
| 6 | Skill index di prompt, isi on-demand, cache indeks | Hermes, Muse | Adopt | Hemat konteks model gratis |
| 7 | Provider resolver (provider,model)→(mode,key,base_url) + fallback + auxiliary chain | Hermes | Adopt | Model gratis default + custom API Bayu; auxiliary murah untuk kompresi/vision |
| 8 | Error classifier menentukan aksi + jittered backoff + failover reset | Hermes | Adopt | Retry/kompresi/fallback/berhenti berdasarkan kelas error |
| 9 | Prompt tier stable→context→volatile, konteks dinamis di user-copy | Hermes, Muse (standing files) | Adopt | Stabilitas + cache; evidence masuk tier volatile terstruktur |
| 10 | Delegasi anak konteks segar, goal+context eksplisit, envelope JSON, parent_session_id, batas depth/konkurensi | Hermes, Muse, DeepSeek | Adapt | Wajib: anak browser tetap dapat navigate/click/type (approval mutasi, bukan hard-deny); blokir hanya rekursi tak terbatas, ubah memory permanen, kirim eksternal; konteks terpilih, bukan riwayat utuh |
| 11 | Subagent seam multi-provider (spawn/fork/ACP/SDK) | DeepSeek | Adapt | In-process Swift dulu; provider remote hanya via integration layer bila infrastruktur ada |
| 12 | Everything-is-plugin Cordis + profile/bundle/patch YAML | DeepSeek | Adapt | Registry kapabilitas statis + preset per agen; plugin dinamis YAML ditolak di iOS |
| 13 | Team task board + dependensi; kanban durable CAS/TTL/heartbeat | DeepSeek, Hermes | Adapt | Papan tugas/DAG ringan native; kanban hanya untuk lintas sesi, bukan delegasi dalam-turn |
| 14 | Compaction + tool-result-pruner + token-meter; preflight >50% + flush memory | DeepSeek, Hermes | Adapt | Wajib pertahankan evidence/URL/angka; verifier cek evidence tak hilang sesudah kompresi |
| 15 | Checkpoint/persistence JSONL-SQLite + migrasi berantai | DeepSeek, Hermes | Adapt | SQLite iOS, migrasi versi eksplisit; tolak generasi file zstd |
| 16 | Memory curated frozen-snapshot + FTS5 session search + provenance klaim | Hermes, Muse | Adapt | Snapshot stabil + memory terstruktur terindeks ber-bukti sumber; bukan 2,2k char bebas |
| 17 | Background review menulis memory/skill; Curator stale/arsip | Hermes | Adapt ketat | Hanya usulan/draft lewat gate verifier/manusia; arsip bukan hapus; tak pernah tulis langsung |
| 18 | Approval pola berbahaya + hardline blocklist + fail-closed timeout; permission card berbinding | Hermes, Muse | Adapt | Tanpa bypass ala container; binding spesifik per aksi |
| 19 | execute_code RPC ke tool | Hermes | Adapt | Script terbatas/JSCore allowlist tool; bukan Python bebas |
| 20 | IterationBudget bersama + grace call penutup | Hermes | Adapt | Budget iterasi+token parent/anak; planner+verifier tetap di atas loop |
| 21 | Cron agent fresh; cron/hook instruksi tersimpan | Hermes, Muse | Adapt | Konteks terpilih eksplisit, bukan nol konteks |
| 22 | MCP client/manager; connector seam berkontrak | DeepSeek, Hermes, Muse | Adapt | Di iOS lewat jembatan/integration layer; kontrak dulu, bukan kode bebas |
| 23 | Planning implisit model + todo sebagai otak | Hermes | Reject | Diganti planner eksplisit bays (node, dependensi, kriteria selesai); todo = tampilan |
| 24 | Final text dipercaya tanpa verifier | Hermes | Reject | Diganti evidence verifier yang menolak final tak berbukti + replan (inti direktif Bayu) |
| 25 | Runtime Node/Electron DeepSeek utuh di iOS; Python monorepo Hermes di iOS | DeepSeek, Hermes | Reject | Tidak jalan di sandbox iOS; port pola ke Swift |
| 26 | Plugin market/skill pihak ketiga tanpa audit | DeepSeek, Hermes | Reject | Belum security audit; permukaan credential/file/network |
| 27 | Gateway 25+ platform, TUI/desktop, terminal backend docker/ssh/modal | Hermes | Reject | Di luar scope satu permukaan iOS; execution env bays = browser analitis + tool native |
| 28 | Container bypass approval; push state/kredensial ke sandbox remote | Hermes | Reject | Secret selalu lokal (native-first) |
| 29 | Model berbayar/DeepSeek account sebagai default | DeepSeek | Reject | Default gratisan + custom API pilihan Bayu |
| 30 | Installer curl\|bash / PM toolchain; embed runtime upstream | Hermes | Reject | Rantai pasok + berat; pola saja |
| 31 | Menjalankan dsh/Hermes asli di VM sebagai backend bays | DeepSeek, Hermes | Defer | Prasyarat: infrastruktur milik Bayu + persetujuan eksplisit eksekusi kode tak tepercaya di VM/container disposable + smoke lulus + grant capability integration layer. Sampai itu adapter_unavailable jujur + fallback native |
| 32 | Benchmark perbandingan 4 sistem (bays/DeepSeek/Hermes/Muse) | Ronde152 | Defer | 20 skenario belum dijalankan sebagai perbandingan karena upstream belum terinstal; jangan karang success/latency/token/biaya |
| 33 | UI konfigurasi integration layer (base URL + token) + forwarder device→loopback | Ronde152 | Defer | Sesudah compile-check Swift; token tak pernah ditampilkan; bind loopback tak dilonggarkan |

Catatan duplikat bays yang mapping ini tidak selesaikan sendiri (audit
ronde152): dua task graph, dua classifier intent, dua verifier, dua daemon
PC, memory banyak rumah. Konsolidasi bertahap adalah pekerjaan ronde
berikutnya; mapping di atas memberi target akhirnya (satu registry, satu
planner, satu verifier, satu logical memory).

# Metode Verifikasi (berlaku untuk ketiga analisis)

Prinsip: klaim arsitektur ≠ bukti kecerdasan. Setiap mekanisme Adopt/Adapt
di atas hanya boleh disebut "berfungsi di bays" sesudah lulus lapis bukti
yang relevan; emulator/compile bukan bukti device (aturan Bayu).

1. **Verifikasi sumber (upstream).** Klaim DeepSeek/Hermes hanya dari teks
   resmi yang dibaca (repo/docs), dengan commit/versi dicatat; lisensi
   dibaca utuh sebelum redistribusi. Tidak menjalankan kode pihak ketiga
   tanpa persetujuan eksplisit Bayu sesudah penjelasan risiko, dan hanya
   di VM/container disposable dengan home terisolasi, tanpa gateway, tanpa
   ekspos port, tanpa data pribadi/secret, tanpa model berbayar. Smoke
   minimum bila diizinkan: `--version/--help/doctor`, satu task llm-mock
   (DeepSeek) / kanban+skills+memory tanpa model (Hermes), latency nyata
   dicatat — bukan dikarang.
2. **Verifikasi wiring (bays).** Tes source-level membuktikan mekanisme
   terhubung jalur utama, bukan pajangan: referensi silang dari
   AppStore/executor, registry memuat tool, policy mengizinkan yang harus
   diizinkan (browser navigate/click/type untuk profil browser) dan
   menolak yang harus ditolak. Pola bukti ronde152: integration layer
   27/27 tes (auth 401, token 0600, loopback, permission fail-closed,
   timeout/cancel/retry, evidence sha256, idempotency 409, memory LWW,
   recovery interrupted, audit tanpa prompt/token).
3. **Verifikasi deterministik.** llm-mock/replay + benchmark deterministik
   (pola CognitiveBenchmark 12 area) untuk regresi: final angka tanpa
   evidence ditolak, evidence nyata tidak dibuang final (kasus ronde143),
   node gagal memicu replan beda strategi bukan retry prompt sama, wave
   paralel benar-benar paralel, kompresi mempertahankan evidence.
4. **Verifikasi model gratis asli.** Prompt penerimaan (HN, berita Web3,
   hitungan, GitHub navigate — kasus yang pernah gagal device) dijalankan
   ke model gratis yang benar-benar dipakai bays, bukan hanya emulator;
   gagal = tidak compile/kirim IPA (aturan Bayu 22 Des). Catat
   success/latency/token per tugas; skor kemampuan router diukur dari
   outcome, bukan asumsi.
5. **Verifikasi device.** Satu IPA kandidat sesudah lapis 2–4 hijau dan
   izin Bayu; tugas penerimaan di iPhone Bayu (HN, berita Web3, hitungan,
   browser multi-langkah, memory lintas sesi, recovery sesudah kill app).
   Status ditulis jujur per mekanisme: terbukti device / baru emulator /
   baru source / belum. Ronde143 = bukti device terakhir yang diketahui
   (HN+416 lulus, Web3 gagal di final); ronde144+ belum compile/device
   sampai dinyatakan sebaliknya oleh laporan build.
6. **Verifikasi keamanan.** Permission fail-closed diuji negatif: tanpa
   token 401, capability tak di-grant ditolak, `shell/payment/wallet`
   tak bisa di-grant walau ditulis di konfigurasi, subagen tak bisa
   memanggil tool egress/approval, audit log tanpa prompt/token/secret,
   secret tak keluar device, bind loopback tak dilonggarkan untuk device
   (forwarder operator yang berauth, bukan bind publik).
7. **Benchmark perbandingan (bila Defer #31/#32 dibuka).** 20 skenario
   ronde152 (research, paralel, coding, dependency, browser, GitHub,
   memory lintas sesi, skill creation/improvement, contradiction,
   hallucination, recovery, resume, routing, long-context, reasoning,
   tool failure, model failure, multi-runtime, E2E) dijalankan dengan
   tugas+model+budget yang sama per sistem; laporkan success, latency,
   token, biaya apa adanya termasuk gagal. Tanpa itu, tidak ada klaim
   "setara/melebihi Hermes/Muse".

