import Foundation
import CoreLocation
import Contacts
import EventKit

extension Notification.Name {
    static let mandyOpenBrowser = Notification.Name("mandyOpenBrowser")
}

// MARK: - Konektor, MCP, web search

/// RONDE107_MCP_CLIENT_INTEROP: aturan murni client MCP eksternal.
/// Sebelumnya client menawarkan 2025-03-26 dan mengabaikan versi
/// hasil negosiasi server (header selalu versi lama), tools/list
/// berhenti di halaman pertama (nextCursor diabaikan), kegagalan
/// handshake transien (5xx/jaringan) menandai sesi stateless
/// permanen, initialize tak terparse dianggap sukses, dan event
/// SSE dengan data: multi-baris gagal diparse.
enum MCPClient107 {
    /// Versi yang ditawarkan saat initialize (selaras server inbound).
    static let offered = "2025-11-25"
    static let supported: Set<String> = [
        "2024-11-05", "2025-03-26", "2025-06-18", "2025-11-25",
    ]
    static let maxListPages = 10
    static let maxListItems = 500

    /// (versi, takDidukung): result tanpa protocolVersion diterima
    /// sebagai versi tawaran (server lama); versi hadir tapi di
    /// luar allowlist = tak didukung, fail-closed. Nilai server
    /// tidak pernah masuk header tanpa lolos allowlist ini.
    static func negotiated(_ obj: [String: Any]?)
        -> (version: String?, unsupported: Bool) {
        guard let result = obj?["result"] as? [String: Any] else {
            return (nil, false)
        }
        guard let raw = result["protocolVersion"] as? String,
              !raw.isEmpty else { return (offered, false) }
        return supported.contains(raw) ? (raw, false) : (nil, true)
    }

    /// Penolakan handshake yang definitif (server memang tanpa
    /// sesi/handshake) vs transien (5xx/401/403/429/jaringan):
    /// hanya yang definitif boleh ditandai stateless.
    static func isDefinitiveHandshakeRejection(
        status: Int, obj: [String: Any]?) -> Bool {
        if [400, 404, 405, 406, 415, 501].contains(status) { return true }
        if let code = (obj?["error"] as? [String: Any])?["code"] as? Int,
           code == -32601 || code == -32600 { return true }
        return false
    }

    static func listKey(_ method: String) -> String? {
        switch method {
        case "tools/list": return "tools"
        case "resources/list": return "resources"
        case "prompts/list": return "prompts"
        default: return nil
        }
    }

    static func nextCursor(_ result: [String: Any]) -> String? {
        guard let cursor = result["nextCursor"] as? String,
              !cursor.isEmpty else { return nil }
        return cursor
    }
}

extension LocalTools {
    static func connectorRequest(args: [String: Any], context: ToolContext,
                                 extraHeaders: [String: String] = [:]) async throws -> String {
        try await connectorRequestResult(
            args: args, context: context, extraHeaders: extraHeaders).0
    }

    /// Ronde 29 (A6): HTTP non-2xx = isError true, body tetap disertakan.
    static func connectorRequestResult(args: [String: Any], context: ToolContext,
                                       extraHeaders: [String: String] = [:]) async throws -> (String, Bool) {
        let (body, status, _) = try await connectorRequestDetailed(
            args: args, context: context, extraHeaders: extraHeaders)
        let name = args["connector"] as? String ?? ""
        let shown = context.connectors.first(where: {
            $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame
        })?.name ?? name
        return ("[\(shown)] HTTP \(status)\n\n\(body)",
                !(200...299).contains(status))
    }

