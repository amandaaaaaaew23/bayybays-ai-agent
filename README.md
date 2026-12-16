# BAYYBAYS AI Agent — aplikasi iOS AI Agent pribadi

Aplikasi iPhone mirip Muse, tapi **modelnya punyamu sendiri**: custom API apa pun,
full akses system prompt, parameter, tools, dan data. Dibangun khusus untuk Bayu,
dipakai sendiri, tanpa server perantara — aplikasi bicara langsung ke provider AI.

## Fitur

**Chat seperti Muse**
- Sidebar daftar chat (cari, sematkan, ganti nama, hapus), bubble chat, composer membulat
- Streaming token-per-token, tombol Stop, edit & kirim ulang, regenerate, copy, bagikan
- Markdown: blok kode + tombol Copy, heading, list, quote, bold/italic/link
- Blok penalaran (reasoning) bisa dibuka-tutup, pill tool yang transparan (argumen + hasil)
- Lampiran foto (vision) dan file teks, dikte suara, text-to-speech per jawaban
- Ganti provider/model/persona 1-tap dari header chat

**Custom model via API (3 format native)**
- OpenAI-compatible: OpenAI, OpenRouter, Groq, Together, DeepSeek, Ollama, LM Studio, proxy apa pun
- Anthropic Claude native (`/v1/messages`, thinking, tool_use)
- Google Gemini native (`streamGenerateContent`, function calling, vision)
- Base URL bebas, custom path bebas (`{model}`), ambil daftar model dari provider, tes koneksi
- API key hanya di **Keychain** iPhone, tidak pernah di file/export

**Full akses pengaturan & system**
- Persona + system prompt tanpa batas, dengan pratinjau persis yang dikirim ke model
- Temperature, top_p, max tokens, penalty, reasoning effort, seed, stop sequences
- Custom headers JSON + extra body JSON yang menimpa field apa pun
- Streaming on/off, timeout, retry, batas konteks, versi Anthropic API
- Debug: lihat payload terakhir yang benar-benar dikirim

**Agent dengan 22 tools lokal di iPhone**
- `get_datetime`, `calculator` (parser aman), `web_fetch`, `web_search`, `http_request` bebas
- `connector_request` + `mcp_call`: konektor bebas (GitHub, Telegram, Discord, Notion, MCP, API custom)
- `browser_open`: browser WKWebView dalam aplikasi (tombol globe, "Tanya agent" dari halaman)
- `memory` jangka panjang, `file_list/read/write` workspace agent (terlihat di Files)
- `clipboard_read/write`, `open_url`, `notify`, `device_info`
- `location_current`, `contacts_search`, `calendar_events/create`, `reminder_create`
- Loop agent maks N iterasi (diatur sendiri), anti-loop panggilan identik,
  konfirmasi user sebelum tool mutasi (bisa dimatikan)

**Konektor, browser, izin maksimal, pengaturan mendalam**
- Konektor CRUD: HTTP/webhook/MCP, auth Bearer/API-key-header/Basic, header JSON, token di Keychain, tes konektor
- Browser: homepage, mesin pencari, JavaScript, user-agent custom, search endpoint + API key sendiri
- Izin iOS maksimal: mic, speech, notifikasi, lokasi, kontak, kalender, reminder, foto, kamera
  (HealthKit/push/iCloud butuh entitlement berbayar, sengaja tidak dimasukkan agar sideload gratis tidak gagal)
- Mendalam: top_k, min_p, repetition penalty, logit bias, response format JSON schema, tool_choice,
  parallel tool calls, header/skema auth custom, OpenAI-Organization/Project, context window,
  strategi pemotongan, auto-ringkas, mode rencana, self-check, verbosity, bahasa jawaban,
  auto-simpan memori, gaya bubble, kerapatan pesan, pengingat refresh AltStore 6 hari
- System full akses: override system prompt total, toggle injeksi waktu/memori/tools,
  pratinjau prompt final, status Keychain, sandbox, payload debug
- URL scheme `mandyagent://chat?q=...` untuk Shortcuts

**Data milikmu**
- Semua di `Files > Di iPhone Saya > MandyAgent`: `settings.json`, `chats/`, `AgentWorkspace/`
- Export/import cadangan JSON, statistik, hapus/reset

> Batas jujur: iOS mengurung setiap aplikasi di sandbox-nya. Tanpa jailbreak tidak ada
> aplikasi yang bisa mengakses sistem iOS di luar izinnya — itu batas Apple.
> Di dalam batas itu, aplikasi ini memberi akses maksimum: files, foto, mic, speech,
> notifikasi, clipboard, URL scheme, jaringan lokal (Ollama), dan HTTP bebas.

## Cara build IPA (tanpa Mac)

Kamu tidak punya Mac, jadi build dilakukan GitHub Actions (gratis):

1. Buat repo GitHub baru (private boleh), upload isi folder ini.
2. Buka tab **Actions** → workflow **Build IPA** → **Run workflow**
   (atau push ke `main`, workflow jalan otomatis).
3. Setelah selesai (~3–5 menit), unduh artifact **MandyAgent-unsigned-ipa**,
   ekstrak, dapat `MandyAgent-unsigned.ipa`.
4. Install ke iPhone lewat **AltStore / SideStore** seperti biasa
   (IPA akan di-resign dengan Apple ID kamu; akun gratis = refresh tiap 7 hari).

Punya Mac? Jalankan `./build-ipa.sh` (butuh Xcode + `brew install xcodegen`).

## Cara pakai pertama kali

1. Buka aplikasi → ikon gear → **Provider & API key**.
2. Pilih profil (mis. OpenRouter/Gemini/Claude), isi **API key**, pastikan **model** benar
   (atau tekan "Ambil daftar model dari provider"), lalu **Tes koneksi**.
3. Geser profil → **Pakai** untuk mengaktifkannya.
4. Atur **Persona & system prompt** sesukamu, lalu mulai chat.

## Struktur kode

```
MandyAgent/
  App/       entry point
  Models/    ProviderProfile, Persona, AppSettings, Chat/Message
  Services/  LLMClient (SSE 3 provider), PayloadBuilder, AppStore (agent loop),
             KeychainStore, PersistenceStore, SpeechService
  Tools/     LocalTools + kalkulator recursive-descent
  Views/     RootSplitView, ChatThreadView, ComposerView, MarkdownView, SettingsView
project.yml            definisi project XcodeGen (nol dependensi SPM)
.github/workflows/     build IPA unsigned di macOS runner
build-ipa.sh           build lokal di Mac
```

SwiftUI iOS 17+, nol dependensi eksternal. Bundle ID `com.bayybays.mandyagent`
(ganti di `project.yml` bila perlu).
