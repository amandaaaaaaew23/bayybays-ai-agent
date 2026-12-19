import Foundation
import CoreLocation
import Contacts
import EventKit

extension Notification.Name {
    static let mandyOpenBrowser = Notification.Name("mandyOpenBrowser")
}

// MARK: - Konektor, MCP, web search

extension LocalTools {
    static func connectorRequest(args: [String: Any], context: ToolContext,
                                 extraHeaders: [String: String] = [:]) async throws -> String {
        let (body, status, _) = try await connectorRequestDetailed(
            args: args, context: context, extraHeaders: extraHeaders)
        let name = args["connector"] as? String ?? ""
        let shown = context.connectors.first(where: {
            $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame
        })?.name ?? name
        return "[\(shown)] HTTP \(status)\n\n\(body)"
    }

    static func connectorRequestDetailed(args: [String: Any], context: ToolContext,
                                         extraHeaders: [String: String] = [:]) async throws -> (String, Int, [String: String]) {
        let name = args["connector"] as? String ?? ""
        guard let connector = context.connectors.first(where: {
            $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame
        }) else {
            let available = context.connectors
                .filter(\.isConfiguredWithStoredToken).map(\.name).joined(separator: ", ")
            throw NSError(domain: "connector", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Konektor \"\(name)\" tidak ditemukan. Konektor aktif terkonfigurasi: \(available.isEmpty ? "(tidak ada)" : available)"])
        }
        // Preset belum dikonfigurasi user (tanpa token/URL nyata) TIDAK dipanggil:
        // statusnya "belum diatur", bukan rusak — cegah 401/404 token contoh.
        guard connector.isConfiguredWithStoredToken else {
            throw NSError(domain: "connector", code: 4,
                          userInfo: [NSLocalizedDescriptionKey: "Konektor \"\(connector.name)\" belum diatur (token/URL nyata belum diisi user), jadi tidak dipanggil. Ini bukan kerusakan. Minta user mengisi di Atur > Katalog Konektor 1-Klik & MCP Hub."])
        }

        // Tolak path yang mencoba mengganti skema/host agar kredensial Keychain tidak bocor
        let rawPath = (args["path"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let lowerPath = rawPath.lowercased()
        if lowerPath.hasPrefix("http://") || lowerPath.hasPrefix("https://") ||
           lowerPath.hasPrefix("http:") || lowerPath.hasPrefix("https:") ||
           rawPath.contains("://") || rawPath.hasPrefix("//") || rawPath.hasPrefix("@") {
            throw NSError(domain: "connector", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "Path konektor harus relatif dan tidak boleh mengandung skema/host."])
        }

        let base = connector.baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        guard let baseURL = URL(string: base),
              let baseHost = baseURL.host?.lowercased(),
              let baseScheme = baseURL.scheme?.lowercased(),
              (baseScheme == "https" || baseScheme == "http") else {
            throw NSError(domain: "connector", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "Base URL konektor tidak valid: \(connector.baseURL)"])
        }

        let key = KeychainStore.load(account: connector.keychainAccount)
        var effectiveRawPath = rawPath
        if !key.isEmpty {
            if effectiveRawPath.contains("{token}") {
                effectiveRawPath = effectiveRawPath.replacingOccurrences(of: "{token}", with: key)
            } else if connector.servicePreset == "telegram" && !effectiveRawPath.lowercased().hasPrefix("/bot") {
                let cleanSub = effectiveRawPath.hasPrefix("/") ? String(effectiveRawPath.dropFirst()) : effectiveRawPath
                effectiveRawPath = "/bot\(key)/\(cleanSub)"
            }
        }