    static func connectorRequestDetailed(args: [String: Any], context: ToolContext,
                                         extraHeaders: [String: String] = [:]) async throws -> (String, Int, [String: String]) {
        // Ronde 23: lookup deterministik — nama duplikat fail-closed
        // CONNECTOR_NAME_AMBIGUOUS, bukan first-match diam-diam.
        let name = (args["connector"] as? String ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = context.connectors.filter {
            $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame
        }
        guard matches.count <= 1 else {
            throw ConnectorSecurityPolicy.error(
                "CONNECTOR_NAME_AMBIGUOUS", name)
        }
        guard let connector = matches.first else {
            let available = context.connectors
                .filter(\.isConfiguredWithStoredToken).map(\.name).joined(separator: ", ")
            throw NSError(domain: "connector", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Konektor \"\(name)\" tidak ditemukan. Konektor aktif terkonfigurasi: \(available.isEmpty ? "(tidak ada)" : available)"])
        }
        // Preset belum dikonfigurasi user (tanpa token/URL nyata) TIDAK dipanggil:
        // statusnya "belum diatur", bukan rusak — cegah 401/404 token contoh.
        // Token draft editor (override) dihitung sebagai token nyata untuk tes.
        let key = context.connectorTokenOverrides[connector.id]
            ?? KeychainStore.loadStatus(account: connector.keychainAccount).value ?? ""
        // Ronde 27: daftarkan token persis sebelum request keluar agar
        // echo server (termasuk bentuk Basic base64) tersensor.
        LocalSentinel.registerSecretValue(key)
        guard connector.enabled, connector.isConfigured(token: key) else {
            throw ConnectorSecurityPolicy.error(
                "CONNECTOR_DISABLED_OR_UNCONFIGURED",
                "Konektor \"\(connector.name)\" belum diatur (token/URL nyata belum diisi user), jadi tidak dipanggil. Ini bukan kerusakan. Minta user mengisi di Atur > Katalog Konektor 1-Klik & MCP Hub.")
        }
        // Ronde 11: resolusi {{SECRET:nama}} fail-closed — hanya nama
        // terdaftar di allowlist surrogate Governor + secret di Keychain.
        // RONDE32_C5_INTERNAL_HEADER_NO_SENTINEL: extraHeaders adalah
        // header internal program (mis. Mcp-Session-Id dari server),
        // bukan input user; placeholder di dalamnya ditolak, tidak
        // pernah di-resolve menjadi nilai secret.
        if extraHeaders.values.contains(where: { $0.contains("{{") }) {
            throw NSError(domain: "connector", code: 9,
                          userInfo: [NSLocalizedDescriptionKey: "SENTINEL_CONNECTOR_BLOCKED: placeholder pada header internal ditolak. Request tidak dikirim."])
        }
        let sentinelTexts = [(args["path"] as? String ?? ""),
                             (args["body"] as? String ?? ""),
                             connector.headersJSON]
        var sentinelAllowed: Set<String> = []
        if sentinelTexts.contains(where: { $0.contains("{{SECRET:") }) {
            sentinelAllowed = await MainActor.run {
                PhysicalAndSecurityGovernor.shared.registeredSurrogates
            }
        }
        let validated = try ConnectorSecurityPolicy.buildValidatedRequest(
            profile: connector, token: key,
            method: args["method"] as? String ?? "GET",
            path: args["path"] as? String ?? "",
            body: args["body"] as? String ?? "",
            extraHeaders: extraHeaders,
            timeout: context.timeoutSeconds,
            userAgent: effectiveUserAgent(context.webUserAgent)
        ) { text, contextKind in
            try Self.resolveSentinelPlaceholders(
                in: text, allowed: sentinelAllowed) { value in
                switch contextKind {
                case "path":
                    var set = CharacterSet.urlPathAllowed
                    set.remove(charactersIn: "/?#")
                    return value.addingPercentEncoding(withAllowedCharacters: set) ?? value
                case "header":
                    guard !value.contains("\r"), !value.contains("\n") else {
                        throw NSError(domain: "connector", code: 9,
                                      userInfo: [NSLocalizedDescriptionKey: "SENTINEL_CONNECTOR_BLOCKED: nilai secret mengandung CR/LF, tidak boleh masuk header."])
                    }
                    return value
                default: // body: escape sebagai isi string JSON
                    let encoded = try JSONEncoder().encode(value)
                    let quoted = String(decoding: encoded, as: UTF8.self)
                    return String(quoted.dropFirst().dropLast())
                }
            }
        }
        // RONDE58_DNS_NO_DOUBLE_PREFLIGHT: host konektor wajib
        // me-resolve sekelas bucket namanya; gate bucketMatch
        // tunggal di CappedNetwork di bawah.
        let (data, status, respHeaders) = try await fetchLimitedWithHeaders(
            req: validated.request, maxKB: context.maxFetchKB,
            maxRedirectHops: validated.maxRedirectHops, hostPolicy: .bucketMatch)
        return (String(decoding: data, as: UTF8.self), status, respHeaders)
    }

    /// Loopback sejati untuk pengecualian http ber-kredensial.
    static func isLoopbackHost(_ rawHost: String) -> Bool {
        var h = rawHost.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[] "))
        while h.hasSuffix(".") { h.removeLast() }
        if h == "localhost" || h.hasSuffix(".localhost") { return true }
        // RONDE32_C6_LOOPBACK_IPV6_FORMS: ::1 bentuk panjang,
        // ::ffff:127.x, ::127.x juga loopback sejati.
        if h.contains(":"), let g = parseIPv6Groups(h) {
            if g.dropLast().allSatisfy({ $0 == 0 }) && g[7] == 1 { return true }
            if g[0] == 0 && g[1] == 0 && g[2] == 0 && g[3] == 0
                && g[4] == 0 && (g[5] == 0xFFFF || g[5] == 0) {
                return (g[6] >> 8) == 127
            }
            return false
        }
        let parts = h.split(separator: ".").compactMap { Int($0) }
        // 127.0.0.0/8 termasuk bentuk pendek 127.1
        return !parts.isEmpty && parts.count <= 4 && parts[0] == 127
            && h.split(separator: ".").count == parts.count
    }

