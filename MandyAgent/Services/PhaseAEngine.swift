import Foundation

// MARK: - Fase A: Subagent spesialis, checkpoint Kanban, wakeGate,
// Local Sentinel, procedural skill, smoke harness, sanitasi plugin JS.

// MARK: 1. Profil SOUL spesialis + subset tools

struct SpecialistProfile: Identifiable, Codable, Equatable {
    var id: String
    var name: String
    var emoji: String
    var soul: String
    var allowedTools: [String]
    var maxSteps: Int

    static let defaults: [SpecialistProfile] = [
        SpecialistProfile(
            id: "coder", name: "Coder", emoji: "💻",
            soul: "Kamu subagent CODER bays.Ai. Tulis kode lengkap siap jalan, uji dengan js_eval/shell_exec/file, laporkan bukti hasil uji. Jangan mengarang output.",
            allowedTools: ["file_read", "file_write", "shell_exec", "js_eval", "calculator", "website_build", "local_ai"],
            maxSteps: 6),
        SpecialistProfile(
            id: "researcher", name: "Riset", emoji: "🔎",
            soul: "Kamu subagent RISET bays.Ai. Cari sumber nyata via web_search/web_fetch/browser, bedakan fakta/inferensi/dugaan, sebut URL sumber.",
            allowedTools: ["web_search", "web_fetch", "browser_navigate", "browser_read_dom", "browser_click", "browser_type", "get_datetime"],
            maxSteps: 6),
        SpecialistProfile(
            id: "browser", name: "Browser", emoji: "🌐",
            soul: "Kamu subagent BROWSER bays.Ai. Operasikan browser sampai tugas selesai: buka, ketik, kirim, tunggu, baca balasan. Jangan berhenti di halaman terbuka dan jangan menyuruh user mengetik. Login/OTP/CAPTCHA = minta Ambil Alih.",
            allowedTools: ["browser_navigate", "browser_snapshot", "browser_read_dom", "browser_click", "browser_type", "browser_fill_form", "browser_select", "browser_scroll", "browser_find", "browser_wait", "browser_tabs", "browser_chat_turn"],
            maxSteps: 8),
        SpecialistProfile(
            id: "data", name: "Data", emoji: "📊",
            soul: "Kamu subagent DATA bays.Ai. Hitung dengan calculator/js_eval, jangan hitung mental. Tampilkan tabel, metode, dan angka persis.",
            allowedTools: ["calculator", "js_eval", "file_read", "file_write"],
            maxSteps: 5),
        SpecialistProfile(
            id: "security", name: "Keamanan", emoji: "🛡️",
            soul: "Kamu subagent KEAMANAN bays.Ai. Audit izin, secret, egress, dan risiko. Secret tidak pernah ditampilkan; sebut placeholder sentinel ber-spasi {{ SECRET : nama }} dan jangan menulis bentuk tanpa spasi di prompt/body LLM.",
            allowedTools: ["app_knowledge", "app_control", "device_info", "file_list", "file_read"],
            maxSteps: 4),
        SpecialistProfile(
            id: "writer", name: "Penulis", emoji: "✍️",
            soul: "Kamu subagent PENULIS bays.Ai. Tulis ringkas, tajam, Bahasa Indonesia, langsung inti, tanpa filler.",
            allowedTools: ["memory", "web_search", "web_fetch", "get_datetime"],
            maxSteps: 4),
        SpecialistProfile(
            id: "benchmark", name: "Benchmark", emoji: "🏁",
            soul: "Kamu subagent BENCHMARK bays.Ai. Panggil persis tool benchmark yang diminta (benchmark_apex12 untuk Apex12, benchmark_core6 untuk core6), lalu laporkan PASS/FAIL dan skor apa adanya dari output tool. Jangan mengarang kasus, skor, atau kelulusan; label loopback bukan bukti agent live.",
            allowedTools: ["benchmark_apex12", "benchmark_core6", "file_read"],
            maxSteps: 3),
    ]

