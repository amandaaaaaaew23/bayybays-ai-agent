# RONDE158 Persistence, Privacy, Routing Honesty (22 Des 2026)

Multi-engine ronde157 dipertahankan utuh (NativeCore157 otak/kendali,
Harness157 pola DeepSeek, HermesMobile157 pola Hermes,
MuseCoordination157 pola Muse; upstream tidak terpasang, kode pihak
ketiga tidak dijalankan, tanpa VM/PC). Ronde158 menutup akar
ketidakjujuran status yang ditemukan audit ronde157. Tanpa push,
tanpa compile/IPA ronde ini (main yang melakukan).

## P0 — Tool memori mengklaim sukses tanpa persistence aktual

Akar:
- `handleMemory`/`handleMemoryV3` mengembalikan "tersimpan/terhapus"
  tanpa membaca `memoriesPersistDirty`/`settingsPersistDirty`;
  `didSet` save bisa gagal (fence/disk) dan perubahan hilang
  sesudah restart sambil tool mengklaim sukses.
- `didSet memoriesV3` menjalankan mirror UnifiedSync walau JSON
  memories gagal tertulis: sync mengklaim memori yang tidak ada
  di disk.
- Migrasi init yang save-nya gagal meninggalkan dirty=false palsu
  (didSet tidak jalan di init, hasil save migrasi dibuang).
- `MemoryRecall157.compose` mengabaikan sensitivitas: memori
  berlabel Secret bocor ke transkrip chat Public/Personal.

Fix:
- `memoryPersistVerdict158` (AppStore): snapshot sebelum operasi;
  sukses hanya bila domain yang berubah bersih di disk
  (`saved`, teks "terverifikasi tertulis ke disk"). Domain berubah
  tapi dirty = `failed`: rollback ke snapshot + laporan
  `MEMORY_NOT_PERSISTED158 ... BELUM tersimpan ... rollback`
  (termasuk jujur bila rollback pun belum tertulis dan state
  ditandai dirty untuk retry). No-op tidak dibebani dirty lama.
  Berlaku save/update/delete di `handleMemory` dan
  `handleMemoryV3` (7 titik return).
- Mirror UnifiedSync hanya bila `!memoriesPersistDirty`
  (didSet + backfill init). Retry `flushStateToDisk` yang akhirnya
  tertulis memirror batch penuh.
- Init: semua save migrasi (persona assign/rename, free default,
  memories V3, aksen, iterasi, sideload) mencatat
  `initSettingsDirty158`/`initMemoriesDirty158`; sesudah assignment
  dipasang ke `settingsPersistDirty`/`memoriesPersistDirty`
  (`pending` retry flush) + banner. Flag migrasi tetap hanya
  sesudah save terbukti.
- `MemoryRecall157.select/compose` menerima `chatPrivacy` dan
  memfilter `PrivacyRecallAuthorization156` sebelum memilih:
  Public hanya Public, Personal Public+Personal, Secret lokal
  (pemilik di chat Secret sendiri, tanpa egress) semua label.
  Regresi ZEBRA-158: memori Secret berisi ZEBRA-158 tidak muncul
  di compose Personal/Public, muncul di Secret. Kredensial mentah
  tetap dilewati semua privasi. Caller agentLoop meneruskan
  `initialChat.privacyLevel`.

## P1 — NativeCore execute generik berkedok assess

Akar: `NativeCore157` default operation (termasuk `execute`)
menjalankan `CognitiveCore.assess` dan mengembalikan `succeeded`,
menutupi fallback engine lain yang gagal.

Fix: `assess` eksplisit saja yang succeeded sebagai penilaian.
`execute/run/chat/task/""` = `unavailable`
(`NATIVECORE158_EXECUTE_UNAVAILABLE`, penilaian hanya evidence).
Operation tak dikenal = `failed`
(`NATIVECORE158_UNKNOWN_OPERATION`). Fallback gagal terlihat di
teks hasil router (`[fallback158: ...]`) bukan hanya metadata.
Audit engine lain sekelas: Harness tanpa tool call pada execute
generik = `unavailable` (`HARNESS158_NO_TOOLCALLS`; status/health/
plan eksplisit boleh sukses kesiapan pipeline; enrichment
agentLoop kini `operation: "status"`), Hermes/Muse operation tak
dikenal = `failed` (`HERMES158_/MUSE158_UNKNOWN_OPERATION`).
Konsekuensi jujur: evaluasi node Muse yang gagal tidak lagi
ditutupi "pipeline siap" Harness; enrichment Hermes yang gagal
tidak ditutupi assess NativeCore.

## P1 — Ambiguity157 referen hanya panjang >= 12 char

Akar: sapaan/error/klarifikasi sendiri yang panjang membatalkan
klarifikasi; identifier pendek sah ditolak.