    /// Resolusi {{SECRET:nama}} fail-closed: nama wajib ada di allowlist
    /// terdaftar dan secret wajib ada di Keychain; selain itu throw.
    /// `transform` meng-escape nilai sesuai konteks (JSON/header/path).
    static func resolveSentinelPlaceholders(
        in text: String, allowed: Set<String>,
        transform: (String) throws -> String
    ) throws -> String {
        guard text.contains("{{SECRET:") else { return text }
        let pattern = #"\{\{SECRET:([A-Za-z0-9_\-\.]+)\}\}"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            throw NSError(domain: "connector", code: 8,
                          userInfo: [NSLocalizedDescriptionKey: "SENTINEL_CONNECTOR_BLOCKED: pola placeholder tidak valid."])
        }
        var result = text
        let ns = result as NSString
        let matches = regex.matches(in: result, range: NSRange(location: 0, length: ns.length))
        // Placeholder rusak/tak tertutup ({{SECRET: tanpa }}) juga ditolak.
        guard matches.count == text.components(separatedBy: "{{SECRET:").count - 1 else {
            throw NSError(domain: "connector", code: 8,
                          userInfo: [NSLocalizedDescriptionKey: "SENTINEL_CONNECTOR_BLOCKED: placeholder {{SECRET:...}} tidak tertutup/valid. Request tidak dikirim."])
        }
        for match in matches.reversed() {
            guard match.numberOfRanges > 1 else { continue }
            let name = ns.substring(with: match.range(at: 1))
            guard allowed.contains(name) else {
                throw NSError(domain: "connector", code: 8,
                              userInfo: [NSLocalizedDescriptionKey: "SENTINEL_CONNECTOR_BLOCKED: {{SECRET:\(name)}} tidak ada di allowlist surrogate terdaftar. Request tidak dikirim."])
            }
            let value = KeychainStore.loadStatus(account: LocalSentinel.keychainAccount(for: name)).value ?? ""
            guard !value.isEmpty else {
                throw NSError(domain: "connector", code: 8,
                              userInfo: [NSLocalizedDescriptionKey: "SENTINEL_CONNECTOR_BLOCKED: secret \"\(name)\" belum tersimpan di Keychain. Request tidak dikirim."])
            }
            // Ronde 27: nilai persis didaftarkan sebelum request dikirim.
            LocalSentinel.registerSecretValue(value)
            result = (result as NSString).replacingCharacters(
                in: match.range, with: try transform(value))
        }
        return result
    }

    static func mcpCall(args: [String: Any], context: ToolContext) async throws -> String {
        // RONDE107_MCP_CLIENT_INTEROP: metode list mengikuti
        // nextCursor (maks 10 halaman/500 item) kecuali pemanggil
        // memberi cursor sendiri (satu halaman persis diminta).
        let method = args["method"] as? String ?? "tools/list"
        guard let listKey = MCPClient107.listKey(method) else {
            return try await mcpCallInternal(args: args, context: context,
                                             allowReinit: true)
        }
        var paramsDict: [String: Any]
        if let dict = args["params"] as? [String: Any] {
            paramsDict = dict
        } else if let raw = args["params"] as? String,
                  !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            guard let parsed = try? CappedJSON.parseObject(
                    with: Data(raw.utf8)) as? [String: Any] else {
                return try await mcpCallInternal(args: args, context: context,
                                                 allowReinit: true)
            }
            paramsDict = parsed
        } else if args["params"] == nil {
            paramsDict = [:]
        } else {
            return try await mcpCallInternal(args: args, context: context,
                                             allowReinit: true)
        }
        guard paramsDict["cursor"] == nil else {
            return try await mcpCallInternal(args: args, context: context,
                                             allowReinit: true)
        }
        var pageArgs = args
        var merged: [Any] = []
        var pages = 0
        var truncated = false
        var pageError: String? = nil
        var seenCursors: Set<String> = []
        var firstText = ""
        var firstObj: [String: Any]? = nil
        while pages < MCPClient107.maxListPages {
            let text = try await mcpCallInternal(args: pageArgs,
                                                 context: context,
                                                 allowReinit: true)
            pages += 1
            if pages == 1 { firstText = text }
            let jsonPart = text.range(of: "\n\n").map {
                String(text[$0.upperBound...])
            } ?? text
            let obj = (try? CappedJSON.parseObject(
                with: Data(jsonPart.utf8))) as? [String: Any]
            guard let obj, (obj["ok"] as? Bool) != false,
                  let result = obj["result"] as? [String: Any],
                  let items = result[listKey] as? [Any] else {
                if pages == 1 { return text }
                // Halaman lanjutan gagal: item yang sudah terkumpul
                // tetap dilaporkan, ditandai terpotong + errornya.
                truncated = true
                pageError = String(text.prefix(300))
                break
            }
            if firstObj == nil { firstObj = obj }
            for item in items {
                if merged.count >= MCPClient107.maxListItems {
                    truncated = true
                    break
                }
                merged.append(item)
            }
            if truncated { break }
            guard let cursor = MCPClient107.nextCursor(result) else { break }
            if seenCursors.contains(cursor) {
                truncated = true
                break
            }
            seenCursors.insert(cursor)
            if pages >= MCPClient107.maxListPages {
                truncated = true
                break
            }
            paramsDict["cursor"] = cursor
            pageArgs["params"] = paramsDict
            try Task.checkCancellation()
        }
        guard pages > 1 || truncated, var outObj = firstObj,
              var outResult = outObj["result"] as? [String: Any] else {
            return firstText
        }
        outResult[listKey] = merged
        outResult.removeValue(forKey: "nextCursor")
        var pagination: [String: Any] = [
            "pages": pages, "totalItems": merged.count,
            "truncated": truncated,
        ]
        if let pageError { pagination["pageError"] = pageError }
        outResult["pagination107"] = pagination
        outObj["result"] = outResult
        let data = (try? SafeJSON103.data(withJSONObject: outObj))
            ?? Data(firstText.utf8)
        let head = firstText.components(separatedBy: "\n").first ?? ""
        return "\(head)\n\n\(String(decoding: data, as: UTF8.self))"
    }

    /// Ronde 28 B6: hasil mcpCall terstruktur ok:false (error HTTP/
    /// JSON-RPC/isError/ambiguous) wajib dilaporkan isError oleh caller.
    static func mcpResultIsError(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("{"),
              let obj = try? CappedJSON.parseObject(with: Data(trimmed.utf8)) as? [String: Any]
        else { return false }
        if (obj["ok"] as? Bool) == false { return true }
        if (obj["mcpToolError"] as? Bool) == true { return true }
        if (obj["outcomeAmbiguous"] as? Bool) == true { return true }
        return false
    }

    private static func mcpErrorJSON(method: String, code: String,
                                     detail: String, status: Int? = nil) -> String {
        var obj: [String: Any] = [
            "ok": false,
            "errorCode": code,
            "retrySafe": false,
            "method": method,
            // Pesan server teredaksi + dicap sebelum ke model/log.
            "detail": String(PrivacyGate.redactForDiagnosticExport(detail).prefix(500)),
        ]
        if let status { obj["httpStatus"] = status }
        let data = (try? SafeJSON103.data(withJSONObject: obj)) ?? Data("{}".utf8)
        return String(decoding: data, as: UTF8.self)
    }

    private static func mcpAmbiguousJSON(method: String, detail: String) -> String {
        let obj: [String: Any] = [
            "ok": false,
            "errorCode": "MCP_CALL_OUTCOME_AMBIGUOUS",
            "outcomeAmbiguous": true,
            "retrySafe": false,
            "method": method,
            "detail": detail,
        ]
        let data = (try? SafeJSON103.data(withJSONObject: obj)) ?? Data("{}".utf8)
        return String(decoding: data, as: UTF8.self)
    }

    /// Ekstrak object JSON-RPC ber-id cocok dari body JSON polos atau SSE.
    /// RONDE107: event SSE digabung per blok kosong; beberapa
    /// baris data: dalam satu event digabung "\n" sesuai spec,
    /// baris event:/id:/komentar diabaikan. Fallback per-baris
    /// untuk server yang mengirim data: tanpa pemisah kosong.
    static func extractJSONRPCObject(body: String, requestId: String) -> [String: Any]? {
        func matches(_ obj: [String: Any]) -> Bool {
            guard let id = obj["id"] else { return false }
            return "\(id)" == requestId
        }
        func parse(_ payload: String) -> [String: Any]? {
            guard let d = payload.data(using: .utf8),
                  let obj = try? CappedJSON.parseObject(with: d) as? [String: Any],
                  matches(obj) else { return nil }
            return obj
        }
        if let obj = parse(body) { return obj }
        var eventData: [String] = []
        func flush() -> [String: Any]? {
            guard !eventData.isEmpty else { return nil }
            if let obj = parse(eventData.joined(separator: "\n")) {
                return obj
            }
            for line in eventData {
                if let obj = parse(line) { return obj }
            }
            return nil
        }
        for rawLine in body.components(separatedBy: "\n") {
            var line = rawLine
            if line.hasSuffix("\r") { line.removeLast() }
            if line.isEmpty {
                if let obj = flush() { return obj }
                eventData = []
                continue
            }
            guard line.hasPrefix("data:") else { continue }
            var payload = String(line.dropFirst(5))
            if payload.hasPrefix(" ") { payload.removeFirst() }
            eventData.append(payload)
        }
        return flush()
    }

    private static func mcpRawSend(args: [String: Any], context: ToolContext,
                                   rpcObject: [String: Any],
                                   sessionId: String?,
                                   protocolVersion: String = MCPClient107.offered)
        async throws -> (String, Int, [String: String]) {
        // RONDE107: versi dari server wajib lolos allowlist
        // sebelum masuk header (anti injeksi header).
        guard MCPClient107.supported.contains(protocolVersion) else {
            throw NSError(domain: "mcp", code: 7,
                          userInfo: [NSLocalizedDescriptionKey: "MCP_PROTOCOL_UNSUPPORTED: versi protokol MCP tidak didukung, request tidak dikirim."])
        }
        let bodyData = try SafeJSON103.data(withJSONObject: rpcObject)
        var forwarded = args
        forwarded["method"] = "POST"
        forwarded["path"] = ""
        forwarded["body"] = String(decoding: bodyData, as: UTF8.self)
        var headers = [
            "Accept": "application/json, text/event-stream",
            "MCP-Protocol-Version": protocolVersion,
        ]
        if let sessionId, !sessionId.isEmpty {
            // RONDE32_C5_MCP_SESSION_ID_VALIDATED (sisi kirim)
            guard isValidMCPSessionId(sessionId) else {
                throw NSError(domain: "mcp", code: 6,
                              userInfo: [NSLocalizedDescriptionKey: "MCP_SESSION_ID_INVALID: session-id server tidak valid, request tidak dikirim."])
            }
            headers["Mcp-Session-Id"] = sessionId
        }
        return try await connectorRequestDetailed(args: forwarded, context: context,
                                                  extraHeaders: headers)
    }

    private static func mcpCallInternal(args: [String: Any], context: ToolContext,
                                        allowReinit: Bool) async throws -> String {
        let method = args["method"] as? String ?? "tools/list"
        let allowed: Set<String> = ["initialize", "notifications/initialized", "ping",
                                    "tools/list", "tools/call", "resources/list",
                                    "resources/read", "prompts/list", "prompts/get"]
        guard allowed.contains(method) else {
            throw NSError(domain: "mcp", code: 5,
                          userInfo: [NSLocalizedDescriptionKey: "Method MCP '\(method)' tidak diizinkan."])
        }
        let paramsObj: Any
        if let dict = args["params"] as? [String: Any] {
            paramsObj = dict
        } else if let arr = args["params"] as? [Any] {
            paramsObj = arr
        } else if let rawStr = args["params"] as? String {
            let trimmed = rawStr.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                paramsObj = [String: Any]()
            } else if let parsed = try? CappedJSON.parseObject(with: Data(trimmed.utf8)) {
                paramsObj = parsed
            } else {
                throw NSError(domain: "mcp", code: 1,
                              userInfo: [NSLocalizedDescriptionKey: "Parameter params MCP bukan JSON valid."])
            }
        } else {
            paramsObj = [String: Any]()
        }

        let connectorName = args["connector"] as? String ?? ""
        // Ronde 23: sesi MCP keyed UUID + fingerprint endpoint/auth/token.
        let sessionMatches = context.connectors.filter {
            $0.name.localizedCaseInsensitiveCompare(connectorName) == .orderedSame
        }
        guard sessionMatches.count <= 1 else {
            throw ConnectorSecurityPolicy.error(
                "CONNECTOR_NAME_AMBIGUOUS", connectorName)
        }
        let sessionProfile = sessionMatches.first
        let sessionKey = sessionProfile?.id.uuidString ?? connectorName.lowercased()
        let sessionToken = sessionProfile.map {
            context.connectorTokenOverrides[$0.id]
                ?? KeychainStore.loadStatus(account: $0.keychainAccount).value ?? ""
        } ?? ""
        // Ronde 27: token MCP didaftarkan sebelum request keluar pertama.
        LocalSentinel.registerSecretValue(sessionToken)
        let sessionFingerprint = sessionProfile.map {
            ConnectorSecurityPolicy.sessionFingerprint(profile: $0, token: sessionToken)
        } ?? String()
        let isNotification = method.hasPrefix("notifications/")

        // Handshake sesi sekali per konektor (fallback stateless bila server menolak).
        if method != "initialize", !isNotification, mcpSessions.session(for: sessionKey, fingerprint: sessionFingerprint) == nil,
           !mcpSessions.hasSessionRecord(sessionKey, fingerprint: sessionFingerprint) {
            let initId = mcpSessions.nextId()
            let initObj: [String: Any] = [
                "jsonrpc": "2.0", "id": initId, "method": "initialize",
                "params": ["protocolVersion": MCPClient107.offered,
                           "capabilities": [String: Any](),
                           "clientInfo": ["name": "bays.Ai-iOS", "version": "3.0.0"]],
            ]
            do {
                let (initBody, initStatus, initHeaders) = try await mcpRawSend(
                    args: args, context: context, rpcObject: initObj, sessionId: nil)
                let initResp = extractJSONRPCObject(body: initBody,
                                                    requestId: initId)
                let negotiated = MCPClient107.negotiated(initResp)
                if initStatus < 400, initResp?["error"] == nil,
                   let version = negotiated.version {
                    let sid = initHeaders["mcp-session-id"] ?? ""
                    mcpSessions.store(sid, for: sessionKey,
                                      fingerprint: sessionFingerprint,
                                      protocolVersion: version)
                    _ = try? await mcpRawSend(
                        args: args, context: context,
                        rpcObject: ["jsonrpc": "2.0",
                                    "method": "notifications/initialized"],
                        sessionId: sid.isEmpty ? nil : sid,
                        protocolVersion: version)
                } else if initStatus < 400, negotiated.unsupported {
                    // Server menjawab versi di luar dukungan:
                    // jangan kirim method utama (apalagi tools/call).
                    return mcpErrorJSON(
                        method: method, code: "MCP_PROTOCOL_UNSUPPORTED",
                        detail: "Server MCP menegosiasikan versi protokol yang tidak didukung bays.Ai; request utama tidak dikirim.",
                        status: initStatus)
                } else if MCPClient107.isDefinitiveHandshakeRejection(
                            status: initStatus, obj: initResp) {
                    // Server stateless/tanpa handshake: tandai agar
                    // tidak dicoba tiap panggilan.
                    mcpSessions.store("", for: sessionKey,
                                      fingerprint: sessionFingerprint,
                                      protocolVersion: MCPClient107.offered)
                }
                // Selain itu (5xx/401/429/tak terparse): transien,
                // jangan racuni sesi jadi stateless permanen;
                // handshake dicoba lagi panggilan berikutnya.
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // Jaringan transien: sama, tanpa penanda stateless.
            }
            // RONDE56_MCP_OUTBOUND_CANCEL_GATE: try? handshake menelan
            // CancellationError; cancel user tidak boleh lanjut ke
            // kiriman utama (tools/call mutasi).
            try Task.checkCancellation()
        }

        let requestId = mcpSessions.nextId()
        var rpcObject: [String: Any] = ["jsonrpc": "2.0", "method": method, "params": paramsObj]
        if !isNotification { rpcObject["id"] = requestId }
        let sessionId = mcpSessions.session(for: sessionKey, fingerprint: sessionFingerprint)
        // RONDE107: header versi = hasil negosiasi sesi ini.
        let sessionProtocol107 = mcpSessions.protocolVersion(
            for: sessionKey, fingerprint: sessionFingerprint)
            ?? MCPClient107.offered

        let body: String
        let status: Int
        let respHeaders: [String: String]
        do {
            (body, status, respHeaders) = try await mcpRawSend(
                args: args, context: context, rpcObject: rpcObject,
                sessionId: sessionId, protocolVersion: sessionProtocol107)
        } catch let urlError as URLError {
            // Terkirim tapi hasil tidak diketahui: tools/call tidak boleh di-retry buta.
            if method == "tools/call" {
                return mcpAmbiguousJSON(method: method, detail: urlError.localizedDescription)
            }
            throw urlError
        }

        if method == "initialize", status < 400 {
            // RONDE107: simpan sesi hanya bila result valid dan
            // versi negosiasi didukung; error JSON-RPC diteruskan
            // ke penanganan di bawah tanpa menyimpan sesi.
            let initResp = extractJSONRPCObject(body: body,
                                                requestId: requestId)
            if initResp?["error"] == nil {
                let negotiated = MCPClient107.negotiated(initResp)
                if negotiated.unsupported {
                    mcpSessions.clear(sessionKey)
                    return mcpErrorJSON(
                        method: method, code: "MCP_PROTOCOL_UNSUPPORTED",
                        detail: "Server MCP menegosiasikan versi protokol yang tidak didukung bays.Ai.",
                        status: status)
                }
                if let version = negotiated.version {
                    mcpSessions.store(respHeaders["mcp-session-id"] ?? "",
                                      for: sessionKey,
                                      fingerprint: sessionFingerprint,
                                      protocolVersion: version)
                }
            }
        }
        if status == 404, sessionId != nil, allowReinit {
            mcpSessions.clear(sessionKey)
            if method == "tools/call" {
                return mcpAmbiguousJSON(method: method,
                                        detail: "HTTP 404 sesi kedaluwarsa sesudah tools/call terkirim; tidak diulang otomatis.")
            }
            try Task.checkCancellation() // RONDE56_MCP_OUTBOUND_CANCEL_GATE
            return try await mcpCallInternal(args: args, context: context, allowReinit: false)
        }
        // Ronde 28 B6: 5xx sesudah tools/call = hasil tak diketahui
        // (mutasi mungkin sudah jalan) -> ambiguous, bukan sukses/gagal pasti.
        if status >= 500, method == "tools/call" {
            return mcpAmbiguousJSON(method: method, detail: "HTTP \(status) sesudah tools/call terkirim.")
        }

        let obj = extractJSONRPCObject(body: body, requestId: requestId)
        // HTTP >=400 selalu error (4xx = penolakan pasti; 5xx non-tools/call
        // juga error), pesan server teredaksi.
        if status >= 400 {
            let serverMsg = (obj?["error"] as? [String: Any])?["message"] as? String
            return mcpErrorJSON(method: method, code: "MCP_HTTP_ERROR",
                                detail: serverMsg ?? String(body.prefix(500)),
                                status: status)
        }
        // Notifikasi tanpa id: 2xx tanpa body hasil adalah sukses sah.
        if isNotification {
            return "[\(connectorName)] HTTP \(status)\n\n\(body)"
        }
        guard let obj else {
            return mcpErrorJSON(method: method, code: "MCP_RESULT_MISSING",
                                detail: "Respons MCP bukan JSON-RPC ber-id cocok: \(String(body.prefix(300)))",
                                status: status)
        }
        if let rpcErrorRaw = obj["error"], !(rpcErrorRaw is NSNull) {
            let rpcError = rpcErrorRaw as? [String: Any]
            let msg = rpcError?["message"] as? String ?? "JSON-RPC error: \(rpcErrorRaw)"
            let codeText = rpcError?["code"].map { " (kode \($0))" } ?? ""
            return mcpErrorJSON(method: method, code: "MCP_JSONRPC_ERROR",
                                detail: msg + codeText, status: status)
        }
        guard let result = obj["result"] else {
            return mcpErrorJSON(method: method, code: "MCP_RESULT_MISSING",
                                detail: "Respons JSON-RPC MCP tanpa result maupun error.",
                                status: status)
        }
        if let resultDict = result as? [String: Any],
           (resultDict["isError"] as? Bool) == true {
            let structured: [String: Any] = [
                "ok": false, "mcpToolError": true, "retrySafe": false,
                "result": resultDict,
            ]
            let data = (try? SafeJSON103.data(withJSONObject: structured)) ?? Data("{}".utf8)
            return String(decoding: data, as: UTF8.self)
        }
        let data = (try? SafeJSON103.data(withJSONObject: obj)) ?? Data(body.utf8)
        return "[\(connectorName)] HTTP \(status)\n\n\(String(decoding: data, as: UTF8.self))"
    }

    static func webSearchResult(query: String, context: ToolContext) async throws -> (String, Bool) {
        let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? query
        if !context.searchEndpoint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let urlString = context.searchEndpoint.replacingOccurrences(of: "{query}", with: encoded)
            guard let url = URL(string: urlString), let host = url.host else {
                throw NSError(domain: "search", code: 1,
                              userInfo: [NSLocalizedDescriptionKey: "Search endpoint tidak valid."])
            }
            if context.blockPrivateHosts && isPrivateHost(host) {
                throw NSError(domain: "search", code: 2,
                              userInfo: [NSLocalizedDescriptionKey: "Host search endpoint lokal/private diblokir."])
            }
            // RONDE58_DNS_NO_DOUBLE_PREFLIGHT: gate publicOnly
            // tunggal di CappedNetwork di bawah.
            var req = URLRequest(url: url)
            req.timeoutInterval = context.timeoutSeconds
            req.setValue(effectiveUserAgent(context.webUserAgent), forHTTPHeaderField: "User-Agent")
            let key = KeychainStore.loadStatus(account: "search-api-key").value ?? ""
            if !key.isEmpty {
                // Ronde 27: search-api-key didaftarkan sebelum request keluar.
                LocalSentinel.registerSecretValue(key)
                // Bearer search key tidak boleh plaintext: https / loopback saja.
                guard url.scheme?.lowercased() == "https" || isLoopbackHost(host) else {
                    throw NSError(domain: "search", code: 3,
                                  userInfo: [NSLocalizedDescriptionKey: "CONNECTOR_PLAINTEXT_BLOCKED: search endpoint http non-loopback membawa Bearer API key; wajib https. Request tidak dikirim."])
                }
                req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            }
            // Ronde 26: redirect search endpoint ke host privat diblokir.
            let (data, status) = try await fetchLimited(
                req: req, maxKB: context.maxFetchKB,
                blockPrivateRedirects: context.blockPrivateHosts,
                maxRedirectHops: 3,
                hostPolicy: context.blockPrivateHosts ? .publicOnly : .any) // RONDE33_C4_SEARCH_ENDPOINT_DNS_GATE
            return ("HTTP \(status)\n\n\(String(decoding: data, as: UTF8.self))",
                    !(200...299).contains(status))
        }
        let searchURL: String
        switch context.searchEngine {
        case "google": searchURL = "https://www.google.com/search?hl=id&q=\(encoded)"
        case "bing": searchURL = "https://www.bing.com/search?q=\(encoded)"
        case "brave": searchURL = "https://search.brave.com/search?q=\(encoded)"
        default: searchURL = "https://html.duckduckgo.com/html/?q=\(encoded)"
        }
        return try await webFetchResult(urlString: searchURL, context: context)
    }

    // MARK: Lokasi

    static func currentLocation() async throws -> String {
        let manager = CLLocationManager()
        let status = manager.authorizationStatus
        if status == .denied || status == .restricted {
            // Ronde 29 (A6): izin ditolak = isError (throw).
            throw NSError(domain: "location", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "PERMISSION_DENIED: Izin lokasi ditolak. Aktifkan di Pengaturan > Izin iOS."])
        }
        if status == .notDetermined {
            manager.requestWhenInUseAuthorization()
            try await Task.sleep(nanoseconds: 1_500_000_000)
        }
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<String, Error>) in
            let delegate = LocationDelegate(manager: manager, continuation: continuation)
            manager.delegate = delegate
            manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
            manager.requestLocation()
            DispatchQueue.main.asyncAfter(deadline: .now() + 15) {
                delegate.finish(with: .failure(NSError(domain: "location", code: 1,
                    userInfo: [NSLocalizedDescriptionKey: "Timeout mengambil lokasi."])))
            }
        }
    }

    // MARK: Kontak

    static func searchContacts(query: String) async throws -> String {
        let store = CNContactStore()
        let granted = try await store.requestAccess(for: .contacts)
        guard granted else {
            throw NSError(domain: "contacts", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "PERMISSION_DENIED: Izin kontak ditolak."])
        }
        let keys = [CNContactGivenNameKey, CNContactFamilyNameKey,
                    CNContactPhoneNumbersKey, CNContactEmailAddressesKey] as [CNKeyDescriptor]
        let predicate = CNContact.predicateForContacts(matchingName: query)
        let contacts = try store.unifiedContacts(matching: predicate, keysToFetch: keys)
        if contacts.isEmpty { return "Tidak ada kontak cocok \"\(query)\"." }
        return contacts.prefix(10).map { c in
            let name = "\(c.givenName) \(c.familyName)".trimmingCharacters(in: .whitespaces)
            let phones = c.phoneNumbers.map { $0.value.stringValue }.joined(separator: ", ")
            let emails = c.emailAddresses.map { $0.value as String }.joined(separator: ", ")
            return "\(name) — \(phones)\(emails.isEmpty ? "" : " — \(emails)")"
        }.joined(separator: "\n")
    }

    // MARK: Kalender & reminder

    /// Parser ISO8601 fleksibel: mendukung fractional seconds, timezone Z/+07:00, maupun tanpa timezone.
    static func parseFlexibleISO8601(_ raw: String) -> Date? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }

        let isoFrac = ISO8601DateFormatter()
        isoFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = isoFrac.date(from: s) { return d }

        let isoStd = ISO8601DateFormatter()
        isoStd.formatOptions = [.withInternetDateTime]
        if let d = isoStd.date(from: s) { return d }

        let patterns = [
            "yyyy-MM-dd'T'HH:mm:ss.SSSZZZZZ",
            "yyyy-MM-dd'T'HH:mm:ssZZZZZ",
            "yyyy-MM-dd'T'HH:mmZZZZZ",
            "yyyy-MM-dd'T'HH:mm:ss.SSS",
            "yyyy-MM-dd'T'HH:mm:ss",
            "yyyy-MM-dd'T'HH:mm",
            "yyyy-MM-dd HH:mm:ss",
            "yyyy-MM-dd HH:mm",
            "yyyy-MM-dd",
        ]
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.timeZone = .current
        for p in patterns {
            df.dateFormat = p
            if let d = df.date(from: s) { return d }
        }
        return nil
    }

    static func calendarEvents(days: Int) async throws -> String {
        let store = EKEventStore()
        let granted = try await store.requestFullAccessToEvents()
        guard granted else {
            throw NSError(domain: "calendar", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "PERMISSION_DENIED: Izin kalender ditolak."])
        }
        let start = Date()
        // RONDE32_C10_CLAMP_DAYS (sisi fungsi)
        let safeDays = min(max(days, 1), 366)
        let end = Calendar.current.date(byAdding: .day, value: safeDays, to: start) ?? start
        let predicate = store.predicateForEvents(withStart: start, end: end, calendars: nil)
        let events = store.events(matching: predicate).sorted { $0.startDate < $1.startDate }
        if events.isEmpty { return "Tidak ada acara \(safeDays) hari ke depan." }
        let f = DateFormatter()
        f.locale = Locale(identifier: "id_ID")
        f.dateFormat = "EEE d MMM HH:mm"
        return events.prefix(30).map { "\(f.string(from: $0.startDate)) — \($0.title ?? "(tanpa judul)")" }
            .joined(separator: "\n")
    }

    static func createCalendarEvent(args: [String: Any]) async throws -> String {
        let store = EKEventStore()
        let granted = try await store.requestFullAccessToEvents()
        guard granted else {
            throw NSError(domain: "calendar", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "PERMISSION_DENIED: Izin kalender ditolak."])
        }
        guard let start = parseFlexibleISO8601(args["start_iso"] as? String ?? "") else {
            throw NSError(domain: "calendar", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "start_iso tidak valid, pakai contoh 2026-12-18T09:00:00+07:00 atau 2026-12-18T09:00"])
        }
        // RONDE32_C10_CLAMP_DURATION: 1e30/NaN tidak boleh jadi endDate liar.
        let rawMinutes = (args["duration_minutes"] as? NSNumber)?.doubleValue ?? 60
        let minutes = rawMinutes.isFinite ? min(max(rawMinutes, 1), 10_080) : 60
        let event = EKEvent(eventStore: store)
        event.title = args["title"] as? String ?? "Acara"
        event.startDate = start
        event.endDate = start.addingTimeInterval(minutes * 60)
        event.notes = args["notes"] as? String
        event.calendar = store.defaultCalendarForNewEvents
        try store.save(event, span: .thisEvent)
        return "Acara \"\(event.title ?? "")\" dibuat \(start.formatted())."
    }

    static func createReminder(args: [String: Any]) async throws -> String {
        let store = EKEventStore()
        let granted = try await store.requestFullAccessToReminders()
        guard granted else {
            throw NSError(domain: "reminder", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "PERMISSION_DENIED: Izin reminder ditolak."])
        }
        let reminder = EKReminder(eventStore: store)
        reminder.title = args["title"] as? String ?? "Pengingat"
        reminder.calendar = store.defaultCalendarForNewReminders()
        if let dueString = args["due_iso"] as? String,
           !dueString.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            guard let due = parseFlexibleISO8601(dueString) else {
                throw NSError(domain: "reminder", code: 1,
                              userInfo: [NSLocalizedDescriptionKey: "due_iso tidak valid, pakai format ISO8601 (mis. 2026-12-18T09:00)."])
            }
            reminder.dueDateComponents = Calendar.current.dateComponents(
                [.year, .month, .day, .hour, .minute], from: due)
            reminder.addAlarm(EKAlarm(absoluteDate: due))
        }
        try store.save(reminder, commit: true)
        return "Reminder \"\(reminder.title ?? "")\" dibuat."
    }
}

final class LocationDelegate: NSObject, CLLocationManagerDelegate {
    private var retainedManager: CLLocationManager?
    private var continuation: CheckedContinuation<String, Error>?
    init(manager: CLLocationManager, continuation: CheckedContinuation<String, Error>) {
        self.retainedManager = manager
        self.continuation = continuation
    }
    func finish(with result: Result<String, Error>) {
        guard let c = continuation else { return }
        continuation = nil
        retainedManager?.delegate = nil
        retainedManager = nil
        c.resume(with: result)
    }
    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let loc = locations.last else { return }
        finish(with: .success(String(
            format: "Lat %.6f, Lon %.6f (akurasi ±%.0f m)\nhttps://maps.apple.com/?q=%.6f,%.6f",
            loc.coordinate.latitude, loc.coordinate.longitude, loc.horizontalAccuracy,
            loc.coordinate.latitude, loc.coordinate.longitude)))
    }
    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        finish(with: .failure(error))
    }
}
