# ROOT-CAUSE-REPORT — kenapa bays.Ai terasa tidak cerdas

Berdasarkan source aktual 22 Desember 2026 (baseline ronde148 saat audit
mulai 13:03 WIB; snapshot ronde149 in-flight ±13:05 WIB disebut eksplisit).
Detail bukti: `ARCHITECTURE-AUDIT.md`. Tanpa ubah kode/compile/IPA/push.
Belum terbukti device untuk semua fix sesudah ronde143.

## Kesimpulan satu kalimat

bays.Ai tidak kekurangan fitur — ia kelebihan jalur: tiga generasi runtime,
empat sistem subagen, dua-tiga classifier/verifier, dan mesin CoreV3 yang
sebagian tidak terhubung, sementara jalur yang paling sering dipakai untuk
tugas browser/riset justru memberi model konteks paling miskin, tool paling
sempit (browser lumpuh baseline), evidence paling terpotong, dan verifier
paling lemah. Model gratis yang lemah lalu disalahkan atas kegagalan harness.

## Rantai sebab (terbukti source + device)

```text
Prompt user
 → IntentClassifier keyword membajak ke cabang (deterministik / graf /
   legacy / team), masing-masing konteks+tool+verifier berbeda
 → cabang graf: 1 node statis, subagen tanpa tujuan induk/riwayat/memory/
   skill, browser hanya snapshot+wait (baseline), deadline 90 dtk
 → model tidak bisa bertindak / berhenti sesudah tool / menulis generik
 → evidence dipotong 220 char/tool → 1.200 → summary 600
 → sintesis final membuang/mengarang dari sisa evidence
 → verifier pola tidak menangkap klaim salah; status sukses ditetapkan
   di banyak tempat tanpa verifier kontrak
 → user melihat kosong/generik/manual/karangan (ronde107-143 device)
 → tambalan deterministik per gejala (URL, berita, grounding, final
   evidence) menaikkan kasus sempit, bukan kecerdasan umum
```

## Akar masalah terurut dampak

### 1. Browser Agent lumpuh di graf (baseline) — cacat paling konkret

`ScopedSubagentRunner.hardDeniedTools` baseline melarang navigate/click/
type/fill/select/chat_turn/submit/open untuk semua profil;
`SpecialistProfile.browser.allowedTools` memuatnya, irisan efektif hanya
`browser_snapshot + browser_wait`. Researcher kehilangan navigate, coder
kehilangan shell/js. Jalur `subagent_run` langsung tidak seketat itu,
jadi kemampuan tergantung pintu. Ini menjelaskan ceramah manual/karangan
"tidak punya tool" dan node browser yang tidak pernah bertindak
(ronde107/143). Snapshot ronde149 mencabut deny browser via
CapabilityPolicy — arah benar, belum compile/device, approval khusus
belum nyata, coder tetap tanpa shell/js.

### 2. Tidak ada satu runtime kognitif; routing keyword menentukan segalanya

`AppStore.agentLoop` ±1.163 baris berisi deterministik URL/berita, graf
V3, team, dan legacy loop. `IntentClassifier.classify` (kata kunci) +
`BrowserReadIntent110/NewsIntent113/BrowserGoal148` menentukan cabang;
`AgentIntentClassifier` kedua hanya di legacy. Tugas kompleks yang jatuh
`.chat` tidak pernah dipecah; tugas sederhana yang kena kata "cari/berita"
masuk graf sempit. Tidak ada penilaian tujuan/kompleksitas/kriteria yang
mengikat semua jalur baseline. Snapshot `CognitiveCore.assess` masih
sinyal keyword, rencana maks 2 node, dan tidak mengubah routing.

### 3. Orkestrasi dinamis hanya mesin, bukan perilaku

`DynamicGraphOrchestrator` punya spawn/add/replan/heartbeat/snapshot/
freeze/ΔE, tetapi baseline jalur utama hanya load 1 node → wave serial →
record konstanta ΔE. Tidak ada dekomposisi dari tujuan, tidak ada paralel
wave, tidak ada replan saat gagal (retry node sama maks 2×, browser
gagal langsung terminal), acceptance kosong. Kegagalan pertama = akhir
atau pengulangan prompt sama. Snapshot menambah satu recovery node
beda profil; wave tetap serial, acceptance tetap dibuang map node.

