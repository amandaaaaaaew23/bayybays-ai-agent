import Foundation
import Observation

/// Token usage nyata dari respons provider (bila provider mengirimnya).
struct TokenUsage: Equatable {
    var inputTokens: Int = 0
    var outputTokens: Int = 0
    var totalTokens: Int = 0
    var isEmpty: Bool { inputTokens == 0 && outputTokens == 0 && totalTokens == 0 }
    var resolvedTotal: Int { totalTokens > 0 ? totalTokens : inputTokens + outputTokens }
}

/// Statistik penggunaan per provider+model, dicatat dari respons API nyata.
/// Limit TIDAK pernah dikarang: hanya dari header provider / HTTP 429.
struct ModelUsageRecord: Codable, Identifiable {
    var provider: String
    var model: String
    var requests: Int = 0
    var successes: Int = 0
    var errors: Int = 0
    var rateLimitHits: Int = 0
    var inputTokens: Int = 0
    var outputTokens: Int = 0
    var totalTokens: Int = 0
    /// Berapa request yang responsnya membawa data usage token.
    var usageKnownRequests: Int = 0
    var lastUsedAt: Date? = nil
    var lastError: String? = nil
    var lastErrorAt: Date? = nil
    var lastStatusCode: Int? = nil
    var lastRetryAfterSeconds: Int? = nil
    /// Waktu reset limit dari header provider (Retry-After / x-ratelimit-reset / anthropic-ratelimit-*-reset).
    var limitResetAt: Date? = nil
    /// Ringkasan header limit mentah dari provider, mis. "limit-requests=100 remaining-requests=87".
    var limitHeaderInfo: String? = nil

    var id: String { "\(provider)|\(model)" }

    /// Status limit jujur: diketahui hanya bila provider memberi header/429.
    var limitStatusLabel: String {
        let now = Date()
        if let reset = limitResetAt, reset > now, lastStatusCode == 429 {
            return "Limit tercapai (429) — reset \(Self.timeLabel(reset))"
        }
        if let info = limitHeaderInfo, !info.isEmpty {
            if let reset = limitResetAt, reset > now {
                return "Limit dari provider: \(info) · reset \(Self.timeLabel(reset))"
            }
            return "Limit dari provider: \(info)"
        }
        if rateLimitHits > 0 {
            return "Pernah kena limit 429 (\(rateLimitHits)x) — kuota total tidak diketahui, provider tidak memberi header limit"
        }
        return "Limit tidak diketahui — provider belum pernah memberi header limit/429"
    }

    var isCurrentlyRateLimited: Bool {
        guard lastStatusCode == 429, let reset = limitResetAt else { return false }
        return reset > Date()
    }

    var tokenLabel: String {
        if usageKnownRequests == 0 {
            return "token: tidak dilaporkan provider"
        }
        return "token in \(Self.compact(inputTokens)) · out \(Self.compact(outputTokens)) · total \(Self.compact(totalTokens))"
    }

    static func compact(_ n: Int) -> String {
        if n >= 1_000_000 { return String(format: "%.1fjt", Double(n) / 1_000_000) }
        if n >= 1_000 { return String(format: "%.1frb", Double(n) / 1_000) }
        return "\(n)"
    }

    static func timeLabel(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "id_ID")
        let sameYear = Calendar.current.component(.year, from: date) == Calendar.current.component(.year, from: Date())
        f.dateFormat = Calendar.current.isDateInToday(date) ? "HH:mm" : (sameYear ? "d MMM HH:mm" : "d MMM yyyy HH:mm")
        return f.string(from: date)
    }
}

@Observable
@MainActor
final class ModelUsageStore {
    static let shared = ModelUsageStore()

    private(set) var records: [ModelUsageRecord] = []
    private let defaultsKey = "model_usage_records_v1"

    private init() {
        if let data = UserDefaults.standard.data(forKey: defaultsKey),
           let decoded = try? JSONDecoder().decode([ModelUsageRecord].self, from: data) {
            records = decoded
        }
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(records) {
            UserDefaults.standard.set(data, forKey: defaultsKey)
        }
    }

