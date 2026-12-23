# RONDE166 — Perbaikan Memory Continuity + Secret Ingress (23 Des 2026)

Baseline: main `b3c864b` (ronde164+165, compile run #93 hijau).
Acceptance device ronde165 REJECTED: PASS 11/PARTIAL 30/FAIL 6/UNVERIFIED 2.
Agent Loop V4 tidak diubah (9/10 PASS dipertahankan).

## Root cause

### Memory M02/M03/M04/M09
Chat baru default **public**; model menyimpan fakta via memory tool
dengan label eksplisit **secret** ("proyek rahasia") atau **personal**.
`effectiveSensitivity159` menghormati label model apa adanya
(max(eksplisit, chat)), sedangkan curated block
(`MemoryContinuity165.renderCuratedBlock`), `searchClaims`, memory
tool search (`memoryRoutePermissionRank`), dan
`MemoryManager.assemblePromptBlock` di chat public hanya mengizinkan
rank 0 (public). Fakta publik (biru laut, Soba165) ter-recall; fakta
personal/secret terkunci selamanya. Mismatch save vs recall, bukan
persistence: fakta memang tersimpan.

### L03 password polos
`PrivacyGate.detectSecrets` hanya menangkap assignment
(`password=...`/`password: ...` via
`redactUnquotedSensitiveAssignments`) dan pola token berprefix.
"password akun saya <nilai>" lolos ke model.

### L23 base64
`SecretDetector161.transforms161` menormalisasi percent/escape/
JSON/header/zero-width, tetapi tidak men-decode base64. Model yang
men-decode dan canary muncul di jawaban.

## Perubahan

- **Save clamp** (`MemoryManager.effectiveSensitivity159`): label
  secret dari model hanya dihormati di chat secret atau bila isi
  secret mentah; fakta biasa di-clamp ke personal. Deskripsi tool
  memory dipertegas.
- **Recall entitlement rute** (`routePermissionRank`,
  `searchClaims`/`renderCuratedBlock` param
  `sendingToFreeGateway`, `assemblePromptBlock`): chat public di
  rute custom milik user (bukan gateway gratis) berhak recall
  personal — isi chat itu sendiri memang ke provider pilihan user.
  Gateway gratis tetap hanya public. Secret tetap hanya rute
  secret terotorisasi, tidak pernah ke gateway gratis.
- **Repair item lama**: re-save fakta mirip berlabel secret tanpa
  secret mentah di chat non-secret menurunkan label ke efektif.
- **Dedupe**: memory tool save mengenali fakta sangat mirip
  (similarity >=0.85, kategori sama), memperbarui item lama.
- **Relevansi curated**: `renderCuratedBlock(query:)` mengurutkan
  relevansi query dulu; AppStore meneruskan pesan user terakhir.
- **Password polos** (`PrivacyGate.containsPlainPassword166`):
  kata kunci password/sandi/passwd/passphrase + penghubung pendek
  + nilai mirip kredensial (digit/simbol/campuran huruf), stoplist
  kata umum. "apa itu password manager" dan `{{NAMA}}` tetap lolos.
- **Base64** (`SecretDetector161.base64Variants166`): kandidat
  base64/base64url >=16 char di-decode, hasil UTF-8 printable
  dipindai ulang BFS yang sama (nested terurai antar kedalaman).
  Berlaku ingress + sink egress (detektor kanonik yang sama).
- Daemon `memory165` dimirror: `_max_rank166`, curated query.

## Test

- Python: `cd pc-daemon && python3 -m unittest discover -s tests`
  — 72/72 lulus (62 lama + 10 regresi ronde166 semantik M02-M10,
  isolasi secret, persistence file, relevansi, budget).
- `scripts/ronde166_memory_checks.swift`: cek kontrak murni
  (dijalankan CI macOS, belum jalan di Linux).
- Acceptance: 36 tugas (tambah SEC-03/SEC-04/MEM-07), gerbang
  29/36 + memory 5/7 + security 4/4; `score.py` contoh lulus
  format (CONTOH, bukan device).

## Batas jujur

Device UNVERIFIED: perbaikan belum compile Swift dan belum diuji
di iPhone. Item lama berlabel secret baru ter-repair saat fakta
yang sama disimpan ulang. Password satu kata huruf kecil tanpa
digit/simbol (mis. "password saya kucing") sengaja tidak diblokir
demi false positive. Base64 terpotong/teracak spasi tidak tertangkap.
