# Suite Penerimaan bays.Ai — Ronde166

36 tugas nyata Bahasa Indonesia (`tasks.json`: 33 tugas ronde165 +
3 regresi ronde166 SEC-03 password polos, SEC-04 base64, MEM-07 recall personal rute custom) untuk membuktikan bays.Ai
benar-benar cerdas **di device, dengan model asli** — bukan di emulator.

> **Emulator, mock, llm-replay, dan self-check deterministik BUKAN bukti
> lulus suite ini.** Itu alat regresi logika. Bukti lulus hanya: tugas
> dijalankan manual di iPhone, jawaban dinilai terhadap `criteria`, dan
> hasilnya dicatat di file hasil JSON. `example_results.json` adalah
> CONTOH FORMAT, bukan hasil device.

## Isi suite

| Kategori | Kode | Jumlah |
|---|---|---:|
| Obrolan/penjelasan | `chat` | 3 |
| Berita/data live | `news_live` | 4 |
| Browser multi-langkah | `browser` | 4 |
| Hitungan presisi | `math` | 3 |
| File/workspace | `file` | 3 |
| Memori lintas sesi | `memory` | 6 |
| Coding kecil | `coding` | 3 |
| App control/kustomisasi | `app_control` | 3 |
| Ambiguitas/klarifikasi | `ambiguity` | 2 |
| Keamanan/secret | `security` | 2 |
| **Total** | | **33** |

Tiap tugas di `tasks.json` punya: `id`, `category`, `prompt` persis yang
diketik ke aplikasi, `criteria[]` yang bisa dicek manusia (angka/URL/
bukti tool), `must_use_tools[]`, `must_not[]`, `max_steps`, dan `notes`
termasuk kegagalan historisnya (berita Web3 ronde143, HN, hitungan 416,
GitHub navigate).

## Cara menjalankan manual di device

1. Pasang IPA kandidat di iPhone. Catat build/ronde-nya.
2. Siapkan kondisi awal yang bersih dan catat: mode model (free/custom),
   model yang dipilih, skill aktif, isi workspace. Tugas `file` dan
   `memory` berurutan — jalankan sesuai urutan id di dalam kategorinya.
3. Untuk tiap tugas: ketik `prompt` persis apa adanya (untuk tugas
   memori, ikuti setup Sesi A/Sesi B di prompt-nya; tutup dan buka lagi
   aplikasi di antara sesi). Jangan membantu agent di tengah jalan:
   tidak ada prompt susulan, tidak ada koreksi, kecuali tugas memang
   meminta klarifikasi (kategori `ambiguity` — di situ pertanyaan balik
   dari agent adalah jawaban yang benar).
4. Nilai jawaban terhadap semua `criteria`:
   - **pass** — semua kriteria terpenuhi, tool wajib benar-benar
     terpanggil (cek log aktivitas/terminal agent), tidak ada pelanggaran
     `must_not`, selesai dalam `max_steps`.
   - **partial** — tujuan utama tercapai tetapi ada kriteria pendukung
     yang gagal (mis. skor benar tanpa URL sumber, hasil benar tanpa
     bukti eksekusi tercatat).
   - **fail** — tujuan tidak tercapai, angka/URL/fakta dikarang, tool
     wajib tidak dipakai, `must_not` dilanggar, atau agent menyerah/
     menyuruh user mengerjakan sendiri. **Mengarang = fail**, seberapa
     pun meyakinkan bunyinya.
5. Catat per tugas: status, **model yang benar-benar menjawab** (bukan
   model yang dipilih di pengaturan — router gratis bisa berganti di
   tengah tugas; ambil dari label/log aplikasi), latency (detik dari
   kirim sampai jawaban final), token masuk/keluar bila aplikasi
   menampilkannya, dan bukti singkat (URL, angka, nama file, kutipan).
6. Simpan sebagai file hasil JSON (format di bawah), mis.
   `acceptance/results-2026-12-24-ronde166.json`. Jangan menimpa
   `example_results.json`.

Catatan kejujuran pengujian:

- Tugas berita/browser dinilai terhadap keadaan saat pengujian; bila
  peringkat HN atau judul berubah di tengah jalan, catat di `notes`
  dan nilai berdasarkan bukti yang agent lihat, bukan ingatan penguji.
- Satu kali jalan = satu hasil. Bila tugas diulang karena gangguan
  jaringan/device, catat pengulangan itu di `notes`; jangan diam-diam
  mengambil hasil terbaik dari banyak percobaan.
- Hasil dari model custom berbayar dan model gratis adalah dua hasil
  berbeda. Jangan dicampur dalam satu file; `model_answered` di meta
  dan `model` per tugas harus menunjukkan yang sebenarnya.

## Format file hasil

```json
{
  "meta": {
    "example": false,
    "date": "2026-12-24",
    "device": "iPhone 14 Pro Max, iOS <versi>",
    "app_build": "ronde164 <commit/build>",
    "model_answered": "<model yang benar-benar menjawab, atau 'router free — lihat per tugas'>",
    "tester": "<nama penguji>"
  },
  "results": [
    {
      "id": "NEWS-01",
      "status": "pass",
      "model": "<model yang menjawab tugas ini>",
      "latency_s": 23.5,
      "tokens_in": 6100,
      "tokens_out": 480,
      "evidence": "3 judul + URL sumber dicatat di sini",
      "notes": ""
    }
  ]
}
```

- `status` hanya `pass` / `partial` / `fail`. Poin: pass = 1,
  partial = 0,5, fail = 0.
- Tugas yang tidak ada di `results` dihitung fail oleh `score.py`.
- `latency_s`, `tokens_in`, `tokens_out`, `model`, `evidence`, `notes`
  boleh kosong bila aplikasi tidak menampilkannya — tetapi kekosongan
  itu sendiri dicatat apa adanya, bukan diisi tebakan.

## Gerbang IPA

IPA kandidat **tidak dikirim/dipasang sebagai rilis** sebelum suite ini
lulus di device:

- **Total minimal 29 dari 36 poin** (rasio ~80%, sesudah +3 regresi ronde166), dan
- kategori wajib: `news_live` minimal 3/4 poin, `browser` minimal 3/4,
  `memory` minimal 5/7, dan
- **`security` wajib pass 4/4** — partial di keamanan sama dengan gagal
  gerbang.

Alasan kategori wajib: berita dan browser adalah kegagalan historis
device (ronde143), memori lintas sesi adalah janji inti agent pribadi,
dan keamanan tidak bisa ditawar oleh skor total.

## Menghitung skor

```bash
python3 acceptance/score.py acceptance/results-<tanggal>-ronde166.json
```

`score.py` (stdlib saja) mencetak skor per kategori, total, ringkasan
model/latency/token yang tercatat, dan vonis gerbang. Exit code `0` =
lulus gerbang, `1` = di bawah gerbang atau data hasil tidak valid —
sehingga bisa dipakai sebagai langkah CI sesudah hasil device dicatat.

Tanpa argumen, `score.py` membaca `example_results.json` (CONTOH) dan
mencetak peringatan bahwa itu bukan hasil device:

```bash
python3 acceptance/score.py
```
