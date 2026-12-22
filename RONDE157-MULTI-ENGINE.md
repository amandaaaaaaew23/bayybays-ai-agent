# RONDE157 Multi-Engine Native iOS (22 Des 2026)

## Mandat
Satu ekosistem iOS aktif, bukan placeholder: Native Swift Core otak/kendali;
DeepSeek Harness komponen terintegrasi jalur eksekusi dipilih core; Hermes
Mobile runtime/tools/skills/task; Muse koordinasi delegasi/komunikasi/
evaluasi/orkestrasi tanpa mengambil otoritas. Routing independen/kombinasi,
gagal satu engine tidak melumpuhkan yang lain, tanpa VM/PC.

## Kejujuran upstream (wajib dibaca)
- DeepSeek Harness, Hermes Agent, dan Muse upstream **tidak terpasang** di
  iPhone. Kode pihak ketiga **tidak dijalankan**.
- `Harness157`, `HermesMobile157`, `MuseCoordination157` adalah adapter
  **native Swift pola upstream** yang membungkus komponen bays.Ai nyata:
  - Harness157 (pola DeepSeek): tool pipeline — validasi registry/capability
    sebelum dispatch, batch parallelSafe konkuren vs resource eksklusif
    serial (`WavePlanner151`/`ParallelScheduler153`), session log teredaksi
    ke UnifiedSync domain `harness-session`.
  - HermesMobile157 (pola Hermes): skill katalog 40 entri + skill aktif
    (`SkillForgeEngine.relevantSkills151`), recall memori satu logical
    memory berprivasi (`recallMemory154`), pencatatan task lifecycle.
  - MuseCoordination157 (pola Muse): paket delegasi per node
    (`ContextPackageBuilder`), evaluasi hasil (`EvidenceVerifier`),
    orkestrasi rencana CognitiveCore. Keputusan akhir tetap Native Core.
  - NativeCore157: `CognitiveCore.assess`, `EvidenceVerifier`,
    `NativeExecutionRuntime152` status/checkpoint, health semua engine.
- Remote upstream (integration HTTP) tetap **belum terpasang**: butuh
  server/PC, `ADAPTER_UNAVAILABLE` jujur + fallback native. Bukan prasyarat.
- Secret hanya native: paket berlabel secret / berisi pola kredensial mentah
  tidak pernah dirouting ke engine pola/remote.

## Audit temuan yang diperbaiki
1. Adapter Hermes/DeepSeek/Remote typealias sama, `execute` selalu
   `ADAPTER_UNAVAILABLE`, `executionReady` tidak pernah true.
   -> Typealias Hermes/DeepSeek dihapus; capability hermes/deepseek kini
   `executionReady` jujur dari toggle+circuit engine157 native.
   `ADAPTER_UNAVAILABLE` tersisa hanya remote upstream.
2. `decision152` di agentLoop hanya log.
   -> Keputusan core menentukan dispatch+label: rantai `EngineRouter157`
   per tugas, enrichment Hermes (recall digabung ke recalled151) untuk rute
   graf/berita/browser/tim, orkestrasi Muse masuk playbook graf multi/tim,
   pipeline Harness mengeksekusi web_search fallback berita, evaluasi Muse
   per node sintesis graf, label terminal `Engine157 dispatch: ...`.
3. Integration HTTP dead-code butuh PC.
   -> `integration_task` adapter native|hermes|deepseek|muse mengeksekusi
   engine157 di iPhone; remote tetap jalur upstream opsional jujur.

## Kontrak + router + health
- `EnginePacket157`: id, taskKind, goal, criteria, context (teredaksi+
  terpotong), privacy, nodeID, profile, allowedTools, toolCalls,
  requestedCount, requestedEngine, operation.
- `EngineResult157`: engine, status
  succeeded|failed|authRequired|clarification|unavailable, text, evidence,
  toolNames, fellBackFrom, durationMs. Auth/klarifikasi terminal jujur:
  fallback tidak menutupinya jadi sukses palsu.
- Routing per tugas/node: memory/skill/task -> Hermes->Native;
  toolPipeline/coding/browser/research -> Harness->Native;
  delegation/evaluation/orchestration -> Muse->Harness->Native;
  chat -> Native; secret -> Native saja. Permintaan eksplisit dihormati
  selama sehat, tidak mengalahkan aturan secret.
- Health/circuit per engine persisten UserDefaults: sukses/gagal/
  beruntun/error terakhir; circuit terbuka sesudah 3 gagal beruntun
  selama 60 detik lalu half-open. Toggle per engine
  (`bays_engine157_harness_enabled`, `..._hermes_enabled`,
  `..._muse_enabled`, default aktif) via tool
  `integration_task operation=toggle enabled=...`; NativeCore tidak bisa
  dimatikan. Health dibaca `operation=health|status`. Tanpa UI besar.

