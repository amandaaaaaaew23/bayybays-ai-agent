import CryptoKit
import Foundation

/// Ronde 25 (Neon memetakan, Carbon memutuskan, Mandy mengaudit kode):
/// keamanan plugin WebView/userscript. Matching terstruktur per komponen
/// URL, linear, tanpa regex, identik Swift<->JS (wrapper memakai salinan
/// logika yang sama); fallback lama `pattern.contains(host)` dihapus.
/// Host publik memakai classifier nyata ModelEndpointPolicy.classifyHost
/// (Carbon menyebutnya EndpointHostPolicy; nama itu tidak ada di kode).
enum UserscriptSecurityPolicy {
    static let maxScripts = 24
    static let maxCodeBytes = 524_288
    static let maxIDBytes = 64
    static let maxNameBytes = 64
    static let maxNamespaceBytes = 128
    static let maxVersionBytes = 32
    static let maxSummaryBytes = 256
    static let maxPatterns = 32
    static let maxPatternBytes = 256
    static let maxConnectDomains = 32
    static let maxGMKeysPerScript = 64
    static let maxGMKeyBytes = 128
    static let maxGMValueBytes = 16_384
    static let maxGMBytesPerScript = 131_072
    static let maxGMBytesGlobal = 1_048_576

    static func cap(_ s: String, _ maxBytes: Int) -> String {
        ModelEndpointPolicy.capUTF8(s, maxBytes)
    }

    static func cleanLine(_ raw: String, maxBytes: Int) -> String {
        PersonaAndCatalogPolicy.cleanLine(raw, maxBytes: maxBytes)
    }

    /// Ronde 29 B1: hex SHA-256 (CryptoKit) untuk nama world userscript.
    static func sha256Hex(_ raw: String) -> String {
        SHA256.hash(data: Data(raw.utf8))
            .map { String(format: "%02x", $0) }.joined()
    }

    /// Ronde 29 B1: nama WKContentWorld tidak lagi memuat id mentah
    /// (id bisa bentrok/berkarakter aneh pasca-sanitasi): prefix tetap
    /// "bays.us." + 32 hex pertama SHA-256(script.id).
    static func worldName(scriptID: String) -> String {
        "bays.us." + String(sha256Hex(scriptID).prefix(32))
    }

    /// Ronde 29 B2: id bentrok pasca-sanitasi didisambiguasi -2/-3/…
    /// (total <=64 byte), bukan dibuang diam-diam.
    static func disambiguatedID(_ raw: String, taken: Set<String>) -> String {
        if !taken.contains(raw) { return raw }
        var n = 2
        while true {
            let suffix = "-\(n)"
            let candidate = cap(raw, maxIDBytes - suffix.utf8.count) + suffix
            if !taken.contains(candidate) { return candidate }
            n += 1
        }
    }

    // MARK: - Matching terstruktur (Swift = JS)

    /// Wildcard linear dua pointer: `*` = 0+ karakter, sisanya literal.
    static func wildcardMatch(pattern: String, value: String) -> Bool {
        let p = Array(pattern), v = Array(value)
        var pi = 0, vi = 0, star = -1, retry = 0
        while vi < v.count {
            if pi < p.count && p[pi] == v[vi] { pi += 1; vi += 1 }
            else if pi < p.count && p[pi] == "*" { star = pi; retry = vi; pi += 1 }
            else if star >= 0 { pi = star + 1; retry += 1; vi = retry }
            else { return false }
        }
        while pi < p.count && p[pi] == "*" { pi += 1 }
        return pi == p.count
    }

