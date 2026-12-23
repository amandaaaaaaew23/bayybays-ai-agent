import Foundation
import Observation

/// ronde151: tangkap TTFT (event bermakna pertama) + ada
/// tool call, thread-safe untuk closure stream.
final class StreamCapture151: @unchecked Sendable {
    private let lock = NSLock()
    private var _ttftMs: Int? = nil
    private var _sawToolCall = false
    var ttftMs: Int? { lock.lock(); defer { lock.unlock() }; return _ttftMs }
    var sawToolCall: Bool {
        lock.lock(); defer { lock.unlock() }; return _sawToolCall
    }
    func note(_ ev: StreamEvent, since start: Date) {
        lock.lock(); defer { lock.unlock() }
        switch ev {
        case .text(let chunk) where !chunk.isEmpty:
            if _ttftMs == nil {
                _ttftMs = Int(Date().timeIntervalSince(start) * 1000)
            }
        case .toolCall:
            _sawToolCall = true
            if _ttftMs == nil {
                _ttftMs = Int(Date().timeIntervalSince(start) * 1000)
            }
        default: break
        }
    }
}

/// Router model gratis keyless dengan circuit breaker, TTFT watchdog 15 detik, dan fallback otomatis.
@Observable
@MainActor
final class FreeModelRouter {
    struct CircuitState {
        var cooldownUntil: Date? = nil
        var consecutiveFailures: Int = 0
        var lastError: String? = nil
        // ronde151: latency dipisah probe/TTFT/total, tidak
        // dicampur satu angka (audit ronde150).
        var lastProbeMs: Int? = nil
        var lastTTFTMs: Int? = nil
        var lastTotalMs: Int? = nil
        var lastLatencyMs: Int? { lastTTFTMs ?? lastTotalMs ?? lastProbeMs }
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
        // RONDE139_MODEL_RESTORE_GATE: label dunia lama tidak
        // ditampilkan sebagai identitas dunia yang sedang di-swap.
        if Self.restoreBlocked139 { return Self.restoreHeldText139 }
        return lastUsedFreeModelLabel.isEmpty
            ? "belum ada (router gratis belum pernah berhasil dipakai)"
            : lastUsedFreeModelLabel
    }
    var isRefreshingCatalog = false
    var catalogStatus: String?
    var didFallbackRecently = false

