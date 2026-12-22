# ARCHITECTURE-AUDIT — bays.Ai (directive cognitive reset)

Audit source aktual, tanpa mengubah kode, tanpa compile/IPA/push.
Tanggal audit: 22 Desember 2026, mulai 13:03 WIB.

> **Peringatan snapshot (penting, jujur):** source berubah selama audit.
> Baseline saat audit mulai (ronde148): **101 file Swift, 81.160 baris,
> `AppStore.swift` 8.281 baris, CoreV3 13 file / 7.038 baris.**
> Snapshot terakhir yang diperiksa (±13:05 WIB, ronde149 in-flight oleh
> pekerja lain): **102 file Swift, 81.718 baris, `AppStore.swift` 8.367
> baris, CoreV3 14 file** (baru `CognitiveCore.swift` 445 baris;
> `ScopedSubagentRunner.swift` 1.196 → 1.202 baris; `FreeModelRouter.swift`
> dan `AppStore.swift` ikut berubah; `BAYS-COGNITIVE-ARCHITECTURE.md`
> muncul). Angka di bawah menyebut baseline/snapshot secara eksplisit.
> Nomor baris `file:fungsi` adalah snapshot terakhir kecuali disebut
> baseline. Ronde149 **belum terbukti compile/device** oleh audit ini.

## 1. Angka terukur

| Ukuran | Baseline ronde148 | Snapshot ronde149 in-flight |
|---|---:|---:|
| File Swift | 101 | 102 |
| Baris Swift total | 81.160 | 81.718 |
| `Services/AppStore.swift` | 8.281 (10,2% total) | 8.367 |
| `Services/` | 46 file / 47.096 | sama + perubahan router |
| `Views/` | 31 file / 19.614 | sama |
| `CoreV3/` | 13 file / 7.038 | 14 file / ±7.483 |
| `Models/` | 6 file / 4.576 | sama |
| `Tools/` | 2 file / 2.393 | sama |
| `App/` + `Shared/` + LiveActivity | 1+1+1 file / 443 | sama |
| README | 783 baris / 125.252 byte | belum berubah saat snapshot |
| pc-daemon Python | 2 file / 3.995 baris | sama |

File terbesar snapshot: `AppStore.swift` 8.367, `BrowserSessionStore.swift`
5.439, `GoogleBackupService.swift` 3.853, `BrowserDOMEngine.swift` 3.159,
`V3FeatureViews.swift` 2.561, `MCPServerService.swift` 2.521,
`ChatThreadView.swift` 2.152, `BrowserView.swift` 2.024,
`PersistenceStore.swift` 1.965, `LLMClient.swift` 1.916.
Fungsi terbesar: `AppStore.agentLoop` ±1.163 baris (mulai baris 2556),
`runSpecialistSubagentDetailedInternal` ±479 baris (mulai 4287),
`runAgentLoop` ±272 baris (2284). AppStore punya ±163 fungsi level-4-spasi.
Deklarasi tipe top-level-ish ±446 nama unik (metode grep, bukan compiler);
duplikat nama tipe hanya `BaysLogoMark` (target app vs Live Activity,
target berbeda — bukan konflik).

Dependensi eksternal: nol SPM/XCFramework di `project.yml`; hanya framework
Apple + `libsqlite3.tbd`. Import teratas: Foundation 68 file, SwiftUI 33,
UIKit 29, Observation 17, CryptoKit 16. Ini klaim README yang **benar**.

## 2. Peta arsitektur & dependensi (aktual)

