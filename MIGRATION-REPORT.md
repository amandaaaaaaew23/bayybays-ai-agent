# Migration Report — ronde149 Cognitive Reset (22 Des 2026)

## Berubah
- Baru `MandyAgent/CoreV3/CognitiveCore.swift` (±470 baris): CognitiveCore
  assess/plan/recovery, ContextPackageBuilder, CapabilityPolicy,
  AdaptiveModelRouter, EvidenceVerifier, ToolRegistryValidator,
  CognitiveBenchmark 12 area.
- `AppStore.agentLoop`: assessment satu pintu semua jalur, log terminal
  CognitiveCore, graf berita/browser/riset memakai rencana kognitif
  (multi-step = gather→verify), kriteria diteruskan ke graf.
- `AppStore.runTaskGraphV3`: acceptance node dari rencana; node gagal
  terminal → `orchestrator.addNode` recovery beda profil/strategi sekali;
  recovery sukses membatalkan status gagal induk; final diperiksa
  EvidenceVerifier (isu tercatat terminal).
- `AppStore.runSpecialistSubagentDetailedInternal`: context package
  tujuan induk+riwayat relevan+memory relevan+skill aktif relevan masuk
  soul subagen; offeredTools disaring CapabilityPolicy per profil.
- `ScopedSubagentRunner`: hard-deny browser dicabut, diganti capability
  policy (browser/researcher navigate/click/type/fill/select/chat_turn
  sah berapproval; wallet/payment/app_control/shell/pc/js/http/connector/
  mcp/file_delete/job tetap deny subagen). Cap evidence 1.200→4.000,
  summary 600→1.200, artefak 600→1.500, konteks 2.400→6.000.
- `FreeModelRouter.orderedCandidates`: pengurutan adaptif kemampuan
  teruji (tool/vision/latency tercatat/kegagalan); pinned/privacy/
  cooldown tetap menang.
- Emulator: +10 tes ronde149, 2 tes lama diselaraskan (CappedJSON,
  isDenied per profil). Total 1195/1195, full_audit 22/22, Apex12 12/12.

## Dipensiunkan / belum
- Tidak ada file dihapus ronde ini: dependensi legacy/Blueprint/CoreV3
  belum pasti aman dihapus; ketiganya kini dipakai runtime utama
  (legacy=chat/tool umum, PhaseA=profil/sentinel, CoreV3=graf/runner).
- Dead code terputus dicatat ARCHITECTURE-AUDIT.md, pensiun bertahap
  sesudah compile+device membuktikan jalur baru.

## Kompatibilitas
- Native Swift/Foundation, tanpa dependensi baru, project.yml glob
  MandyAgent memuat file baru otomatis.
- Approval mutasi browser, sentinel/taint, restore fence, watchdog,
  safe-open, grounding ronde148, final-evidence ronde147 utuh.
- HN deterministik dan hitungan tidak diubah jalurnya.

## Belum terbukti / risiko
- Compile Swift ronde149 belum (VM tanpa swiftc, CI menunggu izin Bayu).
- Device belum: semua jalur baru. Wave graf eksekusi masih sekuensial
  (paralelisme wave belum diimplementasikan di executor).
- Node verify writer menambah satu panggilan model pada tugas kompleks;
  gagal verify tidak menggagalkan final berbukti kecuali tanpa tool.

## Review independen + fix fatal (ronde149b)
Review terpisah menemukan 3 fatal + overclaim; diperbaiki:
1. Privasi context package: memory kini hanya lewat gate
   MemoryManager.assemblePromptBlock + toggle user, paket diredaksi
   PhysicalAndSecurityGovernor, riwayat tanpa pesan tool.
2. Router: Dictionary uniquingKeysWith (crash id duplikat), partisi
   privacy ZDR/vision/tool kunci primer, skor adaptif di dalam partisi.
3. Recovery multi-step: DynamicGraphOrchestrator.reviveDependents149
   menghidupkan verify FROZEN, dependensi diganti node recovery.
4. Acceptance node diteruskan ke V3Node; verifier menggagalkan final
   tak berbukti; final = laporan verify/recovery sukses saja.
5. CapabilityPolicy nama tool asli berbahaya ditolak
   (connector_request/gmail_pc/pc_file/open_url/task_graph/dll);
   profil browser/researcher diperluas fill/select/scroll/find/tabs/
   click/type, maxTools 12.
6. Cap executor evidence 220→1.000/tool, total 1.200→4.000,
   laporan node 1.200→2.400. Benchmark terpanggil jalur utama,
   skor assess riset multi-langkah diperbaiki, rencana 3 node
   gather+crosscheck→verify, priorResults artefak dependensi.
Emulator tetap 1195/1195, full_audit 22/22. Compile/device belum.

## Ronde150 (22 Des 2026)
- MemoryPromptEngine.recall() masuk jalur utama agentLoop + subagen + legacy prompt, privacy gating secret/toggle/secret-mentah.
- Acceptance CognitiveCore diteruskan ke V3Node graf utama, prompt subagen, dan gerbang keberhasilan node (verifyNodeAcceptance).
- Wave paralel nyata WavePlanner150+withTaskGroup; browser serial; pencatatan orchestrator serial.
- EvidenceVerifier: klaim final per baris tanpa dukungan evidence ditolak; status tugas gagal bila verifier gagal.
- UnifiedRuntime150 satu pintu rute; deterministik URL/berita = adapter grounding, legacy = direct executor. Tiga generasi belum dihapus, penyatuan bertahap.
- Router: reasoning/coding/context BELUM TERUKUR, netral; terukur hanya tool/vision/latency/kegagalan aktual.
- Summary subagen cap 1200. Compile/device ronde150 belum terbukti.

## Ronde151 (22 Des 2026)
- Dispatcher `RuntimeRoute151` satu keputusan + switch executor; benchmark keluar jalur chat.
- Researcher paralel resource-based: klausa independen → node tanpa browser_* konkuren; researcher tunggal browser penuh.
- EvidenceVerifier: evidence SUCCEEDED saja, repair satu putaran + deterministik, angka Indonesia, ≥1 baris tak didukung, acceptance overlap.
- Registry capability satu tabel 72 tool; deny turunan; validator dipanggil sebelum dispatch; unknown serial+approval.
- Memory dedupe hash, FAILED tak di-remember (learn playbook), double-FTS fix, build/playbook ter-wire, recalled parameter.
- SkillForge forgeAndActivate titik sukses legacy+graf, saveDraft gagal, ProceduralSkillBuilder dipensiunkan dari legacy, outcome deactivate 3 gagal, progressive disclosure.
- Router taskKind strategi/profil, latency probe/TTFT/total terpisah, outcome persisten per kandidat+taskKind, tool rate terukur/prior jujur.
- Benchmark151 12 tugas per lapis. Emulator 1215/1215, full_audit 22/22, model gratis VM lulus web3/HN/calc/GitHub/paralel. Compile/device belum; tanpa IPA/push ronde ini.
