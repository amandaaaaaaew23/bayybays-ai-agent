import Foundation

// MARK: - Ronde157 Multi-Engine Native iOS
//
// Mandat Bayu: satu ekosistem iOS aktif, empat engine native
// Swift yang benar-benar mengeksekusi komponen existing dengan
// fungsi berbeda, routing independen/kombinasi, gagal satu
// engine tidak melumpuhkan yang lain, tanpa VM/PC.
//
// Kejujuran label (wajib): DeepSeek Harness, Hermes Agent, dan
// Muse upstream TIDAK terpasang di iPhone dan kode pihak ketiga
// TIDAK dijalankan. Harness157/HermesMobile157/
// MuseCoordination157 adalah adapter native Swift yang
// mengikuti pola upstream (tool pipeline+session log DeepSeek;
// skill-memory-task Hermes; delegasi-evaluasi-orkestrasi Muse)
// membungkus komponen bays.Ai yang sudah nyata. Native Swift
// Core (CognitiveCore) tetap otak/kendali dan pemilih jalur
// eksekusi; MuseCoordination157 tidak mengambil otoritas.
// Secret hanya native: paket berlabel secret tidak pernah
// dirouting ke engine pola/remote mana pun.

enum EngineKind157: String, Codable, CaseIterable {
    case nativeCore = "native-core"
    case harness157 = "harness157"
    case hermesMobile157 = "hermes-mobile157"
    case museCoordination157 = "muse-coordination157"

    var label157: String {
        switch self {
        case .nativeCore:
            return "NativeCore (Swift, otak/kendali)"
        case .harness157:
            return "Harness157 (pola DeepSeek Harness, native Swift; upstream tidak terpasang)"
        case .hermesMobile157:
            return "HermesMobile157 (pola Hermes, native Swift; upstream tidak terpasang)"
        case .museCoordination157:
            return "MuseCoordination157 (pola Muse, native Swift; upstream tidak terpasang)"
        }
    }
    /// Kunci toggle UserDefaults; nativeCore tidak bisa dimatikan
    /// karena ia pemegang otoritas + fallback terakhir.
    var toggleKey157: String? {
        switch self {
        case .nativeCore: return nil
        case .harness157: return "bays_engine157_harness_enabled"
        case .hermesMobile157: return "bays_engine157_hermes_enabled"
        case .museCoordination157: return "bays_engine157_muse_enabled"
        }
    }
}

enum EngineTaskKind157: String, Codable {
    case chat, research, browser, coding, toolPipeline
    case memory, skill, taskLifecycle
    case delegation, evaluation, orchestration
}

enum EngineStatus157: String, Codable {
    case succeeded, failed, authRequired, clarification
    case unavailable
}

/// Kontrak paket tugas antar-engine. Konteks selalu teredaksi +
/// terpotong di konstruktor paket (secret mentah tidak menyeberang
/// antar-engine), kriteria + jumlah item eksplisit agar verifier
/// bisa memeriksa hasil, bukan menebak.
struct EnginePacket157 {
    var id: String = UUID().uuidString
    var taskKind: EngineTaskKind157
    var goal: String
    var criteria: [String] = []
    var context: String = ""
    var privacy: PrivacyLevel = .personal
    var nodeID: String? = nil
    var profile: String = ""
    var allowedTools: [String] = []
    var toolCalls: [(name: String, argumentsJSON: String)] = []
    var requestedCount: Int? = nil
    var requestedEngine: EngineKind157? = nil
    var operation: String = "execute"

    /// RONDE158: redaksi SEBELUM cap (secret menyeberangi batas
    /// cap tidak bocor sebagian) + sensor nilai sentinel
    /// terdaftar. Placeholder {{SECRET:nama}} lolos apa adanya:
    /// itu surrogate sah, bukan nilai secret.
    static func redact158(_ text: String, cap: Int) -> String {
        String(PhysicalAndSecurityGovernor.redact(
            LocalSentinel.censor(text)).prefix(cap))
    }
    /// RONDE158: redaksi JSON rekursif (kunci + nilai string di
    /// objek/array bersarang); JSON rusak diredaksi sebagai teks
    /// mentah. Sentinel placeholder di nilai tetap lolos.
    static func redactJSON158(_ json: String, cap: Int) -> String {
        func walk(_ value: Any) -> Any {
            switch value {
            case let dict as [String: Any]:
                var out: [String: Any] = [:]
                for (k, v) in dict {
                    out[redact158(k, cap: 256)] = walk(v)
                }
                return out
            case let arr as [Any]:
                return arr.map(walk)
            case let str as String:
                return redact158(str, cap: 4_000)
            default:
                return value
            }
        }
        // CappedJSON (depth/size guard) + SafeJSON103, bukan
        // JSONSerialization langsung (gate ronde17/103).
        if let data = json.data(using: .utf8),
           let obj = try? CappedJSON.parseObject(
               with: data, options: [.allowFragments]),
           let cleanData = try? SafeJSON103.data(
               withJSONObject: walk(obj),
               options: [.sortedKeys]),
           let clean = String(data: cleanData, encoding: .utf8) {
            return String(clean.prefix(cap))
        }
        return redact158(json, cap: cap)
    }
    /// RONDE158: SEMUA field teks paket asli (deteksi sebelum
    /// redaksi; sanitized157 lama hanya goal/context/criteria
    /// sehingga secret di id/node/profile/operation/
    /// allowedTools/toolCalls menyeberang utuh).
    var allFieldTexts158: [String] {
        [id, goal, context, nodeID ?? "", profile, operation]
            + criteria + allowedTools
            + toolCalls.flatMap { [$0.name, $0.argumentsJSON] }
    }
    static func textHasSecret158(_ text: String) -> Bool {
        PhysicalAndSecurityGovernor.containsRawSecret(text)
            || LocalSentinel.censor(text) != text
    }
    var containsSecret158: Bool {
        privacy == .secret
            || allFieldTexts158.contains {
                Self.textHasSecret158($0)
            }
    }
    var toolCallsContainSecret158: Bool {
        toolCalls.contains {
            Self.textHasSecret158($0.name)
                || Self.textHasSecret158($0.argumentsJSON)
        }
    }
    /// RONDE158: sanitasi SEMUA field, bukan hanya
    /// goal/context/criteria.
    var sanitized157: EnginePacket157 {
        var p = self
        p.id = Self.redact158(id, cap: 128)
        p.goal = Self.redact158(goal, cap: 1_200)
        p.context = Self.redact158(context, cap: 4_000)
        p.criteria = criteria.prefix(32).map {
            Self.redact158($0, cap: 300)
        }
        p.nodeID = nodeID.map { Self.redact158($0, cap: 128) }
        p.profile = Self.redact158(profile, cap: 64)
        p.operation = Self.redact158(operation, cap: 64)
        p.allowedTools = allowedTools.prefix(64).map {
            Self.redact158($0, cap: 128)
        }
        p.toolCalls = toolCalls.prefix(32).map {
            (name: Self.redact158($0.name, cap: 128),
             argumentsJSON: Self.redactJSON158(
                $0.argumentsJSON, cap: 12_000))
        }
        return p
    }
}

