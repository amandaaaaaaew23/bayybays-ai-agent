import Foundation
import SwiftUI
import CryptoKit

// MARK: - 1. Privacy Gate & Mode Privasi per Chat

enum PrivacyLevel: String, Codable, CaseIterable, Identifiable {
    case publicMode = "public"
    case personal = "personal"
    case secret = "secret"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .publicMode: return "Publik"
        case .personal: return "Personal"
        case .secret: return "Secret (Lokal/API)"
        }
    }

    var shortBadge: String {
        switch self {
        case .publicMode: return "Publik"
        case .personal: return "Personal"
        case .secret: return "Secret"
        }
    }

    var icon: String {
        switch self {
        case .publicMode: return "globe"
        case .personal: return "person.shield"
        case .secret: return "lock.shield.fill"
        }
    }

    var explanation: String {
        switch self {
        case .publicMode:
            return "Boleh memakai semua model termasuk gateway gratis (dengan deteksi peringatan secret)."
        case .personal:
            return "Prioritaskan Zero-Retention (OVH/Ollama/API); memori berlabel Secret tidak disuntikkan ke gateway gratis."
        case .secret:
            return "Diblokir keras dari gateway gratis publik! Hanya dikirim ke Ollama lokal PC (via daemon/LAN) atau Use Model API milikmu."
        }
    }
}

// MARK: - 2. Memori Sejati 5 Lapis

enum MemoryCategory: String, Codable, CaseIterable, Identifiable {
    case fact = "fact"
    case person = "person"
    case project = "project"
    case preference = "preference"
    case episode = "episode"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .fact: return "Fakta"
        case .person: return "Orang"
        case .project: return "Proyek"
        case .preference: return "Preferensi"
        case .episode: return "Episode"
        }
    }

    var icon: String {
        switch self {
        case .fact: return "checkmark.seal"
        case .person: return "person.2"
        case .project: return "hammer"
        case .preference: return "slider.horizontal.3"
        case .episode: return "clock.arrow.circlepath"
        }
    }
}

struct MemoryItem: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var category: MemoryCategory = .fact
    var content: String
    var sensitivity: PrivacyLevel = .personal
    var pinned: Bool = false
    var sourceRef: String = "manual"
    var createdAt: Date = Date()
    var updatedAt: Date = Date()

    init(id: UUID = UUID(), category: MemoryCategory = .fact, content: String,
         sensitivity: PrivacyLevel = .personal, pinned: Bool = false,
         sourceRef: String = "manual", createdAt: Date = Date(), updatedAt: Date = Date()) {
        self.id = id
        self.category = category
        self.content = content
        self.sensitivity = sensitivity
        self.pinned = pinned
        self.sourceRef = sourceRef
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        category = c.ronde31Enum(MemoryCategory.self, forKey: .category, default: .fact)
        content = try c.decodeIfPresent(String.self, forKey: .content) ?? ""
        sensitivity = c.ronde31Enum(PrivacyLevel.self, forKey: .sensitivity, default: .secret) // ronde31-memory-sensitivity-secret
        pinned = try c.decodeIfPresent(Bool.self, forKey: .pinned) ?? false
        sourceRef = try c.decodeIfPresent(String.self, forKey: .sourceRef) ?? "manual"
        createdAt = c.ronde31Date(forKey: .createdAt, default: Date())
        updatedAt = c.ronde31Date(forKey: .updatedAt, default: createdAt)
    }
}

// MARK: - 3. MCP Client Hub Discovered Tools

struct MCPDiscoveredTool: Identifiable, Codable, Equatable {
    var id: String { "\(connectorID.uuidString)::\(remoteName)" }
    var connectorID: UUID
    var connectorName: String
    var remoteName: String
    var description: String
    var parametersJSON: String
    var enabled: Bool = true

    init(connectorID: UUID, connectorName: String, remoteName: String,
         description: String, parametersJSON: String = #"{"type":"object","properties":{}}"#,
         enabled: Bool = true) {
        self.connectorID = connectorID
        self.connectorName = connectorName
        self.remoteName = remoteName
        self.description = description
        self.parametersJSON = parametersJSON
        self.enabled = enabled
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        connectorID = try c.decodeIfPresent(UUID.self, forKey: .connectorID) ?? UUID()
        connectorName = try c.decodeIfPresent(String.self, forKey: .connectorName) ?? "mcp"
        remoteName = try c.decodeIfPresent(String.self, forKey: .remoteName) ?? "tool"
        description = try c.decodeIfPresent(String.self, forKey: .description) ?? ""
        parametersJSON = try c.decodeIfPresent(String.self, forKey: .parametersJSON) ?? #"{"type":"object","properties":{}}"#
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
    }

