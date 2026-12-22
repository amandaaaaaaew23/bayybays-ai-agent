# Ronde152 Security Audit

Bind 127.0.0.1 saja, auth bearer wajib, token file0600 tak dicetak, permission fail-closed, shell/payment/wallet deny permanen, audit tanpa prompt/token, memory0600, cancel process-group. Upstream belum security audit (DeepSeek SAFETY.md), plugin/skill self-write permukaan racun, Hermes container bypass approval ditolak, jangan ekspos internet tanpa auth/TLS, jangan kirim MEMORY/USER/secrets/PII model eksternal. Instalasi upstream menunggu persetujuan eksplisit Bayu risiko kode pihak ketiga.

## Koreksi Native-First (22 Des 2026 14:12 WIB)

Bayu belum punya VM/PC sendiri. Hermes Agent dan DeepSeek Harness BUKAN arsitektur utama/dependency wajib, hanya optional capability extensions masa depan. Bays.AI native Swift adalah otak+runtime utama mandiri (`NativeRuntime152.swift`: NativeExecutionRuntime, ExecutionPolicy, UnifiedSync, checkpoint/resume/migrasi, worker discovery/reconnection protokol). Mode default native-only; remote-vm/hybrid hanya bila infrastruktur+konfigurasi ada, adapter unavailable fallback native jujur, secret selalu lokal. Tidak ada instalasi/pengujian upstream yang diklaim; kode pihak ketiga tidak dijalankan. Satu identitas, satu keputusan, satu logical memory.