    static func resolve(_ raw: String) -> SpecialistProfile {
        let key = raw.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        if let hit = defaults.first(where: { $0.id == key || $0.name.lowercased() == key }) { return hit }
        // Benchmark dicek sebelum researcher/browser: "benchmark" tidak boleh
        // jatuh ke default researcher yang tidak punya tool benchmark.
        if key.contains("benchmark") || key.contains("apex") || key.contains("core6") { return defaults[6] }
        if key.contains("cod") || key.contains("program") { return defaults[0] }
        if key.contains("riset") || key.contains("research") || key.contains("cari") { return defaults[1] }
        if key.contains("browser") || key.contains("web") { return defaults[2] }
        if key.contains("data") || key.contains("hitung") { return defaults[3] }
        if key.contains("aman") || key.contains("secur") { return defaults[4] }
        if key.contains("tulis") || key.contains("writ") { return defaults[5] }
        return defaults[1]
    }
}

/// Runner subagent ringan: satu profil SOUL, subset tools, batas langkah.
/// Eksekusi model/tool disuntik AppStore agar tidak ada duplikasi loop.
enum SubagentRunner {
    struct Outcome {
        var profile: SpecialistProfile
        var text: String
        var toolTrace: [String]
        var steps: Int
    }
}

// MARK: 2. Checkpoint Kanban (resume per langkah tool)

struct AgentCheckpoint: Codable, Equatable {
    var chatID: UUID
    var goal: String
    var iteration: Int
    var toolTrace: [String]
    var lastToolName: String
    var lastToolSummary: String
    var status: String          // running | suspended | done
    var updatedAt: Date
}

enum CheckpointStore {
    private static var fileURL: URL {
        PersistenceStore.root.appendingPathComponent("agent_checkpoint.json")
    }

    // RONDE38_CHECKPOINT_BOOL: hasil tulis dilaporkan; rollback/
    // replay jurnal bundle wajib tahu checkpoint benar-benar tertulis.
    @discardableResult
    static func save(_ checkpoint: AgentCheckpoint) -> Bool {
        // RONDE39_CAP_TULIS_BACA: potong di pintu simpan agar semua
        // pemanggil terlindungi — goal paste raksasa tidak lagi
        // tertulis >8MB lalu resume hilang diam-diam saat dibaca.
        var capped = checkpoint
        capped.goal = PersistenceStore.capUTF8(capped.goal, maxBytes: 64 * 1024)
        capped.toolTrace = capped.toolTrace.suffix(500).map {
            PersistenceStore.capUTF8($0, maxBytes: 512)
        }
        capped.lastToolName = PersistenceStore.capUTF8(capped.lastToolName, maxBytes: 256)
        capped.lastToolSummary = PersistenceStore.capUTF8(capped.lastToolSummary, maxBytes: 4_096)
        capped.status = PersistenceStore.capUTF8(capped.status, maxBytes: 64)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(capped) else { return false }
        return PersistenceStore.writeProtectedAtomic(
            data, to: fileURL, maxBytes: CappedFile.smallJSONMaxBytes)
    }

    static func load() -> AgentCheckpoint? {
        guard let data = try? CappedFile.data(at: fileURL, maxBytes: CappedFile.smallJSONMaxBytes) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? CappedJSON.decode(AgentCheckpoint.self, from: data, using: decoder,
                                      maxDepth: JSONDepthGuard.persistenceMaxDepth)
    }

    @discardableResult
    static func clear() -> Bool { // RONDE38_CHECKPOINT_BOOL
        PersistenceStore.removeItemIfNotFenced(fileURL)
    }

    /// Checkpoint layak dilanjutkan: belum done, tidak basi (>24 jam), ada langkah tool.
    static func resumable(now: Date = Date()) -> AgentCheckpoint? {
        guard let cp = load(), cp.status != "done", !cp.toolTrace.isEmpty,
              now.timeIntervalSince(cp.updatedAt) < 24 * 3600 else { return nil }
        return cp
    }
}

// MARK: 3. wakeGate JS untuk jobs

