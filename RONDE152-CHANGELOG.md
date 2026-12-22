# Ronde152 Changelog

Tambah integration layer lokal + Swift client/tool integration_task + 6 dokumen. Clone DeepSeek, audit Hermes/bays. Tidak compile/IPA/push oleh ronde ini, tidak hapus fitur lama, rollback hapus tool/client/layer. Sisa: persetujuan instal upstream, compile-check, UI konfigurasi, benchmark 20 skenario nyata, device.

## Koreksi Native-First (22 Des 2026 14:12 WIB)

Bayu belum punya VM/PC sendiri. Hermes Agent dan DeepSeek Harness BUKAN arsitektur utama/dependency wajib, hanya optional capability extensions masa depan. Bays.AI native Swift adalah otak+runtime utama mandiri (`NativeRuntime152.swift`: NativeExecutionRuntime, ExecutionPolicy, UnifiedSync, checkpoint/resume/migrasi, worker discovery/reconnection protokol). Mode default native-only; remote-vm/hybrid hanya bila infrastruktur+konfigurasi ada, adapter unavailable fallback native jujur, secret selalu lokal. Tidak ada instalasi/pengujian upstream yang diklaim; kode pihak ketiga tidak dijalankan. Satu identitas, satu keputusan, satu logical memory.
