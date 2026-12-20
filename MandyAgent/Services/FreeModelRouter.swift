import Foundation
import Observation

/// Router model gratis keyless dengan circuit breaker, TTFT watchdog 15 detik, dan fallback otomatis.
@Observable
@MainActor
final class FreeModelRouter {
    struct CircuitState {
        var cooldownUntil: Date? = nil
        var consecutiveFailures: Int = 0
        var lastError: String? = nil
        var lastLatencyMs: Int? = nil
    }

    var states: [String: CircuitState] = [:]
    var lastUsedCandidate: FreeModelCandidate?
    /// Model gratis terakhir yang BENAR-BENAR dipakai router (token pertama keluar),
    /// dipersist agar identitas mode free tetap jelas sesudah app dibuka ulang.
    private(set) var lastUsedFreeModelID: String =
        UserDefaults.standard.string(forKey: "free_router_last_used_model_id") ?? ""
    private(set) var lastUsedFreeModelLabel: String =
        UserDefaults.standard.string(forKey: "free_router_last_used_model_label") ?? ""
    private(set) var lastUsedFreeModelAt: Date? =
        UserDefaults.standard.object(forKey: "free_router_last_used_at") as? Date

    /// Label siap tampil; kosong berarti router belum pernah berhasil memakai model gratis.
    var lastUsedFreeModelDescription: String {
        lastUsedFreeModelLabel.isEmpty
            ? "belum ada (router gratis belum pernah berhasil dipakai)"
            : lastUsedFreeModelLabel
    }
    var isRefreshingCatalog = false
    var catalogStatus: String?
    var didFallbackRecently = false

    func cooldownRemaining(for candidateID: String, now: Date = Date()) -> Int {
        guard let until = states[candidateID]?.cooldownUntil else { return 0 }
        let diff = Int(ceil(until.timeIntervalSince(now)))
        return max(diff, 0)
    }

    func resetAllCooldowns() {
        states.removeAll()
        didFallbackRecently = false
    }