### 4. Subagen buta konteks

Baseline `runSpecialistSubagentDetailedInternal`: pesan awal hanya task
prompt beku; tanpa tujuan induk, riwayat relevan, memory, skill aktif,
hasil pekerjaan sebelumnya (selain artefak dependensi 600/2.400 char).
`MemoryPromptEngine` L0-L4/FTS5/playbook tidak dipanggil AppStore;
memory aktif hanya masuk system prompt legacy. Subagen riset/browser
bekerja tanpa tahu kenapa, apa yang sudah dicoba, dan apa kriteria
selesai — lalu laporannya dinilai seolah ia tahu. Snapshot context
package memperbaiki sebagian (`priorResults` masih selalu kosong).

### 5. Evidence dihancurkan berlapis sebelum sintesis/verifikasi

Cap baseline: output 16.000 → simpan 6.000 (8 terakhir) → evidence
220/tool → join 1.200 → summary 600 → artefak 600 → laporan 1.200 →
record 400. Fakta di ekor halaman/hasil pencarian hilang; sintesis model
dan verifier menilai sisa. Ini akar final kosong/generik/sampah UI
ronde110b-143: bukan hanya model lemah, bukti yang sampai memang rusak.
Menaikkan cap (snapshot) membantu, tetapi 220/tool + summary internal
600 tetap memotong di tengah rantai.

### 6. Verifikasi tidak menggerbangi sukses

`DeterministicVerifierEngine` hanya legacy + Apex loopback, dan isinya
pola: URL/kutipan/secret/duplikat/marker. Graf, subagen, deterministik,
team menetapkan sukses sendiri. Klaim angka/fakta tanpa URL lolos;
jawaban tidak menjawab tujuan lolos bila tidak generik/junk. Sebaliknya
final generik ditolak keras sehingga sistem sibuk menyintesis ulang
bentuk laporan, bukan memeriksa kebenaran isi. Snapshot EvidenceVerifier
hanya log kecuali tool kosong — belum gerbang.

### 7. Model routing statis, model lemah diberi tugas terberat

Baseline `FreeModelRouter`: urutan tool/vision/privacy/pinned/cooldown;
latency tercatat tidak dipakai, tidak ada skor reasoning/coding/tool-
reliability/structured-output per tugas, tidak ada beda strategi untuk
sintesis vs browser vs coding. Model gratis yang sama menerima prompt
beku + skema JSON ketat + deadline 90 dtk. Snapshot adaptive router
memakai konstanta netral untuk reasoning/coding/context dan taskKind
kasar — kerangka skor, belum data kemampuan teruji.

### 8. Duplikasi generasi lama tidak dipensiunkan

Task graph lama + V3, team subagen + specialist + scoped, verifier lama
+ engine + gate (+EvidenceVerifier), classifier intent + agent intent
(+assess), memory kategori + L0-L4, procedural skill + SkillForge,
BrowserDOM nyata + BrowserBackend pajangan, 8 view stub terkecuali,
knowledge stub. Setiap tambalan menambah lapisan; tidak ada yang dihapus
karena dependensi tidak pasti. Hasil: 81 ribu baris, AppStore 8,3 ribu,
perubahan kecil berisiko regresi silang, dan klaim arsitektur di README
mendahului wiring nyata.

### 9. Benchmark/emulator memberi rasa aman palsu

Apex12 loopback dan emulator Python meniru logika penulis yang sama;
keduanya bisa 12/12 dan 1185/1185 sementara device gagal berita/browser.
Benchmark core6 nyata lebih baik tetapi sempit (hitung/file/plugin/HN/
diskusi/memory). Tidak ada suite device 20-30 tugas variasi × model
gratis asli sebagai gerbang. Snapshot CognitiveBenchmark 12 area juga
deterministik meniru diri (area paralel hanya cek plan ≥1) dan tidak
dipanggil jalur utama.

### 10. Keamanan/restore fence memakan anggaran rekayasa