struct EngineResult157 {
    var engine: EngineKind157
    var status: EngineStatus157
    var text: String
    var evidence: String = ""
    var toolNames: [String] = []
    var fellBackFrom: [EngineKind157] = []
    var durationMs: Int = 0
    var ok: Bool { status == .succeeded }
    /// AUTH_REQUIRED/klarifikasi adalah terminal jujur: fallback
    /// engine lain tidak boleh menutupinya jadi sukses palsu.
    var isTerminalHonest157: Bool {
        status == .authRequired || status == .clarification
    }
}

// MARK: - Health + circuit breaker per engine

struct EngineHealth157: Codable, Equatable {
    var successes: Int = 0
    var failures: Int = 0
    var consecutiveFailures: Int = 0
    var lastError: String = ""
    var lastOkMs: Int = 0
    var circuitOpenedMs: Int = 0
}

/// Health persisten UserDefaults (tanpa UI besar: dibaca status
/// tool + terminal agent). Circuit terbuka sesudah 3 gagal
/// beruntun selama 60 dtk, lalu half-open: satu percobaan
/// berikutnya menentukan tutup/buka lagi. Engine lain tidak
/// ikut lumpuh (isolasi per engine).
final class EngineHealthStore157 {
    static let shared = EngineHealthStore157()
    static let failureThreshold157 = 3
    static let circuitCooldownMs157 = 60_000
    private let lock = NSLock()
    private let defaultsKey = "bays_engine157_health"
    private var health: [String: EngineHealth157] = [:]

    init() {
        if let data = UserDefaults.standard.data(forKey: defaultsKey),
           let decoded = try? CappedJSON.decode(
               [String: EngineHealth157].self, from: data) {
            health = decoded
        }
    }

    func isEnabled(_ kind: EngineKind157) -> Bool {
        guard let key = kind.toggleKey157 else { return true }
        // Default aktif; toggle hanya mematikan bila eksplisit false.
        return UserDefaults.standard.object(forKey: key) as? Bool ?? true
    }
    func setEnabled(_ kind: EngineKind157, _ enabled: Bool) {
        guard let key = kind.toggleKey157 else { return }
        UserDefaults.standard.set(enabled, forKey: key)
    }
    func snapshot(_ kind: EngineKind157) -> EngineHealth157 {
        lock.lock(); defer { lock.unlock() }
        return health[kind.rawValue] ?? EngineHealth157()
    }
    func circuitOpen(_ kind: EngineKind157, nowMs: Int) -> Bool {
        if kind == .nativeCore { return false }
        let h = snapshot(kind)
        return h.circuitOpenedMs > 0
            && nowMs - h.circuitOpenedMs
                < Self.circuitCooldownMs157
    }
    func record(_ kind: EngineKind157, result: EngineResult157,
                nowMs: Int) {
        lock.lock(); defer { lock.unlock() }
        var h = health[kind.rawValue] ?? EngineHealth157()
        if result.ok {
            h.successes += 1
            h.consecutiveFailures = 0
            h.circuitOpenedMs = 0
            h.lastOkMs = nowMs
        } else if !result.isTerminalHonest157 {
            h.failures += 1
            h.consecutiveFailures += 1
            h.lastError = EnginePacket157.redact158(
                result.text, cap: 200)
            if h.consecutiveFailures >= Self.failureThreshold157 {
                h.circuitOpenedMs = nowMs
            }
        }
        health[kind.rawValue] = h
        if let data = try? JSONEncoder().encode(health) {
            UserDefaults.standard.set(data, forKey: defaultsKey)
        }
    }
    func statusText157(nowMs: Int) -> String {
        EngineKind157.allCases.map { kind in
            let h = snapshot(kind)
            let state = !isEnabled(kind) ? "nonaktif(toggle)"
                : circuitOpen(kind, nowMs: nowMs)
                    ? "circuit-terbuka" : "aktif"
            return "\(kind.rawValue): \(state) "
                + "sukses=\(h.successes) gagal=\(h.failures) "
                + "beruntun=\(h.consecutiveFailures)"
                + (h.lastError.isEmpty ? ""
                    : " errorTerakhir=\(h.lastError)")
        }.joined(separator: "\n")
    }
}

// MARK: - EngineRouter157 (keputusan Native Core)

enum EngineRouter157 {
    /// Rantai fallback per tugas/node. Secret -> native saja.
    /// Engine nonaktif/circuit-terbuka dilewati; nativeCore
    /// selalu ekor rantai agar satu engine gagal tidak
    /// melumpuhkan tugas. Permintaan eksplisit user dihormati
    /// selama engine-nya sehat, tetapi tidak pernah mengalahkan
    /// aturan secret.
    static func chain(packet: EnginePacket157,
                      store: EngineHealthStore157 = .shared,
                      nowMs: Int) -> [EngineKind157] {
        // RONDE158: deteksi paket ASLI semua field sebelum
        // redaksi memaksa native (secret di field mana pun).
        if packet.containsSecret158 {
            return [.nativeCore]
        }
        var preferred: [EngineKind157]
        switch packet.taskKind {
        case .memory, .skill, .taskLifecycle:
            preferred = [.hermesMobile157, .nativeCore]
        case .toolPipeline, .coding, .browser, .research:
            preferred = [.harness157, .nativeCore]
        case .delegation, .evaluation, .orchestration:
            preferred = [.museCoordination157, .harness157,
                         .nativeCore]
        case .chat:
            preferred = [.nativeCore]
        }
        if let requested = packet.requestedEngine,
           requested != .nativeCore {
            preferred = [requested]
                + preferred.filter { $0 != requested }
        }
        var out: [EngineKind157] = []
        for kind in preferred {
            if kind == .nativeCore {
                if !out.contains(kind) { out.append(kind) }
                continue
            }
            if store.isEnabled(kind)
                && !store.circuitOpen(kind, nowMs: nowMs)
                && !out.contains(kind) {
                out.append(kind)
            }
        }
        if !out.contains(.nativeCore) { out.append(.nativeCore) }
        return out
    }

