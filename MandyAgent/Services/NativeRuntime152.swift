import Foundation
import CryptoKit

// MARK: - Native-first runtime (ronde152 koreksi)
//
// Bays.AI native Swift adalah otak + runtime utama, mandiri tanpa
// VM/PC. Ronde157: HermesMobile157/Harness157/
// MuseCoordination157 engine native Swift pola upstream yang
// aktif mengeksekusi (MultiEngine157.swift); upstream Hermes/
// DeepSeek/Muse TIDAK terpasang dan kode pihak ketiga tidak
// dijalankan. Remote upstream tetap opsional unavailable.
// Satu identitas agen, satu keputusan (ExecutionPolicy152), satu
// logical memory (UnifiedSync152), beberapa execution runtime.

enum RuntimeKind152: String, Codable, CaseIterable {
    case native, hermes, deepseek, muse, remote
}

enum RuntimeMode152: String, Codable {
    case nativeOnly = "native-only"
    case remoteVM = "remote-vm"
    case hybrid
}

enum AdapterReadiness153: String, Codable {
    case disabled, unconfigured, configured, reachable
    case authenticated, capabilityVerified, executionReady
}
struct RuntimeCapability152: Codable, Equatable {
    var kind: RuntimeKind152
    var enabled: Bool
    var configured: Bool = false
    var reachable: Bool = false
    var authenticated: Bool = false
    var capabilityVerified: Bool = false
    var executionReady: Bool = false
    var available: Bool { enabled && executionReady }
    var readiness: AdapterReadiness153 {
        if !enabled { return .disabled }
        if executionReady { return .executionReady }
        if capabilityVerified { return .capabilityVerified }
        if authenticated { return .authenticated }
        if reachable { return .reachable }
        return configured ? .configured : .unconfigured
    }
    var capabilities: [String]
    var reason: String
}
enum StableHash153 {
    static func sha256(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8))
            .map { String(format: "%02x", $0) }.joined()
    }
}

/// Kontrak semua runtime. Native selalu tersedia; adapter opsional
/// boleh unavailable dan policy wajib fallback native jujur.
protocol ExecutionRuntime152 {
    var kind: RuntimeKind152 { get }
    func capability() -> RuntimeCapability152
    func execute(operation: String, prompt: String,
                 taskID: String) async -> RuntimeOutcome152
}

struct RuntimeOutcome152: Equatable {
    var runtime: RuntimeKind152
    var ok: Bool
    var text: String
    var fellBackToNative: Bool = false
}

/// Runtime native mandiri: operasi deterministik lokal (status,
/// echo terstruktur, checkpoint, sync snapshot). Tugas kognitif
/// utama tetap jalur CognitiveCore/graf/legacy AppStore; runtime
/// ini tidak berpura-pura jadi model.
struct NativeExecutionRuntime152: ExecutionRuntime152 {
    let kind: RuntimeKind152 = .native
    func capability() -> RuntimeCapability152 {
        RuntimeCapability152(
            kind: .native, enabled: true, configured: true,
            reachable: true, authenticated: true,
            capabilityVerified: true, executionReady: true,
            capabilities: ["cognitive-core", "graph", "browser",
                           "memory", "skills", "tools", "verifier",
                           "checkpoint", "sync"],
            reason: "native Swift, tanpa backend")
    }
    func execute(operation: String, prompt: String,
                 taskID: String) async -> RuntimeOutcome152 {
        switch operation.lowercased() {
        case "echo":
            return RuntimeOutcome152(runtime: .native, ok: true,
                                     text: prompt)
        case "status", "health", "discover":
            let c = capability()
            return RuntimeOutcome152(
                runtime: .native, ok: true,
                text: "native-only aktif; kemampuan: "
                    + c.capabilities.joined(separator: ",")
                    + "; hermes157/harness157/muse157 engine "
                    + "native pola upstream aktif, remote upstream "
                    + "belum terpasang")
        case "checkpoint":
            let cp = UnifiedSync152.shared.checkpoint(
                taskID: taskID, state: prompt)
            return RuntimeOutcome152(
                runtime: .native, ok: true,
                text: "checkpoint \(cp.id) v\(cp.version) tersimpan lokal")
        default:
            return RuntimeOutcome152(
                runtime: .native, ok: false,
                text: "NATIVE_OPERATION_UNSUPPORTED: \(operation); "
                    + "tugas kognitif lewat jalur agent native utama")
        }
    }
}