    /// Nama fungsi aman untuk LLM API (^[a-zA-Z0-9_]{1,60}$).
    var exposedFunctionName: String {
        func slug(_ raw: String, maxLen: Int) -> String {
            let mapped = raw.lowercased().map { ch -> Character in
                (ch.isLetter || ch.isNumber) ? ch : "_"
            }
            let cleaned = String(mapped)
                .replacingOccurrences(of: "__+", with: "_", options: .regularExpression)
                .trimmingCharacters(in: CharacterSet(charactersIn: "_"))
            return String((cleaned.isEmpty ? "srv" : cleaned).prefix(maxLen))
        }
        let sSlug = slug(connectorName, maxLen: 16)
        let tSlug = slug(remoteName, maxLen: 36)
        return "mcp_\(sSlug)_\(tSlug)"
    }

    func toToolSpec() -> ToolSpec {
        ToolSpec(
            name: exposedFunctionName,
            label: "MCP [\(connectorName)]: \(remoteName)",
            description: description.isEmpty ? "Tool '\(remoteName)' dari server MCP \(connectorName)." : description,
            parametersJSON: parametersJSON,
            isMutating: true
        )
    }
}

// MARK: - 4. Suara Dua Arah & Avatar Animatif 60fps

enum AvatarExpression: String, Codable, CaseIterable, Identifiable {
    case idle = "idle"
    case listening = "listening"
    case thinking = "thinking"
    case speaking = "speaking"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .idle: return "Siaga"
        case .listening: return "Mendengarkan"
        case .thinking: return "Berpikir"
        case .speaking: return "Berbicara"
        }
    }
}

struct AvatarConfig: Codable, Equatable {
    var primaryColorHex: String = "#0A84FF"
    var secondaryColorHex: String = "#38BDF8"
    var size: Double = 210
    var showInChatHeader: Bool = false
    var faceStyle: String = "orb" // orb | visor | minimal

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AvatarConfig()
        primaryColorHex = try c.decodeIfPresent(String.self, forKey: .primaryColorHex) ?? d.primaryColorHex
        secondaryColorHex = try c.decodeIfPresent(String.self, forKey: .secondaryColorHex) ?? d.secondaryColorHex
        size = c.ronde31Double(forKey: .size, default: d.size, range: 48...512) // ronde31-avatar-size-clamp
        showInChatHeader = try c.decodeIfPresent(Bool.self, forKey: .showInChatHeader) ?? d.showInChatHeader
        faceStyle = try c.decodeIfPresent(String.self, forKey: .faceStyle) ?? d.faceStyle
    }
}

struct VoiceCallConfig: Codable, Equatable {
    var sttMode: String = "onDevice"        // onDevice | groqWhisper | geminiAudio
    var ttsMode: String = "onDevice"        // onDevice | geminiTTS | openAITTS
    var language: String = "id-ID"
    var voiceIdentifier: String = ""        // kosong = otomatis voice bahasa terpilih
    var rate: Double = 0.50                 // 0.30 ... 0.70
    var pitch: Double = 1.00                // 0.65 ... 1.45
    var bargeInEnabled: Bool = true
    var autoSendSilenceSeconds: Double = 1.4
    var saveTranscriptToChat: Bool = true
    var cloudTTSVoice: String = "Kore"      // Kore/Puck/Aoede (Gemini) atau alloy/nova (OpenAI)

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = VoiceCallConfig()
        sttMode = try c.decodeIfPresent(String.self, forKey: .sttMode) ?? d.sttMode
        ttsMode = try c.decodeIfPresent(String.self, forKey: .ttsMode) ?? d.ttsMode
        language = try c.decodeIfPresent(String.self, forKey: .language) ?? d.language
        voiceIdentifier = try c.decodeIfPresent(String.self, forKey: .voiceIdentifier) ?? d.voiceIdentifier
        rate = c.ronde31Double(forKey: .rate, default: d.rate, range: 0.1...1.0) // ronde31-voice-rate-clamp
        pitch = c.ronde31Double(forKey: .pitch, default: d.pitch, range: 0.5...2.0)
        bargeInEnabled = try c.decodeIfPresent(Bool.self, forKey: .bargeInEnabled) ?? d.bargeInEnabled
        autoSendSilenceSeconds = c.ronde31Double(forKey: .autoSendSilenceSeconds, default: d.autoSendSilenceSeconds, range: 0.3...10)
        saveTranscriptToChat = try c.decodeIfPresent(Bool.self, forKey: .saveTranscriptToChat) ?? d.saveTranscriptToChat
        cloudTTSVoice = try c.decodeIfPresent(String.self, forKey: .cloudTTSVoice) ?? d.cloudTTSVoice
    }
}

// MARK: - 5. Offline Outbox & Sync

struct OutboxItem: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var chatID: UUID? = nil
    var text: String
    var attachments: [Attachment] = []
    var privacyLevel: String = "public"
    var createdAt: Date = Date()
    var statusNote: String = "Menunggu koneksi online"

    init(id: UUID = UUID(), chatID: UUID? = nil, text: String, attachments: [Attachment] = [],
         privacyLevel: String = "public", createdAt: Date = Date(), statusNote: String = "Menunggu koneksi online") {
        self.id = id
        self.chatID = chatID
        self.text = text
        self.attachments = attachments
        self.privacyLevel = privacyLevel
        self.createdAt = createdAt
        self.statusNote = statusNote
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        chatID = try c.decodeIfPresent(UUID.self, forKey: .chatID)
        text = try c.decodeIfPresent(String.self, forKey: .text) ?? ""
        attachments = c.ronde31LossyArray(Attachment.self, forKey: .attachments, default: [])
        privacyLevel = PrivacyLevel(rawValue: (try? c.decodeIfPresent(String.self, forKey: .privacyLevel)) ?? "")?.rawValue ?? PrivacyLevel.secret.rawValue // ronde31-outbox-privacy-secret
        createdAt = c.ronde31Date(forKey: .createdAt, default: Date())
        statusNote = try c.decodeIfPresent(String.self, forKey: .statusNote) ?? "Menunggu koneksi online"
    }
}