## Defect acceptance156 -> fix akar wiring deterministik
1. **Memori dummy tersimpan, recall chat baru kosong.** Akar: chat default
   Secret -> memori berlabel secret -> recall ke gateway gratis diblokir
   total (benar privasi) dan tidak ada jalur recall lokal.
   Fix `MemoryRecall157`: intent recall eksplisit (≤14 token, bukan perintah
   simpan) dijawab deterministik lokal dari `memoriesV3` ke pemiliknya di
   chat itu, tanpa panggilan model/egress; isi berpola kredensial mentah
   dilewati, sisanya diredaksi.
2. **Prompt sederhana ibu kota Jepang + batasan hewan gagal jawaban
   berbukti.** Akar: gate junk generik menolak jawaban pendek sah
   ("Tokyo."/"Anjing." <24 char tanpa digit) walau tidak ada tool/evidence
   dituntut. Fix `FinalGate157`: chat langsung tanpa tool/aksi menerima
   jawaban pendek non-generik; jalur ber-evidence tetap ketat
   `isJunkFinal114`; "Selesai." tetap ditolak di semua jalur.
3. **Ambigu "Perbaiki itu" melenceng berita lama 6 tool 64,8 dtk.**
   Fix `Ambiguity157`: prompt pendek verba aksi+deiktik, sisa isi ≤1 token,
   tanpa pesan substantif sebelumnya di chat ini -> klarifikasi
   deterministik sebelum tool/model, 0 tool. Ada referen di chat yang sama
   atau objek konkret -> jalan normal.
4. **Berita Web3 hanya kandidat bukan 3, web_search ok=false.**
   Fix `NewsCount157`: jumlah eksplisit syarat verifier graf+agentLoop;
   kurang item -> fallback deterministik akumulasi item nyata lintas query
   (judul+sumber+URL `searchResultLines114`) lewat pipeline Harness157
   sampai cukup; compose parsial berlabel + gagal jujur bila kurang;
   ok tool berbasis bukti (HTTP error yang memuat hasil terbaca bukan
   kegagalan, tanpa item = error apa adanya).
5. **GitHub Sign in AUTH_REQUIRED aman belum selesai.**
   Fix `AuthGate157`: halaman Sign in terverifikasi DOM / node
   BLOCKED_AUTH / final legacy AUTH_* dari tool browser -> final jujur
   "Belum selesai ... AUTH_REQUIRED ... Ambil Alih ... Serahkan, aku
   lanjutkan dari titik ini", status gagal (bukan ok palsu), halaman tetap
   terbuka untuk resume sesudah login.

## Bukti uji (VM, bukan device)
- Emulator: **1275/1275 PASS** (16 tes ronde157 baru; 3 tes lama
  ronde114b/152 diselaraskan ke perilaku engine157). Baseline sebelum
  ronde157: 1259/1259.
- full_audit wiring: **22/22 PASS**, 105 file Swift.
- Model gratis asli VM (Kilo `nvidia/nemotron-3.5-super-vl:free`, bukan
  device, bukan E2E app):
  - Ibu kota Jepang: "Tokio." 2,4 dtk — diterima FinalGate157 sebagai
    jawaban pendek sah (sebelumnya junk <24 char).
  - Hewan berbatasan (jangan sebut kucing, satu kata): "Anjing" 16,8 dtk,
    lulus batasan + gate.
  - Sintesis berita Web3 dari evidence: percobaan token kecil terpotong
    1 item (verifier jumlah menolak, benar); max_tokens cukup -> 3/3 item
    bernomor bersumber CoinDesk/The Block/Decrypt 15,3 dtk, lulus
    verifier jumlah.
  - Ambigu "Perbaiki itu": klarifikasi deterministik mirror emulator,
    0 tool (tidak memakai model).
- **Belum terbukti:** compile Swift ronde157 (VM tanpa swiftc; ronde ini
  dilarang compile/IPA/push), perilaku di iPhone fisik (recall lokal chat
  baru, klarifikasi ambigu, berita 3 item dari web_search Google device,
  GitHub Sign in + resume sesudah login, toggle/health engine, circuit
  breaker), upstream apa pun (tidak terpasang).

## File berubah
- Baru: `MandyAgent/Services/MultiEngine157.swift` (kontrak, health/circuit,
  router, 4 engine, helper defect deterministik), dokumen ini.
- `MandyAgent/Services/AppStore.swift` (dispatch/enrichment agentLoop,
  intercept ambigu+recall, syarat jumlah berita, fallback berita pipeline
  Harness, evaluasi node Muse, auth graf/browser/legacy, gate final
  konteks, `runEngine157`, integration_task engine157+toggle/health).
- `MandyAgent/Services/NativeRuntime152.swift` (typealias dihapus,
  capability executionReady engine157, policy native-only boleh engine
  pola native, remote tetap unavailable).
- `MandyAgent/Tools/LocalTools.swift` (spec integration_task engine157).
- `emulator/bays_emulator.py` (16 tes ronde157 + 3 penyelarasan),
  `README.md` (seksi ronde157).
- Manifest path: `/tmp/ronde157-paths.bin`.
