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
            for (k, v) in headers { req.setValue("\(v)", forHTTPHeaderField: k) }
        }
        for (k, v) in extraHeaders {
            req.setValue(v, forHTTPHeaderField: k)
        }
        if let body = args["body"] as? String, !body.isEmpty {
            req.httpBody = Data(body.utf8)
        }
        let (data, status) = try await fetchLimited(req: req, maxKB: context.maxFetchKB)
        return "[\(connector.name)] HTTP \(status)\n\n\(String(decoding: data, as: UTF8.self))"
    }

    static func mcpCall(args: [String: Any], context: ToolContext) async throws -> String {
        let method = args["method"] as? String ?? "tools/list"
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

        let rpcObject: [String: Any] = [
            "jsonrpc": "2.0",
            "id": 1,
            "method": method,
            "params": paramsObj,
        ]
        let bodyData = try JSONSerialization.data(withJSONObject: rpcObject)
        let bodyString = String(decoding: bodyData, as: UTF8.self)
        var forwarded = args
        forwarded["method"] = "POST"
        forwarded["path"] = ""
        forwarded["body"] = bodyString
        return try await connectorRequest(
            args: forwarded,
            context: context,
            extraHeaders: ["Accept": "application/json, text/event-stream"])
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
            if !key.isEmpty { req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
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
