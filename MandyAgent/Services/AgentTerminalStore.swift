import Foundation
import Observation

/// Stream terminal khusus aktivitas AI agent.
///
/// Tab Terminal bukan lagi sekadar mini-shell manual: setiap run agent,
/// sub-agen, perintah tool, output, dan perubahan status yang melewati
/// AppStore dicatat di sini secara realtime. Teks disimpan dengan kode
/// ANSI agar TerminalView dapat mewarnainya seperti terminal sungguhan,
/// sedangkan `plainText` dipakai untuk salin-tempel.
///
/// Keamanan tampilan:
/// - argumen tool diringkas, bukan JSON mentah;
/// - kunci yang berbau kredensial selalu diredaksi;
/// - output JSON diringkas menjadi status/ringkasan manusiawi;
/// - seluruh teks melewati redaksi diagnostik + sentinel lokal;
/// - output panjang dipangkas agar stream tidak membebani UI.
@Observable
@MainActor
final class AgentTerminalStore {
    struct Event: Identifiable, Equatable {
        enum Kind: String, Equatable {
            case agent
            case subagent
            case command
            case output
            case status
            case success
            case failure
            case system
        }

        let id = UUID()
        let timestamp = Date()
        let kind: Kind
        let actor: String
        let text: String // mengandung ANSI

        var plainText: String {
            MiniShellEngine.stripANSI(text)
        }
    }

    struct ActiveOperation: Identifiable, Equatable {
        let id: UUID
        let label: String
        let actor: String
        let startedAt: Date
    }

    private(set) var visibleEvents: [Event] = []
    private(set) var bufferedEvents: [Event] = []
    private(set) var activeOperations: [ActiveOperation] = []
    private(set) var isPaused = false
    private(set) var lastStatus = "Siap. Aktivitas agent akan tampil realtime di sini."
    private(set) var totalRecorded = 0

    private let maxEvents = 1_000
    private let maxOutputChars = 6_000

    var isRunning: Bool { !activeOperations.isEmpty }
    var bufferedCount: Int { bufferedEvents.count }
    var allEvents: [Event] { visibleEvents + bufferedEvents }

    init() {
        append(kind: .system, actor: "bays",
               text: "\(Self.green)Terminal Agent bays.Ai siap.\(Self.reset) Perintah tool, sub-agen, output, dan status tampil realtime.")
    }

    // MARK: - Kontrol stream

    func setPaused(_ paused: Bool) {
        guard isPaused != paused else { return }
        isPaused = paused
        if paused {
            lastStatus = "Stream dijeda. Aktivitas agent tetap dicatat di buffer."
        } else {
            if !bufferedEvents.isEmpty {
                visibleEvents.append(contentsOf: bufferedEvents)
                bufferedEvents.removeAll()
                trimVisible()
            }
            lastStatus = isRunning ? "Stream dilanjutkan." : "Siap."
        }
    }

    func togglePaused() { setPaused(!isPaused) }

    func clear() {
        visibleEvents.removeAll()
        bufferedEvents.removeAll()
        totalRecorded = 0
        lastStatus = isRunning ? "Layar dibersihkan. Agent masih bekerja." : "Layar dibersihkan."
        append(kind: .system, actor: "bays",
               text: "\(Self.cyan)Terminal dibersihkan.\(Self.reset) Aktivitas berikutnya tampil realtime.")
    }

    func copyText() -> String {
        allEvents.map(\.plainText).joined(separator: "\n")
    }

    // MARK: - Event agent / sub-agen

    @discardableResult
    func agentStarted(title: String, detail: String = "") -> UUID {
        let id = beginOperation(label: "Agent: \(short(title, limit: 90))", actor: "bays")
        let suffix = detail.isEmpty ? "" : " — \(short(detail, limit: 180))"
        append(kind: .agent, actor: "bays",
               text: "\(Self.boldCyan)▶ AGENT MULAI\(Self.reset) \(sanitize(short(title, limit: 240)))\(sanitize(suffix))")
        lastStatus = "Agent bekerja…"
        return id
    }

    func agentFinished(operationID: UUID?, success: Bool, detail: String = "") {
        if let operationID { endOperation(operationID) }
        let label = success ? "AGENT SELESAI" : "AGENT GAGAL"
        let color = success ? Self.boldGreen : Self.boldRed
        let suffix = detail.isEmpty ? "" : " — \(short(detail, limit: 240))"
        append(kind: success ? .success : .failure, actor: "bays",
               text: "\(color)■ \(label)\(Self.reset)\(sanitize(suffix))")
        lastStatus = success ? "Agent selesai." : "Agent gagal. Detail ada di stream."
    }