```text
MandyAgentApp (@main, App/MandyAgentApp.swift:3, 257 baris)
  └─ RootSplitView + sheet (browser/model/voice/memory/jobs/marketplace/
     evaluation/activity/MCP approval) — semua state dari AppStore
       └─ AppStore (@Observable god-object, Services/AppStore.swift:10)
            ├─ state: settings, chats, draft, steering, approvals,
            │  generating/watchdog, terminal, activity, privacy runs
            ├─ layanan dimiliki langsung (baris 103-117): GoogleBackup,
            │  FreeModelRouter, MiniShell, AgentTerminal, MCPServer,
            │  PCRemote, Automation, NetworkSync, Evaluation, VoiceCall,
            │  BrowserSessionStore, RemoteTest, Background, LiveActivity
            ├─ chat pipeline: send → runAgentLoop → agentLoop (3 generasi)
            ├─ orkestrasi: runTaskGraph (lama) + runTaskGraphV3 (CoreV3)
            │  + runTeamAgentTurn + subagent_run langsung
            ├─ executor tool tunggal: executeSingleToolDirect(:5484)
            │  → executeSingleToolDirectInternal → LocalTools.execute
            │  / browser / PC / job / app_control / benchmark / graph
            └─ provider: makeManagedStream(:6933) → FreeModelRouter
               (gratis) atau LLMClient.stream (custom/Ollama PC)
CoreV3 (enum/class stateless-ish, dipanggil AppStore):
  IntentClassifier · DynamicGraphOrchestrator · ScopedSubagentRunner
  (+SubagentReport106) · DeterministicVerifierEngine · MemoryPromptEngine
  · SkillForgeEngine · BrowserBackendEngine · SQLiteStoreEngine
  · PhysicalAndSecurityGovernor · ApexBenchmarkSuite · KeepAwake
  · StreamFileAndDataEngine · WorkContractAndApprovalViews
  · CognitiveCore (ronde149, baru)
Services pendukung: LLMClient/PayloadBuilder, FreeModelRouter,
  BrowserSessionStore+BrowserDOMEngine, PersistenceStore, PrivacyGate/
  MemoryManager, PhaseAEngine (SpecialistProfile, sentinel, checkpoint),
  BlueprintEngine (DeterministicVerifier lama, TaskGraphEngine),
  AgentIntelligenceEngine (AgentIntentClassifier, AgentVerifierGate),
  JSRuntime, WorkspaceAndShell, MCP, PCRemote, GoogleBackup, RemoteTest,
  Voice/Speech, Automation, AppControlTool, kebijakan cap/security.
Tools: LocalTools (57 ToolSpec di `all`, baris 118-291) + ExtraTools
  (MCP client, lokasi, dll) + custom JS tools dari settings.
Persistensi: PersistenceStore (Documents/bays: settings.json, per-chat
  JSON, activity, checkpoint, draft) + SQLiteStoreEngine (WAL/FTS5:
  runs/nodes/artifacts/playbooks/benchmark/submit_journal/memory_fts,
  SQLiteStoreEngine.swift:66-81) + KeychainStore (secret) + UserDefaults
  (flag kecil). PersistenceStore dirujuk 54 file, AppStore 47 file,
  LocalTools 32 file — tiga hub dependensi terbesar.
```

Tidak ada modul Swift terpisah: satu target app, semua tipe saling terlihat.
Batas "CoreV3/Services/Tools" adalah folder, bukan batas compiler. Itu sebab
dependensi silang bebas (mis. CoreV3 membaca `PersistenceStore`,
`SpecialistProfile` di Services, `WorkContract` di BlueprintEngine).

## 3. Entry point & pipeline chat

Entry nyata:

- UI: `ComposerView.swift:502 store.send`, saran chat
  `ChatThreadView.swift:972`, kartu browser `BrowserView.swift:915`,
  Bots `@handoff` `HermesBrainWorkViews.swift:83` (hanya mengirim teks
  `@handoff @bot …` ke `send`; **tidak ada parser handoff** di AppStore/
  CoreV3/Tools — model yang menafsirkan), Remote Test
  `RemoteTestService.swift:930 store.send(bypassSecretWarning:true)`.
- Sistem: `MandyAgentApp.init` (recovery bundle sebelum AppStore, BG task,
  Live Activity reconcile), `onOpenURL → store.handleIncomingURL`,
  Shortcut prompt (draft, tanpa auto-send), automation/headless
  (`quickHeadlessAskDetailed`, `executeAutomationRule`), MCP server,
  voice call (`streamVoiceCallReply`). Jalur headless/automation/voice
  **tidak** melewati pipeline chat yang sama (tool mati di headless).

Pipeline satu giliran (`AppStore.send:1886 → runAgentLoop:2284 →
agentLoop:2556`):

1. `send`: gate restore, steering/antrean bila generating (binding chat
   ronde117, cap 20/32KB), PrivacyGate secret, pre-flight key, peringatan
   secret, offline outbox, append pesan user, `runAgentLoop`.
2. `runAgentLoop`: token run UUID, clear taint per giliran, klasifikasi
   benchmark untuk pending tool, keep-awake, Live Activity, terminal,
   watchdog 30 dtk (idle >180 dtk / total >900 dtk → terminal paksa),
   drain steering + outbox sesudah run, status jujur gagal/batal.
