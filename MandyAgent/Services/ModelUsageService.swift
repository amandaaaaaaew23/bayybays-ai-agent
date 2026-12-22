import Foundation
import Observation

/// Token usage nyata dari respons provider (bila provider mengirimnya).
struct TokenUsage: Equatable {
    var inputTokens: Int = 0
    var outputTokens: Int = 0
    var totalTokens: Int = 0
    var isEmpty: Bool { inputTokens == 0 && outputTokens == 0 && totalTokens == 0 }
    var resolvedTotal: Int {
        min(totalTokens > 0 ? totalTokens : inputTokens + outputTokens, 4_000_000)
    }
}

/// Outcome router per taskKind ronde151: sukses/gagal, outcome
/// tool, latency probe/TTFT/total terpisah (rata-rata dari total
/// + sampel). Persisten menumpang ModelUsageRecord.
struct RouterTaskOutcome151: Codable, Equatable {
    var successes: Int = 0
    var failures: Int = 0
    var toolSuccesses: Int = 0
    var toolFailures: Int = 0
    var probeMsTotal: Int = 0
    var probeSamples: Int = 0
    var ttftMsTotal: Int = 0
    var ttftSamples: Int = 0
    var totalMsTotal: Int = 0
    var totalSamples: Int = 0
    var samples: Int { successes + failures }
    var toolSamples: Int { toolSuccesses + toolFailures }
    var successRate: Double? {
        samples > 0 ? Double(successes) / Double(samples) : nil
    }
    var toolRate: Double? {
        toolSamples > 0
            ? Double(toolSuccesses) / Double(toolSamples) : nil
    }
    var avgProbeMs: Double? {
        probeSamples > 0
            ? Double(probeMsTotal) / Double(probeSamples) : nil
    }
    var avgTTFTMs: Double? {
        ttftSamples > 0
            ? Double(ttftMsTotal) / Double(ttftSamples) : nil
    }
    var avgTotalMs: Double? {
        totalSamples > 0
            ? Double(totalMsTotal) / Double(totalSamples) : nil
    }
    /// Latency ranking: TTFT terukur > total > probe.
    var rankingLatencyMs: Double? {
        avgTTFTMs ?? avgTotalMs ?? avgProbeMs
    }
    var label151: String {
        if samples == 0 && probeSamples == 0 {
            return "outcome BELUM TERUKUR"
        }
        var parts = ["\(successes)/\(samples) sukses"]
        if toolSamples > 0 {
            parts.append("tool \(toolSuccesses)/\(toolSamples)")
        } else {
            parts.append("tool BELUM TERUKUR (prior)")
        }
        if let v = avgProbeMs { parts.append("probe \(Int(v))ms") }
        if let v = avgTTFTMs { parts.append("ttft \(Int(v))ms") }
        if let v = avgTotalMs { parts.append("total \(Int(v))ms") }
        return parts.joined(separator: " · ")
    }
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
    /// ronde151: outcome per taskKind (opsional, record lama sah).
    var taskOutcomes151: [String: RouterTaskOutcome151]? = nil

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

    // RONDE139_MODEL_RESTORE_GATE: request LLM pra-restore yang
    // selesai sesudah swap dulu menulis hitungan/token/header
    // limit/pesan error dunia lama ke records terpersist yang
    // tampil di dunia hasil restore (termasuk badge limit 429
    // untuk provider+model ber-nama sama), dan menghidupkan lagi
    // records sesudah user reset di tengah fence. LLMClient
    // menangkap generasi restore di pintu stream dan meneruskannya
    // ke recordSuccess/recordError; tulisan generasi basi atau
    // selama fence gugur. Tantangan putaran-2: hitungan/token
    // adalah statistik perangkat (tidak ada di bundle backup),
    // dipertahankan; purge hanya membuang diagnostik transien
    // dunia lama (error/status/limit) yang bisa menyesatkan di
    // dunia baru. resetAll/reset = pembersihan, selalu bebas;
    // summaryLine/pillBadge murni baca statistik perangkat.
    nonisolated static var restoreBlocked139: Bool {
        PersistenceStore.launchRecoveryPending51
    }
    nonisolated static let restoreHeldText139 =
        "RESTORE_IN_PROGRESS_RONDE139: restore berjalan; pencatatan usage ditahan, periksa lagi sesudah restore selesai."
    private func restoreCrossed139(generation: Int?) -> Bool {
        if Self.restoreBlocked139 { return true }
        if let generation,
           generation != PersistenceStore.currentRestoreGeneration {
            return true
        }
        return false
    }
    /// RONDE139_MODEL_RESTORE_GATE: diagnostik transien dunia
    /// lama dibuang di kedua situs purge; hitungan/token
    /// statistik perangkat dipertahankan.
    func purgeForRestore139() {
        for idx in records.indices {
            records[idx].lastError = nil
            records[idx].lastErrorAt = nil
            records[idx].lastStatusCode = nil
            records[idx].lastRetryAfterSeconds = nil
            records[idx].limitResetAt = nil
            records[idx].limitHeaderInfo = nil
        }
        persist()
    }

