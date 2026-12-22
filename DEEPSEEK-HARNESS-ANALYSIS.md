# DeepSeek Harness — Analisis Arsitektur untuk bays.Ai

Status bukti: **belum terinstal, belum smoke test.** Clone shallow
`deepseek-ai/deepseek-harness` 26.078 file, commit
`9e7a0955611d0ce6ad198b8b750cbb90ee1d120b` (17 Des 2026), versi
`0.3.0-rc.4`, lisensi MIT, `pnpm@11.28.5`, Node `^24.22.3 || >=26.13.1`.
Sesudah clone, runtime memblokir eksekusi kode repo (execution-risk check);
`pnpm install`/build/`dsh --help`/task nyata tidak dijalankan. SAFETY.md repo
sendiri: experimental developer-preview, belum security audit, bisa
menjalankan kode model + plugin pihak ketiga dengan akses
network/proses/credential/file, sandbox tidak menjamin isolasi. Dokumen ini
hasil baca teks (README, LICENSE, SAFETY.md, package.json,
docs/architecture.md, docs/tool-execution-pipeline.md, README paket
core/subagent/compaction/team, apps/cli/README.md). Melanjutkan instalasi
butuh persetujuan eksplisit Bayu, idealnya VM/container disposable.

## Mekanisme inti (klaim source/dokumen)

1. **Everything-is-a-plugin di atas Cordis.** Model adapter, tool registry,
   session log, agent loop semua plugin yang bisa diganti dari konfigurasi;
   tidak ada privileged core. Registrasi = efek reversibel yang unwind saat
   plugin unload. Komposisi boot: profile (daftar bundle + plugin
   out-of-tree + `cordis.patch.yml` user) menumpuk bundle berurutan di atas
   entry list kosong; HMR opsional; inspeksi via `dsh --dump-config`.
   Profil bawaan: web, headless, sdk, sdk-minimal, acp, desktop (reserved).
2. **Turn/step flow eksplisit.** Step = 1 request model + tool-nya; turn =
   0..n step. `turn/start` → claim input → snapshot model+ToolStep →
   `agent/pre-step` (accept/rewrite/reject) → `step/start` →
   `agent/request` → commit pesan → stream LLM → `tool/call*` → pipeline
   tool → `step/end` → `agent/turn-stopping` → `turn/end`. Waterfall
   listener wajib `next()` — hook tidak bisa diam-diam menelan alur.
3. **Tool pipeline terjaga** (`ctx.tools.execute()`): parse batch →
   scheduling/cancellation → log `tool/call` sebelum eksekusi →
   `tools/pre-execute` (allow/deny/ask→approval one-shot, tak terjawab =
   deny) → **monotonic guards** (deny/abstain, identitas terlindung, tidak
   bisa di-reorder/dilompati) → `tools/execute` (timeout/retry/metrics
   membungkus dispatch) → body tool → `projectContent` →
   `tools/post-execute` (accept/block/replace/add context) → normalisasi
   snapshot lossless-JSON (gagal = isError) → `finalizeContent` (invariant
   konten) → `tools/result` (hasil otoritatif beku) → satu event
   `tool/result` model-facing. Sub-call PTC lewat pipeline sama.
4. **Session log append-only = sumber kebenaran.** `deriveMessages()`
   memproyeksikan riwayat dari log; prinsip "model-visible means logged"
   (request harus bisa direkonstruksi dari log). `assistant/message`
   menanam stream utuh; `assistant/attempt` menyimpan attempt
   gagal/retry/cancel di luar riwayat model. Persistence JSONL bergenerasi
   (`session.vN.jsonl[.zstd]`, tak pernah rename/hapus generasi commit)
   atau SQLite, migrasi format berantai vN→vN+1, checkpoint policy,
   projection (fold event jadi view), fork/resume dari prefix induk.
   Kelemahan diakui dokumen: hard process loss sebelum settlement =
   attempt stream tidak durable.
5. **Subagent seam multi-provider** (`ctx.subagents`): spawn in-process
   (anak fresh), fork in-process (seed riwayat induk), ACP, Codex,
   Claude Code, dsh-sdk out-of-process; tool delegasi model-facing +
   control (pesan antar agen, interrupt, list status). Anak tetap terlihat
   induk saat jalan maupun tersimpan.
6. **Paralelisme tanpa DAG umum.** Tidak ada paket DAG eksplisit. Paralel =
   batch tool call satu step (bounded), subagent tree, background jobs
   (`job_*`), team task board (`agent-team`: kepemilikan + dependensi tugas
   antar agen dalam satu root session), goal-round-driver. Dependensi ada
   di level board, bukan scheduler DAG.
7. **Konteks & kompaksi:** paket context (instructions, file/session
   reference, time, working directory, progress, reminder), compaction
   otomatis saat tekanan token + `/compact` + tool-result-pruner +
   image-offload, token-meter, system-prompt section terurut + variabel.
8. **Validasi/error:** approval deny-by-default, skema tool masuk prompt
   assembly, snapshot hasil lossless, llm-retry, timeout-policy,
   repeat-tool-reminder, sandbox (fs/bash, local/windows-acl/policy),
   credentials seam, permission-presets. Step gagal mencatat tool result
   yang hilang (tidak menggantung).
9. **Extensibility:** capability seam 3 peran (Service Definition /
   Provider / Consumer) untuk llm/tools/shell/fs/subagent/commands manusia
   (tanpa turn model); MCP client/manager/resources; skill filesystem;
   plugin manager/market dengan cek `engines.dsh` + version-exemptions
   eksplisit; browser-use, computer-use, connector, ACP, schedule,
   webhook; `llm-mock`/`llm-replay`/agent-loop-testkit untuk tes tanpa
   model berbayar.

## Relevansi ke bays.Ai (native-first)

Yang berharga bukan runtime-nya (Node 24/26 + pnpm + Electron tidak jalan
di iOS; 26 ribu file; breaking changes dijanjikan) melainkan tiga pola:
(a) session log append-only + "model-visible means logged" sebagai fondasi
audit/replay/evidence — bays saat ini evidence masih string lepas cap
4.000 char tanpa store ber-ID bersama (audit ronde152); (b) tool pipeline
pre/guards/approval/execute/post/finalize/result dengan guard monotonik —
memperkuat satu pintu `executeSingleToolDirectInternal` yang sudah benar;
(c) llm-mock/replay untuk tes runtime deterministik tanpa membakar model
gratis. Pola plugin Cordis terlalu dinamis untuk iOS: ambil registry
kapabilitas statis + preset per agen (bays sudah punya
`ToolCapabilityRegistry151` satu tabel — arahnya sama). Team board hanya
inspirasi papan tugas ringan; jangan berharap scheduler DAG dari dsh.
Menjalankan dsh utuh di VM sebagai backend = DEFER sampai ada infrastruktur
milik Bayu + persetujuan eksekusi kode tak tepercaya + smoke lulus; saat
ini belum terbukti jalan sama sekali. Plugin market pihak ketiga tanpa
audit dan DeepSeek account sebagai default model = REJECT (biaya, lock-in,
SAFETY.md sendiri belum diaudit).

=== DOKUMEN 2: HERMES-ARCHITECTURE-ANALYSIS.md ===