3. `agentLoop` — **tiga generasi dalam satu fungsi ±1.163 baris**:
   a. Deterministik: URL eksplisit → `runDeterministicBrowserRead110:4822`
      (navigate+read_dom+sintesis Swift); berita tanpa URL →
      graf researcher, kosong/junk → `runDeterministicNews113:4996`.
      Chat Secret melewati keduanya.
   b. V3 intent (`useV3Engine` default true, `AppStore.swift:289`):
      benchmark Apex/core6, appControl, browser (grounding ronde148
      `runBrowserGoal148:4908` bila tujuan ter-resolve, selain itu graf
      1 node browser), research (graf 1 node researcher). `.chat` jatuh
      ke legacy. Baseline: node graf **selalu 1 node statis** dari
      AppStore; snapshot ronde149: node dari `CognitiveCore.assess`
      (maks 2 node, lihat §10).
   c. Team mode → `runTeamAgentTurn:6649` (maks 3 peran paralel).
   d. Legacy loop penuh: PrivacyGate/rute, `AgentIntentClassifier`
      (classifier kedua), system prompt rakitan + memory + skill,
      streaming model, tool call (cap, duplikat, approval, taint),
      `AgentVerifierGate`, sintesis ulang maks 2×, verifikasi kontrak,
      checkpoint, skill prosedural dari trace, sintesis sesudah limit.
4. Final: `IntentClassifier.cleanFinalAnswer` di banyak cabang, persist
   chat, terminal/Live Activity/notifikasi ditutup sesuai status.

Konsekuensi: perilaku sangat tergantung cabang yang membajak prompt.
Prompt tool-task yang jatuh `.chat` memakai legacy (tool lengkap);
prompt yang kena `.browser/.research` memakai graf subagen ter-scope
(tool sempit); prompt URL/berita memakai deterministik. Tiga jalur punya
konteks, tool, verifier, dan format final yang berbeda.

## 4. Runtime / orkestrasi

- **Legacy loop** adalah runtime paling lengkap: riwayat, persona, memory,
  skill, attachment, steering, approval, checkpoint, verifier gate.
  Batas iterasi `settings.maxToolIterations`, wall-clock 300/600/900 dtk
  per domain, budget output tool 48k (gratis) / 128k char.
- **TaskGraph lama** (`runTaskGraph:4783` + `BlueprintEngine.TaskGraphEngine`):
  DAG wave, node paralel via TaskGroup (komentar: maks 2 stateless,
  browser serial — kode wave tidak menegakkan angka itu secara eksplisit
  di potongan yang diaudit), tiap node `runSpecialistSubagent` tanpa
  override allowlist. Masih hidup sebagai tool `task_graph`.
- **TaskGraphV3** (`runTaskGraphV3:5050` + DynamicGraphOrchestrator +
  ScopedSubagentRunner): lihat §9.3. Baseline wave dieksekusi **serial**
  (`for node in wave { await … }`), bukan paralel.
- **Team Agent** (`runTeamAgentTurn:6649` + `runSingleSubAgent`): 3 peran
  paralel nyata via TaskGroup, tool aman-paralel 8 nama, koordinator
  sintesis. Sistem subagen ketiga, terpisah dari specialist/scoped.
- **Automation/jobs**: `AutomationService` + wakeGate JS fail-closed
  (`PhaseAEngine.WakeGate`), eksekusi via headless/tool dengan deny
  orkestrasi (`executeSingleToolDirectInternal` origin automation).
- **Background**: keep-alive + BGTask + Live Activity; iOS tetap bisa
  suspend — bukan 24/7 (README jujur soal ini).

## 5. Provider / model

- `LLMClient.swift` (1.916 baris): `PayloadBuilder` (endpoint OpenAI-
  compatible/Anthropic/Gemini native, `enabledTools` pruning per domain
  fokus, build request 3 format), streaming SSE `URLSession.bytes`,
  parser tool-call teks fallback, think-tag filter, usage recording.
- `FreeModelRouter.swift` (803 baris baseline): kandidat gratis default
  **9** (`V2Models.FreeModelCandidate.defaults:52` — Kilo 4, OVH 4,
  LLM7 1; **Pollinations tidak ada di kode**), urutan tool/vision/privacy/
  pinned/cooldown, fallback 429/5xx/kosong, circuit breaker Retry-After,
  TTFT watchdog. Baseline: latency tercatat (`lastLatencyMs`) tetapi
  **tidak dipakai memilih**; tidak ada skor kemampuan per tugas.
  Snapshot ronde149: `AdaptiveModelRouter` dipakai di `orderedCandidates`
  (lihat §10 untuk cacatnya).
- Custom API: profil per provider, key Keychain, `/models` fetch, header/
  path/extra-body custom. Ollama PC via proxy profile.
- Pruning tool di `PayloadBuilder.enabledTools:253`: keyword domain fokus
  menyempitkan tawaran tool; tanpa sinyal domain semua tool dikirim.
  Ini lapisan keyword lain yang bisa menyembunyikan tool yang dibutuhkan
  (executor tetap mengizinkan, model tidak ditawari).