// MARK: - 6. Multi-Agent Ringan ("Tim Agent")

enum TeamAgentRole: String, Codable, CaseIterable, Identifiable {
    case researcher = "researcher"
    case coder = "coder"
    case reviewer = "reviewer"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .researcher: return "Riset"
        case .coder: return "Coder"
        case .reviewer: return "Reviewer"
        }
    }

    var emoji: String {
        switch self {
        case .researcher: return "🔎"
        case .coder: return "💻"
        case .reviewer: return "🛡️"
        }
    }

    var roleInstruction: String {
        switch self {
        case .researcher:
            return "Kamu Sub-Agent RISET. Kumpulkan fakta akurat, data relevan, dan konteks penting. Pakai tool baca/search bila perlu. Ringkas temuan dalam poin padat bernomor."
        case .coder:
            return "Kamu Sub-Agent CODER & EKSEKUTOR. Susun kode lengkap, perhitungan, atau langkah teknis praktis yang benar. Uji dengan calculator/js_eval bila relevan."
        case .reviewer:
            return "Kamu Sub-Agent REVIEWER & KRITIKUS. Periksa potensi celah logika, edge-case, keamanan, batas platform, dan berikan koreksi tajam agar solusi akhir tangguh."
        }
    }
}

struct TeamAgentConfig: Codable, Equatable {
    var activeRoles: [TeamAgentRole] = TeamAgentRole.allCases
    var maxStepsPerAgent: Int = 2
    var maxTokensPerAgent: Int = 2048
    /// Opsional override profil provider per role (key = role.rawValue, value = profile.id.uuidString). Kosong = pakai model aktif.
    var roleProfileOverrides: [String: String] = [:]

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = TeamAgentConfig()
        // ronde31-teamrole-unknown-reviewer: peran tak dikenal -> reviewer, bukan gagal total.
        let rawRoles = (try? c.decodeIfPresent([String].self, forKey: .activeRoles)) ?? nil
        let decodedRoles = rawRoles?.map { TeamAgentRole(rawValue: $0) ?? .reviewer } ?? d.activeRoles
        var uniqRoles: [TeamAgentRole] = []
        for r in decodedRoles where !uniqRoles.contains(r) { uniqRoles.append(r) }
        activeRoles = uniqRoles.isEmpty ? [.reviewer] : Array(uniqRoles.prefix(3))
        maxStepsPerAgent = c.ronde31Int(forKey: .maxStepsPerAgent, default: d.maxStepsPerAgent, range: 1...6)
        maxTokensPerAgent = c.ronde31Int(forKey: .maxTokensPerAgent, default: d.maxTokensPerAgent, range: 256...16384)
        roleProfileOverrides = try c.decodeIfPresent([String: String].self, forKey: .roleProfileOverrides) ?? [:]
    }
}

struct TeamAgentProgressItem: Identifiable, Equatable {
    var id: String { role.rawValue }
    var role: TeamAgentRole
    var status: String       // waiting | running | done | error
    var stepInfo: String
    var modelLabel: String
    var output: String
}

// MARK: - 7. Marketplace Skill & Tool Lokal (Terverifikasi SHA-256)

struct MarketplacePermissionManifest: Codable, Equatable {
    enum CodingKeys: String, CodingKey {
        case filesystemWorkspace, networkHTTP, networkDomains
        case localShell, remotePC, deviceSensors
    }
    var filesystemWorkspace: Bool = false
    var networkHTTP: Bool = false
    var networkDomains: [String] = []
    var localShell: Bool = false
    var remotePC: Bool = false
    var deviceSensors: [String] = []

    var summaryLines: [String] {
        var lines: [String] = []
        if filesystemWorkspace { lines.append("📁 Baca/Tulis File Workspace Sandbox") }
        if networkHTTP {
            let dom = networkDomains.isEmpty ? "domain eksternal" : networkDomains.joined(separator: ", ") + " + subdomain, http/https" // RONDE63_GRANT_SUMMARY
            lines.append("🌐 Akses Jaringan HTTP (\(dom))")
        }
        if localShell { lines.append("⌨️ Eksekusi Mini-Shell Lokal") }
        if remotePC { lines.append("🖥️ Akses Tool Remote PC / VM (butuh izin)") }
        if !deviceSensors.isEmpty { lines.append("📱 Fitur iOS: \(deviceSensors.joined(separator: ", "))") }
        if lines.isEmpty { lines.append("✅ Murni Instruksi / Komputasi Memori (Tanpa Izin Sensitif)") }
        return lines
    }
}