    /// Eksekusi rantai dengan isolasi kegagalan: engine gagal ->
    /// catat health -> engine berikutnya; hasil akhir menyebut
    /// fellBackFrom apa adanya. Executor disuntik pemanggil
    /// (AppStore) agar engine membungkus komponen nyata tanpa
    /// sirkularitas; executor yang tidak disediakan = unavailable
    /// jujur, bukan sukses karangan.
    static func execute(
        packet: EnginePacket157,
        store: EngineHealthStore157 = .shared,
        executors: [EngineKind157:
            (EnginePacket157) async -> EngineResult157]
    ) async -> EngineResult157 {
        // RONDE158: deteksi pada paket ASLI sebelum redaksi.
        // Secret mentah di toolCalls = BLOCKED, 0 eksekusi di
        // engine mana pun (termasuk native); jalur sah adalah
        // placeholder sentinel yang disuntik Keychain di
        // request keluar, bukan nilai di paket antar-engine.
        if packet.toolCallsContainSecret158 {
            return EngineResult157(
                engine: .nativeCore, status: .failed,
                text: "ENGINE158_TOOLCALL_SECRET_BLOCKED: "
                    + "tool call berisi secret mentah; "
                    + "0 tool dieksekusi. Pakai placeholder "
                    + "sentinel {{ SECRET : nama }} agar nilai "
                    + "disuntik dari Keychain, jangan taruh "
                    + "nilai secret di argumen tool.",
                evidence: "deteksi semua field paket asli "
                    + "sebelum redaksi (ronde158)")
        }
        var clean = packet.sanitized157
        if packet.containsSecret158 {
            // Secret di field non-toolCall: paksa native saja,
            // paket yang menyeberang sudah teredaksi penuh.
            clean.privacy = .secret
        }
        let nowMs = Int(Date().timeIntervalSince1970 * 1_000)
        let chain = chain(packet: clean, store: store, nowMs: nowMs)
        var fellBack: [EngineKind157] = []
        var last: EngineResult157?
        for kind in chain {
            if Task.isCancelled {
                return EngineResult157(
                    engine: kind, status: .failed,
                    text: "Dibatalkan sebelum engine \(kind.rawValue) selesai.",
                    fellBackFrom: fellBack)
            }
            guard let executor = executors[kind] else {
                let missing = EngineResult157(
                    engine: kind, status: .unavailable,
                    text: "ENGINE_UNAVAILABLE157: executor \(kind.rawValue) tidak disediakan pemanggil.")
                store.record(kind, result: missing, nowMs: nowMs)
                fellBack.append(kind)
                last = missing
                continue
            }
            let started = Date()
            var result = await executor(clean)
            result.durationMs = Int(
                Date().timeIntervalSince(started) * 1_000)
            result.fellBackFrom = fellBack
            // RONDE158: hasil/log diredaksi SEBELUM cap di
            // semua permukaan keluar router.
            result.text = EnginePacket157.redact158(
                result.text, cap: 12_000)
            result.evidence = EnginePacket157.redact158(
                result.evidence, cap: 24_000)
            result.toolNames = result.toolNames.map {
                EnginePacket157.redact158($0, cap: 128)
            }
            // RONDE158: fallback gagal terlihat di teks hasil,
            // bukan hanya metadata fellBackFrom.
            if !fellBack.isEmpty {
                result.text += "\n[fallback158: engine "
                    + "sebelumnya gagal/tidak tersedia: "
                    + fellBack.map(\.rawValue)
                        .joined(separator: ", ")
                    + "; hasil akhir dari \(kind.rawValue) "
                    + "status \(result.status.rawValue)]"
            }
            store.record(kind, result: result, nowMs: nowMs)
            if result.ok || result.isTerminalHonest157 {
                return result
            }
            fellBack.append(kind)
            last = result
        }
        return last ?? EngineResult157(
            engine: .nativeCore, status: .failed,
            text: "ENGINE_CHAIN_EMPTY157: tidak ada engine yang bisa dieksekusi.",
            fellBackFrom: fellBack)
    }
}

// MARK: - Engine 1: NativeCore157 (otak/kendali)

/// Membungkus CognitiveCore (assess), EvidenceVerifier (verify),
/// NativeExecutionRuntime152 (status/checkpoint/echo) dan
/// UnifiedSync152. Ini pemilih jalur + penilai akhir; engine
/// pola lain bekerja di bawah keputusannya.
enum NativeCore157 {
    static func execute(packet: EnginePacket157) async
        -> EngineResult157 {
        switch packet.operation.lowercased() {
        case "status", "health", "discover":
            let nowMs = Int(Date().timeIntervalSince1970 * 1_000)
            return EngineResult157(
                engine: .nativeCore, status: .succeeded,
                text: "Multi-engine157 native iOS (tanpa VM/PC; "
                    + "upstream DeepSeek/Hermes/Muse tidak terpasang):\n"
                    + EngineHealthStore157.shared
                        .statusText157(nowMs: nowMs),
                evidence: "health store lokal")
        case "assess":
            let a = CognitiveCore.assess(goal: packet.goal)
            return EngineResult157(
                engine: .nativeCore, status: .succeeded,
                text: "kompleksitas \(a.complexity)/5 strategi "
                    + "\(a.strategy.rawValue) rencana "
                    + "\(a.plan.count) node (\(a.rationale))",
                evidence: a.criteria.joined(separator: "; "))
        case "verify":
            let verdict = EvidenceVerifier.verify(
                criteria: packet.criteria.isEmpty
                    ? ["evidence sumber"] : packet.criteria,
                evidence: packet.context,
                finalAnswer: packet.goal,
                toolsUsed: packet.allowedTools)
            return EngineResult157(
                engine: .nativeCore,
                status: verdict.passed ? .succeeded : .failed,
                text: verdict.passed
                    ? "EvidenceVerifier lulus (skor \(verdict.score))"
                    : "EvidenceVerifier gagal: "
                        + verdict.issues.joined(separator: "; "),
                evidence: packet.context)
        case "checkpoint", "echo":
            let outcome = await NativeExecutionRuntime152().execute(
                operation: packet.operation, prompt: packet.goal,
                taskID: packet.nodeID ?? packet.id)
            return EngineResult157(
                engine: .nativeCore,
                status: outcome.ok ? .succeeded : .failed,
                text: outcome.text, evidence: "native runtime152")
        case "execute", "run", "chat", "task", "":
            // RONDE158: execute generik BUKAN assess. NativeCore
            // tidak mengeksekusi tugas/model/tool sendiri di
            // jalur ini; mengklaim succeeded dari penilaian
            // saja adalah sukses palsu yang menutupi fallback
            // engine lain yang gagal. Jujur unavailable +
            // penilaian sebagai evidence, bukan hasil tugas.
            let a = CognitiveCore.assess(goal: packet.goal)
            return EngineResult157(
                engine: .nativeCore, status: .unavailable,
                text: "NATIVECORE158_EXECUTE_UNAVAILABLE: "
                    + "NativeCore tidak mengeksekusi tugas "
                    + "generik \(packet.taskKind.rawValue) "
                    + "sendiri (penilaian saja: kompleksitas "
                    + "\(a.complexity)/5 strategi "
                    + "\(a.strategy.rawValue)). Pakai "
                    + "operation=assess eksplisit untuk "
                    + "penilaian, atau engine executor "
                    + "harness/hermes/muse, atau executor "
                    + "graf/legacy agentLoop untuk eksekusi.",
                evidence: a.criteria.joined(separator: "; "))
        default:
            // RONDE158: operation tak dikenal = failed jujur,
            // bukan assess terselubung berstatus succeeded.
            return EngineResult157(
                engine: .nativeCore, status: .failed,
                text: "NATIVECORE158_UNKNOWN_OPERATION: "
                    + "operation '\(packet.operation)' tidak "
                    + "dikenal NativeCore. Dikenal: status, "
                    + "health, discover, assess, verify, "
                    + "checkpoint, echo; execute generik = "
                    + "unavailable (bukan assess).",
                evidence: "operation tidak dikenal ronde158")
        }
    }
}

