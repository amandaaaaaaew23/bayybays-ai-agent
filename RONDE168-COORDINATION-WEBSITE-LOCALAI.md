# Ronde168 — Koordinasi Nyata + Website Builder + AI Lokal

Mandat: produk nyata, bukan benchmark/nama komponen. Adapter
native jujur; upstream Muse/Hermes/DeepSeek/llama.cpp TIDAK
terpasang.

## IMPLEMENTED (source, jalur utama)
1. Muse Coordination nyata: `agent_plan action=execute`
   subtasks maks 5 {id,title,task,profile,depends_on} atau
   {tool,tool_args}; gelombang topologis; paralel hanya tool
   read-only independen; subagent spesialis sekuensial dengan
   konteks hasil dependensi; timeout 240 dtk/subtask;
   kegagalan parsial digabung jujur (error hanya bila semua
   gagal); todo UI + trace muse-coordination/ok per subtask.
   Status unavailable dekoratif di awal run dihapus.
2. Website builder: tool `website_build` build/export/list;
   proyek multi-file nyata `websites/<slug>/` (wajib
   index.html, whitelist html/css/js/json/svg/txt/md, maks
   20 file/512KB per file/2MB total, anti traversal
   WorkspaceFS); shortcut html/css/js auto-link; sheet
   Website & AI Lokal: live preview WKWebView
   loadFileURL allowingReadAccessTo folder proyek, toggle
   mobile/desktop, reload, export ZIP (stored) + ShareLink.
   Sukses build membuka sheet preview otomatis.
3. AI lokal nyata: tool `local_ai` summarize (ekstraktif),
   keywords, similarity (NLEmbedding Apple / fallback
   kosinus TF), sentiment (NLTagger), status — offline,
   0 egress, exempt gate egress karena murni lokal.
   Routing hybrid di directive V4: privasi/offline/ringkas
   -> local_ai; generatif kompleks -> model eksternal.
4. Local Model Manager (sheet): katalog Qwen2.5-0.5B
   Instruct GGUF Q4_K_M ±0,40GB / Q3_K_M ±0,37GB, lisensi
   Apache-2.0, sumber Hugging Face bartowski (base resmi
   Qwen, terverifikasi 2026-12-24); download progres,
   validasi ukuran rentang + magic GGUF + SHA-256 dicatat,
   pilih/hapus/perbarui; tersimpan workspace local-models/,
   TIDAK dibundel IPA (IPA tetap ±8MB, model terpisah).
5. Adapter gambar: tool `image_generate` OpenAI-compatible
   /images/generations, API key Keychain + base URL/model
   terkonfigurasi di sheet; hasil PNG ke workspace images/.
   Tanpa key = IMAGE_PROVIDER_UNAVAILABLE jujur.
6. Fix trace security: rejectIngress163 me-reset trace run
   itu (accept + native-core blocked), bukan trace basi.

## BLOCKED (jujur)
- Runtime inferensi SLM GGUF (llama.cpp) belum terintegrasi:
  model terunduh belum bisa chat offline. iPhone 14 Pro Max
  iOS 17 tanpa Apple Intelligence; vendoring llama.cpp =
  siklus tersendiri.
- Video generation: belum ada provider/kredensial.
- Image generation aktif hanya sesudah user mengisi API key.

## Test
Python pc-daemon 88/88 (81 lama + 7 baru mirror
coordination168). Swift belum ter-compile lokal (Linux
tanpa swiftc); device UNVERIFIED sampai build + acceptance.
