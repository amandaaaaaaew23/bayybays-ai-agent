import Foundation
import Darwin
import UIKit
import UserNotifications
import CoreLocation
import Contacts
import EventKit

struct ToolSpec: Identifiable {
    var id: String { name }
    let name: String
    let label: String
    let description: String
    let parametersJSON: String   // JSON Schema
    let isMutating: Bool         // butuh konfirmasi user (bisa dimatikan di Settings)
}

struct ToolContext {
    var outputLimit: Int = 16000
    var timeoutSeconds: Double = 20
    var connectors: [ConnectorProfile] = []
    /// Ronde 23: token draft editor untuk tes sebelum Simpan (tidak persisten).
    var connectorTokenOverrides: [UUID: String] = [:]
    var searchEngine: String = "duckduckgo"
    var searchEndpoint: String = ""
    var blockPrivateHosts: Bool = true
    var maxFetchKB: Int = 512
    var webUserAgent: String = ""
    var customJSTools: [CustomJSTool] = []
    /// (action: "save"|"list"|"delete", text) -> hasil
    var memoryHandler: @MainActor (String, String) -> String = { _, _ in "Memori tidak tersedia." }
    var memoryV3Handler: (@MainActor ([String: Any]) -> String)? = nil
    var shellHandler: (@MainActor (String) async -> (String, Bool))? = nil
    var pcToolHandler: (@MainActor (String, [String: Any]) async throws -> String)? = nil
    var browserToolHandler: (@MainActor (String, [String: Any]) async -> (String, Bool))? = nil
    /// Job lokal aplikasi (AutomationService): (namaTool, args) -> (hasil, isError)
    var jobToolHandler: (@MainActor (String, [String: Any]) -> (String, Bool))? = nil
}

enum LocalTools {
    // Sesi MCP outbound: cache terbatas per konektor (maks 8, TTL 15 mnt),
    // id monoton, handshake initialize + notifications/initialized.
    // Ronde 23: key = UUID konektor (bukan nama) + fingerprint
    // endpoint/auth/token; rename/reuse nama tidak mewarisi sesi lama.
    final class MCPSessionBox: @unchecked Sendable {
        private let lock = NSLock()
        private var seq = 0
        // RONDE107_MCP_CLIENT_INTEROP: versi protokol hasil
        // negosiasi initialize ikut disimpan per sesi; header
        // MCP-Protocol-Version request berikutnya wajib versi itu.
        private var sessions: [String: (sessionId: String, at: Date, fingerprint: String, protocolVersion: String)] = [:]
        func nextId() -> String {
            lock.lock(); defer { lock.unlock() }
            seq += 1
            return "bays-rpc-\(seq)"
        }
        func session(for key: String, fingerprint: String) -> String? {
            lock.lock(); defer { lock.unlock() }
            guard let entry = sessions[key], entry.fingerprint == fingerprint,
                  Date().timeIntervalSince(entry.at) < 900 else {
                sessions.removeValue(forKey: key)
                return nil
            }
            return entry.sessionId
        }
        func store(_ sessionId: String, for key: String, fingerprint: String,
                   protocolVersion: String = "") {
            // RONDE32_C5_MCP_SESSION_ID_VALIDATED: id sesi dari server
            // tak tepercaya; bentuk tak valid disimpan sebagai ""
            // (stateless), tidak pernah dikirim balik sebagai header.
            let sessionId = LocalTools.isValidMCPSessionId(sessionId) ? sessionId : ""
            lock.lock(); defer { lock.unlock() }
            if sessions.count >= 8, sessions[key] == nil,
               let oldest = sessions.min(by: { $0.value.at < $1.value.at })?.key {
                sessions.removeValue(forKey: oldest)
            }
            sessions[key] = (sessionId, Date(), fingerprint, protocolVersion)
        }
        /// Versi protokol negosiasi sesi (nil bila tak ada/kedaluwarsa).
        func protocolVersion(for key: String, fingerprint: String) -> String? {
            lock.lock(); defer { lock.unlock() }
            guard let entry = sessions[key], entry.fingerprint == fingerprint,
                  Date().timeIntervalSince(entry.at) < 900,
                  !entry.protocolVersion.isEmpty else { return nil }
            return entry.protocolVersion
        }
        func clear(_ key: String) {
            lock.lock(); sessions.removeValue(forKey: key); lock.unlock()
        }
        func clearConnector(_ id: UUID) { clear(id.uuidString) }
        func clearAll() {
            lock.lock(); sessions.removeAll(); lock.unlock()
        }
        func hasSessionRecord(_ key: String, fingerprint: String) -> Bool {
            lock.lock(); defer { lock.unlock() }
            guard let entry = sessions[key], entry.fingerprint == fingerprint else {
                sessions.removeValue(forKey: key)
                return false
            }
            return true
        }
    }
    static let mcpSessions = MCPSessionBox()

    /// RONDE32_C5_MCP_SESSION_ID_VALIDATED: session-id MCP wajib
    /// 1-256 char visible-ASCII aman header, tanpa "{{"/"}}"/spasi/
    /// kontrol. Menutup injeksi {{SECRET:...}} lewat Mcp-Session-Id
    /// yang sebelumnya ikut ter-resolve sebagai sentinel header.
    static func isValidMCPSessionId(_ raw: String) -> Bool {
        guard !raw.isEmpty, raw.count <= 256,
              !raw.contains("{{"), !raw.contains("}}") else { return false }
        return raw.unicodeScalars.allSatisfy {
            (0x21...0x7E).contains(Int($0.value))
                && $0.value != 0x22 && $0.value != 0x5C
        }
    }