    /// Pola sah: "<all_urls>" | "*://*/*" | "http*://*/*" |
    /// <scheme>://<hostPort><path>. Kosong, "*", "/regex/" ditolak.
    static func isValidPattern(_ raw: String) -> Bool {
        let p = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...maxPatternBytes).contains(p.utf8.count),
              p.unicodeScalars.allSatisfy({ $0.value >= 0x21 && $0.value != 0x7F }),
              !p.contains("\\") else { return false }
        let lower = p.lowercased()
        if ["<all_urls>", "*://*/*", "http*://*/*"].contains(lower) { return true }
        guard let sep = lower.range(of: "://") else { return false }
        let scheme = String(lower[..<sep.lowerBound])
        guard ["http", "https", "*", "http*"].contains(scheme) else { return false }
        let rest = String(lower[sep.upperBound...])
        let hostPort = rest.split(separator: "/", maxSplits: 1,
                                  omittingEmptySubsequences: false).first.map(String.init) ?? ""
        guard !hostPort.isEmpty, !hostPort.contains("@"),
              !hostPort.contains("?"), !hostPort.contains("#") else { return false }
        var host = hostPort
        if let colon = hostPort.lastIndex(of: ":") {
            host = String(hostPort[..<colon])
            let port = String(hostPort[hostPort.index(after: colon)...])
            guard port == "*" || (Int(port).map { (1...65_535).contains($0) } ?? false)
            else { return false }
        }
        if host == "*" { return true }
        if host.hasPrefix("*.") {
            let domain = String(host.dropFirst(2))
            return domain.contains(".") && !domain.contains("*")
                && domain.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "." }
        }
        return !host.contains("*")
            && host.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "." }
    }

    /// Satu pola vs URL. Target wajib http/https + host non-kosong.
    static func patternMatches(_ raw: String, url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host?.lowercased(), !host.isEmpty else { return false }
        let p = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard isValidPattern(p) else { return false }
        if ["<all_urls>", "*://*/*", "http*://*/*"].contains(p) { return true }
        guard let sep = p.range(of: "://") else { return false }
        let pScheme = String(p[..<sep.lowerBound])
        if pScheme != "*" && pScheme != "http*" && pScheme != scheme { return false }
        let rest = String(p[sep.upperBound...])
        let slash = rest.firstIndex(of: "/")
        let hostPort = slash.map { String(rest[..<$0]) } ?? rest
        let pathPattern = slash.map { String(rest[$0...]) } ?? "/*"
        var pHost = hostPort
        if let colon = hostPort.lastIndex(of: ":") {
            pHost = String(hostPort[..<colon])
            let port = String(hostPort[hostPort.index(after: colon)...])
            if port != "*" {
                let effective = url.port ?? (scheme == "https" ? 443 : 80)
                guard Int(port) == effective else { return false }
            }
        }
        let hostOK: Bool
        if pHost == "*" { hostOK = true }
        else if pHost.hasPrefix("*.") {
            let domain = String(pHost.dropFirst(2))
            hostOK = host == domain || host.hasSuffix("." + domain)
        } else { hostOK = host == pHost }
        guard hostOK else { return false }
        var target = url.path.isEmpty ? "/" : url.path
        if let q = url.query, !q.isEmpty { target += "?" + q }
        return wildcardMatch(pattern: pathPattern, value: target.lowercased())
    }

    static func scriptMatches(_ script: BrowserUserscript, url: URL) -> Bool {
        script.matches.contains { patternMatches($0, url: url) }
            && !script.excludes.contains { patternMatches($0, url: url) }
    }

    // MARK: - @connect

    /// Normalisasi satu entri @connect; nil = buang. "*" dan "self" sah.
    static func normalizedConnect(_ raw: String) -> String? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if s == "*" || s == "self" { return s }
        if s.hasPrefix("*.") { s = String(s.dropFirst(2)) }
        else if s.hasPrefix(".") { s = String(s.dropFirst()) }
        guard (1...253).contains(s.utf8.count), !s.contains(".."),
              !s.contains("://"), !s.contains("/"), !s.contains("?"),
              !s.contains("#"), !s.contains("@"), !s.contains(":"),
              !s.contains(" "), s.contains("."),
              s.allSatisfy({ ($0.isLetter && $0.isASCII) || $0.isNumber
                             || $0 == "-" || $0 == "." }),
              !s.hasPrefix("-"), !s.hasSuffix("-"),
              !s.hasPrefix("."), !s.hasSuffix(".") else { return nil }
        return s
    }

    static func connectAllows(_ domains: [String], host: String, sameOriginHost: String?) -> Bool {
        let h = host.lowercased()
        if let sameOriginHost, h == sameOriginHost.lowercased() { return true }
        for raw in domains {
            guard let d = normalizedConnect(raw) else { continue }
            if d == "*" { return true }
            if d == "self" { continue }
            if h == d || h.hasSuffix("." + d) { return true }
        }
        return false
    }

    // MARK: - Ronde 28 B3: origin persis + aturan GM XHR

    /// Port efektif: eksplisit, atau default skema (https 443/http 80).
    /// :443 eksplisit pada https == tanpa port.
    static func effectivePort(_ url: URL) -> Int? {
        if let port = url.port { return port }
        switch url.scheme?.lowercased() {
        case "https": return 443
        case "http": return 80
        default: return nil
        }
    }

    /// Same-origin persis: skema + host + port efektif sama.
    static func isSameOrigin(_ a: URL, _ b: URL) -> Bool {
        guard let aScheme = a.scheme?.lowercased(),
              let bScheme = b.scheme?.lowercased(), aScheme == bScheme,
              let aHost = a.host?.lowercased(), !aHost.isEmpty,
              let bHost = b.host?.lowercased(), aHost == bHost,
              let aPort = effectivePort(a), let bPort = effectivePort(b)
        else { return false }
        return aPort == bPort
    }

    /// @connect eksplisit menyebut host ini (bukan "*", bukan "self").
    static func explicitConnectAllows(_ domains: [String], host: String) -> Bool {
        let h = host.lowercased()
        for raw in domains {
            guard let d = normalizedConnect(raw), d != "*", d != "self" else { continue }
            if h == d || h.hasSuffix("." + d) { return true }
        }
        return false
    }

    /// Keputusan GM_xmlhttpRequest. nil = boleh; selain itu kode error.
    /// Target diasumsikan sudah lolos isPublicHTTPURL di pemanggil.
    /// - Tab https -> target http = downgrade, selalu ditolak.
    /// - Same-origin persis (skema+host+port efektif) boleh.
    /// - Host @connect eksplisit boleh, termasuk port nonstandar.
    /// - @connect "*" hanya port standar skemanya.
    /// - Selain itu (termasuk host sama beda skema/port tanpa @connect
    ///   eksplisit, dan "self" lintas origin) ditolak.
    static func gmXHRBlockCode(domains: [String], target: URL, tab: URL) -> String? {
        let tabScheme = tab.scheme?.lowercased() ?? ""
        let targetScheme = target.scheme?.lowercased() ?? ""
        if tabScheme == "https" && targetScheme == "http" {
            return "GM_INSECURE_DOWNGRADE_BLOCKED"
        }
        if isSameOrigin(target, tab) { return nil }
        guard let host = target.host?.lowercased(), !host.isEmpty,
              let port = effectivePort(target) else {
            return "GM_CONNECT_NOT_ALLOWED"
        }
        if explicitConnectAllows(domains, host: host) { return nil }
        let standardPort = targetScheme == "https" ? 443 : 80
        let hasWildcard = domains.contains { normalizedConnect($0) == "*" }
        if hasWildcard {
            return port == standardPort ? nil : "GM_NONSTANDARD_PORT_BLOCKED"
        }
        return "GM_CONNECT_NOT_ALLOWED"
    }

    /// Perbandingan token constant-time (panjang beda = false).
    static func constantTimeEquals(_ a: String, _ b: String) -> Bool {
        let aBytes = Array(a.utf8), bBytes = Array(b.utf8)
        guard aBytes.count == bBytes.count, !aBytes.isEmpty else { return false }
        var diff: UInt8 = 0
        for i in 0..<aBytes.count { diff |= aBytes[i] ^ bBytes[i] }
        return diff == 0
    }

    /// URL publik http/https tanpa userinfo; host wajib publicInternet
    /// (loopback/LAN/Tailscale/reserved/obfuscated diblokir classifier).
    static func isPublicHTTPURL(_ url: URL, maxBytes: Int = 2_048) -> Bool {
        guard url.absoluteString.utf8.count <= maxBytes,
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              url.user == nil, url.password == nil,
              let host = url.host, !host.isEmpty else { return false }
        return ModelEndpointPolicy.classifyHost(host) == .publicInternet
    }

    /// Ronde 28 B2: unduhan .user.js hanya https publik (tanpa
    /// userinfo, cap panjang, host publicInternet). http/file/LAN/
    /// loopback ditolak sebelum request dibuat.
    static func isPublicHTTPSURL(_ url: URL, maxBytes: Int = 2_048) -> Bool {
        url.scheme?.lowercased() == "https" && isPublicHTTPURL(url, maxBytes: maxBytes)
    }

    // MARK: - Sanitasi script + builtin kanonik

    static var builtinIDs: Set<String> { Set(BrowserUserscript.builtInCatalog.map(\.id)) }

    static func isBuiltinCollision(_ script: BrowserUserscript) -> Bool {
        if builtinIDs.contains(script.id) { return true }
        return BrowserUserscript.builtInCatalog.contains {
            $0.name.lowercased() == script.name.lowercased()
                && $0.namespace.lowercased() == script.namespace.lowercased()
        }
    }

    /// Validasi instal manual (fail-closed). Return kode error/nil.
    static func validateInstall(_ script: BrowserUserscript,
                                existingCount: Int, isUpdate: Bool) -> String? {
        if isBuiltinCollision(script) { return "USERSCRIPT_BUILTIN_PROTECTED" }
        if !isUpdate && existingCount >= maxScripts { return "USERSCRIPT_LIMIT_EXCEEDED" }
        if script.code.isEmpty { return "USERSCRIPT_METADATA_INVALID" }
        if script.code.utf8.count > maxCodeBytes { return "USERSCRIPT_CODE_TOO_LARGE" }
        let validMatches = script.matches.filter { isValidPattern($0) }
        if script.matches.isEmpty || validMatches.isEmpty { return "USERSCRIPT_MATCH_REQUIRED" }
        if validMatches.count != script.matches.count
            || script.excludes.contains(where: { !isValidPattern($0) }) {
            return "USERSCRIPT_PATTERN_INVALID"
        }
        if cleanLine(script.name, maxBytes: maxNameBytes).isEmpty {
            return "USERSCRIPT_METADATA_INVALID"
        }
        return nil
    }

    private static func sanitizedUserScript(_ raw: BrowserUserscript,
                                            externalRestore: Bool) -> BrowserUserscript {
        var s = raw
        s.id = cleanLine(s.id, maxBytes: maxIDBytes)
        if s.id.isEmpty { s.id = UUID().uuidString }
        s.name = cleanLine(s.name, maxBytes: maxNameBytes)
        if s.name.isEmpty { s.name = "Userscript" }
        s.namespace = cleanLine(s.namespace, maxBytes: maxNamespaceBytes)
        s.version = cleanLine(s.version, maxBytes: maxVersionBytes)
        if s.version.isEmpty { s.version = "1.0" }
        s.summary = cleanLine(s.summary, maxBytes: maxSummaryBytes)
        s.matches = Array(s.matches.filter { isValidPattern($0) }.prefix(maxPatterns))
        s.excludes = Array(s.excludes.filter { isValidPattern($0) }.prefix(maxPatterns))
        s.runAt = s.runAt == "document-start" ? "document-start" : "document-end"
        var seenConnect = Set<String>()
        s.connectDomains = s.connectDomains.compactMap { normalizedConnect($0) }
            .filter { seenConnect.insert($0).inserted }
        if s.connectDomains.count > maxConnectDomains {
            s.connectDomains = Array(s.connectDomains.prefix(maxConnectDomains))
        }
        s.isBuiltIn = false
        if s.matches.isEmpty || s.code.isEmpty { s.enabled = false }
        if s.code.utf8.count > maxCodeBytes {
            s.enabled = false
            if externalRestore { s.code = cap(s.code, maxCodeBytes) }
        }
        if externalRestore { s.enabled = false }
        return s
    }

    /// Boot/restore: 5 builtin dibangun ulang kanonik (hanya enabled dari
    /// disk), user script disanitasi + dedupe id + cap 24 total.
    static func sanitizedScripts(_ raw: [BrowserUserscript],
                                 externalRestore: Bool) -> [BrowserUserscript] {
        let diskEnabled = Dictionary(
            raw.filter { builtinIDs.contains($0.id) }.map { ($0.id, $0.enabled) },
            uniquingKeysWith: { first, _ in first })
        var out = BrowserUserscript.builtInCatalog.map { builtin -> BrowserUserscript in
            var b = builtin
            if let enabled = diskEnabled[b.id] { b.enabled = enabled }
            return b
        }
        var seenIDs = builtinIDs
        var seenNames = Set(out.map { $0.name.lowercased() })
        for rawScript in raw where !builtinIDs.contains(rawScript.id) {
            var s = sanitizedUserScript(rawScript, externalRestore: externalRestore)
            // Ronde 29 B2: bentrok id pasca-sanitasi -> -2/-3, bukan drop.
            s.id = disambiguatedID(s.id, taken: seenIDs)
            seenIDs.insert(s.id)
            if seenNames.contains(s.name.lowercased()) {
                s.name = PersonaAndCatalogPolicy.disambiguated(
                    s.name, taken: seenNames, maxBytes: maxNameBytes)
            }
            seenNames.insert(s.name.lowercased())
            out.append(s)
            if out.count >= maxScripts { break }
        }
        return out
    }

    // MARK: - GM storage

    /// Sanitasi GM storage boot/restore: hanya scriptId terdaftar, cap
    /// key/value/per-script/global. Urutan deterministik (sorted keys).
    static func sanitizedGMStorage(_ raw: [String: [String: String]],
                                   validScriptIDs: Set<String>) -> [String: [String: String]] {
        var out: [String: [String: String]] = [:]
        var globalBytes = 0
        for scriptID in raw.keys.sorted() where validScriptIDs.contains(scriptID) {
            var sub: [String: String] = [:]
            var scriptBytes = 0
            for key in (raw[scriptID] ?? [:]).keys.sorted() {
                let value = raw[scriptID]?[key] ?? ""
                guard (1...maxGMKeyBytes).contains(key.utf8.count),
                      value.utf8.count <= maxGMValueBytes,
                      sub.count < maxGMKeysPerScript,
                      scriptBytes + key.utf8.count + value.utf8.count <= maxGMBytesPerScript,
                      globalBytes + key.utf8.count + value.utf8.count <= maxGMBytesGlobal
                else { continue }
                sub[key] = value
                scriptBytes += key.utf8.count + value.utf8.count
                globalBytes += key.utf8.count + value.utf8.count
            }
            if !sub.isEmpty { out[scriptID] = sub }
        }
        return out
    }

    /// JSON aman untuk disisipkan ke JS (escape U+2028/U+2029).
    /// RONDE103_JSJSON_FC_FIX: lewat SafeJSON103 (fragment aman).
    static func jsJSON(_ value: Any) -> String {
        guard let data = try? SafeJSON103.data(withJSONObject: value),
              let s = String(data: data, encoding: .utf8)
        else { return "null" }
        return s.replacingOccurrences(of: "\u{2028}", with: "\\u2028")
            .replacingOccurrences(of: "\u{2029}", with: "\\u2029")
    }
}