Fix `Ambiguity157.clarification(prompt:prior:)` dengan prior
(role, text, isError) dari chat ini: referen harus substantif
relevan — role user/assistant, bukan error, bukan klarifikasi
ambigu kita sendiri, bukan sapaan/basa-basi, dan memuat identifier
(kode huruf+angka seperti ZEBRA-158/BAYS157, nama file, path,
kutipan) atau >=3 token isi. Identifier pendek di prompt sendiri
= objek konkret. Instruksi eksplisit lanjut konteks ("lanjutkan
yang tadi", "sesuai konteks sebelumnya", dst) = referen sah,
gate tidak membajaknya.

## P1 — sanitized157 hanya goal/context/criteria

Akar: secret di id/nodeID/profile/operation/allowedTools/
toolCalls (name + argumentsJSON) menyeberang antar-engine utuh;
deteksi router hanya goal+context; hasil/log dicap sebelum
redaksi di beberapa titik.

Fix:
- `EnginePacket157.allFieldTexts158` + `containsSecret158`:
  deteksi paket ASLI semua field sebelum redaksi memaksa native
  saja (`chain` dan `execute`); paket yang menyeberang teredaksi
  penuh dan privacy dipaksa `.secret`.
- `sanitized157` meredaksi SEMUA field (id, goal, context,
  criteria, nodeID, profile, operation, allowedTools, toolCalls
  name + argumentsJSON rekursif kunci/nilai bersarang via
  CappedJSON + SafeJSON103). Placeholder sentinel
  `{{SECRET:nama}}` lolos sebagai surrogate sah; nilai secret
  terdaftar disensor LocalSentinel.
- Secret mentah di toolCalls = `ENGINE158_TOOLCALL_SECRET_BLOCKED`,
  0 eksekusi di engine mana pun (router + pertahanan berlapis
  Harness bila dipanggil langsung).
- Hasil router (text/evidence/toolNames), hasil tool Harness,
  log sesi Harness, payload task Hermes, lastError health:
  redaksi SEBELUM cap.

## P2 — AuthGate157 substring mentah

Akar: "sign in" di mana pun = auth; false/negasi tidak diveto;
error lain ikut auth.

Fix `AuthGate157.verdict158(text:toolNames:)` terparse:
blocker eksplisit/boolean true (termasuk JSON
`"auth_required": true` dan kurung `(AUTH_REQUIRED)`) = auth;
boolean false/negasi ("tidak perlu login", "sudah login",
"no login required", dst) = veto bukan auth; "sign in" hasil
search (tool non-browser) bukan auth; halaman login browser asli
(sign in + password, login required, verify human dari tool
browser) = auth, tautan nav "Sign in" saja bukan; error lain =
`otherError` (failed, bukan auth). Caller diperbarui: Harness
menilai per hasil tool dengan nama tool-nya, final legacy memakai
checkpointTrace, grounding browser memakai isi DOM +
`browser_read_dom`.

## Audit 4 engine (toggle/fallback/circuit/health/isolasi/privacy/permission)

- Toggle per engine default aktif, NativeCore tidak bisa
  dimatikan (`ENGINE157_TOGGLE_DENIED`); circuit 3 gagal beruntun
  60 dtk half-open per engine, auth/klarifikasi terminal tidak
  dihitung gagal health; isolasi: gagal satu engine lanjut
  berikutnya, hasil akhir menyebut fallback.
- Kombinasi diuji emulator: chain per tugas x
  disabled/circuit/requested/secret, fallback
  hermes->native unavailable terlihat, muse->harness->native
  gagal total tetap failed, auth terminal tidak difallback.
- Privacy: secret (label atau pola di field mana pun) native
  saja; recall Hermes berlabel privasi packet; enrichment
  agentLoop hanya chat non-Secret.
- Permission: Harness validasi registry + allowlist node +
  capability policy sebelum dispatch (0 eksekusi bila invalid/
  out-of-scope/denied), eksekusi lewat `executeSingleToolDirect`
  dengan semua gate approval/privasi existing.
- Wiring jujur: enrichment Hermes recall digabung ke recalled151,
  orkestrasi Muse masuk playbook, pipeline Harness mengeksekusi
  web_search fallback berita, evaluasi node Muse, integration_task
  engine157. Bukan log saja; upstream tetap tidak terpasang.

## Bukti uji (VM, bukan device)

- Emulator **1297/1297 PASS** (22 tes ronde158 baru; baseline
  ronde157 1275/1275; 2 tes lama ronde50/157 diselaraskan ke
  perilaku baru, 2 gate lama ronde17/103 dipatuhi dengan
  CappedJSON/SafeJSON103 bukan JSONSerialization langsung).
- full_audit wiring **22/22 PASS**, 105 file Swift.
- Model gratis asli VM Kilo `nvidia/nemotron-3.5-super-vl:free`
  (bukan device/E2E): ibu kota Jepang "Tokyo" 2,4 dtk; sintesis
  hasil search "Sign in to GitHub" model masih menjawab
  "Terblokir" 3,8 dtk — bukti klasifikasi auth tidak boleh
  diserahkan ke model/teks search; gate deterministik
  verdict158 yang memutuskan search != auth.
- **Belum terbukti:** compile Swift ronde158 (dilarang
  compile/IPA/push ronde ini), perilaku iPhone fisik (rollback
  persistence saat disk/fence gagal, recall ZEBRA-158 antar
  privasi chat, klarifikasi ambigu dengan sapaan/error prior,
  BLOCKED toolcall secret, auth false/search vs login browser,
  fallback terlihat), upstream apa pun.

## File berubah

- `MandyAgent/Services/MultiEngine157.swift` (sanitizer semua
  field + JSON rekursif, deteksi asli, BLOCKED toolcall, router
  redact+fallback terlihat, NativeCore/Harness/Hermes/Muse
  operation jujur, Ambiguity/Auth/Recall 158).
- `MandyAgent/Services/AppStore.swift` (mirror gate, init dirty,
  flush mirror, verdict persistence handleMemory/V3, caller
  ambigu/recall/auth, enrichment harness status).
- `MandyAgent/Tools/LocalTools.swift` (spec integration_task
  assess/execute jujur).
- `emulator/bays_emulator.py` (22 tes ronde158 + 2 penyelarasan),
  `README.md` (seksi ronde158), dokumen ini.
- Manifest path: `/tmp/ronde158-paths.bin`.