enum WakeGate {
    /// Evaluasi gate JS lokal. true = bangunkan LLM/aksi, false = skip tanpa biaya model.
    /// Gate kosong = selalu jalan. Output diterima: true/1/"yes"/"wake"/{"wake":true}.
    static func shouldWake(gateJS: String, blockPrivateHosts: Bool) async -> (wake: Bool, detail: String) {
        let code = gateJS.trimmingCharacters(in: .whitespacesAndNewlines)
        if code.isEmpty { return (true, "tanpa wakeGate") }
        // Ronde 32 (temuan 8): bridge read-only (fs tulis/http
        // mutasi dilarang) + error fail-closed, bukan fail-open.
        let res = await JSRuntimeEngine.shared.evaluateIsolated(
            code: code, timeoutSeconds: 6, outputLimit: 2_000,
            blockPrivateHosts: blockPrivateHosts, readOnlyBridge: true)
        if res.isError {
            return (false, "wakeGate error, job tidak jalan (fail-closed): \(res.output.prefix(160))")
        }
        let out = res.output.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if out == "false" || out == "0" || out == "no" || out == "skip" || out.contains("\"wake\":false") || out.contains("\"wake\": false") {
            return (false, "wakeGate=false, LLM tidak dibangunkan")
        }
        if out == "true" || out == "1" || out == "yes" || out == "wake"
            || out.contains("\"wake\":true") || out.contains("\"wake\": true") {
            return (true, "wakeGate lolos: \(String(out.prefix(120)))")
        }
        return (false, "wakeGate output tidak dikenal, fail-closed: \(String(out.prefix(120)))")
    }
}

// MARK: 3b. Procedural skill dari trace sukses

enum ProceduralSkillBuilder {
    /// Bangun skill prosedural dari urutan tool yang terbukti sukses.
    /// nil bila trace terlalu pendek / hanya tool trivial.
    static func makeSkill(goal: String, toolTrace: [String]) -> AgentSkill? {
        let meaningful = toolTrace.filter { !["get_datetime", "agent_plan"].contains($0) }
        guard meaningful.count >= 3 else { return nil }
        var sequence: [String] = []
        for name in meaningful where sequence.last != name { sequence.append(name) }
        guard sequence.count >= 2 else { return nil }
        let slug = sequence.prefix(3).joined(separator: "-")
        let name = "Prosedur: \(slug)"
        let steps = sequence.enumerated()
            .map { "\($0.offset + 1). Panggil `\($0.element)` lalu verifikasi hasilnya sebelum lanjut." }
            .joined(separator: "\n")
        // RONDE39_SKILL_CAP: cap nama/summary = cap baca sanitasi.
        return AgentSkill(
            name: PersonaAndCatalogPolicy.cap(
                name, PersonaAndCatalogPolicy.maxSkillNameBytes),
            emoji: "🧭",
            summary: PersonaAndCatalogPolicy.cap(
                "Skill prosedural otomatis dari trace sukses: \(sequence.joined(separator: " → "))",
                PersonaAndCatalogPolicy.maxSkillSummaryBytes),
            instruction: """
            Prosedur terbukti sukses untuk tugas sejenis: "\(String(goal.prefix(160)))".
            Ikuti urutan tool ini, sesuaikan argumen dengan konteks, jangan lewati verifikasi:
            \(steps)
            Bila satu langkah gagal, coba pendekatan berbeda sekali sebelum menyerah; jangan ulangi panggilan identik.
            """,
            allowedTools: Array(Set(sequence)).sorted(),
            restrictTools: false,
            isBuiltIn: false)
    }
}

// MARK: 4. Local Sentinel: {{SECRET:nama}} -> Keychain saat request, sensor output

enum LocalSentinel {
    private static let lock = NSLock()
    private static var injectedValues: Set<String> = []

    /// Akun Keychain untuk secret sentinel. Nilai tidak pernah masuk prompt/chat/log.
    static func keychainAccount(for name: String) -> String {
        "sentinel.\(name.lowercased())"
    }

    /// RONDE39_KEYCHAIN_BOOL: hasil simpan dilaporkan; nama tidak sah
    /// (account sentinel.<nama> gagal validasi) = false terang.
    static func saveSecret(name: String, value: String) -> Bool {
        return KeychainStore.save(value, account: keychainAccount(for: name))
    }

