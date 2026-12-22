# Agent Benchmark — ronde149 Cognitive Reset (22 Des 2026)

Ukur selesai pekerjaan, bukan kualitas teks. Dua lapis:
1. `CognitiveBenchmark.run()` di `MandyAgent/CoreV3/CognitiveCore.swift`:
   12 area directive, deterministik, tanpa jaringan.
2. Emulator `~/workspace/mandy-agent-ios/emulator/bays_emulator.py`:
   mirror logika + wiring Swift; full_audit wiring 22 area.

## Hasil ronde149 (VM, bukan device)
- Emulator: **1195/1195 PASS** (termasuk 10 tes ronde149 baru).
- full_audit: **22/22 PASS**, 102 file Swift.
- Apex12 simulasi: 12/12 (loopback, bukan bukti agent live).

## 12 area
| # | Area | Bukti | Status |
|---|---|---|---|
| 1 | Instruksi kompleks | assess kompleksitas≥3 prompt multi-langkah | PASS deterministik |
| 2 | Planning multi-step | rencana gather→verify dependensi | PASS |
| 3 | Dynamic decomposition | recoveryNode profil beda + addNode graf | PASS wiring |
| 4 | Parallel subagent | wave orchestrator node independen; eksekusi wave masih sekuensial di AppStore | SEBAGIAN — jujur belum paralel eksekusi |
| 5 | Context inheritance | context package tujuan+riwayat relevan, tak relevan dibuang | PASS |
| 6 | Memory retrieval | memory relevan masuk paket subagen | PASS |
| 7 | Tool selection | ToolRegistryValidator tolak tool tak dikenal/argumen rusak | PASS |
| 8 | Browser interaction | CapabilityPolicy navigate/click sah berapproval, wallet ditolak | PASS policy; device belum |
| 9 | Error recovery | recovery beda strategi, bukan prompt sama | PASS |
| 10 | Self-correction | verifier angka tanpa evidence ditolak | PASS |
| 11 | Evidence verification | final angka = evidence lulus | PASS |
| 12 | Completion/model routing | router coding pilih profil terkuat teruji | PASS |

## Belum terbukti (wajib sebelum IPA)
- Compile Swift ronde149 (tidak ada swiftc di VM; CI belum diizinkan Bayu).
- Device: berita web3, buka GitHub token, HN, hitungan, tugas kompleks
  multi-node, recovery nyata, browser click/type subagen.
- Model gratis asli: sintesis multi-node + verifier di jalur baru.
Acceptance IPA belum terpenuhi; minta izin Bayu untuk compile-check dulu.

## Ronde150 Unified Cognitive Runtime (22 Des 2026)
- Unit/integration (emulator mirror+wiring): 1203/1203 PASS, full_audit 22/22, Apex12 simulasi 12/12. Bukan device.
- E2E model gratis asli VM (Kilo Nemotron 3.5 VL, bukan device): sintesis evidence web3 lulus 4,9 dtk (8,21% + sumber utuh), hitungan 416 lulus 2,1 dtk, perintah GitHub memanggil browser_navigate 14,2 dtk.
- AgentBenchmark150: 8 tugas E2E terdefinisi (riset, browsing, GitHub tanpa URL, memory, context, parallel, recovery, verifikasi). Skor hanya dari hasil eksekusi nyata; device belum diuji ronde150, jadi belum ada skor device.
- Wave paralel: node non-browser maks 3 konkuren, browser serial. Belum terbukti device/compile.

## Benchmark151 (22 Des 2026)
- Definisi: `AgentBenchmark151` 12 tugas directive (kompleks, planning, dekomposisi, paralel, konteks, memory, tool, browser, recovery, koreksi, evidence, routing), lapis unit/integration/runtimeModel/e2e/device. Skor hanya eksekusi nyata per lapis; belum diuji ≠ lulus.
- Unit/integration (emulator mirror predikat asli + wiring): 1215/1215 PASS, full_audit 22/22. Bukan device.
- Runtime model asli VM (Kilo Nemotron 3.5 VL free, bukan device/E2E app): web3 sintesis 8,8 dtk lulus, HN 5/5 judul 15,2 dtk (retry sesudah 429), hitungan 416 2,9 dtk, GitHub `browser_navigate` ke halaman token 14,7 dtk, riset ganda paralel wall 8,3 dtk + gabung 7,0 dtk lulus angka/sumber.
- E2E app/device: belum diuji ronde151 (tidak compile/IPA atas perintah ronde ini). Skor device = belum ada.