## 6. Memory & skill

Dua sistem memory yang tidak bertemu:

- **Aktif di chat**: `MemoryManager` (`PrivacyAndMemoryService.swift:526`,
  kategori fact/person/project/preference/episode — "5 lapis" versi ini)
  + `memoriesV3` di AppStore. `assembledSystemPromptWithStats:1752`
  menyuntik blok memory relevan (token-overlap, pinned/preference bonus,
  gate sensitivitas) + app knowledge + skill aktif + instruksi tool ke
  system prompt legacy/team/voice. Tool `memory` → `handleMemory:6371` /
  `handleMemoryV3:6521`.
- **Terputus**: `MemoryPromptEngine` (CoreV3, L0-L4 + FTS5 + playbook,
  514 baris) — `build:98`, `recall:211`, `learn:258/289` **tidak dipanggil
  AppStore sama sekali**; satu-satunya pemanggil luar file adalah
  `SkillForgeEngine.swift:309 remember` dan label UI
  `WorkContractAndApprovalViews.swift:471 summary`. FTS5 `memory_fts`
  hanya diisi `ScopedSubagentRunner.run` (remember ringkasan node) dan
  SkillForge; tidak pernah dibaca ke prompt chat/subagen baseline.
  Playbook tidak pernah ditulis dari kegagalan nyata (learn tak terpanggil).
- Subagen baseline tidak menerima memory/riwayat/skill induk sama sekali
  (hanya task prompt beku + artefak dependensi terpotong). Snapshot
  ronde149 menambah context package (lihat §10).

Skill:

- Katalog Hermes **40 skill** (`HermesCatalog.entries`, terverifikasi
  hitung 40) + **16 plugin** (`HermesPluginCatalog.definitions`, hitung
  16) — klaim README benar. Skill aktif disuntik sebagai teks instruksi
  ke system prompt; `restrictTools` menyempitkan izin tool.
- `ProceduralSkillBuilder.makeSkill` (PhaseA) dipanggil legacy loop
  sesudah trace sukses → skill prosedural (nonaktif sampai disetujui).
- `SkillForgeEngine` (538 baris: draft/test/forgeAndActivate/rollback/
  wakeGate) **terputus**: di luar file hanya `summary` untuk label UI.
  Klaim "SkillForge auto-aktif" tidak terjadi di jalur utama.
- Skill buatan prompt via `app_control create_skill` — jalur nyata
  terpisah dari SkillForge.

## 7. Tools & browser

- Registry: 57 ToolSpec (`LocalTools.all`) + custom JS tools. Executor
  tunggal `executeSingleToolDirect:5484` → internal: cek
  `permittedToolNames` (registry ∩ !disabled ∩ phoneOnly ∩ skill-restrict
  ∩ subagent-allowlist), disabled user, cancel, gate automation/taint/
  memory-delete, dispatch app_control/agent_plan/benchmark/task_graph(_v3)/
  subagent_run/job, sisanya `LocalTools.execute:576` dengan ToolContext
  (memory/shell/PC/browser/job handler dari AppStore). Output disanitasi
  satu pintu (`ToolOutputSanitizer`, cap `toolOutputLimit` default 16.000).
- Browser: `BrowserSessionStore` (5.439) + `BrowserDOMEngine` (3.159) —
  WKWebView multi-tab, safe-open ronde103, snapshot ref epoch, klik/ketik/
  select/fill/scroll/find/wait/screenshot/tabs/chat_turn makro, userscript
  GM, wallet Web3, adblock, unduhan. `executeAgentBrowserTool:5046`
  serial per sesi. Ini subsystem terkuat; terbukti device tidak FC
  sejak ronde103 (klaim README + memori proyek konsisten).
- `BrowserBackendEngine` (CoreV3, 562 baris: V3SnapshotRef/HitTest/
  StreamDetector/AuthWall/SubmitJournal) sebagian besar **terputus**:
  di luar file hanya `V3SubmitJournal.shared.reloadFromDisk()` dari
  GoogleBackup dan label `summary`. Snapshot/hit-test/auth nyata hidup
  di BrowserDOMEngine/BrowserSessionStore, bukan di sini.
- Grounding ronde148 (`BrowserGoal148` alias 20 layanan + pencarian web
  nama tak dikenal; GitHub+token → halaman token) aktif di cabang
  browser; aksi lanjutan diserahkan ke graf browser yang baseline-nya
  lumpuh (lihat §9.1) — grounding membuka halaman, kelanjutannya lemah.

## 8. Subagent & verifikasi (peta)

Empat sistem subagen hidup bersamaan:

