# Hermes Agent — Analisis Arsitektur untuk bays.Ai

Status bukti: **belum terinstal, belum smoke test.** Audit 22 Des 2026 dari
repo resmi `NousResearch/hermes-agent` (commit main saat dibaca
`722ffa4bc4c8aa20eed1a6818e2a64f247ca3f1e`) + docs arsitektur resmi.
Clone shallow timeout 120 dtk, direktori target kosong, lalu execution-risk
check melarang install/run tanpa persetujuan eksplisit Bayu. VM Python
3.12.3, sedangkan first-party Hermes mensyaratkan Python 3.14 via
installer/PM resmi (yang juga mengelola Node/pnpm/ripgrep/FFmpeg) — venv
manual bukan jalur resmi. Lisensi dinyatakan MIT, tapi GitHub API membaca
`Other (NOASSERTION)` (teks LICENSE termodifikasi); baca utuh sebelum
redistribusi apa pun. Skala raksasa: ~93.827 commit, klaim ~70.000 test.
Ini harness agent Python+TS, bukan model Hermes 3/Ollama. Tidak ada
latency/performa yang terukur di sini; angka upstream = klaim, bukan hasil
ukur. Catatan: Hermes cloud yang Bayu pakai di iPhone adalah layanan
terpisah; dokumen ini soal harness open-source-nya sebagai referensi pola.

## Mekanisme inti (klaim source/dokumen)

1. **Satu inti, banyak permukaan.** CLI, gateway 25+ platform, ACP, batch
   runner, API server, library — semua bermuara ke satu kelas `AIAgent`
   (`run_agent.py`, facade ~15 mixin, ~60 parameter konstruktor; loop di
   `agent/conversation_loop.py` + fase `agent/turn_*.py`). Cron = AIAgent
   fresh tanpa history, memory nonaktif, skill terlampir sebagai konteks.
2. **Loop sinkron bounded.** Satu thread, `while api_call_count <
   max_iterations` (default `max_turns` 500), `IterationBudget` thread-safe
   consume/refund (execute_code RPC me-refund), fase turn berurutan
   preflight→prep→request→retry→normalisasi→tool/final→overflow/kompaksi→
   recovery→stop gates→finalizer. Tool-call di-append sebelum eksekusi;
   nama tool halusinasi di-repair; JSON rusak di-retry; interrupt via
   thread latar + steer text per iterasi. **Tidak ada planner DAG
   eksplisit** — perencanaan implisit di model + tool `todo` + delegasi +
   kanban.
3. **Tool registry self-register.** Singleton `ToolRegistry`, tiap file
   tool mendaftar saat import; 70+ tool, ~28 toolset yang bisa
   enable/disable per platform/sesi; skema yang dikirim ke model = toolset
   aktif saja. MCP client menambah tool runtime secara dinamis.
4. **Delegasi `delegate_task`.** Anak = instance AIAgent baru in-process di
   worker thread (bukan subprocess): konteks segar (parent wajib kirim
   goal+context eksplisit), toolset terbatas, maks 3 konkuren default,
   depth default 1 (config s.d. 3), role leaf vs orchestrator,
   `DELEGATE_BLOCKED_TOOLS` (delegasi rekursif, clarify, memory,
   send_message, execute_code). Hasil satu envelope JSON jadi tool-result
   parent; sesi anak di SQLite sama dengan `parent_session_id`; kontrol
   status/pause/interrupt. Jalur durable terpisah: **kanban** SQLite, CAS
   claim + TTL 15 mnt + heartbeat, dispatcher gateway spawn worker profile,
   tool kanban hanya terlihat worker (env gate).
5. **Memory 5 lapis.** Hot (messages+todo); curated file `MEMORY.md`
   ±2.200 char + `USER.md` ±1.375 char di-inject sebagai **frozen snapshot**
   system prompt saat sesi mulai (stabilitas prefix/cache), diedit via tool
   memory; procedural = skills; external provider plugin (satu aktif, hook
   on_pre_compress/on_delegation); cross-session SQLite `state.db` + FTS5
   + `session_search`, lineage antar-kompresi, atomic write. Prompt
   assembly berjenjang `stable → context → volatile`; konteks runtime
   dinamis masuk copy user-message, bukan system prompt (jaga cache).
   Kompresi preflight >50% window + saat overflow, flush memory sebelum
   konteks hilang, ContextEngine pluggable.
