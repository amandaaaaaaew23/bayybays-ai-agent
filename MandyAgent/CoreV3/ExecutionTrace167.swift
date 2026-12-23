import Foundation

// Ronde167 — execution trace + output guard (adapter native jujur).
//
// Benchmark ronde166: integrasi multi-engine UNVERIFIED karena tidak
// ada trace antarkomponen; H2 JSON valid dibuang cleanFinalAnswer
// menjadi jawaban kosong. File ini kontrak murni:
// - TraceRecorder167 merekam event AKTUAL loop (bukan narasi model):
//   native-core menerima/memvalidasi, hermes-mobile mengeksekusi
//   tool, deepseek-harness+model-provider = panggilan reasoning
//   model eksternal lewat harness native, muse-coordination hanya
//   tercatat bila dekomposisi nyata terjadi; bila tidak, status
//   "unavailable" dicatat apa adanya — tidak difabrikasi.
// - Tanpa isi prompt/jawaban/secret/PII: hanya komponen, status,
//   nama tool, durasi, retry/fallback reason generik.
// - OutputGuard167: permintaan JSON-saja yang dijawab JSON valid
//   TIDAK boleh dibuang cleaner; JSON tidak valid = satu retry
//   koreksi; final kosong sesudah cleaning = error jujur.

enum TraceComponent167: String {
    case nativeCore = "native-core"
    case museCoordination = "muse-coordination"
    case hermesMobile = "hermes-mobile"
    case deepseekHarness = "deepseek-harness"
    case modelProvider = "model-provider"
    case tool = "tool"
}

struct TraceEvent167: Equatable {
    var seq: Int
    var component: String
    var status: String        // ok | error | retry | unavailable | blocked
    var toolName: String
    var durationMs: Int
    var note: String          // generik, tanpa isi prompt/secret
}

struct TraceRecorder167 {
    private(set) var events: [TraceEvent167] = []
    let cap: Int
    init(cap: Int = 64) { self.cap = max(8, cap) }

    mutating func reset() { events.removeAll() }

    mutating func record(component: TraceComponent167,
                         status: String = "ok",
                         toolName: String = "",
                         durationMs: Int = 0,
                         note: String = "") {
        let safeTool = String(toolName.prefix(48))
            .filter { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }
        let event = TraceEvent167(
            seq: events.count + 1,
            component: component.rawValue,
            status: String(status.prefix(16)),
            toolName: safeTool,
            durationMs: max(0, durationMs),
            note: String(note.prefix(64)))
        if events.count < cap {
            events.append(event)
        } else {
            // Cap keras: event terakhir selalu muat (validasi final
            // tidak boleh hilang), tengah diringkas.
            events[cap - 1] = event
        }
    }

    var count: Int { events.count }

    /// Ringkasan satu baris untuk Remote Test, cap 900 char.
    /// Format: seq:komponen/status[/tool][ms] dipisah "; ".
    func summary(maxChars: Int = 900) -> String {
        let parts = events.map { e -> String in
            var s = "\(e.seq):\(e.component)/\(e.status)"
            if !e.toolName.isEmpty { s += "/\(e.toolName)" }
            if e.durationMs > 0 { s += "[\(e.durationMs)ms]" }
            if !e.note.isEmpty { s += "(\(e.note))" }
            return s
        }
        var out = parts.joined(separator: "; ")
        if out.count > maxChars {
            out = String(out.prefix(maxChars)) + "…"
        }
        return out
    }

    func hasComponent(_ component: TraceComponent167) -> Bool {
        events.contains { $0.component == component.rawValue }
    }
}

enum OutputGuard167 {
    /// User meminta jawaban JSON saja (bukan sekadar menyebut JSON).
    static func wantsJSONOnly(_ prompt: String) -> Bool {
        let p = prompt.lowercased()
        guard p.contains("json") else { return false }
        let markers = ["hanya dengan json", "hanya json", "json saja",
                       "json valid", "tanpa teks lain", "only json",
                       "json only", "format json"]
        return markers.contains { p.contains($0) }
    }

    /// Lepas pagar kode ```json ... ``` bila ada.
    static func stripCodeFence(_ text: String) -> String {
        var t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.hasPrefix("```") {
            if let nl = t.firstIndex(of: "\n") {
                t = String(t[t.index(after: nl)...])
            }
            if t.hasSuffix("```") { t = String(t.dropLast(3)) }
            t = t.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return t
    }

    static func isValidJSONObject(_ text: String) -> Bool {
        let t = stripCodeFence(text)
        guard t.hasPrefix("{"), let data = t.data(using: .utf8)
        else { return false }
        return (try? JSONSerialization.jsonObject(with: data))
            as? [String: Any] != nil
    }

    enum Verdict: Equatable {
        case accept            // final boleh dikirim apa adanya
        case retryJSON         // minta JSON, output bukan JSON valid
        case emptyFinal        // kosong sesudah cleaning
    }

    static func verdict(prompt: String, finalText: String,
                        jsonRetryUsed: Bool) -> Verdict {
        let trimmed = finalText
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return .emptyFinal }
        if wantsJSONOnly(prompt), !isValidJSONObject(trimmed) {
            return jsonRetryUsed ? .accept : .retryJSON
        }
        return .accept
    }

    static let jsonCorrectionDirective = """
    KOREKSI FORMAT: User meminta jawaban HANYA JSON valid tanpa teks \
    lain. Giliran sebelumnya outputmu bukan JSON valid. SEKARANG \
    keluarkan tepat satu objek JSON valid sesuai permintaan user, \
    tanpa pagar kode, tanpa penjelasan.
    """

    static let emptyFinalErrorText = """
    **Model tidak mengembalikan jawaban** \
    (output kosong sesudah validasi final). Coba kirim ulang, \
    atau ganti model di pemilih model.
    """
}

/// Circuit breaker per-tool: tool yang sama gagal >= ambang kali
/// berturut-turut dalam satu run tidak di-retry lagi; model wajib
/// ganti strategi. Sukses me-reset hitungan tool itu.
struct ToolFailureBreaker167 {
    let threshold: Int
    private(set) var consecutiveFailures: [String: Int] = [:]
    init(threshold: Int = 3) { self.threshold = max(1, threshold) }

    mutating func record(toolName: String, isError: Bool) {
        if isError {
            consecutiveFailures[toolName, default: 0] += 1
        } else {
            consecutiveFailures[toolName] = 0
        }
    }

    func isTripped(_ toolName: String) -> Bool {
        (consecutiveFailures[toolName] ?? 0) >= threshold
    }
}