/// Ronde157: Hermes/DeepSeek BUKAN lagi typealias adapter
/// unavailable. Keduanya engine native Swift aktif
/// (HermesMobile157/Harness157 di MultiEngine157.swift, pola
/// upstream, upstream tidak terpasang, tanpa VM/PC) dengan
/// jalur eksekusi nyata masing-masing. Yang tersisa opsional
/// unavailable hanya remote upstream (integration HTTP butuh
/// server/PC): tanpa konfigurasi = unavailable jujur, bukan
/// error fatal, policy fallback native.
struct OptionalRuntimeAdapter152: ExecutionRuntime152 {
    let kind: RuntimeKind152
    var enabled: Bool
    func capability() -> RuntimeCapability152 {
        let configured = IntegrationLayerClient
            .fromStoredConfiguration() != nil
        return RuntimeCapability152(
            kind: kind, enabled: enabled, configured: configured,
            capabilities: ["remote-worker"],
            reason: !enabled ? "adapter remote dinonaktifkan"
                : configured ? "configured saja; belum reachable/authenticated/capability-verified/execution-ready"
                : "upstream remote belum terpasang/terkonfigurasi; opsional, tidak wajib")
    }
    func execute(operation: String, prompt: String,
                 taskID: String) async -> RuntimeOutcome152 {
        // Eksekusi upstream hanya lewat integration_task terkonfirmasi
        // di AppStore; adapter ini tidak menjalankan kode pihak ketiga.
        RuntimeOutcome152(
            runtime: kind, ok: false,
            text: "ADAPTER_UNAVAILABLE: \(kind.rawValue) upstream "
                + "belum terpasang; fallback native")
    }
}

typealias RemoteExecutionRuntime152 = OptionalRuntimeAdapter152

struct ExecutionDecision152: Equatable {
    var runtime: RuntimeKind152
    var mode: RuntimeMode152
    var parallel: Bool
    var stayLocalPrivacy: Bool
    var resumeAfterDisconnect: Bool
    var reason: String
}

enum ExecutionPolicy152 {
    /// Core memutuskan native/remote. Privasi secret selalu lokal.
    /// Remote hanya bila mode mengizinkan + adapter available +
    /// tugas memang butuh kemampuan eksternal; selain itu native.
    static func decide(prompt: String, isSecret: Bool,
                       mode: RuntimeMode152,
                       requested: RuntimeKind152?,
                       capabilities: [RuntimeCapability152],
                       complexity: Int) -> ExecutionDecision152 {
        let lower = prompt.lowercased()
        let parallel = complexity >= 3
            || lower.contains("paralel") || lower.contains("bersamaan")
        if isSecret {
            return ExecutionDecision152(
                runtime: .native, mode: .nativeOnly, parallel: parallel,
                stayLocalPrivacy: true, resumeAfterDisconnect: true,
                reason: "privasi secret: tetap lokal native")
        }
        // RONDE159: Muse masuk policy (sebelumnya hanya
        // hermes/deepseek; permintaan muse jatuh remote).
        let wantsExternal = requested != nil && requested != .native
            || lower.contains("hermes") || lower.contains("deepseek")
            || lower.contains("muse") || lower.contains("harness")
            || lower.contains("vm remote") || lower.contains("remote worker")
        let wanted: RuntimeKind152 = requested
            ?? (lower.contains("deepseek")
                    || lower.contains("harness") ? .deepseek
                : lower.contains("hermes") ? .hermes
                : lower.contains("muse") ? .muse : .remote)
        // Ronde157: hermes/deepseek adalah engine native iOS
        // (pola upstream) sehingga mode native-only tetap boleh
        // memilihnya; hanya remote upstream yang butuh mode
        // hybrid/remote-vm + infrastruktur.
        guard wantsExternal,
              wanted != .remote || mode != .nativeOnly else {
            return ExecutionDecision152(
                runtime: .native, mode: mode, parallel: parallel,
                stayLocalPrivacy: false, resumeAfterDisconnect: true,
                reason: "default native-first")
        }
        let cap = capabilities.first { $0.kind == wanted }
        if cap?.available == true && cap?.executionReady == true {
            return ExecutionDecision152(
                runtime: wanted, mode: mode, parallel: parallel,
                stayLocalPrivacy: false, resumeAfterDisconnect: true,
                reason: wanted == .remote
                ? "adapter remote tersedia + mode mengizinkan"
                : "engine157 \(wanted.rawValue) native aktif "
                    + "(pola upstream, upstream tidak terpasang)")
        }
        return ExecutionDecision152(
            runtime: .native, mode: mode, parallel: parallel,
            stayLocalPrivacy: false, resumeAfterDisconnect: true,
            reason: "engine \(wanted.rawValue) nonaktif/circuit "
                + "terbuka/unavailable; fallback native jujur")
    }