// MARK: - Engine 2: Harness157 (pola DeepSeek Harness)

/// Tool pipeline native: validasi registry + capability policy
/// sebelum dispatch, batch parallelSafe konkuren vs resource
/// eksklusif serial (WavePlanner151/ParallelScheduler153),
/// session log teredaksi ke UnifiedSync domain harness-session.
/// Tool executor disuntik AppStore (executeSingleToolDirect,
/// semua gate approval/privasi existing tetap berlaku).
enum Harness157 {
    static func execute(
        packet: EnginePacket157,
        toolExecutor: @escaping @Sendable (String, String) async
            -> (String, Bool)
    ) async -> EngineResult157 {
        let sessionID = "harness157-\(packet.id)"
        func logSession(_ phase: String, _ detail: String) {
            UnifiedSync152.shared.apply(SyncRecord152(
                id: "\(sessionID)-\(phase)", domain: "harness-session",
                version: 1, origin: "harness157",
                updatedAtMs: Int(Date().timeIntervalSince1970 * 1_000),
                // RONDE158: redaksi sebelum cap di log sesi.
                payload: EnginePacket157.redact158(
                    detail, cap: 1_000),
                idempotencyKey: "\(sessionID)-\(phase)-"
                    + StableHash153.sha256(detail).prefix(16)))
        }
        logSession("mulai", "tugas \(packet.taskKind.rawValue) "
            + "node \(packet.nodeID ?? "-") tool "
            + "\(packet.toolCalls.map(\.name).joined(separator: ","))")
        // RONDE158 pertahanan berlapis (router juga memblokir):
        // secret mentah di toolCalls = BLOCKED 0 eksekusi,
        // walau Harness dipanggil langsung tanpa router.
        if packet.toolCallsContainSecret158 {
            logSession("blocked-secret",
                "ENGINE158_TOOLCALL_SECRET_BLOCKED 0 eksekusi")
            return EngineResult157(
                engine: .harness157, status: .failed,
                text: "ENGINE158_TOOLCALL_SECRET_BLOCKED: "
                    + "tool call berisi secret mentah; "
                    + "0 tool dieksekusi.",
                evidence: "blokir sebelum dispatch ronde158")
        }
        guard !packet.toolCalls.isEmpty else {
            // Tanpa tool call eksplisit: pipeline menyiapkan
            // rencana batch dari tool yang ditawarkan node ini.
            let offered = packet.allowedTools.isEmpty
                ? ToolCapabilityRegistry151.parallelResearchTools
                : packet.allowedTools
            let resource = ToolCapabilityRegistry151
                .nodeResource(offeredTools: offered)
            logSession("rencana", "resource \(resource) tool "
                + offered.joined(separator: ","))
            // RONDE158: tanpa tool call, execute generik tidak
            // mengeksekusi apa pun = unavailable jujur (bukan
            // succeeded "pipeline siap" yang menutupi fallback
            // gagal). Status/health/plan eksplisit boleh sukses
            // melaporkan kesiapan pipeline.
            let planOnly158 = ["status", "health", "discover",
                               "plan", "rencana"].contains(
                packet.operation.lowercased())
            return EngineResult157(
                engine: .harness157,
                status: planOnly158 ? .succeeded : .unavailable,
                text: (planOnly158
                    ? "Harness157 pipeline siap: resource "
                    : "HARNESS158_NO_TOOLCALLS: tidak ada "
                        + "tool call eksplisit untuk "
                        + "dieksekusi; pipeline siap resource ")
                    + "\(resource), tool ditawarkan "
                    + "\(offered.joined(separator: ", ")); "
                    + "session log \(sessionID)."
                    + (planOnly158 ? ""
                        : " Ini bukan eksekusi tugas."),
                evidence: "registry151 resource=\(resource)",
                toolNames: offered)
        }
        // Validasi sebelum dispatch: tool tak dikenal / di luar
        // allowlist node / argumen rusak = gagal jujur 0 eksekusi.
        let known = Set(ToolCapabilityRegistry151.table.keys)
        for call in packet.toolCalls {
            if let err = ToolRegistryValidator.validate(
                name: call.name, argumentsJSON: call.argumentsJSON,
                knownTools: known) {
                logSession("validasi-gagal", err)
                return EngineResult157(
                    engine: .harness157, status: .failed,
                    text: "HARNESS157_TOOL_INVALID: \(err)",
                    evidence: "validasi registry sebelum dispatch")
            }
            if !packet.allowedTools.isEmpty,
               !packet.allowedTools.contains(call.name) {
                return EngineResult157(
                    engine: .harness157, status: .failed,
                    text: "HARNESS157_TOOL_OUT_OF_SCOPE: \(call.name) "
                        + "di luar allowlist node.",
                    evidence: "allowlist node ditegakkan pipeline")
            }
            if CapabilityPolicy.isDenied(
                profileID: packet.profile.isEmpty
                    ? "researcher" : packet.profile,
                tool: call.name) {
                return EngineResult157(
                    engine: .harness157, status: .failed,
                    text: "HARNESS157_TOOL_DENIED: \(call.name) "
                        + "di luar kewenangan profil.",
                    evidence: "capability policy registry151")
            }
        }
        let jobs = packet.toolCalls.enumerated().map { idx, call in
            ParallelScheduler153.Job(
                id: "tool-\(idx)-\(call.name)", dependsOn: [],
                resource: ToolCapabilityRegistry151
                    .capability(for: call.name).parallelSafe
                    ? "parallel"
                    : ToolCapabilityRegistry151
                        .capability(for: call.name).resource)
        }
        let calls = packet.toolCalls
        let outcomes = await ParallelScheduler153.run(
            jobs: jobs, maxParallel: 3) { job in
                guard let idx = Int(job.id.split(separator: "-")
                    .dropFirst().first ?? ""),
                      calls.indices.contains(idx) else {
                    return ParallelScheduler153.Outcome(
                        id: job.id, ok: false, text: "job tidak dikenal")
                }
                let (out, isError) = await toolExecutor(
                    calls[idx].name, calls[idx].argumentsJSON)
                // RONDE158: redaksi hasil tool sebelum cap.
                return ParallelScheduler153.Outcome(
                    id: job.id, ok: !isError,
                    text: EnginePacket157.redact158(
                        out, cap: 12_000))
            }
        let allOK = outcomes.allSatisfy(\.ok)
        let evidence = outcomes.map {
            "\($0.id): \($0.ok ? "ok" : "gagal") \($0.text)"
        }.joined(separator: "\n")
        logSession("selesai", evidence)
        // RONDE158: auth dinilai per hasil tool dengan nama
        // tool-nya (hasil web_search yang menyebut "sign in"
        // bukan blocker login; login browser asli = auth).
        let authOutcome158 = outcomes.enumerated().contains {
            idx, outcome in
            packet.toolCalls.indices.contains(idx)
                && AuthGate157.isAuthRequired(
                    outcome.text,
                    toolNames: [packet.toolCalls[idx].name])
        }
        if authOutcome158 {
            return EngineResult157(
                engine: .harness157, status: .authRequired,
                text: AuthGate157.finalText(
                    label: "Halaman tujuan", url: ""),
                evidence: evidence,
                toolNames: packet.toolCalls.map(\.name))
        }
        return EngineResult157(
            engine: .harness157,
            status: allOK ? .succeeded : .failed,
            text: allOK
                ? "Harness157 pipeline selesai \(outcomes.count) tool; session log \(sessionID)."
                : "Harness157 pipeline sebagian gagal: "
                    + outcomes.filter { !$0.ok }.map(\.id)
                        .joined(separator: ", "),
            evidence: evidence,
            toolNames: packet.toolCalls.map(\.name))
    }
}