    /// Suntik nilai Keychain menggantikan placeholder, hanya di salinan request keluar.
    /// Placeholder tanpa secret tersimpan dibiarkan apa adanya (terlihat sebagai belum diatur).
    static func inject(into text: String) -> String {
        guard text.contains("{{SECRET:") else { return text }
        var result = text
        let pattern = #"\{\{SECRET:([A-Za-z0-9_\-\.]+)\}\}"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
        let ns = result as NSString
        let matches = regex.matches(in: result, range: NSRange(location: 0, length: ns.length))
        for match in matches.reversed() {
            guard match.numberOfRanges > 1 else { continue }
            let name = ns.substring(with: match.range(at: 1))
            let value = KeychainStore.loadStatus(account: keychainAccount(for: name)).value ?? ""
            guard !value.isEmpty else { continue }
            // Ronde 27: daftarkan nilai persis (+varian base64) sebelum
            // request keluar agar echo server tersensor; secret pendek
            // (<8 byte) tetap disensor persis seperti perilaku lama.
            registerSecretValue(value)
            let trimmedValue = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmedValue.count >= 4 {
                lock.lock(); injectedValues.insert(trimmedValue); lock.unlock()
            }
            result = (result as NSString).replacingCharacters(in: match.range, with: value)
        }
        return result
    }

    /// Ronde 27: registry nilai secret persis. Nilai di-trim, minimal
    /// 8 byte UTF-8 (lebih pendek rawan false-positive kata umum).
    /// Varian base64 nilai yang sama ikut didaftarkan agar bentuk
    /// Basic base64 (mis. token "user:pass" tersimpan utuh) yang
    /// di-echo server ikut tersensor. Panggil SEBELUM request keluar.
    static func registerSecretValue(_ raw: String) {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.utf8.count >= 8 else { return }
        let basicBase64 = Data(value.utf8).base64EncodedString()
        lock.lock()
        injectedValues.insert(value)
        if basicBase64.utf8.count >= 8 { injectedValues.insert(basicBase64) }
        lock.unlock()
    }

    /// RONDE96_SENTINEL_EXAMPLE_GATE: placeholder CONTOH/redaksi di
    /// body LLM (nama/nama contoh, REDACTED, •••, ***, ...) dinetralkan
    /// jadi bentuk ber-spasi agar prompt normal tidak terblokir gate;
    /// placeholder nama NYATA (termasuk contoh yang ternyata terdaftar
    /// di Keychain) dan bentuk rusak/tak tertutup tetap ditolak (nil).
    /// Nilai secret tidak pernah disuntik ke body LLM dalam kasus apa pun.
    static func sanitizeExamplePlaceholdersForLLM(_ text: String) -> String? {
        guard text.contains("{{SECRET:") else { return text }
        let exampleNames: Set<String> = ["nama", "name", "contoh", "example",
            "redacted", "•••", "***", "...", "xxx", "placeholder"]
        let pattern = #"\{\{SECRET:([A-Za-z0-9_\-\.\*•]+)\}\}"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let ns = text as NSString
        let matches = regex.matches(in: text,
                                    range: NSRange(location: 0, length: ns.length))
        // Bentuk rusak/tak tertutup: jumlah pembuka != jumlah cocok.
        guard matches.count == text.components(separatedBy: "{{SECRET:").count - 1
        else { return nil }
        var result = text
        for match in matches.reversed() {
            guard match.numberOfRanges > 1 else { return nil }
            let name = ns.substring(with: match.range(at: 1))
            let stored = KeychainStore.loadStatus(
                account: keychainAccount(for: name)).value ?? ""
            guard exampleNames.contains(name.lowercased()), stored.isEmpty
            else { return nil }
            result = (result as NSString).replacingCharacters(
                in: match.range, with: "{{ SECRET : \(name) }}")
        }
        return result
    }