1. `runSpecialistSubagent(Detailed/Internal)` — executor model/tool nyata,
   7 profil `SpecialistProfile.defaults` (coder/researcher/browser/data/
   security/writer/benchmark, `PhaseAEngine.swift:16-52`).
2. `ScopedSubagentRunner` — pembungkus graf: prompt beku, allowlist,
   skema JSON, parse/validasi, artefak SQLite. Executor-nya tetap (1).
3. Team Agent `runSingleSubAgent` — loop model/tool sendiri, tool aman 8.
4. `SubagentRunner` enum kosong di `PhaseAEngine.swift:72` — dead stub.

Verifikasi berlapis, tidak satu pintu:

- `AgentVerifierGate` (legacy): plan/todo, plain-text turn, koreksi.
- `DeterministicVerifier` lama (Blueprint) + `DeterministicVerifierEngine`
  (CoreV3) — dua verifier kontrak; legacy memilih berdasar `useV3Engine`.
- `SubagentReport106` (di ScopedSubagentRunner): generik/junk final,
  sintesis deterministik dari evidence, ekstraksi konten snapshot/berita.
- Parse skema ScopedSubagentRunner + artifact gate toolCount.
- Snapshot ronde149: `EvidenceVerifier` ketiga (lihat §10).
- **Klaim "verifier satu-satunya penentu SUCCEEDED" salah**: status sukses
  juga ditetapkan `runSpecialistSubagentDetailedInternal` (jsonOutcome
  SUCCEEDED), `ScopedSubagentRunner.parseResult`, `runTaskGraphV3`
  (record deltaE=1), jalur deterministik (return failed=false), team
  koordinator, dan legacy final — sebagian besar tanpa
  DeterministicVerifierEngine. Verifier kontrak hanya jalan di legacy
  loop dan Apex loopback.

Evidence dipotong berlapis (baseline): tool output cap 16.000 byte →
`toolOutputs106` prefix 6.000 (maks 8, FIFO buang) → `evidenceParts`
prefix 220/tool → evidence join prefix 1.200 → summary prefix 600 →
artefak dependensi 600/artefak, konteks 2.400 → laporan graf prefix
1.200 → ToolCallRecord result prefix 400. Angka/fakta di ekor output
hilang sebelum sintesis/verifikasi. Snapshot ronde149 menaikkan sebagian
(summary 1.200, evidence 4.000, artefak 1.500, konteks 6.000) tetapi
220/tool dan 600 summary internal executor masih ada.

## 9. Verifikasi titik yang diminta

### 9.1 ScopedSubagentRunner hard-deny — TERBUKTI LUMPUH (baseline)

Baseline `hardDeniedTools` memuat `browser_click, browser_type,
browser_fill_form, browser_select, browser_chat_turn, browser_submit,
browser_navigate, browser_open` (+ shell/js/http/app_control/subagent_run/
wallet/connector/mcp/job/clipboard_read/create-edit skill-js, dll) dan
`isHardDenied` juga menolak substring (`key.contains($0)`).
`scopedTools:100` = irisan `profile.allowedTools` − hard-deny, maks 6.
Hasil efektif baseline per profil:

| Profil | allowedTools | Efektif di graf baseline |
|---|---|---|
| coder | file_read, file_write, shell_exec, js_eval, calculator | file_read, file_write, calculator |
| researcher | web_search, web_fetch, browser_navigate, browser_read_dom, get_datetime | web_search, web_fetch, browser_read_dom, get_datetime |
| **browser** | browser_navigate, browser_snapshot, browser_click, browser_type, browser_wait, browser_chat_turn | **browser_snapshot, browser_wait saja** |
| data | calculator, js_eval, file_read, file_write | calculator, file_read, file_write |
| security | app_knowledge, app_control, device_info, file_list, file_read | app_knowledge, device_info, file_list, file_read |
| writer | memory, web_search, web_fetch, get_datetime | utuh 4 |
| benchmark | benchmark_apex12, benchmark_core6, file_read | utuh 3 |

Browser Agent di graf tidak bisa navigasi/klik/ketik — hanya mengamati
halaman yang sudah terbuka. Inkonsistensi baseline: jalur `subagent_run`
langsung (tanpa override) hanya membuang `app_control`, jadi browser
langsung **bisa** navigate/click/type/chat_turn; kemampuan tergantung
pintu masuk, bukan profil. Snapshot ronde149: hard-deny browser dicabut,
`isDenied(profileID:tool:)` + `CapabilityPolicy` (browser/researcher
allowWithApproval, profil lain deny aksi browser); jalur langsung kini
juga memakai `isDenied`. Belum compile/device.