    /// Health probe ringan untuk Provider Health Dashboard di Pengaturan v3.
    func probeCandidate(_ candidate: FreeModelCandidate) async -> (ok: Bool, latencyMs: Int, note: String) {
        guard ModelEndpointPolicy.isValidFreeCandidate(candidate) else {
            return (false, 0, "FREE_CANDIDATE_ENDPOINT_BLOCKED")
        }
        let base = candidate.baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        guard let url = URL(string: base + "/models") else {
            return (false, 0, "ENDPOINT_URL_INVALID")
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = 5
        if candidate.requiresDummyAuth {
            req.setValue("Bearer unused", forHTTPHeaderField: "Authorization")
        }
        let start = Date()
        do {
            // RONDE33_C13_LLM_BUCKET_MATCH: kandidat gratis publik murni.
            if let host = url.host { try await LocalTools.assertHostResolvesPublic(host) }
            let (_, resp) = try await CappedNetwork.truncatedData(for: req, maxBytes: CappedNetwork.probeMaxBytes, maxRedirectHops: 0, hostPolicy: .publicOnly)
            let ms = Int(Date().timeIntervalSince(start) * 1000)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            if (200...299).contains(code) {
                var st = states[candidate.id] ?? CircuitState()
                st.lastLatencyMs = ms
                st.lastError = nil
                states[candidate.id] = st
                return (true, ms, "HTTP \(code) OK")
            } else {
                recordFailure(for: candidate, error: LLMError(message: "Probe HTTP \(code)", statusCode: code))
                return (false, ms, "HTTP \(code)")
            }
        } catch {
            let ms = Int(Date().timeIntervalSince(start) * 1000)
            recordFailure(for: candidate, error: error)
            return (false, ms, error.localizedDescription)
        }
    }

    func primaryDisplayCandidate(settings: AppSettings) -> FreeModelCandidate {
        if !settings.pinnedFreeModelID.isEmpty,
           let pinned = settings.freeModels.first(where: { $0.id == settings.pinnedFreeModelID && $0.enabled }) {
            return pinned
        }
        if let last = lastUsedCandidate,
           settings.freeModels.contains(where: { $0.id == last.id && $0.enabled }),
           cooldownRemaining(for: last.id) == 0 {
            return last
        }
        // Sesudah app dibuka ulang, kandidat terakhir dipulihkan dari ID terpersist.
        if !lastUsedFreeModelID.isEmpty,
           let persisted = settings.freeModels.first(where: { $0.id == lastUsedFreeModelID && $0.enabled }),
           cooldownRemaining(for: persisted.id) == 0 {
            return persisted
        }
        return orderedCandidates(settings: settings, needsVision: false).first
            ?? settings.freeModels.first
            ?? FreeModelCandidate.defaults[0]
    }

    func orderedCandidates(settings: AppSettings, needsVision: Bool, needsTools: Bool = false) -> [FreeModelCandidate] {
        // Ronde 22: kandidat tidak valid (http/privat/userinfo) dibuang
        // di sini juga, bukan hanya saat load/import.
        var base = ModelEndpointPolicy.sanitizedFreeCandidates(settings.freeModels)
            .filter(\.enabled)
        if base.isEmpty {
            base = ModelEndpointPolicy.sanitizedFreeCandidates(FreeModelCandidate.defaults)
        }

        // Prioritaskan model yang mendukung tool calling saat agent loop aktif
        if needsTools || settings.toolsEnabled {
            let toolCapable = base.filter(\.supportsTools)
            let nonTool = base.filter { !$0.supportsTools }
            base = toolCapable + nonTool
        }

        // Prioritaskan OVH (Zero Data Retention EU) bila user mengaktifkan freePrivacyFirst
        if settings.freePrivacyFirst {
            let privat = base.filter(\.isZeroRetention)
            let standard = base.filter { !$0.isZeroRetention }
            base = privat + standard
        }

        // Prioritaskan model vision bila pesan membawa gambar
        if needsVision {
            let visionCapable = base.filter(\.supportsVision)
            let textOnly = base.filter { !$0.supportsVision }
            base = visionCapable + textOnly
        }

        // Pinned model ditaruh paling depan bila disetel manual
        if !settings.pinnedFreeModelID.isEmpty,
           let idx = base.firstIndex(where: { $0.id == settings.pinnedFreeModelID }) {
            let pinned = base.remove(at: idx)
            base.insert(pinned, at: 0)
        }

        let now = Date()
        let healthy = base.filter { cooldownRemaining(for: $0.id, now: now) == 0 }
        let cooling = base
            .filter { cooldownRemaining(for: $0.id, now: now) > 0 }
            .sorted { cooldownRemaining(for: $0.id, now: now) < cooldownRemaining(for: $1.id, now: now) }
        return healthy + cooling
    }

    private func recordSuccess(for candidate: FreeModelCandidate, latencyMs: Int) {
        var st = states[candidate.id] ?? CircuitState()
        st.cooldownUntil = nil
        st.consecutiveFailures = 0
        st.lastError = nil
        st.lastLatencyMs = latencyMs
        states[candidate.id] = st
        lastUsedCandidate = candidate
        lastUsedFreeModelID = candidate.id
        lastUsedFreeModelLabel = "\(candidate.providerName) · \(candidate.model)"
        lastUsedFreeModelAt = Date()
        UserDefaults.standard.set(lastUsedFreeModelID, forKey: "free_router_last_used_model_id")
        UserDefaults.standard.set(lastUsedFreeModelLabel, forKey: "free_router_last_used_model_label")
        UserDefaults.standard.set(lastUsedFreeModelAt, forKey: "free_router_last_used_at")
    }

    private func recordFailure(for candidate: FreeModelCandidate, error: Error) {
        var st = states[candidate.id] ?? CircuitState()
        st.consecutiveFailures += 1
        st.lastError = error.localizedDescription

        let now = Date()
        var cooldownSec: TimeInterval = 120

        if let llmErr = error as? LLMError {
            if let retry = llmErr.retryAfterSeconds, retry > 0 {
                cooldownSec = TimeInterval(min(max(retry, 15), 900))
            } else if llmErr.statusCode == 429 {
                cooldownSec = candidate.providerName.uppercased() == "OVH" ? 65 : 180
            } else if llmErr.statusCode == 404 || llmErr.statusCode == 410 {
                cooldownSec = 3600
            } else if let code = llmErr.statusCode, (500...599).contains(code) {
                cooldownSec = 120
            }
        }
        if st.consecutiveFailures >= 3 {
            cooldownSec = max(cooldownSec, 600)
        }
        st.cooldownUntil = now.addingTimeInterval(cooldownSec)
        states[candidate.id] = st
    }

    /// Stream dengan TTFT watchdog 15 detik & fallback otomatis sebelum token pertama.
    func streamWithFallback(
        settings: AppSettings,
        chatPrivacy: PrivacyLevel = .publicMode,
        systemPrompt: String,
        messages: [Message],
        activeSkills: [AgentSkill],
        onCandidateSelected: @escaping @MainActor (FreeModelCandidate, Bool) -> Void,
        onFailoverLog: @escaping @MainActor (String) -> Void,
        onDebugPayload: @escaping (String) -> Void,
        onRawStreamLine: ((String) -> Void)?
    ) -> AsyncThrowingStream<StreamEvent, Error> {
        // Ronde 22: gerbang keras di pintu router, bukan hanya pemanggil.
        if chatPrivacy == .secret {
            return AsyncThrowingStream { continuation in
                continuation.finish(throwing: LLMError(
                    message: "FREE_ROUTER_FORBIDDEN_FOR_SECRET: chat Secret tidak pernah ke gateway gratis."))
            }
        }
        let needsVision = messages.contains { msg in
            msg.attachments.contains(where: \.hasImagePayload)
        }
        let hasActiveToolHistory = messages.contains { !$0.toolCalls.isEmpty || $0.role == .tool }
        // Ronde 22: maks 4 kandidat non-cooling per giliran; kandidat
        // cooling tidak memakan jatah percobaan.
        let candidates = Array(orderedCandidates(
            settings: settings,
            needsVision: needsVision,
            needsTools: settings.toolsEnabled || hasActiveToolHistory
        ).filter { cooldownRemaining(for: $0.id) == 0 }
            .prefix(ModelEndpointPolicy.maxFallbackAttemptsPerTurn))

        return AsyncThrowingStream { continuation in
            let outerTask = Task {
                var lastErr: Error = LLMError(message: "Tidak ada kandidat model gratis yang aktif.")
                // Ronde 27: kandidat gagal sebelum output bermakna wajib
                // meng-emit .resetAttempt tepat sekali sebelum percobaan
                // berikutnya (kandidat lain / retry mode teks) berjalan,
                // agar konsumen membersihkan sisa kandidat gagal. Bila
                // tidak ada percobaan berikutnya, tidak di-emit.
                var needsResetBeforeNextAttempt = false
                for (index, candidate) in candidates.enumerated() {
                    if Task.isCancelled {
                        continuation.finish(throwing: CancellationError())
                        return
                    }
                    if needsResetBeforeNextAttempt {
                        continuation.yield(.resetAttempt)
                        needsResetBeforeNextAttempt = false
                    }
                    let isFallback = index > 0
                    await MainActor.run {
                        self.didFallbackRecently = isFallback
                        onCandidateSelected(candidate, isFallback)
                    }

                    // Coba kandidat; jika HTTP 400 saat tools aktif, retry 1x tanpa tools
                    let toolModes: [Bool] = (!candidate.supportsTools) ? [true] :
                        (settings.toolsEnabled ? [false, true] : [true])

                    var tryNextToolMode = false
                    for disableTools in toolModes {
                        tryNextToolMode = false
                        if needsResetBeforeNextAttempt {
                            continuation.yield(.resetAttempt)
                            needsResetBeforeNextAttempt = false
                        }
                        let startTime = Date()
                        let result = await Self.runSingleCandidateAttempt(
                            candidate: candidate,
                            settings: settings,
                            systemPrompt: systemPrompt,
                            messages: messages,
                            activeSkills: activeSkills,
                            forceDisableTools: disableTools,
                            ttftTimeoutSeconds: 15,
                            onEvent: { ev in
                                continuation.yield(ev)
                            },
                            onDebugPayload: onDebugPayload,
                            onRawStreamLine: onRawStreamLine
                        )

                        // Ronde 28 (A6): cancel user menghentikan
                        // fallback; tidak ada kandidat berikutnya.
                        if Task.isCancelled {
                            continuation.finish(throwing: CancellationError())
                            return
                        }
                        switch result {
                        case .completed:
                            // A6: recordSuccess HANYA sesudah output
                            // bermakna (teks/tool valid) + selesai
                            // normal. Reasoning/usage kosong dan event
                            // pertama apa pun tidak dihitung sukses.
                            // Jawaban pendek valid tetap sukses.
                            let ms = Int(Date().timeIntervalSince(startTime) * 1000)
                            await MainActor.run {
                                self.recordSuccess(for: candidate, latencyMs: ms)
                            }
                            continuation.finish()
                            return
                        case .cancelled:
                            continuation.finish(throwing: CancellationError())
                            return
                        case .failedAfterFirstToken(let err):
                            // Aturan keras: jangan fallback sesudah token pertama tampil ke user
                            continuation.finish(throwing: err)
                            return
                        case .failedBeforeFirstToken(let err):
                            // Semua jalur fallback (error, TTFT, stream
                            // selesai tanpa output bermakna) lewat sini.
                            needsResetBeforeNextAttempt = true
                            lastErr = err
                            if !disableTools,
                               let llmErr = err as? LLMError,
                               llmErr.statusCode == 400 {
                                await MainActor.run {
                                    onFailoverLog("Model \(candidate.shortName) menolak skema tools (HTTP 400), mencoba ulang mode teks…")
                                }
                                tryNextToolMode = true
                                break
                            }
                            await MainActor.run {
                                self.recordFailure(for: candidate, error: err)
                                onFailoverLog("Failover dari \(candidate.providerName) \(candidate.shortName): \(err.localizedDescription)")
                            }
                        }
                        if !tryNextToolMode { break }
                    }
                }
                continuation.finish(throwing: lastErr)
            }
            continuation.onTermination = { _ in outerTask.cancel() }
        }
    }

    private enum AttemptOutcome {
        case completed
        case cancelled
        case failedBeforeFirstToken(Error)
        case failedAfterFirstToken(Error)
    }

    nonisolated private static func runSingleCandidateAttempt(
        candidate: FreeModelCandidate,
        settings: AppSettings,
        systemPrompt: String,
        messages: [Message],
        activeSkills: [AgentSkill],
        forceDisableTools: Bool,
        ttftTimeoutSeconds: Double,
        onEvent: @escaping (StreamEvent) -> Void,
        onDebugPayload: @escaping (String) -> Void,
        onRawStreamLine: ((String) -> Void)?
    ) async -> AttemptOutcome {
        let tempProfile = ProviderProfile(
            name: candidate.providerName,
            kind: .openAI,
            baseURL: candidate.baseURL,
            model: candidate.model
        )

        final class FirstTokenState: @unchecked Sendable {
            private let lock = NSLock()
            private var _timedOut = false
            private var _meaningful = false
            private var _invalidToolCall = false
            var meaningful: Bool { lock.lock(); defer { lock.unlock() }; return _meaningful }
            var invalidToolCall: Bool { lock.lock(); defer { lock.unlock() }; return _invalidToolCall }
            func markMeaningful() { lock.lock(); _meaningful = true; lock.unlock() }
            func markInvalidToolCall() { lock.lock(); _invalidToolCall = true; lock.unlock() }

            var timedOut: Bool {
                lock.lock(); defer { lock.unlock() }
                return _timedOut
            }
            /// Ronde 30 (C6): watchdog TTFT hanya berhenti oleh event
            /// bermakna (markMeaningful: teks nyata / tool call valid).
            /// Event reasoning/usage/kosong tidak lagi mengalahkannya.
            func markTimedOutIfNotMeaningful() -> Bool {
                lock.lock(); defer { lock.unlock() }
                if _meaningful { return false }
                _timedOut = true
                return true
            }
        }

        let flag = FirstTokenState()

        let streamTask = Task {
            let stream = LLMClient.stream(
                settings: settings,
                profile: tempProfile,
                apiKey: "",
                systemPrompt: systemPrompt,
                messages: messages,
                activeSkills: activeSkills,
                isFreeGateway: true,
                dummyBearerToken: candidate.requiresDummyAuth,
                supportsVision: candidate.supportsVision,
                forceDisableTools: forceDisableTools,
                onDebugPayload: onDebugPayload,
                onRawStreamLine: onRawStreamLine
            )
            for try await ev in stream {
                // resetAttempt diteruskan apa adanya; bukan token pertama
                // dan tidak mengubah status bermakna percobaan ini.
                if case .resetAttempt = ev {
                    onEvent(ev)
                    continue
                }
                // Hanya teks nyata / tool call valid yang dihitung berhasil.
                // Reasoning saja, teks kosong, atau tool call rusak = respons
                // kosong -> fallback ke model gratis berikutnya.
                switch ev {
                case .text(let chunk):
                    if !chunk.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        flag.markMeaningful()
                    }
                case .toolCall(let call):
                    let args = call.argumentsJSON.trimmingCharacters(in: .whitespacesAndNewlines)
                    let argsValid = args.isEmpty ||
                        ((try? CappedJSON.parseObject(with: Data(args.utf8))) as? [String: Any]) != nil
                    if !call.name.trimmingCharacters(in: .whitespaces).isEmpty && argsValid {
                        flag.markMeaningful()
                    } else {
                        flag.markInvalidToolCall()
                    }
                default:
                    break
                }
                // Ronde 30 (C6): event tak bermakna (reasoning/usage/
                // kosong) diteruskan ke UI tetapi TIDAK menghentikan
                // watchdog TTFT; hanya markMeaningful di atas yang bisa.
                onEvent(ev)
            }
        }

        let watchdogTask = Task {
            let ns = UInt64(max(ttftTimeoutSeconds, 3) * 1_000_000_000)
            try? await Task.sleep(nanoseconds: ns)
            if !Task.isCancelled && flag.markTimedOutIfNotMeaningful() {
                streamTask.cancel()
            }
        }

        defer { watchdogTask.cancel() }

        do {
            // Ronde 28 (A6): cancel user diteruskan ke streamTask
            // unstructured di dalam; tanpa ini stream jalan terus dan
            // fallback bisa lanjut sesudah user menekan Stop.
            try await withTaskCancellationHandler {
                try await streamTask.value
            } onCancel: {
                streamTask.cancel()
            }
            if Task.isCancelled && !flag.timedOut {
                return .cancelled
            }
            if !flag.meaningful {
                let sebab = flag.invalidToolCall
                    ? "tool call tidak valid (nama kosong / argumen bukan JSON object)"
                    : "konten kosong tanpa teks dan tanpa tool call"
                return .failedBeforeFirstToken(
                    LLMError(message: "Model \(candidate.providerName) \(candidate.shortName) mengembalikan respons kosong: \(sebab). Beralih ke model gratis berikutnya.", statusCode: 502)
                )
            }
            return .completed
        } catch is CancellationError {
            if flag.timedOut {
                return .failedBeforeFirstToken(
                    LLMError(message: "Timeout TTFT \(Int(ttftTimeoutSeconds)) detik pada \(candidate.shortName).", statusCode: 408)
                )
            }
            return .cancelled
        } catch {
            if flag.timedOut {
                return .failedBeforeFirstToken(
                    LLMError(message: "Timeout TTFT \(Int(ttftTimeoutSeconds)) detik pada \(candidate.shortName).", statusCode: 408)
                )
            }
            // Error non-CancellationError akibat cancel user (mis.
            // URLError.cancelled) tetap cancelled, bukan fallback.
            if Task.isCancelled {
                return .cancelled
            }
            // Event usage/reasoning/kosong bukan token nyata: 502/429/5xx
            // sesudahnya tetap wajib fallback ke kandidat berikutnya.
            if flag.meaningful {
                return .failedAfterFirstToken(error)
            }
            return .failedBeforeFirstToken(error)
        }
    }