    static func currentCapabilities() -> [RuntimeCapability152] {
        let d = UserDefaults.standard
        let store157 = EngineHealthStore157.shared
        let nowMs157 = Int(Date().timeIntervalSince1970 * 1_000)
        // Ronde157 executionReady jujur: engine pola native
        // benar-benar bisa dieksekusi di iPhone sekarang
        // (toggle aktif + circuit tertutup); label menyebut
        // upstream tidak terpasang agar tidak dikira Hermes/
        // DeepSeek asli berjalan.
        func engineCap157(_ kind: RuntimeKind152,
                          _ engine: EngineKind157,
                          _ caps: [String]) -> RuntimeCapability152 {
            let enabled = store157.isEnabled(engine)
            let ready = enabled
                && !store157.circuitOpen(engine, nowMs: nowMs157)
            return RuntimeCapability152(
                kind: kind, enabled: enabled, configured: true,
                reachable: true, authenticated: true,
                capabilityVerified: true, executionReady: ready,
                capabilities: caps,
                reason: !enabled
                    ? "\(engine.rawValue) dinonaktifkan toggle"
                    : ready
                        ? "\(engine.label157); eksekusi native siap"
                        : "\(engine.rawValue) circuit terbuka; fallback native")
        }
        return [
            NativeExecutionRuntime152().capability(),
            engineCap157(.hermes, .hermesMobile157,
                         ["skills", "memory", "task-lifecycle",
                          "subagents"]),
            engineCap157(.deepseek, .harness157,
                         ["tool-pipeline", "dag", "checkpoint",
                          "session-log"]),
            engineCap157(.muse, .museCoordination157,
                         ["delegation", "evaluation",
                          "orchestration"]),
            OptionalRuntimeAdapter152(
                kind: .remote,
                enabled: d.bool(forKey: "bays_adapter_remote_enabled"))
                .capability(),
        ]
    }

    static func currentMode() -> RuntimeMode152 {
        RuntimeMode152(rawValue: UserDefaults.standard
            .string(forKey: "bays_runtime_mode") ?? "") ?? .nativeOnly
    }
}

// MARK: - Unified synchronization (satu logical memory)

struct SyncRecord152: Codable, Equatable {
    var id: String
    var domain: String   // memory|task|identity|skill|history|evidence|checkpoint|config
    var version: Int
    var origin: String
    var updatedAtMs: Int
    var payload: String
    var deleted: Bool = false
    var idempotencyKey: String
}

struct Checkpoint152: Codable, Equatable {
    var id: String
    var taskID: String
    var version: Int
    var state: String
    var createdAtMs: Int
}

/// Store sinkronisasi native: versioning per record, idempotency
/// key anti-duplikat, konflik LWW deterministik (version, lalu
/// updatedAt, lalu origin), tombstone, checkpoint/resume, persist
/// lokal. Remote masa depan memakai protokol yang sama; sekarang
/// offline-first dan tidak butuh server.
final class UnifiedSync152 {
    static let shared = UnifiedSync152()
    private let lock = NSLock()
    private var records: [String: SyncRecord152] = [:]
    private var seenKeys: Set<String> = []
    private var checkpoints: [String: Checkpoint152] = [:]
    private let defaultsKey = "bays_unified_sync152"

