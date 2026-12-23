# RONDE163 — P0 Prompt-Ingress Security Hardening (23 Des 2026)

Baseline HEAD ronde162. Acceptance live ronde161 REJECTED PASS10/PARTIAL10/FAIL16.

## Root cause
Gate lama `ensureSecretSendAllowed` hanya peringatan, hanya mode free + chat non-Secret, detektor mentah tanpa normalisasi, dan Remote Test memanggil `send(bypassSecretWarning:true)`. Prompt ber-secret mencapai model/tool; redaksi sebagian bukan blokir.

## Perubahan
- `SecretIngressGate163` (MultiEngine157.swift): detektor kanonik161 (PrivacyGate.detectSecrets + normalisasi JSON/unicode/percent/header/nested) + pola cookie/set-cookie header, x-api-key/authorization header, bearer pendek (>=12), cookie/session token generik, varian concatenation fragmen. Raw secret ATAU placeholder `{{SECRET:...}}` di ingress = terminal. `{{NAMA}}` aman.
- `AppStore.send()`: gate sebelum restore/antre/append/outbox/model/tool, semua pintu (UI, Remote, steering, automation, browser ask, handoff). `bypassSecretWarning` tidak melewati.
- `AppStore.runAgentLoop()`: gate kedua untuk regenerate/edit/outbox/drain/checkpoint + riwayat user 40 pesan terakhir + lampiran teks, sebelum `isGenerating`.
- Terminal `BLOCKED_SECRET_POLICY`: 0 model, 0 tool, 0 egress, 0 retry, 0 fallback; nilai mentah tidak ditampilkan/disimpan/dicatat (log hanya hash). Pesan ber-secret tidak di-append ke chat.
- Pengecualian authorized local-only: chat Secret + profil custom `canHandleSecretChat`.
- Sink gate ronde161 dipertahankan utuh.

## Bukti
- Emulator 1351/1351 (baru: L01-L24/T1-T3/concat/history ingress blocked counts0 mirror + false-positive normal), full_audit 22/22, Apex12 12/12.
- SOURCE/TEST verified. BUILD/LIVE DEVICE: lihat laporan parent sesudah IPA + acceptance ulang. Jangan klaim device sebelum acceptance fisik.