    // MARK: - Refresh Katalog Model Gratis Dinamis

    func refreshCatalog(settings: inout AppSettings) async {
        isRefreshingCatalog = true
        catalogStatus = nil
        defer { isRefreshingCatalog = false }

        var added = 0
        var existingIDs = Set(settings.freeModels.map { "\($0.providerName.lowercased()):\($0.model)" })

        // 1. Kilo Gateway /models
        if let kiloURL = URL(string: "https://api.kilo.ai/api/gateway/v1/models") {
            var req = URLRequest(url: kiloURL)
            req.timeoutInterval = 15
            if let host = req.url?.host,
               (try? await LocalTools.assertHostResolvesPublic(host)) != nil,
               let (data, resp) = try? await CappedNetwork.data(for: req, maxBytes: min(CappedNetwork.modelsMaxBytes, 2_097_152), maxRedirectHops: 0, hostPolicy: .publicOnly), // RONDE33_C13_LLM_BUCKET_MATCH
               (200...299).contains((resp as? HTTPURLResponse)?.statusCode ?? 0),
               let obj = try? CappedJSON.parseObject(with: data) as? [String: Any],
               let arr = obj["data"] as? [[String: Any]] {
                for item in arr {
                    guard let modelID = item["id"] as? String else { continue }
                    let lower = modelID.lowercased()
                    // Tolak model constrained-decoding tool-only dan auto router lambat
                    if lower.contains("scaledown/") || lower == "kilo-auto/free" { continue }
                    let isFreeFlag = (item["isFree"] as? Bool == true) || lower.hasSuffix(":free") || lower.hasSuffix("-free")
                    guard isFreeFlag else { continue }
                    let key = "kilo:\(modelID)"
                    if !existingIDs.contains(key) {
                        let leaf = modelID.split(separator: "/").last.map(String.init) ?? modelID
                        let cleanShort = leaf.replacingOccurrences(of: ":free", with: "")
                        let isVision = lower.contains("-vl") || lower.contains("vision") || lower.contains("omni")
                        settings.freeModels.append(FreeModelCandidate(
                            id: key,
                            providerName: "Kilo",
                            baseURL: "https://api.kilo.ai/api/gateway/v1",
                            model: modelID,
                            shortName: String(cleanShort.prefix(22)),
                            supportsVision: isVision,
                            supportsTools: true,
                            isZeroRetention: false,
                            enabled: true
                        ))
                        existingIDs.insert(key)
                        added += 1
                        if added >= 8 { break }
                    }
                }
            }
        }

        // 2. OVH AI Endpoints /models
        if let ovhURL = URL(string: "https://oai.endpoints.kepler.ai.cloud.ovh.net/v1/models") {
            var req = URLRequest(url: ovhURL)
            req.timeoutInterval = 15
            if let host = req.url?.host,
               (try? await LocalTools.assertHostResolvesPublic(host)) != nil,
               let (data, resp) = try? await CappedNetwork.data(for: req, maxBytes: min(CappedNetwork.modelsMaxBytes, 2_097_152), maxRedirectHops: 0, hostPolicy: .publicOnly), // RONDE33_C13_LLM_BUCKET_MATCH
               (200...299).contains((resp as? HTTPURLResponse)?.statusCode ?? 0),
               let obj = try? CappedJSON.parseObject(with: data) as? [String: Any],
               let arr = obj["data"] as? [[String: Any]] {
                for item in arr {
                    guard let modelID = item["id"] as? String else { continue }
                    let lower = modelID.lowercased()
                    // Lewati model embedding/audio/whisper/bge
                    if lower.contains("embed") || lower.contains("whisper") || lower.contains("bge") || lower.contains("tts") || lower.contains("rerank") {
                        continue
                    }
                    let key = "ovh:\(modelID)"
                    if !existingIDs.contains(key) && added < 14 {
                        let isVision = lower.contains("vl") || lower.contains("omni") || lower.contains("qwen3.5") || lower.contains("qwen3.8") || lower.contains("deepseek-v4")
                        settings.freeModels.append(FreeModelCandidate(
                            id: key,
                            providerName: "OVH",
                            baseURL: "https://oai.endpoints.kepler.ai.cloud.ovh.net/v1",
                            model: modelID,
                            shortName: String(modelID.prefix(22)),
                            supportsVision: isVision,
                            supportsTools: true,
                            isZeroRetention: true,
                            enabled: false
                        ))
                        existingIDs.insert(key)
                        added += 1
                    }
                }
            }
        }

        settings.freeModels = ModelEndpointPolicy.sanitizedFreeCandidates(settings.freeModels)
        catalogStatus = added > 0
            ? "Berhasil memuat \(added) model gratis baru ke katalog."
            : "Katalog sudah mutakhir (\(settings.freeModels.count) model gratis terdaftar)."
    }