    private func mutate(provider: String, model: String, _ change: (inout ModelUsageRecord) -> Void) {
        let key = "\(provider)|\(model)"
        if let idx = records.firstIndex(where: { $0.id == key }) {
            change(&records[idx])
        } else {
            var rec = ModelUsageRecord(provider: provider, model: model)
            change(&rec)
            records.append(rec)
        }
        records.sort { ($0.lastUsedAt ?? .distantPast) > ($1.lastUsedAt ?? .distantPast) }
        persist()
    }

    func recordSuccess(provider: String, model: String, usage: TokenUsage?,
                       limitHeaderInfo: String?, limitResetAt: Date?) {
        mutate(provider: provider, model: model) { rec in
            rec.requests += 1
            rec.successes += 1
            rec.lastUsedAt = Date()
            if let usage, !usage.isEmpty {
                rec.usageKnownRequests += 1
                rec.inputTokens += usage.inputTokens
                rec.outputTokens += usage.outputTokens
                rec.totalTokens += usage.resolvedTotal
            }
            if let limitHeaderInfo, !limitHeaderInfo.isEmpty {
                rec.limitHeaderInfo = limitHeaderInfo
            }
            if let limitResetAt {
                rec.limitResetAt = limitResetAt
            }
            // Sukses sesudah 429 berarti limit sudah lewat.
            if rec.lastStatusCode == 429 {
                rec.lastStatusCode = nil
                rec.lastRetryAfterSeconds = nil
            }
        }
    }

    func recordError(provider: String, model: String, statusCode: Int?,
                     message: String, retryAfterSeconds: Int?,
                     limitHeaderInfo: String?, limitResetAt: Date?) {
        mutate(provider: provider, model: model) { rec in
            rec.requests += 1
            rec.errors += 1
            rec.lastUsedAt = Date()
            rec.lastError = String(message.prefix(300))
            rec.lastErrorAt = Date()
            rec.lastStatusCode = statusCode
            if statusCode == 429 {
                rec.rateLimitHits += 1
                rec.lastRetryAfterSeconds = retryAfterSeconds
                if let limitResetAt {
                    rec.limitResetAt = limitResetAt
                } else if let retryAfterSeconds, retryAfterSeconds > 0 {
                    rec.limitResetAt = Date().addingTimeInterval(TimeInterval(retryAfterSeconds))
                }
            }
            if let limitHeaderInfo, !limitHeaderInfo.isEmpty {
                rec.limitHeaderInfo = limitHeaderInfo
            }
        }
    }

    func record(provider: String, model: String) -> ModelUsageRecord? {
        records.first { $0.id == "\(provider)|\(model)" }
    }

    /// Ringkasan 1 baris untuk pil model / get_state agent.
    func summaryLine(provider: String, model: String) -> String {
        guard let rec = record(provider: provider, model: model) else {
            return "Penggunaan \(provider) \(model): belum ada request tercatat; limit tidak diketahui"
        }
        var parts = ["\(rec.requests) request", rec.tokenLabel]
        if rec.errors > 0 { parts.append("\(rec.errors) error") }
        parts.append(rec.limitStatusLabel)
        return "Penggunaan \(provider) \(model): " + parts.joined(separator: " · ")
    }

    /// Badge pendek di pil model; kosong bila belum ada data.
    func pillBadge(provider: String, model: String) -> String {
        guard let rec = record(provider: provider, model: model), rec.requests > 0 else { return "" }
        if rec.isCurrentlyRateLimited { return "limit 429" }
        if rec.totalTokens > 0 {
            return "\(rec.requests) req · \(ModelUsageRecord.compact(rec.totalTokens)) tok"
        }
        return "\(rec.requests) req"
    }

    func resetAll() {
        records = []
        UserDefaults.standard.removeObject(forKey: defaultsKey)
    }

    func reset(provider: String, model: String) {
        records.removeAll { $0.id == "\(provider)|\(model)" }
        persist()
    }

    var totalRequests: Int { records.reduce(0) { $0 + $1.requests } }
    var totalTokens: Int { records.reduce(0) { $0 + $1.totalTokens } }
}