/// RONDE62_MANIFEST_UNKNOWN_KEYS: key izin tak dikenal ditolak
/// terang, bukan diabaikan diam-diam (izin masa depan tidak hilang).
extension MarketplacePermissionManifest {
    private struct AnyKey62: CodingKey {
        var stringValue: String
        var intValue: Int?
        init?(stringValue: String) { self.stringValue = stringValue; self.intValue = nil }
        init?(intValue: Int) { self.stringValue = String(intValue); self.intValue = intValue }
    }
    init(from decoder: Decoder) throws {
        let raw = try decoder.container(keyedBy: AnyKey62.self)
        let known: Set<String> = ["filesystemWorkspace", "networkHTTP",
            "networkDomains", "localShell", "remotePC", "deviceSensors"]
        guard raw.allKeys.allSatisfy({ known.contains($0.stringValue) }) else {
            throw DecodingError.dataCorrupted(.init(
                codingPath: decoder.codingPath,
                debugDescription: "RONDE62_MANIFEST_UNKNOWN_KEYS: key izin manifest tak dikenal"))
        }
        let c = try decoder.container(keyedBy: CodingKeys.self)
        filesystemWorkspace = try c.decodeIfPresent(Bool.self, forKey: .filesystemWorkspace) ?? false
        networkHTTP = try c.decodeIfPresent(Bool.self, forKey: .networkHTTP) ?? false
        networkDomains = try c.decodeIfPresent([String].self, forKey: .networkDomains) ?? []
        localShell = try c.decodeIfPresent(Bool.self, forKey: .localShell) ?? false
        remotePC = try c.decodeIfPresent(Bool.self, forKey: .remotePC) ?? false
        deviceSensors = try c.decodeIfPresent([String].self, forKey: .deviceSensors) ?? []
    }
}

struct MarketplacePackage: Identifiable, Codable, Equatable {
    var id: String
    var name: String
    var emoji: String
    var author: String
    var version: String
    var summary: String
    var skill: AgentSkill?
    var jsTool: CustomJSTool?
    var permissions: MarketplacePermissionManifest
    var sha256: String

    init(id: String, name: String, emoji: String, author: String = "bays.Ai Community",
         version: String = "1.0.0", summary: String,
         skill: AgentSkill? = nil, jsTool: CustomJSTool? = nil,
         permissions: MarketplacePermissionManifest, sha256: String? = nil) {
        self.id = id
        self.name = name
        self.emoji = emoji
        self.author = author
        self.version = version
        self.summary = summary
        self.skill = skill
        self.jsTool = jsTool
        self.permissions = permissions
        self.sha256 = ""
        self.sha256 = sha256 ?? Self.computeSHA256(for: self)
    }

    static func canonicalPayload(for pkg: MarketplacePackage) -> String {
        // RONDE54_MARKETPLACE_CHECKSUM_V2: checksum mencakup manifest
        // izin + enabled/requireConfirmation/timeout/restrictTools;
        // paket lama ber-checksum v1 ditolak mismatch (terang), paket
        // tanpa checksum tetap jalur pengakuan risiko.
        let skillPart = pkg.skill.map { "\($0.name)|\($0.instruction)|\($0.allowedTools.sorted().joined(separator: ","))|restrict=\($0.restrictTools)" } ?? "-"
        let jsPart = pkg.jsTool.map { "\($0.sanitizedName)|\($0.code)|enabled=\($0.enabled)|confirm=\($0.requireConfirmation)|timeout=\($0.timeoutSeconds)" } ?? "-"
        let p = pkg.permissions
        let permPart = "fs=\(p.filesystemWorkspace)|http=\(p.networkHTTP)|dom=\(p.networkDomains.sorted().joined(separator: ","))|shell=\(p.localShell)|pc=\(p.remotePC)|sensor=\(p.deviceSensors.sorted().joined(separator: ","))"
        return "v2|\(pkg.id)|\(pkg.version)|\(skillPart)|\(jsPart)|\(permPart)"
    }