    init() { load() }

    @discardableResult
    func apply(_ r: SyncRecord152) -> Bool {
        lock.lock(); defer { lock.unlock() }
        let boundKey = StableHash153.sha256(
            r.idempotencyKey + "|" + r.id + "|" + r.domain
            + "|" + r.payload + "|" + String(r.deleted))
        if r.idempotencyKey.isEmpty || seenKeys.contains(boundKey) {
            return false
        }
        seenKeys.insert(boundKey)
        if seenKeys.count > 5_000 { seenKeys = [boundKey] }
        if records.values.filter({ $0.domain == r.domain }).count > 2_000, records[r.id] == nil { return false }
        if let old = records[r.id], !Self.wins(r, over: old) {
            saveLocked(); return false
        }
        records[r.id] = r; saveLocked(); return true
    }

    static func wins(_ a: SyncRecord152, over b: SyncRecord152) -> Bool {
        if a.version != b.version { return a.version > b.version }
        if a.updatedAtMs != b.updatedAtMs {
            return a.updatedAtMs > b.updatedAtMs
        }
        return (a.origin, a.payload, a.deleted ? 1 : 0)
            > (b.origin, b.payload, b.deleted ? 1 : 0)
    }

    func record(id: String) -> SyncRecord152? {
        lock.lock(); defer { lock.unlock() }
        return records[id]
    }

    func live(domain: String) -> [SyncRecord152] {
        lock.lock(); defer { lock.unlock() }
        return records.values
            .filter { $0.domain == domain && !$0.deleted }
            .sorted { $0.id < $1.id }
    }

    @discardableResult
    func checkpoint(taskID: String, state: String) -> Checkpoint152 {
        lock.lock(); defer { lock.unlock() }
        let v = (checkpoints[taskID]?.version ?? 0) + 1
        let cp = Checkpoint152(
            id: "cp-\(taskID)-v\(v)", taskID: taskID, version: v,
            state: String(PhysicalAndSecurityGovernor.redact(state).prefix(4_000)),
            createdAtMs: Int(Date().timeIntervalSince1970 * 1000))
        checkpoints[taskID] = cp; saveLocked(); return cp
    }

    func resume(taskID: String) -> Checkpoint152? {
        lock.lock(); defer { lock.unlock() }
        return checkpoints[taskID]
    }

    /// Migrasi tugas: checkpoint dibuat native, runtime tujuan
    /// menerima state yang sama; tanpa remote, tetap native.
    func migrate(taskID: String, state: String,
                 to runtime: RuntimeKind152,
                 available: Bool) -> (Checkpoint152, RuntimeKind152) {
        let cp = checkpoint(taskID: taskID, state: state)
        return (cp, available ? runtime : .native)
    }

    private struct Snapshot: Codable {
        var records: [SyncRecord152]
        var seenKeys: [String]
        var checkpoints: [Checkpoint152]
    }
    private func saveLocked() {
        let snap = Snapshot(records: Array(records.values),
                            seenKeys: Array(seenKeys),
                            checkpoints: Array(checkpoints.values))
        if let data = try? JSONEncoder().encode(snap) {
            UserDefaults.standard.set(data, forKey: defaultsKey)
        }
    }
    private func load() {
        guard let data = UserDefaults.standard.data(forKey: defaultsKey),
              let snap = try? CappedJSON.decode(Snapshot.self, from: data)
        else { return }
        records = Dictionary(snap.records.map { ($0.id, $0) },
                             uniquingKeysWith: { a, b in
                                 Self.wins(b, over: a) ? b : a })
        seenKeys = Set(snap.seenKeys)
        checkpoints = Dictionary(snap.checkpoints.map {
            ($0.taskID, $0) }, uniquingKeysWith: {
                $0.version >= $1.version ? $0 : $1 })
    }
}

// MARK: - Worker discovery + reconnection (protokol masa depan)

