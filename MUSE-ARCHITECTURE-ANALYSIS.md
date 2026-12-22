# Muse — Analisis Arsitektur sebagai Referensi untuk bays.Ai

**Label wajib:** Muse adalah **referensi arsitektur, bukan dependency**.
bays.Ai tidak memanggil, tidak meng-embed, dan tidak bergantung pada Muse;
tidak ada API/kontrak Muse yang diasumsikan tersedia untuk bays. Dokumen
ini membedakan tiga tingkat bukti secara eksplisit:

- **[FAKTA-TERAMATI]** = perilaku yang terlihat langsung dari konteks
  operasi agen Muse di sesi kerja Bayu (instruksi sistem yang diberikan ke
  agen, tool yang tersedia, file workspace). Ini fakta tentang permukaan
  yang teramati, bukan klaim tentang infrastruktur internal Meta.
- **[INFERENSI]** = pola arsitektur umum yang masuk akal disimpulkan dari
  perilaku teramati + pengetahuan arsitektur agent harness umum; bisa salah
  di detail internal.
- **[UNKNOWN]** = tidak diketahui dan tidak ditebak (mis. model persis,
  routing internal, penyimpanan server, skala deployment Muse).

## Mekanisme teramati

1. **Orkestrasi bertingkat: main agent → subagent terisolasi.**
   [FAKTA-TERAMATI] Agen utama men-spawn subagent untuk tugas spesifik;
   subagent tidak mewarisi transkrip induk, hanya menerima task + konteks
   yang diserahkan; kedalaman dibatasi (sesi ini depth 2/2, tidak bisa
   spawn lagi); hasil subagent kembali sebagai laporan final ke induk,
   bukan percakapan langsung ke user. [INFERENSI] Ini pola
   context-isolation + bounded delegation: konteks anak sengaja sempit agar
   fokus dan tidak bocor, dengan kontrak hasil berupa laporan terstruktur.
2. **Tool sebagai permukaan terdaftar dengan skema.** [FAKTA-TERAMATI] Agen
   bekerja lewat tool bernama berskema JSON (exec, read/write/edit file,
   search web, memory search, cron, dll); namespace tool bisa deferred dan
   dimuat on-demand (`tool_search`) agar konteks tidak penuh skema.
   [INFERENSI] Setara pola toolset-per-sesi Hermes / registry DeepSeek:
   skema yang terlihat model dibatasi ke yang relevan.
3. **Skill sebagai playbook prosedural.** [FAKTA-TERAMATI] Skill =
   `SKILL.md` (+file pendukung) di katalog; agen mencari skill relevan
   sebelum kerja domain, membaca isinya, lalu mengikuti prosedurnya;
   katalog besar (100+ terlihat, sisanya searchable) sehingga hanya
   deskripsi singkat yang resident, isi dimuat on-demand. [INFERENSI] Sama
   keluarga dengan skill lifecycle Hermes, tapi di sini skill adalah
   pengetahuan prosedural yang dikurasi, bukan ditulis otomatis oleh agen
   tiap turn. [UNKNOWN] Apakah ada kurasi otomatis di belakang layar.
4. **Memory berlapis berbasis file + pencarian.** [FAKTA-TERAMATI] File
   standing (AGENTS.md, SOUL.md, USER.md, MEMORY.md, indeks people/groups,
   sintesis alignment) di-inject ke konteks tiap sesi; detail di
   `~/memory/topics/*.md`; pencarian semantik `memory_search` +
   `memory_explain` (provenance: klaim, sumber, yang digantikan). Memory
   file read-only untuk subagent. [INFERENSI] Mirip frozen-snapshot Hermes
   untuk stabilitas, ditambah provenance per klaim — lebih kuat dari memory
   bebas 2,2k char untuk audit "kenapa agen percaya ini".
