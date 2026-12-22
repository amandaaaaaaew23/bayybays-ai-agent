import Foundation
import Network
import Observation
import CryptoKit
import Security

// MARK: - 1. Network Monitor, Offline Outbox Queue, & E2E Backup Service

@Observable
@MainActor
final class NetworkSyncService {
    var isOnline = true
    var connectionLabel = "Online"
    var outbox: [OutboxItem] = []
    var isSyncingPC = false
    var syncStatusMessage: String?

    /// Dipanggil saat koneksi kembali online dan ada item di outbox
    var onAutoFlushOutbox: (() -> Void)?

    private let monitor = NWPathMonitor()
    private let monitorQueue = DispatchQueue(label: "com.bayybays.mandyagent.netmonitor")

    init() {
        outbox = PersistenceStore.loadOutbox()
        startMonitor()
    }

    private func startMonitor() {
        let mon = monitor
        mon.pathUpdateHandler = { [weak self] path in
            let online = (path.status == .satisfied)
            let label: String
            if !online {
                label = "Offline"
            } else if path.usesInterfaceType(.wifi) {
                label = "Wi-Fi"
            } else if path.usesInterfaceType(.cellular) {
                label = "Seluler"
            } else {
                label = "Online"
            }
            Task { @MainActor [weak self] in
                guard let self else { return }
                let wasOffline = !self.isOnline
                self.isOnline = online
                self.connectionLabel = label
                if wasOffline && online && !self.outbox.isEmpty {
                    self.onAutoFlushOutbox?()
                }
            }
        }
        mon.start(queue: monitorQueue)
    }

    /// RONDE39_SAVE_BOOL: antrean hanya berubah bila tertulis;
    /// gagal = rollback (item tidak hilang diam-diam, tidak dobel
    /// kirim sesudah restart).
    @discardableResult
    func enqueue(chatID: UUID?, text: String, attachments: [Attachment], privacy: PrivacyLevel) -> Bool {
        let item = OutboxItem(
            chatID: chatID,
            text: text,
            attachments: attachments,
            privacyLevel: privacy.rawValue,
            statusNote: "Menunggu jaringan online"
        )
        let before = outbox
        outbox.append(item)
        if !PersistenceStore.saveOutbox(outbox) {
            outbox = before
            return false
        }
        return true
    }

    @discardableResult
    func removeOutboxItem(id: UUID) -> Bool {
        let before = outbox
        outbox.removeAll { $0.id == id }
        if !PersistenceStore.saveOutbox(outbox) {
            outbox = before
            return false
        }
        return true
    }

    func popNextOutboxItem() -> OutboxItem? {
        guard !outbox.isEmpty else { return nil }
        let before = outbox
        let first = outbox.removeFirst()
        if !PersistenceStore.saveOutbox(outbox) {
            outbox = before
            return nil
        }
        return first
    }

    /// RONDE39_RELOAD_ALL_RESTORE
    func reloadOutboxAfterRestore() {
        outbox = PersistenceStore.loadOutbox()
    }

    // MARK: - Enkripsi Vault AES-256-GCM + PBKDF2-HMAC-SHA256 (Kompatibel Cadangan Lama)

    private static func derivePBKDF2SHA256Key(passphrase: String, salt: Data, iterations: Int) -> SymmetricKey {
        let passKey = SymmetricKey(data: Data(passphrase.utf8))
        var blockIndexBE = UInt32(1).bigEndian
        var initialMsg = salt
        withUnsafeBytes(of: &blockIndexBE) { initialMsg.append(contentsOf: $0) }

        var u = Data(HMAC<SHA256>.authenticationCode(for: initialMsg, using: passKey))
        var derived = [UInt8](u)
        let rounds = max(iterations, 1000)
        if rounds > 1 {
            for _ in 2...rounds {
                u = Data(HMAC<SHA256>.authenticationCode(for: u, using: passKey))
                let uBytes = [UInt8](u)
                for idx in 0..<derived.count {
                    derived[idx] ^= uBytes[idx]
                }
            }
        }
        return SymmetricKey(data: Data(derived))
    }