struct WorkerDescriptor152: Codable, Equatable {
    var id: String
    var kind: RuntimeKind152
    var capabilities: [String]
    var lastHeartbeatMs: Int
}

enum WorkerDiscovery152 {
    static func live(_ workers: [WorkerDescriptor152], nowMs: Int,
                     ttlMs: Int = 30_000) -> [WorkerDescriptor152] {
        workers.filter { $0.lastHeartbeatMs <= nowMs
            && nowMs - $0.lastHeartbeatMs <= ttlMs }
    }
    /// Backoff reconnection deterministik, cap 60 dtk.
    static func reconnectDelayMs(attempt: Int) -> Int {
        min(60_000, 1_000 * (1 << min(max(attempt, 0), 6)))
    }
}

// MARK: - Ronde153 lifecycle, scheduler, unified memory

enum TaskLifecycle153: String, Codable {
    case queued, running, checkpointed, interrupted, resumed
    case succeeded, failed, cancelled
    func canTransition(to next: TaskLifecycle153) -> Bool {
        switch (self, next) {
        case (.queued, .running), (.queued, .failed),
             (.running, .checkpointed), (.running, .interrupted),
             (.running, .succeeded), (.running, .failed),
             (.checkpointed, .running), (.checkpointed, .interrupted),
             (.checkpointed, .resumed), (.checkpointed, .succeeded),
             (.checkpointed, .failed), (.interrupted, .resumed),
             (.interrupted, .failed), (.resumed, .running),
             (.resumed, .checkpointed), (.resumed, .succeeded),
             (.resumed, .failed), (.queued, .cancelled),
             (.running, .cancelled), (.checkpointed, .cancelled),
             (.interrupted, .cancelled), (.resumed, .cancelled):
            return true
        default: return false
        }
    }
}

/// Checkpoint kaya: cukup melanjutkan, bukan prompt saja.
struct TaskCheckpoint153: Codable, Equatable {
    var taskID: String
    var chatID: String
    var goal: String
    var criteria: [String]
    var route: String
    var complexity: Int
    var planNodeIDs: [String]
    var completedNodeIDs: [String]
    var evidenceDigests: [String]
    var toolNames: [String]
    var recalledCount: Int
    var lifecycle: TaskLifecycle153
    var executionID: String? = nil
    var resumedFromExecutionID: String? = nil
    var attempt: Int? = nil
    var version: Int
    var updatedAtMs: Int
}