    static func computeSHA256(for pkg: MarketplacePackage) -> String {
        let payload = canonicalPayload(for: pkg)
        let digest = SHA256.hash(data: Data(payload.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    func verifyIntegrity() -> (ok: Bool, expected: String, actual: String) {
        let trimmedExpected = sha256.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let actual = Self.computeSHA256(for: self)
        if trimmedExpected.isEmpty {
            return (true, "(tanpa checksum)", actual)
        }
        return (trimmedExpected == actual, trimmedExpected, actual)
    }

    static func detectPermissions(skill: AgentSkill?, jsTool: CustomJSTool?) -> MarketplacePermissionManifest {
        var m = MarketplacePermissionManifest()
        let tools = Set(skill?.allowedTools ?? [])
        if tools.contains("file_write") || tools.contains("file_read") || tools.contains("file_list") {
            m.filesystemWorkspace = true
        }
        if tools.contains("web_fetch") || tools.contains("web_search") || tools.contains("http_request") {
            m.networkHTTP = true
        }
        if tools.contains("shell_exec") { m.localShell = true }
        if tools.contains(where: { $0.hasPrefix("pc_") || $0.hasPrefix("vm_") }) { m.remotePC = true }
        for sensorTool in ["location_current", "contacts_search", "calendar_events", "calendar_create", "reminder_create"] where tools.contains(sensorTool) {
            m.deviceSensors.append(sensorTool)
        }
        if let code = jsTool?.code {
            let js = detectJSPermissions62(code: code)
            if js.filesystemWorkspace { m.filesystemWorkspace = true }
            if js.networkHTTP { m.networkHTTP = true }
        }
        return m
    }

    /// RONDE62_GRANTED_PERMISSIONS: deteksi izin dari kode JS saja.
    /// Substring obfuscated yang lolos deteksi tidak mendapat izin,
    /// dan runtime menolak bridge-nya (gate di native block).
    static func detectJSPermissions62(code: String) -> MarketplacePermissionManifest {
        var m = MarketplacePermissionManifest()
        if code.contains("fs.") || code.contains("__native_fs") {
            m.filesystemWorkspace = true
        }
        if code.contains("http.") || code.contains("__native_http") {
            m.networkHTTP = true
        }
        return m
    }

    /// Izin yang benar-benar ditegakkan untuk JS tool paket ini:
    /// hasil deteksi yang ditampilkan ke user; domain deklarasi
    /// manifest hanya mempersempit, tidak pernah memperluas.
    static func grantedPermissions62(
        for pkg: MarketplacePackage) -> MarketplacePermissionManifest {
        var g = detectPermissions(skill: nil, jsTool: pkg.jsTool)
        if g.networkHTTP { g.networkDomains = pkg.permissions.networkDomains }
        return g
    }

    /// Ringkasan izin yang ditampilkan sheet install (skill + JS),
    /// selaras dengan yang ditegakkan.
    static func displayPermissions62(
        for pkg: MarketplacePackage) -> MarketplacePermissionManifest {
        var d = detectPermissions(skill: pkg.skill, jsTool: pkg.jsTool)
        if d.networkHTTP { d.networkDomains = pkg.permissions.networkDomains }
        return d
    }

    static var builtInCatalog: [MarketplacePackage] {
        [
            MarketplacePackage(
                id: "bays.jwt-json-inspector",
                name: "JWT & JSON Inspector",
                emoji: "🔐",
                author: "bays.Ai Core",
                version: "1.0.0",
                summary: "Dekode header/payload token JWT secara lokal (offline) & periksa masa berlaku exp tanpa kirim ke server luar.",
                jsTool: CustomJSTool(
                    name: "jwt_inspect",
                    label: "Dekode JWT Lokal",
                    description: "Dekode header dan payload JWT secara offline dan cek timestamp exp/iat.",
                    parameters: [JSToolParam(name: "token", type: "string", description: "String JWT (header.payload.sig)", required: true)],
                    code: """
                    const raw = String(args.token || "").trim();
                    const parts = raw.split(".");
                    if (parts.length < 2) return { error: "Format bukan JWT valid (minimal 2 segmen)." };
                    function b64url(s) {
                      let b = s.replace(/-/g, "+").replace(/_/g, "/");
                      while (b.length % 4) b += "=";
                      return crypto.base64Decode(b);
                    }
                    const header = JSON.parse(b64url(parts[0]) || "{}");
                    const payload = JSON.parse(b64url(parts[1]) || "{}");
                    let expInfo = "tanpa exp";
                    if (typeof payload.exp === "number") {
                      const diffSec = Math.round(payload.exp - Date.now() / 1000);
                      expInfo = diffSec > 0 ? ("masih berlaku " + diffSec + " detik") : ("KEDALUWARSA " + Math.abs(diffSec) + " detik lalu");
                    }
                    return { header, payload, expiryStatus: expInfo };
                    """,
                    enabled: true,
                    requireConfirmation: false,
                    timeoutSeconds: 4
                ),
                permissions: MarketplacePermissionManifest()
            ),
            MarketplacePackage(
                id: "bays.csv-quick-stats",
                name: "CSV Stats & Markdown Table",
                emoji: "📈",
                author: "bays.Ai Core",
                version: "1.0.0",
                summary: "Hitung jumlah baris, min, max, sum, dan rata-rata kolom numerik CSV serta ubah cuplikan jadi tabel Markdown.",
                jsTool: CustomJSTool(
                    name: "csv_quick_stats",
                    label: "Analisis Cepat CSV",
                    description: "Analisis teks CSV: ringkasan statistik kolom numerik dan preview tabel Markdown.",
                    parameters: [JSToolParam(name: "csv_text", type: "string", description: "Isi CSV dengan baris pertama sebagai header", required: true)],
                    code: """
                    const lines = String(args.csv_text || "").trim().split(/\\r?\\n/).filter(Boolean);
                    if (lines.length < 2) return { error: "CSV butuh header + minimal 1 baris data." };
                    const headers = lines[0].split(",").map(s => s.trim());
                    const rows = lines.slice(1).map(l => l.split(",").map(s => s.trim()));
                    const stats = {};
                    headers.forEach((h, idx) => {
                      const nums = rows.map(r => Number(r[idx])).filter(n => !Number.isNaN(n));
                      if (nums.length > 0) {
                        const sum = nums.reduce((a, b) => a + b, 0);
                        stats[h] = { count: nums.length, min: Math.min(...nums), max: Math.max(...nums), sum: sum, avg: Number((sum / nums.length).toFixed(4)) };
                      }
                    });
                    return { rowCount: rows.length, columns: headers, numericStats: stats };
                    """,
                    enabled: true,
                    requireConfirmation: false,
                    timeoutSeconds: 6
                ),
                permissions: MarketplacePermissionManifest()
            ),
            MarketplacePackage(
                id: "bays.finance-roi-calc",
                name: "Kalkulator Finansial & ROI",
                emoji: "💰",
                author: "bays.Ai Core",
                version: "1.0.0",
                summary: "Hitung CAGR, bunga majemuk, cicilan bulanan, dan rasio risk-reward secara deterministik.",
                jsTool: CustomJSTool(
                    name: "finance_roi_calc",
                    label: "Kalkulator ROI & Majemuk",
                    description: "Hitung pertumbuhan bunga majemuk dan ROI: principal, monthly_add, annual_rate_pct, years.",
                    parameters: [
                        JSToolParam(name: "principal", type: "number", description: "Modal awal", required: true),
                        JSToolParam(name: "monthly_add", type: "number", description: "Tambahan rutin per bulan", required: false),
                        JSToolParam(name: "annual_rate_pct", type: "number", description: "Bunga/return tahunan (%)", required: true),
                        JSToolParam(name: "years", type: "number", description: "Durasi tahun", required: true),
                    ],
                    code: """
                    const p = Number(args.principal || 0);
                    const m = Number(args.monthly_add || 0);
                    const r = Number(args.annual_rate_pct || 0) / 100 / 12;
                    const months = Math.max(1, Math.round(Number(args.years || 1) * 12));
                    let bal = p;
                    for (let i = 0; i < months; i++) { bal = bal * (1 + r) + m; }
                    const invested = p + m * months;
                    return {
                      months: months,
                      totalInvested: Math.round(invested),
                      finalBalance: Math.round(bal),
                      netProfit: Math.round(bal - invested),
                      roiPercent: invested > 0 ? Number(((bal - invested) / invested * 100).toFixed(2)) : 0
                    };
                    """,
                    enabled: true,
                    requireConfirmation: false,
                    timeoutSeconds: 4
                ),
                permissions: MarketplacePermissionManifest()
            ),
            MarketplacePackage(
                id: "bays.workspace-note-logger",
                name: "Workspace Note Logger",
                emoji: "📓",
                author: "bays.Ai Core",
                version: "1.0.0",
                summary: "Catat jurnal/log ber-timestamp otomatis ke file Markdown di AgentWorkspace.",
                jsTool: CustomJSTool(
                    name: "workspace_append_log",
                    label: "Tulis Log Jurnal Workspace",
                    description: "Tambahkan entri catatan ber-timestamp ke file log Markdown di workspace sandbox.",
                    parameters: [
                        JSToolParam(name: "file_name", type: "string", description: "Nama file mis. notes.md", required: false),
                        JSToolParam(name: "entry", type: "string", description: "Isi catatan", required: true),
                    ],
                    code: """
                    const fn = String(args.file_name || "journal.md").replace(/[^a-zA-Z0-9._-]/g, "_");
                    const now = new Date().toISOString();
                    const line = "- [" + now + "] " + String(args.entry || "").trim() + "\\n";
                    fs.append(fn, line);
                    return { ok: true, file: fn, writtenChars: line.length };
                    """,
                    enabled: true,
                    requireConfirmation: true,
                    timeoutSeconds: 4
                ),
                permissions: MarketplacePermissionManifest(filesystemWorkspace: true)
            ),
            MarketplacePackage(
                id: "bays.ubuntu-sre-skill",
                name: "Ubuntu SRE & Self-Host Architect",
                emoji: "🐧",
                author: "bays.Ai Core",
                version: "1.0.0",
                summary: "Paket skill spesialis administrasi Ubuntu 24.04, systemd hardening, Tailscale, SQLite WAL, dan Docker/Incus.",
                skill: AgentSkill(
                    name: "Ubuntu SRE Architect",
                    emoji: "🐧",
                    summary: "Hardening Ubuntu, systemd, Tailscale, Docker/Incus & diagnosa server",
                    instruction: """
                    [SKILL: UBUNTU SRE ARCHITECT]
                    Berikan perintah Linux/Ubuntu yang idempoten, aman, dan menjelaskan risiko sebelum aksi destruktif. \
                    Utamakan systemd service dengan Restart=always, firewall/Tailscale privat tanpa ekspos port publik liar, \
                    serta verifikasi status layanan (systemctl status, journalctl -n 50, ss -tulpn, df -h).
                    """,
                    allowedTools: ["pc_list", "pc_status", "pc_exec", "pc_file", "vm_list", "vm_sandbox_exec", "shell_exec"],
                    restrictTools: false
                ),
                permissions: MarketplacePermissionManifest(localShell: true, remotePC: true)
            ),
            MarketplacePackage(
                id: "bays.security-auditor-skill",
                name: "Security & Privacy Code Auditor",
                emoji: "🛡️",
                author: "bays.Ai Core",
                version: "1.0.0",
                summary: "Audit celah injeksi, kebocoran kredensial, race condition, dan validasi input pada kode Swift/Python/JS.",
                skill: AgentSkill(
                    name: "Security Auditor",
                    emoji: "🛡️",
                    summary: "Audit keamanan kode: OWASP, rahasia/PII, path traversal, auth & concurrency",
                    instruction: """
                    [SKILL: SECURITY & PRIVACY AUDITOR]
                    Tinjau kode atau arsitektur dengan kacamata auditor keamanan ketat: \
                    1) Cek kebocoran secret/token, path traversal, SSRF, SQL/command injection, dan race condition. \
                    2) Klasifikasikan temuan berdasarkan tingkat keparahan (Kritis / Tinggi / Sedang / Rendah) beserta bukti baris dan patch perbaikan konkret.
                    """,
                    allowedTools: ["file_list", "file_read", "shell_exec", "js_eval"],
                    restrictTools: false
                ),
                permissions: MarketplacePermissionManifest(filesystemWorkspace: true, localShell: true)
            ),
        ]
    }
}

// MARK: - 8. Self-Improvement & Evaluasi

struct EvalLogEntry: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var timestamp: Date = Date()
    var kind: String            // "tool" | "reply"
    var name: String            // nama tool atau nama model
    var succeeded: Bool
    var durationMs: Int
    var rating: Int? = nil      // 1 (positif), -1 (negatif), nil
    var detail: String = ""
    var messageID: UUID? = nil

    init(id: UUID = UUID(), timestamp: Date = Date(), kind: String, name: String,
         succeeded: Bool, durationMs: Int, rating: Int? = nil, detail: String = "", messageID: UUID? = nil) {
        self.id = id
        self.timestamp = timestamp
        self.kind = kind
        self.name = name
        self.succeeded = succeeded
        self.durationMs = durationMs
        self.rating = rating
        self.detail = detail
        self.messageID = messageID
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        timestamp = c.ronde31Date(forKey: .timestamp, default: Date())
        kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? "tool"
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        succeeded = try c.decodeIfPresent(Bool.self, forKey: .succeeded) ?? true
        durationMs = c.ronde31Int(forKey: .durationMs, default: 0, range: 0...86400000)
        rating = c.ronde31OptionalInt(forKey: .rating, range: -1...1)
        detail = try c.decodeIfPresent(String.self, forKey: .detail) ?? ""
        messageID = try c.decodeIfPresent(UUID.self, forKey: .messageID)
    }
}

struct ImprovementProposal: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var createdAt: Date = Date()
    var targetKind: String      // "persona" | "skill"
    var targetID: UUID?
    var targetName: String
    var reason: String
    var proposedText: String
    var previousSnapshot: String
    var status: String = "pending" // pending | applied | rejected | rolledBack

    init(id: UUID = UUID(), createdAt: Date = Date(), targetKind: String, targetID: UUID?,
         targetName: String, reason: String, proposedText: String,
         previousSnapshot: String, status: String = "pending") {
        self.id = id
        self.createdAt = createdAt
        self.targetKind = targetKind
        self.targetID = targetID
        self.targetName = targetName
        self.reason = reason
        self.proposedText = proposedText
        self.previousSnapshot = previousSnapshot
        self.status = status
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        createdAt = c.ronde31Date(forKey: .createdAt, default: Date())
        targetKind = try c.decodeIfPresent(String.self, forKey: .targetKind) ?? "persona"
        targetID = try c.decodeIfPresent(UUID.self, forKey: .targetID)
        targetName = try c.decodeIfPresent(String.self, forKey: .targetName) ?? "Persona Aktif"
        reason = try c.decodeIfPresent(String.self, forKey: .reason) ?? ""
        proposedText = try c.decodeIfPresent(String.self, forKey: .proposedText) ?? ""
        previousSnapshot = try c.decodeIfPresent(String.self, forKey: .previousSnapshot) ?? ""
        status = try c.decodeIfPresent(String.self, forKey: .status) ?? "pending"
    }
}

// MARK: - 9. PC Daemon v3 Models (Jobs 24/7, Notifier Telegram/ntfy, Ollama Lokal)

struct PCJobItem: Identifiable, Codable, Equatable {
    var id: String
    var name: String
    var schedule: String        // every:30m | daily:07:30 | once
    var kind: String            // shell | ollama_prompt
    var command: String
    var tier: String            // auto | approval
    var enabled: Bool
    var status: String          // idle | running | succeeded | failed | awaiting_approval
    var notifyOnFinish: Bool
    var lastRunAt: String?
    var lastExitCode: Int?
    var lastOutputPreview: String?
}

struct PCJobRunItem: Identifiable, Codable, Equatable {
    var id: String
    var jobId: String
    var startedAt: String
    var finishedAt: String?
    var status: String
    var exitCode: Int
    var output: String
}

struct PCNotifierConfig: Codable, Equatable {
    var telegramEnabled: Bool = false
    var telegramBotToken: String = ""
    var telegramChatId: String = ""
    var ntfyEnabled: Bool = false
    var ntfyServerUrl: String = "https://ntfy.sh"
    var ntfyTopic: String = ""
    var ntfyToken: String = ""
}

struct PCOllamaStatus: Codable, Equatable {
    var installed: Bool = false
    var running: Bool = false
    var endpoint: String = "http://127.0.0.1:11434"
    var models: [String] = []
    var ramTotalMB: Int = 0
    var recommendedModel: String = "gemma4:e4b"
    var pullStatus: String = ""
}

// MARK: - 10. Full App Backup Bundle v3 (Satu File JSON Lengkap)

/// RONDE42_FULL_BUNDLE_CHECKSUM: manifest integritas bundle penuh
/// (pola ronde41 exportAll). Opsional di bundle: bundle lama tanpa
/// manifest+checksum tetap diterima legacy; tepat satu ada atau
/// mismatch = ditolak di PersistenceStore.importFullBundle.
/// Checksum = integritas anti-korup, bukan tanda tangan.
struct FullBundleManifest: Codable {
    var format: String
    var schemaVersion: Int
    var chatCount: Int
    var messageCount: Int
    var memoryCount: Int
    var evalLogCount: Int
    var proposalCount: Int
    var outboxCount: Int
    var hasKeychainVault: Bool
    var checksumAlgorithm: String
}

struct FullAppBackupBundle: Codable {
    var appName: String = "bays.Ai"
    var appVersion: String = "3.1"
    var schemaVersion: Int = 3
    var exportedAt: Date = Date()
    var settings: AppSettings
    var chats: [Chat]
    var memories: [MemoryItem]
    var evalLogs: [EvalLogEntry]
    var proposals: [ImprovementProposal]
    var outbox: [OutboxItem]
    /// Hanya diisi bila user mengekspor cadangan terenkripsi AES-256-GCM dengan opsi Vault Keychain.
    var keychainVault: [String: String]? = nil
    /// RONDE42_FULL_BUNDLE_CHECKSUM: diisi exportFullBundle saja;
    /// kunci baru diabaikan importer versi lama.
    var fullBundleManifest: FullBundleManifest? = nil
    var fullBundleChecksum: String? = nil

