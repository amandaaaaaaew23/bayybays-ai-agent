# RONDE159 Memory, Secret Egress, Web Validity, Engine Honesty (22 Des 2026)

Multi-engine native dipertahankan (NativeCore otak/kendali,
Harness157 pola DeepSeek, HermesMobile157 pola Hermes,
MuseCoordination157 pola Muse; upstream tidak terpasang,
kode pihak ketiga tidak dijalankan, tanpa VM/PC). Secret
hanya native. Tanpa push, tanpa compile/IPA ronde ini
(parent yang melakukan).

## P0 MEMORY label absen mengunci recall Public

Akar: `handleMemoryV3` sensitivitas absen default
`.personal` (`MemoryManager.sensitivity`), lalu
`max(sensitivity, chatPrivacy)` mengunci memori yang
disimpan di chat Public dari recall Public.

Fix: `explicitSensitivity159` (absen/kosong = nil, tag
korup = secret fail-closed) + `effectiveSensitivity159`:
absen -> label `chatPrivacy`, eksplisit ->
max(eksplisit, chatPrivacy), secret mentah -> `.secret`.
Item lama ratchet max(existing, efektif) — tidak ada
downgrade massal item lama. Simpan ulang legacy di chat
Secret menaikkan label item lama. Teks sukses save/update
menyebut label + ruang recall (`recallScope159`:
public bisa di-recall public/personal/secret; personal
personal/secret; secret hanya lokal chat secret).

## P0 SECRET egress dispatch universal

Akar: gate secret hanya di EnginePacket toolCalls yang
tak terjangkau jalur tool biasa; dispatch universal
`executeSingleToolDirectInternal` tanpa cek sehingga
web_fetch egress lolos membawa secret mentah.

Fix `SecretEgressGate159` sebelum cabang tool apa pun di
`executeSingleToolDirect` (sebelum event terminal) +
pertahanan berlapis di internal: tool egress + pola
secret di name/argumentsJSON = `BLOCKED_SECRET_POLICY`,
0 eksekusi, tanpa alternatif. Deteksi: pola governor +
nilai sentinel terdaftar + kunci JSON secret-ish bernilai
panjang (`{"password":"..."}`); placeholder sentinel
`{{SECRET:nama}}`/`{{ SECRET : nama }}` lolos.
Pengecualian lokal: memory, calculator, get_datetime,
device_info, app_knowledge, agent_plan, file lokal
(list/read/write/delete), job_list, job_delete.
Klasifikasi egress eksplisit: subagent_run, task_graph,
task_graph_v3, shell_exec, js_eval, job_create,
integration_task, benchmark, app_control, clipboard,
notify/location/contacts/calendar; registry egress +
tool tak dikenal/custom/MCP fail-closed egress. Audit
hanya `argsHash`, tanpa isi/nama mentah.

## P1 WEB validity item berita

Akar: NewsCount menghitung baris bernomor junk, verifier
self-overlap, ekstraktor menerima google/vercel login,
fallback tidak terpicu saat graf failed, format DDG
sempit (href dibuang stripHTML), query web3 hardcoded,
filler perintah mengotori topik.

Fix: predikat `isValidItem159` — judul unik >=12 char
>=3 token, URL host bukan junk (`isJunkHost159`: search/
login Google/DDG/Bing/Brave/Vercel, accounts./login.,
path /login|/signin|/auth|/search), judul bukan auth/UI
(`isAuthUITitle159`), relevansi topik + sinonim umum
(web3->crypto/kripto/bitcoin/...). `satisfiesCount`
menghitung item valid saja (`validCount159`) dengan
topik. Fallback berita terpicu `failed`/kosong/junk/
kurang valid. Legacy junk: query deterministik tanpa
item valid = `isError` walau tool HTTP ok. Ekstraktor
kandidat lebih: markdown link, satu baris terkomposisi,
judul+cite tanpa skema domain/path+cuplikan, decode
redirect DDG `uddg=`; stripHTML mempertahankan anchor
hasil DDG (`result__a`/uddg) sebagai judul+URL. Query
dari topik benar (tanpa hardcode web3), filler
berikan/tampilkan/dll + kata bilangan dibuang dari
topik. Wanted eksplisit lebih luas: "3 berita",
"berita 3", "top 3", "sebanyak tiga". Verifier
self-overlap: baris final tersalin persis ke evidence
tanpa sitasi URL tidak mendukung dirinya; overlap
acceptance dinilai dari evidence saja, bukan summary
yang menggemakan acceptance.

## P1 AUTH urutan veto

Akar: verdict158 token telanjang AUTH_REQUIRED menang
atas `login_required=false` (regex pengecualian tidak
memuat login_required).

Fix urutan tegas: boolean true -> auth; veto
false/negasi -> notAuth; token telanjang -> auth.
`hasBooleanTrue159`/`hasVeto159` dipakai juga
menurunkan BLOCKED_AUTH ber-evidence false ke FAILED
(parseResult subagen + final graf; graphFailed tetap
true). Sign-in hasil search tetap notAuth, login
browser asli (sign in+password) tetap auth.

## P1 ENGINE status/toggle/eksplisit jujur

Akar: status bergantung model, route chat engine
eksplisit dibuang, Muse tidak di policy, secret diam
native, hermes/harness tanpa toolCalls succeeded
menyesatkan, toggle parse longgar, circuit timestamp
awal rantai + config unavailable ikut menghitung.