    // RONDE139_MODEL_RESTORE_GATE: keepalive/Live Activity sudah
    // ter-gate ronde138, tetapi router model gratis + statistik
    // usage belum: stream/probe/refresh katalog pra-restore yang
    // selesai sesudah swap menulis cooldown (s.d. 3600 dtk) +
    // lastUsed terpersist dunia lama ke dunia hasil restore,
    // callback kandidat/failover memutasi UI dunia baru, event
    // stream lama terus mengalir, dan merge katalog di view
    // menyuntikkan kandidat lama ke settings hasil restore.
    // Gate = fence + jurnal bundle + artefak staging/rollback/
    // jurnal Drive (gate recovery ronde51, sama ronde138) +
    // generasi restore + epoch purge lokal. Tantangan putaran-2:
    // lastUsed terpersist + hitungan usage adalah statistik
    // perangkat (tidak ada di bundle backup, terverifikasi grep),
    // jadi dipertahankan; yang dibuang hanya state transien
    // (cooldown/latency/error/kandidat in-memory/status katalog)
    // dan tulisan yang menyeberang. resetAllCooldowns =
    // pembersihan, selalu bebas; primaryDisplayCandidate murni
    // baca untuk label, pemakaian stream-nya yang digate.
    nonisolated static var restoreBlocked139: Bool {
        PersistenceStore.launchRecoveryPending51
    }
    nonisolated static let restoreHeldText139 =
        "RESTORE_IN_PROGRESS_RONDE139: restore berjalan; router model gratis/usage ditahan, periksa lagi sesudah restore selesai."
    private var restoreEpoch139 = 0
    private func restoreCrossed139(epoch: Int, generation: Int) -> Bool {
        Self.restoreBlocked139 || epoch != restoreEpoch139
            || generation != PersistenceStore.currentRestoreGeneration
    }
    /// RONDE139_MODEL_RESTORE_GATE: state transien router dunia
    /// lama dibuang di kedua situs purge; lastUsed terpersist
    /// (statistik perangkat) dipertahankan. isRefreshingCatalog
    /// tidak disentuh: defer refresh in-flight yang membersihkan,
    /// mengosongkannya di sini membuka refresh kedua tumpang tindih.
    func purgeForRestore139() {
        restoreEpoch139 += 1
        states.removeAll()
        lastUsedCandidate = nil
        didFallbackRecently = false
        catalogStatus = nil
    }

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
        // RONDE139_MODEL_RESTORE_GATE: probe kandidat dunia lama
        // tidak keluar jaringan selama fence.
        guard !Self.restoreBlocked139 else {
            return (false, 0, Self.restoreHeldText139)
        }
        let epoch139 = restoreEpoch139
        let generation139 = PersistenceStore.currentRestoreGeneration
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
            // RONDE58_DNS_NO_DOUBLE_PREFLIGHT: gate publicOnly
            // tunggal di CappedNetwork di bawah.
            let (_, resp) = try await CappedNetwork.truncatedData(for: req, maxBytes: CappedNetwork.probeMaxBytes, maxRedirectHops: 0, hostPolicy: .publicOnly)
            let ms = Int(Date().timeIntervalSince(start) * 1000)
            // RONDE139_MODEL_RESTORE_GATE: hasil probe yang
            // menyeberang swap tidak menulis latency/cooldown
            // dunia lama ke kandidat ber-ID sama di dunia baru.
            if restoreCrossed139(epoch: epoch139, generation: generation139) {
                return (false, ms, Self.restoreHeldText139)
            }
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            if (200...299).contains(code) {
                var st = states[candidate.id] ?? CircuitState()
                st.lastProbeMs = ms
                st.lastError = nil
                states[candidate.id] = st
                ModelUsageStore.shared.recordOutcome151(
                    provider: candidate.providerName,
                    model: candidate.model, taskKind: "probe",
                    success: true, probeMs: ms,
                    generation139: generation139)
                return (true, ms, "HTTP \(code) OK")
            } else {
                recordFailure(for: candidate, error: LLMError(message: "Probe HTTP \(code)", statusCode: code), taskKind151: "probe", probeMs: ms, generation139: generation139)
                return (false, ms, "HTTP \(code)")
            }
        } catch {
            let ms = Int(Date().timeIntervalSince(start) * 1000)
            // RONDE139_MODEL_RESTORE_GATE: kegagalan probe basi
            // tidak memasang cooldown di dunia hasil restore.
            if restoreCrossed139(epoch: epoch139, generation: generation139) {
                return (false, ms, Self.restoreHeldText139)
            }
            recordFailure(for: candidate, error: error,
                          taskKind151: "probe", probeMs: ms,
                          generation139: generation139)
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

    func orderedCandidates(settings: AppSettings, needsVision: Bool, needsTools: Bool = false,
                           taskKind151: String? = nil) -> [FreeModelCandidate] {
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

        // ronde149 AdaptiveModelRouter + ronde150 kejujuran ukur:
        // yang terukur hanya tool/vision/latency tercatat/kegagalan
        // aktual (states). reasoning/coding/context BELUM TERUKUR:
        // reasoningMeasured/codingMeasured false, skor netral 0.5,
        // tidak diklaim sebagai kemampuan teruji.
        // Pinned/privacy di atas dan cooldown di bawah tetap menang.
        if settings.pinnedFreeModelID.isEmpty {
            // ronde151: taskKind dari strategi/profil pemanggil;
            // fallback lama hanya bila pemanggil tidak tahu.
            let kind149 = taskKind151 ?? (needsVision ? "vision"
                : (needsTools || settings.toolsEnabled ? "research" : "chat"))
            let profiles149 = base.map { c -> ModelCapabilityProfile in
                // Outcome persisten per kandidat+taskKind:
                // reliability/tool rate terukur bila sampel cukup,
                // selain itu prior jujur BELUM TERUKUR.
                let outcome151 = ModelUsageStore.shared.outcome151(
                    provider: c.providerName, model: c.model,
                    taskKind: kind149)
                let toolMeasured151 = (outcome151?.toolSamples ?? 0) >= 3
                let toolRate151 = toolMeasured151
                    ? (outcome151?.toolRate ?? 0.5)
                    : (c.supportsTools ? 0.8 : 0.1)
                let reliability151: Double
                if let rate = outcome151?.successRate,
                   (outcome151?.samples ?? 0) >= 3 {
                    reliability151 = max(0.05, rate)
                } else {
                    reliability151 = max(0.1, 1 - Double(
                        states[c.id]?.consecutiveFailures ?? 0) * 0.25)
                }
                let latency151 = outcome151?.rankingLatencyMs
                    ?? states[c.id]?.lastLatencyMs.map(Double.init)
                    ?? 3000
                var profile151 = ModelCapabilityProfile(
                    id: c.id, reasoning: 0.5, coding: 0.5,
                    toolReliability: toolRate151,
                    contextK: 64, vision: c.supportsVision,
                    latencyMs: latency151,
                    cost: 0,
                    reliability: reliability151,
                    structuredOutput: c.supportsTools ? 0.7 : 0.3)
                profile151.toolMeasured = toolMeasured151
                profile151.toolSamples = outcome151?.toolSamples ?? 0
                profile151.samples = outcome151?.samples ?? 0
                return profile151
            }
            let ranked149 = AdaptiveModelRouter.rank(profiles149, taskKind: kind149)
            let order149 = Dictionary(
                ranked149.enumerated().map { ($0.element.id, $0.offset) },
                uniquingKeysWith: { first, _ in first })
            // Partisi privacy/vision/tool kunci primer, skor adaptif
            // hanya di dalam partisi (ZDR tidak hancur).
            func partition149(_ c: FreeModelCandidate) -> Int {
                var rank = 0
                if settings.freePrivacyFirst && !c.isZeroRetention { rank += 4 }
                if needsVision && !c.supportsVision { rank += 2 }
                if (needsTools || settings.toolsEnabled) && !c.supportsTools { rank += 1 }
                return rank
            }
            base.sort {
                let pa = partition149($0), pb = partition149($1)
                if pa != pb { return pa < pb }
                return (order149[$0.id] ?? 99) < (order149[$1.id] ?? 99)
            }
        }
        let now = Date()
        let healthy = base.filter { cooldownRemaining(for: $0.id, now: now) == 0 }
        let cooling = base
            .filter { cooldownRemaining(for: $0.id, now: now) > 0 }
            .sorted { cooldownRemaining(for: $0.id, now: now) < cooldownRemaining(for: $1.id, now: now) }
        return healthy + cooling
    }

    private func recordSuccess(for candidate: FreeModelCandidate, latencyMs: Int,
                               ttftMs: Int? = nil, taskKind151: String = "chat",
                               toolSuccess151: Bool? = nil,
                               generation139: Int? = nil) {
        // RONDE139_MODEL_RESTORE_GATE: pertahanan fence di pintu
        // tulis; penyeberangan sesudah fence dibuka dicek pemanggil
        // dengan epoch+generasi sebelum memanggil ini.
        guard !Self.restoreBlocked139 else { return }
        var st = states[candidate.id] ?? CircuitState()
        st.cooldownUntil = nil
        st.consecutiveFailures = 0
        st.lastError = nil
        st.lastTotalMs = latencyMs
        if let ttftMs { st.lastTTFTMs = ttftMs }
        states[candidate.id] = st
        ModelUsageStore.shared.recordOutcome151(
            provider: candidate.providerName, model: candidate.model,
            taskKind: taskKind151, success: true,
            toolSuccess: toolSuccess151, ttftMs: ttftMs,
            totalMs: latencyMs, generation139: generation139)
        lastUsedCandidate = candidate
        lastUsedFreeModelID = candidate.id
        lastUsedFreeModelLabel = "\(candidate.providerName) · \(candidate.model)"
        lastUsedFreeModelAt = Date()
        UserDefaults.standard.set(lastUsedFreeModelID, forKey: "free_router_last_used_model_id")
        UserDefaults.standard.set(lastUsedFreeModelLabel, forKey: "free_router_last_used_model_label")
        UserDefaults.standard.set(lastUsedFreeModelAt, forKey: "free_router_last_used_at")
    }

    private func recordFailure(for candidate: FreeModelCandidate, error: Error,
                               taskKind151: String? = nil,
                               toolSuccess151: Bool? = nil,
                               probeMs: Int? = nil,
                               totalMs: Int? = nil,
                               generation139: Int? = nil) {
        // RONDE139_MODEL_RESTORE_GATE: sejajar recordSuccess.
        guard !Self.restoreBlocked139 else { return }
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
        if let taskKind151 {
            ModelUsageStore.shared.recordOutcome151(
                provider: candidate.providerName, model: candidate.model,
                taskKind: taskKind151, success: false,
                toolSuccess: toolSuccess151, probeMs: probeMs,
                totalMs: totalMs, generation139: generation139)
        }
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
        onRawStreamLine: ((String) -> Void)?,
        taskKind151: String? = nil
    ) -> AsyncThrowingStream<StreamEvent, Error> {
        // RONDE139_MODEL_RESTORE_GATE: pesan dunia lama tidak
        // dikirim ke gateway gratis selama fence restore.
        if Self.restoreBlocked139 {
            return AsyncThrowingStream { continuation in
                continuation.finish(throwing: LLMError(
                    message: Self.restoreHeldText139))
            }
        }
        let epoch139 = restoreEpoch139
        let generation139 = PersistenceStore.currentRestoreGeneration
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
        // ronde151: taskKind eksplisit pemanggil menang; selain
        // itu profil subagen dari SOUL beku di systemPrompt.
        let kind151 = taskKind151 ?? Self.taskKindFromPrompt151(
            systemPrompt, needsVision: needsVision,
            needsTools: settings.toolsEnabled || hasActiveToolHistory)
        let candidates = Array(orderedCandidates(
            settings: settings,
            needsVision: needsVision,
            needsTools: settings.toolsEnabled || hasActiveToolHistory,
            taskKind151: kind151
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
                    // RONDE139_MODEL_RESTORE_GATE: kandidat berikut
                    // tidak dicoba sesudah swap; stream lama berhenti
                    // terang, bukan fallback di dunia hasil restore.
                    let crossed139 = await MainActor.run {
                        self.restoreCrossed139(
                            epoch: epoch139, generation: generation139)
                    }
                    if crossed139 {
                        continuation.finish(throwing: LLMError(
                            message: Self.restoreHeldText139))
                        return
                    }
                    if needsResetBeforeNextAttempt {
                        continuation.yield(.resetAttempt)
                        needsResetBeforeNextAttempt = false
                    }
                    let isFallback = index > 0
                    await MainActor.run {
                        // RONDE139_MODEL_RESTORE_GATE: callback
                        // kandidat lama tidak memutasi UI dunia baru.
                        guard !self.restoreCrossed139(
                            epoch: epoch139, generation: generation139)
                        else { return }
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
                        let capture151 = StreamCapture151()
                        let result = await Self.runSingleCandidateAttempt(
                            candidate: candidate,
                            settings: settings,
                            systemPrompt: systemPrompt,
                            messages: messages,
                            activeSkills: activeSkills,
                            forceDisableTools: disableTools,
                            // Ronde164 V4: 45 dtk agar model reasoning
                            // tidak dibunuh watchdog sebelum token
                            // bermakna pertama (sebelumnya 15).
                            ttftTimeoutSeconds: settings.agentLoopV4Enabled
                                ? AgentLoopV4.ttftTimeoutSeconds : 15,
                            onEvent: { ev in
                                // RONDE139_MODEL_RESTORE_GATE: event
                                // stream lama gugur sesudah fence/
                                // generasi naik (cek nonisolated;
                                // jendela purge-tanpa-bump berada di
                                // dalam fence sehingga tertutup).
                                if PersistenceStore.launchRecoveryPending51
                                    || generation139
                                        != PersistenceStore.currentRestoreGeneration {
                                    return
                                }
                                capture151.note(ev, since: startTime)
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
                        // RONDE139_MODEL_RESTORE_GATE: hasil attempt
                        // yang menyeberang swap tidak dicatat
                        // sukses/gagal dan tidak memicu fallback.
                        let crossedAfter139 = await MainActor.run {
                            self.restoreCrossed139(
                                epoch: epoch139, generation: generation139)
                        }
                        if crossedAfter139 {
                            continuation.finish(throwing: LLMError(
                                message: Self.restoreHeldText139))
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
                                // RONDE139_MODEL_RESTORE_GATE: cek
                                // ulang di pintu tulis MainActor.
                                guard !self.restoreCrossed139(
                                    epoch: epoch139, generation: generation139)
                                else { return }
                                self.recordSuccess(
                                    for: candidate, latencyMs: ms,
                                    ttftMs: capture151.ttftMs,
                                    taskKind151: kind151,
                                    toolSuccess151: capture151.sawToolCall
                                        ? true : nil,
                                    generation139: generation139)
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
                                    // RONDE139_MODEL_RESTORE_GATE:
                                    // log failover lama tidak masuk
                                    // UI dunia hasil restore.
                                    guard !self.restoreCrossed139(
                                        epoch: epoch139, generation: generation139)
                                    else { return }
                                    onFailoverLog("Model \(candidate.shortName) menolak skema tools (HTTP 400), mencoba ulang mode teks…")
                                }
                                tryNextToolMode = true
                                break
                            }
                            await MainActor.run {
                                // RONDE139_MODEL_RESTORE_GATE:
                                // cooldown + log lama gugur di
                                // pintu tulis MainActor.
                                guard !self.restoreCrossed139(
                                    epoch: epoch139, generation: generation139)
                                else { return }
                                self.recordFailure(
                                    for: candidate, error: err,
                                    taskKind151: kind151,
                                    totalMs: Int(Date().timeIntervalSince(startTime) * 1000),
                                    generation139: generation139)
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
            private var _alive = false
            private var _invalidToolCall = false
            var meaningful: Bool { lock.lock(); defer { lock.unlock() }; return _meaningful }
            var alive: Bool { lock.lock(); defer { lock.unlock() }; return _alive }
            func markAlive() { lock.lock(); _alive = true; lock.unlock() }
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
                case .reasoning(let chunk):
                    // Ronde164: reasoning = model hidup dan berpikir.
                    // Bukan token bermakna (respons reasoning-saja
                    // tetap gagal), tapi watchdog memberi satu
                    // perpanjangan, bukan membunuh model reasoning.
                    if !chunk.isEmpty { flag.markAlive() }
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
            // Ronde164: model yang sudah mengirim reasoning diberi
            // satu periode tambahan untuk token bermakna pertama.
            if !Task.isCancelled && !flag.meaningful && flag.alive {
                try? await Task.sleep(nanoseconds: ns)
            }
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
        // RONDE139_MODEL_RESTORE_GATE: katalog tidak ditarik dan
        // settings salinan tidak disentuh selama fence; merge di
        // view juga digate generasi agar kandidat lama tidak
        // menyusup ke settings hasil restore.
        guard !Self.restoreBlocked139 else {
            catalogStatus = Self.restoreHeldText139
            return
        }
        let epoch139 = restoreEpoch139
        let generation139 = PersistenceStore.currentRestoreGeneration
        let originalFreeModels139 = settings.freeModels
        isRefreshingCatalog = true
        catalogStatus = nil
        defer { isRefreshingCatalog = false }

        var added = 0
        var existingIDs = Set(settings.freeModels.map { "\($0.providerName.lowercased()):\($0.model)" })

        // 1. Kilo Gateway /models
        if let kiloURL = URL(string: "https://api.kilo.ai/api/gateway/v1/models") {
            var req = URLRequest(url: kiloURL)
            req.timeoutInterval = 15
            // RONDE58_DNS_NO_DOUBLE_PREFLIGHT: gate publicOnly
            // tunggal di CappedNetwork; gagal DNS = skip katalog.
            if let (data, resp) = try? await CappedNetwork.data(for: req, maxBytes: min(CappedNetwork.modelsMaxBytes, 2_097_152), maxRedirectHops: 0, hostPolicy: .publicOnly),
               (200...299).contains((resp as? HTTPURLResponse)?.statusCode ?? 0),
               let obj = try? CappedJSON.parseObject(with: data) as? [String: Any],
               let arr = obj["data"] as? [[String: Any]] {
                // RONDE139_MODEL_RESTORE_GATE: katalog yang tiba
                // sesudah swap dibuang, salinan dikembalikan utuh.
                if restoreCrossed139(epoch: epoch139, generation: generation139) {
                    settings.freeModels = originalFreeModels139
                    catalogStatus = Self.restoreHeldText139
                    return
                }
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
            // RONDE58_DNS_NO_DOUBLE_PREFLIGHT: gate publicOnly
            // tunggal di CappedNetwork; gagal DNS = skip katalog.
            if let (data, resp) = try? await CappedNetwork.data(for: req, maxBytes: min(CappedNetwork.modelsMaxBytes, 2_097_152), maxRedirectHops: 0, hostPolicy: .publicOnly),
               (200...299).contains((resp as? HTTPURLResponse)?.statusCode ?? 0),
               let obj = try? CappedJSON.parseObject(with: data) as? [String: Any],
               let arr = obj["data"] as? [[String: Any]] {
                // RONDE139_MODEL_RESTORE_GATE: sejajar Kilo di atas.
                if restoreCrossed139(epoch: epoch139, generation: generation139) {
                    settings.freeModels = originalFreeModels139
                    catalogStatus = Self.restoreHeldText139
                    return
                }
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

        // RONDE139_MODEL_RESTORE_GATE: cek akhir menutup jalur
        // fetch gagal sesudah swap (append parsial Kilo dibatalkan).
        if restoreCrossed139(epoch: epoch139, generation: generation139) {
            settings.freeModels = originalFreeModels139
            catalogStatus = Self.restoreHeldText139
            return
        }
        settings.freeModels = ModelEndpointPolicy.sanitizedFreeCandidates(settings.freeModels)
        catalogStatus = added > 0
            ? "Berhasil memuat \(added) model gratis baru ke katalog."
            : "Katalog sudah mutakhir (\(settings.freeModels.count) model gratis terdaftar)."
    }

    // MARK: - Health Probe untuk Dashboard Kesehatan Provider (v3)

    /// ronde151: profil subagen dari penanda SOUL beku.
    nonisolated static func taskKindFromPrompt151(
        _ systemPrompt: String, needsVision: Bool,
        needsTools: Bool) -> String {
        if needsVision { return "vision" }
        for profile in ["coder", "browser", "researcher", "writer",
                        "data", "security"]
        where systemPrompt.contains("profil=\(profile)") {
            return AdaptiveModelRouter.taskKind(profileID: profile)
        }
        return needsTools ? "research" : "chat"
    }

    func probeProviderHealth(candidate: FreeModelCandidate) async -> (ok: Bool, latencyMs: Int, detail: String) {
        // RONDE139_MODEL_RESTORE_GATE: sejajar probeCandidate.
        guard !Self.restoreBlocked139 else {
            return (false, 0, Self.restoreHeldText139)
        }
        let epoch139 = restoreEpoch139
        let generation139 = PersistenceStore.currentRestoreGeneration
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
            // RONDE58_DNS_NO_DOUBLE_PREFLIGHT: gate publicOnly
            // tunggal di CappedNetwork di bawah.
            let (_, resp) = try await CappedNetwork.truncatedData(for: req, maxBytes: CappedNetwork.probeMaxBytes, maxRedirectHops: 0, hostPolicy: .publicOnly)
            let ms = Int(Date().timeIntervalSince(start) * 1000)
            // RONDE139_MODEL_RESTORE_GATE: hasil probe kesehatan
            // yang menyeberang swap tidak menulis state lama.
            if restoreCrossed139(epoch: epoch139, generation: generation139) {
                return (false, ms, Self.restoreHeldText139)
            }
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            if (200...299).contains(code) {
                var st = states[candidate.id] ?? CircuitState()
                st.lastProbeMs = ms
                states[candidate.id] = st
                ModelUsageStore.shared.recordOutcome151(
                    provider: candidate.providerName,
                    model: candidate.model, taskKind: "probe",
                    success: true, probeMs: ms,
                    generation139: generation139)
                return (true, ms, "HTTP \(code) OK")
            } else {
                recordFailure(for: candidate, error: LLMError(message: "HTTP \(code)", statusCode: code), taskKind151: "probe", probeMs: ms, generation139: generation139)
                return (false, ms, "HTTP \(code)")
            }
        } catch {
            let ms = Int(Date().timeIntervalSince(start) * 1000)
            // RONDE139_MODEL_RESTORE_GATE: kegagalan probe
            // kesehatan basi tidak memasang cooldown dunia baru.
            if restoreCrossed139(epoch: epoch139, generation: generation139) {
                return (false, ms, Self.restoreHeldText139)
            }
            recordFailure(for: candidate, error: error,
                          taskKind151: "probe", probeMs: ms,
                          generation139: generation139)
            return (false, ms, error.localizedDescription)
        }
    }
}