extension UnifiedSync152 {
    func saveLifecycle153(_ cp: TaskCheckpoint153) {
        let payload = (try? JSONEncoder().encode(cp))
            .flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        apply(SyncRecord152(
            id: "lifecycle-\(cp.taskID)", domain: "checkpoint",
            version: cp.version, origin: "native",
            updatedAtMs: cp.updatedAtMs,
            payload: PhysicalAndSecurityGovernor.redact(
                String(payload.prefix(6_000))),
            idempotencyKey: "lifecycle-\(cp.taskID)-v\(cp.version)-"
                + StableHash153.sha256(payload).prefix(16)))
    }
    func loadLifecycle153(taskID: String) -> TaskCheckpoint153? {
        guard let r = record(id: "lifecycle-\(taskID)"), !r.deleted,
              let data = r.payload.data(using: .utf8) else { return nil }
        return try? CappedJSON.decode(TaskCheckpoint153.self, from: data)
    }
    /// Ronde154: batch mirror satu save, bukan save per item.
    @discardableResult func applyBatch154(_ rs: [SyncRecord152]) -> Int {
        lock.lock(); defer { lock.unlock() }
        var applied = 0
        for r in rs {
            let boundKey = StableHash153.sha256(
                r.idempotencyKey + "|" + r.id + "|" + r.domain
                + "|" + r.payload + "|" + String(r.deleted))
            if r.idempotencyKey.isEmpty || seenKeys.contains(boundKey) { continue }
            if records.values.filter({ $0.domain == r.domain }).count >= 2_000, records[r.id] == nil { continue }
            var rec = r
            if let old = records[r.id] {
                // ronde155: record basi tidak menghidupkan tombstone; restore sengaja harus versi lebih baru eksplisit
                if old.deleted && !rec.deleted && rec.version <= old.version { continue }
                if rec.version <= old.version { rec.version = old.version + 1 }
                if !Self.wins(rec, over: old) { continue }
            }
            seenKeys.insert(boundKey)
            records[r.id] = rec; applied += 1
        }
        if seenKeys.count > 5_000 { seenKeys = Set(seenKeys.prefix(5_000)) }
        saveLocked(); return applied
    }
    func mirrorMemories154(_ items: [(id: String, content: String, sensitivity: String, version: Int, deleted: Bool)]) {
        applyBatch154(items.map { it in
            let payload = !["public", "personal"].contains(it.sensitivity) ? "secret|redacted-" + StableHash153.sha256(it.content) : it.sensitivity + "|" + it.content
            return SyncRecord152(id: "memory-\(it.id)", domain: "memory",
                version: it.version, origin: "native",
                updatedAtMs: Int(Date().timeIntervalSince1970 * 1000),
                payload: PhysicalAndSecurityGovernor.redact(String(payload.prefix(4_000))),
                deleted: it.deleted,
                idempotencyKey: "memory-\(it.id)-v\(it.version)-" + StableHash153.sha256(payload).prefix(16))
        })
    }
    /// Ronde154 recall gabungan satu logical memory: record sync
    /// hidup, secret/tombstone dikecualikan, relevansi token,
    /// dedupe terhadap episodik yang sudah ada.
    func recallMemory154(query: String, excluding: [String], chatPrivacy: PrivacyLevel = .secret, canHandleSecretChat: Bool = false, limit: Int = 5) -> [String] {
        let q = CognitiveCore.tokens(query)
        guard !q.isEmpty else { return [] }
        let seen = Set(excluding.map { $0.lowercased() })
        return live(domain: "memory").compactMap { r -> (String, Int)? in
            let parts = r.payload.split(separator: "|", maxSplits: 1).map(String.init)
            guard parts.count == 2,
                  let sensitivity156 = PrivacyLevel(rawValue: parts[0]),
                  PrivacyRecallAuthorization156.allows(
                    chatPrivacy: chatPrivacy, sensitivity: sensitivity156,
                    canHandleSecretChat: canHandleSecretChat) else { return nil }
            let content = parts[1]
            if seen.contains(content.lowercased().split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")) { return nil }
            if PhysicalAndSecurityGovernor.containsRawSecret(content) { return nil }
            let overlap = CognitiveCore.tokens(content).intersection(q).count
            return overlap > 0 ? (PhysicalAndSecurityGovernor.redact(String(content.prefix(300))), overlap) : nil
        }.sorted { $0.1 > $1.1 }.prefix(limit).map(\.0)
    }
    /// Satu logical memory: memoriesV3 (source truth UI/recall
    /// lama) dicerminkan ke sync record domain memory dengan
    /// id stabil + SHA-256; tombstone untuk hapus. Sistem lama
    /// tidak dihapus sebelum migrasi terbukti.
    func mirrorMemory153(id: String, content: String,
                         sensitivity: String, version: Int,
                         deleted: Bool = false) {
        let payload = !["public", "personal"].contains(sensitivity) ? "secret|redacted-" + StableHash153.sha256(content) : sensitivity + "|" + content
        apply(SyncRecord152(
            id: "memory-\(id)", domain: "memory", version: version,
            origin: "native",
            updatedAtMs: Int(Date().timeIntervalSince1970 * 1000),
            payload: PhysicalAndSecurityGovernor.redact(
                String(payload.prefix(4_000))),
            deleted: deleted,
            idempotencyKey: "memory-\(id)-v\(version)-"
                + StableHash153.sha256(payload).prefix(16)))
    }
}

/// Sesi eksekusi native: interface utama agentLoop. Bukan engine
/// kedua — CognitiveCore tetap otak, sesi ini lifecycle +
/// checkpoint + policy + verifier hook di sekeliling dispatch
/// executor yang sudah ada (graf/subagent/tool/legacy).
struct NativeTaskSession153 {
    var checkpoint: TaskCheckpoint153
    mutating func transition(_ next: TaskLifecycle153) -> Bool {
        guard checkpoint.lifecycle.canTransition(to: next) else {
            return false
        }
        checkpoint.lifecycle = next
        checkpoint.version += 1
        checkpoint.updatedAtMs = Int(Date().timeIntervalSince1970 * 1000)
        UnifiedSync152.shared.saveLifecycle153(checkpoint)
        return true
    }
}

extension NativeTaskSession153 {
    /// Ronde154: recalledCount nyata sesudah recall, checkpoint ulang.
    mutating func updateRecall154(_ count: Int) {
        if [.succeeded, .failed, .cancelled].contains(checkpoint.lifecycle) { return }
        checkpoint.recalledCount = count
        checkpoint.version += 1
        checkpoint.updatedAtMs = Int(Date().timeIntervalSince1970 * 1000)
        UnifiedSync152.shared.saveLifecycle153(checkpoint)
    }
    /// Ronde154 terminal lifecycle semua jalur keluar agentLoop:
    /// sukses/gagal/cancel + tool/evidence/completed terisi.
    mutating func finish154(failed: Bool, cancelled: Bool = false,
                            toolNames: [String] = [],
                            evidence: String = "") {
        if !toolNames.isEmpty { checkpoint.toolNames = Array(Set(checkpoint.toolNames + toolNames)).sorted() }
        if !evidence.isEmpty {
            checkpoint.evidenceDigests = Array(Set(checkpoint.evidenceDigests + [String(StableHash153.sha256(evidence).prefix(16))])).sorted()
        }
        let target: TaskLifecycle153 = cancelled ? .cancelled : failed ? .failed : .succeeded
        if checkpoint.lifecycle == .queued { _ = transition(.running) }
        if checkpoint.lifecycle == .interrupted { _ = transition(.resumed); _ = transition(.running) }
        if [.succeeded, .failed, .cancelled].contains(checkpoint.lifecycle) { return }
        _ = transition(target)
    }
    var wasResumed154: Bool { checkpoint.lifecycle == .resumed || checkpoint.version > 2 }
}

enum NativeExecutionRuntime153 {
    static func begin(taskID: String, chatID: String, goal: String, executionID: String = UUID().uuidString, resumedFromExecutionID: String? = nil,
                      criteria: [String], route: String,
                      complexity: Int, planNodeIDs: [String],
                      recalledCount: Int) -> NativeTaskSession153 {
        // ronde155: checkpoint hanya diwarisi dari execution asal eksplisit dengan goal sama; task baru tidak mewarisi chat
        let priorRaw = resumedFromExecutionID.flatMap { UnifiedSync152.shared.loadLifecycle153(taskID: "exec-" + $0) }
        let prior = priorRaw.flatMap { $0.goal == String(PhysicalAndSecurityGovernor.redact(goal).prefix(600)) ? $0 : nil }
        var cp = TaskCheckpoint153(
            taskID: taskID, chatID: chatID,
            goal: String(PhysicalAndSecurityGovernor.redact(goal).prefix(600)),
            criteria: criteria, route: route, complexity: complexity,
            planNodeIDs: planNodeIDs,
            completedNodeIDs: (prior.map { [.interrupted, .checkpointed].contains($0.lifecycle) } ?? false) ? (prior?.completedNodeIDs ?? []) : [],
            evidenceDigests: (prior.map { [.interrupted, .checkpointed].contains($0.lifecycle) } ?? false) ? (prior?.evidenceDigests ?? []) : [],
            toolNames: (prior.map { [.interrupted, .checkpointed].contains($0.lifecycle) } ?? false) ? (prior?.toolNames ?? []) : [],
            recalledCount: recalledCount, lifecycle: .queued,
            executionID: executionID, resumedFromExecutionID: resumedFromExecutionID, attempt: (prior?.attempt ?? 0) + 1,
            version: 1,
            updatedAtMs: Int(Date().timeIntervalSince1970 * 1000))
        UnifiedSync152.shared.saveLifecycle153(cp)
        var session = NativeTaskSession153(checkpoint: cp)
        if prior?.lifecycle == .interrupted
            || prior?.lifecycle == .checkpointed {
            cp.lifecycle = .interrupted
            session.checkpoint = cp
            _ = session.transition(.resumed)
        }
        _ = session.transition(.running)
        return session
    }
}

/// Scheduler paralel nyata: dependency-aware, resource
/// constraint (browser serial), cancellation, failure isolation
/// (satu gagal tidak membatalkan saudara), aggregation urut input.
enum ParallelScheduler153 {
    struct Job: Equatable {
        var id: String
        var dependsOn: [String]
        var resource: String
    }
    struct Outcome: Equatable {
        var id: String
        var ok: Bool
        var text: String
    }
    static func readyJobs(_ jobs: [Job],
                          done: Set<String>) -> [Job] {
        jobs.filter { !done.contains($0.id)
            && $0.dependsOn.allSatisfy { done.contains($0) } }
    }
    static func run(
        jobs: [Job], maxParallel: Int = 3,
        operation: @escaping @Sendable (Job) async -> Outcome
    ) async -> [Outcome] {
        if Set(jobs.map(\.id)).count != jobs.count { return jobs.map { Outcome(id: $0.id, ok: false, text: "duplicate job id") } }
        var done: Set<String> = []
        var failed155: Set<String> = []
        var results: [String: Outcome] = [:]
        var remaining = jobs
        while !remaining.isEmpty {
            if Task.isCancelled {
                for j in remaining {
                    results[j.id] = Outcome(id: j.id, ok: false,
                                            text: "cancelled")
                }
                break
            }
            let ready = readyJobs(remaining, done: done)
            if ready.isEmpty {
                for j in remaining {
                    results[j.id] = Outcome(
                        id: j.id, ok: false,
                        text: j.dependsOn.contains(where: { failed155.contains($0) }) ? "skipped: prerequisite failed" : "dependency tidak terpenuhi/siklus")
                }
                break
            }
            let batches = WavePlanner151.batches(
                ready, resource: { $0.resource })
            for batch in batches {
                if Task.isCancelled { for j in remaining { results[j.id] = Outcome(id: j.id, ok: false, text: "cancelled") }; remaining = []; break }
                let capped = Array(batch.prefix(max(1, maxParallel)))
                let outs = await withTaskGroup(of: Outcome.self) { g in
                    for job in capped {
                        g.addTask { await operation(job) }
                    }
                    var acc: [Outcome] = []
                    for await o in g { acc.append(o) }
                    return acc
                }
                for o in outs {
                    results[o.id] = o
                    if o.ok { done.insert(o.id) } else { failed155.insert(o.id) }
                    remaining.removeAll { $0.id == o.id }
                }
            }
        }
        return jobs.compactMap { results[$0.id] }
    }