### 9.2 AppStore — god-object terverifikasi

8.281→8.367 baris, ±163 fungsi, memiliki 15 layanan, state UI+agent+
privacy+approval+watchdog+terminal+backup-restore+PC+MCP+voice.
`agentLoop` ±1.163 baris tiga generasi; `runSpecialist…Internal` ±479.
Semua subsystem bertemu di sini; perubahan kecil berisiko regresi silang
(bukti historis: taint memblokir HN ronde114b, final membuang evidence
ronde143). Pemecahan belum terjadi; README mengakui utang ini (benar).

### 9.3 DynamicGraphOrchestrator — mesin ada, orkestrasi tidak dipakai

494 baris, `@MainActor`, validasi DAG/siklus, wave ready (prioritas,
governor paralel/WebView), record ΔE, freeze 3 siklus nol, propagate
blocked, heartbeat/tick stale 900 dtk, snapshot/restore, persist SQLite
serial. Pemanggil nyata hanya `AppStore.runTaskGraphV3:5050`:
`load` → loop `readyWave` → **serial** `for node in wave` → record/
recordFailed/recordBlockedAuth. Baseline: `spawnChild:161`, `addNode:186`,
`replan:350`, `startHeartbeat:393`, `snapshot:450`, `restore:452`,
`peekReadyWave`, `plannedWaves`, `kanban` **tidak dipanggil jalur utama**
(grep seluruh repo: hanya definisi). Node awal selalu dari AppStore
(1 node statis baseline), acceptance node tidak diisi dari args graf
(`runTaskGraphV3` map node tanpa acceptance/depth/parent — snapshot pun
masih mengabaikan `acceptance` di dict), ΔE diisi konstanta 1 / 0,5 / 0
oleh AppStore, bukan diukur dari bukti. "Graf dinamis tanpa caps"
adalah kemampuan mesin, bukan perilaku runtime baseline. Snapshot
ronde149: `addNode` dipakai untuk satu recovery node saat gagal terminal;
wave tetap serial; spawn/replan/heartbeat/snapshot tetap tak terpanggil.

### 9.4 IntentClassifier — keyword penentu jalur

618 baris: `classify:197` (benchmark > appControl > browser > research >
chat, negasi per klausa, pertanyaan analitis), `steeringDecision`,
`cleanFinalAnswer`, plus `BrowserReadIntent110:301`, `NewsIntent113:416`,
`BrowserGoal148:525` di file sama. Ini router kata kunci deterministik,
bukan penilaian tujuan: satu kata "cari/berita/harga/siapa" → research;
"browser/buka situs/gemini+diskusi/alias dikenal" → browser; sisanya
chat/legacy. Classifier kedua `AgentIntentClassifier`
(AgentIntelligenceEngine:6) menilai domain/aksi hanya di legacy.
Snapshot ronde149 menambah `CognitiveCore.assess` tetapi routing cabang
tetap ditentukan IntentClassifier + deterministik URL/berita (assess
hanya memasok node/kriteria/log; strategi directChat/multiStep tidak
mengubah pintu masuk).

### 9.5 DeterministicVerifierEngine — pola, bukan kebenaran

395 baris, `verify:33`/`verifyDetailed:48`: membungkus verifier lama +
bukti positif terikat (trace+output substantif+jawaban), duplikat kirim
(marker `submitted_verified: true`), jumlah kiriman regex, secret regex,
URL final harus ada di output tool, kutipan ≥24 char harus substring
sumber, error tool terbuka (identitas tool dari teks), placeholder,
dump marker, pause marker. Kuat untuk anti-karang URL/kutipan/secret;
buta terhadap: klaim faktual tanpa URL/kutipan, angka salah, jawaban
tidak menjawab tujuan, kriteria semantik (criteria hanya diteruskan ke
kontrak). Dipanggil hanya legacy loop (`AppStore.swift` ±3310) +
Apex loopback; **tidak** menggerbangi graf/subagen/deterministik/team.
Komentar file "SATU-SATUNYA jalur V3 yang boleh menetapkan SUCCEEDED"
tidak benar di runtime (lihat §8).

### 9.6 MemoryPromptEngine — terputus dari jalur utama

Lihat §6. `build/recall/learn` tanpa pemanggil AppStore; `remember`
hanya dari SkillForge (yang juga terputus). FTS5/playbook tidak masuk
prompt mana pun baseline. Label UI "5 lapis · FTS5 · playbook" adalah
summary statis, bukan bukti wiring.

### 9.7 runSpecialistSubagentDetailedInternal — executor nyata, konteks miskin