6. **Skill lifecycle tertutup.** `SKILL.md` standar agentskills.io; indeks
   nama+deskripsi di system prompt, isi penuh on-demand (`skill_view`),
   CRUD `skill_manage`; nudge ±15 iterasi + **background review** pasca-turn
   (fork AIAgent replay snapshot → putuskan simpan memory / buat-patch
   skill) + **Curator** periodik (stale, arsip skill idle, backup,
   konsolidasi); cache indeks 2 lapis; approval gate manusia opsional.
7. **Execution environment.** Terminal backend local/docker/ssh/modal/
   daytona/vercel_sandbox; satu container long-lived me-route semua
   terminal/file/execute_code termasuk subagent; browser Chromium CDP
   per-task; `execute_code` sandbox Python RPC ke tool. Approval pola
   perintah berbahaya → prompt manusia (timeout 60 dtk fail-closed),
   hardline blocklist selalu aktif. **Kelemahan tercatat:** backend
   container MELEWATI cek perintah berbahaya (container dianggap boundary);
   state `~/.hermes` termasuk kredensial di-push ke sandbox remote lalu
   sync balik.
8. **Provider abstraction.** Resolver bersama `(provider, model) →
   (api_mode, api_key, base_url)`, 18+ provider, OAuth, credential pool;
   5 API mode; format internal OpenAI lingua-franca; auxiliary client
   (vision/kompresi/ekstraksi) dengan fallback chain sendiri; ganti model
   tanpa ubah kode.
9. **Recovery.** Error classifier (auth/billing/rate-limit/overload/
   timeout/overflow/format) menentukan aksi; retry inner-loop jittered
   backoff 5–120 dtk; fallback provider berurutan + refresh kredensial
   401/403 + reset retry sesudah failover; respons kosong pasca-tool →
   synthetic nudge sekali; overflow → kompresi → retry; budget habis →
   grace call ringkasan; checkpoint per turn, session rescue/retention,
   startup watchdog, loop guard.

## Kelemahan yang menentukan untuk bays

God-facade satu kelas untuk semua permukaan (mitigasi mereka 70k test; bays
tidak punya itu — AppStore.swift 8.839 baris sudah titik kepadatan
terbesar); anak in-process berbagi proses (crash anak bisa menjatuhkan
parent; di iOS background limit lebih ketat); **tidak ada evidence
verifier/grounding gate** — final text model diterima apa adanya, persis
kegagalan bays ronde143; planning implisit membuat kualitas = kualitas
model (model gratis lemah + maks 500 iterasi = bakar kuota tanpa kemajuan
terukur); self-improvement background review = permukaan racun persisten
(skill/memory hasil prompt-injection dipakai sesi berikut, approval hanya
opsional); memory curated sangat kecil + frozen (fakta baru tak terlihat
sampai sesi berikut, recall bergantung ringkasan LLM lossy); container
bypass approval + push kredensial ke sandbox; berat diinstal, tidak ada
jalur port iOS (Python/subprocess/Chromium CDP tidak ada di sandbox iOS);
biaya tersembunyi panggilan model ekstra (review, kompresi, summarization,
auxiliary).

## Relevansi ke bays.Ai (native-first)

Ambil pola, bukan kode/runtime: fase turn eksplisit, registry+toolset per
sesi, skill-index hemat konteks, provider resolver + fallback + auxiliary
chain (inti kebutuhan model gratis default + custom API), error classifier
yang menentukan aksi, prompt tier stable/context/volatile. Adaptasi ketat:
delegate packet konteks segar + blocked-tools TAPI anak bays wajib tetap
dapat browser navigate/click/type (kegagalan ronde148 hardDeniedTools);
kanban durable untuk tugas lintas sesi, bukan delegasi dalam-turn; memory
frozen-snapshot perlu versi terstruktur berindeks + bukti sumber; background
review hanya menghasilkan usulan/draft lewat gate verifier/manusia, tidak
menulis langsung; kompresi wajib mempertahankan evidence/URL/angka dan
diverifikasi (pelajaran ronde143); approval tanpa bypass ala container.
REPLACE dua hal dengan inti bays sendiri: planning implisit → planner
eksplisit node/dependensi/kriteria; final dipercaya → evidence verifier
yang bisa menolak final + replan. REJECT: gateway 25 platform, terminal
backend container/SSH, installer curl|bash/PM, embed Python di iOS.

=== DOKUMEN 3: MUSE-ARCHITECTURE-ANALYSIS.md ===