    static func encryptAESGCM(plainData: Data, passphrase: String) throws -> Data {
        var saltBytes = [UInt8](repeating: 0, count: 16)
        // ronde30: RNG fail-closed — salt nol bila SecRandom gagal
        // membuat kunci terprediksi; semua pemanggil lain sudah guard.
        guard SecRandomCopyBytes(kSecRandomDefault, saltBytes.count, &saltBytes) == errSecSuccess else {
            throw NSError(domain: "crypto", code: 3, userInfo: [NSLocalizedDescriptionKey: "Gagal membuat salt acak untuk enkripsi cadangan."])
        }
        let salt = Data(saltBytes)
        // ronde30: 25_000 terlalu lemah untuk PBKDF2-HMAC-SHA256.
        // Iterasi tersimpan di wrapper dan dekripsi membacanya dari
        // file (cap 300_000), jadi file lama tetap terbaca.
        let iterations = 210_000
        let symKey = derivePBKDF2SHA256Key(passphrase: passphrase, salt: salt, iterations: iterations)
        let sealed = try AES.GCM.seal(plainData, using: symKey)
        guard let combined = sealed.combined else {
            throw NSError(domain: "crypto", code: 1, userInfo: [NSLocalizedDescriptionKey: "Gagal membuat paket AES-GCM."])
        }
        let wrapper: [String: Any] = [
            "encrypted": true,
            "version": 2,
            "alg": "AES-256-GCM",
            "kdf": "PBKDF2-HMAC-SHA256",
            "iterations": iterations,
            "saltBase64": salt.base64EncodedString(),
            "ciphertextBase64": combined.base64EncodedString(),
        ]
        return try SafeJSON103.data(withJSONObject: wrapper, options: [.prettyPrinted, .sortedKeys])
    }

    static func decryptAESGCMIfNeeded(rawData: Data, passphrase: String) throws -> Data {
        if let obj = try? CappedJSON.parseObject(with: rawData) as? [String: Any],
           (obj["encrypted"] as? Bool) == true,
           let b64 = obj["ciphertextBase64"] as? String,
           let combined = CappedBase64.decode(b64, maxDecodedBytes: CappedBase64.ciphertextMaxBytes) {
            guard !passphrase.isEmpty else {
                throw NSError(domain: "crypto", code: 2,
                              userInfo: [NSLocalizedDescriptionKey: "Cadangan ini terenkripsi AES-256-GCM. Masukkan passphrase terlebih dahulu."])
            }
            let box = try AES.GCM.SealedBox(combined: combined)
            if let saltB64 = obj["saltBase64"] as? String,
               let salt = CappedBase64.decode(saltB64, maxDecodedBytes: CappedBase64.saltMaxBytes) {
                let iters = (obj["iterations"] as? NSNumber)?.intValue ?? 25_000
                let symKey = derivePBKDF2SHA256Key(passphrase: passphrase, salt: salt, iterations: min(max(iters, 1000), 300_000))
                return try AES.GCM.open(box, using: symKey)
            }
            // Fallback kompatibilitas file backup v3.0 lama
            let legacyHash = SHA256.hash(data: Data(("baysAi-v3-salt::" + passphrase).utf8))
            let legacyKey = SymmetricKey(data: legacyHash)
            return try AES.GCM.open(box, using: legacyKey)
        }
        return rawData
    }
}

// MARK: - 2. Self-Improvement & Evaluation Service

@Observable
@MainActor
final class EvaluationService {
    var logs: [EvalLogEntry] = []
    var proposals: [ImprovementProposal] = []
    var isReviewing = false
    var reviewStatus: String?

    init() {
        logs = PersistenceStore.loadEvalLogs()
        proposals = PersistenceStore.loadProposals()
    }

    func recordTool(name: String, succeeded: Bool, durationMs: Int, detail: String) {
        let cleanDetail = String(detail.replacingOccurrences(of: "\n", with: " ").prefix(220))
        appendLog(EvalLogEntry(
            kind: "tool",
            name: name,
            succeeded: succeeded,
            durationMs: durationMs,
            detail: cleanDetail
        ))
    }

