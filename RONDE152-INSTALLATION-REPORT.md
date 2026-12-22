# Ronde152 Installation Report

DeepSeek Harness: clone shallow ~/workspace/ronde152/deepseek-harness 26.078 file commit 9e7a0955611d0ce6ad198b8b750cbb90ee1d120b versi 0.3.0-rc.4 MIT pnpm11.28.5 Node ^24.22.3. BELUM terinstal/smoke: security check runtime melarang menjalankan kode repo tanpa persetujuan eksplisit Bayu sesudah risiko. Hermes: clone timeout 120dtk direktori kosong, commit upstream 722ffa4, MIT/NOASSERTION, Python resmi 3.14 vs VM 3.12.3. BELUM terinstal/smoke blocker sama. Tidak ada biaya/server ekspos/data pribadi terkirim. Butuh keputusan Bayu jalankan kode pihak ketiga di VM terisolasi/disposable.

## Koreksi Native-First (22 Des 2026 14:12 WIB)

Bayu belum punya VM/PC sendiri. Hermes Agent dan DeepSeek Harness BUKAN arsitektur utama/dependency wajib, hanya optional capability extensions masa depan. Bays.AI native Swift adalah otak+runtime utama mandiri (`NativeRuntime152.swift`: NativeExecutionRuntime, ExecutionPolicy, UnifiedSync, checkpoint/resume/migrasi, worker discovery/reconnection protokol). Mode default native-only; remote-vm/hybrid hanya bila infrastruktur+konfigurasi ada, adapter unavailable fallback native jujur, secret selalu lokal. Tidak ada instalasi/pengujian upstream yang diklaim; kode pihak ketiga tidak dijalankan. Satu identitas, satu keputusan, satu logical memory.