`AppStore.swift:4287`, ±479 baris. Alur: resolve profil, benchmark
deterministik khusus, PrivacyGate rute, `offeredTools` (override graf ∩
profil − deny; baseline tanpa override hanya −app_control), workerSettings
disabledTools = komplemen offered, soul = profil + daftar tool, pesan
awal **hanya task** (baseline: tanpa tujuan induk, riwayat, memory,
skill, hasil sebelumnya di luar prompt beku graf), loop maks
`profile.maxSteps` (3-8), deadline 60/75/90 dtk, stream retry transien
3×, tool maks 3/langkah, approval mutasi/browser/taint, eksekusi via
`executeSingleToolDirect`, evidence 220 char/tool, sintesis laporan
model maks 2× (tool mati, evidence bersih) lalu deterministik, unwrap
JSON ronde147, artifact gate (SUCCEEDED wajib trace kecuali writer),
jsonOutcome summary 600/evidence 1.200. Ini mesin kerja subagen
sesungguhnya; ScopedSubagentRunner hanya membungkusnya untuk graf.
Kelemahan: konteks awal miskin, evidence terpotong, status SUCCEEDED
ditetapkan di sini tanpa verifier kontrak, deadline keras memotong
tugas browser kompleks, langkah terakhir dengan tool pending tidak
dieksekusi (sintesis dari bukti seadanya).

## 10. Snapshot ronde149 in-flight (diaudit apa adanya, belum terbukti)

Yang sudah terhubung di snapshot: `CognitiveCore.assess` di agentLoop
(log + node graf + kriteria), `CapabilityPolicy` di ScopedSubagentRunner
+ executor, `ContextPackageBuilder` di runSpecialist…Internal,
`addNode` recovery sekali, `EvidenceVerifier` log di akhir graf,
`AdaptiveModelRouter` di FreeModelRouter. Cacat wiring yang terlihat:

1. Routing tetap IntentClassifier/deterministik; assess keyword-sinyal
   (multi-langkah/panjang/browser/riset/kode) dengan rencana maks
   2 node (gather→verify) — bukan dekomposisi umum. Kompleksitas ≥4
   butuh kombinasi sinyal sempit; tugas kompleks `.chat` tetap legacy.
2. `acceptance` di dict node dibuang `runTaskGraphV3` map (node tanpa
   acceptance); kriteria hanya masuk EvidenceVerifier akhir.
3. Wave tetap serial `for node in wave` — klaim blueprint "wave paralel
   TaskGroup" **belum ada di kode snapshot**.
4. `EvidenceVerifier` hanya log; `failed || !passed && toolRecords.isEmpty`
   berarti final angka tanpa evidence tetap sukses bila ada tool tercatat.
5. Context package: `priorResults: []` selalu; goal = pesan user terakhir
   chat induk (bisa bukan tujuan graf); memory/skill diseleksi token-
   overlap dari seluruh daftar; riwayat 12 pesan terakhir.
6. Adaptive router: reasoning/coding/context konstanta netral (0,5/0,5/64),
   taskKind hanya vision/research/chat (coding tidak pernah dipilih dari
   router gratis), sort adaptif menimpa urutan privacy/vision yang
   diklaim "tetap menang" (hanya pinned + cooldown yang benar-benar
   menang), latency default 3000 untuk kandidat belum terukur.
7. `CapabilityPolicy.allowWithApproval` tidak menambah approval khusus;
   mengandalkan approval mutasi existing. Coder tetap tanpa shell/js.
8. `CognitiveBenchmark` (12 area) dan `ToolRegistryValidator` tidak
   dipanggil jalur utama; benchmark area 4 "parallel" hanya cek
   `plan.count >= 1` — bukan bukti paralel. Benchmark deterministik
   meniru logika sendiri, bukan device/model asli.
9. README belum diperbarui untuk ronde149 saat snapshot (melanggar aturan
   README wajib bila perubahan ini dianggap selesai).

## 11. Aktif / terputus / duplikat / dead