    func recordReply(modelName: String, succeeded: Bool, durationMs: Int, detail: String, messageID: UUID?) {
        let cleanDetail = String(detail.replacingOccurrences(of: "\n", with: " ").prefix(220))
        appendLog(EvalLogEntry(
            kind: "reply",
            name: modelName,
            succeeded: succeeded,
            durationMs: durationMs,
            detail: cleanDetail,
            messageID: messageID
        ))
    }

    func setRating(for messageID: UUID, modelName: String, rating: Int, snippet: String) {
        if let idx = logs.firstIndex(where: { $0.messageID == messageID }) {
            logs[idx].rating = rating
            PersistenceStore.saveEvalLogs(logs)
        } else {
            appendLog(EvalLogEntry(
                kind: "reply",
                name: modelName,
                succeeded: rating >= 0,
                durationMs: 0,
                rating: rating,
                detail: String(snippet.replacingOccurrences(of: "\n", with: " ").prefix(180)),
                messageID: messageID
            ))
        }
    }

    @discardableResult
    func clearLogs() -> Bool {
        logs.removeAll()
        return PersistenceStore.saveEvalLogs([])
    }

    /// RONDE39_RELOAD_ALL_RESTORE
    func reloadAfterRestore() {
        logs = PersistenceStore.loadEvalLogs()
        proposals = PersistenceStore.loadProposals()
    }

    private func appendLog(_ entry: EvalLogEntry) {
        logs.insert(entry, at: 0)
        if logs.count > 250 {
            logs.removeLast(logs.count - 250)
        }
        PersistenceStore.saveEvalLogs(logs)
    }

    var toolSuccessRatePercent: Int {
        let tools = logs.filter { $0.kind == "tool" }
        guard !tools.isEmpty else { return 100 }
        let ok = tools.filter(\.succeeded).count
        return Int(round(Double(ok) / Double(tools.count) * 100.0))
    }

    var replySuccessRatePercent: Int {
        let replies = logs.filter { $0.kind == "reply" }
        guard !replies.isEmpty else { return 100 }
        let ok = replies.filter { $0.succeeded && ($0.rating ?? 0) >= 0 }.count
        return Int(round(Double(ok) / Double(replies.count) * 100.0))
    }

    func buildSelfReviewPrompt(settings: AppSettings) -> String {
        let failures = logs.filter { !$0.succeeded || ($0.rating ?? 0) < 0 }.prefix(20)
        let failureText: String
        if failures.isEmpty {
            failureText = "(Belum ada error kritis tercatat; tinjau peningkatan kejelasan & ketahanan tool-calling secara proaktif.)"
        } else {
            failureText = failures.map { e in
                "- [\(e.kind.uppercased())] \(e.name) | sukses=\(e.succeeded) | rating=\(e.rating ?? 0) | detail: \(e.detail)"
            }.joined(separator: "\n")
        }

        let activePersona = settings.activePersona
        let skillSummary = settings.skills.prefix(10).map { "- Skill '\($0.name)': \(String($0.instruction.prefix(240)))" }.joined(separator: "\n")

        return """
        Kamu adalah Auditor Self-Improvement bays.Ai. Tinjau log kegagalan tool & rating jawaban berikut, lalu usulkan 1 atau 2 perbaikan instruksi yang KONKRET, RINGKAS, dan AMAN (tanpa menghapus aturan penting yang sudah ada).

        Persona Aktif (\(activePersona.name)):
        \(activePersona.systemPrompt)

        Daftar Skill Tersedia:
        \(skillSummary)

        Log Evaluasi Bermasalah:
        \(failureText)

        BALAS HANYA DENGAN JSON VALID berformat objek berikut (tanpa teks pengantar di luar JSON):
        {
          "proposals": [
            {
              "targetKind": "persona",
              "targetName": "\(activePersona.name)",
              "reason": "Alasan singkat mengapa perbaikan ini mencegah error serupa",
              "proposedText": "Teks system prompt atau instruksi skill LENGKAP yang sudah diperbaiki"
            }
          ]
        }
        """
    }