5. **Permission gate manusia untuk aksi berisiko.** [FAKTA-TERAMATI] Aksi
   eksternal/destruktif/secret butuh persetujuan user lewat approval card;
   preapproval bisa diminta untuk aksi terjadwal dengan binding spesifik;
   aturan: secret tidak diekspos, kredensial lewat vault/connector, kode
   tak tepercaya yang gagal execution-risk check tidak dijalankan tanpa
   persetujuan eksplisit (persis yang memblokir instalasi DeepSeek/Hermes
   ronde152). [INFERENSI] Ini monotonic guard versi produk: model tidak
   bisa melompati gate dengan persuasi, karena penegakan di runtime, bukan
   di prompt.
6. **Pemisahan browser task dari agen teks.** [FAKTA-TERAMATI] Subagent
   generik tidak bisa mengoperasikan browser live; pekerjaan
   klik/login/form didelegasikan ke browser task khusus, sedangkan
   search/fetch teks tersedia langsung. [INFERENSI] Capability scoping per
   jenis agen: permukaan berisiko (sesi login user) hanya di agen yang
   memang ditugaskan, dengan hasil dilaporkan balik sebagai fakta.
7. **Connector sebagai seam kapabilitas.** [FAKTA-TERAMATI] Layanan
   eksternal (Gmail, GitHub, Telegram bot custom, wallet, dll) diakses
   lewat connector doc + CLI/helper terdaftar, bukan kode bebas; custom
   connector bisa dibuat dengan template + credential di secure flow.
   [INFERENSI] Setara capability seam 3 peran DeepSeek (definition/
   provider/consumer) versi produk: kontrak dulu, implementasi di belakang.
8. **Kerja terjadwal & event-driven.** [FAKTA-TERAMATI] Cron (jadwal) dan
   hooks (event) sebagai mekanisme first-class dengan instruksi tersimpan
   yang bisa dibaca/diubah (`cron.view/update`); pekerjaan background
   mengantarkan hasil ke konteks induk saat selesai, tanpa polling.
   [INFERENSI] Setara kanban/dispatcher Hermes untuk tugas lintas waktu,
   dengan instruksi job sebagai konteks eksplisit.
9. **Workspace persisten + artefak.** [FAKTA-TERAMATI] File di `~/workspace`
   bertahan antar sesi; deliverable user dipisah dari scratch
   (`your_files/`, `goals/<slug>/files/` vs `hidden_files/`); terminal
   exec adalah bash baru tiap panggilan (bukan sesi menetap) — kejujuran
   operasional yang dicatat di AGENTS.md Bayu setelah insiden log sintetis.
10. **Aturan grounding & anti-fabrikasi.** [FAKTA-TERAMATI] Instruksi agen
    mewajibkan identifier disalin persis dari sumber, fakta dinamis
    diverifikasi tool, label bukti, dan laporan jujur saat gagal/blokir.
    [INFERENSI] Ini verifier versi prosedural/prompt, bukan gate kode —
    lebih lemah dari evidence verifier terprogram yang bays targetkan,
    karena kepatuhannya bergantung model. Pelajaran untuk bays: aturan
    yang menentukan harus jadi kode (sejalan reliability gate Bayu),
    bukan prosa.

## Relevansi ke bays.Ai (native-first)

Yang layak diadopsi sebagai pola Swift native: delegasi terisolasi dengan
task packet eksplisit + batas kedalaman + laporan hasil terstruktur (bays
sudah menuju ini via ScopedSubagentRunner + `V3SubagentResult`, tinggal
evidence ber-ID); tool/skill dimuat on-demand agar konteks model gratis
hemat; memory standing ringkas + detail per topik + provenance per klaim;
permission card untuk aksi eksternal dengan binding spesifik (bukan
approval generik); pemisahan kapabilitas browser dari agen umum tanpa
melumpuhkan Browser Agent (approval mutasi, bukan hard-deny — pelajaran
ronde148); connector seam berkontrak untuk layanan luar; cron/hook dengan
instruksi tersimpan terbaca. Yang TIDAK bisa/tidak boleh diasumsikan:
infrastruktur server Muse, model Muse, kuota/token Muse, browser session
Muse, memory Muse milik Bayu — semuanya [UNKNOWN]/milik layanan, bukan
komponen bays. bays harus membuktikan pola-pola ini jalan dengan model
gratis + device iPhone Bayu sendiri; kemiripan arsitektur dengan Muse
bukan bukti kecerdasan bays.

---