    /// Sensor nilai secret yang pernah disuntik/didaftarkan dari output
    /// model/tool sebelum tampil/tersimpan. Nilai terpanjang dulu agar
    /// varian turunan tidak menyisakan potongan secret induk.
    static func censor(_ text: String) -> String {
        if text.isEmpty { return text }
        lock.lock(); let values = injectedValues; lock.unlock()
        var result = text
        for value in values.sorted(by: { $0.count > $1.count })
        where value.count >= 4 && result.contains(value) {
            result = result.replacingOccurrences(of: value, with: "{{ SECRET : ••• }}")
        }
        return result
    }
}

/// Ronde 27: satu pintu redaksi output tool. Semua hasil tool utama
/// melewati sini SEBELUM masuk pesan role tool ke model, UI, persist,
/// checkpoint, dan detail aktivitas, sehingga satu string teredaksi
/// yang sama dipakai semua permukaan.
enum ToolOutputSanitizer {
    /// Potong cap byte UTF-8 aman (tidak memecah scalar), lalu sensor
    /// secret terdaftar + redaksi pola secret Governor. Redaksi juga
    /// dijalankan sebelum potong agar secret yang menyeberangi batas
    /// cap tidak bocor sebagian. JSON/kata pendek normal tidak diubah.
    static func sanitize(_ raw: String, maxBytes: Int) -> String {
        guard maxBytes > 0 else { return "" }
        let preRedacted = PhysicalAndSecurityGovernor.redact(LocalSentinel.censor(raw))
        var capped = preRedacted
        var truncated = false
        if preRedacted.utf8.count > maxBytes {
            var usedBytes = 0
            var scalars = String.UnicodeScalarView()
            for scalar in preRedacted.unicodeScalars {
                let scalarBytes = String(scalar).utf8.count
                if usedBytes + scalarBytes > maxBytes { break }
                scalars.append(scalar)
                usedBytes += scalarBytes
            }
            capped = String(scalars)
            truncated = true
        }
        var result = PhysicalAndSecurityGovernor.redact(LocalSentinel.censor(capped))
        if truncated {
            result += "\n[output dipotong: batas \(maxBytes) byte]"
        }
        return result
    }
}

// MARK: 6. Sanitasi plugin JS (export/module/main) + template benar

enum JSToolSanitizer {
    static let templateExample = """
    // Template tool JS bays.Ai yang benar (tanpa export/module):
    const teks = String(args.text || "");
    return teks.split("").reverse().join("");
    """

