import Foundation

/// Ronde 23: export/import konektor tanpa secret (skema bays.connectors.v1).
extension ConnectorSecurityPolicy {
    // MARK: - Export / import tanpa secret
    struct ExportItem: Codable {
        var name: String
        var kind: String
        var baseURL: String
        var baseURLRedacted: Bool
        var auth: String
        var authHeaderName: String
        var headers: [String: String]
        var defaultTarget: String
        var notes: String
    }
    struct ExportBundle: Codable {
        var schema: String
        var version: Int
        var connectors: [ExportItem]
    }

    static func redactExportText(_ raw: String) -> String {
        var out = PhysicalAndSecurityGovernor.redact(raw)
        let patterns = [
            #"(?i)(bearer\s+)[A-Za-z0-9._\-+/=]{8,}"#,
            #"(?i)([?&](?:api_key|token|key)=)[^&\s]+"#,
            #"ghp_[A-Za-z0-9]{8,}"#, #"xox[baprs]-[A-Za-z0-9\-]{8,}"#,
            #"AIza[0-9A-Za-z_\-]{10,}"#,
        ]
        for pattern in patterns {
            out = out.replacingOccurrences(
                of: pattern, with: "$1[REDACTED]", options: .regularExpression)
        }
        return capUTF8(out, ConnectorLimits.maxNotesBytes)
    }

    static func exportConnectorsJSON(_ connectors: [ConnectorProfile]) throws -> Data {
        let items = connectors.prefix(ConnectorLimits.maxConnectors).map { p -> ExportItem in
            var headers = (try? parseHeadersJSON(
                p.headersJSON, authHeaderName: p.authHeaderName,
                rejectReserved: false)) ?? [:]
            headers = headers.filter {
                // RONDE54_EXPORT_HEADER_NAMES: nama header mengandung
                // komponen auth/token/secret/key/session/credential/
                // private/password/cookie tidak ikut ekspor "Tanpa
                // Token" walau nilainya generik tak berpola.
                let parts54 = $0.key.lowercased()
                    .split(whereSeparator: { $0 == "-" || $0 == "_" })
                    .map(String.init)
                let sensitive54: Set<String> = ["auth", "token", "secret",
                    "key", "session", "credential", "credentials",
                    "private", "password", "cookie"]
                return !reservedHeaders.contains($0.key.lowercased())
                    && $0.key.lowercased() != p.authHeaderName.lowercased()
                    && Set(parts54).isDisjoint(with: sensitive54)
                    && !PhysicalAndSecurityGovernor.containsRawSecret($0.value)
            }
            let comps = URLComponents(string: p.baseURL)
            let redactURL = p.kind == .webhook || hasCredentialPath(p.baseURL)
                || comps?.user != nil || comps?.password != nil
                || PhysicalAndSecurityGovernor.containsRawSecret(p.baseURL)
            return ExportItem(
                name: capUTF8(p.name, ConnectorLimits.maxNameBytes),
                kind: p.kind.rawValue,
                baseURL: redactURL ? "" : p.baseURL,
                baseURLRedacted: redactURL,
                auth: p.auth.rawValue,
                authHeaderName: validHeaderName(p.authHeaderName)
                    ? p.authHeaderName : "X-API-Key",
                headers: headers,
                defaultTarget: redactExportText(p.defaultTarget),
                notes: redactExportText(p.notes))
        }
        let bundle = ExportBundle(schema: "bays.connectors.v1", version: 1,
                                  connectors: items)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(bundle)
    }

    private static func containsForbiddenKey(_ value: Any) -> Bool {
        if let dict = value as? [String: Any] {
            for (key, nested) in dict {
                if forbiddenImportKeys.contains(key.lowercased()) { return true }
                if containsForbiddenKey(nested) { return true }
            }
        } else if let array = value as? [Any] {
            return array.contains(where: containsForbiddenKey)
        }
        return false
    }

    /// RONDE53_IMPORT_SENTINEL_REJECT: placeholder secret dari file
    /// impor tidak boleh tertanam ke host mana pun; placeholder sah
    /// hanya yang diketik user sendiri di editor.
    private static func containsSentinelPlaceholder(_ value: Any) -> Bool {
        if let text = value as? String {
            let lower = text.lowercased()
            return lower.contains("{{secret:") || lower.contains("{{surrogate:")
        }
        if let dict = value as? [String: Any] {
            return dict.values.contains(where: containsSentinelPlaceholder)
        }
        if let array = value as? [Any] {
            return array.contains(where: containsSentinelPlaceholder)
        }
        return false
    }

