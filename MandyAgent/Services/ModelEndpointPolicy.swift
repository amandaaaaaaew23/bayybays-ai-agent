import Foundation

/// Ronde 22 (Neon memetakan, Carbon memutuskan, Mandy mengaudit kode):
/// satu classifier host + validator endpoint model. LocalTools.isPrivateHost
/// tetap parser IP kanonik (shorthand inet_aton, oktal/hex/desimal,
/// IPv4-mapped); policy ini menambah bucket + blok reserved RFC6890.
enum ModelEndpointPolicy {
    enum Bucket { case loopback, privateLAN, tailscaleOrCGNAT, specialReserved, publicInternet }

    static let maxBaseURLBytes = 2_048
    static let maxCustomPathBytes = 256
    static let maxModelBytes = 128
    static let maxCustomHeaders = 16
    static let maxExtraBodyBytes = 16_384
    static let maxStoredFreeCandidates = 32
    static let maxFallbackAttemptsPerTurn = 4
    static let maxFetchedModels = 2_000

    static func capUTF8(_ text: String, _ maxBytes: Int) -> String {
        if text.utf8.count <= maxBytes { return text }
        var out = ""
        var used = 0
        for scalar in text.unicodeScalars {
            let n = String(scalar).utf8.count
            if used + n > maxBytes { break }
            out.unicodeScalars.append(scalar)
            used += n
        }
        return out
    }

    static func classifyHost(_ rawHost: String) -> Bucket {
        var h = rawHost.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[] "))
        while h.hasSuffix(".") { h.removeLast() }
        if h.isEmpty { return .specialReserved }
        if h == "localhost" || h.hasSuffix(".localhost") { return .loopback }
        if h.hasSuffix(".ts.net") { return .tailscaleOrCGNAT }
        if h.hasSuffix(".local") || h.hasSuffix(".internal") { return .privateLAN }
        // RONDE52_NONCANONICAL_HOST: bentuk numerik non-kanonik yang
        // dibaca resolver beda dari Int desimal (oktal 0177.0.0.1 =
        // 127.0.0.1, shorthand 127.1, hex 0x7f.1, integer tunggal)
        // fail-closed .specialReserved (ditolak semua validator +
        // bucket-match false). Kanonik dotted-quad lanjut di bawah.
        let labels52 = h.split(separator: ".", omittingEmptySubsequences: false)
        let numeric52 = !labels52.isEmpty && labels52.allSatisfy {
            !$0.isEmpty && ($0.allSatisfy(\.isNumber) || $0.hasPrefix("0x"))
        }
        if numeric52 {
            let canonical52 = labels52.count == 4 && labels52.allSatisfy {
                $0.allSatisfy(\.isNumber)
                    && ($0 == "0" || !$0.hasPrefix("0"))
                    && (Int($0).map { (0...255).contains($0) } ?? false)
            }
            if !canonical52 { return .specialReserved }
        }
        // RONDE52_MAPPED_IPV6: ::ffff:a.b.c.d / ::a.b.c.d (termasuk
        // bentuk hex ::ffff:7f00:1) dikelas dari IPv4 tertanamnya,
        // bukan .privateLAN generik, agar cek loopback/self-MCP kena.
        if h.contains(":"), let g52 = LocalTools.parseIPv6Groups(h),
           g52[0] == 0, g52[1] == 0, g52[2] == 0, g52[3] == 0,
           g52[4] == 0, g52[5] == 0xFFFF || g52[5] == 0,
           !(g52[6] == 0 && g52[7] <= 1) {
            let a52 = Int(g52[6] >> 8), b52 = Int(g52[6] & 0xFF)
            let c52 = Int(g52[7] >> 8)
            if a52 == 127 { return .loopback }
            if a52 == 100 && (64...127).contains(b52) { return .tailscaleOrCGNAT }
            if a52 == 10 || (a52 == 172 && (16...31).contains(b52))
                || (a52 == 192 && b52 == 168) { return .privateLAN }
            if a52 == 0 || (a52 == 169 && b52 == 254)
                || (a52 == 192 && b52 == 0) || a52 >= 224
                || (a52 == 198 && (b52 == 18 || b52 == 19 || (b52 == 51 && c52 == 100)))
                || (a52 == 203 && b52 == 0 && c52 == 113) {
                return .specialReserved
            }
            return .publicInternet
        }
        // Blok reserved yang belum ditangkap isPrivateHost.
        let parts = h.split(separator: ".").compactMap { Int($0) }
        if parts.count == 4, h.split(separator: ".").count == 4,
           parts.allSatisfy({ (0...255).contains($0) }) {
            let (a, b, c) = (parts[0], parts[1], parts[2])
            if a == 127 { return .loopback }
            if a == 100 && (64...127).contains(b) { return .tailscaleOrCGNAT }
            if a == 0 || (a == 169 && b == 254) || (a == 192 && b == 0 && c == 0)
                || (a == 192 && b == 0 && c == 2) || (a == 198 && (b == 18 || b == 19))
                || (a == 198 && b == 51 && c == 100) || (a == 203 && b == 0 && c == 113)
                || a >= 224 { return .specialReserved }
            if a == 10 || (a == 172 && (16...31).contains(b)) || (a == 192 && b == 168) {
                return .privateLAN
            }
            return .publicInternet
        }
        if h == "::1" || h == "0:0:0:0:0:0:0:1" { return .loopback }
        if h == "::" || h.hasPrefix("2001:db8") || h.hasPrefix("ff") && h.contains(":") {
            return .specialReserved
        }
        if LocalTools.isPrivateHost(h) { return .privateLAN }
        // Hostname satu label (intranet) = LAN; publik wajib ada titik.
        if !h.contains(".") && !h.contains(":") { return .privateLAN }
        return .publicInternet
    }