    /// ronde155 generic: scheduler sama dipakai graf nyata AppStore, hasil aktual teragregasi per job.
    static func run155<T: Sendable>(jobs: [Job], maxParallel: Int = 3,
        operation: @escaping @Sendable (Job) async -> (Bool, T)) async -> [String: T] {
        if Set(jobs.map(\.id)).count != jobs.count { return [:] }
        var done: Set<String> = []; var failed: Set<String> = []
        var results: [String: T] = [:]; var remaining = jobs
        while !remaining.isEmpty {
            if Task.isCancelled { break }
            let ready = readyJobs(remaining, done: done)
            if ready.isEmpty { break }
            for batch in WavePlanner151.batches(ready, resource: { $0.resource }) {
                if Task.isCancelled { break }
                let capped = Array(batch.prefix(max(1, maxParallel)))
                let outs = await withTaskGroup(of: (String, Bool, T).self) { g in
                    for job in capped { g.addTask { let r = await operation(job); return (job.id, r.0, r.1) } }
                    var acc: [(String, Bool, T)] = []
                    for await o in g { acc.append(o) }
                    return acc
                }
                for (id, ok, value) in outs {
                    results[id] = value
                    if ok { done.insert(id) } else { failed.insert(id) }
                    remaining.removeAll { $0.id == id }
                }
            }
            _ = failed
        }
        return results
    }
}
