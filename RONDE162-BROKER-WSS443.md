# Ronde162 — Broker Remote Test WSS 443

Tanggal: 23 Des 2026. Baseline ronde161 `12491eb24f65be974ccfaa6175f210a9fb394002`.
Pilihan Bayu: cari broker WSS port 443, ubah source ronde berikutnya.

## Masalah
Proxy egress VM penguji hanya meloloskan port 443. `broker.hivemq.com:8884`
timeout dari VM (1883/8000/8883/8884 semua timeout, HTTPS 443 normal),
iPhone terhubung normal. Acceptance ronde161 UNVERIFIED 36, canary 0.

## Kandidat teruji dari VM (CONNACK nyata, bukan klaim)
| Kandidat | Hasil |
|---|---|
| `wss://mqtt.eclipseprojects.io:443/mqtt` anonim | Proxy menutup CONNECT / TLS stall, berulang |
| `wss://mqtt.captureplatform.com:443/mqtt` | WS 101, CONNACK rc5 not authorized; butuh akun Capture + scope topik terbatas |
| `wss://mqtt.flespi.io:443` | Butuh token flespi |
| `wss://public.cloud.shiftr.io:443/` `public`/`public` | **CONNACK rc0 + SUBACK + loopback 1,5 dtk** |
| `wss://mqtt.iotbhai.io:443/mqtt` anonim | **CONNACK rc0 + SUBACK + loopback 0,9 dtk** |
| Relay Vercel milik Bayu (`relay/`, WS 443 -> HiveMQ 8884) | Source siap + uji lokal lulus; deploy 403 scope token connector Vercel (team `bayyubenjamins-projects`), butuh otorisasi ulang Bayu |

Kunci temuan: tester Python wajib ALPN `http/1.1`; tanpa ALPN TLS ke
shiftr/iotbhai stall 30 dtk lewat proxy VM (curl yang menawarkan ALPN tembus).

## Perubahan
- App `RemoteTestService.swift`: daftar endpoint berurutan shiftr 443
  (auth CONNECT flag 0xC2 `public`/`public`) -> iotbhai 443 anonim ->
  HiveMQ 8884 anonim. Kegagalan koneksi (`scheduleReconnect`) memajukan
  endpoint berikutnya; nyalakan ulang mereset ke primer; status/log
  menampilkan jalur aktif. Batas shiftr: payload publish maks 64KB
  (envelope hasil maks ~6000 char + enkripsi, aman), topik maks 128 char,
  keepalive app 30 dtk dalam rentang 1 dtk-5 mnt.
- Tester `tools/remote-test.py`: default shiftr 443 + auth, ALPN http/1.1,
  argumen `--broker-host/--broker-port/--broker-path/--broker-user/--broker-pass`
  (+ env `BAYS_REMOTE_BROKER_*`) untuk fallback manual.
- Emulator: wiring test `ronde162_broker_wss443_fallback`.
- README app diperbarui (bagian 2.11) sesuai aturan tiap perubahan.

## Keamanan
Broker publik = siapa pun bisa subscribe wildcard, sama seperti HiveMQ
sebelumnya. Perlindungan tetap di level aplikasi: nama topik SHA-256 kode
pairing (kode tidak pernah dikirim), perintah HMAC-SHA256 + nonce +
timestamp anti-replay, hasil AES-256-GCM. Broker/relay hanya melihat topik
hash dan envelope terenkripsi. Kredensial `public`/`public` adalah token
publik terdokumentasi shiftr, bukan rahasia Bayu.

## Status bukti
- VM -> shiftr/iotbhai CONNACK+SUBACK+loopback diagnostik: TERBUKTI 23 Des 2026.
- Compile/IPA: lihat laporan ronde162 (run GitHub Actions macos-26).
- Device: BELUM. Acceptance L01-L24 ronde161 tidak dijalankan sebelum
  Bayu install IPA ronde162 + instruksi eksplisit.

- Run #88 (51251673357) commit 7758aa6: gagal memperoleh runner macos-26 sesudah antre ~15 mnt, job cancelled tanpa compile/artifact. Push ulang dokumen ini memicu run berikutnya.
