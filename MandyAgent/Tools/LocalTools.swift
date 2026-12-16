import Foundation
import UIKit
import UserNotifications
import CoreLocation
import Contacts
import EventKit

struct ToolSpec: Identifiable {
    var id: String { name }
    let name: String
    let label: String
    let description: String
    let parametersJSON: String   // JSON Schema
    let isMutating: Bool         // butuh konfirmasi user (bisa dimatikan di Settings)
}

struct ToolContext {
    var outputLimit: Int = 16000
    var timeoutSeconds: Double = 20
    var connectors: [ConnectorProfile] = []
    var searchEngine: String = "duckduckgo"
    var searchEndpoint: String = ""
    var blockPrivateHosts: Bool = true
    var maxFetchKB: Int = 512
    var webUserAgent: String = ""
    /// (action: "save"|"list"|"delete", text) -> hasil
    var memoryHandler: @MainActor (String, String) -> String = { _, _ in "Memori tidak tersedia." }
}

enum LocalTools {
    static let all: [ToolSpec] = [
        ToolSpec(name: "get_datetime", label: "Tanggal & waktu",
                 description: "Tanggal, jam, dan zona waktu perangkat saat ini.",
                 parametersJSON: #"{"type":"object","properties":{}}"#, isMutating: false),
        ToolSpec(name: "calculator", label: "Kalkulator",
                 description: "Hitung ekspresi matematika. Mendukung + - * / % ^ kurung, sqrt, sin, cos, tan, log, ln, abs, pi, e.",
                 parametersJSON: #"{"type":"object","properties":{"expression":{"type":"string"}},"required":["expression"]}"#, isMutating: false),
        ToolSpec(name: "web_fetch", label: "Ambil halaman web",
                 description: "Ambil isi URL https dan kembalikan sebagai teks bersih (tanpa HTML).",
                 parametersJSON: #"{"type":"object","properties":{"url":{"type":"string"}},"required":["url"]}"#, isMutating: false),
        ToolSpec(name: "http_request", label: "HTTP request bebas",
                 description: "Request HTTP/HTTPS bebas: method, url, headers (objek), body (string). Untuk API apa pun.",
                 parametersJSON: #"{"type":"object","properties":{"method":{"type":"string"},"url":{"type":"string"},"headers":{"type":"object"},"body":{"type":"string"}},"required":["url"]}"#, isMutating: true),
        ToolSpec(name: "memory", label: "Memori jangka panjang",
                 description: "Simpan/lihat/hapus fakta jangka panjang tentang user. action: save|list|delete. Untuk delete, text adalah potongan teks memori yang dihapus.",
                 parametersJSON: #"{"type":"object","properties":{"action":{"type":"string"},"text":{"type":"string"}},"required":["action"]}"#, isMutating: true),
        ToolSpec(name: "file_list", label: "Lihat file workspace",
                 description: "Daftar file di workspace agent (Documents/MandyAgent/AgentWorkspace).",
                 parametersJSON: #"{"type":"object","properties":{"path":{"type":"string"}}}"#, isMutating: false),
        ToolSpec(name: "file_read", label: "Baca file workspace",
                 description: "Baca file teks di workspace agent. path relatif dari workspace.",
                 parametersJSON: #"{"type":"object","properties":{"path":{"type":"string"}},"required":["path"]}"#, isMutating: false),
        ToolSpec(name: "file_write", label: "Tulis file workspace",
                 description: "Tulis/timpa file teks di workspace agent. path relatif dari workspace.",
                 parametersJSON: #"{"type":"object","properties":{"path":{"type":"string"},"content":{"type":"string"}},"required":["path","content"]}"#, isMutating: true),
        ToolSpec(name: "clipboard_read", label: "Baca clipboard",
                 description: "Baca teks dari clipboard iPhone saat ini.",
                 parametersJSON: #"{"type":"object","properties":{}}"#, isMutating: false),
        ToolSpec(name: "clipboard_write", label: "Tulis clipboard",
                 description: "Salin teks ke clipboard iPhone.",
                 parametersJSON: #"{"type":"object","properties":{"text":{"type":"string"}},"required":["text"]}"#, isMutating: true),
        ToolSpec(name: "open_url", label: "Buka URL / aplikasi",
                 description: "Buka URL atau URL scheme aplikasi lain di iPhone (mis. https://..., whatsapp://, shortcuts://).",
                 parametersJSON: #"{"type":"object","properties":{"url":{"type":"string"}},"required":["url"]}"#, isMutating: true),
        ToolSpec(name: "notify", label: "Notifikasi lokal",
                 description: "Jadwalkan notifikasi lokal. delay_seconds 0 = sekarang.",
                 parametersJSON: #"{"type":"object","properties":{"title":{"type":"string"},"body":{"type":"string"},"delay_seconds":{"type":"number"}},"required":["title"]}"#, isMutating: true),
        ToolSpec(name: "device_info", label: "Info perangkat",
                 description: "Model iPhone, versi iOS, baterai, sisa storage.",
                 parametersJSON: #"{"type":"object","properties":{}}"#, isMutating: false),
        ToolSpec(name: "connector_request", label: "Panggil konektor",
                 description: "Panggil konektor yang sudah diatur user (GitHub, Telegram, Discord, Notion, API custom). connector = nama konektor, path relatif, method, body JSON string.",
                 parametersJSON: #"{"type":"object","properties":{"connector":{"type":"string"},"method":{"type":"string"},"path":{"type":"string"},"body":{"type":"string"}},"required":["connector","path"]}"#, isMutating: true),
        ToolSpec(name: "mcp_call", label: "Panggil MCP server",
                 description: "JSON-RPC ke konektor MCP: method tools/list atau tools/call dengan params objek JSON.",
                 parametersJSON: #"{"type":"object","properties":{"connector":{"type":"string"},"method":{"type":"string"},"params":{"type":"object"}},"required":["connector","method"]}"#, isMutating: true),
        ToolSpec(name: "web_search", label: "Cari di web",
                 description: "Cari di web lewat endpoint search atau mesin pencari yang diatur user.",
                 parametersJSON: #"{"type":"object","properties":{"query":{"type":"string"}},"required":["query"]}"#, isMutating: false),
        ToolSpec(name: "browser_open", label: "Buka browser dalam aplikasi",
                 description: "Buka URL di browser bawaan aplikasi agar user bisa melihatnya.",
                 parametersJSON: #"{"type":"object","properties":{"url":{"type":"string"}},"required":["url"]}"#, isMutating: true),
        ToolSpec(name: "location_current", label: "Lokasi saat ini",
                 description: "Koordinat GPS iPhone saat ini (butuh izin lokasi).",
                 parametersJSON: #"{"type":"object","properties":{}}"#, isMutating: false),
        ToolSpec(name: "contacts_search", label: "Cari kontak",
                 description: "Cari kontak iPhone berdasarkan nama (butuh izin kontak).",
                 parametersJSON: #"{"type":"object","properties":{"query":{"type":"string"}},"required":["query"]}"#, isMutating: false),
        ToolSpec(name: "calendar_events", label: "Lihat kalender",
                 description: "Acara kalender N hari ke depan (butuh izin kalender).",
                 parametersJSON: #"{"type":"object","properties":{"days":{"type":"number"}}}"#, isMutating: false),
        ToolSpec(name: "calendar_create", label: "Buat acara kalender",
                 description: "Buat acara. start_iso format ISO8601 (mis. 2026-12-18T09:00:00+07:00 atau 2026-12-18T09:00), duration_minutes bawaan 60.",
                 parametersJSON: #"{"type":"object","properties":{"title":{"type":"string"},"start_iso":{"type":"string"},"duration_minutes":{"type":"number"},"notes":{"type":"string"}},"required":["title","start_iso"]}"#, isMutating: true),
        ToolSpec(name: "reminder_create", label: "Buat pengingat",
                 description: "Buat reminder iOS. due_iso opsional format ISO8601.",
                 parametersJSON: #"{"type":"object","properties":{"title":{"type":"string"},"due_iso":{"type":"string"}},"required":["title"]}"#, isMutating: true),
    ]

    static func spec(_ name: String) -> ToolSpec? { all.first { $0.name == name } }

    /// Validasi argumentsJSON harus berupa JSON object sah sebelum eksekusi tool.
    static func parseArguments(_ argumentsJSON: String) -> Result<[String: Any], Error> {
        let trimmed = argumentsJSON.trimmingCharacters(in: .whitespacesAndNewlines)
        let raw = trimmed.isEmpty ? "{}" : trimmed
        do {
            guard let parsed = try JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any] else {
                let err = NSError(domain: "tool", code: 10,
                                  userInfo: [NSLocalizedDescriptionKey: "Argumen tool harus berupa JSON object valid."])
                return .failure(err)
            }
            return .success(parsed)
        } catch {
            return .failure(error)
        }
    }

    static func execute(name: String, argumentsJSON: String, context: ToolContext) async -> (String, Bool) {
        let args: [String: Any]
        switch parseArguments(argumentsJSON) {
        case .success(let parsed):
            args = parsed
        case .failure(let err):
            return ("Error: argumentsJSON tidak valid (\(err.localizedDescription)). Perbaiki format JSON argumen tool.", true)
        }
        func str(_ k: String) -> String { args[k] as? String ?? "" }
        do {
            let result: String
            switch name {
            case "get_datetime":
                let f = DateFormatter()
                f.locale = Locale(identifier: "id_ID")
                f.dateFormat = "EEEE, d MMMM yyyy HH:mm:ss"
                result = "\(f.string(from: Date())) (\(TimeZone.current.identifier), UTC\(TimeZone.current.secondsFromGMT() / 3600 >= 0 ? "+" : "")\(TimeZone.current.secondsFromGMT() / 3600))"
            case "calculator":
                result = try Calculator.evaluate(str("expression"))
            case "web_fetch":
                result = try await webFetch(urlString: str("url"), context: context)
            case "http_request":
                result = try await httpRequest(args: args, context: context)
            case "memory":
                result = await context.memoryHandler(str("action"), str("text"))
            case "file_list":
                result = try fileList(path: str("path"))
            case "file_read":
                result = try fileRead(path: str("path"))
            case "file_write":
                result = try fileWrite(path: str("path"), content: str("content"))
            case "clipboard_read":
                result = await MainActor.run { UIPasteboard.general.string ?? "(clipboard kosong / bukan teks)" }
            case "clipboard_write":
                let text = str("text")
                await MainActor.run { UIPasteboard.general.string = text }
                result = "Tersalin ke clipboard (\(text.count) karakter)."
            case "open_url":
                guard let url = URL(string: str("url")), url.scheme != nil else { return ("URL tidak valid.", true) }
                let ok = await UIApplication.shared.open(url)
                if !ok { return ("Tidak dapat membuka URL: \(url.absoluteString)", true) }
                result = "Membuka \(url.absoluteString)"
            case "notify":
                result = try await notify(title: str("title"), body: str("body"),
                                           delay: (args["delay_seconds"] as? NSNumber)?.doubleValue ?? 0)
            case "device_info":
                result = await MainActor.run { deviceInfo() }
            case "connector_request":
                result = try await connectorRequest(args: args, context: context)
            case "mcp_call":
                result = try await mcpCall(args: args, context: context)
            case "web_search":
                result = try await webSearch(query: str("query"), context: context)
            case "browser_open":
                let urlString = str("url")
                guard URL(string: urlString) != nil else { return ("URL tidak valid.", true) }
                await MainActor.run {
                    NotificationCenter.default.post(name: .mandyOpenBrowser, object: urlString)
                }
                result = "Membuka \(urlString) di browser dalam aplikasi."
            case "location_current":
                result = try await currentLocation()
            case "contacts_search":
                result = try await searchContacts(query: str("query"))
            case "calendar_events":
                result = try await calendarEvents(days: Int((args["days"] as? NSNumber)?.doubleValue ?? 7))
            case "calendar_create":
                result = try await createCalendarEvent(args: args)
            case "reminder_create":
                result = try await createReminder(args: args)
            default:
                return ("Tool tidak dikenal: \(name)", true)
            }
            return (String(result.prefix(context.outputLimit)), false)
        } catch {
            return ("Error: \(error.localizedDescription)", true)
        }
    }

    // MARK: - Web & jaringan

    static func isPrivateHost(_ rawHost: String) -> Bool {
        let h = rawHost.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[] "))
        if h.isEmpty || h == "localhost" || h.hasSuffix(".local") || h.hasSuffix(".internal") || h == "0.0.0.0" {
            return true
        }
        // IPv6 loopback, unspecified, link-local (fe80::/10), unique local (fc00::/7), IPv4-mapped
        if h == "::1" || h == "::" || h == "0:0:0:0:0:0:0:1" || h == "0:0:0:0:0:0:0:0" {
            return true
        }
        if h.hasPrefix("::ffff:") {
            return isPrivateHost(String(h.dropFirst(7)))
        }
        if h.contains(":") {
            if h.hasPrefix("fe8") || h.hasPrefix("fe9") || h.hasPrefix("fea") || h.hasPrefix("feb") {
                return true
            }
            if h.hasPrefix("fc") || h.hasPrefix("fd") {
                return true
            }
        }
        // IPv4
        let parts = h.split(separator: ".").compactMap { Int($0) }
        guard parts.count == 4 else { return false }
        if parts[0] == 0 || parts[0] == 127 || parts[0] == 10 { return true }
        if parts[0] == 192 && parts[1] == 168 { return true }
        if parts[0] == 172 && (16...31).contains(parts[1]) { return true }
        if parts[0] == 169 && parts[1] == 254 { return true }
        if parts[0] == 100 && (64...127).contains(parts[1]) { return true }
        return false
    }

    static func effectiveUserAgent(_ custom: String) -> String {
        let trimmed = custom.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty
            ? "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15"
            : trimmed
    }

    static func fetchLimited(req: URLRequest, maxKB: Int) async throws -> (Data, Int) {
        let limitBytes = max(maxKB, 16) * 1024
        let (bytes, response) = try await URLSession.shared.bytes(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        var buffer = Data()
        buffer.reserveCapacity(min(limitBytes, 65_536))
        for try await b in bytes {
            buffer.append(b)
            if buffer.count >= limitBytes { break }
        }
        return (buffer, status)
    }

    static func webFetch(urlString: String, context: ToolContext) async throws -> String {
        guard let url = URL(string: urlString), url.scheme?.lowercased() == "https", let host = url.host else {
            throw NSError(domain: "tool", code: 1, userInfo: [NSLocalizedDescriptionKey: "web_fetch hanya menerima URL https yang valid."])
        }
        if context.blockPrivateHosts && isPrivateHost(host) {
            throw NSError(domain: "tool", code: 2, userInfo: [NSLocalizedDescriptionKey: "Host lokal/private (\(host)) ditolak karena blokir host private aktif."])
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = context.timeoutSeconds
        req.setValue(effectiveUserAgent(context.webUserAgent), forHTTPHeaderField: "User-Agent")
        let (data, status) = try await fetchLimited(req: req, maxKB: context.maxFetchKB)
        var text = String(decoding: data, as: UTF8.self)
        if text.contains("<html") || text.contains("<HTML") || text.contains("<body") {
            text = stripHTML(text)
        }
        return "HTTP \(status) \(url.absoluteString)\n\n\(text)"
    }

    private static func stripHTML(_ html: String) -> String {
        var s = html
        for tag in ["script", "style", "noscript", "svg", "head"] {
            s = s.replacingOccurrences(of: "(?is)<\(tag)[^>]*>.*?</\(tag)>", with: " ", options: .regularExpression)
        }
        s = s.replacingOccurrences(of: "(?i)<br\\s*/?>", with: "\n", options: .regularExpression)
        s = s.replacingOccurrences(of: "(?i)</(p|div|li|h[1-6]|tr)>", with: "\n", options: .regularExpression)
        s = s.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
        let entities = ["&amp;": "&", "&lt;": "<", "&gt;": ">", "&quot;": "\"", "&#39;": "'", "&nbsp;": " "]
        for (k, v) in entities { s = s.replacingOccurrences(of: k, with: v) }
        s = s.replacingOccurrences(of: "[ \\t]+", with: " ", options: .regularExpression)
        s = s.replacingOccurrences(of: "\\n\\s*\\n\\s*\\n+", with: "\n\n", options: .regularExpression)
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func httpRequest(args: [String: Any], context: ToolContext) async throws -> String {
        guard let url = URL(string: args["url"] as? String ?? ""),
              let scheme = url.scheme?.lowercased(), (scheme == "http" || scheme == "https"),
              let host = url.host else {
            throw NSError(domain: "tool", code: 3, userInfo: [NSLocalizedDescriptionKey: "URL http/https tidak valid."])
        }
        if context.blockPrivateHosts && isPrivateHost(host) {
            throw NSError(domain: "tool", code: 2, userInfo: [NSLocalizedDescriptionKey: "Host lokal/private (\(host)) diblokir. Matikan 'Blokir host lokal/private' di Pengaturan > Browser & web bila ingin mengakses jaringan lokal."])
        }
        var req = URLRequest(url: url)
        req.httpMethod = (args["method"] as? String ?? "GET").uppercased()
        req.timeoutInterval = context.timeoutSeconds
        req.setValue(effectiveUserAgent(context.webUserAgent), forHTTPHeaderField: "User-Agent")
        if let headers = args["headers"] as? [String: Any] {
            for (k, v) in headers { req.setValue("\(v)", forHTTPHeaderField: k) }
        }
        if let body = args["body"] as? String, !body.isEmpty {
            req.httpBody = Data(body.utf8)
            if req.value(forHTTPHeaderField: "Content-Type") == nil {
                req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            }
        }
        let (data, status) = try await fetchLimited(req: req, maxKB: context.maxFetchKB)
        return "HTTP \(status)\n\n\(String(decoding: data, as: UTF8.self))"
    }

    // MARK: - Files (sandbox workspace saja)

    private static func safeURL(path: String) throws -> URL {
        let root = PersistenceStore.agentWorkspace.standardizedFileURL
        let target = root.appendingPathComponent(path).standardizedFileURL
        guard target.path == root.path || target.path.hasPrefix(root.path + "/") else {
            throw NSError(domain: "tool", code: 4, userInfo: [NSLocalizedDescriptionKey: "Path keluar dari workspace agent, ditolak."])
        }
        return target
    }

    private static func fileList(path: String) throws -> String {
        let dir = try safeURL(path: path)
        let items = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey, .isDirectoryKey])
        if items.isEmpty { return "(workspace kosong)" }
        return items.map { url in
            let vals = try? url.resourceValues(forKeys: [.fileSizeKey, .isDirectoryKey])
            let isDir = vals?.isDirectory ?? false
            return isDir ? "📁 \(url.lastPathComponent)/" : "📄 \(url.lastPathComponent) (\(vals?.fileSize ?? 0) byte)"
        }.sorted().joined(separator: "\n")
    }

    private static func fileRead(path: String) throws -> String {
        let url = try safeURL(path: path)
        return try String(contentsOf: url, encoding: .utf8)
    }

    private static func fileWrite(path: String, content: String) throws -> String {
        let url = try safeURL(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try content.write(to: url, atomically: true, encoding: .utf8)
        return "Tertulis: \(path) (\(content.count) karakter). File bisa dibuka di aplikasi Files > MandyAgent > AgentWorkspace."
    }

    // MARK: - Misc

    private static func notify(title: String, body: String, delay: Double) async throws -> String {
        let center = UNUserNotificationCenter.current()
        let granted = try await center.requestAuthorization(options: [.alert, .sound, .badge])
        guard granted else { return "Izin notifikasi ditolak user." }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: max(delay, 1), repeats: false)
        let req = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: trigger)
        try await center.add(req)
        return "Notifikasi dijadwalkan \(Int(max(delay, 1))) detik lagi."
    }

    @MainActor private static func deviceInfo() -> String {
        let device = UIDevice.current
        device.isBatteryMonitoringEnabled = true
        let battery = device.batteryLevel >= 0 ? "\(Int(device.batteryLevel * 100))%" : "tidak diketahui"
        var free = "tidak diketahui"
        if let vals = try? URL(fileURLWithPath: NSHomeDirectory()).resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
           let cap = vals.volumeAvailableCapacityForImportantUsage {
            free = String(format: "%.1f GB", Double(cap) / 1_000_000_000)
        }
        return """
        Perangkat: \(device.model) (\(device.name))
        iOS: \(device.systemVersion)
        Baterai: \(battery)
        Storage bebas: \(free)
        """
    }
}

// MARK: - Kalkulator aman (recursive descent, tanpa NSExpression)

enum Calculator {
    static func evaluate(_ expression: String) throws -> String {
        var parser = Parser(text: expression.lowercased().replacingOccurrences(of: ",", with: "."))
        let value = try parser.parseExpression()
        parser.skipSpaces()
        guard parser.atEnd else {
            throw NSError(domain: "calc", code: 1, userInfo: [NSLocalizedDescriptionKey: "Ekspresi tidak valid di posisi \(parser.pos)."])
        }
        if value == value.rounded() && abs(value) < 1e15 {
            return "\(expression) = \(Int64(value))"
        }
        return "\(expression) = \(value)"
    }

    private struct Parser {
        let chars: [Character]
        var pos = 0
        init(text: String) { chars = Array(text) }
        var atEnd: Bool { pos >= chars.count }
        mutating func skipSpaces() { while !atEnd && chars[pos] == " " { pos += 1 } }
        mutating func peek() -> Character? { skipSpaces(); return atEnd ? nil : chars[pos] }

        mutating func parseExpression() throws -> Double {
            var value = try parseTerm()
            while let c = peek(), c == "+" || c == "-" {
                pos += 1
                let rhs = try parseTerm()
                value = c == "+" ? value + rhs : value - rhs
            }
            return value
        }
        mutating func parseTerm() throws -> Double {
            var value = try parsePower()
            while let c = peek(), c == "*" || c == "/" || c == "%" {
                pos += 1
                let rhs = try parsePower()
                if c == "*" { value *= rhs }
                else if c == "/" { value /= rhs }
                else { value = value.truncatingRemainder(dividingBy: rhs) }
            }
            return value
        }
        mutating func parsePower() throws -> Double {
            let base = try parseUnary()
            if peek() == "^" {
                pos += 1
                return pow(base, try parsePower())
            }
            return base
        }
        mutating func parseUnary() throws -> Double {
            if peek() == "-" { pos += 1; return -(try parseUnary()) }
            if peek() == "+" { pos += 1; return try parseUnary() }
            return try parseAtom()
        }
        mutating func parseAtom() throws -> Double {
            guard let c = peek() else {
                throw NSError(domain: "calc", code: 2, userInfo: [NSLocalizedDescriptionKey: "Ekspresi terpotong."])
            }
            if c == "(" {
                pos += 1
                let v = try parseExpression()
                guard peek() == ")" else {
                    throw NSError(domain: "calc", code: 3, userInfo: [NSLocalizedDescriptionKey: "Kurung tutup hilang."])
                }
                pos += 1
                return v
            }
            if c.isNumber || c == "." {
                var num = ""
                while !atEnd && (chars[pos].isNumber || chars[pos] == ".") { num.append(chars[pos]); pos += 1 }
                guard let v = Double(num) else {
                    throw NSError(domain: "calc", code: 4, userInfo: [NSLocalizedDescriptionKey: "Angka tidak valid: \(num)"])
                }
                return v
            }
            if c.isLetter {
                var name = ""
                while !atEnd && chars[pos].isLetter { name.append(chars[pos]); pos += 1 }
                if name == "pi" { return Double.pi }
                if name == "e" { return M_E }
                guard peek() == "(" else {
                    throw NSError(domain: "calc", code: 5, userInfo: [NSLocalizedDescriptionKey: "Fungsi \(name) butuh kurung."])
                }
                pos += 1
                let arg = try parseExpression()
                guard peek() == ")" else {
                    throw NSError(domain: "calc", code: 6, userInfo: [NSLocalizedDescriptionKey: "Kurung tutup hilang."])
                }
                pos += 1
                switch name {
                case "sqrt": return sqrt(arg)
                case "sin": return sin(arg)
                case "cos": return cos(arg)
                case "tan": return tan(arg)
                case "log": return log10(arg)
                case "ln": return log(arg)
                case "abs": return abs(arg)
                case "exp": return exp(arg)
                case "floor": return floor(arg)
                case "ceil": return ceil(arg)
                case "round": return arg.rounded()
                default:
                    throw NSError(domain: "calc", code: 7, userInfo: [NSLocalizedDescriptionKey: "Fungsi tidak dikenal: \(name)"])
                }
            }
            throw NSError(domain: "calc", code: 8, userInfo: [NSLocalizedDescriptionKey: "Karakter tidak valid: \(c)"])
        }
    }
}