// MARK: - Engine 3: HermesMobile157 (pola Hermes)

/// Skill-memory-task native: pencocokan skill katalog Hermes
/// 40 entri + skill aktif user, recall memori satu logical
/// memory berprivasi, dan pencatatan task lifecycle/checkpoint.
/// Bukan placeholder: hasil dipakai agentLoop sebagai konteks
/// skill+recall dan status tugas yang bisa dilanjutkan.
enum HermesMobile157 {
    static func execute(packet: EnginePacket157,
                        activeSkills: [AgentSkill]) async
        -> EngineResult157 {
        // RONDE158: operation tak dikenal = failed jujur.
        guard ["execute", "status", "health", "discover",
               "memory", "skill", "task", "recall", ""]
            .contains(packet.operation.lowercased()) else {
            return EngineResult157(
                engine: .hermesMobile157, status: .failed,
                text: "HERMES158_UNKNOWN_OPERATION: operation "
                    + "'\(packet.operation)' tidak dikenal "
                    + "HermesMobile157.",
                evidence: "operation tidak dikenal ronde158")
        }
        let catalogSkills = HermesSkillCatalog.entries
            .map { $0.makeSkill() }
        let relevantCatalog = SkillForgeEngine.relevantSkills151(
            catalogSkills, query: packet.goal, limit: 3)
        let relevantActive = SkillForgeEngine.relevantSkills151(
            activeSkills, query: packet.goal, limit: 3)
        let recalled = packet.privacy == .secret ? []
            : UnifiedSync152.shared.recallMemory154(
                query: packet.goal, excluding: [],
                chatPrivacy: packet.privacy)
        let taskID = "hermes157-\(packet.id)"
        UnifiedSync152.shared.apply(SyncRecord152(
            id: taskID, domain: "task", version: 1,
            origin: "hermes-mobile157",
            updatedAtMs: Int(Date().timeIntervalSince1970 * 1_000),
            // RONDE158: redaksi sebelum cap.
            payload: EnginePacket157.redact158(
                "\(packet.taskKind.rawValue)|" + packet.goal,
                cap: 300),
            idempotencyKey: taskID + "-"
                + StableHash153.sha256(packet.goal).prefix(16)))
        let skillNames = (relevantActive + relevantCatalog)
            .map(\.name)
        var lines = [
            "HermesMobile157: skill relevan "
                + (skillNames.isEmpty ? "(tidak ada)"
                    : skillNames.joined(separator: ", ")),
            "recall memori: \(recalled.count) item berprivasi "
                + "\(packet.privacy.rawValue)",
            "task tercatat: \(taskID)",
        ]
        if !recalled.isEmpty {
            lines.append(recalled.map { "- \($0)" }
                .joined(separator: "\n"))
        }
        return EngineResult157(
            engine: .hermesMobile157, status: .succeeded,
            text: lines.joined(separator: "\n"),
            evidence: "katalog skill \(catalogSkills.count) entri; "
                + "recall \(recalled.count); task \(taskID)",
            toolNames: ["memory"])
    }
}

// MARK: - Engine 4: MuseCoordination157 (pola Muse)

/// Koordinasi delegasi/komunikasi/evaluasi/orkestrasi tanpa
/// mengambil otoritas: menyusun paket delegasi per node rencana
/// CognitiveCore (ContextPackageBuilder), mengevaluasi hasil
/// terhadap kriteria (EvidenceVerifier), dan melaporkan verdict
/// ke Native Core yang memutuskan. Tidak mengeksekusi tool
/// mutasi dan tidak menandatangani apa pun.
enum MuseCoordination157 {
    static func execute(packet: EnginePacket157) async
        -> EngineResult157 {
        switch packet.operation.lowercased() {
        case "evaluate", "evaluasi":
            let verdict = EvidenceVerifier.verify(
                criteria: packet.criteria.isEmpty
                    ? ["evidence sumber"] : packet.criteria,
                evidence: packet.context,
                finalAnswer: packet.goal,
                toolsUsed: packet.allowedTools)
            return EngineResult157(
                engine: .museCoordination157,
                status: verdict.passed ? .succeeded : .failed,
                text: "Evaluasi MuseCoordination157: "
                    + (verdict.passed
                        ? "lulus (skor \(verdict.score))"
                        : "gagal: " + verdict.issues
                            .joined(separator: "; "))
                    + ". Keputusan akhir tetap Native Core.",
                evidence: packet.context)
        case "execute", "orchestrate", "orkestrasi",
             "delegate", "delegasi", "plan", "status",
             "health", "discover", "":
            let assessment = CognitiveCore.assess(goal: packet.goal)
            let nodes = assessment.plan.isEmpty
                ? [CognitivePlanNode(
                    id: "main", title: "Tugas", profile: "researcher",
                    task: packet.goal,
                    acceptance: assessment.criteria
                        .joined(separator: "; "))]
                : assessment.plan
            let delegations = nodes.map { node in
                let pkg = ContextPackageBuilder.build(
                    goal: packet.goal, task: node.task,
                    history: [], memories: [], skills: [],
                    priorResults: packet.context.isEmpty
                        ? [] : [packet.context])
                return "- node \(node.id) [\(node.profile)] "
                    + "dependensi=\(node.dependsOn.isEmpty ? "-" : node.dependsOn.joined(separator: ",")) "
                    + "paket=\(pkg.count) char acceptance=\(node.acceptance)"
            }
            return EngineResult157(
                engine: .museCoordination157, status: .succeeded,
                text: "Orkestrasi MuseCoordination157 "
                    + "(\(nodes.count) node delegasi, otoritas "
                    + "keputusan tetap Native Core):\n"
                    + delegations.joined(separator: "\n"),
                evidence: "rencana CognitiveCore strategi "
                    + assessment.strategy.rawValue)
        default:
            // RONDE158: operation tak dikenal = failed jujur,
            // bukan orkestrasi terselubung.
            return EngineResult157(
                engine: .museCoordination157, status: .failed,
                text: "MUSE158_UNKNOWN_OPERATION: operation "
                    + "'\(packet.operation)' tidak dikenal "
                    + "MuseCoordination157. Dikenal: execute, "
                    + "orchestrate, delegate, evaluate, status.",
                evidence: "operation tidak dikenal ronde158")
        }
    }
}

