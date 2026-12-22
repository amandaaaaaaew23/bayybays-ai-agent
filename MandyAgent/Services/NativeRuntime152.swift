import Foundation

// MARK: - Native-first runtime (ronde152 koreksi)
//
// Bays.AI native Swift adalah otak + runtime utama, mandiri tanpa
// Hermes/DeepSeek Harness/VM/PC. Keduanya OPTIONAL capability
// extensions: adapter desain sekarang, runtime tambahan masa depan
// bila infrastruktur tersedia. Bayu belum punya VM/PC sendiri;
// tidak ada klaim instalasi/pengujian upstream di file ini.
// Satu identitas agen, satu keputusan (ExecutionPolicy152), satu
// logical memory (UnifiedSync152), beberapa execution runtime.

enum RuntimeKind152: String, Codable, CaseIterable {
    case native, hermes, deepseek, remote
}

enum RuntimeMode152: String, Codable {
    case nativeOnly = "native-only"
    case remoteVM = "remote-vm"
    case hybrid
}

struct RuntimeCapability152: Codable, Equatable {
    var kind: RuntimeKind152
    var enabled: Bool
    var available: Bool
    var capabilities: [String]
    var reason: String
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
            kind: .native, enabled: true, available: true,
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
                    + "; hermes/deepseek/remote opsional, "
                    + "tidak wajib dan belum tentu tersedia")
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

/// Adapter opsional masa depan. Tanpa konfigurasi = unavailable,
/// bukan error fatal: policy fallback native.
struct OptionalRuntimeAdapter152: ExecutionRuntime152 {
    let kind: RuntimeKind152
    var enabled: Bool
    func capability() -> RuntimeCapability152 {
        let configured = IntegrationLayerClient
            .fromStoredConfiguration() != nil
        return RuntimeCapability152(
            kind: kind, enabled: enabled,
            available: enabled && configured,
            capabilities: kind == .hermes
                ? ["skills", "subagents", "persistent-memory"]
                : kind == .deepseek
                    ? ["dag", "checkpoint", "tool-pipeline"]
                    : ["remote-worker"],
            reason: !enabled ? "adapter dinonaktifkan"
                : configured ? "terkonfigurasi operator"
                : "belum ada infrastruktur/konfigurasi; opsional")
    }
    func execute(operation: String, prompt: String,
                 taskID: String) async -> RuntimeOutcome152 {
        // Eksekusi upstream hanya lewat integration_task terkonfirmasi
        // di AppStore; adapter ini tidak menjalankan kode pihak ketiga.
        RuntimeOutcome152(
            runtime: kind, ok: false,
            text: "ADAPTER_UNAVAILABLE: \(kind.rawValue) opsional "
                + "belum tersedia; fallback native")
    }
}

typealias HermesRuntimeAdapter152 = OptionalRuntimeAdapter152
typealias DeepSeekHarnessAdapter152 = OptionalRuntimeAdapter152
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
        let wantsExternal = requested != nil && requested != .native
            || lower.contains("hermes") || lower.contains("deepseek")
            || lower.contains("vm remote") || lower.contains("remote worker")
        guard wantsExternal, mode != .nativeOnly else {
            return ExecutionDecision152(
                runtime: .native, mode: mode, parallel: parallel,
                stayLocalPrivacy: false, resumeAfterDisconnect: true,
                reason: "default native-first")
        }
        let wanted: RuntimeKind152 = requested
            ?? (lower.contains("deepseek") ? .deepseek
                : lower.contains("hermes") ? .hermes : .remote)
        let cap = capabilities.first { $0.kind == wanted }
        if cap?.available == true {
            return ExecutionDecision152(
                runtime: wanted, mode: mode, parallel: parallel,
                stayLocalPrivacy: false, resumeAfterDisconnect: true,
                reason: "adapter opsional tersedia + mode mengizinkan")
        }
        return ExecutionDecision152(
            runtime: .native, mode: mode, parallel: parallel,
            stayLocalPrivacy: false, resumeAfterDisconnect: true,
            reason: "adapter \(wanted.rawValue) unavailable; "
                + "fallback native jujur")
    }

    static func currentCapabilities() -> [RuntimeCapability152] {
        let d = UserDefaults.standard
        return [
            NativeExecutionRuntime152().capability(),
            OptionalRuntimeAdapter152(
                kind: .hermes,
                enabled: d.bool(forKey: "bays_adapter_hermes_enabled"))
                .capability(),
            OptionalRuntimeAdapter152(
                kind: .deepseek,
                enabled: d.bool(forKey: "bays_adapter_deepseek_enabled"))
                .capability(),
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
        let boundKey = r.idempotencyKey + "|" + r.id + "|"
            + String(r.payload.hashValue)
        if r.idempotencyKey.isEmpty || seenKeys.contains(boundKey) {
            return false
        }
        seenKeys.insert(boundKey)
        if seenKeys.count > 5_000 { seenKeys = [boundKey] }
        if records.count > 2_000, records[r.id] == nil { return false }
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