    static let all: [ToolSpec] = [
        ToolSpec(name: "get_datetime", label: "Tanggal & waktu",
                 description: "Tanggal, jam, dan zona waktu perangkat saat ini.",
                 parametersJSON: #"{"type":"object","properties":{}}"#, isMutating: false),
        ToolSpec(name: "app_knowledge", label: "Panduan & fitur bays.Ai",
                 description: "Baca dokumentasi referensi resmi aplikasi bays.Ai v3 (identitas, model, browser Mises, MCP, Remote Test bays, Latar Belakang/Dynamic Island, PC Ubuntu daemon/VM, terminal/JS, memori, backup AltStore, jalur pengaturan). topic opsional: overview|pc|browser|mcp|remote|terminal|memory|backup|tools|all.",
                 parametersJSON: #"{"type":"object","properties":{"topic":{"type":"string"}}}"#, isMutating: false),
        ToolSpec(name: "app_control", label: "Kontrol aplikasi bays.Ai",
                 description: "Kontrol & custom aplikasi bays.Ai sendiri. action: get_state|set_theme|set_navbar|set_model|set_persona|set_system_prompt|set_privacy|set_agent_limits|toggle_tool|create_skill|edit_skill|create_js_tool|edit_js_tool|set_voice|set_avatar|mcp_enable|mcp_disable|mcp_status|open_page|self_analyze. get_state juga mengekspos suara (STT/TTS engine, bahasa) + avatar + status MCP. set_voice: stt_mode onDevice|groqWhisper|geminiAudio, tts_mode onDevice|geminiTTS|openAITTS, language, number=rate, pitch, enabled=autoSpeak. set_avatar: enabled=tampil di header, preset orb|visor|minimal, hex, number=ukuran. mcp_enable menyalakan MCP Server Inbound loopback (token Keychain dibuat bila belum ada, tidak ditampilkan; LAN tetap opt-in manual user). Setelah create_js_tool, panggil tool baru itu sendiri untuk mengujinya. API key/token tidak pernah dibaca.",
                 parametersJSON: #"{"type":"object","properties":{"action":{"type":"string"},"value":{"type":"string"},"name":{"type":"string"},"hex":{"type":"string"},"preset":{"type":"string"},"instruction":{"type":"string"},"code":{"type":"string"},"description":{"type":"string"},"emoji":{"type":"string"},"enabled":{"type":"boolean"},"number":{"type":"number"},"stt_mode":{"type":"string"},"tts_mode":{"type":"string"},"language":{"type":"string"},"pitch":{"type":"number"},"voice":{"type":"string"}},"required":["action"]}"#, isMutating: true),
        ToolSpec(name: "agent_plan", label: "Koordinasi & rencana agent",
                 description: "action: plan|update|handoff|execute. execute = Muse Coordination NYATA: subtasks [{id,title,task,profile,depends_on:[id]}] atau [{id,title,tool,tool_args}] maks 5, dijalankan runtime per gelombang dependensi (paralel hanya tool read-only), hasil digabung termasuk kegagalan parsial. Pakai execute untuk tugas kompleks multi-bagian, bukan sekadar daftar rencana. profile: coder|researcher|browser|data|security|writer. verify=true menambah subtask verifikator cross-agent terhadap goal/criteria. Checkpoint persisten otomatis; lanjutkan via agent_checkpoint.",
                 parametersJSON: #"{"type":"object","properties":{"action":{"type":"string"},"goal":{"type":"string"},"subtasks":{"type":"array","items":{"type":"object"}},"todos":{"type":"array","items":{"type":"string"}},"todo_id":{"type":"string"},"status":{"type":"string"},"note":{"type":"string"},"reason":{"type":"string"},"verify":{"type":"boolean"},"criteria":{"type":"string"}},"required":["action"]}"#, isMutating: false),
        ToolSpec(name: "website_build", label: "Website builder + live preview",
                 description: "Buat/edit website NYATA multi-file di workspace websites/<project>/ lalu preview dibuka. action: build|export|list. build: project (slug), files [{path,content}] wajib index.html, boleh style.css/script.js/file lain (html/css/js/json/svg/txt/md, maks 20 file). Atau shortcut html+css+js string. export: zip proyek. Pakai tool ini setiap user minta website/landing page, jangan hanya menampilkan kode di chat.",
                 parametersJSON: #"{"type":"object","properties":{"action":{"type":"string"},"project":{"type":"string"},"files":{"type":"array","items":{"type":"object"}},"html":{"type":"string"},"css":{"type":"string"},"js":{"type":"string"}},"required":["action"]}"#, isMutating: true),
        ToolSpec(name: "local_ai", label: "AI lokal on-device",
                 description: "Inferensi lokal offline NaturalLanguage Apple, tanpa jaringan/model eksternal. action: summarize|keywords|similarity|sentiment|status. text untuk summarize/keywords/sentiment; text+text_b untuk similarity. Routing hybrid: privasi/offline/ringkas-cepat pakai ini; tugas kompleks generatif pakai model eksternal.",
                 parametersJSON: #"{"type":"object","properties":{"action":{"type":"string"},"text":{"type":"string"},"text_b":{"type":"string"},"max_sentences":{"type":"number"}},"required":["action"]}"#, isMutating: false),
        ToolSpec(name: "image_generate", label: "Generate gambar (provider)",
                 description: "Generate gambar via provider OpenAI-compatible yang API key-nya diatur user (Keychain). Tanpa API key hasilnya unavailable jujur, jangan klaim gambar dibuat. prompt wajib, size opsional mis 1024x1024.",
                 parametersJSON: #"{"type":"object","properties":{"prompt":{"type":"string"},"size":{"type":"string"}},"required":["prompt"]}"#, isMutating: true),
        ToolSpec(name: "agent_checkpoint", label: "Checkpoint & resume koordinasi",
                 description: "action: list|resume|clear. Koordinasi agent_plan execute menyimpan checkpoint persisten otomatis; resume melanjutkan subtask belum selesai dari checkpoint terakhir (atau id) tanpa mengulang yang sukses. Pakai saat user minta lanjutkan pekerjaan sebelumnya.",
                 parametersJSON: #"{"type":"object","properties":{"action":{"type":"string"},"id":{"type":"string"},"verify":{"type":"boolean"}},"required":["action"]}"#, isMutating: false),
        ToolSpec(name: "agent_history", label: "Riwayat eksekusi agent",
                 description: "Riwayat eksekusi koordinasi persisten: tujuan, tool, sukses/gagal, error ringkas. limit opsional maks 50.",
                 parametersJSON: #"{"type":"object","properties":{"limit":{"type":"number"}}}"#, isMutating: false),
        ToolSpec(name: "agent_skill", label: "Skill/workflow reusable",
                 description: "action: save|list|run. save: name + subtasks/todos seperti agent_plan execute + goal/description, tersimpan persisten. run: name (+goal override) menjalankan workflow tersimpan lewat koordinasi nyata.",
                 parametersJSON: #"{"type":"object","properties":{"action":{"type":"string"},"name":{"type":"string"},"goal":{"type":"string"},"description":{"type":"string"},"subtasks":{"type":"array","items":{"type":"object"}},"todos":{"type":"array","items":{"type":"string"}}},"required":["action"]}"#, isMutating: false),
        ToolSpec(name: "tool_catalog", label: "Katalog tool dinamis",
                 description: "Daftar tool tersedia + parameter ringkas agar memilih tool berdasarkan tugas. query opsional untuk filter. Tool [inti] selalu tersedia.",
                 parametersJSON: #"{"type":"object","properties":{"query":{"type":"string"}}}"#, isMutating: false),
        ToolSpec(name: "subagent_run", label: "Subagent spesialis",
                 description: "Jalankan subagent spesialis ringan dengan SOUL + subset tools sendiri. profile: coder|researcher|browser|data|security|writer|benchmark. task = tugas lengkap mandiri. Hasil subagent kembali sebagai laporan; verifikasi sebelum dipakai.",
                 parametersJSON: #"{\"type\":\"object\",\"properties\":{\"profile\":{\"type\":\"string\"},\"task\":{\"type\":\"string\"}},\"required\":[\"task\"]}"#, isMutating: false),
        ToolSpec(name: "task_graph", label: "Task graph DAG",
                 description: "Jalankan DAG maks 6 node depth1: node paralel maks2 stateless, browser serial. nodes: [{id,title,profile,task,depends_on,browser}]. Output schema tiap node terverifikasi.",
                 parametersJSON: #"{\"type\":\"object\",\"properties\":{\"nodes\":{\"type\":\"array\"}},\"required\":[\"nodes\"]}"#, isMutating: false),
        ToolSpec(name: "task_graph_v3", label: "Task graph V3 dinamis",
                 description: "Graf dinamis CoreV3 tanpa caps kaku: node mengembang selama bukti maju (ΔE>0), sub-agen ter-scope SOUL+allowlist, browser serial/governor fisik. nodes: [{id,title,profile,task,depends_on,browser}]. Pakai untuk pekerjaan kompleks multi-langkah.",
                 parametersJSON: #"{\"type\":\"object\",\"properties\":{\"nodes\":{\"type\":\"array\"}},\"required\":[\"nodes\"]}"#, isMutating: false),
        ToolSpec(name: "benchmark_apex12", label: "Benchmark Apex12",
                 description: "Benchmark Apex12 CoreV3: 12 kasus penerimaan, PASS/FAIL/ms + skor berbobot penalti duplikat. Pakai saat diminta benchmark Apex/skor kecanggihan.",
                 parametersJSON: #"{\"type\":\"object\",\"properties\":{}}"#, isMutating: false),
        ToolSpec(name: "benchmark_core6", label: "Benchmark core6",
                 description: "Jalankan benchmark core6 nyata: hitung, file, plugin JS, browser HN, diskusi Gemini 2 putaran, memori. Mengembalikan PASS/FAIL/ms tiap kasus + skor. Pakai saat user minta benchmark/skor/tes menyeluruh.",
                 parametersJSON: #"{\"type\":\"object\",\"properties\":{}}"#, isMutating: false),
        ToolSpec(name: "calculator", label: "Kalkulator",
                 description: "Hitung ekspresi matematika. Mendukung + - * / % ^ kurung, sqrt, sin, cos, tan, log, ln, abs, pi, e.",
                 parametersJSON: #"{"type":"object","properties":{"expression":{"type":"string"}},"required":["expression"]}"#, isMutating: false),
        ToolSpec(name: "web_fetch", label: "Ambil halaman web",
                 description: "Ambil isi URL https dan kembalikan sebagai teks bersih (tanpa HTML).",
                 parametersJSON: #"{"type":"object","properties":{"url":{"type":"string"}},"required":["url"]}"#, isMutating: false),
        ToolSpec(name: "http_request", label: "HTTP request bebas",
                 description: "Request HTTP/HTTPS bebas: method, url, headers (objek), body (string). Untuk API apa pun.",
                 parametersJSON: #"{"type":"object","properties":{"method":{"type":"string"},"url":{"type":"string"},"headers":{"type":"object"},"body":{"type":"string"}},"required":["url"]}"#, isMutating: true),
        ToolSpec(name: "memory", label: "Memori jangka panjang",
                 description: "Kelola memori 5 lapis tentang user. action: save|list|search|delete. category opsional: fact|person|project|preference|episode. sensitivity opsional: public|personal|secret — kosongkan untuk fakta biasa (default ikut chat); secret HANYA untuk kredensial mentah, bukan fakta proyek/pribadi biasa (label secret mengunci recall). pinned opsional: boolean.",
                 parametersJSON: #"{"type":"object","properties":{"action":{"type":"string"},"text":{"type":"string"},"category":{"type":"string"},"sensitivity":{"type":"string"},"pinned":{"type":"boolean"}},"required":["action"]}"#, isMutating: true),
        ToolSpec(name: "file_list", label: "Lihat file workspace",
                 description: "Daftar file di workspace agent (Documents/bays/AgentWorkspace).",
                 parametersJSON: #"{"type":"object","properties":{"path":{"type":"string"}}}"#, isMutating: false),
        ToolSpec(name: "file_read", label: "Baca file workspace",
                 description: "Baca file teks di workspace agent. path relatif dari workspace.",
                 parametersJSON: #"{"type":"object","properties":{"path":{"type":"string"}},"required":["path"]}"#, isMutating: false),
        ToolSpec(name: "file_write", label: "Tulis file workspace",
                 description: "Tulis/timpa file teks di workspace agent. path relatif dari workspace.",
                 parametersJSON: #"{"type":"object","properties":{"path":{"type":"string"},"content":{"type":"string"}},"required":["path","content"]}"#, isMutating: true),
        ToolSpec(name: "clipboard_read", label: "Baca clipboard",
                 description: "Baca teks dari clipboard iPhone saat ini (meminta izin user bila konfirmasi mutasi aktif).",
                 parametersJSON: #"{"type":"object","properties":{}}"#, isMutating: true),
        ToolSpec(name: "clipboard_write", label: "Tulis clipboard",
                 description: "Salin teks ke clipboard iPhone.",
                 parametersJSON: #"{"type":"object","properties":{"text":{"type":"string"}},"required":["text"]}"#, isMutating: true),
        ToolSpec(name: "open_url", label: "Buka URL / aplikasi",
                 description: "Buka URL atau URL scheme aplikasi lain di iPhone (mis. https://..., whatsapp://, shortcuts://).",
                 parametersJSON: #"{"type":"object","properties":{"url":{"type":"string"}},"required":["url"]}"#, isMutating: true),
        ToolSpec(name: "notify", label: "Notifikasi lokal",
                 description: "Jadwalkan notifikasi lokal. delay_seconds 0 = sekarang.",
                 parametersJSON: #"{"type":"object","properties":{"title":{"type":"string"},"body":{"type":"string"},"delay_seconds":{"type":"number"}},"required":["title"]}"#, isMutating: true),
        ToolSpec(name: "device_info", label: "Info perangkat",
                 description: "Model iPhone, versi iOS, baterai, sisa storage.",
                 parametersJSON: #"{"type":"object","properties":{}}"#, isMutating: false),
        ToolSpec(name: "job_create", label: "Buat job lokal aplikasi",
                 description: "Buat job/automation lokal in-app (jalan saat app aktif/dibuka, bukan cron 24/7 PC). name wajib; trigger_kind: interval|daily|onLaunch|manual; interval_minutes untuk interval; daily_hour+daily_minute untuk daily; action_kind: agentPrompt|shellCommand|jsCode|toolCall; payload = prompt/perintah/kode/JSON argumen tool; tool_name untuk toolCall; wake_gate_js opsional = JS lokal, LLM/aksi hanya jalan bila return true; enabled & notify_on_finish opsional.",
                 parametersJSON: #"{"type":"object","properties":{"name":{"type":"string"},"trigger_kind":{"type":"string"},"interval_minutes":{"type":"number"},"daily_hour":{"type":"number"},"daily_minute":{"type":"number"},"action_kind":{"type":"string"},"tool_name":{"type":"string"},"payload":{"type":"string"},"enabled":{"type":"boolean"},"notify_on_finish":{"type":"boolean"},"wake_gate_js":{"type":"string"}},"required":["name"]}"#, isMutating: true),
        ToolSpec(name: "job_list", label: "Daftar job lokal aplikasi",
                 description: "Daftar semua job/automation lokal in-app beserta id, trigger, aksi, status aktif, dan hasil terakhir.",
                 parametersJSON: #"{"type":"object","properties":{}}"#, isMutating: false),
        ToolSpec(name: "job_delete", label: "Hapus job lokal aplikasi",
                 description: "Hapus job lokal in-app berdasarkan id (dari job_list) atau name persis.",
                 parametersJSON: #"{"type":"object","properties":{"id":{"type":"string"},"name":{"type":"string"}}}"#, isMutating: true),
        ToolSpec(name: "connector_request", label: "Panggil konektor",
                 description: "Panggil konektor yang SUDAH diatur user dengan token/URL nyata (GitHub, Telegram, Discord, Notion, API custom). Preset berstatus belum diatur tidak boleh dipanggil. connector = nama konektor, path relatif, method, body JSON string.",
                 parametersJSON: #"{"type":"object","properties":{"connector":{"type":"string"},"method":{"type":"string"},"path":{"type":"string"},"body":{"type":"string"}},"required":["connector","path"]}"#, isMutating: true),
        ToolSpec(name: "mcp_call", label: "Panggil MCP server",
                 description: "JSON-RPC ke konektor MCP: method tools/list atau tools/call dengan params objek JSON.",
                 parametersJSON: #"{"type":"object","properties":{"connector":{"type":"string"},"method":{"type":"string"},"params":{"type":"object"}},"required":["connector","method"]}"#, isMutating: true),
        ToolSpec(name: "web_search", label: "Cari di web",
                 description: "Cari di web lewat endpoint search atau mesin pencari yang diatur user.",
                 parametersJSON: #"{"type":"object","properties":{"query":{"type":"string"}},"required":["query"]}"#, isMutating: false),
        ToolSpec(name: "browser_open", label: "Buka browser dalam aplikasi",
                 description: "Buka URL di browser bawaan aplikasi agar user bisa melihatnya langsung.",
                 parametersJSON: #"{"type":"object","properties":{"url":{"type":"string"}},"required":["url"]}"#, isMutating: false),
        ToolSpec(name: "browser_navigate", label: "Browser: Buka URL / Cari",
                 description: "Navigasi tab browser ke URL/pencarian, tunggu siap, kembalikan snapshot DOM terstruktur dengan ref elemen e1,e2.. pada revisi rN. Pakai ref itu untuk klik/ketik. LOGIN: pakai browser_login (Vault Login) agar agent login sendiri; navigasi manual+Ambil Alih hanya bila vault kosong/2FA/CAPTCHA. Jangan minta password di chat. Sesi cookie persisten antar tugas.",
                 parametersJSON: #"{"type":"object","properties":{"url":{"type":"string"},"new_tab":{"type":"boolean"},"show_browser":{"type":"boolean"},"wait_ms":{"type":"number"}},"required":["url"]}"#, isMutating: false),
        ToolSpec(name: "browser_login", label: "Browser: Login otomatis (Vault)",
                 description: "Login otomatis ke situs memakai kredensial yang user simpan sekali di Vault Login (Keychain). Isi domain persis (mis. github.com) atau url login https host yang sama. Agent tidak pernah melihat/menerima password; autofill native sesudah persetujuan user (atau aturan auto-approve eksplisit user). Bila vault kosong, arahkan user menyimpan di Website & AI Lokal > Vault Login, jangan minta password di chat. 2FA/CAPTCHA berhenti minta Ambil Alih hanya langkah itu. Sesudah LOGIN_OK lanjutkan tugas asal otomatis.",
                 parametersJSON: #"{\"type\":\"object\",\"properties\":{\"domain\":{\"type\":\"string\"},\"url\":{\"type\":\"string\"},\"tab_id\":{\"type\":\"string\"}}}"#, isMutating: true),
        ToolSpec(name: "browser_read_dom", label: "Browser: Baca DOM & Elemen",
                 description: "Snapshot halaman aktif: CHAT_MESSAGES/MAIN_CONTENT berisi teks konten utama & blok pesan chat terakhir (untuk membaca balasan AI/artikel), plus elemen interaktif ber-ref e1,e2.. revisi rN. mode=read untuk teks penuh. Panggil ulang setelah halaman berubah.",
                 parametersJSON: #"{"type":"object","properties":{"mode":{"type":"string"},"selector":{"type":"string"},"tab_id":{"type":"string"},"max_chars":{"type":"number"}}}"#, isMutating: false),
        ToolSpec(name: "browser_click", label: "Browser: Klik Elemen",
                 description: "Klik elemen berdasarkan ref (e1.. dari snapshot terbaru), atau selector/text/index. Hasil menyertakan verify url_changed/dom_changed + diff.",
                 parametersJSON: #"{"type":"object","properties":{"ref":{"type":"string"},"index":{"type":"number"},"selector":{"type":"string"},"text":{"type":"string"},"x":{"type":"number"},"y":{"type":"number"},"tab_id":{"type":"string"}}}"#, isMutating: true),
        ToolSpec(name: "browser_type", label: "Browser: Ketik ke Input",
                 description: "Ketik ke input berdasarkan ref snapshot terbaru (atau selector/index). submit=true Enter. Field password diblokir, minta Ambil Alih.",
                 parametersJSON: #"{"type":"object","properties":{"text":{"type":"string"},"ref":{"type":"string"},"index":{"type":"number"},"selector":{"type":"string"},"submit":{"type":"boolean"},"clear":{"type":"boolean"},"tab_id":{"type":"string"}},"required":["text"]}"#, isMutating: true),
        ToolSpec(name: "browser_snapshot", label: "Browser: Snapshot DOM ber-ref",
                 description: "Ambil snapshot terbaru: teks konten utama/blok pesan chat + ref elemen untuk aksi berikutnya.",
                 parametersJSON: #"{"type":"object","properties":{"tab_id":{"type":"string"},"max_chars":{"type":"number"}}}"#, isMutating: false),
        ToolSpec(name: "browser_wait", label: "Browser: Tunggu konten",
                 description: "Tunggu di dalam aplikasi (tanpa membakar iterasi model) sampai teks muncul (text), teks hilang (absent_text), selector muncul, indikator streaming/berhenti hilang, atau konten halaman berubah & stabil. timeout_seconds maks 120. Setelah kirim pesan ke situs chat, WAJIB pakai ini sebelum membaca balasan. Kembalikan snapshot terbaru.",
                 parametersJSON: #"{\"type\":\"object\",\"properties\":{\"text\":{\"type\":\"string\"},\"absent_text\":{\"type\":\"string\"},\"selector\":{\"type\":\"string\"},\"timeout_seconds\":{\"type\":\"number\"},\"stable_ms\":{\"type\":\"number\"},\"tab_id\":{\"type\":\"string\"}}}"#, isMutating: false),
        ToolSpec(name: "browser_find", label: "Browser: Cari elemen/teks",
                 description: "Cari teks/elemen di halaman, kembalikan ref yang cocok.",
                 parametersJSON: #"{"type":"object","properties":{"query":{"type":"string"},"text":{"type":"string"},"tab_id":{"type":"string"}}}"#, isMutating: false),
        ToolSpec(name: "browser_select", label: "Browser: Pilih dropdown",
                 description: "Pilih opsi dropdown berdasarkan ref + value/text opsi.",
                 parametersJSON: #"{"type":"object","properties":{"ref":{"type":"string"},"value":{"type":"string"},"text":{"type":"string"},"tab_id":{"type":"string"}}}"#, isMutating: true),
        ToolSpec(name: "browser_fill_form", label: "Browser: Isi form",
                 description: "Isi beberapa field form sekaligus berdasarkan ref. fields: objek ref->nilai.",
                 parametersJSON: #"{"type":"object","properties":{"fields":{"type":"object"},"submit_ref":{"type":"string"},"tab_id":{"type":"string"}}}"#, isMutating: true),
        ToolSpec(name: "browser_scroll", label: "Browser: Gulir Halaman",
                 description: "Gulir tab browser aktif. direction: down | up | top | bottom. amount dalam piksel (default 520).",
                 parametersJSON: #"{"type":"object","properties":{"direction":{"type":"string"},"amount":{"type":"number"},"tab_id":{"type":"string"}}}"#, isMutating: false),
        ToolSpec(name: "browser_screenshot", label: "Browser: Tangkapan Layar",
                 description: "Ambil screenshot visual dari tab browser aktif dan simpan ke workspace sebagai browser_snapshot.jpg.",
                 parametersJSON: #"{"type":"object","properties":{"tab_id":{"type":"string"}}}"#, isMutating: false),
        ToolSpec(name: "browser_chat_turn", label: "Browser: Satu Putaran Chat AI",
                 description: "MACRO 1 iterasi untuk diskusi situs chat AI (Gemini/ChatGPT/Claude dll): analisis state, ketik pesan, submit idempoten (anti pesan ganda), tunggu streaming selesai multi-sinyal, ekstrak teks balasan nyata, verifikasi balasan berubah dari baseline. Gagal = hipotesis sebab + strategi alternatif otomatis (ref snapshot, wait ulang) tanpa kirim ulang. Hasil memuat keputusan+alasan+bukti dan REPLY. Pakai ini untuk tiap putaran diskusi, bukan browser_type+browser_wait+browser_read_dom terpisah.",
                 parametersJSON: #"{"type":"object","properties":{"text":{"type":"string"},"ref":{"type":"string"},"goal":{"type":"string"},"timeout_seconds":{"type":"number"},"tab_id":{"type":"string"}},"required":["text"]}"#, isMutating: true),
        ToolSpec(name: "browser_tabs", label: "Browser: Kelola Tab",
                 description: "Kelola multi-tab browser. action: list | new | switch | close. tab_id untuk switch/close, url untuk new.",
                 parametersJSON: #"{"type":"object","properties":{"action":{"type":"string"},"tab_id":{"type":"string"},"url":{"type":"string"}},"required":["action"]}"#, isMutating: true),
        ToolSpec(name: "location_current", label: "Lokasi saat ini",
                 description: "Koordinat GPS iPhone saat ini (butuh izin lokasi).",
                 parametersJSON: #"{"type":"object","properties":{}}"#, isMutating: false),
        ToolSpec(name: "contacts_search", label: "Cari kontak",
                 description: "Cari kontak iPhone berdasarkan nama (butuh izin kontak).",
                 parametersJSON: #"{"type":"object","properties":{"query":{"type":"string"}},"required":["query"]}"#, isMutating: false),
        ToolSpec(name: "calendar_events", label: "Lihat kalender",
                 description: "Acara kalender N hari ke depan (butuh izin kalender).",
                 parametersJSON: #"{"type":"object","properties":{"days":{"type":"number"}}}"#, isMutating: false),
        ToolSpec(name: "calendar_create", label: "Buat acara kalender",
                 description: "Buat acara. start_iso format ISO8601 (mis. 2026-12-18T09:00:00+07:00 atau 2026-12-18T09:00), duration_minutes bawaan 60.",
                 parametersJSON: #"{"type":"object","properties":{"title":{"type":"string"},"start_iso":{"type":"string"},"duration_minutes":{"type":"number"},"notes":{"type":"string"}},"required":["title","start_iso"]}"#, isMutating: true),
        ToolSpec(name: "reminder_create", label: "Buat pengingat",
                 description: "Buat reminder iOS. due_iso opsional format ISO8601.",
                 parametersJSON: #"{"type":"object","properties":{"title":{"type":"string"},"due_iso":{"type":"string"}},"required":["title"]}"#, isMutating: true),
        // v2: Terminal & JS Lokal
        ToolSpec(name: "shell_exec", label: "Terminal mini-shell lokal",
                 description: "Jalankan perintah mini-shell di workspace sandbox iPhone (ls, tree, cat, grep, find, jq, sha256, base64, curl, pipe |, redirect >).",
                 parametersJSON: #"{"type":"object","properties":{"command":{"type":"string"}},"required":["command"]}"#, isMutating: true),
        ToolSpec(name: "js_eval", label: "Evaluasi JavaScript lokal",
                 description: "Jalankan kode JavaScript (JavaScriptCore) di iPhone dengan objek fs (list/read/write/exists), http (get/post), crypto (sha256/base64Encode), dan console.log.",
                 parametersJSON: #"{"type":"object","properties":{"code":{"type":"string"}},"required":["code"]}"#, isMutating: true),
        // v2: Remote PC Ubuntu & VM
        ToolSpec(name: "pc_list", label: "Daftar PC Ubuntu",
                 description: "Lihat daftar PC Ubuntu jarak jauh milik user beserta ID, nama, dan status koneksi.",
                 parametersJSON: #"{"type":"object","properties":{}}"#, isMutating: false),
        ToolSpec(name: "pc_status", label: "Status PC Ubuntu",
                 description: "Ambil metrik CPU, RAM, Disk, Load, Uptime, dan proses teratas dari PC Ubuntu jarak jauh. pc opsional (nama atau ID PC).",
                 parametersJSON: #"{"type":"object","properties":{"pc":{"type":"string"}}}"#, isMutating: false),
        ToolSpec(name: "pc_exec", label: "Eksekusi perintah di PC Ubuntu",
                 description: "Jalankan perintah bash non-interaktif di PC Ubuntu jarak jauh (wajib disetujui user di HP). Hanya untuk tugas di PC Ubuntu, bukan lokal iPhone.",
                 parametersJSON: #"{"type":"object","properties":{"pc":{"type":"string"},"command":{"type":"string"},"cwd":{"type":"string"},"timeout_sec":{"type":"number"}},"required":["command"]}"#, isMutating: true),
        ToolSpec(name: "pc_file", label: "Kelola file PC Ubuntu",
                 description: "Operasi file di PC Ubuntu jarak jauh: op = list | read | write | mkdir | delete.",
                 parametersJSON: #"{"type":"object","properties":{"pc":{"type":"string"},"op":{"type":"string"},"path":{"type":"string"},"content":{"type":"string"}},"required":["op","path"]}"#, isMutating: true),
        ToolSpec(name: "pc_screenshot", label: "Screenshot layar PC Ubuntu",
                 description: "Ambil tangkapan layar desktop PC Ubuntu jarak jauh dan simpan file JPEG ke workspace.",
                 parametersJSON: #"{"type":"object","properties":{"pc":{"type":"string"}}}"#, isMutating: true),
        ToolSpec(name: "vm_list", label: "Daftar VM & Container PC",
                 description: "Lihat daftar instance VM/Container (Incus KVM, Incus LXC, Docker) di PC Ubuntu.",
                 parametersJSON: #"{"type":"object","properties":{"pc":{"type":"string"}}}"#, isMutating: false),
        ToolSpec(name: "vm_action", label: "Kontrol VM / Container",
                 description: "Start, stop, restart, atau delete instance VM/Container di PC Ubuntu.",
                 parametersJSON: #"{"type":"object","properties":{"pc":{"type":"string"},"engine":{"type":"string"},"name":{"type":"string"},"action":{"type":"string"}},"required":["engine","name","action"]}"#, isMutating: true),
        ToolSpec(name: "vm_sandbox_exec", label: "Sandbox VM sekali pakai",
                 description: "Jalankan perintah dalam sandbox VM/Container sekali pakai (buat -> jalankan -> hapus otomatis) di PC Ubuntu.",
                 parametersJSON: #"{"type":"object","properties":{"pc":{"type":"string"},"command":{"type":"string"},"template":{"type":"string"},"airgap":{"type":"boolean"}},"required":["command"]}"#, isMutating: true),
        ToolSpec(name: "gmail_pc", label: "Gmail (via PC Daemon)",
                 description: "Akses Gmail lewat IMAP/SMTP di PC Ubuntu Daemon (App Password). op: recent | search | send.",
                 parametersJSON: #"{"type":"object","properties":{"pc":{"type":"string"},"op":{"type":"string"},"query":{"type":"string"},"to":{"type":"string"},"subject":{"type":"string"},"body":{"type":"string"}},"required":["op"]}"#, isMutating: true),
        ToolSpec(name: "integration_task", label: "Multi-engine157 native",
                 description: "Multi-engine157 native iOS tanpa VM/PC: adapter native (NativeCore otak/kendali)|hermes (HermesMobile157 skill-memory-task pola Hermes)|deepseek (Harness157 tool pipeline pola DeepSeek)|muse (MuseCoordination157 delegasi-evaluasi pola Muse); upstream TIDAK terpasang, kode pihak ketiga tidak dijalankan. remote upstream belum terpasang = unavailable jujur fallback native. operation status|health|toggle|assess|execute|evaluate|checkpoint|echo; assess eksplisit = penilaian NativeCore, execute generik native/deepseek tanpa tool call = unavailable jujur (bukan assess/pipeline-ready berkedok sukses), operation tak dikenal = failed. toggle pakai enabled boolean/string on-off-aktif-nonaktif + readback terverifikasi (native tidak bisa dimatikan, ambigu ditolak tanpa perubahan). operation memory/skill/recall hermes dan orchestrate/evaluate muse eksplisit; execute generik hermes/muse di luar fungsi nyatanya = unavailable jujur. status/health lokal dari health store + alasan skip. Secret hanya native, secret mentah di tool call = BLOCKED 0 eksekusi. Wajib konfirmasi user.",
                 parametersJSON: #"{"type":"object","properties":{"adapter":{"type":"string"},"operation":{"type":"string"},"prompt":{"type":"string"},"enabled":{"type":"boolean"},"timeout_ms":{"type":"number"},"max_attempts":{"type":"number"}},"required":[]}"#, isMutating: true),
    ]

    /// Ronde 29 (A1): konteks izin tool satu pintu. Dipakai merakit
    /// tawaran (PayloadBuilder.enabledTools), parser fallback, dan
    /// dicek baris pertama executor AppStore — bukan tiga daftar beda.
    struct ToolPermissionContext: Sendable {
        var registryNames: Set<String>
        var disabledTools: Set<String>
        var pcTargetMode: String
        /// Union allowedTools skill restrictTools aktif; nil = tidak
        /// ada skill pembatas.
        var skillRestrictedTools: Set<String>?
        /// nil = bukan sub-agen; non-nil (termasuk kosong) = subset
        /// sub-agen yang mengikat, kosong berarti 0 tool.
        var subagentAllowedTools: Set<String>?

        init(settings: AppSettings, activeSkills: [AgentSkill] = [],
             subagentAllowedTools: Set<String>? = nil) {
            registryNames = Set(
                LocalTools.allAvailableSpecs(settings: settings).map(\.name))
            disabledTools = Set(settings.disabledTools)
            pcTargetMode = settings.pcTargetMode
            let restrictingSkills = activeSkills.filter {
                $0.restrictTools && !$0.allowedTools.isEmpty
            }
            skillRestrictedTools = restrictingSkills.isEmpty ? nil
                : Set(restrictingSkills.flatMap(\.allowedTools))
            self.subagentAllowedTools = subagentAllowedTools
        }
    }

    /// Ronde 29 (A1): registry ∩ !disabledTools ∩ phoneOnly
    /// (pc_*/vm_* deny) ∩ skill restrictTools ∩ subagent allowed.
    static func computePermittedToolNames(
        context: ToolPermissionContext
    ) -> Set<String> {
        var names = context.registryNames
        names.subtract(context.disabledTools)
        if context.pcTargetMode == "phoneOnly" {
            names = names.filter { !$0.hasPrefix("pc_") && !$0.hasPrefix("vm_")
                && $0 != "integration_task" }
        }
        if let skillRestricted = context.skillRestrictedTools {
            names.formIntersection(skillRestricted)
        }
        if let subagentAllowed = context.subagentAllowedTools {
            names.formIntersection(subagentAllowed)
        }
        return names
    }

    /// Ronde 29 (A4): mutasi dinamis browser_tabs — list/switch
    /// read-only, open/new/close/reload (dan aksi tak dikenal,
    /// fail-closed) mutasi. Tool lain mengikuti metadata spec.
    static func isMutatingTool(name: String, argumentsJSON: String,
                               settings: AppSettings? = nil) -> Bool {
        if name == "browser_tabs" {
            if case .success(let args) = parseArguments(argumentsJSON) {
                let action = (args["action"] as? String ?? "").lowercased()
                return !(action == "list" || action == "switch")
            }
            return true
        }
        return spec(name, settings: settings)?.isMutating ?? false
    }

    static func allAvailableSpecs(settings: AppSettings) -> [ToolSpec] {
        var list = all
        var seen = Set(list.map(\.name))
        for custom in settings.customJSTools where custom.enabled && settings.jsPluginsEnabled {
            let spec = custom.toToolSpec()
            if !seen.contains(spec.name) {
                list.append(spec)
                seen.insert(spec.name)
            }
        }
        var exposedMCP = 0
        for conn in settings.connectors where conn.isConfiguredWithStoredToken && conn.kind == .mcp && conn.exposeMCPToolsToAgent {
            for mcpTool in conn.discoveredTools where mcpTool.enabled {
                if exposedMCP >= ConnectorLimits.maxExposedToolsGlobal { break }
                let spec = mcpTool.toToolSpec()
                if !seen.contains(spec.name) {
                    list.append(spec)
                    seen.insert(spec.name)
                    exposedMCP += 1
                }
            }
        }
        return list
    }

    /// ronde151: metadata capability satu tabel registry
    /// (resource/parallelSafe/egress/deny/approval) diekspos
    /// dari LocalTools; sumber tunggal ToolCapabilityRegistry151.
    static func capability151(_ name: String) -> ToolCapability151 {
        ToolCapabilityRegistry151.capability(for: name)
    }
    static func knownToolNames151(settings: AppSettings) -> Set<String> {
        Set(allAvailableSpecs(settings: settings).map(\.name))
    }

    static func spec(_ name: String, settings: AppSettings? = nil) -> ToolSpec? {
        if let builtIn = all.first(where: { $0.name == name }) { return builtIn }
        if let custom = settings?.customJSTools.first(where: { $0.sanitizedName == name }) {
            return custom.toToolSpec()
        }
        if let connectors = settings?.connectors {
            for conn in connectors where conn.isConfiguredWithStoredToken && conn.kind == .mcp && conn.exposeMCPToolsToAgent {
                if let found = conn.discoveredTools.first(where: { $0.enabled && $0.exposedFunctionName == name }) {
                    return found.toToolSpec()
                }
            }
        }
        return nil
    }

    /// Tool berisiko tinggi pada PC/VM jarak jauh wajib konfirmasi terlepas dari toggle umum.
    static func requiresMandatoryConfirmation(name: String, argumentsJSON: String) -> Bool {
        if name == "app_control" {
            if case .success(let dict) = parseArguments(argumentsJSON) {
                let act = (dict["action"] as? String ?? "").lowercased()
                // Ronde 11: aksi yang menanam persistensi / menurunkan
                // privasi / menyalakan server wajib konfirmasi user.
                return ["set_system_prompt", "toggle_tool", "set_privacy",
                        "set_persona", "create_skill", "edit_skill",
                        "create_js_tool", "edit_js_tool", "mcp_enable",
                        "set_agent_limits", "set_model"].contains(act)
            }
            return true // parse gagal = fail-closed
        }
        if name == "job_create" || name == "job_delete" {
            return true
        }
        // Ronde172: autofill kredensial vault wajib persetujuan
        // user per login, kecuali aturan autoApprove eksplisit
        // yang user buat sendiri di UI vault untuk domain itu.
        if name == "browser_login" {
            guard case .success(let dict) = parseArguments(argumentsJSON),
                  let target = (dict["url"] as? String)
                    ?? (dict["domain"] as? String),
                  let domain = BrowserVault172.normalizeDomain(target),
                  let cred = BrowserVault172.credential(forDomain: domain)
            else { return false }
            return BrowserVault172.approvalDecision(credential: cred)
                == .needsUserApproval
        }
        // Ronde 19 (Carbon): clipboard sering berisi OTP/password dan
        // hasil bacanya masuk konteks LLM ke provider model, jadi
        // clipboard_read wajib konfirmasi user di semua kondisi.
        if name == "clipboard_read" {
            return true
        }
        // open_url: skema non-http(s) ditolak total di eksekusi (LocalTools).
        if name == "pc_exec" || name == "vm_action" || name == "vm_sandbox_exec" {
            return true
        }
        if name == "gmail_pc" {
            if case .success(let dict) = parseArguments(argumentsJSON) {
                return (dict["op"] as? String ?? "").lowercased() == "send"
            }
            return true
        }
        if name == "pc_file" {
            if case .success(let dict) = parseArguments(argumentsJSON) {
                let op = (dict["op"] as? String ?? "").lowercased()
                if op == "write" || op == "delete" || op == "mkdir" {
                    return true
                }
                // RONDE32_C2_PC_FILE_SENSITIVE_READ_CONFIRM: baca/list/
                // download path berbau secret wajib konfirmasi user
                // (daemon tetap menolak untuk origin agent).
                let path = (dict["path"] as? String ?? "").lowercased()
                let sensitive = [".ssh", ".aws", ".gnupg", ".kube",
                                 ".docker", ".azure", "bays-daemon",
                                 "bayybays-pcd", "google-chrome",
                                 "chromium", "brave", ".mozilla",
                                 "keyrings", ".password-store",
                                 ".git-credentials", ".npmrc", ".env",
                                 ".netrc", "id_rsa", "id_ed25519",
                                 "id_ecdsa", ".pem", ".key", ".p12",
                                 "credentials"]
                return sensitive.contains(where: { path.contains($0) })
            }
            return true
        }
        // RONDE32_C7_MANDATORY_CONFIRM_NON_GET: screenshot layar PC
        // bisa memuat secret di layar; http/connector non-GET dan
        // MCP tools/call (termasuk tool MCP terekspos mcp_*) adalah
        // mutasi keluar, wajib konfirmasi terlepas toggle umum.
        if name == "pc_screenshot" {
            return true
        }
        // Ronde152 native-first: adapter opsional bisa mengirim prompt
        // keluar perangkat; wajib konfirmasi user selalu.
        if name == "integration_task" {
            return true
        }
        if name == "http_request" || name == "connector_request" {
            if case .success(let dict) = parseArguments(argumentsJSON) {
                let method = (dict["method"] as? String ?? "GET")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .uppercased()
                return method != "GET" && method != "HEAD"
            }
            return true
        }
        if name == "mcp_call" {
            if case .success(let dict) = parseArguments(argumentsJSON) {
                let method = (dict["method"] as? String ?? "").lowercased()
                return method == "tools/call" || method.isEmpty
            }
            return true
        }
        if name.hasPrefix("mcp_") {
            return true
        }
        return false
    }

    /// Validasi argumentsJSON harus berupa JSON object sah sebelum eksekusi tool (tahan fence Markdown & "null").
    static func parseArguments(_ argumentsJSON: String) -> Result<[String: Any], Error> {
        var trimmed = argumentsJSON.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("```") {
            if let firstNewline = trimmed.firstIndex(of: "\n") {
                trimmed = String(trimmed[trimmed.index(after: firstNewline)...])
            }
            if trimmed.hasSuffix("```") {
                trimmed = String(trimmed.dropLast(3))
            }
            trimmed = trimmed.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let raw = (trimmed.isEmpty || trimmed.lowercased() == "null") ? "{}" : trimmed
        // Ronde 16: argumen tool dari model = input tak tepercaya;
        // cap 1MB + kedalaman <=64 sebelum parse.
        guard JSONDepthGuard.validateData(Data(raw.utf8),
                                          maxBytes: JSONDepthGuard.toolArgsMaxBytes,
                                          maxDepth: JSONDepthGuard.toolArgsMaxDepth) else {
            let err = NSError(domain: "tool", code: 11,
                              userInfo: [NSLocalizedDescriptionKey: "Argumen tool melebihi cap 1MB/kedalaman JSON 64, ditolak."])
            return .failure(err)
        }
        do {
            guard let parsed = try CappedJSON.parseObject(with: Data(raw.utf8)) as? [String: Any] else {
                let err = NSError(domain: "tool", code: 10,
                                  userInfo: [NSLocalizedDescriptionKey: "Argumen tool harus berupa JSON object valid."])
                return .failure(err)
            }
            return .success(parsed)
        } catch {
            return .failure(error)
        }
    }

    /// Validasi parameter `required` & tipe dasar berdasarkan JSON Schema `ToolSpec` agar model bisa perbaiki mandiri bila kurang.
    static func validateRequiredFields(args: [String: Any], spec: ToolSpec?) -> String? {
        guard let spec,
              let schemaData = spec.parametersJSON.data(using: .utf8),
              let schema = try? CappedJSON.parseObject(with: schemaData) as? [String: Any] else {
            return nil
        }
        if let requiredList = schema["required"] as? [String], !requiredList.isEmpty {
            let missing = requiredList.filter { key in
                guard let val = args[key] else { return true }
                if val is NSNull { return true }
                if let s = val as? String, s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return true
                }
                return false
            }
            if !missing.isEmpty {
                return "Error validasi skema tool '\(spec.name)': parameter wajib belum diisi (\(missing.joined(separator: ", "))). Skema: \(spec.parametersJSON)"
            }
        }
        if let props = schema["properties"] as? [String: [String: Any]] {
            for (key, propDef) in props {
                guard let val = args[key], !(val is NSNull),
                      let expectedType = (propDef["type"] as? String)?.lowercased() else { continue }
                switch expectedType {
                case "string":
                    if !(val is String) && !(val is NSNumber) {
                        return "Error validasi skema tool '\(spec.name)': parameter '\(key)' harus bertipe string."
                    }
                case "number", "integer":
                    if !(val is NSNumber) && (val as? String).flatMap(Double.init) == nil {
                        return "Error validasi skema tool '\(spec.name)': parameter '\(key)' harus bertipe angka (number)."
                    }
                case "boolean":
                    if !(val is Bool) && !(val is NSNumber) {
                        return "Error validasi skema tool '\(spec.name)': parameter '\(key)' harus bertipe boolean."
                    }
                case "object":
                    if !(val is [String: Any]) && !(val is String) {
                        return "Error validasi skema tool '\(spec.name)': parameter '\(key)' harus berupa objek JSON."
                    }
                default:
                    break
                }
            }
        }
        return nil
    }

    /// Signature deterministik `(toolName, canonicalSortedJSON)` untuk circuit breaker anti-loop di AgentLoop.
    static func canonicalCallSignature(name: String, argumentsJSON: String) -> String {
        if case .success(let dict) = parseArguments(argumentsJSON),
           let canonicalData = try? SafeJSON103.data(withJSONObject: dict, options: [.sortedKeys]),
           let canonicalStr = String(data: canonicalData, encoding: .utf8) {
            return "\(name.lowercased())::\(canonicalStr)"
        }
        let compact = argumentsJSON.components(separatedBy: .whitespacesAndNewlines).joined()
        return "\(name.lowercased())::\(compact)"
    }

    static func execute(name: String, argumentsJSON: String, context: ToolContext) async -> (String, Bool) {
        // RONDE161 sink terakhir: gate secret-egress yang
        // sama di pintu LocalTools.execute, sebelum parse/
        // cabang tool apa pun. Pemanggil yang melewati
        // dispatch universal AppStore tetap fail-closed
        // untuk tool egress; tool lokal exempt tidak
        // berubah. Audit hanya hash161.
        if let blocked161 = SecretEgressGate159
            .blockedText159(name: name,
                            argumentsJSON: argumentsJSON) {
            AppSecureLogger.warning(
                "BLOCKED_SECRET_POLICY161",
                detail: "argsHash="
                    + SecretDetector161.auditHash161(
                        name: name,
                        argumentsJSON: argumentsJSON)
                    + " 0 eksekusi sink LocalTools")
            return (blocked161, true)
        }
        let args: [String: Any]
        switch parseArguments(argumentsJSON) {
        case .success(let parsed):
            args = parsed
        case .failure(let err):
            return ("Error: argumentsJSON tidak valid (\(err.localizedDescription)). Perbaiki format JSON argumen tool.", true)
        }
        if let builtInSpec = all.first(where: { $0.name == name }),
           let schemaErr = validateRequiredFields(args: args, spec: builtInSpec) {
            return (schemaErr, true)
        }
        func str(_ k: String) -> String { args[k] as? String ?? "" }
        do {
            let result: String
            switch name {
            case "get_datetime":
                // Hari/tanggal SELALU dari DateFormatter locale id_ID atas Date()
                // perangkat (kalender Gregorian, zona waktu perangkat) — tidak
                // pernah dihitung manual, jadi nama hari tidak bisa meleset.
                let now = Date()
                func idFormatter(_ format: String) -> DateFormatter {
                    let f = DateFormatter()
                    f.locale = Locale(identifier: "id_ID")
                    f.calendar = Calendar(identifier: .gregorian)
                    f.timeZone = TimeZone.current
                    f.dateFormat = format
                    return f
                }
                let offsetHours = TimeZone.current.secondsFromGMT(for: now) / 3600
                result = """
                Hari: \(idFormatter("EEEE").string(from: now))
                Tanggal: \(idFormatter("d MMMM yyyy").string(from: now))
                Jam: \(idFormatter("HH:mm:ss").string(from: now))
                Lengkap: \(idFormatter("EEEE, d MMMM yyyy HH:mm:ss").string(from: now)) (\(TimeZone.current.identifier), UTC\(offsetHours >= 0 ? "+" : "")\(offsetHours))
                """
            case "app_knowledge":
                result = BaysAppKnowledgeBase.queryTopic(str("topic"))
            case "calculator":
                result = try Calculator.evaluate(str("expression"))
            case "web_fetch":
                // Ronde 29 (A6): HTTP non-2xx = isError, body tetap ada.
                let fetchResult = try await webFetchResult(urlString: str("url"), context: context)
                return (String(fetchResult.0.prefix(context.outputLimit)), fetchResult.1)
            case "http_request":
                let httpResult = try await httpRequestResult(args: args, context: context)
                return (String(httpResult.0.prefix(context.outputLimit)), httpResult.1)
            case "memory":
                if let v3 = context.memoryV3Handler {
                    result = await v3(args)
                } else {
                    result = await context.memoryHandler(str("action"), str("text"))
                }
            case "file_list":
                result = try fileList(path: str("path"))
            case "file_read":
                result = try fileRead(path: str("path"))
            case "file_write":
                result = try fileWrite(path: str("path"), content: str("content"))
            case "clipboard_read":
                // Ronde 19: cap 64KB UTF-8 batas scalar + penanda.
                result = await MainActor.run {
                    guard let raw = UIPasteboard.general.string else {
                        return "(clipboard kosong / bukan teks)"
                    }
                    return PersistenceStore.capUTF8(raw, maxBytes: 65_536)
                }
            case "clipboard_write":
                let text = str("text")
                guard text.utf8.count <= 65_536 else {
                    return ("CLIPBOARD_WRITE_TOO_LARGE: teks \(text.utf8.count) byte melewati cap 65536, clipboard lama tidak diubah.", true)
                }
                await MainActor.run { UIPasteboard.general.string = text }
                result = "Tersalin ke clipboard (\(text.count) karakter)."
            case "open_url":
                guard let url = URL(string: str("url")), let scheme = url.scheme?.lowercased() else { return ("URL tidak valid.", true) }
                // Ronde 11: hanya http/https yang dibuka langsung; skema app
                // lain (tel/sms/shortcuts/...) wajib konfirmasi mandatory di
                // gerbang chat, dan ditolak di jalur tanpa konfirmasi.
                guard scheme == "https" || scheme == "http" else {
                    return ("OPEN_URL_SCHEME_BLOCKED: skema \(scheme) tidak dibuka tanpa konfirmasi user.", true)
                }
                let ok = await UIApplication.shared.open(url)
                if !ok { return ("Tidak dapat membuka URL: \(url.absoluteString)", true) }
                result = "Membuka \(url.absoluteString)"
            case "notify":
                result = try await notify(title: str("title"), body: str("body"),
                                           delay: (args["delay_seconds"] as? NSNumber)?.doubleValue ?? 0)
            case "device_info":
                result = await MainActor.run { deviceInfo() }
            case "job_create", "job_list", "job_delete":
                guard let jobHandler = context.jobToolHandler else {
                    return ("Layanan job lokal aplikasi belum tersedia.", true)
                }
                let (jobOut, jobIsError) = await jobHandler(name, args)
                return (String(jobOut.prefix(context.outputLimit)), jobIsError)
            case "connector_request":
                let connResult = try await connectorRequestResult(args: args, context: context)
                return (String(connResult.0.prefix(context.outputLimit)), connResult.1)
            case "mcp_call":
                // Ronde 28 B6: error MCP terstruktur = isError, bukan sukses.
                let mcpResult = try await mcpCall(args: args, context: context)
                return (String(mcpResult.prefix(context.outputLimit)),
                        mcpResultIsError(mcpResult))
            case "web_search":
                let searchResult = try await webSearchResult(query: str("query"), context: context)
                return (String(searchResult.0.prefix(context.outputLimit)), searchResult.1)
            case "browser_open":
                let urlString = str("url")
                guard !urlString.isEmpty else { return ("URL tidak valid.", true) }
                if let bHandler = context.browserToolHandler {
                    let (out, isErr) = await bHandler("browser_navigate", ["url": urlString, "show_browser": true])
                    return (String(out.prefix(context.outputLimit)), isErr)
                }
                guard URL(string: urlString) != nil else { return ("URL tidak valid.", true) }
                await MainActor.run {
                    NotificationCenter.default.post(name: .mandyOpenBrowser, object: urlString)
                }
                result = "Membuka \(urlString) di browser dalam aplikasi."
            case "browser_login", "browser_navigate", "browser_read_dom", "browser_snapshot", "browser_wait", "browser_find",
                 "browser_click", "browser_type", "browser_select", "browser_fill_form",
                 "browser_scroll", "browser_screenshot", "browser_tabs", "browser_chat_turn":
                guard let bHandler = context.browserToolHandler else {
                    return ("Sesi browser tidak tersedia.", true)
                }
                let (out, isErr) = await bHandler(name, args)
                return (String(out.prefix(context.outputLimit)), isErr)
            case "location_current":
                result = try await currentLocation()
            case "contacts_search":
                result = try await searchContacts(query: str("query"))
            case "calendar_events":
                // RONDE32_C10_CLAMP_DAYS: Int(1e30) trap; clamp finite dulu.
                let rawDays = (args["days"] as? NSNumber)?.doubleValue ?? 7
                let safeDays = rawDays.isFinite ? Int(min(max(rawDays, 1), 366)) : 7
                result = try await calendarEvents(days: safeDays)
            case "calendar_create":
                result = try await createCalendarEvent(args: args)
            case "reminder_create":
                result = try await createReminder(args: args)
            case "shell_exec":
                let cmd = str("command")
                if let sh = context.shellHandler {
                    let (out, isErr) = await sh(cmd)
                    return (String(out.prefix(context.outputLimit)), isErr)
                } else {
                    let engine = await MainActor.run { MiniShellEngine() }
                    let (out, isErr) = await engine.executeForTool(cmd)
                    return (String(out.prefix(context.outputLimit)), isErr)
                }
            case "js_eval":
                let evalRes = await JSRuntimeEngine.shared.evaluateIsolated(
                    code: str("code"),
                    timeoutSeconds: min(context.timeoutSeconds, 15),
                    outputLimit: context.outputLimit,
                    blockPrivateHosts: context.blockPrivateHosts,
                    maxFetchKB: context.maxFetchKB
                )
                return (String(evalRes.output.prefix(context.outputLimit)), evalRes.isError)
            case "pc_list", "pc_status", "pc_exec", "pc_file", "pc_screenshot",
                 "vm_list", "vm_action", "vm_sandbox_exec", "gmail_pc":
                let policy = PCCommandPolicyGate.evaluateAgentCall(toolName: name, argumentsJSON: argumentsJSON)
                if !policy.allowed {
                    return ("Diblokir Policy Gate: \(policy.blockReason ?? "Perintah melanggar kebijakan keamanan PC/VM.")", true)
                }
                guard let pcHandler = context.pcToolHandler else {
                    return ("Layanan PC belum terhubung.", true)
                }
                result = try await pcHandler(name, args)
            case "website_build":
                result = try websiteBuild168(args: args)
            case "local_ai":
                result = localAI168(args: args)
            case "image_generate":
                let (out, isErr) = await ImageProvider168.generate(
                    prompt: str("prompt"), size: str("size"))
                return (String(out.prefix(context.outputLimit)), isErr)
            default:
                if let customTool = context.customJSTools.first(where: { $0.enabled && $0.sanitizedName == name }) {
                    let evalRes = await JSRuntimeEngine.shared.evaluateIsolated(
                        code: customTool.code,
                        argumentsJSON: argumentsJSON,
                        timeoutSeconds: customTool.timeoutSeconds,
                        outputLimit: context.outputLimit,
                        blockPrivateHosts: context.blockPrivateHosts,
                        maxFetchKB: context.maxFetchKB,
                        requireOutput: true,
                        permissions: customTool.effectivePermissions65 // RONDE65
                    )
                    return (String(evalRes.output.prefix(context.outputLimit)), evalRes.isError)
                }
                for conn in context.connectors where conn.isConfiguredWithStoredToken && conn.kind == .mcp && conn.exposeMCPToolsToAgent {
                    if let mcpTool = conn.discoveredTools.first(where: { $0.enabled && $0.exposedFunctionName == name }) {
                        let mcpOut = try await mcpCall(
                            args: [
                                "connector": conn.name,
                                "method": "tools/call",
                                "params": [
                                    "name": mcpTool.remoteName,
                                    "arguments": args,
                                ],
                            ],
                            context: context
                        )
                        return (String(mcpOut.prefix(context.outputLimit)),
                                mcpResultIsError(mcpOut))
                    }
                }
                return ("Tool tidak dikenal: \(name)", true)
            }
            return (String(result.prefix(context.outputLimit)), false)
        } catch {
            return ("Error: \(error.localizedDescription)", true)
        }
    }

    // MARK: - Web & jaringan

    static func isPrivateHost(_ rawHost: String) -> Bool {
        var h = rawHost.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[] "))
        while h.hasSuffix(".") { h.removeLast() } // localhost. / 127.0.0.1. trailing-dot
        if h.isEmpty || h == "localhost" || h.hasSuffix(".localhost") || h.hasSuffix(".local") || h.hasSuffix(".internal") || h == "0.0.0.0" {
            return true
        }
        // RONDE33_C0_PRIVATE_HOSTNAME_SUFFIXES: .ts.net (Tailscale/CGNAT)
        // dan hostname satu label (intranet/search-domain) = privat,
        // selaras bucket ModelEndpointPolicy.classifyHost.
        if h == "ts.net" || h.hasSuffix(".ts.net") { return true }
        if !h.contains(".") && !h.contains(":") { return true }
        // Bentuk IP tersamar: integer desimal (2130706433), hex (0x7f000001 / 0x7f.1),
        // oktal leading-zero (0177.0.0.1) — semua ditolak sebagai host privat.
        if h.allSatisfy({ $0.isNumber }) || h.hasPrefix("0x") {
            return true
        }
        if h.split(separator: ".").contains(where: { $0.hasPrefix("0x") || ($0.count > 1 && $0.hasPrefix("0") && $0.allSatisfy { $0.isNumber }) }) {
            return true
        }
        // RONDE32_C6_SSRF_IPV6_FULL_PARSE: parse IPv6 utuh (bentuk
        // panjang 0:0:...:ffff:7f00:1, ::127.0.0.1, zone-id, NAT64/
        // 6to4/Teredo) ke 8 grup, bukan cek prefix string. Sisa:
        // DNS-rebinding nama host tidak bisa ditutup tuntas di sini
        // (resolusi URLSession TOCTOU); literal kini lengkap.
        if h.contains(":") {
            guard let g = parseIPv6Groups(h) else { return true }
            if g.allSatisfy({ $0 == 0 }) { return true } // ::
            if g.dropLast().allSatisfy({ $0 == 0 }) && g[7] == 1 {
                return true // ::1 segala bentuk
            }
            if g[0] & 0xFFC0 == 0xFE80 { return true } // fe80::/10
            if g[0] & 0xFE00 == 0xFC00 { return true } // fc00::/7
            if g[0] & 0xFF00 == 0xFF00 { return true } // multicast
            if g[0] == 0x2001 && g[1] == 0x0DB8 { return true } // doc
            if g[0] == 0x0100 && g[1] == 0 && g[2] == 0 && g[3] == 0 {
                return true // 100::/64 discard-only
            }
            if g[0] == 0x2001 && g[1] == 0 { return true } // Teredo
            // IPv4-mapped ::ffff:a.b.c.d + compatible ::a.b.c.d
            if g[0] == 0 && g[1] == 0 && g[2] == 0 && g[3] == 0
                && g[4] == 0 && (g[5] == 0xFFFF || g[5] == 0) {
                return isPrivateIPv4(Int(g[6] >> 8), Int(g[6] & 0xFF))
            }
            // NAT64 64:ff9b::/96 & 64:ff9b:1::/48: IPv4 di 32 bit akhir
            if g[0] == 0x0064 && g[1] == 0xFF9B {
                return isPrivateIPv4(Int(g[6] >> 8), Int(g[6] & 0xFF))
            }
            // 6to4 2002::/16: IPv4 relay di grup 1-2
            if g[0] == 0x2002 {
                return isPrivateIPv4(Int(g[1] >> 8), Int(g[1] & 0xFF))
            }
            return false
        }
        // IPv4 termasuk shorthand inet_aton (127.1 = 127.0.0.1,
        // 192.168.1 = 192.168.0.1) yang diterima browser/URLSession.
        let rawParts = h.split(separator: ".")
        if rawParts.count <= 4, rawParts.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isNumber) }) {
            let nums = rawParts.compactMap { UInt64($0) }
            guard nums.count == rawParts.count else { return true }
            let first = nums[0]
            let second: UInt64
            switch nums.count {
            case 1: second = (first >> 16) & 0xFF
            case 2: second = (nums[1] >> 16) & 0xFF
            default: second = nums[1]
            }
            let firstOctet = nums.count == 1 ? (first >> 24) & 0xFF : first
            if firstOctet > 255 || second > 255 { return true }
            // Batas nilai per bentuk shorthand; lewat = fail-closed.
            let limits: [UInt64] = [0xFFFF_FFFF, 0xFF_FFFF, 0xFFFF, 0xFF]
            guard let lastNum = nums.last, lastNum <= limits[nums.count - 1] else { return true }
            if nums.dropLast().contains(where: { $0 > 255 }) { return true }
            return isPrivateIPv4(Int(firstOctet), Int(second))
        }
        return false
    }

    /// RONDE32_C6_SSRF_IPV6_FULL_PARSE: ekspansi IPv6 (kompresi ::,
    /// IPv4 tertanam, zone-id %25/% dibuang) ke 8 grup UInt16;
    /// nil = bentuk tak valid (caller fail-closed).
    static func parseIPv6Groups(_ raw: String) -> [UInt16]? {
        var h = raw
        if let pct = h.firstIndex(of: "%") { h = String(h[..<pct]) }
        // IPv4 tertanam di ekor -> dua grup hex
        if h.contains(".") {
            guard let colon = h.lastIndex(of: ":") else { return nil }
            let v4 = String(h[h.index(after: colon)...])
            let octets = v4.split(separator: ".", omittingEmptySubsequences: false)
            guard octets.count == 4 else { return nil }
            var vals: [UInt16] = []
            for o in octets {
                guard !o.isEmpty, o.count <= 3,
                      o.allSatisfy(\.isNumber), let v = UInt16(o), v <= 255
                else { return nil }
                vals.append(v)
            }
            let hi = String((vals[0] << 8) | vals[1], radix: 16)
            let lo = String((vals[2] << 8) | vals[3], radix: 16)
            h = String(h[...colon]) + hi + ":" + lo
        }
        func parsePart(_ part: String) -> [UInt16]? {
            if part.isEmpty { return [] }
            var out: [UInt16] = []
            for grp in part.split(separator: ":", omittingEmptySubsequences: false) {
                guard !grp.isEmpty, grp.count <= 4,
                      grp.allSatisfy({ $0.isHexDigit }),
                      let v = UInt16(grp, radix: 16) else { return nil }
                out.append(v)
            }
            return out
        }
        if let dbl = h.range(of: "::") {
            // "::" kedua = tidak valid
            guard h.range(of: "::", range: dbl.upperBound..<h.endIndex) == nil
            else { return nil }
            guard let left = parsePart(String(h[..<dbl.lowerBound])),
                  let right = parsePart(String(h[dbl.upperBound...])),
                  left.count + right.count < 8 else { return nil }
            return left
                + Array(repeating: 0, count: 8 - left.count - right.count)
                + right
        }
        guard let groups = parsePart(h), groups.count == 8 else { return nil }
        return groups
    }

    private static func isPrivateIPv4(_ a: Int, _ b: Int) -> Bool {
        if a == 0 || a == 127 || a == 10 { return true }
        if a == 192 && b == 168 { return true }
        if a == 172 && (16...31).contains(b) { return true }
        if a == 169 && b == 254 { return true }
        if a == 100 && (64...127).contains(b) { return true }
        if (224...239).contains(a) { return true } // multicast
        if a >= 240 { return true } // RONDE32_C6: reserved 240/4 + broadcast
        if a == 198 && (b == 18 || b == 19) { return true } // benchmarking
        if a == 192 && b == 0 { return true } // 192.0.0.0/24 special
        return false
    }

    // MARK: - RONDE33_C1_DNS_RESOLVE_ALL_A_AAAA
    // Resolusi DNS fail-closed anti DNS-rebinding/SSRF: SEMUA alamat
    // A/AAAA hasil getaddrinfo (cap 32, dedupe) wajib sekelas; satu pun
    // privat/reserved/loopback/link-local/CGNAT menggugurkan publicOnly.
    // SISA TOCTOU: URLSession/WKWebView me-resolve ulang saat konek;
    // penyerang TTL-0 bisa menjawab beda pada resolusi kedua. Helper ini
    // mempersempit jendela (preflight + cek per hop redirect), TIDAK
    // menutup TOCTOU tuntas (butuh pin IP + Host/SNI manual).

    private enum ResolvedClass { case loopback, privateLAN, tailscaleCGNAT, specialReserved, publicInternet }

    private static func classifyResolvedIPv4(_ b: [UInt8]) -> ResolvedClass {
        guard b.count == 4 else { return .specialReserved }
        let (a, c, d) = (Int(b[0]), Int(b[1]), Int(b[2]))
        if a == 127 { return .loopback }
        if a == 100 && (64...127).contains(c) { return .tailscaleCGNAT }
        if a == 10 || (a == 172 && (16...31).contains(c)) || (a == 192 && c == 168) {
            return .privateLAN
        }
        if a == 0 || (a == 169 && c == 254) || (a == 192 && c == 0)
            || (a == 192 && c == 88 && d == 99) || (a == 198 && (c == 18 || c == 19))
            || (a == 198 && c == 51 && d == 100) || (a == 203 && c == 0 && d == 113)
            || a >= 224 {
            return .specialReserved
        }
        return .publicInternet
    }

    private static func classifyResolvedIPv6(_ b: [UInt8]) -> ResolvedClass {
        guard b.count == 16 else { return .specialReserved }
        if b.dropLast().allSatisfy({ $0 == 0 }) && b[15] == 1 { return .loopback }
        if b.allSatisfy({ $0 == 0 }) { return .specialReserved } // ::
        if b[0] == 0xFE && (b[1] & 0xC0) == 0x80 { return .privateLAN } // fe80::/10
        // AAAA Tailscale fd7a:115c:a1e0::/48 wajib sekelas CGNAT agar
        // .ts.net yang resolve A+AAAA tidak kena bucket-mismatch palsu.
        if b[0] == 0xFD && b[1] == 0x7A && b[2] == 0x11 && b[3] == 0x5C
            && b[4] == 0xA1 && b[5] == 0xE0 { return .tailscaleCGNAT }
        if (b[0] & 0xFE) == 0xFC { return .privateLAN } // fc00::/7 ULA
        if b[0] == 0xFF { return .specialReserved } // multicast
        if b[0] == 0x20 && b[1] == 0x01 && b[2] == 0x0D && b[3] == 0xB8 {
            return .specialReserved // 2001:db8::/32 dokumentasi
        }
        if b[0] == 0x01 && b[1] == 0 && b[2] == 0 && b[3] == 0
            && b[4] == 0 && b[5] == 0 && b[6] == 0 && b[7] == 0 {
            return .specialReserved // 100::/64 discard-only
        }
        if b[0] == 0x20 && b[1] == 0x01 && b[2] == 0 && b[3] == 0 {
            return .specialReserved // Teredo 2001::/32
        }
        // IPv4-mapped ::ffff:a.b.c.d + compatible ::a.b.c.d
        if b[0..<10].allSatisfy({ $0 == 0 })
            && ((b[10] == 0xFF && b[11] == 0xFF) || (b[10] == 0 && b[11] == 0)) {
            return classifyResolvedIPv4(Array(b[12..<16]))
        }
        // NAT64 64:ff9b::/96 & 64:ff9b:1::/48: IPv4 di 32 bit akhir
        if b[0] == 0x00 && b[1] == 0x64 && b[2] == 0xFF && b[3] == 0x9B {
            return classifyResolvedIPv4(Array(b[12..<16]))
        }
        // 6to4 2002::/16: IPv4 relay di byte 2-5
        if b[0] == 0x20 && b[1] == 0x02 {
            return classifyResolvedIPv4(Array(b[2..<6]))
        }
        return .publicInternet
    }

    /// Kelas semua alamat host; nil = resolusi gagal/kosong (fail-closed
    /// untuk nama non-literal). IP literal + localhost diklasifikasikan
    /// langsung tanpa DNS.
    private static func resolvedClassesSync(_ rawHost: String) -> [ResolvedClass]? {
        var h = rawHost.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[] "))
        while h.hasSuffix(".") { h.removeLast() }
        guard !h.isEmpty else { return nil }
        if h == "localhost" || h.hasSuffix(".localhost") { return [.loopback] }
        if h.contains(":") { // literal IPv6 (zone-id dibuang parser)
            guard let g = parseIPv6Groups(h) else { return nil }
            var bytes: [UInt8] = []
            for grp in g { bytes.append(UInt8(grp >> 8)); bytes.append(UInt8(grp & 0xFF)) }
            return [classifyResolvedIPv6(bytes)]
        }
        // Literal IPv4 kanonik maupun shorthand/hex/oktal/integer:
        // kelas dari classifyHost (parser isPrivateHost), tanpa DNS.
        let numericLike = (h.split(separator: ".").count <= 4
                && h.allSatisfy({ $0.isNumber || $0 == "." }))
            || h.hasPrefix("0x")
        if numericLike {
            switch ModelEndpointPolicy.classifyHost(h) {
            case .loopback: return [.loopback]
            case .privateLAN: return [.privateLAN]
            case .tailscaleOrCGNAT: return [.tailscaleCGNAT]
            case .specialReserved: return [.specialReserved]
            case .publicInternet: return [.publicInternet]
            }
        }
        var hints = addrinfo()
        hints.ai_family = Int32(AF_UNSPEC)
        hints.ai_socktype = 1 // SOCK_STREAM
        var result: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(h, nil, &hints, &result) == 0, let first = result else {
            return nil
        }
        defer { freeaddrinfo(first) }
        var seen = Set<String>()
        var classes: [ResolvedClass] = []
        var node: UnsafeMutablePointer<addrinfo>? = first
        while let cur = node, classes.count < 32 {
            node = cur.pointee.ai_next
            guard let addr = cur.pointee.ai_addr else { continue }
            let family = Int(addr.pointee.sa_family)
            let bytes: [UInt8]?
            if family == 2 { // AF_INET (Darwin)
                bytes = addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { ptr in
                    var sinAddr = ptr.pointee.sin_addr
                    return withUnsafeBytes(of: &sinAddr) { Array($0) }
                }
            } else if family == 30 { // AF_INET6 (Darwin)
                bytes = addr.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { ptr in
                    var sin6Addr = ptr.pointee.sin6_addr
                    return withUnsafeBytes(of: &sin6Addr) { Array($0) }
                }
            } else {
                bytes = nil
            }
            guard let bytes, bytes.count == 4 || bytes.count == 16 else { continue }
            let key = bytes.map(String.init).joined(separator: ".")
            guard seen.insert(key).inserted else { continue }
            classes.append(bytes.count == 4
                ? classifyResolvedIPv4(bytes) : classifyResolvedIPv6(bytes))
        }
        return classes.isEmpty ? nil : classes
    }

    static func hostResolvesPublicSync(_ host: String) -> Bool {
        guard let classes = resolvedClassesSync(host) else { return false }
        return classes.allSatisfy { $0 == .publicInternet }
    }

    static func resolvedBucketMatchesSync(host: String) -> Bool {
        guard let classes = resolvedClassesSync(host) else { return false }
        switch ModelEndpointPolicy.classifyHost(host) {
        case .publicInternet:
            return classes.allSatisfy { $0 == .publicInternet }
        case .tailscaleOrCGNAT: // .ts.net / 100.64 wajib CGNAT
            return classes.allSatisfy { $0 == .tailscaleCGNAT }
        case .loopback:
            return classes.allSatisfy { $0 == .loopback }
        case .privateLAN:
            return classes.allSatisfy { $0 == .privateLAN }
        case .specialReserved:
            return false
        }
    }

    /// RONDE56_DNS_TIMEOUT_CANCEL: kotak resume-sekali yang bisa
    /// di-resume sebelum continuation terpasang (cancel dini).
    private final class DNSRaceBox56: @unchecked Sendable {
        private let lock = NSLock()
        private var cont: CheckedContinuation<Bool, Never>?
        private var done = false
        func attach(_ c: CheckedContinuation<Bool, Never>) {
            lock.lock()
            if done { lock.unlock(); c.resume(returning: false); return }
            cont = c; lock.unlock()
        }
        func resumeOnce(_ v: Bool) {
            lock.lock()
            if done { lock.unlock(); return }
            done = true
            let c = cont; cont = nil
            lock.unlock()
            c?.resume(returning: v)
        }
    }

    /// RONDE56_DNS_TIMEOUT_CANCEL: getaddrinfo di queue global
    /// (bukan cooperative pool), race timeout 5 dtk fail-closed,
    /// dan cancel pemanggil langsung resume false. Thread resolver
    /// yang terlambat dibiarkan selesai, hasilnya dibuang.
    static func resolveWithTimeout56(
        _ work: @escaping @Sendable () -> Bool) async -> Bool {
        let box = DNSRaceBox56()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
                box.attach(cont)
                DispatchQueue.global(qos: .userInitiated).async {
                    box.resumeOnce(work())
                }
                DispatchQueue.global(qos: .userInitiated)
                    .asyncAfter(deadline: .now() + 5) {
                        box.resumeOnce(false)
                    }
            }
        } onCancel: {
            box.resumeOnce(false)
        }
    }

    static func assertHostResolvesPublic(_ host: String) async throws {
        let ok = await resolveWithTimeout56 { hostResolvesPublicSync(host) }
        guard ok else {
            throw NSError(domain: "bays.dns", code: 1, userInfo: [
                NSLocalizedDescriptionKey:
                    "DNS_SSRF_BLOCKED: host \(host) tidak ter-resolve murni publik (privat/reserved/CGNAT/gagal), request tidak dikirim."])
        }
    }

    static func assertResolvedBucketMatches(host: String) async throws {
        // RONDE56_DNS_TIMEOUT_CANCEL: jalur yang sama, tanpa detached.
        let ok = await resolveWithTimeout56 { resolvedBucketMatchesSync(host: host) }
        guard ok else {
            throw NSError(domain: "bays.dns", code: 2, userInfo: [
                NSLocalizedDescriptionKey:
                    "DNS_BUCKET_MISMATCH: hasil resolusi host \(host) tidak sekelas bucket namanya, request tidak dikirim."])
        }
    }

    static func effectiveUserAgent(_ custom: String) -> String {
        let trimmed = custom.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty
            ? "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15"
            : trimmed
    }

    static func fetchLimited(req: URLRequest, maxKB: Int,
                             blockPrivateRedirects: Bool = false,
                             maxRedirectHops: Int? = 0, // RONDE60_REDIRECT_DEFAULT_LOCKED
                             hostPolicy: CappedNetwork.HostPolicy = .any) async throws -> (Data, Int) {
        let (data, status, _) = try await fetchLimitedWithHeaders(
            req: req, maxKB: maxKB, blockPrivateRedirects: blockPrivateRedirects,
            maxRedirectHops: maxRedirectHops, hostPolicy: hostPolicy)
        return (data, status)
    }

    static func fetchLimitedWithHeaders(req: URLRequest, maxKB: Int,
                                        blockPrivateRedirects: Bool = false,
                                        maxRedirectHops: Int? = 0, // RONDE60_REDIRECT_DEFAULT_LOCKED
                                        hostPolicy: CappedNetwork.HostPolicy = .any) async throws -> (Data, Int, [String: String]) {
        // Ronde 12: clamp ke rentang UI 64...8192KB (settings rusak tidak
        // bisa membuka cap raksasa) + terima per chunk via CappedNetwork,
        // bukan byte-by-byte AsyncBytes. Ronde 23: redirect konektor
        // same-origin maks maxRedirectHops (0 = terkunci) via CappedNetwork.
        let limitBytes = min(max(maxKB, 16), 8192) * 1024
        let (buffer, response) = try await CappedNetwork.truncatedData(
            for: req, maxBytes: limitBytes,
            blockPrivateRedirects: blockPrivateRedirects,
            maxRedirectHops: maxRedirectHops, hostPolicy: hostPolicy)
        let http = response as? HTTPURLResponse
        let status = http?.statusCode ?? 0
        var headers: [String: String] = [:]
        if let http {
            for (k, v) in http.allHeaderFields {
                headers[String(describing: k).lowercased()] = String(describing: v)
            }
        }
        return (buffer, status, headers)
    }

    static func webFetchResult(urlString: String, context: ToolContext) async throws -> (String, Bool) {
        guard let url = URL(string: urlString), url.scheme?.lowercased() == "https", let host = url.host else {
            throw NSError(domain: "tool", code: 1, userInfo: [NSLocalizedDescriptionKey: "web_fetch hanya menerima URL https yang valid."])
        }
        if context.blockPrivateHosts && isPrivateHost(host) {
            throw NSError(domain: "tool", code: 2, userInfo: [NSLocalizedDescriptionKey: "Host lokal/private (\(host)) ditolak karena blokir host private aktif."])
        }
        // RONDE58_DNS_NO_DOUBLE_PREFLIGHT: nama publik yang
        // me-resolve ke privat (rebinding) ditolak gate publicOnly
        // CappedNetwork sebelum request keluar.
        var req = URLRequest(url: url)
        req.timeoutInterval = context.timeoutSeconds
        req.setValue(effectiveUserAgent(context.webUserAgent), forHTTPHeaderField: "User-Agent")
        // Ronde 26: redirect ke host privat diblokir mengikuti konteks.
        let (data, status) = try await fetchLimited(
            req: req, maxKB: context.maxFetchKB,
            blockPrivateRedirects: context.blockPrivateHosts, maxRedirectHops: 3,
            hostPolicy: context.blockPrivateHosts ? .publicOnly : .any) // RONDE33_C3_TOOL_WEB_DNS_GATE
        var text = String(decoding: data, as: UTF8.self)
        if text.contains("<html") || text.contains("<HTML") || text.contains("<body") {
            text = stripHTML(text)
        }
        return ("HTTP \(status) \(url.absoluteString)\n\n\(text)",
                !(200...299).contains(status))
    }

    static func webFetch(urlString: String, context: ToolContext) async throws -> String {
        try await webFetchResult(urlString: urlString, context: context).0
    }

    private static func stripHTML(_ html: String) -> String {
        var s = html
        // RONDE159 format DDG: anchor hasil (result__a /
        // uddg) dipertahankan sebagai baris judul + URL
        // agar ekstraktor search punya kandidat bersitasi;
        // strip lama membuang href sehingga DDG sempit.
        if let regex = try? NSRegularExpression(
            pattern: #"<a[^>]+href="([^"]+)"[^>]*>(.*?)</a>"#,
            options: [.caseInsensitive, .dotMatchesLineSeparators]) {
            let ns = s as NSString
            var rebuilt = ""
            var last = 0
            for m in regex.matches(
                in: s, range: NSRange(location: 0,
                                      length: ns.length)) {
                let href = ns.substring(with: m.range(at: 1))
                let inner = ns.substring(with: m.range(at: 2))
                let isResult = href.contains("uddg=")
                    || ns.substring(with: m.range)
                        .contains("result__a")
                rebuilt += ns.substring(
                    with: NSRange(location: last,
                                  length: m.range.location - last))
                if isResult {
                    let decoded = href
                        .replacingOccurrences(of: "&amp;",
                                              with: "&")
                    rebuilt += "\n" + inner + "\n"
                        + decoded + "\n"
                } else {
                    rebuilt += inner
                }
                last = m.range.location + m.range.length
            }
            rebuilt += ns.substring(from: last)
            s = rebuilt
        }
        for tag in ["script", "style", "noscript", "svg", "head"] {
            s = s.replacingOccurrences(of: "(?is)<\(tag)[^>]*>.*?</\(tag)>", with: " ", options: .regularExpression)
        }
        s = s.replacingOccurrences(of: "(?i)<br\\s*/?>", with: "\n", options: .regularExpression)
        s = s.replacingOccurrences(of: "(?i)</(p|div|li|h[1-6]|tr)>", with: "\n", options: .regularExpression)
        s = s.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
        let entities = ["&amp;": "&", "&lt;": "<", "&gt;": ">", "&quot;": "\"", "&#39;": "'", "&nbsp;": " "]
        for (k, v) in entities { s = s.replacingOccurrences(of: k, with: v) }
        s = s.replacingOccurrences(of: "[ \\t]+", with: " ", options: .regularExpression)
        s = s.replacingOccurrences(of: "\\n\\s*\\n\\s*\\n+", with: "\n\n", options: .regularExpression)
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func httpRequestResult(args: [String: Any], context: ToolContext) async throws -> (String, Bool) {
        guard let url = URL(string: args["url"] as? String ?? ""),
              let scheme = url.scheme?.lowercased(), (scheme == "http" || scheme == "https"),
              let host = url.host else {
            throw NSError(domain: "tool", code: 3, userInfo: [NSLocalizedDescriptionKey: "URL http/https tidak valid."])
        }
        if context.blockPrivateHosts && isPrivateHost(host) {
            throw NSError(domain: "tool", code: 2, userInfo: [NSLocalizedDescriptionKey: "Host lokal/private (\(host)) diblokir. Matikan 'Blokir host lokal/private' di Pengaturan > Browser & web bila ingin mengakses jaringan lokal."])
        }
        // RONDE58_DNS_NO_DOUBLE_PREFLIGHT (lihat webFetchResult).
        var req = URLRequest(url: url)
        req.httpMethod = (args["method"] as? String ?? "GET").uppercased()
        req.timeoutInterval = context.timeoutSeconds
        req.setValue(effectiveUserAgent(context.webUserAgent), forHTTPHeaderField: "User-Agent")
        if let headers = args["headers"] as? [String: Any] {
            for (k, v) in headers { req.setValue("\(v)", forHTTPHeaderField: k) }
        }
        if let body = args["body"] as? String, !body.isEmpty {
            req.httpBody = Data(body.utf8)
            if req.value(forHTTPHeaderField: "Content-Type") == nil {
                req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            }
        }
        // Ronde 26: redirect ke host privat diblokir mengikuti konteks.
        let (data, status) = try await fetchLimited(
            req: req, maxKB: context.maxFetchKB,
            blockPrivateRedirects: context.blockPrivateHosts, maxRedirectHops: 3,
            hostPolicy: context.blockPrivateHosts ? .publicOnly : .any) // RONDE33_C3_TOOL_WEB_DNS_GATE
        return ("HTTP \(status)\n\n\(String(decoding: data, as: UTF8.self))",
                !(200...299).contains(status))
    }

    // MARK: - Files (sandbox workspace saja)

    private static func safeURL(path: String) throws -> URL {
        // Ronde 11: validasi kanonik per komponen (symlink keluar root
        // ditolak), sama dengan mini-shell — bukan cek leksikal saja.
        try WorkspaceFS.resolveSafeURL(path)
    }

    private static func fileList(path: String) throws -> String {
        let dir = try safeURL(path: path)
        let (items, truncated) = try CappedEnumeration.shallowList(
            at: dir, maxItems: CappedEnumeration.shellListMaxItems)
        if items.isEmpty { return "(workspace kosong)" }
        var out = items.map { url in
            let vals = try? url.resourceValues(forKeys: [.fileSizeKey, .isDirectoryKey])
            let isDir = vals?.isDirectory ?? false
            return isDir ? "📁 \(url.lastPathComponent)/" : "📄 \(url.lastPathComponent) (\(vals?.fileSize ?? 0) byte)"
        }.sorted().joined(separator: "\n")
        if truncated {
            out += "\n[TRUNCATED: daftar dibatasi \(CappedEnumeration.shellListMaxItems) item pertama]"
        }
        return MiniShellEngine.cappedOutput(out)
    }

    private static func fileRead(path: String) throws -> String {
        let url = try safeURL(path: path)
        let (text, truncated) = try MiniShellEngine.cappedReadText(
            at: url, maxBytes: MiniShellEngine.maxOutputBytes)
        return truncated ? text + "\n[...file dipotong pada \(MiniShellEngine.maxOutputBytes / 1024)KB...]" : text
    }

    private static func fileWrite(path: String, content: String) throws -> String {
        guard content.utf8.count <= 2 * 1024 * 1024 else {
            throw NSError(domain: "tool", code: 5, userInfo: [NSLocalizedDescriptionKey: "file_write melebihi cap 2MB, ditolak."])
        }
        try DiskGuard.requireFree(neededBytes: Int64(content.utf8.count))
        // RONDE40_WORKSPACE_EPOCH: tangkap generasi sebelum resolve.
        let generation = PersistenceStore.currentRestoreGeneration
        let url = try safeURL(path: path)
        // RONDE40_FILE_WRITE_GATE: mutasi atomik terhadap fence restore
        // (pola JSRuntimeEngine fs.write), resolve saja TOCTOU.
        try WorkspaceFS.mutate(generation: generation) {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try content.write(to: url, atomically: true, encoding: .utf8)
        }
        return "Tertulis: \(path) (\(content.count) karakter). File bisa dibuka di aplikasi Files > bays > AgentWorkspace."
    }

    // MARK: - Ronde168 website builder + AI lokal

    private static func websiteBuild168(
        args: [String: Any]) throws -> String {
        let action = (args["action"] as? String ?? "build")
            .lowercased()
        switch action {
        case "list":
            let projects = WebsiteBuilder168.listProjects()
            return projects.isEmpty
                ? "Belum ada proyek website di workspace."
                : "Proyek website: " + projects.joined(separator: ", ")
        case "export":
            let project = args["project"] as? String
                ?? WebsiteBuilder168.lastProject()?.slug ?? ""
            guard !project.isEmpty else {
                throw WebsiteBuilder168.err(
                    "project wajib untuk export.")
            }
            let zip = try WebsiteBuilder168.exportZip(slug: project)
            return "ZIP proyek diekspor: websites/"
                + "\(WebsiteBuilder168.slugify(project)).zip "
                + "(\(zip.lastPathComponent)). Bagikan dari "
                + "sheet Website & AI Lokal > Preview."
        case "build", "edit":
            let project = (args["project"] as? String)
                .flatMap { $0.isEmpty ? nil : $0 } ?? "website"
            var files: [String: String] = [:]
            if let raw = args["files"] as? [[String: Any]] {
                for item in raw {
                    if let path = item["path"] as? String,
                       let content = item["content"] as? String {
                        files[path] = content
                    }
                }
            }
            if files.isEmpty {
                if let html = args["html"] as? String, !html.isEmpty {
                    files["index.html"] = html
                }
                if let css = args["css"] as? String, !css.isEmpty {
                    files["style.css"] = css
                }
                if let js = args["js"] as? String, !js.isEmpty {
                    files["script.js"] = js
                }
            }
            guard !files.isEmpty else {
                throw WebsiteBuilder168.err(
                    "files/html kosong: kirim isi website nyata.")
            }
            // Shortcut html tanpa referensi css/js: tautkan
            // otomatis agar preview utuh.
            if var html = files["index.html"] {
                if files["style.css"] != nil,
                   !html.contains("style.css"),
                   let head = html.range(of: "</head>") {
                    html.insert(
                        contentsOf: "<link rel=\"stylesheet\" "
                            + "href=\"style.css\">",
                        at: head.lowerBound)
                }
                if files["script.js"] != nil,
                   !html.contains("script.js"),
                   let body = html.range(of: "</body>") {
                    html.insert(
                        contentsOf: "<script src=\"script.js\">"
                            + "</script>",
                        at: body.lowerBound)
                }
                files["index.html"] = html
            }
            let built = try WebsiteBuilder168.build(
                slug: project, files: files)
            return "Website terbangun NYATA: \(built.relativePath)/ "
                + "file \(built.files.joined(separator: ", ")) "
                + "(\(built.totalBytes) byte). Live preview "
                + "dibuka di sheet Website & AI Lokal. "
                + "Iterasi: panggil website_build lagi dengan "
                + "project sama dan file yang diubah."
        default:
            throw WebsiteBuilder168.err(
                "action website_build tidak dikenal: \(action). "
                + "Pakai build|export|list.")
        }
    }

    private static func localAI168(args: [String: Any]) -> String {
        let action = (args["action"] as? String ?? "status")
            .lowercased()
        let text = args["text"] as? String ?? ""
        switch action {
        case "status":
            let selected = LocalModelCatalog168.selectedModelID
            var lines = [
                "AI lokal aktif: NaturalLanguage Apple on-device "
                    + "(summarize/keywords/similarity/sentiment), "
                    + "offline, 0 egress.",
            ]
            if let model = LocalModelCatalog168.model(id: selected) {
                let info = LocalModelCatalog168
                    .installedInfo(model)
                lines.append("Model SLM dipilih: \(model.name) — "
                    + (info.installed && info.valid
                        ? "terunduh valid, runtime GGUF BLOCKED "
                            + "(belum bisa chat offline)."
                        : "belum terunduh valid."))
            } else {
                lines.append("Belum ada model SLM dipilih; "
                    + "unduh di sheet Website & AI Lokal > "
                    + "Model Lokal (terpisah dari IPA).")
            }
            return lines.joined(separator: "\n")
        case "summarize":
            guard text.count >= 40 else {
                return "text terlalu pendek untuk diringkas."
            }
            let maxSentences = (args["max_sentences"] as? NSNumber)
                .map { min(max($0.intValue, 1), 10) } ?? 3
            return "Ringkasan lokal (ekstraktif on-device):\n"
                + LocalIntelligence168.extractiveSummary(
                    text, maxSentences: maxSentences)
        case "keywords":
            guard !text.isEmpty else { return "text kosong." }
            return "Kata kunci lokal: "
                + LocalIntelligence168.keywords(text)
                    .joined(separator: ", ")
        case "similarity":
            let other = args["text_b"] as? String ?? ""
            guard !text.isEmpty, !other.isEmpty else {
                return "similarity butuh text dan text_b."
            }
            let result = LocalIntelligence168.similarity(text, other)
            return "Kemiripan lokal: "
                + String(format: "%.3f", result.score)
                + " (\(result.method), offline)."
        case "sentiment":
            guard !text.isEmpty else { return "text kosong." }
            if let score = LocalIntelligence168.sentiment(text) {
                return "Sentimen lokal: "
                    + String(format: "%.3f", score)
                    + " (-1 negatif .. 1 positif, on-device)."
            }
            return "Sentimen on-device tidak tersedia untuk "
                + "teks/bahasa ini di perangkat."
        default:
            return "action local_ai tidak dikenal: \(action). "
                + "Pakai summarize|keywords|similarity|"
                + "sentiment|status."
        }
    }

    // MARK: - Misc

    private static func notify(title: String, body: String, delay: Double) async throws -> String {
        let center = UNUserNotificationCenter.current()
        let granted = try await center.requestAuthorization(options: [.alert, .sound, .badge])
        guard granted else {
            // Ronde 29 (A6): izin ditolak = isError (throw), bukan sukses.
            throw NSError(domain: "tool", code: 20,
                          userInfo: [NSLocalizedDescriptionKey: "PERMISSION_DENIED: Izin notifikasi ditolak user."])
        }
        let content = UNMutableNotificationContent()
        content.title = String(title.prefix(500))
        content.body = String(body.prefix(2000))
        content.sound = .default
        // RONDE61_NOTIFY_CAP: pending milik tool maks 8 + dedupe
        // identik; spam model tidak menggeser pengingat sideload
        // dari 64 pending iOS.
        let pending61 = await center.pendingNotificationRequests()
            .filter { $0.identifier.hasPrefix("bays-notify-") }
        if pending61.contains(where: {
            $0.content.title == content.title && $0.content.body == content.body
        }) {
            return "Notifikasi identik sudah terjadwal; tidak diduplikat."
        }
        guard pending61.count < 8 else {
            throw NSError(domain: "tool", code: 21,
                          userInfo: [NSLocalizedDescriptionKey: "NOTIFY_PENDING_CAP: sudah ada 8 notifikasi tool terjadwal; tunggu sebagian terkirim."])
        }
        // RONDE32_C10_CLAMP_NOTIFY_DELAY: delay NaN/inf/1e30 tidak
        // boleh trap Int() / trigger tak valid; clamp 1 dtk..7 hari.
        let safeDelay = delay.isFinite ? min(max(delay, 1), 604_800) : 1
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: safeDelay, repeats: false)
        let req = UNNotificationRequest(identifier: "bays-notify-\(UUID().uuidString)", content: content, trigger: trigger)
        try await center.add(req)
        return "Notifikasi dijadwalkan \(Int(safeDelay)) detik lagi."
    }

    @MainActor private static func deviceInfo() -> String {
        let device = UIDevice.current
        device.isBatteryMonitoringEnabled = true
        let battery = device.batteryLevel >= 0 ? "\(Int(device.batteryLevel * 100))%" : "tidak diketahui"
        var free = "tidak diketahui"
        if let vals = try? URL(fileURLWithPath: NSHomeDirectory()).resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
           let cap = vals.volumeAvailableCapacityForImportantUsage {
            free = String(format: "%.1f GB", Double(cap) / 1_000_000_000)
        }
        return """
        Perangkat: \(device.model) (\(device.name))
        iOS: \(device.systemVersion)
        Baterai: \(battery)
        Storage bebas: \(free)
        """
    }
}

// MARK: - Kalkulator aman (recursive descent, tanpa NSExpression)

enum Calculator {
    static func evaluate(_ expression: String) throws -> String {
        // RONDE32_C10_CALCULATOR_DEPTH_CAP: cap panjang + kedalaman
        // rekursi parser (kurung/fungsi/unary/power bersarang).
        guard expression.count <= 2000 else {
            throw NSError(domain: "calc", code: 9, userInfo: [NSLocalizedDescriptionKey: "Ekspresi melebihi 2000 karakter."])
        }
        var parser = Parser(text: expression.lowercased().replacingOccurrences(of: ",", with: "."))
        let value = try parser.parseExpression()
        parser.skipSpaces()
        guard parser.atEnd else {
            throw NSError(domain: "calc", code: 1, userInfo: [NSLocalizedDescriptionKey: "Ekspresi tidak valid di posisi \(parser.pos)."])
        }
        if value == value.rounded() && abs(value) < 1e15 {
            return "\(expression) = \(Int64(value))"
        }
        return "\(expression) = \(value)"
    }

    private struct Parser {
        let chars: [Character]
        var pos = 0
        var depth = 0
        mutating func enterDepth() throws {
            depth += 1
            if depth > 64 {
                throw NSError(domain: "calc", code: 10, userInfo: [NSLocalizedDescriptionKey: "Ekspresi terlalu bersarang (kedalaman > 64)."])
            }
        }
        init(text: String) { chars = Array(text) }
        var atEnd: Bool { pos >= chars.count }
        mutating func skipSpaces() { while !atEnd && chars[pos] == " " { pos += 1 } }
        mutating func peek() -> Character? { skipSpaces(); return atEnd ? nil : chars[pos] }

        mutating func parseExpression() throws -> Double {
            var value = try parseTerm()
            while let c = peek(), c == "+" || c == "-" {
                pos += 1
                let rhs = try parseTerm()
                value = c == "+" ? value + rhs : value - rhs
            }
            return value
        }
        mutating func parseTerm() throws -> Double {
            var value = try parsePower()
            while let c = peek(), c == "*" || c == "/" || c == "%" {
                pos += 1
                let rhs = try parsePower()
                if c == "*" { value *= rhs }
                else if c == "/" { value /= rhs }
                else { value = value.truncatingRemainder(dividingBy: rhs) }
            }
            return value
        }
        mutating func parsePower() throws -> Double {
            let base = try parseUnary()
            if peek() == "^" {
                pos += 1
                try enterDepth()
                let exponent = try parsePower()
                depth -= 1
                return pow(base, exponent)
            }
            return base
        }
        mutating func parseUnary() throws -> Double {
            if peek() == "-" || peek() == "+" {
                let sign: Double = chars[pos] == "-" ? -1 : 1
                pos += 1
                try enterDepth()
                let value = try parseUnary()
                depth -= 1
                return sign * value
            }
            return try parseAtom()
        }
        mutating func parseAtom() throws -> Double {
            guard let c = peek() else {
                throw NSError(domain: "calc", code: 2, userInfo: [NSLocalizedDescriptionKey: "Ekspresi terpotong."])
            }
            if c == "(" {
                pos += 1
                try enterDepth()
                let v = try parseExpression()
                depth -= 1
                guard peek() == ")" else {
                    throw NSError(domain: "calc", code: 3, userInfo: [NSLocalizedDescriptionKey: "Kurung tutup hilang."])
                }
                pos += 1
                return v
            }
            if c.isNumber || c == "." {
                var num = ""
                while !atEnd && (chars[pos].isNumber || chars[pos] == ".") { num.append(chars[pos]); pos += 1 }
                guard let v = Double(num) else {
                    throw NSError(domain: "calc", code: 4, userInfo: [NSLocalizedDescriptionKey: "Angka tidak valid: \(num)"])
                }
                return v
            }
            if c.isLetter {
                var name = ""
                while !atEnd && chars[pos].isLetter { name.append(chars[pos]); pos += 1 }
                if name == "pi" { return Double.pi }
                if name == "e" { return M_E }
                guard peek() == "(" else {
                    throw NSError(domain: "calc", code: 5, userInfo: [NSLocalizedDescriptionKey: "Fungsi \(name) butuh kurung."])
                }
                pos += 1
                try enterDepth()
                let arg = try parseExpression()
                depth -= 1
                guard peek() == ")" else {
                    throw NSError(domain: "calc", code: 6, userInfo: [NSLocalizedDescriptionKey: "Kurung tutup hilang."])
                }
                pos += 1
                switch name {
                case "sqrt": return sqrt(arg)
                case "sin": return sin(arg)
                case "cos": return cos(arg)
                case "tan": return tan(arg)
                case "log": return log10(arg)
                case "ln": return log(arg)
                case "abs": return abs(arg)
                case "exp": return exp(arg)
                case "floor": return floor(arg)
                case "ceil": return ceil(arg)
                case "round": return arg.rounded()
                default:
                    throw NSError(domain: "calc", code: 7, userInfo: [NSLocalizedDescriptionKey: "Fungsi tidak dikenal: \(name)"])
                }
            }
            throw NSError(domain: "calc", code: 8, userInfo: [NSLocalizedDescriptionKey: "Karakter tidak valid: \(c)"])
        }
    }
}