// MARK: - Defect157 deterministik (acceptance ronde156)

// Defect 3 + RONDE158: prompt ambigu "Perbaiki itu" di chat baru melenceng
// ke berita lama (6 tool, 64,8 dtk). Klarifikasi deterministik
// SEBELUM tool/model bila referen deiktik tidak ada di chat ini.
enum Ambiguity157 {
    static let actionVerbs157: Set<String> = [
        "perbaiki", "baiki", "ubah", "ganti", "hapus", "lanjutkan",
        "kerjakan", "selesaikan", "fix", "edit", "update",
        "tambahkan", "kurangi", "pindahkan", "kirimkan",
    ]
    static let deictic157: Set<String> = [
        "itu", "ini", "tersebut", "dia", "tadi", "sebelumnya",
    ]
    static let filler157: Set<String> = [
        "tolong", "dong", "ya", "please", "sekarang", "lagi",
        "juga", "saja", "aja", "deh", "kok", "sih",
    ]
    // RONDE158: sapaan/basa-basi bukan referen, seberapa pun
    // panjangnya ("halo selamat pagi apa kabar hari ini"
    // >=12 char lolos gate lama dan membatalkan klarifikasi).
    static let greeting158: Set<String> = [
        "halo", "hai", "hello", "hi", "hei", "pagi", "siang",
        "sore", "malam", "selamat", "assalamualaikum", "apa",
        "kabar", "terima", "kasih", "makasih", "thanks", "ok",
        "oke", "siap", "baik", "mantap", "bagus", "keren",
    ]
    static let stop158: Set<String> = [
        "yang", "dan", "di", "ke", "dari", "untuk", "pada",
        "dengan", "adalah", "atau", "juga", "saya", "aku",
        "kamu", "bisa", "ada", "tidak", "the", "and", "for",
        "with", "ini", "itu", "tadi", "sebelumnya", "tersebut",
    ]
    /// RONDE158: identifier pendek sah sebagai referen walau
    /// <12 char: kode huruf+angka (BAYS157, ZEBRA-158), nama
    /// file (AppStore.swift), path/underscore, kutipan.
    static func hasIdentifier158(_ text: String) -> Bool {
        if text.contains("\"") || text.contains("`") {
            return true
        }
        for raw in text.split(whereSeparator: {
            $0.isWhitespace || $0 == "," || $0 == ";"
        }) {
            let tok = String(raw).trimmingCharacters(
                in: CharacterSet(charactersIn: "()[]{}<>"))
            let hasLetter = tok.contains { $0.isLetter }
            let hasDigit = tok.contains { $0.isNumber }
            if hasLetter && hasDigit { return true }
            if hasLetter && (tok.contains(".")
                || tok.contains("_") || tok.contains("/")) {
                return true
            }
        }
        return false
    }
    /// RONDE158: pesan prior substantif = role user/assistant,
    /// bukan error, bukan klarifikasi ambigu kita sendiri,
    /// bukan sapaan, dan memuat identifier atau >=3 token isi.
    /// Panjang char saja (>=12 lama) tidak cukup: error panjang
    /// dan sapaan panjang bukan referen; "ZEBRA-158" pendek
    /// adalah referen.
    static func isSubstantiveReferent158(
        role: String, text: String, isError: Bool) -> Bool {
        guard role == "user" || role == "assistant" else {
            return false
        }
        if isError { return false }
        let trimmed = text.trimmingCharacters(
            in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return false }
        // Klarifikasi ambigu kita sendiri bukan referen.
        if trimmed.hasPrefix("Maksudmu yang mana?") {
            return false
        }
        let toks = IntentClassifier.tokens(trimmed.lowercased())
        let content = toks.filter {
            !stop158.contains($0) && !filler157.contains($0)
                && !greeting158.contains($0)
                && !actionVerbs157.contains($0)
        }
        if content.isEmpty { return false }
        if hasIdentifier158(trimmed) { return true }
        return content.count >= 3
    }
    /// Teks klarifikasi bila ambigu, nil bila boleh jalan.
    /// RONDE158: prior membawa role+isError; referen harus
    /// substantif relevan (lihat isSubstantiveReferent158),
    /// identifier pendek di prompt sendiri = objek konkret,
    /// instruksi eksplisit lanjut konteks = referen sah.
    static func clarification(
        prompt: String,
        prior: [(role: String, text: String, isError: Bool)]
    ) -> String? {
        let lower = prompt.lowercased()
        // Eksplisit lanjut konteks: user menegaskan konteks
        // sebelumnya yang dimaksud; gate tidak membajaknya.
        let explicitContinue158 = [
            "lanjutkan yang tadi", "lanjut yang tadi",
            "teruskan yang tadi", "lanjutkan konteks",
            "sesuai konteks sebelumnya",
            "seperti konteks sebelumnya",
            "konteks sebelumnya saja", "yang sebelumnya saja",
        ]
        if explicitContinue158.contains(where: {
            lower.contains($0)
        }) { return nil }
        let toks = IntentClassifier.tokens(lower)
        guard toks.count <= 6,
              toks.contains(where: { actionVerbs157.contains($0) }),
              toks.contains(where: { deictic157.contains($0) })
        else { return nil }
        let content = toks.filter {
            !actionVerbs157.contains($0) && !deictic157.contains($0)
                && !filler157.contains($0)
        }
        guard content.count <= 1 else { return nil }
        // Identifier pendek di prompt = objek konkret sah.
        if hasIdentifier158(prompt) { return nil }
        let hasReferent = prior.contains {
            isSubstantiveReferent158(
                role: $0.role, text: $0.text, isError: $0.isError)
        }
        guard !hasReferent else { return nil }
        return "Maksudmu yang mana? Di chat ini belum ada "
            + "konteks sebelumnya, jadi \"\(prompt.trimmingCharacters(in: .whitespacesAndNewlines))\" "
            + "belum jelas referennya. Sebutkan objeknya "
            + "(mis. file, teks, atau tugas yang dimaksud), "
            + "nanti langsung kukerjakan."
    }
}

