import Foundation

/// Ronde 23 (Neon memetakan, Carbon memutuskan, Mandy mengaudit kode):
/// satu policy konektor — CRUD/import/export/decode/restore ter-cap,
/// request builder tervalidasi. Audit Mandy atas asumsi Gemini:
/// servicePreset String non-opsional ("custom" = tanpa preset), file
/// editor ExtraSettingsViews.swift, project.yml glob MandyAgent (file
/// baru otomatis terdaftar), bucket host ModelEndpointPolicy (R22).
enum ConnectorLimits {
    static let maxConnectors = 32
    static let maxImportFileBytes = 262_144
    static let maxImportJSONDepth = 16
    static let maxImportItems = 32
    static let maxNameBytes = 64
    static let maxBaseURLBytes = 2_048
    static let maxAuthHeaderNameBytes = 64
    static let maxHeadersJSONBytes = 8_192
    static let maxHeadersJSONDepth = 4
    static let maxHeaderPairs = 16
    static let maxHeaderValueBytes = 1_024
    static let maxNotesBytes = 2_048
    static let maxDefaultTargetBytes = 256
    static let tokenMaxBytes = 16_384
    static let maxDiscoveredToolsPerConnector = 64
    static let maxExposedToolsGlobal = 128
    static let maxToolNameBytes = 64
    static let maxToolDescriptionBytes = 512
    static let maxToolParametersBytes = 8_192
    static let maxPathBytes = 1_024
    static let maxBodyBytes = 1_048_576
    static let maxSameOriginGetHeadRedirects = 2
}

enum ConnectorSecurityPolicy {
    static let officialPresets: Set<String> = ["github", "telegram", "discord", "notion", "mcp"]
    static let reservedHeaders: Set<String> = [
        "authorization", "proxy-authorization", "host", "content-length",
        "content-type", "transfer-encoding", "accept-encoding", "cookie",
        "set-cookie", "connection", "keep-alive", "upgrade", "te", "expect",
        "x-api-key", "api-key", "x-auth-token",
    ]
    static let forbiddenAuthHeaderNames: Set<String> = [
        "host", "content-length", "transfer-encoding", "content-type",
    ]
    static let forbiddenImportKeys: Set<String> = [
        "token", "secret", "apikey", "api_key", "password", "credentials",
        "authorization",
    ]

    // Port MCP inbound aktif (diisi MCPServerService saat listening) agar
    // konektor loopback tidak pivot ke server MCP internal aplikasi.
    private static let portLock = NSLock()
    private static var activeMCPPortStorage: Int?
    static var activeMCPServerPort: Int? {
        get { portLock.lock(); defer { portLock.unlock() }; return activeMCPPortStorage }
        set { portLock.lock(); activeMCPPortStorage = newValue; portLock.unlock() }
    }