    private init() {
        // RONDE39_CAP_TULIS_BACA: load ikut cap tulis 128/128KB.
        if let data = UserDefaults.standard.data(forKey: defaultsKey),
           data.count <= Self.maxPersistedBytes,
           // RONDE40_JSON_DEPTH: state sendiri = persistenceMaxDepth.
           let decoded = try? CappedJSON.decode([ModelUsageRecord].self, from: data,
                                                 maxDepth: JSONDepthGuard.persistenceMaxDepth) {
            records = Array(decoded.prefix(Self.maxRecords))
        }
    }

    // Ronde 22: batas keras store (Carbon): 128 record / 128KB.
    static let maxRecords = 128
    static let maxPersistedBytes = 131_072
    static let maxCumulativeTokens = 1_000_000_000_000

    private func persist() {
        records.sort { ($0.lastUsedAt ?? .distantPast) > ($1.lastUsedAt ?? .distantPast) }
        if records.count > Self.maxRecords {
            records = Array(records.prefix(Self.maxRecords))
        }
        var data = try? JSONEncoder().encode(records)
        while let d = data, d.count > Self.maxPersistedBytes, !records.isEmpty {
            records.removeLast(min(8, records.count))
            data = try? JSONEncoder().encode(records)
        }
        // RONDE39_SAVE_BOOL: reset tidak boleh bangkit karena persist
        // diam-diam tidak menulis; fallback tulis subset/[] terang.
        if let data, data.count <= Self.maxPersistedBytes {
            UserDefaults.standard.set(data, forKey: defaultsKey)
        } else {
            NSLog("ModelUsageStore: persist gagal encode/cap, menulis [] agar reset persisten")
            records = []
            UserDefaults.standard.set(Data("[]".utf8), forKey: defaultsKey)
        }
    }

    /// Pre-slice 4KB -> strip kontrol -> redaksi secret -> cap UTF-8.
    static func sanitizedDiagnostic(_ raw: String, maxBytes: Int) -> String {
        let sliced = ModelEndpointPolicy.capUTF8(raw, 4_096)
        let stripped = String(sliced.unicodeScalars.filter {
            $0.value >= 0x20 && $0.value != 0x7F
        })
        var out = LocalSentinel.censor(PrivacyGate.redactForDiagnosticExport(stripped))
        out = out.replacingOccurrences(
            of: #"(?i)([?&](?:key|api_key|token)=)[^&\s]+"#,
            with: "$1[REDACTED]", options: .regularExpression)
        return ModelEndpointPolicy.capUTF8(out, maxBytes)
    }

    static func saturatingAdd(_ current: Int, _ delta: Int) -> Int {
        let d = min(max(delta, 0), 2_000_000)
        let cur = min(max(current, 0), maxCumulativeTokens)
        return cur + min(maxCumulativeTokens - cur, d)
    }