Taint, sentinel, privacy, approval, restore generation fence ronde124-148
adalah kerja nyata dan perlu, tetapi tersebar di hampir semua engine
sebagai gate per file. Energi ronde habis untuk tidak menyeberang restore
dan tidak membocorkan secret, sementara kognisi (rencana, konteks,
recovery, verifikasi isi) tertinggal. Ini bukan alasan menghapus
keamanan; ini alasan reset harus menyederhanakan runtime agar gate cukup
di perbatasan, bukan di setiap tambalan.

## Yang BUKAN akar utama

- **Bukan sekadar model gratis lemah.** Validasi README: model gratis
  lulus sintesis bila evidence bersih. Harness memberi evidence junk/
  terpotong, tool lumpuh, konteks miskin.
- **Bukan browser WKWebView.** Safe-open/snapshot/chat_turn adalah bagian
  terkuat dan terbukti device sebagian. Yang lumpuh adalah izin subagen
  dan orkestrasi di atasnya.
- **Bukan kurang fitur.** 57 tool, 40 skill, 16 plugin, MCP/PC/backup/
  voice sudah banyak. Menambah fitur tanpa menyatukan runtime memperparah.
- **Bukan satu bug final.** Ronde147/148 menambal gejala device nyata,
  tetapi routing/konteks/evidence/verifier tetap rapuh untuk variasi lain.

## Syarat reset yang bisa dibuktikan (bukan klaim)

1. Satu penilaian tujuan menentukan strategi untuk semua cabang, atau
   cabang deterministik dinyatakan eksplisit sebagai shortcut terukur —
   bukan keyword yang membajak diam-diam. Uji matriks ≥20 prompt variasi
   (termasuk negasi, multi-langkah, tanpa URL, aksi browser, coding).
2. Browser/researcher benar-benar ditawari navigate/click/type/fill/
   select/chat_turn di graf, mutasi berapproval, wallet/secret tetap
   deny. Bukti: offeredTools tercatat + device tugas browser aksi nyata.
3. Graf: rencana >1 node dari tujuan, wave independen paralel terukur
   (timestamp tumpang tindih), node gagal → recovery beda strategi,
   acceptance sampai ke node dan verifier.
4. Context package subagen berisi tujuan induk + riwayat/memory/skill
   relevan + hasil sebelumnya, dengan budget dan label data; bukti di
   prompt yang benar-benar dikirim (log teredaksi), bukan hanya builder.
5. Evidence utuh sampai sintesis/verifier: cap terukur di tiap lapisan,
   angka final tanpa evidence ditolak dan memicu replan/sintesis ulang,
   bukan hanya log.
6. Router memakai data teruji per tugas (tool reliability, structured
   output, latency, kegagalan), pinned/privacy/cooldown benar-benar
   menang sesuai klaim.
7. Pensiun bertahap duplikat: satu graph, satu subagent executor, satu
   verifier gerbang, satu memory prompt path — atau alasan tertulis
   kenapa yang lama tetap hidup dan siapa pemanggilnya.
8. Gerbang sebelum IPA: compile CI + validasi model gratis asli +
   suite device tugas variasi. Emulator/benchmark deterministik hanya
   regresi logika, tidak pernah dilaporkan sebagai kecerdasan.

## Status snapshot ronde149 terhadap akar di atas

Arah perbaikan menyentuh akar 1, 3, 4, 5, 6, 7 sebagian (capability
policy, recovery node, context package, cap evidence naik, evidence
verifier, adaptive router), tetapi audit snapshot menemukan: routing
tetap keyword, rencana maks 2 node, wave serial, acceptance dibuang,
verifier tidak menggerbang bila ada tool, priorResults kosong, skor
router konstanta, benchmark tidak terpanggil, README belum update.
**Belum terbukti compile, model asli, atau device.** Menyebut ronde149
selesai/reset berhasil saat ini adalah klaim tanpa bukti.

## Batas laporan

Audit statis source; tidak compile/device/model. Kegagalan device yang
dikutip berasal dari README/memori proyek dan konsisten dengan kode,
tetapi tidak diuji ulang audit ini. Source berubah selama audit
(ronde149 in-flight); kesimpulan baseline dan snapshot dipisah agar
tidak mencampur dua keadaan.