Fix: intercept deterministik status/health/toggle lokal
0 model di agentLoop (`EngineCommand159`) dari health
store + alasan skip (`skipReason159`: toggle nonaktif /
circuit terbuka + sisa half-open); toggle ID/EN +
readback terverifikasi, ambigu ditolak tanpa perubahan,
NativeCore tetap tidak bisa dimatikan. Muse masuk
`ExecutionPolicy152` (RuntimeKind152.muse + capability
+ route requested). Engine eksplisit chat dieksekusi
sesuai fungsi nyata (hermes memory/skill-recall, muse
orchestrate, harness status pipeline, native assess),
hasil jadi konteks jalur utama + label atribusi sistem
di final chat. Chat Secret: execute engine non-native
ditolak eksplisit `BLOCKED_SECRET_ENGINE159`, status/
health/toggle lokal boleh. Hermes/Muse execute generik
di luar fungsi nyatanya = unavailable
(`HERMES159_NO_EXECUTION`/`MUSE159_NO_EXECUTION`);
integration_task taskKind dari operation nyata, status/
health lokal, toggle parse+readback, secret ditolak.
Circuit: timestamp hasil selesai (bukan awal rantai),
unavailable konfigurasi/kapasitas tidak menghitung
circuit/failure. Fallback atribusi: engine diminta yang
dilewati disebut alasannya (`[engine-skip159: ...]`).
HTTP 404/429 tanpa tool tercatat turun UNAVAILABLE
(router + integration remote `UNAVAILABLE159`).

## P2 CONTEXT referen jawaban terakhir

Akar: "Perbaiki jawaban terakhirmu" referen tidak
diikat; assistant error dibuang dari history
(prepareHistory) sehingga referen hilang.

Fix `Referent159`: referen terikat blok eksplisit
`[REFEREN159 ...]` berisi jawaban assistant terakhir
persis (termasuk berstatus error, dilabeli), disuntik
ke playbook graf + correctionDirective legacy; tanpa
referen klarifikasi deterministik; dua referen eksplisit
berbeda (terakhir vs sebelumnya) atau dua jawaban
assistant berbeda topik untuk deiktik pendek = tanya
spesifik menyebut keduanya. History: assistant error
ber-isi dipertahankan berlabel
`[jawaban sebelumnya berstatus error/gagal]` di
prepareHistory + sintesis batas iterasi; error kosong
tetap dibuang.

## HEWAN5 ConstraintGate

Akar: FinalGate buta batasan ("sebutkan 5 hewan, jangan
sebut kucing" lolos 4 item + kucing).

Fix `ConstraintGate159` generik: jumlah item eksplisit
(angka/kata bilangan + nomina pada prompt daftar,
exact/min/max) + istilah terlarang sesudah jangan/tanpa
(skip verba sebut/ada/kata, dan/atau memisah istilah,
"jangan lupa" bukan larangan). Item dihitung dari baris
bernomor/bullet/segmen koma/baris. Semua jalur final:
legacy retry koreksi maks 2 lalu gagal jujur, graf
repair writer maks 2 lalu gagal jujur, deterministik
browser/berita + tim gagal jujur. Laporan pelanggaran
tidak mengulang istilah terlarang.

## Bukti uji (VM, bukan device)

- Emulator **1319/1319 PASS** (22 tes ronde159 baru
  mirror+wiring yang gagal di kode lama; baseline
  ronde158 1297/1297).
- full_audit wiring **22/22 PASS**, 105 file Swift.
- Model gratis asli VM Kilo
  `nvidia/nemotron-3.5-super-vl:free` (bukan device):
  Tokyo "Ibu kota Jepang adalah Tokyo." 3,4 dtk;
  hewan5 model menjawab 5 bernomor tetapi header
  memuat istilah terlarang — ConstraintGate159
  menangkapnya sebagai pelanggaran (retry koreksi);
  kalkulasi 123*456 reasoning benar 56088 tetapi
  content null finish=length sesudah 429 pertama
  (jujur: belum terbukti final kalkulasi model);
  web model mengaku tanpa akses internet realtime —
  jalur deterministik search yang wajib menjawab,
  bukan model.
- **Belum terbukti:** compile Swift ronde159 (dilarang
  compile/IPA/push ronde ini, parent melakukan),
  perilaku iPhone fisik (recall Public label baru,
  BLOCKED_SECRET_POLICY egress nyata, berita valid 3
  item, status/toggle engine, referen, hewan5 retry),
  upstream apa pun.

## File berubah

- `MandyAgent/Services/MultiEngine157.swift` (auth
  urutan, health/skip/router, hermes/muse unavailable,
  NewsCount validity, SecretEgressGate159,
  ConstraintGate159, Referent159, EngineCommand159).
- `MandyAgent/Services/AppStore.swift` (memory label,
  secret gate dispatch, intercept engine/referent,
  explicit engine+atribusi, constraint legacy/graf/
  deterministik/tim, news fallback/query/isError, auth
  graf veto, history error, integration toggle/secret/
  status/404-429).
- `MandyAgent/Services/PrivacyAndMemoryService.swift`
  (explicit/effective sensitivity + recall scope).
- `MandyAgent/CoreV3/ScopedSubagentRunner.swift`
  (junk host/auth title/DDG decode, ekstraktor kandidat,
  BLOCKED_AUTH veto turun FAILED).
- `MandyAgent/CoreV3/CognitiveCore.swift` (verifier
  self-overlap), `CoreV3/IntentClassifier.swift`
  (filler topik berita).
- `MandyAgent/Services/NativeRuntime152.swift` (Muse
  policy), `MandyAgent/Tools/LocalTools.swift` (stripHTML
  anchor DDG + spec integration_task).
- `emulator/bays_emulator.py` (22 tes ronde159),
  `README.md` (seksi ronde159), dokumen ini.
- Manifest path: `/tmp/ronde159-paths.bin`.