| Status | Komponen | Bukti |
|---|---|---|
| Aktif inti | AppStore pipeline, legacy loop, executor tool, LocalTools 57, BrowserSession/DOM, LLMClient, FreeModelRouter, PersistenceStore, PrivacyGate, sentinel/taint/approval, watchdog | pemanggil jalur utama |
| Aktif sempit | Graf V3 1-2 node, ScopedSubagentRunner, deterministik URL/berita, grounding 148, team 3 peran, task_graph lama, automation/headless, MCP server/client, PC remote, backup Drive, Remote Test, voice | cabang khusus; sebagian belum device |
| Terputus | MemoryPromptEngine build/recall/learn, SkillForgeEngine forge, BrowserBackendEngine snapshot/hit-test/auth, DynamicGraph spawn/replan/heartbeat/snapshot (baseline; addNode snapshot), CognitiveBenchmark, ToolRegistryValidator | grep pemanggil = definisi/label saja |
| Duplikat | 2 classifier intent (+assess), 2-3 verifier (+EvidenceVerifier), 3 sistem subagen (+stub), 2 task graph, 2 definisi memory 5-lapis, 2 knowledge base stub, procedural skill vs SkillForge | §4-§8 |
| Dead/stub | 8 view 1-baris terkecuali project.yml (ModelSelectorSheet, ThemeSettingsView, SkillsAndJSToolsViews, MCPServerSettingsView, AutomationSettingsView, TerminalTabView, PCTabView, VMTabView), AppKnowledgeBase/BaysKnowledgeBase 3 baris, SubagentRunner kosong, BenchmarkScoreboardView/MemorySettingsView/SkillsSettingsView/VoiceSettingsView/AppLogger/V3ApprovalQueueHost tanpa referensi | project.yml excludes; grep referensi = 1 |
| Belum terbukti | ronde144-149 compile/device, Apex device, diskusi situs lain, voice/avatar E2E, backup/restore E2E, MCP eksternal, PC daemon di PC Bayu, background/Dynamic Island, paritas Muse+Hermes | README status + audit ini tidak compile/device |

## 12. Klaim README vs kode

| Klaim README | Putusan audit |
|---|---|
| 101 file Swift ±80 ribu baris; AppStore god-object | Benar baseline (101/81.160); snapshot 102/81.718 |
| Nol dependensi, bundle com.bays.ai, iOS 17+, Swift 5.9 | Benar (`project.yml`) |
| CoreV3 12 modul masing-masing ≤±450 baris | **Salah**: 13 file baseline (14 snapshot); Scoped 1.196, Intent 618, BrowserBackend 562, Apex 546, SkillForge 538, MemoryPrompt 514, WorkContract 499, DynamicGraph 494, SQLite 489 |
| Planner–executor–verifier; tugas kompleks dipecah DAG kriteria per node | **Berlebihan baseline**: graf 1 node statis, acceptance kosong, wave serial, verifier tidak menggerbangi graf |
| Verifier satu-satunya penentu SUCCEEDED | **Salah** (§8, §9.5) |
| Subagent allowlist 4-6 tool; profil + system_evaluator | **Salah**: efektif browser 2, coder/data 3 baseline; profil benchmark id-nya `benchmark`, bukan `system_evaluator` |
| Memori 5 lapis + playbook prosedural | **Campur**: kategori memory aktif; L0-L4/FTS5/playbook terputus (§6) |
| Skill katalog 40, plugin 16 | Benar (hitung kode) |
| Router gratis Kilo→OVH→LLM7→Pollinations | **Pollinations tidak ada**; default 9 kandidat Kilo/OVH/LLM7 |
| Browser analitis, safe-open, snapshot ref, Ambil Alih | Kode ada & sebagian terbukti device; kelanjutan aksi graf baseline lumpuh |
| HN 5 topik 2,6-3,1 dtk, hitungan 416, browser tidak FC | Konsisten memori proyek; audit ini tidak menguji device ulang |
| Berita web3 final evidence ronde147, grounding ronde148 | Kode ada; **belum compile/device** (README sendiri menyatakan) |
| Skor kecerdasan 4/10 ronde148 | Penilaian riset, bukan ukuran kode; audit ini mendukung arahnya (lumpuh/terputus/duplikat) tanpa mengesahkan angka |
| Backup mirror Drive, Remote Test MQTT, MCP, PC daemon | Kode besar & terhubung UI; E2E device/PC belum terbukti (README jujur) |
| Emulator 1185/1185, wiring 22/22, Apex simulasi 12/12 | Di luar folder app; bukan bukti Swift/device — README menyatakan ini, benar |
| Setiap perubahan wajib update README | Ronde149 snapshot belum update README — belum selesai menurut aturan sendiri |

## 13. Belum terbukti oleh audit ini

Audit ini statis (baca source + grep + hitung). Tidak compile, tidak
menjalankan Swift/emulator/model, tidak device, tidak push/IPA.
Perilaku runtime WKWebView, provider gratis, approval UI, background,
backup, MCP, PC daemon, dan ronde149 hanya bisa dibuktikan compile CI +
validasi model asli + device. Angka referensi grep bisa melewatkan
refleksi/string dinamis; "terputus" berarti tidak ada pemanggil statis
yang ditemukan, bukan bukti mutlak tidak pernah jalan.