// Defect 2: prompt sederhana (ibu kota Jepang, batasan hewan)
// gagal "jawaban berbukti" karena gate junk generik menolak
// jawaban pendek sah ("Tokyo.", "Anjing.") <24 char tanpa digit
// walau tidak ada tool/evidence yang dituntut. Gate konteks:
// jawaban pendek non-generik sah untuk chat langsung; jalur
// ber-evidence tetap ketat isJunkFinal114.
enum FinalGate157 {
    static func isAcceptableFinal(_ text: String,
                                  requiresEvidence: Bool) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { return false }
        if requiresEvidence {
            return !SubagentReport106.isJunkFinal114(t)
        }
        if SubagentReport106.isManualHandoff148(t) { return false }
        let stripped = t.lowercased().trimmingCharacters(
            in: CharacterSet(charactersIn: ".!… \t\n"))
        let generic: Set<String> = [
            "selesai", "done", "ok", "oke", "berhasil", "success",
            "sudah selesai", "tugas selesai", "selesai dikerjakan",
            "completed", "finish", "finished", "siap",
        ]
        if generic.contains(stripped) { return false }
        if t.lowercased().contains("selesai tanpa laporan")
            || t.lowercased().contains("tanpa laporan teks") {
            return false
        }
        // Jawaban pendek sah: ada huruf/angka bermakna.
        return t.contains { $0.isLetter || $0.isNumber }
    }
}

// Defect 4: berita Web3 hanya kandidat bukan 3 item, web_search
// ok=false. Verifier syarat jumlah item eksplisit + fallback
// deterministik dari hasil pencarian nyata (judul+sumber+URL),
// ok jujur: kurang dari diminta = gagal/parsial berlabel, bukan
// sukses palsu.
enum NewsCount157 {
    /// Jumlah eksplisit di prompt ("3 berita"), nil bila tidak
    /// disebut (default lama 5 hanya untuk jalur deterministik).
    static func explicitCount(prompt: String) -> Int? {
        let toks = IntentClassifier.tokens(prompt.lowercased())
        for (i, tok) in toks.enumerated() {
            if let n = Int(tok), (1...10).contains(n),
               i + 1 < toks.count,
               ["topik", "berita", "judul", "item", "artikel",
                "postingan", "teratas", "kabar"].contains(toks[i + 1]) {
                return n
            }
            if let n = Int(tok), (1...10).contains(n),
               i > 0, ["sebanyak", "beri", "kasih", "tampilkan"]
                   .contains(toks[i - 1]) {
                return n
            }
        }
        let words: [String: Int] = [
            "satu": 1, "dua": 2, "tiga": 3, "empat": 4, "lima": 5,
        ]
        for (i, tok) in toks.enumerated() {
            if let n = words[tok], i + 1 < toks.count,
               ["berita", "topik", "judul", "item", "kabar"]
                   .contains(toks[i + 1]) {
                return n
            }
        }
        return nil
    }
    /// Hitung item bernomor "1. ..." di final.
    static func countNumberedItems(_ text: String) -> Int {
        var count = 0
        for raw in text.split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard let dot = line.firstIndex(where: {
                $0 == "." || $0 == ")"
            }), !line[..<dot].isEmpty,
                  line[..<dot].allSatisfy({ $0.isNumber }),
                  line.count > 12 else { continue }
            count += 1
        }
        return count
    }
    static func satisfiesCount(final: String, wanted: Int) -> Bool {
        countNumberedItems(final) >= wanted
    }
    /// Item nyata dari beberapa output web_search, dedupe judul.
    static func itemsFromSearchOutputs(
        _ outputs: [String], wanted: Int) -> [String] {
        var seen: Set<String> = []
        var items: [String] = []
        for output in outputs {
            for line in SubagentReport106.searchResultLines114(
                output, maxLines: max(wanted, 5)) {
                let key = line.lowercased()
                if seen.insert(key).inserted {
                    items.append(line)
                    if items.count >= wanted { return items }
                }
            }
        }
        return items
    }
    /// Susun final berita jujur: cukup item = sukses; kurang =
    /// parsial berlabel eksplisit (caller menandai gagal).
    static func compose(topic: String, items: [String],
                        wanted: Int) -> (text: String, ok: Bool) {
        if items.isEmpty {
            return ("Gagal mengambil berita \(topic): hasil "
                + "pencarian tidak memuat judul/sumber terbaca.",
                false)
        }
        let body = items.prefix(wanted).enumerated()
            .map { "\($0.offset + 1). \($0.element)" }
            .joined(separator: "\n")
        if items.count >= wanted {
            return ("Berita \(topic) hari ini:\n" + body, true)
        }
        return ("Baru \(items.count) dari \(wanted) berita "
            + "\(topic) yang terbaca dari hasil pencarian "
            + "(parsial, belum lengkap):\n" + body, false)
    }
}