    @discardableResult
    func subagentStarted(name: String, task: String) -> UUID {
        let actor = "sub:\(name)"
        let id = beginOperation(label: "Sub-agen \(name)", actor: actor)
        append(kind: .subagent, actor: actor,
               text: "\(Self.boldMagenta)◆ SUB-AGEN \(name) MULAI\(Self.reset) \(sanitize(short(task, limit: 260)))")
        lastStatus = "Sub-agen \(name) bekerja…"
        return id
    }

    func subagentFinished(operationID: UUID?, name: String, success: Bool,
                          detail: String = "", durationMs: Int? = nil) {
        if let operationID { endOperation(operationID) }
        let actor = "sub:\(name)"
        let label = success ? "SELESAI" : "GAGAL"
        let color = success ? Self.boldGreen : Self.boldRed
        let duration = durationMs.map { " (\(Self.formatDuration(ms: $0)))" } ?? ""
        let suffix = detail.isEmpty ? "" : " — \(short(detail, limit: 300))"
        append(kind: success ? .success : .failure, actor: actor,
               text: "\(color)◆ SUB-AGEN \(name) \(label)\(Self.reset)\(duration)\(sanitize(suffix))")
        lastStatus = success ? "Sub-agen \(name) selesai." : "Sub-agen \(name) gagal."
    }

    func status(_ message: String, actor: String = "bays", isError: Bool = false) {
        let clean = sanitize(short(message, limit: 500))
        append(kind: isError ? .failure : .status, actor: actor,
               text: "\(isError ? Self.red : Self.yellow)●\(Self.reset) \(clean)")
        lastStatus = clean
    }

    // MARK: - Event tool

    @discardableResult
    func toolStarted(name: String, argumentsJSON: String, actor: String) -> UUID {
        let id = beginOperation(label: name, actor: actor)
        let command = Self.commandSummary(tool: name, argumentsJSON: argumentsJSON)
        append(kind: .command, actor: actor,
               text: "\(Self.boldGreen)$\(Self.reset) \(Self.bold)\(sanitize(command))\(Self.reset)")
        lastStatus = "\(actor) menjalankan \(name)…"
        return id
    }

    func toolFinished(operationID: UUID?, name: String, output: String,
                      isError: Bool, durationMs: Int, actor: String,
                      alreadyStreamedOutput: Bool = false) {
        if let operationID { endOperation(operationID) }
        let rendered = alreadyStreamedOutput ? "" : Self.renderOutput(output, maxChars: maxOutputChars)
        if !rendered.isEmpty {
            append(kind: .output, actor: actor, text: rendered)
        }
        let mark = isError ? "\(Self.boldRed)✗ GAGAL\(Self.reset)" : "\(Self.boldGreen)✓ OK\(Self.reset)"
        append(kind: isError ? .failure : .success, actor: actor,
               text: "\(mark) \(name) · \(Self.formatDuration(ms: durationMs)) · \(output.count) karakter")
        lastStatus = isError ? "\(name) gagal." : "\(name) selesai."
    }

    /// Output mentah dari shell agent; ANSI dipertahankan untuk dirender UI.
    func output(_ raw: String, actor: String, isError: Bool = false) {
        let rendered = Self.renderOutput(raw, maxChars: maxOutputChars)
        guard !rendered.isEmpty else { return }
        append(kind: isError ? .failure : .output, actor: actor, text: rendered)
    }

    // MARK: - Internal stream

    private func beginOperation(label: String, actor: String) -> UUID {
        let op = ActiveOperation(id: UUID(), label: label, actor: actor, startedAt: Date())
        activeOperations.append(op)
        return op.id
    }

    private func endOperation(_ id: UUID) {
        activeOperations.removeAll { $0.id == id }
    }

    private func append(kind: Event.Kind, actor: String, text: String) {
        let stamp = Self.timeFormatter.string(from: Date())
        let event = Event(kind: kind, actor: actor,
                          text: "\(Self.dim)[\(stamp)]\(Self.reset) \(text)")
        totalRecorded += 1
        if isPaused {
            bufferedEvents.append(event)
            if bufferedEvents.count > maxEvents {
                bufferedEvents.removeFirst(bufferedEvents.count - maxEvents)
            }
        } else {
            visibleEvents.append(event)
            trimVisible()
        }
    }

    private func trimVisible() {
        if visibleEvents.count > maxEvents {
            visibleEvents.removeFirst(visibleEvents.count - maxEvents)
        }
    }

    private func short(_ value: String, limit: Int) -> String {
        let oneLine = value
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard oneLine.count > limit else { return oneLine }
        return String(oneLine.prefix(limit)) + "…"
    }

    private func sanitize(_ value: String) -> String {
        LocalSentinel.censor(PrivacyGate.redactForDiagnosticExport(value))
    }