        // --- Ronde 11: kredensial tidak boleh jalan plaintext ---
        // Request ber-kredensial (Bearer/API-key/Basic, token Telegram/{token}
        // di path, placeholder secret, header Authorization kustom, token
        // webhook di URL) wajib https; http hanya loopback.
        let bodyArg = args["body"] as? String ?? ""
        let headersLower = connector.headersJSON.lowercased()
        let extraHeaderNamesLower = extraHeaders.keys.map { $0.lowercased() }
        let hasCredential =
            (!key.isEmpty && (connector.auth != .none || connector.servicePreset == "telegram"
                              || rawPath.contains("{token}")))
            || effectiveRawPath.contains("{{SECRET:")
            || bodyArg.contains("{{SECRET:")
            || connector.headersJSON.contains("{{SECRET:")
            || extraHeaders.values.contains(where: { $0.contains("{{SECRET:") })
            || headersLower.contains("authorization") || headersLower.contains("api-key")
            || extraHeaderNamesLower.contains("authorization")
            || extraHeaderNamesLower.contains(where: { $0.contains("api-key") })
            || base.lowercased().contains("/webhooks/")
        if hasCredential, baseScheme != "https", !Self.isLoopbackHost(baseHost) {
            throw NSError(domain: "connector", code: 7,
                          userInfo: [NSLocalizedDescriptionKey: "CONNECTOR_PLAINTEXT_BLOCKED: konektor \"\(connector.name)\" membawa kredensial tetapi base URL http non-loopback (\(baseHost)); wajib https (http hanya 127.0.0.1/::1/localhost). Request tidak dikirim."])
        }

        // --- Ronde 11: resolusi {{SECRET:nama}} fail-closed ---
        // Hanya https + nama terdaftar di allowlist surrogate Governor.
        // LocalSentinel (PhaseAEngine) sendiri tidak punya allowlist dan
        // registry Governor saat ini belum diisi siapa pun, jadi praktis
        // semua placeholder ditolak sampai ada pendaftaran eksplisit.
        let sentinelTexts = [effectiveRawPath, bodyArg, connector.headersJSON]
            + Array(extraHeaders.values)
        var sentinelAllowed: Set<String> = []
        if sentinelTexts.contains(where: { $0.contains("{{SECRET:") }) {
            guard baseScheme == "https" else {
                throw NSError(domain: "connector", code: 8,
                              userInfo: [NSLocalizedDescriptionKey: "SENTINEL_CONNECTOR_BLOCKED: resolusi {{SECRET:...}} hanya lewat https, bukan \(baseScheme). Request tidak dikirim."])
            }
            sentinelAllowed = await MainActor.run {
                PhysicalAndSecurityGovernor.shared.registeredSurrogates
            }
            effectiveRawPath = try Self.resolveSentinelPlaceholders(
                in: effectiveRawPath, allowed: sentinelAllowed) { value in
                var set = CharacterSet.urlPathAllowed
                set.remove(charactersIn: "/?#")
                return value.addingPercentEncoding(withAllowedCharacters: set) ?? value
            }
        }

        let relativePath: String
        if effectiveRawPath.isEmpty {
            relativePath = ""
        } else if effectiveRawPath == "/" {
            relativePath = "/"
        } else {
            relativePath = effectiveRawPath.hasPrefix("/") ? effectiveRawPath : "/" + effectiveRawPath
        }
        let full = base + relativePath
        guard let resolvedURL = URL(string: full)?.standardized,
              resolvedURL.host?.lowercased() == baseHost,
              resolvedURL.scheme?.lowercased() == baseScheme,
              resolvedURL.user == nil else {
            throw NSError(domain: "connector", code: 3,
                          userInfo: [NSLocalizedDescriptionKey: "URL hasil resolusi tidak cocok dengan host/skema konektor, ditolak demi keamanan."])
        }

        var req = URLRequest(url: resolvedURL)
        req.httpMethod = (args["method"] as? String ?? "GET").uppercased()
        req.timeoutInterval = context.timeoutSeconds
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(effectiveUserAgent(context.webUserAgent), forHTTPHeaderField: "User-Agent")