    init(appName: String = "bays.Ai",
         appVersion: String = "3.1",
         schemaVersion: Int = 3,
         exportedAt: Date = Date(),
         settings: AppSettings,
         chats: [Chat],
         memories: [MemoryItem],
         evalLogs: [EvalLogEntry],
         proposals: [ImprovementProposal],
         outbox: [OutboxItem],
         keychainVault: [String: String]? = nil,
         fullBundleManifest: FullBundleManifest? = nil,
         fullBundleChecksum: String? = nil) {
        self.appName = appName
        self.appVersion = appVersion
        self.schemaVersion = schemaVersion
        self.exportedAt = exportedAt
        self.settings = settings
        self.chats = chats
        self.memories = memories
        self.evalLogs = evalLogs
        self.proposals = proposals
        self.outbox = outbox
        self.keychainVault = keychainVault
        self.fullBundleManifest = fullBundleManifest
        self.fullBundleChecksum = fullBundleChecksum
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        appName = try c.decodeIfPresent(String.self, forKey: .appName) ?? "bays.Ai"
        appVersion = try c.decodeIfPresent(String.self, forKey: .appVersion) ?? "3.0"
        schemaVersion = c.ronde31Int(forKey: .schemaVersion, default: 3, range: 0...1000000) // ronde31-bundle-schema-preserved-for-reject
        exportedAt = c.ronde31Date(forKey: .exportedAt, default: Date())
        settings = try c.decode(AppSettings.self, forKey: .settings)
        chats = c.ronde31LossyArray(Chat.self, forKey: .chats, default: [])
        memories = c.ronde31LossyArray(MemoryItem.self, forKey: .memories, default: [])
        evalLogs = c.ronde31LossyArray(EvalLogEntry.self, forKey: .evalLogs, default: [])
        proposals = c.ronde31LossyArray(ImprovementProposal.self, forKey: .proposals, default: [])
        outbox = c.ronde31LossyArray(OutboxItem.self, forKey: .outbox, default: [])
        keychainVault = try c.decodeIfPresent([String: String].self, forKey: .keychainVault)
        // RONDE42_FULL_BUNDLE_CHECKSUM: manifest/checksum korup =
        // nil di sini, lalu importFullBundle menolak karena tepat
        // satu dari keduanya terbaca (bukan legacy diam-diam).
        fullBundleManifest = try? c.decodeIfPresent(
            FullBundleManifest.self, forKey: .fullBundleManifest)
        fullBundleChecksum = try? c.decodeIfPresent(
            String.self, forKey: .fullBundleChecksum)
    }
}