    // MARK: - Ringkasan perintah & output

    static func commandSummary(tool: String, argumentsJSON: String) -> String {
        guard let data = argumentsJSON.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data),
              let dict = object as? [String: Any], !dict.isEmpty else {
            return tool
        }

        // Perintah shell/JS/browser ditampilkan seperti perintah terminal,
        // tetap dipangkas dan diredaksi oleh append().
        let primaryKeys = ["command", "code", "url", "query", "text", "path", "action", "profile", "task"]
        var parts: [String] = []
        for key in primaryKeys {
            guard let value = dict[key] else { continue }
            parts.append("\(key)=\(valueSummary(value, key: key))")
            if parts.count >= 3 { break }
        }
        for key in dict.keys.sorted() {
            let lowered = key.lowercased()
            if ["key", "token", "secret", "password", "authorization", "cookie", "credential"]
                .contains(where: { lowered.contains($0) }),
               !parts.contains(where: { $0.hasPrefix("\(key)=") }) {
                parts.append("\(key)=<redacted>")
            }
        }
        if parts.isEmpty {
            parts = dict.keys.sorted().prefix(5).map { key in
                "\(key)=\(valueSummary(dict[key] ?? "", key: key))"
            }
        }
        return "\(tool) " + parts.joined(separator: " ")
    }

    private static func valueSummary(_ value: Any, key: String) -> String {
        let lowered = key.lowercased()
        if ["key", "token", "secret", "password", "authorization", "cookie", "credential"]
            .contains(where: { lowered.contains($0) }) {
            return "<redacted>"
        }
        switch value {
        case let string as String:
            let oneLine = string.replacingOccurrences(of: "\n", with: " ")
            let clipped = oneLine.count > 160 ? String(oneLine.prefix(160)) + "…" : oneLine
            return clipped.contains(" ") ? "\"\(clipped)\"" : clipped
        case let number as NSNumber:
            return number.stringValue
        case let bool as Bool:
            return bool ? "true" : "false"
        case let array as [Any]:
            return "[\(array.count) item]"
        case let dict as [String: Any]:
            return "{\(dict.keys.sorted().prefix(6).joined(separator: ", "))}"
        default:
            return "<\(type(of: value))>"
        }
    }

    static func renderOutput(_ rawOutput: String, maxChars: Int = 6_000) -> String {
        var output = LocalSentinel.censor(
            PrivacyGate.redactForDiagnosticExport(rawOutput)
        ).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !output.isEmpty else { return "" }

        if let summary = jsonSummary(output) {
            output = summary
        }
        if output.count > maxChars {
            output = String(output.prefix(maxChars))
                + "\n… output dipangkas di terminal (\(rawOutput.count) karakter total)"
        }
        return output
            .components(separatedBy: .newlines)
            .map { "  \($0)" }
            .joined(separator: "\n")
    }

    /// JSON internal tidak ditumpahkan mentah. Ambil field manusiawi yang
    /// dikenal; bila tidak ada, tampilkan bentuk dan kunci-kuncinya saja.
    private static func jsonSummary(_ output: String) -> String? {
        let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("{") || trimmed.hasPrefix("["),
              let data = trimmed.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) else {
            return nil
        }
        if let dict = object as? [String: Any] {
            var lines: [String] = []
            for key in ["summary", "message", "result", "answer", "status", "evidence"] {
                if let value = dict[key] as? String, !value.isEmpty {
                    lines.append("\(key): \(String(value.prefix(1_200)))")
                }
            }
            if lines.isEmpty {
                lines.append("output terstruktur (\(output.count) karakter), kunci: "
                    + dict.keys.sorted().joined(separator: ", "))
            }
            return lines.joined(separator: "\n")
        }
        if let array = object as? [Any] {
            return "output terstruktur: \(array.count) item (\(output.count) karakter)"
        }
        return nil
    }

    static func formatDuration(ms: Int) -> String {
        if ms < 1_000 { return "\(ms)ms" }
        return String(format: "%.1fs", Double(ms) / 1_000)
    }

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()

    // MARK: - ANSI

    private static let reset = "\u{001B}[0m"
    private static let bold = "\u{001B}[1m"
    private static let dim = "\u{001B}[2m"
    private static let red = "\u{001B}[31m"
    private static let green = "\u{001B}[32m"
    private static let yellow = "\u{001B}[33m"
    private static let cyan = "\u{001B}[36m"
    private static let boldRed = "\u{001B}[1;31m"
    private static let boldGreen = "\u{001B}[1;32m"
    private static let boldCyan = "\u{001B}[1;36m"
    private static let boldMagenta = "\u{001B}[1;35m"
}