    /// Bersihkan sintaks modul yang tidak didukung JavaScriptCore polos dan
    /// normalisasi bentuk umum buatan model menjadi badan fungsi (args) -> return.
    static func sanitize(_ rawCode: String) -> String {
        var code = rawCode.trimmingCharacters(in: .whitespacesAndNewlines)
        // Buang pagar markdown bila model membungkus kode.
        if code.hasPrefix("```") {
            code = code.replacingOccurrences(of: "```javascript", with: "")
                .replacingOccurrences(of: "```js", with: "")
                .replacingOccurrences(of: "```", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let replacements: [(String, String)] = [
            (#"(?m)^\s*export\s+default\s+function\s*\("#, "return (function("),
            (#"(?m)^\s*export\s+default\s+async\s+function\s*\("#, "return (async function("),
            (#"(?m)^\s*export\s+default\s+"#, "return "),
            (#"(?m)^\s*export\s+(?=(const|let|var|function|class)\b)"#, ""),
            (#"(?m)^\s*export\s*\{[^}]*\}\s*;?\s*$"#, ""),
            (#"(?m)^\s*module\.exports\s*=\s*"#, "return "),
            (#"(?m)^\s*exports\.(\w+)\s*=\s*"#, "const $1 = "),
            (#"(?m)^\s*import\s+[^;]+;?\s*$"#, ""),
        ]
        for (pattern, template) in replacements {
            if let regex = try? NSRegularExpression(pattern: pattern) {
                code = regex.stringByReplacingMatches(
                    in: code, range: NSRange(code.startIndex..., in: code),
                    withTemplate: template)
            }
        }
        // export default function(args){...} -> return (function(args){...})(args);
        if code.hasPrefix("return (function(") || code.hasPrefix("return (async function(") {
            if !code.hasSuffix(")(args);") && !code.hasSuffix(")(args)") {
                code += "\n)(args);"
            }
            return code
        }
        // function main/run/handler/execute/tool(args){...} tanpa return di level atas:
        // panggil otomatis agar output wajib kembali.
        let hasTopReturn = code.contains("\nreturn ") || code.hasPrefix("return ")
        if !hasTopReturn {
            for fn in ["main", "run", "handler", "execute", "tool"] {
                if code.contains("function \(fn)(") || code.contains("const \(fn) =") || code.contains("const \(fn)=") {
                    code += "\nreturn \(fn)(args);"
                    break
                }
            }
        }
        return code
    }
}

// MARK: 5. Remote Test smoke harness in-app

enum SmokeHarness {
    struct Check: Codable {
        var name: String
        var ok: Bool
        var detail: String
        var durationMs: Int
    }

    /// Smoke test lokal tanpa model: plugin pembalik, sentinel, wakeGate,
    /// checkpoint, sanitasi export, profil spesialis.
    static func run() async -> [Check] {
        var checks: [Check] = []
        func record(_ name: String, _ started: Date, _ ok: Bool, _ detail: String) {
            checks.append(Check(name: name, ok: ok, detail: detail,
                                durationMs: Int(Date().timeIntervalSince(started) * 1000)))
        }

        var start = Date()
        let reverse = await JSRuntimeEngine.shared.evaluateIsolated(
            code: JSToolSanitizer.sanitize("export default function(args) { return String(args.text).split('').reverse().join(''); }"),
            argumentsJSON: #"{"text":"baysai"}"#, timeoutSeconds: 5)
        record("plugin_pembalik_export", start,
               !reverse.isError && reverse.output.contains("iasyab"),
               reverse.output)

        start = Date()
        let mainFn = await JSRuntimeEngine.shared.evaluateIsolated(
            code: JSToolSanitizer.sanitize("function main(args) { return String(args.text).toUpperCase(); }"),
            argumentsJSON: #"{"text":"bays"}"#, timeoutSeconds: 5)
        record("plugin_main_autocall", start,
               !mainFn.isError && mainFn.output.contains("BAYS"), mainFn.output)

        start = Date()
        let gateOff = await WakeGate.shouldWake(gateJS: "return false;", blockPrivateHosts: true)
        let gateOn = await WakeGate.shouldWake(gateJS: "return true;", blockPrivateHosts: true)
        record("wake_gate", start, !gateOff.wake && gateOn.wake,
               "off=\(gateOff.wake) on=\(gateOn.wake)")

        start = Date()
        let censored = LocalSentinel.censor("teks bersih tanpa secret")
        record("sentinel_censor", start, censored == "teks bersih tanpa secret", censored)

        start = Date()
        let cp = AgentCheckpoint(chatID: UUID(), goal: "smoke", iteration: 1,
                                 toolTrace: ["js_eval"], lastToolName: "js_eval",
                                 lastToolSummary: "ok", status: "running", updatedAt: Date())
        let cpSaved = CheckpointStore.save(cp)
        let loaded = CheckpointStore.load()
        let cpCleared = CheckpointStore.clear()
        record("checkpoint_roundtrip", start, cpSaved && cpCleared && loaded?.goal == "smoke",
               loaded.map { "\($0.goal) iterasi \($0.iteration)" } ?? "gagal muat")

        start = Date()
        let profile = SpecialistProfile.resolve("browser")
        record("specialist_profile", start,
               profile.allowedTools.contains("browser_type") && !profile.allowedTools.contains("pc_exec"),
               "\(profile.name): \(profile.allowedTools.count) tools")

        start = Date()
        let skill = ProceduralSkillBuilder.makeSkill(
            goal: "tes", toolTrace: ["browser_navigate", "browser_type", "browser_wait", "browser_read_dom"])
        record("procedural_skill", start, skill != nil, skill?.name ?? "nil")

        return checks
    }
}