    func ingestAgentReviewJSON(_ rawReply: String, settings: AppSettings) -> Int {
        let cleaned = Self.extractJSONString(from: rawReply)
        guard let data = cleaned.data(using: .utf8),
              let obj = try? CappedJSON.parseObject(with: data) as? [String: Any],
              let arr = obj["proposals"] as? [[String: Any]] else {
            return 0
        }

        var added = 0
        for item in arr.prefix(3) {
            let kind = (item["targetKind"] as? String ?? "persona").lowercased()
            let tName = String((item["targetName"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines).prefix(256))
            // RONDE55_PROPOSALS_CAP: field dari balasan model dicap byte
            // agar koleksi tidak tumbuh tanpa batas.
            let reason = String((item["reason"] as? String ?? "Usulan optimasi instruksi berdasarkan evaluasi log.").trimmingCharacters(in: .whitespacesAndNewlines).prefix(2_048))
            let proposed = String((item["proposedText"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines).prefix(65_536))
            guard proposed.count >= 20 else { continue }

            if kind == "skill" {
                let matchedSkill = settings.skills.first {
                    $0.name.localizedCaseInsensitiveCompare(tName) == .orderedSame
                } ?? settings.skills.first
                if let sk = matchedSkill {
                    proposals.insert(ImprovementProposal(
                        targetKind: "skill",
                        targetID: sk.id,
                        targetName: sk.name,
                        reason: reason,
                        proposedText: proposed,
                        previousSnapshot: sk.instruction
                    ), at: 0)
                    added += 1
                }
            } else {
                let matchedPersona = settings.personas.first {
                    $0.name.localizedCaseInsensitiveCompare(tName) == .orderedSame
                } ?? settings.activePersona
                proposals.insert(ImprovementProposal(
                    targetKind: "persona",
                    targetID: matchedPersona.id,
                    targetName: matchedPersona.name,
                    reason: reason,
                    proposedText: proposed,
                    previousSnapshot: matchedPersona.systemPrompt
                ), at: 0)
                added += 1
            }
        }
        // RONDE55_PROPOSALS_CAP: maks 100 proposal; buang status final
        // tertua dulu, lalu tertua umum. Insert di depan = ekor tertua.
        if proposals.count > 100 {
            var excess55 = proposals.count - 100
            proposals = proposals.reversed().filter { p in
                if excess55 > 0 && p.status != "pending" {
                    excess55 -= 1
                    return false
                }
                return true
            }.reversed()
            if proposals.count > 100 {
                proposals = Array(proposals.prefix(100))
            }
        }
        PersistenceStore.saveProposals(proposals)
        return added
    }

    func applyProposal(id: UUID, settings: inout AppSettings) -> Bool {
        guard let idx = proposals.firstIndex(where: { $0.id == id }) else { return false }
        let p = proposals[idx]
        if p.targetKind == "skill" {
            if let sIdx = settings.skills.firstIndex(where: { $0.id == p.targetID || $0.name == p.targetName }) {
                guard p.proposedText.utf8.count
                        <= PersonaAndCatalogPolicy.maxSkillInstructionBytes else { return false }
                proposals[idx].previousSnapshot = settings.skills[sIdx].instruction
                settings.skills[sIdx].instruction = PersonaAndCatalogPolicy.cap(
                    PersonaAndCatalogPolicy.stripControls(p.proposedText, keepNewlines: true),
                    PersonaAndCatalogPolicy.maxSkillInstructionBytes)
                proposals[idx].status = "applied"
                PersistenceStore.saveProposals(proposals)
                return true
            }
        } else {
            if let pIdx = settings.personas.firstIndex(where: { $0.id == p.targetID || $0.name == p.targetName }) {
                guard p.proposedText.utf8.count
                        <= PersonaAndCatalogPolicy.maxPromptBytes else { return false }
                proposals[idx].previousSnapshot = settings.personas[pIdx].systemPrompt
                settings.personas[pIdx].systemPrompt =
                    PersonaAndCatalogPolicy.cleanPrompt(p.proposedText)
                proposals[idx].status = "applied"
                PersistenceStore.saveProposals(proposals)
                return true
            }
        }
        return false
    }

    func rollbackProposal(id: UUID, settings: inout AppSettings) -> Bool {
        guard let idx = proposals.firstIndex(where: { $0.id == id }) else { return false }
        let p = proposals[idx]
        guard !p.previousSnapshot.isEmpty else { return false }
        if p.targetKind == "skill" {
            if let sIdx = settings.skills.firstIndex(where: { $0.id == p.targetID || $0.name == p.targetName }) {
                settings.skills[sIdx].instruction = p.previousSnapshot
                proposals[idx].status = "rolledBack"
                PersistenceStore.saveProposals(proposals)
                return true
            }
        } else {
            if let pIdx = settings.personas.firstIndex(where: { $0.id == p.targetID || $0.name == p.targetName }) {
                settings.personas[pIdx].systemPrompt = p.previousSnapshot
                proposals[idx].status = "rolledBack"
                PersistenceStore.saveProposals(proposals)
                return true
            }
        }
        return false
    }

    func rejectProposal(id: UUID) {
        guard let idx = proposals.firstIndex(where: { $0.id == id }) else { return }
        proposals[idx].status = "rejected"
        PersistenceStore.saveProposals(proposals)
    }

    static func extractJSONString(from text: String) -> String {
        if let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), start <= end {
            return String(text[start...end])
        }
        return text
    }
}

// MARK: - 3. MCP Client Hub Helper (Streamable HTTP + SSE JSON-RPC Discovery)

enum MCPClientHub {
    static func discoverTools(connector: ConnectorProfile, timeout: Double = 20) async throws -> [MCPDiscoveredTool] {
        var tempConnector = connector
        tempConnector.enabled = true
        let ctx = ToolContext(
            outputLimit: 64_000,
            timeoutSeconds: timeout,
            connectors: [tempConnector],
            blockPrivateHosts: false,
            maxFetchKB: 1024
        )
        // Opsional initialize handshake (abaikan bila server stateless)
        _ = try? await LocalTools.mcpCall(
            args: [
                "connector": tempConnector.name,
                "method": "initialize",
                "params": [
                    "protocolVersion": "2026-07-28",
                    "capabilities": [String: Any](),
                    "clientInfo": ["name": "bays.Ai-iOS", "version": "3.0.0"],
                ],
            ],
            context: ctx
        )
        // RONDE56_MCP_OUTBOUND_CANCEL_GATE: initialize try? menelan
        // cancel; jangan lanjut tools/list sesudah user membatalkan.
        try Task.checkCancellation()

        let rawResponse = try await LocalTools.mcpCall(
            args: [
                "connector": tempConnector.name,
                "method": "tools/list",
                "params": [String: Any](),
            ],
            context: ctx
        )

        guard let rpcObj = parseJSONRPCFromHTTPResponse(rawResponse) else {
            throw NSError(domain: "mcp", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "Respons MCP bukan JSON-RPC valid: \(String(rawResponse.prefix(240)))"])
        }
        if let err = rpcObj["error"] as? [String: Any] {
            let msg = err["message"] as? String ?? "\(err)"
            throw NSError(domain: "mcp", code: 3, userInfo: [NSLocalizedDescriptionKey: "MCP Error: \(msg)"])
        }
        let result = rpcObj["result"] as? [String: Any] ?? rpcObj
        let rawTools = result["tools"] as? [[String: Any]] ?? []

