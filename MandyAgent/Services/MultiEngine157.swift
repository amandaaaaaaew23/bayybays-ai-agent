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

    var sanitized157: EnginePacket157 {
        var p = self
        p.goal = String(PhysicalAndSecurityGovernor
            .redact(goal).prefix(1_200))
        p.context = String(PhysicalAndSecurityGovernor
            .redact(context).prefix(4_000))
        p.criteria = criteria.map {
            String(PhysicalAndSecurityGovernor.redact($0).prefix(300))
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
            h.lastError = String(PhysicalAndSecurityGovernor
                .redact(result.text).prefix(200))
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
        if packet.privacy == .secret
            || PhysicalAndSecurityGovernor.containsRawSecret(
                packet.goal + " " + packet.context) {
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
        let clean = packet.sanitized157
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
        default:
            // Tugas chat sederhana: core menilai + menyiapkan
            // kriteria; sintesis model tetap executor legacy/
            // graf yang dipilih agentLoop (label jujur).
            let a = CognitiveCore.assess(goal: packet.goal)
            return EngineResult157(
                engine: .nativeCore, status: .succeeded,
                text: "NativeCore menerima tugas "
                    + "\(packet.taskKind.rawValue) kompleksitas "
                    + "\(a.complexity)/5 strategi \(a.strategy.rawValue); "
                    + "eksekusi model/tool oleh executor terpilih core.",
                evidence: a.criteria.joined(separator: "; "))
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
                payload: PhysicalAndSecurityGovernor.redact(
                    String(detail.prefix(1_000))),
                idempotencyKey: "\(sessionID)-\(phase)-"
                    + StableHash153.sha256(detail).prefix(16)))
        }
        logSession("mulai", "tugas \(packet.taskKind.rawValue) "
            + "node \(packet.nodeID ?? "-") tool "
            + "\(packet.toolCalls.map(\.name).joined(separator: ","))")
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
            return EngineResult157(
                engine: .harness157, status: .succeeded,
                text: "Harness157 pipeline siap: resource "
                    + "\(resource), tool ditawarkan "
                    + "\(offered.joined(separator: ", ")); "
                    + "session log \(sessionID).",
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
                return ParallelScheduler153.Outcome(
                    id: job.id, ok: !isError,
                    text: String(PhysicalAndSecurityGovernor
                        .redact(out).prefix(12_000)))
            }
        let allOK = outcomes.allSatisfy(\.ok)
        let evidence = outcomes.map {
            "\($0.id): \($0.ok ? "ok" : "gagal") \($0.text)"
        }.joined(separator: "\n")
        logSession("selesai", evidence)
        // Auth hanya dari tool browser (hasil web_search yang
        // menyebut "sign in" bukan blocker login tugas ini).
        if packet.toolCalls.contains(where: {
               $0.name.hasPrefix("browser_")
           }), AuthGate157.isAuthRequired(evidence) {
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
            payload: PhysicalAndSecurityGovernor.redact(
                "\(packet.taskKind.rawValue)|"
                    + String(packet.goal.prefix(300))),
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
        default:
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
        }
    }
}

// MARK: - Defect157 deterministik (acceptance ronde156)

// Defect 3: prompt ambigu "Perbaiki itu" di chat baru melenceng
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
    /// Teks klarifikasi bila ambigu, nil bila boleh jalan.
    /// Syarat ketat agar tidak membajak tugas konkret: prompt
    /// pendek, ada verba aksi + deiktik, sisa token isi <=1,
    /// dan tidak ada pesan substantif sebelumnya di chat ini
    /// yang bisa jadi referen.
    static func clarification(prompt: String,
                              priorTexts: [String]) -> String? {
        let toks = IntentClassifier.tokens(prompt.lowercased())
        guard toks.count <= 6,
              toks.contains(where: { actionVerbs157.contains($0) }),
              toks.contains(where: { deictic157.contains($0) })
        else { return nil }
        let content = toks.filter {
            !actionVerbs157.contains($0) && !deictic157.contains($0)
                && !filler157.contains($0)
        }
        guard content.count <= 1 else { return nil }
        let hasReferent = priorTexts.contains {
            $0.trimmingCharacters(in: .whitespacesAndNewlines)
                .count >= 12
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

// Defect 5: GitHub Sign in AUTH_REQUIRED aman tetapi belum
// selesai. Final wajib jujur auth + Ambil Alih, tidak ok palsu;
// resume sesudah login lewat jalur browser yang sama (halaman
// tetap terbuka, user Serahkan, agent lanjut dari state itu).
enum AuthGate157 {
    static let markers157: [String] = [
        "auth_required", "auth_wall", "blocked_auth",
        "sign in to github", "sign in", "login required",
        "perlu login", "harus login", "masuk untuk melanjutkan",
        "verify you are human", "captcha",
    ]
    static func isAuthRequired(_ text: String) -> Bool {
        let lower = text.lowercased()
        return markers157.contains { lower.contains($0) }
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

// Defect 1: memori dummy tersimpan (tool 1x) tetapi recall chat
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
    /// Pilih memori relevan query; tanpa overlap bermakna ->
    /// memori terbaru (intent recall eksplisit memang meminta
    /// daftar). Kredensial mentah dilewati, sisanya diredaksi.
    static func select(items: [MemoryItem], query: String,
                       limit: Int = 5) -> [String] {
        let safe = items.filter {
            !PhysicalAndSecurityGovernor.containsRawSecret($0.content)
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
            PhysicalAndSecurityGovernor.redact(
                String($0.content.prefix(300)))
        }
    }
    static func compose(items: [MemoryItem], query: String)
        -> (text: String, ok: Bool) {
        let picked = select(items: items, query: query)
        if picked.isEmpty {
            return ("Belum ada memori tersimpan yang bisa "
                + "kubaca lokal untuk permintaan ini.", false)
        }
        return ("Yang kuingat (dibaca lokal dari memori "
            + "perangkat, tanpa dikirim ke model):\n"
            + picked.enumerated()
                .map { "\($0.offset + 1). \($0.element)" }
                .joined(separator: "\n"), true)
    }
}
