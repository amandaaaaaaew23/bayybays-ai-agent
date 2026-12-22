# Bays Cognitive Architecture — Blueprint Reset (22 Des 2026)

Sumber aturan: `~/workspace/mandy-agent-ios/DIRECTIVE-COGNITIVE-RESET.md`.
Dokumen ini blueprint sebelum implementasi ronde149; status akhir di
`MIGRATION-REPORT.md` dan README. Klaim hanya yang terhubung jalur utama.

## Masalah terverifikasi source (ringkas, detail ARCHITECTURE-AUDIT.md)
1. `ScopedSubagentRunner.hardDeniedTools` melarang browser_navigate/click/
   type/fill/select/chat_turn untuk semua profil → Browser Agent lumpuh,
   padahal `SpecialistProfile.browser.allowedTools` memuatnya.
2. `AppStore.agentLoop` (8.281 baris file) = tiga generasi: deterministik
   URL/berita, graf V3 1 node statis untuk browser/research, legacy loop
   untuk chat. `DynamicGraphOrchestrator.addNode/replan/spawnChild` tidak
   dipanggil jalur utama; gelombang dieksekusi sekuensial.
3. `runSpecialistSubagentDetailedInternal`: subagen hanya menerima task
   (prompt beku graf), tanpa tujuan induk, riwayat relevan, memory, skill,
   hasil sebelumnya di luar artefak dependensi terpotong 600/2.400 char.
4. `MemoryPromptEngine.recall` tidak dipanggil AppStore; memory legacy
   disuntik utuh ke system prompt chat, tidak ke subagen.
5. `IntentClassifier` keyword = penentu jalur; `DeterministicVerifierEngine`
   pola/substring; evidence dipotong berlapis (600 summary/1.200 evidence).
6. `FreeModelRouter.orderedCandidates`: urutan statis tool/vision/privacy/
   pinned/cooldown; latency tercatat tapi tidak dipakai memilih; tidak ada
   skor kemampuan per jenis tugas.

## Arsitektur target (satu runtime utama)
```
USER → CognitiveCore.assess (tujuan, kompleksitas, strategi, kriteria,
       rencana node, info hilang) → AppStore.agentLoop (adapter UI/state)
     → DynamicGraphOrchestrator (wave paralel, addNode replan saat gagal)
     → ScopedSubagentRunner (context package + CapabilityPolicy)
     → runSpecialistSubagentDetailedInternal (executor model/tool, approval)
     → EvidenceVerifier (kriteria+evidence+angka) → final / replan / gagal jujur
     → Memory (recall relevan masuk context package; hasil tercatat)
```
Legacy loop tetap untuk chat/tool umum (sudah terbukti), tetapi menerima
assessment CognitiveCore yang sama (log terminal + kriteria) — bukan otak
kedua. Blueprint/PhaseA = profil spesialis + sentinel yang dipakai runtime
utama. CoreV3 = orchestrator/runner/verifier yang dipakai runtime utama.

## Modul baru: MandyAgent/CoreV3/CognitiveCore.swift (Foundation murni)
- `CognitiveCore.assess`: kompleksitas dari struktur tugas (multi-langkah,
  dependensi, browser, riset, kode, negasi), bukan keyword tunggal;
  strategi direct/graph/browser/research; rencana node + kriteria.
- `ContextPackageBuilder`: seleksi relevansi token-overlap dari riwayat,
  memory, skill, hasil sebelumnya; budget terukur; label fakta/data.
- `CapabilityPolicy`: allow / allowWithApproval / deny per profil+tool.
  Browser navigate/click/type/fill/select/chat_turn = allowWithApproval
  untuk profil browser/researcher (approval mutasi existing tetap jalan);
  wallet/payment/app_control/subagent_run/shell/pc/js/http/connector/mcp/
  file_delete/job = deny subagen. Security tidak dihapus.
- `AdaptiveModelRouter`: skor kemampuan (reasoning/coding/tool/context/
  vision/latency/cost/reliability/structured) per jenis tugas; dipakai
  FreeModelRouter.orderedCandidates sebagai pengurutan dasar (pinned,
  privacy, cooldown tetap menang).
- `EvidenceVerifier`: cakupan kriteria, evidence non-kosong, angka final
  harus ada di evidence, tool sukses tercatat; verdict + isu spesifik.
- `ToolRegistryValidator`: nama dikenal + argumen JSON objek valid.
- `CognitiveBenchmark`: 12 area directive, deterministik, ukur selesai.

## Dipertahankan / diubah / digabung / dihapus
- Dipertahankan: approval mutasi, sentinel/taint, restore fence, watchdog,
  safe-open browser, grounding ronde148, final-evidence ronde147, HN/calc.
- Diubah: hard-deny browser → capability policy; graf sekuensial → wave
  paralel (TaskGroup, node browser tetap dibatasi governor); node gagal →
  addNode recovery beda strategi sekali (replan nyata); subagen menerima
  context package; evidence cap naik (summary 1.200, evidence 4.000,
  artefak 1.500, konteks 6.000); router memakai skor adaptif.
- Digabung: assessment satu pintu di agentLoop untuk semua jalur.
- Dihapus: tidak ada penghapusan file ronde ini (dependensi belum pasti);
  dead code dicatat audit, pensiun bertahap di MIGRATION-REPORT.

## Acceptance criteria ronde149
1. Browser Agent offeredTools memuat navigate/click/type (tes wiring+policy).
2. Subagen menerima context package berisi tujuan induk+memory relevan+
   riwayat relevan (tes builder + wiring AppStore).
3. Graf: wave >1 node jalan paralel; node gagal memicu addNode recovery
   sekali, bukan retry prompt sama (tes emulator + wiring).
4. Verifier menolak final angka tanpa evidence; menerima final berbukti.
5. Router: tugas coding/tool memilih kandidat skor tertinggi; pinned/
   cooldown tetap menang (tes).
6. Benchmark 12 area lulus deterministik; emulator+full_audit hijau.
7. README + 5 deliverables sesuai implementasi; tanpa IPA/compile/push
   sebelum izin Bayu. Device belum terbukti dinyatakan jujur.

## Update ronde151 (22 Des 2026)
Arsitektur hibrida: PORT konsep DeepSeek Harness (tool pipeline/batch exclusive/DAG validator/repair) + ADAPT Hermes (registry parallelSafe/delegate packet/bounded memory/skill lifecycle), implementasi Swift native satu dispatcher `RuntimeRoute151`, registry capability satu tabel, wave resource-based, verifier repair dari evidence SUCCEEDED, memory build/playbook ter-wire, SkillForge lifecycle outcome, router outcome persisten per taskKind. REJECT Node/Python/plugin dinamis/daemon/subprocess. Status uji: emulator 1215/1215, full_audit 22/22, model gratis VM lulus sebagian; compile/device belum terbukti. Detail README ronde151 + MIGRATION-REPORT.