        let discovered = rawTools.compactMap { item -> MCPDiscoveredTool? in
            guard let tName = item["name"] as? String, !tName.isEmpty else { return nil }
            let desc = item["description"] as? String ?? ""
            let schemaObj = (item["inputSchema"] as? [String: Any])
                ?? (item["parameters"] as? [String: Any])
                ?? ["type": "object", "properties": [String: Any]()]
            let schemaData = (try? SafeJSON103.data(withJSONObject: schemaObj)) ?? Data(#"{"type":"object","properties":{}}"#.utf8)
            return MCPDiscoveredTool(
                connectorID: connector.id,
                connectorName: connector.name,
                remoteName: tName,
                description: desc,
                parametersJSON: String(decoding: schemaData, as: UTF8.self),
                enabled: true
            )
        }
        // Ronde 23: cap 64/konektor, nama/schema tervalidasi.
        return ConnectorSecurityPolicy.sanitizeDiscoveredTools(
            discovered, connectorID: connector.id, connectorName: connector.name)
    }

    static func parseJSONRPCFromHTTPResponse(_ raw: String) -> [String: Any]? {
        // Output connectorRequest berformat "[Nama] HTTP 200\n\n<body atau SSE>"
        let bodyPart: String
        if let splitRange = raw.range(of: "\n\n") {
            bodyPart = String(raw[splitRange.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            bodyPart = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let d = bodyPart.data(using: .utf8),
           let obj = try? CappedJSON.parseObject(with: d) as? [String: Any] {
            return obj
        }
        // Fallback Streamable HTTP SSE: cari baris "data: {...}"
        for line in bodyPart.components(separatedBy: .newlines).reversed() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("data:") {
                let payload = String(trimmed.dropFirst(5)).trimmingCharacters(in: .whitespaces)
                if let d = payload.data(using: .utf8),
                   let obj = try? CappedJSON.parseObject(with: d) as? [String: Any] {
                    return obj
                }
            }
        }
        return nil
    }
}

// MARK: - 4. Ekstensi PCRemoteService untuk Fitur V3 (Jobs 24/7, Notifier, Ollama, Memory, Gmail, Backup)

extension PCRemoteService {
    // MARK: Jobs 24/7 & Riwayat

    @discardableResult
    func refreshV3Jobs(for pc: PCProfile) async throws -> [PCJobItem] {
        let obj = try await sendJSON(pc: pc, path: "/jobs", timeout: 15)
        let list = Self.parseV3Jobs(obj["jobs"])
        v3JobsByPC[pc.id] = list
        return list
    }

    func mutateV3Job(
        pc: PCProfile,
        op: String,
        id: String = "",
        name: String = "",
        schedule: String = "every:60m",
        kind: String = "shell",
        command: String = "",
        tier: String = "auto",
        enabled: Bool = true,
        notifyOnFinish: Bool = true,
        origin: String = "user"
    ) async throws -> String {
        let obj = try await sendJSON(
            pc: pc,
            path: "/jobs",
            method: "POST",
            body: [
                "op": op,
                "id": id,
                "name": name,
                "schedule": schedule,
                "kind": kind,
                "command": command,
                "tier": tier,
                "enabled": enabled,
                "notifyOnFinish": notifyOnFinish, "origin": origin, // ronde32-pc-origin-client
            ],
            timeout: 45
        )
        if let rawJobs = obj["jobs"] {
            v3JobsByPC[pc.id] = Self.parseV3Jobs(rawJobs)
        }
        return obj["message"] as? String ?? (obj["output"] as? String ?? "OK")
    }

    func fetchV3JobRuns(pc: PCProfile, jobId: String = "") async throws -> [PCJobRunItem] {
        let q = jobId.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
        let path = q.isEmpty ? "/jobs/runs" : "/jobs/runs?jobId=\(q)"
        let obj = try await sendJSON(pc: pc, path: path, timeout: 15)
        let raw = obj["runs"] as? [[String: Any]] ?? []
        return raw.map { d in
            PCJobRunItem(
                id: d["id"] as? String ?? UUID().uuidString,
                jobId: d["jobId"] as? String ?? "",
                startedAt: d["startedAt"] as? String ?? "",
                finishedAt: d["finishedAt"] as? String,
                status: d["status"] as? String ?? "done",
                exitCode: (d["exitCode"] as? NSNumber)?.intValue ?? 0,
                output: d["output"] as? String ?? ""
            )
        }
    }

    private static func parseV3Jobs(_ any: Any?) -> [PCJobItem] {
        guard let arr = any as? [[String: Any]] else { return [] }
        return arr.map { d in
            PCJobItem(
                id: d["id"] as? String ?? UUID().uuidString,
                name: d["name"] as? String ?? "Job",
                schedule: d["schedule"] as? String ?? "every:60m",
                kind: d["kind"] as? String ?? "shell",
                command: d["command"] as? String ?? "",
                tier: d["tier"] as? String ?? "auto",
                enabled: d["enabled"] as? Bool ?? true,
                status: d["status"] as? String ?? "idle",
                notifyOnFinish: d["notifyOnFinish"] as? Bool ?? true,
                lastRunAt: d["lastRunAt"] as? String,
                lastExitCode: (d["lastExitCode"] as? NSNumber)?.intValue,
                lastOutputPreview: d["lastOutputPreview"] as? String
            )
        }
    }

    // MARK: Notifier Telegram Bot & ntfy di Daemon PC

    @discardableResult
    func fetchNotifierConfig(for pc: PCProfile) async throws -> PCNotifierConfig {
        let obj = try await sendJSON(pc: pc, path: "/notifier/config", timeout: 12)
        let cfg = PCNotifierConfig(
            telegramEnabled: obj["telegramEnabled"] as? Bool ?? false,
            telegramBotToken: obj["telegramBotToken"] as? String ?? "",
            telegramChatId: obj["telegramChatId"] as? String ?? "",
            ntfyEnabled: obj["ntfyEnabled"] as? Bool ?? false,
            ntfyServerUrl: obj["ntfyServerUrl"] as? String ?? "https://ntfy.sh",
            ntfyTopic: obj["ntfyTopic"] as? String ?? "",
            ntfyToken: obj["ntfyToken"] as? String ?? ""
        )
        notifierByPC[pc.id] = cfg
        return cfg
    }

    func saveNotifierConfig(pc: PCProfile, config: PCNotifierConfig, origin: String = "user") async throws -> String {
        let obj = try await sendJSON(
            pc: pc,
            path: "/notifier/config",
            method: "POST",
            body: [
                "telegramEnabled": config.telegramEnabled,
                "telegramBotToken": config.telegramBotToken,
                "telegramChatId": config.telegramChatId,
                "ntfyEnabled": config.ntfyEnabled,
                "ntfyServerUrl": config.ntfyServerUrl,
                "ntfyTopic": config.ntfyTopic,
                "ntfyToken": config.ntfyToken, "origin": origin, // ronde32-pc-origin-client
            ],
            timeout: 15
        )
        notifierByPC[pc.id] = config
        return obj["message"] as? String ?? "Konfigurasi notifikasi tersimpan di PC."
    }

    func testNotifier(pc: PCProfile, origin: String = "user") async throws -> String {
        let obj = try await sendJSON(pc: pc, path: "/notifier/test", method: "POST", body: ["origin": origin], timeout: 20)
        return obj["message"] as? String ?? "Notifikasi uji dikirim."
    }

    // MARK: Ollama Lokal Manager & Proxy

    @discardableResult
    func refreshOllamaStatus(for pc: PCProfile) async -> PCOllamaStatus? {
        do {
            let obj = try await sendJSON(pc: pc, path: "/ollama/status", timeout: 10)
            let st = PCOllamaStatus(
                installed: obj["installed"] as? Bool ?? false,
                running: obj["running"] as? Bool ?? false,
                endpoint: obj["endpoint"] as? String ?? "http://127.0.0.1:11434",
                models: obj["models"] as? [String] ?? [],
                ramTotalMB: (obj["ramTotalMB"] as? NSNumber)?.intValue ?? 0,
                recommendedModel: obj["recommendedModel"] as? String ?? "gemma4:e4b",
                pullStatus: obj["pullStatus"] as? String ?? ""
            )
            ollamaStatusByPC[pc.id] = st
            return st
        } catch {
            return nil
        }
    }

    func pullOllamaModel(pc: PCProfile, model: String, origin: String = "user") async throws -> String {
        let obj = try await sendJSON(
            pc: pc,
            path: "/ollama/pull",
            method: "POST",
            body: ["model": model, "origin": origin], // ronde32-pc-origin-client
            timeout: 25
        )
        _ = await refreshOllamaStatus(for: pc)
        return obj["message"] as? String ?? "Proses unduh model dimulai di PC."
    }

    func makeOllamaProxyProfile(pc: PCProfile, model: String) -> ProviderProfile {
        ProviderProfile(
            name: "Ollama (\(pc.name))",
            kind: .openAI,
            baseURL: "\(pc.baseHTTPURL)/ollama/v1",
            model: model.isEmpty ? "gemma4:e4b" : model,
            allowSecretMode: true
        )
    }

    // MARK: Memory Sync & Gmail IMAP/SMTP Proxy via PC Daemon

    func syncMemories(pc: PCProfile, localItems: [MemoryItem], origin: String = "user") async throws -> [MemoryItem] {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        // Ronde156 Secret tidak masuk payload sync PC.
        let data = try encoder.encode(localItems.filter { $0.sensitivity != .secret })
        let rawArray = (try CappedJSON.parseObject(with: data) as? [[String: Any]]) ?? []
        let obj = try await sendJSON(
            pc: pc,
            path: "/memory/sync",
            method: "POST",
            body: ["items": rawArray, "origin": origin], // ronde32-pc-origin-client
            timeout: 25
        )
        if let mergedArr = obj["items"],
           let mergedData = try? SafeJSON103.data(withJSONObject: mergedArr) {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            if let decoded = try? CappedJSON.decode([MemoryItem].self, from: mergedData, using: decoder) {
                // RONDE59_MEMORY_INGRESS_CAPS + ratchet: hasil PC tidak
                // boleh menanam state beracun atau menurunkan
                // sensitivitas/pinned memori lokal per ID.
                let deduped59 = PersistenceStore.dedupeMemories(decoded)
                guard PersistenceStore.memoryIngressValid59(deduped59) else {
                    throw NSError(domain: "sync", code: 59, userInfo: [
                        NSLocalizedDescriptionKey: "MEMORY_INGRESS_CAP: hasil sync PC melebihi cap memori (maks 2.000 item, 16 KB/item); lokal tidak diubah."])
                }
                let localByID59 = Dictionary(
                    localItems.map { ($0.id, $0) },
                    uniquingKeysWith: { first, _ in first })
                func rank59(_ level: PrivacyLevel) -> Int {
                    switch level {
                    case .publicMode: return 0
                    case .personal: return 1
                    case .secret: return 2
                    }
                }
                let merged156 = deduped59.map { item in
                    guard let local = localByID59[item.id] else { return item }
                    var merged59 = item
                    if rank59(local.sensitivity) > rank59(item.sensitivity) {
                        merged59.sensitivity = local.sensitivity
                    }
                    merged59.pinned = item.pinned || local.pinned
                    return merged59
                }
                // Secret lokal dipertahankan, tidak dikirim/ditimpa.
                let mergedIDs156 = Set(merged156.map(\.id))
                return merged156 + localItems.filter {
                    $0.sensitivity == .secret && !mergedIDs156.contains($0.id)
                }
            }
        }
        return localItems
    }

    func gmailProxyRequest(pc: PCProfile, op: String, params: [String: Any] = [:], origin: String = "user") async throws -> String {
        var body = params
        body["op"] = op
        body["origin"] = origin // ronde32-pc-origin-client
        let obj = try await sendJSON(pc: pc, path: "/connectors/gmail", method: "POST", body: body, timeout: 30)
        if let msg = obj["result"] as? String { return msg }
        if let msg = obj["message"] as? String { return msg }
        let d = (try? SafeJSON103.data(withJSONObject: obj, options: [.prettyPrinted])) ?? Data()
        return String(decoding: d, as: UTF8.self)
    }

    // MARK: Backup & Restore ke PC Daemon

    func pushAppBackup(pc: PCProfile, payloadData: Data, encrypted: Bool, origin: String = "user") async throws -> String {
        let obj = try await sendJSON(
            pc: pc,
            path: "/sync/backup",
            method: "POST",
            body: [
                "encrypted": encrypted,
                "payloadBase64": payloadData.base64EncodedString(),
                "appVersion": "3.0", "origin": origin, // ronde32-pc-origin-client
            ],
            timeout: 45
        )
        return obj["message"] as? String ?? "Cadangan berhasil disimpan di PC."
    }

    func pullLatestAppBackup(pc: PCProfile) async throws -> Data {
        let obj = try await sendJSON(pc: pc, path: "/sync/latest", timeout: 35)
        guard let b64 = obj["payloadBase64"] as? String,
              let data = CappedBase64.decode(b64, maxDecodedBytes: CappedBase64.pcMaxBytes) else {
            throw NSError(domain: "sync", code: 404,
                          userInfo: [NSLocalizedDescriptionKey: "Belum ada cadangan bays.Ai yang tersimpan di PC ini."])
        }
        return data
    }
}