// Defect 5 + RONDE158: GitHub Sign in AUTH_REQUIRED aman tetapi belum
// selesai. Final wajib jujur auth + Ambil Alih, tidak ok palsu;
// resume sesudah login lewat jalur browser yang sama (halaman
// tetap terbuka, user Serahkan, agent lanjut dari state itu).
enum AuthGate157 {
    /// RONDE158: verdict terparse, bukan substring mentah.
    /// - blocker eksplisit / boolean true = authRequired
    ///   (termasuk bentuk kurung "(AUTH_REQUIRED)")
    /// - boolean false / negasi = veto (bukan auth)
    /// - "sign in" di hasil search = bukan auth
    /// - halaman login browser asli (sign in + password,
    ///   login required, verify human) = auth
    /// - error lain = otherError (failed, bukan auth)
    enum Verdict158: Equatable {
        case authRequired, notAuth, otherError
    }
    static func verdict158(text: String,
                           toolNames: [String] = [])
        -> Verdict158 {
        let lower = text.lowercased()
        func regexHit(_ pattern: String) -> Bool {
            lower.range(of: pattern,
                        options: .regularExpression) != nil
        }
        // Boolean/blocker eksplisit true menang atas negasi
        // generik di teks yang sama.
        let explicitTrue158 = regexHit(
            #"(auth_required|auth_wall|blocked_auth|login_required|requires_login|needs_login|captcha_required)"?\s*[:=]\s*"?(true|yes|1)\b"#)
            || regexHit(
            #"(^|[^a-z0-9_])(auth_required|auth_wall|blocked_auth)([^a-z0-9_]|$)"#)
        // Veto false/negasi eksplisit.
        let veto158 = regexHit(
            #"(auth_required|auth_wall|blocked_auth|login_required|requires_login|needs_login|captcha_required)"?\s*[:=]\s*"?(false|no|0)\b"#)
            || [
                "tidak perlu login", "tidak memerlukan login",
                "tanpa login", "no login required",
                "login not required", "not auth_required",
                "bukan auth_required", "sudah login",
                "already logged in", "is logged in",
                "login berhasil", "berhasil login",
                "sign in successful", "signed in as",
                "tidak ada auth", "bukan auth",
            ].contains { lower.contains($0) }
        if explicitTrue158 && !regexHit(
            #"(auth_required|auth_wall|blocked_auth)"?\s*[:=]\s*"?(false|no|0)\b"#) {
            return .authRequired
        }
        if veto158 { return .notAuth }
        if explicitTrue158 { return .authRequired }
        let fromBrowser = toolNames.contains {
            $0.hasPrefix("browser_")
        }
        let fromSearchOnly = !toolNames.isEmpty && !fromBrowser
        // Frasa login kuat berlaku dari browser / sumber tak
        // dikenal; dari search saja bukan blocker tugas ini.
        let strongPhrases158 = [
            "sign in to github", "sign in to continue",
            "log in to continue", "login required",
            "perlu login", "harus login",
            "masuk untuk melanjutkan",
            "verify you are human",
            "captcha challenge", "complete the captcha",
            "solve the captcha",
        ]
        if !fromSearchOnly,
           strongPhrases158.contains(where: {
               lower.contains($0)
           }) {
            return .authRequired
        }
        // Halaman login browser asli: form sign in + password.
        // Tautan "Sign in" di nav saja bukan auth.
        if fromBrowser, lower.contains("sign in")
            || lower.contains("log in"),
           lower.contains("password") {
            return .authRequired
        }
        let errorMarkers158 = [
            "error", "gagal", "failed", "timeout", "timed out",
            "404", "500", "502", "503", "exception",
            "tidak tersedia", "unavailable",
        ]
        if errorMarkers158.contains(where: {
            lower.contains($0)
        }) {
            return .otherError
        }
        return .notAuth
    }
    static func isAuthRequired(_ text: String,
                               toolNames: [String] = []) -> Bool {
        verdict158(text: text, toolNames: toolNames)
            == .authRequired
    }
    static func finalText(label: String, url: String) -> String {
        var text = "Belum selesai: \(label) meminta login "
            + "(AUTH_REQUIRED). Browser sudah kubuka"
        if !url.isEmpty { text += " ke \(url)" }
        text += " dan halamannya tetap terbuka. Ketuk Ambil Alih "
            + "di kartu browser, selesaikan login sendiri di "
            + "halaman ini (agent tidak mengisi kredensial), lalu "
            + "ketuk Serahkan — aku lanjutkan tugas yang sama dari "
            + "titik ini sesudah login. Status tugas: menunggu "
            + "loginmu, bukan selesai."
        return text
    }
}

// Defect 1 + RONDE158: memori dummy tersimpan (tool 1x) tetapi recall chat
// baru kosong. Akar: chat default Secret -> memori berlabel
// secret -> recall ke gateway gratis diblokir total (benar
// secara privasi) dan tidak ada jalur recall lokal. Fix: intent
// recall eksplisit dijawab deterministik LOKAL dari memoriesV3
// ke pemiliknya di chat itu sendiri, tanpa panggilan model/
// egress, sehingga label secret tidak bocor ke gateway tetapi
// pemilik tetap bisa membaca ingatannya. Isi berpola kredensial
// mentah tidak pernah diecho (diredaksi/dilewati).
enum MemoryRecall157 {
    static func isRecallIntent(_ prompt: String) -> Bool {
        let lower = prompt.lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        // Perintah simpan bukan recall.
        if lower.hasPrefix("simpan") || lower.hasPrefix("catat")
            || lower.hasPrefix("ingat bahwa")
            || lower.hasPrefix("ingat ini") { return false }
        let markers = [
            "apa yang kamu ingat", "yang kamu ingat",
            "ingat tentang", "sebutkan memori", "isi memori",
            "memori yang tersimpan", "yang kusimpan",
            "yang saya simpan", "kode dummy", "dummy yang",
            "recall memori", "ingatanmu", "ingatan kamu",
            "apa saja yang kamu simpan", "yang kamu simpan",
        ]
        if markers.contains(where: { lower.contains($0) }) {
            return true
        }
        let toks = IntentClassifier.tokens(prompt.lowercased())
        return toks.contains("ingat") && toks.contains("memori")
    }
    /// RONDE158: filter otorisasi privasi chat SEBELUM pilih:
    /// Public hanya Public, Personal Public+Personal, Secret
    /// lokal (pemilik di chat Secret sendiri, tanpa egress)
    /// boleh semua label. Compose lama mengabaikan sensitivitas
    /// sehingga memori Secret bocor ke transkrip chat
    /// Public/Personal (regresi ZEBRA-158). Kredensial mentah
    /// tetap dilewati di semua privasi.
    static func select(items: [MemoryItem], query: String,
                       chatPrivacy: PrivacyLevel,
                       limit: Int = 5) -> [String] {
        let safe = items.filter { item in
            PrivacyRecallAuthorization156.allows(
                chatPrivacy: chatPrivacy,
                sensitivity: item.sensitivity,
                canHandleSecretChat: chatPrivacy == .secret)
                && !PhysicalAndSecurityGovernor
                    .containsRawSecret(item.content)
        }
        let q = CognitiveCore.tokens(query)
        let scored = safe.map { item -> (MemoryItem, Int) in
            (item, CognitiveCore.tokens(item.content)
                .intersection(q).count)
        }
        let relevant = scored.filter { $0.1 > 0 }
            .sorted {
                if $0.1 != $1.1 { return $0.1 > $1.1 }
                return $0.0.updatedAt > $1.0.updatedAt
            }
        let picked = relevant.isEmpty
            ? Array(safe.sorted { $0.updatedAt > $1.updatedAt }
                .prefix(limit))
            : Array(relevant.prefix(limit).map(\.0))
        return picked.map {
            EnginePacket157.redact158($0.content, cap: 300)
        }
    }
    static func compose(items: [MemoryItem], query: String,
                        chatPrivacy: PrivacyLevel)
        -> (text: String, ok: Bool) {
        let picked = select(items: items, query: query,
                            chatPrivacy: chatPrivacy)
        if picked.isEmpty {
            return ("Belum ada memori tersimpan yang boleh "
                + "kubaca lokal untuk privasi chat ini "
                + "(\(chatPrivacy.rawValue)). Memori berlabel "
                + "lebih tinggi tidak ditampilkan di chat ini.",
                false)
        }
        return ("Yang kuingat (dibaca lokal dari memori "
            + "perangkat, tanpa dikirim ke model, sesuai "
            + "privasi chat \(chatPrivacy.rawValue)):\n"
            + picked.enumerated()
                .map { "\($0.offset + 1). \($0.element)" }
                .joined(separator: "\n"), true)
    }
}