    static func error(_ code: String, _ detail: String = "") -> NSError {
        NSError(domain: "bays.connector", code: 23,
                userInfo: [NSLocalizedDescriptionKey:
                    detail.isEmpty ? code : "\(code): \(detail)"])
    }
    static func capUTF8(_ s: String, _ maxBytes: Int) -> String {
        ModelEndpointPolicy.capUTF8(s, maxBytes)
    }
    static func hasControl(_ s: String) -> Bool {
        s.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F }
    }
    static func validHeaderName(_ s: String) -> Bool {
        (1...ConnectorLimits.maxAuthHeaderNameBytes).contains(s.utf8.count)
            && s.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" }
            && s.allSatisfy { $0.isASCII }
    }
    static func validName(_ raw: String) -> String? {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...ConnectorLimits.maxNameBytes).contains(name.utf8.count),
              !hasControl(name) else { return nil }
        return name
    }
    /// Nama unik case-insensitive dengan sufiks " (2)", " (3)", total <=64B.
    static func disambiguatedName(_ raw: String, taken: Set<String>) -> String {
        let base = capUTF8(raw.trimmingCharacters(in: .whitespacesAndNewlines),
                           ConnectorLimits.maxNameBytes)
        let start = base.isEmpty ? "Connector" : base
        if !taken.contains(start.lowercased()) { return start }
        var n = 2
        while true {
            let suffix = " (\(n))"
            let trimmed = capUTF8(start, ConnectorLimits.maxNameBytes - suffix.utf8.count)
                .trimmingCharacters(in: .whitespaces)
            let candidate = trimmed + suffix
            if !taken.contains(candidate.lowercased()) { return candidate }
            n += 1
        }
    }
    /// Ronde 29 B7: template {token} di path/baseURL = kredensial di
    /// URL; request wajib credentialed (https/loopback, redirect 0).
    static func hasTokenTemplate(_ raw: String) -> Bool {
        raw.contains("{token}")
    }

    /// Ronde 29 B7: percent-encode token sebagai SATU segmen path.
    /// / ? # % @ dan spasi (plus kontrol/non-ASCII) di-encode; titik
    /// dua dipertahankan karena token bot Telegram berbentuk
    /// "<id>:<secret>" dan API-nya menolak %3A.
    static func percentEncodeTokenSegment(_ token: String) -> String {
        var out = ""
        for byte in token.utf8 {
            let scalar = UnicodeScalar(byte)
            let unreserved = (byte >= 65 && byte <= 90)
                || (byte >= 97 && byte <= 122)
                || (byte >= 48 && byte <= 57)
                || "-._~:".unicodeScalars.contains(scalar)
            if unreserved {
                out.append(Character(scalar))
            } else {
                out += String(format: "%%%02X", byte)
            }
        }
        return out
    }

    static func hasCredentialPath(_ url: String) -> Bool {
        let lower = url.lowercased()
        if lower.contains("/webhooks/") || lower.contains("/services/") { return true }
        return lower.range(of: #"/bot[0-9]+:"#, options: .regularExpression) != nil
    }
    static func canonicalOrigin(_ raw: String) -> String {
        guard let c = URLComponents(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = c.scheme?.lowercased(), let host = c.host?.lowercased()
        else { return raw.lowercased() }
        let port = c.port ?? (scheme == "https" ? 443 : 80)
        return "\(scheme)://\(host):\(port)"
    }
    /// Fingerprint sesi MCP: berubah bila endpoint/auth/token berubah.
    static func sessionFingerprint(profile: ConnectorProfile, token: String) -> String {
        let seed = "\(profile.baseURL)|\(profile.auth.rawValue)|\(profile.authHeaderName)|\(token)"
        var hash: UInt64 = 1469598103934665603
        for byte in seed.utf8 { hash = (hash ^ UInt64(byte)) &* 1099511628211 }
        return String(hash, radix: 16)
    }

    // MARK: - Header JSON
    static func parseHeadersJSON(_ raw: String, authHeaderName: String,
                                 rejectReserved: Bool) throws -> [String: String] {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return [:] }
        guard trimmed.utf8.count <= ConnectorLimits.maxHeadersJSONBytes,
              let data = trimmed.data(using: .utf8),
              let obj = try? CappedJSON.parseObject(
                  with: data, maxDepth: ConnectorLimits.maxHeadersJSONDepth)
                  as? [String: Any],
              obj.count <= ConnectorLimits.maxHeaderPairs else {
            throw error("CONNECTOR_HEADERS_JSON_INVALID")
        }
        var out: [String: String] = [:]
        for (key, value) in obj {
            guard validHeaderName(key) else {
                throw error("CONNECTOR_HEADER_NAME_INVALID", key)
            }
            guard let text = value as? String else {
                throw error("CONNECTOR_HEADERS_JSON_INVALID",
                            "nilai header \(key) wajib string")
            }
            guard text.utf8.count <= ConnectorLimits.maxHeaderValueBytes,
                  !hasControl(text) else {
                throw error("CONNECTOR_HEADER_VALUE_INVALID", key)
            }
            if rejectReserved,
               reservedHeaders.contains(key.lowercased())
                   || key.lowercased() == authHeaderName.lowercased() {
                throw error("CONNECTOR_RESERVED_HEADER_BLOCKED", key)
            }
            out[key] = text
        }
        return out
    }
    static func headersJSONString(_ headers: [String: String]) -> String {
        guard let data = try? JSONSerialization.data(
            withJSONObject: headers, options: [.sortedKeys]),
              let text = String(data: data, encoding: .utf8) else { return "{}" }
        return text
    }

    // MARK: - baseURL
    @discardableResult
    static func validateBaseURL(_ raw: String, requireValue: Bool) throws -> URLComponents? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == "https://" || trimmed == "http://" {
            if requireValue { throw error("CONNECTOR_URL_INVALID", "base URL kosong") }
            return nil
        }
        guard trimmed.utf8.count <= ConnectorLimits.maxBaseURLBytes,
              !hasControl(trimmed),
              let comps = URLComponents(string: trimmed),
              let scheme = comps.scheme?.lowercased(),
              scheme == "https" || scheme == "http",
              let host = comps.host, !host.isEmpty else {
            throw error("CONNECTOR_URL_INVALID", capUTF8(trimmed, 120))
        }
        guard comps.user == nil, comps.password == nil else {
            throw error("CONNECTOR_URL_INVALID", "userinfo di base URL ditolak")
        }
        guard comps.query == nil, comps.fragment == nil else {
            throw error("CONNECTOR_BASEURL_QUERY_FRAGMENT_BLOCKED")
        }
        if ModelEndpointPolicy.classifyHost(host) == .specialReserved {
            throw error("CONNECTOR_URL_INVALID", "host reserved \(host)")
        }
        if ModelEndpointPolicy.classifyHost(host) == .loopback,
           let active = activeMCPServerPort,
           (comps.port ?? (scheme == "https" ? 443 : 80)) == active {
            throw error("CONNECTOR_SELF_MCP_BLOCKED")
        }
        return comps
    }

    // MARK: - Discovered tools
    static func sanitizeDiscoveredTools(_ tools: [MCPDiscoveredTool],
                                        connectorID: UUID, connectorName: String,
                                        globalRemaining: Int = ConnectorLimits.maxExposedToolsGlobal)
        -> [MCPDiscoveredTool] {
        var out: [MCPDiscoveredTool] = []
        var seen = Set<String>()
        let cap = min(ConnectorLimits.maxDiscoveredToolsPerConnector, max(0, globalRemaining))
        for tool in tools {
            if out.count >= cap { break }
            let name = tool.remoteName
            guard (1...ConnectorLimits.maxToolNameBytes).contains(name.utf8.count),
                  name.allSatisfy({ $0.isASCII
                      && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "_" || $0 == "-") }),
                  !seen.contains(name),
                  tool.parametersJSON.utf8.count <= ConnectorLimits.maxToolParametersBytes,
                  let data = tool.parametersJSON.data(using: .utf8),
                  (try? CappedJSON.parseObject(with: data, maxDepth: 16)) is [String: Any]
            else { continue }
            seen.insert(name)
            var clean = tool
            clean.connectorID = connectorID
            clean.connectorName = connectorName
            clean.description = capUTF8(tool.description,
                                        ConnectorLimits.maxToolDescriptionBytes)
            out.append(clean)
        }
        return out
    }

    // MARK: - Sanitasi decode boot vs restore eksternal
    /// RONDE66_ORPHAN_DEFER: sanitasi TIDAK menyentuh Keychain.
    /// Dulu token connector-<uuid> host-swap dihapus di sini, sebelum
    /// preflight/jurnal/commit pemanggil: abort/rollback restore
    /// menghilangkan token connector lama yang masih sah. Syarat
    /// hapus lama pun hampir selalu terblokir bila nama sama, jadi
    /// yatim tertinggal dan bisa diwarisi restore berikutnya yang
    /// memakai UUID lama. Kini akun yatim (UUID terotasi yang tidak
    /// dipertahankan output mana pun) dikembalikan; pemanggil
    /// restore eksternal WAJIB menghapusnya hanya sesudah commit
    /// terverifikasi, dan tidak menghapusnya di jalur abort/rollback.
    static func sanitizeStoredConnectors66(
        _ input: [ConnectorProfile], isExternalRestore: Bool,
        previousLocal: [ConnectorProfile] = [])
        -> (connectors: [ConnectorProfile], orphanTokenAccounts: [String]) {
        // Pertahankan preset resmi pertama tiap preset, lalu sisanya urut
        // asli, total maks 32; urutan akhir mengikuti urutan asli.
        var presetKept = Set<String>()
        var keepIndexes = Set<Int>()
        for (i, p) in input.enumerated()
        where officialPresets.contains(p.servicePreset)
            && !presetKept.contains(p.servicePreset) {
            presetKept.insert(p.servicePreset)
            keepIndexes.insert(i)
        }
        for i in input.indices where keepIndexes.count < ConnectorLimits.maxConnectors {
            keepIndexes.insert(i)
        }
        var seenIDs = Set<UUID>()
        var orphanCandidates66: [UUID] = []
        var seenPresets = Set<String>()
        var takenNames = Set<String>()
        var out: [ConnectorProfile] = []
        let previousByID = Dictionary(previousLocal.map { ($0.id, $0) },
                                      uniquingKeysWith: { first, _ in first })
        for (i, raw) in input.enumerated() where keepIndexes.contains(i) {
            var p = raw
            p.name = disambiguatedName(
                validName(p.name) ?? capUTF8(p.name, ConnectorLimits.maxNameBytes),
                taken: takenNames)
            takenNames.insert(p.name.lowercased())
            p.notes = capUTF8(p.notes, ConnectorLimits.maxNotesBytes)
            p.defaultTarget = hasControl(p.defaultTarget)
                ? "" : capUTF8(p.defaultTarget, ConnectorLimits.maxDefaultTargetBytes)
            if !validHeaderName(p.authHeaderName)
                || forbiddenAuthHeaderNames.contains(p.authHeaderName.lowercased()) {
                p.authHeaderName = "X-API-Key"
                if p.auth == .apiKeyHeader { p.enabled = false }
            }
            if (try? parseHeadersJSON(p.headersJSON, authHeaderName: p.authHeaderName,
                                      rejectReserved: true)) == nil {
                p.headersJSON = "{}"
                p.enabled = false
            }
            if p.baseURL.utf8.count > ConnectorLimits.maxBaseURLBytes
                || (try? validateBaseURL(p.baseURL, requireValue: false)) == nil {
                p.baseURL = capUTF8(p.baseURL, ConnectorLimits.maxBaseURLBytes)
                p.enabled = false
            }
            if seenIDs.contains(p.id) {
                p.id = UUID()
                p.enabled = false
                p.exposeMCPToolsToAgent = false
            }
            seenIDs.insert(p.id)
            if officialPresets.contains(p.servicePreset) {
                if seenPresets.contains(p.servicePreset) {
                    p.servicePreset = "custom"
                    p.enabled = false
                } else {
                    seenPresets.insert(p.servicePreset)
                }
            } else if p.servicePreset != "custom" && !p.servicePreset.isEmpty {
                p.servicePreset = "custom"
                p.enabled = false
            }
            if isExternalRestore {
                p.enabled = false
                p.exposeMCPToolsToAgent = false
                // RONDE53_RESTORE_SENTINEL_STRIP: placeholder secret
                // dari restore eksternal dikosongkan, bukan diwarisi.
                let sentinel53 = ["{{secret:", "{{surrogate:"]
                if sentinel53.contains(where: { p.headersJSON.lowercased().contains($0) }) {
                    p.headersJSON = "{}"
                }
                if sentinel53.contains(where: { p.baseURL.lowercased().contains($0) }) {
                    p.baseURL = ""
                }
                if sentinel53.contains(where: { p.defaultTarget.lowercased().contains($0) }) {
                    p.defaultTarget = ""
                }
                // Host-swap: UUID lokal sama tetapi endpoint/auth berubah
                // tidak boleh mewarisi token Keychain connector-<uuid>.
                if let prev = previousByID[p.id],
                   prev.kind != p.kind || prev.auth != p.auth
                       || canonicalOrigin(prev.baseURL) != canonicalOrigin(p.baseURL) {
                    let oldID = p.id
                    p.id = UUID()
                    seenIDs.insert(p.id)
                    // RONDE66_ORPHAN_DEFER: jangan hapus di sini;
                    // commit belum tentu terjadi (lihat di atas).
                    orphanCandidates66.append(oldID)
                }
            }
            p.discoveredTools = sanitizeDiscoveredTools(
                p.discoveredTools, connectorID: p.id, connectorName: p.name)
            out.append(p)
        }
        // Yatim hanya bila tidak ada output yang mempertahankan UUID
        // lama (output lain sah memakai tokennya).
        let retainedIDs66 = Set(out.map(\.id))
        var seenOrphan66 = Set<String>()
        let orphanAccounts66 = orphanCandidates66.compactMap { id -> String? in
            guard !retainedIDs66.contains(id) else { return nil }
            let account = "connector-\(id.uuidString)"
            return seenOrphan66.insert(account).inserted ? account : nil
        }
        return (out, orphanAccounts66)
    }

    /// Wrapper boot (isExternalRestore=false, tidak pernah ada
    /// yatim). Restore eksternal wajib memakai varian 66 agar
    /// penghapusan token tertunda sampai commit.
    static func sanitizeStoredConnectors(_ input: [ConnectorProfile],
                                         isExternalRestore: Bool,
                                         previousLocal: [ConnectorProfile] = [])
        -> [ConnectorProfile] {
        sanitizeStoredConnectors66(input,
                                   isExternalRestore: isExternalRestore,
                                   previousLocal: previousLocal).connectors
    }

    // MARK: - Validasi draft editor (Simpan eksplisit)
    static func validateDraftForSave(_ draft: ConnectorProfile,
                                     existing: [ConnectorProfile],
                                     pendingToken: String?) throws -> ConnectorProfile {
        var p = draft
        guard let name = validName(p.name) else {
            throw error("CONNECTOR_NAME_INVALID")
        }
        p.name = name
        if existing.contains(where: {
            $0.id != p.id && $0.name.lowercased() == name.lowercased()
        }) { throw error("CONNECTOR_NAME_DUPLICATE", name) }
        p.baseURL = p.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        try validateBaseURL(p.baseURL, requireValue: p.enabled)
        guard validHeaderName(p.authHeaderName),
              !forbiddenAuthHeaderNames.contains(p.authHeaderName.lowercased())
        else { throw error("CONNECTOR_HEADER_NAME_INVALID", p.authHeaderName) }
        _ = try parseHeadersJSON(p.headersJSON, authHeaderName: p.authHeaderName,
                                 rejectReserved: true)
        guard p.defaultTarget.utf8.count <= ConnectorLimits.maxDefaultTargetBytes,
              !hasControl(p.defaultTarget) else {
            throw error("CONNECTOR_PATH_INVALID", "defaultTarget")
        }
        p.notes = capUTF8(p.notes, ConnectorLimits.maxNotesBytes)
        if let pendingToken, !pendingToken.isEmpty {
            guard pendingToken.utf8.count <= ConnectorLimits.tokenMaxBytes,
                  !pendingToken.contains("\r"), !pendingToken.contains("\n"),
                  !pendingToken.contains("\0") else {
                throw error("CONNECTOR_HEADER_VALUE_INVALID", "token")
            }
        }
        p.discoveredTools = sanitizeDiscoveredTools(
            p.discoveredTools, connectorID: p.id, connectorName: p.name)
        return p
    }
}
