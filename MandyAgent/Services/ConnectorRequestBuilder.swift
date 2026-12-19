import Foundation

/// Ronde 23: builder request konektor tervalidasi (dipisah dari
/// ConnectorSecurityPolicy agar tiap file <450 baris, risiko type-check
/// SwiftUI/CI). Urutan header: headersJSON -> header internal/sistem ->
/// auth Keychain TERAKHIR, jadi tidak bisa ditimpa.
extension ConnectorSecurityPolicy {
    struct ValidatedRequest {
        var request: URLRequest
        var maxRedirectHops: Int
        var credentialed: Bool
    }

    /// resolver: (teks, konteks "path"|"header"|"body") -> teks ter-resolusi
    /// {{SECRET:nama}} fail-closed (diimplementasikan ExtraTools R11).
    static func buildValidatedRequest(
        profile: ConnectorProfile, token: String, method rawMethod: String,
        path rawPath: String, body rawBody: String,
        extraHeaders: [String: String], timeout: Double, userAgent: String,
        resolveSentinel: (String, String) throws -> String
    ) throws -> ValidatedRequest {
        // Method allowlist per kind.
        let method = rawMethod.trimmingCharacters(in: .whitespacesAndNewlines)
            .uppercased()
        let allowed: Set<String> = profile.kind == .mcp
            ? ["POST"] : ["GET", "POST", "PUT", "PATCH", "DELETE", "HEAD"]
        guard allowed.contains(method) else {
            throw error("CONNECTOR_METHOD_BLOCKED", method)
        }
        // Body caps.
        guard rawBody.utf8.count <= ConnectorLimits.maxBodyBytes else {
            throw error("CONNECTOR_BODY_TOO_LARGE")
        }
        if (method == "GET" || method == "HEAD"), !rawBody.isEmpty {
            throw error("CONNECTOR_BODY_FORBIDDEN", method)
        }
        // baseURL + token. Ronde 29 B7: template {token} di path
        // maupun baseURL membuat request credentialed; token kosong
        // ditolak, token di-percent-encode sebagai satu segmen.
        let cleanToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        let tokenInPath = hasTokenTemplate(rawPath)
        let tokenInBaseURL = hasTokenTemplate(profile.baseURL)
        let tokenTemplate = tokenInPath || tokenInBaseURL
        if profile.auth != .none || profile.servicePreset == "telegram"
            || tokenTemplate {
            guard !cleanToken.isEmpty,
                  cleanToken.utf8.count <= ConnectorLimits.tokenMaxBytes,
                  !cleanToken.contains("\r"), !cleanToken.contains("\n"),
                  !cleanToken.contains("\0") else {
                throw error("CONNECTOR_DISABLED_OR_UNCONFIGURED", profile.name)
            }
        }
        let encodedToken = percentEncodeTokenSegment(cleanToken)
        if tokenTemplate, cleanToken.utf8.count >= 8 {
            // Daftarkan ke Sentinel agar echo token di respons/error
            // tersensor (bentuk mentah + ter-encode).
            LocalSentinel.registerSecretValue(cleanToken)
            if encodedToken != cleanToken {
                LocalSentinel.registerSecretValue(encodedToken)
            }
        }
        let effectiveBaseURL = tokenInBaseURL
            ? profile.baseURL.replacingOccurrences(of: "{token}", with: encodedToken)
            : profile.baseURL
        let comps = try validateBaseURL(effectiveBaseURL, requireValue: true)!
        let scheme = comps.scheme!.lowercased()
        let host = comps.host!
        let bucket = ModelEndpointPolicy.classifyHost(host)
        // Path: cap, kontrol, fragment, backslash, @, skema/host absolut.
        let path = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard path.utf8.count <= ConnectorLimits.maxPathBytes,
              !hasControl(path), !path.contains("#"), !path.contains("\\"),
              !path.contains("@"), !path.hasPrefix("//"),
              !path.lowercased().hasPrefix("http:"),
              !path.lowercased().hasPrefix("https:"),
              !path.contains("://") else {
            throw error("CONNECTOR_PATH_INVALID", capUTF8(path, 120))
        }
        var effectivePath = path
        if !cleanToken.isEmpty {
            if effectivePath.contains("{token}") {
                effectivePath = effectivePath.replacingOccurrences(
                    of: "{token}", with: encodedToken)
            } else if profile.servicePreset == "telegram",
                      !effectivePath.lowercased().hasPrefix("/bot") {
                let sub = effectivePath.hasPrefix("/")
                    ? String(effectivePath.dropFirst()) : effectivePath
                effectivePath = "/bot\(encodedToken)/\(sub)"
            }
        }
        let headers = try parseHeadersJSON(
            profile.headersJSON, authHeaderName: profile.authHeaderName,
            rejectReserved: true)
        // Ronde 29 B7: {token} di path/baseURL = credentialed, jadi
        // plaintext non-loopback ditolak di bawah dan maxRedirect 0.
        let credentialed = profile.auth != .none
            || profile.servicePreset == "telegram"
            || tokenTemplate
            || hasCredentialPath(effectiveBaseURL)
            || effectivePath.contains("{{SECRET:")
            || rawBody.contains("{{SECRET:")
            || profile.headersJSON.contains("{{SECRET:")
            || extraHeaders.values.contains { $0.contains("{{SECRET:") }
        // Plaintext: http hanya konektor http LAN/Tailscale/loopback
        // tanpa kredensial; publik/mcp/webhook/berkredensial wajib https
        // (loopback dikecualikan untuk dev lokal).
        if scheme == "http", bucket != .loopback {
            if credentialed || bucket == .publicInternet
                || profile.kind == .mcp || profile.kind == .webhook {
                throw error("CONNECTOR_PLAINTEXT_BLOCKED", host)
            }
        }
        // Sentinel hanya https (R11), kecuali loopback dev.
        let sentinelPresent = effectivePath.contains("{{SECRET:")
            || rawBody.contains("{{SECRET:")
            || profile.headersJSON.contains("{{SECRET:")
            || extraHeaders.values.contains { $0.contains("{{SECRET:") }
        if sentinelPresent, scheme != "https", bucket != .loopback {
            throw error("SENTINEL_CONNECTOR_BLOCKED", "hanya https")
        }
        effectivePath = try resolveSentinel(effectivePath, "path")
        // Pisah query; cek segmen . / .. termasuk bentuk %2e/%2f/%5c.
        let querySplit = effectivePath.split(separator: "?", maxSplits: 1,
                                             omittingEmptySubsequences: false)
        let relPath = querySplit.first.map(String.init) ?? ""
        let rawQuery = querySplit.count > 1 ? String(querySplit[1]) : nil
        // Ronde 29 B7: %2F/%5C hasil encode token adalah isi segmen,
        // bukan traversal; netralkan sebelum cek segmen ter-encode.
        let checkPath = encodedToken.isEmpty ? relPath
            : relPath.replacingOccurrences(of: encodedToken, with: "TOKEN")
        let decoded = checkPath.removingPercentEncoding ?? checkPath
        for segment in decoded.split(separator: "/", omittingEmptySubsequences: false) {
            if segment == "." || segment == ".."
                || segment.contains("\\") {
                throw error("CONNECTOR_PATH_INVALID", "segmen traversal")
            }
        }
        let lowerRel = checkPath.lowercased()
        if lowerRel.contains("%2f") || lowerRel.contains("%5c")
            || lowerRel.contains("%2e%2e") {
            throw error("CONNECTOR_PATH_INVALID", "segmen ter-encode")
        }
        // Rakit URL: path kosong mempertahankan base path apa adanya
        // (webhook Discord tanpa "/" nyasar); non-kosong join 1 slash.
        var finalComps = comps
        if !relPath.isEmpty {
            let basePath = comps.percentEncodedPath
            let rel = relPath.hasPrefix("/") ? String(relPath.dropFirst()) : relPath
            finalComps.percentEncodedPath = basePath.isEmpty || basePath == "/"
                ? "/" + rel
                : (basePath.hasSuffix("/") ? basePath + rel : basePath + "/" + rel)
        }
        if let rawQuery, !rawQuery.isEmpty {
            finalComps.percentEncodedQuery = rawQuery
        }
        guard let url = finalComps.url,
              url.scheme?.lowercased() == scheme,
              url.host?.lowercased() == host.lowercased(),
              (url.port ?? (scheme == "https" ? 443 : 80))
                  == (comps.port ?? (scheme == "https" ? 443 : 80)),
              url.user == nil else {
            throw error("CONNECTOR_PATH_INVALID", "origin hasil berubah")
        }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.timeoutInterval = timeout
        // 1) headersJSON user (reserved sudah ditolak).
        for (key, value) in headers.sorted(by: { $0.key < $1.key }) {
            req.setValue(try resolveSentinel(value, "header"),
                         forHTTPHeaderField: key)
        }
        // 2) header internal (MCP protocol) tervalidasi, bukan reserved.
        for (key, value) in extraHeaders.sorted(by: { $0.key < $1.key }) {
            guard validHeaderName(key),
                  !reservedHeaders.contains(key.lowercased()),
                  value.utf8.count <= ConnectorLimits.maxHeaderValueBytes,
                  !hasControl(value) else {
                throw error("CONNECTOR_RESERVED_HEADER_BLOCKED", key)
            }
            req.setValue(try resolveSentinel(value, "header"),
                         forHTTPHeaderField: key)
        }
        // 3) header sistem, lalu auth Keychain terakhir.
        if !rawBody.isEmpty || profile.kind == .mcp {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        if !cleanToken.isEmpty {
            switch profile.auth {
            case .bearer:
                req.setValue("Bearer \(cleanToken)",
                             forHTTPHeaderField: "Authorization")
            case .apiKeyHeader:
                guard validHeaderName(profile.authHeaderName),
                      !["host", "content-length", "transfer-encoding",
                        "content-type"].contains(profile.authHeaderName.lowercased())
                else {
                    throw error("CONNECTOR_HEADER_NAME_INVALID",
                                profile.authHeaderName)
                }
                req.setValue(cleanToken, forHTTPHeaderField: profile.authHeaderName)
            case .basic:
                req.setValue(
                    "Basic \(Data(cleanToken.utf8).base64EncodedString())",
                    forHTTPHeaderField: "Authorization")
            case .none:
                break
            }
        }
        if !rawBody.isEmpty {
            req.httpBody = Data(try resolveSentinel(rawBody, "body").utf8)
        }
        let hops = (profile.kind == .http
                    && (method == "GET" || method == "HEAD") && !credentialed)
            ? ConnectorLimits.maxSameOriginGetHeadRedirects : 0
        return ValidatedRequest(request: req, maxRedirectHops: hops,
                                credentialed: credentialed)
    }
}