    static func importConnectorsJSON(_ data: Data,
                                     existing: [ConnectorProfile]) throws
        -> [ConnectorProfile] {
        guard data.count <= ConnectorLimits.maxImportFileBytes else {
            throw error("CONNECTOR_IMPORT_TOO_LARGE")
        }
        guard let root = try? CappedJSON.parseObject(
                  with: data, maxDepth: ConnectorLimits.maxImportJSONDepth)
                  as? [String: Any],
              root["schema"] as? String == "bays.connectors.v1",
              (root["version"] as? NSNumber)?.intValue == 1,
              let items = root["connectors"] as? [[String: Any]],
              (1...ConnectorLimits.maxImportItems).contains(items.count)
        else { throw error("CONNECTOR_IMPORT_INVALID") }
        guard existing.count + items.count <= ConnectorLimits.maxConnectors else {
            throw error("CONNECTOR_LIMIT_EXCEEDED")
        }
        var taken = Set(existing.map { $0.name.lowercased() })
        var out: [ConnectorProfile] = []
        for item in items {
            if containsForbiddenKey(item) || containsSentinelPlaceholder(item) {
                throw error("CONNECTOR_IMPORT_SECRET_REJECTED")
            }
            guard let rawName = item["name"] as? String,
                  validName(rawName) != nil,
                  let kind = ConnectorKind(rawValue: item["kind"] as? String ?? ""),
                  let auth = ConnectorAuth(rawValue: item["auth"] as? String ?? "")
            else { throw error("CONNECTOR_IMPORT_INVALID") }
            let baseURL = (item["baseURL"] as? String ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !baseURL.isEmpty {
                if hasCredentialPath(baseURL) {
                    throw error("CONNECTOR_IMPORT_SECRET_REJECTED", "path token")
                }
                try validateBaseURL(baseURL, requireValue: true)
            }
            let authHeaderName = item["authHeaderName"] as? String ?? "X-API-Key"
            guard validHeaderName(authHeaderName),
                  !forbiddenAuthHeaderNames.contains(authHeaderName.lowercased())
            else { throw error("CONNECTOR_HEADER_NAME_INVALID", authHeaderName) }
            var headers: [String: String] = [:]
            if let rawHeaders = item["headers"] {
                guard let dict = rawHeaders as? [String: Any],
                      dict.count <= ConnectorLimits.maxHeaderPairs else {
                    throw error("CONNECTOR_HEADERS_JSON_INVALID")
                }
                for (key, value) in dict {
                    guard validHeaderName(key) else {
                        throw error("CONNECTOR_HEADER_NAME_INVALID", key)
                    }
                    guard let text = value as? String,
                          text.utf8.count <= ConnectorLimits.maxHeaderValueBytes,
                          !hasControl(text) else {
                        throw error("CONNECTOR_HEADERS_JSON_INVALID", key)
                    }
                    if reservedHeaders.contains(key.lowercased())
                        || key.lowercased() == authHeaderName.lowercased() {
                        throw error("CONNECTOR_RESERVED_HEADER_BLOCKED", key)
                    }
                    headers[key] = text
                }
            }
            let defaultTarget = item["defaultTarget"] as? String ?? ""
            guard defaultTarget.utf8.count <= ConnectorLimits.maxDefaultTargetBytes,
                  !hasControl(defaultTarget) else {
                throw error("CONNECTOR_IMPORT_INVALID", "defaultTarget")
            }
            let name = disambiguatedName(rawName, taken: taken)
            taken.insert(name.lowercased())
            // State dari file diabaikan: id baru, nonaktif, tanpa preset,
            // tanpa discoveredTools, tidak diekspos ke agent.
            out.append(ConnectorProfile(
                id: UUID(), name: name, kind: kind, baseURL: baseURL,
                auth: auth, authHeaderName: authHeaderName,
                headersJSON: headersJSONString(headers), enabled: false,
                notes: capUTF8(item["notes"] as? String ?? "",
                               ConnectorLimits.maxNotesBytes),
                servicePreset: "custom", defaultTarget: defaultTarget,
                discoveredTools: [], exposeMCPToolsToAgent: false))
        }
        return out
    }
}