        if !key.isEmpty {
            switch connector.auth {
            case .bearer:
                req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            case .apiKeyHeader:
                req.setValue(key, forHTTPHeaderField: connector.authHeaderName)
            case .basic:
                req.setValue("Basic \(Data(key.utf8).base64EncodedString())", forHTTPHeaderField: "Authorization")
            case .none:
                break
            }
        }
        if let headersData = connector.headersJSON.data(using: .utf8),
           let headers = try? JSONSerialization.jsonObject(with: headersData) as? [String: Any] {
            for (k, v) in headers {
                let resolved = try Self.resolveSentinelPlaceholders(
                    in: "\(v)", allowed: sentinelAllowed) { value in
                    guard !value.contains("\r"), !value.contains("\n") else {
                        throw NSError(domain: "connector", code: 9,
                                      userInfo: [NSLocalizedDescriptionKey: "SENTINEL_CONNECTOR_BLOCKED: nilai secret mengandung CR/LF, tidak boleh masuk header."])
                    }
                    return value
                }
                req.setValue(resolved, forHTTPHeaderField: k)
            }
        }
        for (k, v) in extraHeaders {
            let resolved = try Self.resolveSentinelPlaceholders(
                in: v, allowed: sentinelAllowed) { value in
                guard !value.contains("\r"), !value.contains("\n") else {
                    throw NSError(domain: "connector", code: 9,
                                  userInfo: [NSLocalizedDescriptionKey: "SENTINEL_CONNECTOR_BLOCKED: nilai secret mengandung CR/LF, tidak boleh masuk header."])
                }
                return value
            }
            req.setValue(resolved, forHTTPHeaderField: k)
        }
        if !bodyArg.isEmpty {
            // Placeholder di body diasumsikan di dalam string JSON; nilai
            // di-escape sebagai isi string JSON (quote/backslash/newline aman).
            let resolvedBody = try Self.resolveSentinelPlaceholders(
                in: bodyArg, allowed: sentinelAllowed) { value in
                let encoded = try JSONEncoder().encode(value)
                let quoted = String(decoding: encoded, as: UTF8.self)
                return String(quoted.dropFirst().dropLast())
            }
            req.httpBody = Data(resolvedBody.utf8)
        }
        let (data, status, respHeaders) = try await fetchLimitedWithHeaders(req: req, maxKB: context.maxFetchKB)
        return (String(decoding: data, as: UTF8.self), status, respHeaders)
    }

    /// Loopback sejati untuk pengecualian http ber-kredensial.
    static func isLoopbackHost(_ rawHost: String) -> Bool {
        var h = rawHost.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[] "))
        while h.hasSuffix(".") { h.removeLast() }
        if h == "localhost" || h.hasSuffix(".localhost") || h == "::1" { return true }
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
            let value = KeychainStore.load(account: LocalSentinel.keychainAccount(for: name))
            guard !value.isEmpty else {
                throw NSError(domain: "connector", code: 8,
                              userInfo: [NSLocalizedDescriptionKey: "SENTINEL_CONNECTOR_BLOCKED: secret \"\(name)\" belum tersimpan di Keychain. Request tidak dikirim."])
            }
            result = (result as NSString).replacingCharacters(
                in: match.range, with: try transform(value))
        }
        return result
    }

    static func mcpCall(args: [String: Any], context: ToolContext) async throws -> String {
        try await mcpCallInternal(args: args, context: context, allowReinit: true)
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
        let data = (try? JSONSerialization.data(withJSONObject: obj)) ?? Data("{}".utf8)
        return String(decoding: data, as: UTF8.self)
    }

    /// Ekstrak object JSON-RPC ber-id cocok dari body JSON polos atau SSE data:.
    static func extractJSONRPCObject(body: String, requestId: String) -> [String: Any]? {
        func matches(_ obj: [String: Any]) -> Bool {
            guard let id = obj["id"] else { return false }
            return "\(id)" == requestId
        }
        if let d = body.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
           matches(obj) {
            return obj
        }
        for line in body.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("data:") else { continue }
            let payload = String(trimmed.dropFirst(5)).trimmingCharacters(in: .whitespaces)
            if let d = payload.data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
               matches(obj) {
                return obj
            }
        }
        return nil
    }

    private static func mcpRawSend(args: [String: Any], context: ToolContext,
                                   rpcObject: [String: Any],
                                   sessionId: String?) async throws -> (String, Int, [String: String]) {
        let bodyData = try JSONSerialization.data(withJSONObject: rpcObject)
        var forwarded = args
        forwarded["method"] = "POST"
        forwarded["path"] = ""
        forwarded["body"] = String(decoding: bodyData, as: UTF8.self)
        var headers = [
            "Accept": "application/json, text/event-stream",
            "MCP-Protocol-Version": "2025-03-26",
        ]
        if let sessionId, !sessionId.isEmpty {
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
            } else if let parsed = try? JSONSerialization.jsonObject(with: Data(trimmed.utf8)) {
                paramsObj = parsed
            } else {
                throw NSError(domain: "mcp", code: 1,
                              userInfo: [NSLocalizedDescriptionKey: "Parameter params MCP bukan JSON valid."])
            }
        } else {
            paramsObj = [String: Any]()
        }

        let connectorName = args["connector"] as? String ?? ""
        let sessionKey = connectorName.lowercased()
        let isNotification = method.hasPrefix("notifications/")

        // Handshake sesi sekali per konektor (fallback stateless bila server menolak).
        if method != "initialize", !isNotification, mcpSessions.session(for: sessionKey) == nil,
           !mcpSessions.hasSessionRecord(sessionKey) {
            let initId = mcpSessions.nextId()
            let initObj: [String: Any] = [
                "jsonrpc": "2.0", "id": initId, "method": "initialize",
                "params": ["protocolVersion": "2025-03-26",
                           "capabilities": [String: Any](),
                           "clientInfo": ["name": "bays.Ai-iOS", "version": "3.0.0"]],
            ]
            if let (_, initStatus, initHeaders) = try? await mcpRawSend(
                args: args, context: context, rpcObject: initObj, sessionId: nil),
               initStatus < 400 {
                let sid = initHeaders["mcp-session-id"] ?? ""
                mcpSessions.store(sid, for: sessionKey)
                _ = try? await mcpRawSend(
                    args: args, context: context,
                    rpcObject: ["jsonrpc": "2.0", "method": "notifications/initialized"],
                    sessionId: sid.isEmpty ? nil : sid)
            } else {
                // Server stateless/tanpa handshake: tandai agar tidak dicoba tiap panggilan.
                mcpSessions.store("", for: sessionKey)
            }
        }

        let requestId = mcpSessions.nextId()
        var rpcObject: [String: Any] = ["jsonrpc": "2.0", "method": method, "params": paramsObj]
        if !isNotification { rpcObject["id"] = requestId }
        let sessionId = mcpSessions.session(for: sessionKey)

        let body: String
        let status: Int
        let respHeaders: [String: String]
        do {
            (body, status, respHeaders) = try await mcpRawSend(
                args: args, context: context, rpcObject: rpcObject, sessionId: sessionId)
        } catch let urlError as URLError {
            // Terkirim tapi hasil tidak diketahui: tools/call tidak boleh di-retry buta.
            if method == "tools/call" {
                return mcpAmbiguousJSON(method: method, detail: urlError.localizedDescription)
            }
            throw urlError
        }

        if method == "initialize", status < 400 {
            mcpSessions.store(respHeaders["mcp-session-id"] ?? "", for: sessionKey)
        }
        if status == 404, sessionId != nil, allowReinit {
            mcpSessions.clear(sessionKey)
            if method == "tools/call" {
                return mcpAmbiguousJSON(method: method,
                                        detail: "HTTP 404 sesi kedaluwarsa sesudah tools/call terkirim; tidak diulang otomatis.")
            }
            return try await mcpCallInternal(args: args, context: context, allowReinit: false)
        }
        if [502, 503, 504].contains(status), method == "tools/call" {
            return mcpAmbiguousJSON(method: method, detail: "HTTP \(status) sesudah tools/call terkirim.")
        }

        if let obj = extractJSONRPCObject(body: body, requestId: requestId) {
            if let result = obj["result"] as? [String: Any],
               (result["isError"] as? Bool) == true {
                let structured: [String: Any] = [
                    "ok": false, "mcpToolError": true, "retrySafe": false,
                    "result": result,
                ]
                let data = (try? JSONSerialization.data(withJSONObject: structured)) ?? Data("{}".utf8)
                return String(decoding: data, as: UTF8.self)
            }
            let data = (try? JSONSerialization.data(withJSONObject: obj)) ?? Data(body.utf8)
            return "[\(connectorName)] HTTP \(status)\n\n\(String(decoding: data, as: UTF8.self))"
        }
        return "[\(connectorName)] HTTP \(status)\n\n\(body)"
    }

    static func webSearch(query: String, context: ToolContext) async throws -> String {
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
            var req = URLRequest(url: url)
            req.timeoutInterval = context.timeoutSeconds
            req.setValue(effectiveUserAgent(context.webUserAgent), forHTTPHeaderField: "User-Agent")
            let key = KeychainStore.load(account: "search-api-key")
            if !key.isEmpty {
                // Bearer search key tidak boleh plaintext: https / loopback saja.
                guard url.scheme?.lowercased() == "https" || isLoopbackHost(host) else {
                    throw NSError(domain: "search", code: 3,
                                  userInfo: [NSLocalizedDescriptionKey: "CONNECTOR_PLAINTEXT_BLOCKED: search endpoint http non-loopback membawa Bearer API key; wajib https. Request tidak dikirim."])
                }
                req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            }
            let (data, status) = try await fetchLimited(req: req, maxKB: context.maxFetchKB)
            return "HTTP \(status)\n\n\(String(decoding: data, as: UTF8.self))"
        }
        let searchURL: String
        switch context.searchEngine {
        case "google": searchURL = "https://www.google.com/search?hl=id&q=\(encoded)"
        case "bing": searchURL = "https://www.bing.com/search?q=\(encoded)"
        case "brave": searchURL = "https://search.brave.com/search?q=\(encoded)"
        default: searchURL = "https://html.duckduckgo.com/html/?q=\(encoded)"
        }
        return try await webFetch(urlString: searchURL, context: context)
    }

    // MARK: Lokasi

    static func currentLocation() async throws -> String {
        let manager = CLLocationManager()
        let status = manager.authorizationStatus
        if status == .denied || status == .restricted {
            return "Izin lokasi ditolak. Aktifkan di Pengaturan > Izin iOS."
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
        guard granted else { return "Izin kontak ditolak." }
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
        guard granted else { return "Izin kalender ditolak." }
        let start = Date()
        let end = Calendar.current.date(byAdding: .day, value: max(days, 1), to: start) ?? start
        let predicate = store.predicateForEvents(withStart: start, end: end, calendars: nil)
        let events = store.events(matching: predicate).sorted { $0.startDate < $1.startDate }
        if events.isEmpty { return "Tidak ada acara \(days) hari ke depan." }
        let f = DateFormatter()
        f.locale = Locale(identifier: "id_ID")
        f.dateFormat = "EEE d MMM HH:mm"
        return events.prefix(30).map { "\(f.string(from: $0.startDate)) — \($0.title ?? "(tanpa judul)")" }
            .joined(separator: "\n")
    }

    static func createCalendarEvent(args: [String: Any]) async throws -> String {
        let store = EKEventStore()
        let granted = try await store.requestFullAccessToEvents()
        guard granted else { return "Izin kalender ditolak." }
        guard let start = parseFlexibleISO8601(args["start_iso"] as? String ?? "") else {
            throw NSError(domain: "calendar", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "start_iso tidak valid, pakai contoh 2026-12-18T09:00:00+07:00 atau 2026-12-18T09:00"])
        }
        let minutes = (args["duration_minutes"] as? NSNumber)?.doubleValue ?? 60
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
        guard granted else { return "Izin reminder ditolak." }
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
