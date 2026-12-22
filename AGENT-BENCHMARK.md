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