    // MARK: - Health Probe untuk Dashboard Kesehatan Provider (v3)

    func probeProviderHealth(candidate: FreeModelCandidate) async -> (ok: Bool, latencyMs: Int, detail: String) {
        guard ModelEndpointPolicy.isValidFreeCandidate(candidate) else {
            return (false, 0, "FREE_CANDIDATE_ENDPOINT_BLOCKED")
        }
        let base = candidate.baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        guard let url = URL(string: base + "/models") else {
            return (false, 0, "ENDPOINT_URL_INVALID")
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = 5
        if candidate.requiresDummyAuth {
            req.setValue("Bearer unused", forHTTPHeaderField: "Authorization")
        }
        let start = Date()
        do {
            // RONDE33_C13_LLM_BUCKET_MATCH: kandidat gratis publik murni.
            if let host = url.host { try await LocalTools.assertHostResolvesPublic(host) }
            let (_, resp) = try await CappedNetwork.truncatedData(for: req, maxBytes: CappedNetwork.probeMaxBytes, maxRedirectHops: 0, hostPolicy: .publicOnly)
            let ms = Int(Date().timeIntervalSince(start) * 1000)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            if (200...299).contains(code) {
                var st = states[candidate.id] ?? CircuitState()
                st.lastLatencyMs = ms
                states[candidate.id] = st
                return (true, ms, "HTTP \(code) OK")
            } else {
                recordFailure(for: candidate, error: LLMError(message: "HTTP \(code)", statusCode: code))
                return (false, ms, "HTTP \(code)")
            }
        } catch {
            let ms = Int(Date().timeIntervalSince(start) * 1000)
            recordFailure(for: candidate, error: error)
            return (false, ms, error.localizedDescription)
        }
    }
}