    static func isLocalOrPrivate(host: String) -> Bool {
        classifyHost(host) != .publicInternet
    }

    /// Validasi baseURL profil user / kandidat gratis. Return kode error
    /// atau nil bila lolos. apiKey hanya dipakai untuk aturan http LAN.
    static func validateBaseURL(_ raw: String, apiKey: String,
                                allowInsecureLocalHTTP: Bool,
                                freeCandidate: Bool) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...maxBaseURLBytes).contains(trimmed.utf8.count),
              !trimmed.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }),
              let comps = URLComponents(string: trimmed),
              let scheme = comps.scheme?.lowercased(),
              let host = comps.host, !host.isEmpty else {
            return "ENDPOINT_URL_INVALID"
        }
        if comps.user != nil || comps.password != nil { return "URL_USERINFO_BLOCKED" }
        guard scheme == "https" || scheme == "http" else { return "URL_SCHEME_INVALID" }
        let bucket = classifyHost(host)
        if bucket == .specialReserved { return "ENDPOINT_RESERVED_IP_BLOCKED" }
        if freeCandidate {
            return (scheme == "https" && bucket == .publicInternet)
                ? nil : "FREE_CANDIDATE_ENDPOINT_BLOCKED"
        }
        switch bucket {
        case .publicInternet:
            return scheme == "https" ? nil : "INSECURE_PUBLIC_HTTP_BLOCKED"
        case .loopback:
            return nil
        case .privateLAN, .tailscaleOrCGNAT:
            if scheme == "https" { return nil }
            if apiKey.trimmingCharacters(in: .whitespaces).isEmpty { return nil }
            return allowInsecureLocalHTTP ? nil : "INSECURE_LOCAL_HTTP_KEY_OPTIN_REQUIRED"
        case .specialReserved:
            return "ENDPOINT_RESERVED_IP_BLOCKED"
        }
    }

    static func validateModelID(_ model: String, gemini: Bool) -> String? {
        var m = model
        if gemini, m.hasPrefix("models/") { m = String(m.dropFirst(7)) }
        guard (1...maxModelBytes).contains(m.utf8.count) else {
            return gemini ? "GEMINI_MODEL_ID_INVALID" : "MODEL_ID_INVALID"
        }
        let allowed = gemini
            ? CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._-")
            : CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._:@/-")
        guard m.unicodeScalars.allSatisfy({ allowed.contains($0) }) else {
            return gemini ? "GEMINI_MODEL_ID_INVALID" : "MODEL_ID_INVALID"
        }
        let segments = m.split(separator: "/", omittingEmptySubsequences: false)
        guard segments.count <= 4,
              segments.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else {
            return gemini ? "GEMINI_MODEL_ID_INVALID" : "MODEL_ID_INVALID"
        }
        return nil
    }

    /// Model ter-encode per segmen untuk substitusi {model} di customPath.
    static func encodedModelPath(_ model: String) -> String {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._:@-")
        return model.split(separator: "/", omittingEmptySubsequences: false)
            .map { String($0).addingPercentEncoding(withAllowedCharacters: allowed) ?? "" }
            .joined(separator: "/")
    }

    static func validateCustomPath(_ path: String) -> String? {
        if path.isEmpty { return nil }
        guard path.utf8.count <= maxCustomPathBytes, path.hasPrefix("/"),
              !path.contains(".."), !path.contains("//"), !path.contains("\\"),
              !path.contains("?"), !path.contains("#"),
              !path.lowercased().contains("%00"),
              !path.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F })
        else { return "CUSTOM_PATH_INVALID" }
        return nil
    }

    static let reservedHeaders: Set<String> = [
        "authorization", "proxy-authorization", "x-api-key", "x-goog-api-key",
        "api-key", "cookie", "set-cookie", "host", "content-length",
        "content-type", "transfer-encoding", "accept-encoding", "connection",
        "keep-alive", "upgrade", "te", "expect",
    ]

    /// Header kustom tervalidasi; placeholder {{SECRET:}} tetap ditangani
    /// pemanggil (hanya https). Return (headers, kodeError).
    static func validatedCustomHeaders(_ json: String) -> ([String: String], String?) {
        if json.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return ([:], nil) }
        guard json.utf8.count <= maxExtraBodyBytes,
              let data = json.data(using: .utf8),
              let obj = try? CappedJSON.parseObject(with: data) as? [String: Any]
        else { return ([:], "CUSTOM_HEADER_INVALID") }
        guard obj.count <= maxCustomHeaders else { return ([:], "CUSTOM_HEADERS_LIMIT_EXCEEDED") }
        var out: [String: String] = [:]
        let keyAllowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-")
        for (k, v) in obj {
            let value = "\(v)"
            guard (1...64).contains(k.utf8.count),
                  k.unicodeScalars.allSatisfy({ keyAllowed.contains($0) }),
                  value.utf8.count <= 1_024,
                  !value.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F })
            else { return ([:], "CUSTOM_HEADER_INVALID") }
            if reservedHeaders.contains(k.lowercased()) {
                return ([:], "RESERVED_HEADER_OVERRIDE_BLOCKED")
            }
            out[k] = value
        }
        return (out, nil)
    }

    static let reservedBodyKeys: Set<String> = [
        "model", "messages", "contents", "input", "system", "system_instruction",
        "systeminstruction", "stream", "tools", "tool_choice", "toolconfig",
        "functions", "function_call", "cachedcontent",
    ]

    static func validatedExtraBody(_ json: String) -> ([String: Any], String?) {
        if json.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return ([:], nil) }
        guard json.utf8.count <= maxExtraBodyBytes else { return ([:], "EXTRA_BODY_TOO_LARGE") }
        guard let data = json.data(using: .utf8),
              let obj = try? CappedJSON.parseObject(with: data) as? [String: Any],
              obj.count <= 32, jsonDepth(obj) <= 16
        else { return ([:], "EXTRA_BODY_INVALID") }
        for k in obj.keys where reservedBodyKeys.contains(k.lowercased()) {
            return ([:], "RESERVED_BODY_KEY_OVERRIDE_BLOCKED")
        }
        return (obj, nil)
    }

    private static func jsonDepth(_ value: Any, _ depth: Int = 1) -> Int {
        if depth > 17 { return depth }
        if let dict = value as? [String: Any] {
            return dict.values.map { jsonDepth($0, depth + 1) }.max() ?? depth
        }
        if let arr = value as? [Any] {
            return arr.map { jsonDepth($0, depth + 1) }.max() ?? depth
        }
        return depth
    }

    static func isValidFreeCandidate(_ c: FreeModelCandidate) -> Bool {
        validateBaseURL(c.baseURL, apiKey: "", allowInsecureLocalHTTP: false,
                        freeCandidate: true) == nil
            && validateModelID(c.model, gemini: false) == nil
    }

    /// Kandidat gratis tersimpan: valid saja, dedupe (baseURL, model),
    /// cap 32, urutan asli dipertahankan (default bawaan di depan).
    static func sanitizedFreeCandidates(_ list: [FreeModelCandidate]) -> [FreeModelCandidate] {
        var seen = Set<String>()
        var out: [FreeModelCandidate] = []
        for c in list where isValidFreeCandidate(c) {
            let key = c.baseURL.lowercased() + "|" + c.model
            if seen.insert(key).inserted { out.append(c) }
            if out.count >= maxStoredFreeCandidates { break }
        }
        return out
    }
}

/// Ronde 22: redirect LLM. Gratis = 0 hop; profil user = maks 2 hop
/// same-origin (scheme+host+port). Cross-host tidak pernah menerima
/// replay body prompt + header auth.
final class LLMRedirectGuard: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let maxHops: Int
    private var hops = 0
    init(maxHops: Int) { self.maxHops = maxHops }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        hops += 1
        guard hops <= maxHops,
              let from = response.url, let to = request.url,
              from.scheme?.lowercased() == to.scheme?.lowercased(),
              from.host?.lowercased() == to.host?.lowercased(),
              (from.port ?? (from.scheme == "https" ? 443 : 80))
                == (to.port ?? (to.scheme == "https" ? 443 : 80))
        else {
            completionHandler(nil) // ENDPOINT_REDIRECT_BLOCKED: 3xx diteruskan apa adanya
            return
        }
        completionHandler(request)
    }
}