    private func mutate(provider rawProvider: String, model rawModel: String,
                        _ change: (inout ModelUsageRecord) -> Void) {
        let provider = ModelEndpointPolicy.capUTF8(rawProvider, 64)
        let model = ModelEndpointPolicy.capUTF8(rawModel, 128)
        guard !provider.isEmpty, !model.isEmpty else { return }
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
                       limitHeaderInfo: String?, limitResetAt: Date?,
                       generation139: Int? = nil) {
        // RONDE139_MODEL_RESTORE_GATE: sukses request generasi
        // basi tidak dicatat ke dunia hasil restore.
        guard !restoreCrossed139(generation: generation139) else { return }
        mutate(provider: provider, model: model) { rec in
            rec.requests += 1
            rec.successes += 1
            rec.lastUsedAt = Date()
            if let usage, !usage.isEmpty {
                rec.usageKnownRequests += 1
                rec.inputTokens = Self.saturatingAdd(rec.inputTokens, usage.inputTokens)
                rec.outputTokens = Self.saturatingAdd(rec.outputTokens, usage.outputTokens)
                rec.totalTokens = Self.saturatingAdd(rec.totalTokens, usage.resolvedTotal)
            }
            if let limitHeaderInfo, !limitHeaderInfo.isEmpty {
                rec.limitHeaderInfo = Self.sanitizedDiagnostic(limitHeaderInfo, maxBytes: 256)
            }
            if let limitResetAt {
                rec.limitResetAt = Self.clampedReset(limitResetAt)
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
                     limitHeaderInfo: String?, limitResetAt: Date?,
                     generation139: Int? = nil) {
        // RONDE139_MODEL_RESTORE_GATE: error/limit request
        // generasi basi tidak dicatat ke dunia hasil restore.
        guard !restoreCrossed139(generation: generation139) else { return }
        mutate(provider: provider, model: model) { rec in
            rec.requests += 1
            rec.errors += 1
            rec.lastUsedAt = Date()
            rec.lastError = Self.sanitizedDiagnostic(message, maxBytes: 300)
            rec.lastErrorAt = Date()
            rec.lastStatusCode = statusCode
            if statusCode == 429 {
                rec.rateLimitHits += 1
                let clampedRetry = retryAfterSeconds.map { min(max($0, 0), 3_600) }
                rec.lastRetryAfterSeconds = clampedRetry
                if let limitResetAt {
                    rec.limitResetAt = Self.clampedReset(limitResetAt)
                } else if let clampedRetry, clampedRetry > 0 {
                    rec.limitResetAt = Date().addingTimeInterval(TimeInterval(clampedRetry))
                }
            }
            if let limitHeaderInfo, !limitHeaderInfo.isEmpty {
                rec.limitHeaderInfo = Self.sanitizedDiagnostic(limitHeaderInfo, maxBytes: 256)
            }
        }
    }

    static func clampedReset(_ date: Date) -> Date? {
        let now = Date()
        let delta = date.timeIntervalSince(now)
        guard delta.isFinite, delta > 0 else { return nil }
        return now.addingTimeInterval(min(delta, 86_400))
    }

    /// ronde151: catat outcome router per kandidat+taskKind.
    func recordOutcome151(provider: String, model: String,
                          taskKind: String, success: Bool,
                          toolSuccess: Bool? = nil,
                          probeMs: Int? = nil, ttftMs: Int? = nil,
                          totalMs: Int? = nil,
                          generation139: Int? = nil) {
        guard !restoreCrossed139(generation: generation139) else { return }
        mutate(provider: provider, model: model) { rec in
            var all = rec.taskOutcomes151 ?? [:]
            var o = all[taskKind] ?? RouterTaskOutcome151()
            if success { o.successes += 1 } else { o.failures += 1 }
            if let toolSuccess {
                if toolSuccess { o.toolSuccesses += 1 }
                else { o.toolFailures += 1 }
            }
            if let probeMs {
                o.probeMsTotal += max(0, probeMs); o.probeSamples += 1
            }
            if let ttftMs {
                o.ttftMsTotal += max(0, ttftMs); o.ttftSamples += 1
            }
            if let totalMs {
                o.totalMsTotal += max(0, totalMs); o.totalSamples += 1
            }
            all[taskKind] = o
            rec.taskOutcomes151 = all
        }
    }

    func outcome151(provider: String, model: String,
                    taskKind: String) -> RouterTaskOutcome151? {
        record(provider: provider, model: model)?
            .taskOutcomes151?[taskKind]
    }

    func record(provider: String, model: String) -> ModelUsageRecord? {
        let key = "\(ModelEndpointPolicy.capUTF8(provider, 64))|\(ModelEndpointPolicy.capUTF8(model, 128))"
        return records.first { $0.id == key }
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
        let key = "\(ModelEndpointPolicy.capUTF8(provider, 64))|\(ModelEndpointPolicy.capUTF8(model, 128))"
        records.removeAll { $0.id == key }
        persist()
    }

    var totalRequests: Int { records.reduce(0) { $0 + $1.requests } }
    var totalTokens: Int {
        records.reduce(0) { min($0 + min($1.totalTokens, Self.maxCumulativeTokens),
                                 Self.maxCumulativeTokens) }
    }
}
