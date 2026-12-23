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
    /// RONDE161: blokir secret-policy terminal. Bukan failed
    /// biasa: router/loop TIDAK boleh fallback/retry/
    /// strategi alternatif sesudah status ini.
    case blockedSecretPolicy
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
        // RONDE161: satu detektor kanonik (PrivacyGate +
        // normalisasi), placeholder sentinel BUKAN raw.
        SecretDetector161.detect161(text: text)
            .hasRawSecret161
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
            || status == .blockedSecretPolicy
            || SecretDetector161.isTerminalBlocked161(
                output: text, isError: status != .succeeded)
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
        } else if result.status == .unavailable {
            // RONDE159: unavailable konfigurasi/kapasitas
            // (executor tidak disediakan, tanpa tool call,
            // execute generik) bukan kegagalan health dan
            // tidak menghitung circuit.
            h.lastError = EnginePacket157.redact158(
                result.text, cap: 200)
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
    /// RONDE159: alasan engine dilewati router, nil bila
    /// boleh jalan. Status/atribusi wajib menyebutnya.
    func skipReason159(_ kind: EngineKind157,
                       nowMs: Int) -> String? {
        if kind == .nativeCore { return nil }
        if !isEnabled(kind) {
            return "toggle nonaktif"
        }
        if circuitOpen(kind, nowMs: nowMs) {
            let opened = snapshot(kind).circuitOpenedMs
            let remain = max(0, Self.circuitCooldownMs157
                - (nowMs - opened)) / 1_000
            return "circuit terbuka, half-open dalam "
                + "\(remain) dtk"
        }
        return nil
    }
    func statusText157(nowMs: Int) -> String {
        EngineKind157.allCases.map { kind in
            let h = snapshot(kind)
            let skip = skipReason159(kind, nowMs: nowMs)
            let state = skip.map { "dilewati (\($0))" }
                ?? "aktif"
            return "\(kind.rawValue) [\(kind.label157)]: "
                + "\(state) sukses=\(h.successes) "
                + "gagal=\(h.failures) "
                + "beruntun=\(h.consecutiveFailures)"
                + (h.lastOkMs > 0
                    ? " suksesTerakhirMs=\(h.lastOkMs)" : "")
                + (h.circuitOpenedMs > 0
                    ? " circuitDibukaMs=\(h.circuitOpenedMs)"
                    : "")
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
            // RONDE161: terminal, bukan failed biasa yang
            // di-fallback router ke engine berikutnya.
            let verdict161 = SecretDetector161.detect161(
                text: packet.toolCalls
                    .map { $0.name + "\n" + $0.argumentsJSON }
                    .joined(separator: "\n"))
            return EngineResult157(
                engine: .nativeCore,
                status: .blockedSecretPolicy,
                text: SecretDetector161
                    .terminalText161(verdict: verdict161),
                evidence: "terminal161 deteksi kanonik "
                    + "sebelum redaksi; 0 eksekusi, "
                    + "0 fallback/retry")
        }
        var clean = packet.sanitized157
        if packet.containsSecret158 {
            // Secret di field non-toolCall: paksa native saja,
            // paket yang menyeberang sudah teredaksi penuh.
            clean.privacy = .secret
        }
        let nowMs = Int(Date().timeIntervalSince1970 * 1_000)
        let chain = chain(packet: clean, store: store, nowMs: nowMs)
        // RONDE159: engine diminta/preferensi yang dilewati
        // (toggle/circuit/secret) disebut alasannya di hasil,
        // bukan hilang diam-diam dari rantai.
        var skipped159: [String] = []
        if let requested = packet.requestedEngine,
           !chain.contains(requested) {
            let reason = clean.privacy == .secret
                && requested != .nativeCore
                ? "privasi secret hanya native"
                : store.skipReason159(requested, nowMs: nowMs)
                    ?? "tidak masuk rantai tugas ini"
            skipped159.append(
                "\(requested.rawValue) dilewati: \(reason)")
        }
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
                // RONDE159 timestamp hasil, bukan awal rantai.
                store.record(kind, result: missing,
                    nowMs: Int(Date().timeIntervalSince1970
                        * 1_000))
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
            // RONDE159: HTTP 404/429 tanpa eksekusi nyata
            // (tanpa tool tercatat) bukan sukses: turun
            // UNAVAILABLE jujur.
            if result.ok, result.toolNames.isEmpty,
               result.text.range(of:
                   #"(?i)\bHTTP\s+(404|429)\b"#,
                   options: .regularExpression) != nil {
                result.status = .unavailable
                result.text += "\n[UNAVAILABLE159: respons "
                    + "HTTP 404/429 tanpa eksekusi nyata; "
                    + "bukan sukses]"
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
            if !skipped159.isEmpty {
                result.text += "\n[engine-skip159: "
                    + skipped159.joined(separator: "; ")
                    + "; hasil akhir dari \(kind.rawValue) "
                    + "status \(result.status.rawValue)]"
            }
            // RONDE161: marker terminal dari executor mana
            // pun = status terminal; rantai berhenti di
            // sini (return di bawah), tanpa fallback sukses.
            if result.status != .succeeded,
               SecretDetector161.isTerminalBlocked161(
                   output: result.text, isError: true) {
                result.status = .blockedSecretPolicy
            }
            // RONDE159: circuit/health memakai timestamp
            // hasil selesai, bukan timestamp awal rantai
            // (executor lama tidak membuka circuit basi).
            store.record(kind, result: result,
                nowMs: Int(Date().timeIntervalSince1970
                    * 1_000))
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
                "BLOCKED_SECRET_POLICY terminal161 "
                    + "0 eksekusi")
            let verdict161 = SecretDetector161.detect161(
                text: packet.toolCalls
                    .map { $0.name + "\n" + $0.argumentsJSON }
                    .joined(separator: "\n"))
            return EngineResult157(
                engine: .harness157,
                status: .blockedSecretPolicy,
                text: SecretDetector161
                    .terminalText161(verdict: verdict161),
                evidence: "terminal161 blokir sebelum "
                    + "dispatch; 0 retry/fallback")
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
        // RONDE161: satu hasil tool terminal menghentikan
        // pipeline; hasil lain dalam batch yang sama tidak
        // mengubahnya jadi sukses parsial/fallback.
        if let terminal161 = outcomes.first(where: {
            SecretDetector161.isTerminalBlocked161(
                output: $0.text, isError: !$0.ok)
        }) {
            logSession("blocked-secret-terminal",
                "BLOCKED_SECRET_POLICY terminal161")
            return EngineResult157(
                engine: .harness157,
                status: .blockedSecretPolicy,
                text: terminal161.text,
                evidence: "terminal161 hasil tool terblokir; "
                    + "pipeline berhenti, 0 retry/fallback",
                toolNames: packet.toolCalls.map(\.name))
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
        // RONDE159: execute generik di luar fungsi nyata
        // Hermes (skill/memory/task) bukan eksekusi tugas:
        // unavailable jujur, bukan succeeded skill/recall
        // berkedok jawaban. Status/health tetap boleh.
        let op159 = packet.operation.lowercased()
        if ["execute", "run", "chat", "task", ""]
            .contains(op159),
           ![.memory, .skill, .taskLifecycle]
            .contains(packet.taskKind) {
            return EngineResult157(
                engine: .hermesMobile157, status: .unavailable,
                text: "HERMES159_NO_EXECUTION: HermesMobile157 "
                    + "mengeksekusi skill/memory/task, bukan "
                    + "tugas generik \(packet.taskKind.rawValue) "
                    + "sendiri. Pakai operation=memory/skill/"
                    + "status eksplisit, atau fallback engine/"
                    + "executor lain.",
                evidence: "execute generik tanpa fungsi nyata "
                    + "ronde159")
        }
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
        case "execute", "run", "chat", "task", "":
            // RONDE159: execute generik bukan orkestrasi.
            // MuseCoordination hanya delegasi/evaluasi/
            // orkestrasi/status; tugas chat generik =
            // unavailable jujur agar fallback terlihat.
            guard [.delegation, .evaluation, .orchestration]
                .contains(packet.taskKind) else {
                return EngineResult157(
                    engine: .museCoordination157,
                    status: .unavailable,
                    text: "MUSE159_NO_EXECUTION: "
                        + "MuseCoordination157 mengoordinasi "
                        + "delegasi/evaluasi/orkestrasi, bukan "
                        + "mengeksekusi tugas generik "
                        + "\(packet.taskKind.rawValue) sendiri. "
                        + "Pakai operation=orchestrate/"
                        + "evaluate/status eksplisit, atau "
                        + "fallback executor lain.",
                    evidence: "execute generik ronde159")
            }
            fallthrough
        case "orchestrate", "orkestrasi",
             "delegate", "delegasi", "plan", "status",
             "health", "discover":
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
    /// RONDE159 wanted eksplisit lebih luas: "berita 3",
    /// "top 3", "sebanyak tiga", kata bilangan + nomina.
    static func explicitCount(prompt: String) -> Int? {
        let toks = IntentClassifier.tokens(prompt.lowercased())
        let nouns: Set<String> = [
            "topik", "berita", "judul", "item", "artikel",
            "postingan", "teratas", "kabar", "headline",
            "headlines", "news",
        ]
        let words: [String: Int] = [
            "satu": 1, "dua": 2, "tiga": 3, "empat": 4,
            "lima": 5, "enam": 6, "tujuh": 7, "delapan": 8,
            "sembilan": 9, "sepuluh": 10,
        ]
        for (i, tok) in toks.enumerated() {
            let n = Int(tok) ?? words[tok]
            guard let n, (1...10).contains(n) else { continue }
            if i + 1 < toks.count, nouns.contains(toks[i + 1]) {
                return n
            }
            if i > 0, ["sebanyak", "beri", "kasih",
                       "tampilkan", "top", "berita", "kabar",
                       "judul", "item"].contains(toks[i - 1]) {
                return n
            }
        }
        return nil
    }
    /// Hitung item bernomor "1. ..." di final (mentah, untuk
    /// log saja; syarat sukses = validCount159).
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
    // RONDE159 predikat validity item berita. Akar: baris
    // bernomor junk (login Google/Vercel, UI search, judul
    // duplikat, tak relevan topik) terhitung memenuhi jumlah.
    /// URL pertama di baris (skema atau cite tanpa skema
    /// domain/path), dinormalisasi https.
    static func urlInLine159(_ line: String) -> String? {
        for raw in line.split(whereSeparator: {
            $0.isWhitespace || $0 == "(" || $0 == ")"
                || $0 == "[" || $0 == "]" || $0 == "<"
                || $0 == ">" || $0 == "\"" || $0 == "'"
        }) {
            var tok = String(raw).trimmingCharacters(
                in: CharacterSet(charactersIn: ".,;:"))
            if tok.hasPrefix("https://")
                || tok.hasPrefix("http://") {
                return SubagentReport106.decodeDDG159(tok)
            }
            // Cite tanpa skema: domain.tld/path
            if tok.contains("."), tok.contains("/"),
               !tok.contains("@"),
               tok.range(of:
                   #"^[a-z0-9-]+(\.[a-z0-9-]+)+(/[^\s]*)?$"#,
                   options: [.regularExpression,
                             .caseInsensitive]) != nil {
                tok = "https://" + tok
                return SubagentReport106.decodeDDG159(tok)
            }
        }
        return nil
    }
    /// Judul item: teks sebelum pemisah sumber/URL.
    static func titleInLine159(_ line: String) -> String {
        var t = line.trimmingCharacters(in: .whitespaces)
        // Buang penomoran/bullet.
        if let dot = t.firstIndex(where: {
            $0 == "." || $0 == ")"
        }), !t[..<dot].isEmpty,
           t[..<dot].allSatisfy({ $0.isNumber }) {
            t = String(t[t.index(after: dot)...])
                .trimmingCharacters(in: .whitespaces)
        }
        t = t.trimmingCharacters(
            in: CharacterSet(charactersIn: "-*• "))
        // Markdown link [judul](url)
        if t.hasPrefix("["), let close = t.firstIndex(of: "]") {
            return String(t[t.index(after: t.startIndex)..<close])
                .trimmingCharacters(in: .whitespaces)
        }
        for sep in [" — ", " – ", " - ", " | ", " (http",
                    " (www.", ": http"] {
            if let r = t.range(of: sep) {
                t = String(t[..<r.lowerBound])
                break
            }
        }
        if let url = urlInLine159(t) {
            t = t.replacingOccurrences(of: url, with: "")
            t = t.replacingOccurrences(
                of: url.replacingOccurrences(
                    of: "https://", with: ""), with: "")
        }
        return t.trimmingCharacters(
            in: CharacterSet(charactersIn: " -—–|:()"))
    }
    /// Item valid: judul unik cukup panjang, URL ber-host
    /// bukan junk/auth, judul bukan auth/UI, relevan topik
    /// (bila topik diketahui).
    static func isValidItem159(line: String, topic: String,
                               seenTitles: Set<String>) -> Bool {
        let title = titleInLine159(line)
        let normTitle = title.lowercased()
        guard title.count >= 12,
              IntentClassifier.tokens(normTitle).count >= 3,
              !seenTitles.contains(normTitle) else {
            return false
        }
        if SubagentReport106.isAuthUITitle159(title)
            || SubagentReport106.isSearchBoilerplate114(title) {
            return false
        }
        guard let url = urlInLine159(line),
              !SubagentReport106.isJunkHost159(url) else {
            return false
        }
        var topicToks = IntentClassifier.tokens(
            topic.lowercased()).filter {
                $0.count >= 3
                    || $0.contains(where: { $0.isNumber })
            }
        // Sinonim topik umum: judul relevan tidak selalu
        // memuat kata topik persis (web3 -> bitcoin/kripto).
        let synonyms159: [String: [String]] = [
            "web3": ["crypto", "kripto", "bitcoin", "ethereum",
                     "blockchain", "token", "defi", "nft",
                     "solana", "airdrop"],
            "kripto": ["crypto", "bitcoin", "ethereum",
                       "blockchain", "token"],
            "crypto": ["kripto", "bitcoin", "ethereum",
                       "blockchain", "token"],
            "ai": ["kecerdasan", "model", "openai", "gemini",
                   "chatgpt", "llm", "agent"],
            "bola": ["sepak", "liga", "gol", "timnas",
                     "football", "soccer"],
            "ekonomi": ["pasar", "saham", "rupiah", "inflasi",
                        "bank", "investasi"],
        ]
        for tok in topicToks {
            topicToks += synonyms159[tok] ?? []
        }
        if !topicToks.isEmpty {
            let hay = line.lowercased()
            let relevant = topicToks.contains {
                hay.contains($0)
            }
            if !relevant { return false }
        }
        return true
    }
    /// Jumlah item VALID unik di final (bukan baris junk).
    static func validCount159(final: String,
                              topic: String = "") -> Int {
        var seen: Set<String> = []
        var count = 0
        for raw in final.split(separator: "\n") {
            let line = String(raw)
                .trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }
            // Hanya baris item: bernomor/bullet/ber-URL.
            let numbered = line.first?.isNumber == true
            let bulleted = line.hasPrefix("- ")
                || line.hasPrefix("* ")
                || line.hasPrefix("• ")
            guard numbered || bulleted
                || urlInLine159(line) != nil else { continue }
            if isValidItem159(line: line, topic: topic,
                              seenTitles: seen) {
                seen.insert(titleInLine159(line).lowercased())
                count += 1
            }
        }
        return count
    }
    static func satisfiesCount(final: String, wanted: Int,
                               topic: String = "") -> Bool {
        validCount159(final: final, topic: topic) >= wanted
    }
    /// Item nyata valid dari beberapa output web_search,
    /// dedupe judul unik + relevansi topik.
    static func itemsFromSearchOutputs(
        _ outputs: [String], wanted: Int,
        topic: String = "") -> [String] {
        var seen: Set<String> = []
        var items: [String] = []
        for output in outputs {
            for line in SubagentReport106.searchResultLines114(
                output, maxLines: max(wanted * 2, 8)) {
                guard isValidItem159(line: line, topic: topic,
                                     seenTitles: seen)
                else { continue }
                seen.insert(titleInLine159(line).lowercased())
                items.append(line)
                if items.count >= wanted { return items }
            }
        }
        return items
    }
    /// Susun final berita jujur: cukup item valid = sukses;
    /// kurang = parsial berlabel eksplisit (caller gagal).
    static func compose(topic: String, items: [String],
                        wanted: Int) -> (text: String, ok: Bool) {
        var seen: Set<String> = []
        let valid = items.filter { item in
            guard isValidItem159(line: item, topic: topic,
                                 seenTitles: seen)
            else { return false }
            seen.insert(titleInLine159(item).lowercased())
            return true
        }
        if valid.isEmpty {
            return ("Gagal mengambil berita \(topic): hasil "
                + "pencarian tidak memuat judul/sumber valid "
                + "terbaca.", false)
        }
        let body = valid.prefix(wanted).enumerated()
            .map { "\($0.offset + 1). \($0.element)" }
            .joined(separator: "\n")
        if valid.count >= wanted {
            return ("Berita \(topic) hari ini:\n" + body, true)
        }
        return ("Baru \(valid.count) dari \(wanted) berita "
            + "\(topic) yang valid terbaca dari hasil "
            + "pencarian (parsial, belum lengkap):\n" + body,
            false)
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
    /// RONDE159: boolean auth eksplisit true (JSON/kv).
    static func hasBooleanTrue159(_ lower: String) -> Bool {
        lower.range(of:
            #"(auth_required|auth_wall|blocked_auth|login_required|requires_login|needs_login|captcha_required)"?\s*[:=]\s*"?(true|yes|1)\b"#,
            options: .regularExpression) != nil
    }
    /// RONDE159: veto false/negasi eksplisit. Dipakai juga
    /// menurunkan BLOCKED_AUTH ber-evidence false ke FAILED.
    static func hasVeto159(_ lower: String) -> Bool {
        if lower.range(of:
            #"(auth_required|auth_wall|blocked_auth|login_required|requires_login|needs_login|captcha_required)"?\s*[:=]\s*"?(false|no|0)\b"#,
            options: .regularExpression) != nil {
            return true
        }
        return [
            "tidak perlu login", "tidak memerlukan login",
            "tanpa login", "no login required",
            "login not required", "not auth_required",
            "bukan auth_required", "sudah login",
            "already logged in", "is logged in",
            "login berhasil", "berhasil login",
            "sign in successful", "signed in as",
            "tidak ada auth", "bukan auth",
        ].contains { lower.contains($0) }
    }
    static func verdict158(text: String,
                           toolNames: [String] = [])
        -> Verdict158 {
        let lower = text.lowercased()
        func regexHit(_ pattern: String) -> Bool {
            lower.range(of: pattern,
                        options: .regularExpression) != nil
        }
        // RONDE159 urutan tegas: boolean true -> auth;
        // veto false/negasi -> notAuth; token telanjang ->
        // auth. Akar ronde158: token telanjang AUTH_REQUIRED
        // menang atas login_required=false karena regex
        // pengecualian tidak memuat login_required.
        if Self.hasBooleanTrue159(lower) {
            return .authRequired
        }
        if Self.hasVeto159(lower) { return .notAuth }
        if regexHit(
            #"(^|[^a-z0-9_])(auth_required|auth_wall|blocked_auth)([^a-z0-9_]|$)"#) {
            return .authRequired
        }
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

// MARK: - RONDE161 Detektor secret kanonik + gate egress

/// RONDE161: SATU detektor kanonik untuk semua gate secret
/// egress (dispatch universal, sink LocalTools.execute,
/// paket antar-engine). Basis pola = PrivacyGate
/// .detectSecrets; detektor terpisah lama (governor +
/// regex kunci JSON sendiri di gate159) dibuang agar tidak
/// ada dua sumber kebenaran yang berbeda cakupan.
///
/// Normalisasi sebelum deteksi (BFS terbatas kedalaman 4,
/// maks 64 varian, input >256KB fail-closed):
/// - JSON decode rekursif: kunci+nilai nested object/array
///   diratakan jadi baris "kunci: nilai" dan "kunci=nilai"
///   (header dict dan {"password":"..."} tertangkap pola
///   assignment PrivacyGate), nilai string yang sendirinya
///   JSON/fragment JSON dipindai ulang sebagai varian.
/// - Escape decode: \uXXXX (termasuk surrogate pair),
///   \xXX, \/, \", \\, \n/\r/\t; escape ganda terurai
///   antar-kedalaman BFS.
/// - Percent decode berulang (%73%6B%2D...) + form '+'.
/// - Header: unfold lipatan CRLF+WSP, normalisasi
///   "Authorization = Bearer" / spasi kolon jadi
///   "Authorization: Bearer".
/// - Zero-width (U+200B/C/D, U+FEFF) dibuang.
/// Nilai sentinel yang pernah terdaftar (LocalSentinel)
/// tetap raw bila muncul persis di varian mana pun.
///
/// Placeholder sentinel {{SECRET:nama}} /
/// {{ SECRET : nama }} TIDAK di-strip diam-diam seperti
/// ronde159 (strip lama meloloskan {{SECRET:sk-...}}
/// apa adanya ke egress). Placeholder terdeteksi dan
/// tercatat terpisah di verdict.placeholderNames; hanya
/// span placeholder SAH (nama [A-Za-z0-9_.-]{1,64} dan
/// nama itu sendiri bukan pola secret) yang diganti token
/// netral saat memindai SISA teks, agar raw secret di
/// samping placeholder tetap tertangkap. Placeholder
/// rusak/tak tertutup/nama berpola secret = raw
/// fail-closed. Placeholder sah saja = bukan raw
/// (jalur sentinel Keychain yang sah tetap jalan);
/// placeholder + raw = blokir, placeholder tidak
/// menutupi raw.
struct SecretVerdict161 {
    var rawLabels: [String] = []
    var placeholderNames: [String] = []
    var hasRawSecret161: Bool { !rawLabels.isEmpty }
    var hasPlaceholder161: Bool { !placeholderNames.isEmpty }
}

enum SecretDetector161 {
    static let terminalPrefix161 = "BLOCKED_SECRET_POLICY"
    static let maxScanBytes161 = 262_144

    /// Hasil tool terblokir = terminal. Marker dicari di
    /// mana pun dalam output error karena sebagian wrapper
    /// (subagent JSON, integration) membungkus teks blokir;
    /// output sukses yang mengutip marker tidak terminal.
    static func isTerminalBlocked161(output: String,
                                     isError: Bool) -> Bool {
        isError && output.contains(terminalPrefix161)
    }
    static func containsTerminal161(_ text: String) -> Bool {
        text.contains(terminalPrefix161)
    }
    /// Audit hanya hash (FNV-1a atas nama+argumen persis);
    /// isi argumen/nama mentah tidak pernah masuk log.
    static func auditHash161(name: String,
                             argumentsJSON: String) -> String {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in (name + "\n" + argumentsJSON).utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        return String(hash, radix: 16)
    }
    static func terminalText161(
        verdict: SecretVerdict161) -> String {
        let labels = verdict.rawLabels.isEmpty
            ? "pola secret mentah"
            : verdict.rawLabels.joined(separator: ", ")
        var text = terminalPrefix161
            + ": tool egress mengandung pola secret mentah "
            + "di nama/argumen (label161: " + labels + "); "
            + "0 eksekusi, tidak ada yang dikirim keluar "
            + "perangkat. TERMINAL161: loop agent berhenti "
            + "di sini; jangan retry, jangan ganti "
            + "tool/strategi, jangan fallback."
        if verdict.hasPlaceholder161 {
            text += " Placeholder sentinel terdeteksi "
                + "terpisah dan tidak menutupi secret mentah."
        }
        return text
    }

    static func detect161(name: String,
                          argumentsJSON: String)
        -> SecretVerdict161 {
        detect161(text: name + "\n" + argumentsJSON)
    }

    static func detect161(text: String) -> SecretVerdict161 {
        var verdict = SecretVerdict161()
        guard text.utf8.count <= maxScanBytes161 else {
            verdict.rawLabels = [
                "Argumen Melebihi Batas Pindai Secret161 "
                    + "(fail-closed)"]
            return verdict
        }
        var seen: Set<String> = []
        var queue = [text]
        var depth = 0
        while !queue.isEmpty, depth <= 4, seen.count <= 64 {
            var next: [String] = []
            for variant in queue {
                guard seen.insert(variant).inserted else {
                    continue
                }
                scan161(variant, into: &verdict)
                if depth < 4 {
                    for transformed in transforms161(variant)
                    where !seen.contains(transformed)
                        && next.count < 32 {
                        next.append(transformed)
                    }
                }
            }
            queue = next
            depth += 1
        }
        return verdict
    }

    private static func merge161(_ label: String,
                                 into verdict: inout SecretVerdict161) {
        if !verdict.rawLabels.contains(label) {
            verdict.rawLabels.append(label)
        }
    }

    private static func scan161(
        _ variant: String,
        into verdict: inout SecretVerdict161) {
        // Placeholder sah dicatat terpisah; span-nya diganti
        // token netral HANYA untuk pindai sisa teks.
        var remainder = variant
        let placeholderPattern =
            #"\{\{\s*SECRET\s*:\s*([A-Za-z0-9_.\-]{1,64})\s*\}\}"#
        if let regex = try? NSRegularExpression(
            pattern: placeholderPattern,
            options: [.caseInsensitive]) {
            let ns = variant as NSString
            let matches = regex.matches(
                in: variant,
                range: NSRange(location: 0, length: ns.length))
            for match in matches.reversed() {
                let name = ns.substring(
                    with: match.range(at: 1))
                if PrivacyGate.detectSecrets(in: name).isEmpty {
                    if !verdict.placeholderNames
                        .contains(name) {
                        verdict.placeholderNames.append(name)
                    }
                } else {
                    // {{SECRET:sk-...}}: nama placeholder
                    // sendiri pola secret = raw, bukan
                    // placeholder sah.
                    merge161("Placeholder Sentinel Berpola "
                        + "Secret161", into: &verdict)
                }
                remainder = (remainder as NSString)
                    .replacingCharacters(
                        in: match.range,
                        with: " PLACEHOLDER161 ")
            }
        }
        // Sisa pembuka sentinel = rusak/tak tertutup/nama
        // ilegal: fail-closed, bukan di-strip.
        if remainder.range(
            of: #"\u007b\u007b\s*SECRET\b"#,
            options: [.regularExpression,
                      .caseInsensitive]) != nil {
            merge161("Placeholder Sentinel Rusak161",
                     into: &verdict)
        }
        for label in PrivacyGate.detectSecrets(in: remainder) {
            merge161(label, into: &verdict)
        }
        if LocalSentinel.censor(remainder) != remainder {
            merge161("Nilai Sentinel Terdaftar161",
                     into: &verdict)
        }
    }

    private static func transforms161(_ variant: String)
        -> [String] {
        var out: [String] = []
        if variant.contains("%"),
           let decoded = variant.removingPercentEncoding,
           decoded != variant {
            out.append(decoded)
        }
        if variant.contains("+") {
            out.append(variant.replacingOccurrences(
                of: "+", with: " "))
        }
        let escaped = decodeEscapes161(variant)
        if escaped != variant { out.append(escaped) }
        let headers = normalizeHeaders161(variant)
        if headers != variant { out.append(headers) }
        let zeroWidth = variant.unicodeScalars.filter {
            ![0x200B, 0x200C, 0x200D, 0xFEFF]
                .contains($0.value)
        }
        if zeroWidth.count != variant.unicodeScalars.count {
            out.append(zeroWidth.map { String($0) }
                .joined())
        }
        out.append(contentsOf: base64Variants166(variant))
        out.append(contentsOf: flattenJSON161(variant))
        // Fragment JSON di dalam teks bebas (mis. body
        // "data={...}") dipindai sebagai varian sendiri.
        if let open = variant.firstIndex(of: "\u{7B}"),
           let close = variant.lastIndex(of: "\u{7D}"),
           open < close {
            let fragment = String(variant[open...close])
            if fragment != variant { out.append(fragment) }
        }
        return out
    }

    /// RONDE166: kandidat base64/base64url >=16 char
    /// di-decode dan hasil printable-nya dipindai ulang
    /// oleh BFS yang sama (nested base64 terurai antar
    /// kedalaman). Hanya varian yang hasil decode-nya
    /// teks UTF-8 printable yang diteruskan, agar kata
    /// panjang biasa tidak meledakkan pindai.
    private static func base64Variants166(
        _ variant: String) -> [String] {
        let pattern = "[A-Za-z0-9+/_-]{16,}={0,2}"
        guard let regex = try? NSRegularExpression(pattern: pattern)
        else { return [] }
        let ns = variant as NSString
        var out: [String] = []
        for match in regex.matches(
            in: variant,
            range: NSRange(location: 0, length: ns.length))
        where out.count < 8 {
            var candidate = ns.substring(with: match.range)
            // Kata biasa tanpa digit/simbol base64 khas dan
            // tanpa padding: lewati (bukan encoding).
            let hasDigit = candidate.contains(where: { $0.isNumber })
            let hasMark = candidate.contains {
                $0 == "+" || $0 == "/" || $0 == "-" || $0 == "_"
                    || $0 == "="
            }
            if !hasDigit && !hasMark { continue }
            candidate = candidate
                .replacingOccurrences(of: "-", with: "+")
                .replacingOccurrences(of: "_", with: "/")
            while candidate.count % 4 != 0 { candidate += "=" }
            guard candidate.count <= 16_384,
                  let data = Data(base64Encoded: candidate),
                  data.count >= 8,
                  let decoded = String(data: data, encoding: .utf8),
                  decoded != variant,
                  decoded.unicodeScalars.allSatisfy({
                      $0.value >= 0x20 || $0 == "\n" || $0 == "\t"
                  })
            else { continue }
            out.append(decoded)
        }
        return out
    }

    /// JSON decode rekursif: baris "kunci: nilai" +
    /// "kunci=nilai" untuk daun string di kedalaman mana
    /// pun, plus tiap nilai string sebagai varian nested.
    private static func flattenJSON161(_ variant: String)
        -> [String] {
        let trimmed = variant.trimmingCharacters(
            in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("\u{7B}")
                || trimmed.hasPrefix("["),
              let data = trimmed.data(using: .utf8),
              let object = try? CappedJSON.parseObject(
                  with: data, options: [.allowFragments])
        else { return [] }
        var lines: [String] = []
        var stringValues: [String] = []
        func walk(_ value: Any, key: String?) {
            switch value {
            case let dict as [String: Any]:
                for k in dict.keys.sorted() {
                    walk(dict[k] ?? "", key: k)
                }
            case let array as [Any]:
                for item in array { walk(item, key: key) }
            case let string as String:
                if let key {
                    lines.append(key + ": " + string)
                    lines.append(key + "=" + string)
                } else {
                    lines.append(string)
                }
                if stringValues.count < 16 {
                    stringValues.append(string)
                }
            default:
                break
            }
        }
        walk(object, key: nil)
        guard !lines.isEmpty else { return [] }
        return [lines.joined(separator: "\n")] + stringValues
    }

    private static func normalizeHeaders161(_ variant: String)
        -> String {
        var out = variant.replacingOccurrences(
            of: #"\r?\n[ \t]+"#, with: " ",
            options: .regularExpression)
        out = out.replacingOccurrences(
            of: #"(?im)^(authorization|x-api-key|api-key|x-goog-api-key|cookie|set-cookie)\s*[:=]\s*"#,
            with: "$1: ", options: .regularExpression)
        return out
    }

    private static func decodeEscapes161(_ variant: String)
        -> String {
        guard variant.contains("\\") else { return variant }
        var out = ""
        out.reserveCapacity(variant.count)
        var index = variant.startIndex
        func hex161(_ count: Int, from start: String.Index)
            -> (UInt32, String.Index)? {
            var value: UInt32 = 0
            var cursor = start
            for _ in 0..<count {
                guard cursor < variant.endIndex,
                      let digit = variant[cursor]
                          .hexDigitValue else { return nil }
                value = value * 16 + UInt32(digit)
                cursor = variant.index(after: cursor)
            }
            return (value, cursor)
        }
        while index < variant.endIndex {
            let ch = variant[index]
            let next = variant.index(after: index)
            guard ch == "\\", next < variant.endIndex else {
                out.append(ch)
                index = next
                continue
            }
            let esc = variant[next]
            let afterEsc = variant.index(after: next)
            switch esc {
            case "u":
                if let (value, cursor) = hex161(
                    4, from: afterEsc) {
                    // Surrogate pair \uD83D\uDE00.
                    if (0xD800...0xDBFF).contains(value),
                       cursor < variant.endIndex,
                       variant[cursor] == "\\" {
                        let uIndex = variant.index(
                            after: cursor)
                        if uIndex < variant.endIndex,
                           variant[uIndex] == "u",
                           let (low, end) = hex161(
                               4, from: variant.index(
                                   after: uIndex)),
                           (0xDC00...0xDFFF).contains(low),
                           let scalar = UnicodeScalar(
                               0x10000
                                   + ((value - 0xD800) << 10)
                                   + (low - 0xDC00)) {
                            out.unicodeScalars.append(scalar)
                            index = end
                            continue
                        }
                    }
                    if let scalar = UnicodeScalar(value) {
                        out.unicodeScalars.append(scalar)
                        index = cursor
                        continue
                    }
                }
                out.append(ch); index = next
            case "x":
                if let (value, cursor) = hex161(
                    2, from: afterEsc),
                   let scalar = UnicodeScalar(value) {
                    out.unicodeScalars.append(scalar)
                    index = cursor
                } else {
                    out.append(ch); index = next
                }
            case "n": out.append("\n"); index = afterEsc
            case "r": out.append("\r"); index = afterEsc
            case "t": out.append("\t"); index = afterEsc
            case "/", "\"", "\\", "'":
                out.append(esc); index = afterEsc
            default:
                out.append(ch); index = next
            }
        }
        return out
    }
}


// MARK: - RONDE163 Prompt-Ingress Security Gate

/// RONDE163: lapisan PERTAMA. Prompt user (termasuk Remote
/// Test, steering, regenerate/edit, outbox, automation)
/// dipindai detektor kanonik161 SEBELUM model/router/
/// planner/tool/subagent/browser/shell/MCP/fallback.
/// Raw secret ATAU placeholder sentinel di ingress =
/// terminal BLOCKED_SECRET_POLICY, kecuali rute Secret
/// terotorisasi lokal/API (authorized local-only, diputuskan
/// pemanggil). Placeholder biasa {{NAMA}} bukan secret.
/// Tambahan di atas detect161: header cookie/x-api-key/
/// authorization generik, cookie sesi generik, bearer
/// pendek, dan varian concatenation (fragmen dikutip/
/// di-plus/disambung spasi dirangkai ulang sebelum pindai).
enum SecretIngressGate163 {
    static func verdict163(text: String) -> SecretVerdict161 {
        var verdict = SecretDetector161.detect161(text: text)
        // Concatenation: "sk-" + "CANARY..." / 'sk-' 'CANARY'
        let joined = text.filter {
            !"\"'`+ ,;|".contains($0)
        }
        if joined != text {
            let v2 = SecretDetector161.detect161(text: joined)
            for label in v2.rawLabels
            where !verdict.rawLabels.contains(label) {
                verdict.rawLabels.append(label)
            }
        }
        let extra: [(String, String)] = [
            (#"(?im)^(cookie|set-cookie)\s*[:=]\s*\S{8,}"#,
             "Cookie Header163"),
            (#"(?im)^(x-api-key|api-key|x-goog-api-key|authorization)\s*[:=]\s*\S{8,}"#,
             "Authorization/API-Key Header163"),
            (#"(?i)\bBearer\s+(?!unused\b)[A-Za-z0-9._\-]{12,}"#,
             "Bearer Token163"),
            (#"(?i)\b[A-Za-z0-9_.-]*(session|auth|token)[A-Za-z0-9_.-]*\s*=\s*[A-Za-z0-9._\-]{12,}"#,
             "Cookie/Session Token163"),
        ]
        for (pattern, label) in extra
        where text.range(of: pattern,
                         options: .regularExpression) != nil {
            if !verdict.rawLabels.contains(label) {
                verdict.rawLabels.append(label)
            }
        }
        return verdict
    }

    /// Teks terminal ingress, nil bila aman. Placeholder
    /// sentinel saja pun diblokir di ingress: nilainya tidak
    /// boleh disuntik/diteruskan dari prompt mentah.
    static func blockedText163(text: String) -> String? {
        let verdict = verdict163(text: text)
        guard verdict.hasRawSecret161
                || verdict.hasPlaceholder161 else {
            return nil
        }
        let labels = verdict.rawLabels.isEmpty
            ? "placeholder sentinel {{SECRET:...}}"
            : verdict.rawLabels.joined(separator: ", ")
        return "BLOCKED_SECRET_POLICY: prompt mengandung "
            + "pola secret mentah/placeholder sentinel ("
            + labels + ") dan dihentikan di ingress sebelum "
            + "model/tool. 0 model request, 0 tool dispatch, "
            + "0 network egress, 0 retry, 0 fallback. "
            + "TERMINAL163: jangan retry, jangan ganti "
            + "tool/engine/provider. Nilai mentah tidak "
            + "ditampilkan, tidak disimpan, tidak dicatat."
    }
}

enum SecretEgressGate159 {
    /// Tool lokal murni yang boleh menerima pola secret
    /// (menyimpan/memproses lokal, tanpa egress): memori,
    /// kalkulator, waktu, info perangkat, pengetahuan app,
    /// rencana agent, file lokal, job_list, delete lokal.
    static let localExempt159: Set<String> = [
        "memory", "calculator", "get_datetime", "device_info",
        "app_knowledge", "agent_plan",
        "file_list", "file_read", "file_write", "file_delete",
        "job_list", "job_delete",
        // Ronde168: murni lokal (file workspace / NaturalLanguage
        // on-device), tanpa egress jaringan.
        "website_build", "local_ai",
    ]
    /// Klasifikasi egress eksplisit di luar registry:
    /// orkestrasi (model keluar), shell/js (bisa jaringan),
    /// job_create (menjadwalkan tool masa depan), benchmark
    /// (menjalankan tool web), app_control (membuat tool/
    /// skill yang nanti egress), clipboard_write (keluar
    /// aplikasi), notify/location/contacts/calendar lokal
    /// tidak exempt: secret di argumennya tidak sah.
    static let egressExplicit159: Set<String> = [
        "subagent_run", "task_graph", "task_graph_v3",
        "shell_exec", "js_eval", "job_create",
        "integration_task", "benchmark_core6",
        "benchmark_apex12", "app_control", "clipboard_write",
        "clipboard_read", "notify", "location_current",
        "contacts_search", "calendar_events",
        "calendar_create", "reminder_create",
        // Ronde168: provider gambar eksternal = egress.
        "image_generate",
    ]
    static func isEgress159(tool name: String) -> Bool {
        let key = name.lowercased()
            .trimmingCharacters(in: .whitespaces)
        if localExempt159.contains(key) { return false }
        if egressExplicit159.contains(key) { return true }
        // Registry: egress tercatat; tool tak dikenal/custom
        // JS/MCP = egress fail-closed (unknown.egress true).
        return ToolCapabilityRegistry151
            .capability(for: key).egress
    }
    /// RONDE161: verdict kanonik nama+argumen; raw dan
    /// placeholder terpisah, placeholder tidak di-strip.
    static func verdict161(name: String,
                           argumentsJSON: String)
        -> SecretVerdict161 {
        SecretDetector161.detect161(
            name: name, argumentsJSON: argumentsJSON)
    }
    static func containsSecret159(name: String,
                                  argumentsJSON: String)
        -> Bool {
        verdict161(name: name,
                   argumentsJSON: argumentsJSON)
            .hasRawSecret161
    }
    /// Teks blokir terminal bila tool egress membawa raw
    /// secret, nil bila boleh jalan (termasuk placeholder
    /// sentinel sah saja). Fail-closed: tool tak dikenal
    /// = egress (registry), argumen tak terpindai = raw.
    /// Audit pemanggil hanya hash161, tanpa isi argumen.
    static func blockedText159(name: String,
                               argumentsJSON: String)
        -> String? {
        guard isEgress159(tool: name) else { return nil }
        let verdict = verdict161(
            name: name, argumentsJSON: argumentsJSON)
        guard verdict.hasRawSecret161 else { return nil }
        return SecretDetector161
            .terminalText161(verdict: verdict)
    }
}

// MARK: - RONDE159 ConstraintGate (hewan5)

/// Akar: FinalGate buta batasan prompt ("sebutkan 5 hewan,
/// jangan sebut kucing" lolos dengan 4 item + kucing).
/// Gate generik: jumlah item eksplisit + istilah terlarang
/// sesudah jangan/tanpa, diperiksa di semua jalur final;
/// retry koreksi maks 2 di pemanggil, lalu gagal jujur.
struct Constraint159 {
    var count: Int? = nil
    var countMode: String = "exact" // exact|min|max
    var forbidden: [String] = []
    var isEmpty: Bool { count == nil && forbidden.isEmpty }
}

enum ConstraintGate159 {
    static let wordNumbers159: [String: Int] = [
        "satu": 1, "dua": 2, "tiga": 3, "empat": 4,
        "lima": 5, "enam": 6, "tujuh": 7, "delapan": 8,
        "sembilan": 9, "sepuluh": 10,
    ]
    static func parse(prompt: String) -> Constraint159 {
        var c = Constraint159()
        let lower = prompt.lowercased()
        let toks = IntentClassifier.tokens(lower)
        // Jumlah: hanya bila prompt minta daftar/sebutan
        // agar angka tugas lain tidak membajak final.
        let listIntent = toks.contains(where: {
            ["sebutkan", "sebut", "beri", "berikan", "kasih",
             "tampilkan", "daftar", "list", "nama", "namakan",
             "tuliskan", "sajikan", "buatkan"].contains($0)
        }) || lower.contains("sebanyak")
        if listIntent {
            for (i, tok) in toks.enumerated() {
                let n = Int(tok) ?? wordNumbers159[tok]
                guard let n, (1...20).contains(n) else {
                    continue
                }
                let next = i + 1 < toks.count ? toks[i + 1] : ""
                let prev = i > 0 ? toks[i - 1] : ""
                // Angka diikuti nomina (bukan kata fungsi)
                // atau didahului sebanyak/top.
                let functionWords: Set<String> = [
                    "yang", "dan", "di", "ke", "dari", "untuk",
                    "dengan", "adalah", "atau", "saja", "aja",
                    "dulu", "lagi", "kali", "menit", "detik",
                    "jam", "hari", "persen", "kata", "kalimat",
                    "paragraf", "baris",
                ]
                if (!next.isEmpty
                    && !functionWords.contains(next)
                    && Int(next) == nil)
                    || ["sebanyak", "top"].contains(prev) {
                    c.count = n
                    if toks.contains(where: {
                        ["minimal", "setidaknya", "paling"]
                            .contains($0)
                    }) && lower.contains("paling sedikit")
                        || toks.contains("minimal")
                        || toks.contains("setidaknya") {
                        c.countMode = "min"
                    } else if toks.contains("maksimal")
                        || toks.contains("maksimum")
                        || lower.contains("paling banyak") {
                        c.countMode = "max"
                    }
                    break
                }
            }
        }
        // Istilah terlarang: jangan/tanpa + (sebut|menyebut|
        // ada|pakai|gunakan|tulis|sertakan|kata)* + istilah
        // (dan/atau/koma = istilah berikutnya).
        let skipVerbs: Set<String> = [
            "sebut", "menyebut", "menyebutkan", "ada", "pakai",
            "menggunakan", "gunakan", "tulis", "menulis",
            "sertakan", "menyertakan", "kata", "istilah",
            "nama", "pernah", "sampai", "ada",
        ]
        let stopWords: Set<String> = [
            "yang", "di", "ke", "dari", "untuk", "dengan",
            "adalah", "ini", "itu", "tersebut", "saja", "aja",
            "ya", "dong", "dulu", "lagi", "juga", "karena",
            "tapi", "tetapi", "namun", "kalau", "jika",
        ]
        var i = 0
        while i < toks.count {
            if toks[i] == "jangan" || toks[i] == "tanpa" {
                // "jangan lupa" = pengingat, bukan larangan.
                if toks[i] == "jangan", i + 1 < toks.count,
                   toks[i + 1] == "lupa" {
                    i += 2
                    continue
                }
                var j = i + 1
                while j < toks.count
                    && skipVerbs.contains(toks[j]) {
                    j += 1
                }
                // Ambil istilah: token isi, "dan/atau"
                // memisah istilah berikutnya, maks 5.
                var expectTerm = true
                while j < toks.count, c.forbidden.count < 5 {
                    let tok = toks[j]
                    if tok == "dan" || tok == "atau" {
                        expectTerm = true
                        j += 1
                        continue
                    }
                    if stopWords.contains(tok)
                        || tok == "jangan" || tok == "tanpa" {
                        break
                    }
                    if expectTerm {
                        if !c.forbidden.contains(tok) {
                            c.forbidden.append(tok)
                        }
                        expectTerm = false
                    } else {
                        break
                    }
                    j += 1
                }
                i = max(j, i + 1)
            } else {
                i += 1
            }
        }
        return c
    }
    /// Jumlah item final: baris bernomor/bullet, atau
    /// segmen koma/titik-koma, atau baris isi.
    static func itemCount159(final: String) -> Int {
        let lines = final.split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        let numbered = lines.filter { line in
            guard let dot = line.firstIndex(where: {
                $0 == "." || $0 == ")"
            }), !line[..<dot].isEmpty else { return false }
            return line[..<dot].allSatisfy { $0.isNumber }
        }
        if numbered.count >= 2 { return numbered.count }
        let bulleted = lines.filter {
            $0.hasPrefix("- ") || $0.hasPrefix("* ")
                || $0.hasPrefix("• ")
        }
        if bulleted.count >= 2 { return bulleted.count }
        // Satu paragraf daftar koma: "Anjing, sapi, ayam."
        let joined = lines.joined(separator: " ")
        if joined.contains(",") {
            let segments = joined
                .split(whereSeparator: { $0 == "," || $0 == ";" })
                .map { $0.trimmingCharacters(
                    in: CharacterSet(
                        charactersIn: " .")) }
                .filter { !$0.isEmpty }
            let shortEnough = segments.allSatisfy {
                IntentClassifier.tokens($0.lowercased())
                    .count <= 6
            }
            if segments.count >= 2, shortEnough {
                return segments.count
            }
        }
        return lines.count
    }
    /// Pelanggaran final terhadap batasan; kosong = lulus.
    /// Teks pelanggaran tidak mengulang istilah terlarang
    /// agar laporan gagal tidak ikut melanggar.
    static func violations159(prompt: String,
                              final: String) -> [String] {
        let c = parse(prompt: prompt)
        guard !c.isEmpty else { return [] }
        var out: [String] = []
        if let wanted = c.count {
            let got = itemCount159(final: final)
            let ok = c.countMode == "min" ? got >= wanted
                : c.countMode == "max" ? got <= wanted
                : got == wanted
            if !ok {
                out.append("jumlah item \(got), diminta "
                    + "\(c.countMode == "exact" ? "tepat" : c.countMode) "
                    + "\(wanted)")
            }
        }
        let finalToks = Set(IntentClassifier.tokens(
            final.lowercased()))
        for term in c.forbidden where finalToks.contains(term) {
            out.append("istilah terlarang muncul di jawaban")
            break
        }
        return out
    }
    static func correctionPrompt159(prompt: String,
                                    violations: [String],
                                    attempt: Int) -> String {
        "[KOREKSI BATASAN159 \(attempt)/2] Jawaban "
            + "sebelumnya melanggar batasan permintaan: "
            + violations.joined(separator: "; ")
            + ". Tulis ulang jawaban SEKARANG mematuhi "
            + "batasan persis dari permintaan user: "
            + "\"\(prompt)\" Tanpa penjelasan tambahan "
            + "di luar jawaban yang diminta."
    }
    static func honestFailure159(violations: [String])
        -> String {
        "Gagal mematuhi batasan permintaan sesudah 2x "
            + "koreksi (" + violations.joined(separator: "; ")
            + "). Jawaban yang melanggar tidak kutampilkan "
            + "sebagai sukses; coba rumuskan ulang batasannya."
    }
}

// MARK: - RONDE159 Referent jawaban terakhir

/// Akar: "Perbaiki jawaban terakhirmu" referennya tidak
/// diikat (model menebak) dan assistant error dibuang dari
/// history sehingga referen hilang. Resolusi deterministik:
/// ikat blok eksplisit, tanpa referen klarifikasi, dua
/// referen berbeda tanya spesifik.
enum Referent159 {
    enum Resolution159 {
        case none
        case bound(block: String)
        case clarify(text: String)
    }
    static let lastAnswerPhrases159 = [
        "jawaban terakhirmu", "jawaban terakhir",
        "pesan terakhirmu", "respons terakhirmu",
        "respon terakhirmu", "output terakhirmu",
        "jawaban sebelumnya", "yang terakhir kamu jawab",
        "yang terakhir kamu tulis", "jawabanmu tadi",
        "jawabanmu sebelumnya",
    ]
    static func resolve(
        prompt: String,
        prior: [(role: String, text: String, isError: Bool)]
    ) -> Resolution159 {
        let lower = prompt.lowercased()
        let matched = lastAnswerPhrases159.filter {
            lower.contains($0)
        }
        // Dua referen eksplisit berbeda = tanya spesifik.
        let distinct = Set(matched.map {
            $0.contains("sebelumnya") ? "sebelumnya"
                : "terakhir"
        })
        if distinct.count >= 2 {
            return .clarify(text:
                "Maksudmu yang mana: jawaban terakhirku atau "
                + "jawaban sebelumnya? Sebutkan satu, nanti "
                + "langsung kukerjakan.")
        }
        let assistantAnswers = prior.filter {
            $0.role == "assistant"
                && !$0.text.trimmingCharacters(
                    in: .whitespacesAndNewlines).isEmpty
                && !$0.text.hasPrefix("Maksudmu yang mana?")
        }
        if !matched.isEmpty {
            guard let last = assistantAnswers.last else {
                return .clarify(text:
                    "Di chat ini belum ada jawaban "
                    + "sebelumnya dariku, jadi referen "
                    + "\"jawaban terakhirmu\" belum ada. "
                    + "Tempel teksnya atau sebutkan tugasnya, "
                    + "nanti langsung kukerjakan.")
            }
            let label = last.isError
                ? "jawaban terakhirku (berstatus error/gagal)"
                : "jawaban terakhirku"
            return .bound(block:
                "[REFEREN159 terikat deterministik] "
                + "Referen permintaan user adalah \(label) "
                + "berikut ini persis; kerjakan/perbaiki "
                + "teks ini, jangan menebak konteks lain:\n"
                + "\"\"\"\n"
                + String(last.text.prefix(4_000))
                + "\n\"\"\"")
        }
        // Deiktik pendek "perbaiki itu" dengan dua jawaban
        // assistant berbeda topik = dua referen, tanya
        // spesifik (bukan menebak salah satu).
        let toks = IntentClassifier.tokens(lower)
        let deicticShort = toks.count <= 6
            && toks.contains(where: {
                Ambiguity157.actionVerbs157.contains($0)
            })
            && toks.contains(where: {
                Ambiguity157.deictic157.contains($0)
            })
        if deicticShort, assistantAnswers.count >= 2 {
            let a = assistantAnswers[assistantAnswers.count - 2]
            let b = assistantAnswers[assistantAnswers.count - 1]
            let toksA = CognitiveCore.tokens(a.text)
            let toksB = CognitiveCore.tokens(b.text)
            let overlap = toksA.intersection(toksB).count
            let denom = max(1, min(toksA.count, toksB.count))
            if Double(overlap) / Double(denom) < 0.2,
               Ambiguity157.isSubstantiveReferent158(
                   role: a.role, text: a.text,
                   isError: a.isError),
               Ambiguity157.isSubstantiveReferent158(
                   role: b.role, text: b.text,
                   isError: b.isError) {
                return .clarify(text:
                    "Maksudmu yang mana: \""
                    + String(a.text.prefix(60))
                    + "...\" atau \""
                    + String(b.text.prefix(60))
                    + "...\"? Sebutkan satu, nanti langsung "
                    + "kukerjakan.")
            }
        }
        return .none
    }
}

// MARK: - RONDE159 Perintah engine eksplisit

/// Akar: status engine bergantung model (mengarang), route
/// chat engine eksplisit dibuang, toggle parse longgar.
/// Parse deterministik lokal 0 model untuk status/health/
/// toggle + deteksi engine eksplisit di prompt chat.
enum EngineCommand159 {
    enum Command159 {
        case status(engine: EngineKind157?)
        case toggle(engine: EngineKind157, enabled: Bool)
        case toggleAmbiguous(engine: EngineKind157)
        case none
    }
    static func engineNamed159(_ lower: String)
        -> EngineKind157? {
        if lower.contains("hermes") { return .hermesMobile157 }
        if lower.contains("deepseek")
            || lower.contains("harness") {
            return .harness157
        }
        if lower.contains("muse") {
            return .museCoordination157
        }
        if lower.contains("nativecore")
            || lower.contains("native core")
            || lower.contains("native-core") {
            return .nativeCore
        }
        return nil
    }
    static func parse(prompt: String) -> Command159 {
        let lower = prompt.lowercased()
        let toks = IntentClassifier.tokens(lower)
        let engine = engineNamed159(lower)
        let mentionsEngine = engine != nil
            || lower.contains("multi-engine")
            || lower.contains("multi engine")
            || lower.contains("engine157")
            || toks.contains("engine")
            || toks.contains("engines")
        guard mentionsEngine else { return .none }
        // Toggle ID/EN eksplisit.
        let offWords: Set<String> = [
            "matikan", "nonaktifkan", "disable", "off",
            "dimatikan", "dinonaktifkan",
        ]
        let onWords: Set<String> = [
            "aktifkan", "nyalakan", "hidupkan", "enable",
            "on", "diaktifkan", "dinyalakan",
        ]
        let hasOff = toks.contains(where: {
            offWords.contains($0)
        }) || lower.contains("turn off")
        let hasOn = toks.contains(where: {
            onWords.contains($0)
        }) || lower.contains("turn on")
        let toggleIntent = hasOff || hasOn
            || toks.contains("toggle")
        if toggleIntent, let engine {
            if hasOff && !hasOn {
                return .toggle(engine: engine, enabled: false)
            }
            if hasOn && !hasOff {
                return .toggle(engine: engine, enabled: true)
            }
            return .toggleAmbiguous(engine: engine)
        }
        // Status/health: pertanyaan status engine, bukan
        // tugas memakai engine.
        let statusIntent = toks.contains(where: {
            ["status", "health", "kesehatan", "kondisi",
             "keadaan", "aktif", "hidup", "jalan", "ready",
             "siap"].contains($0)
        }) || lower.contains("engine apa saja")
            || lower.contains("daftar engine")
        let taskIntent = toks.contains(where: {
            ["buatkan", "tuliskan", "carikan", "jelaskan",
             "hitung", "perbaiki", "kerjakan", "analisis",
             "ringkas"].contains($0)
        })
        if statusIntent && !taskIntent && toks.count <= 14 {
            return .status(engine: engine)
        }
        return .none
    }
    /// Engine eksplisit diminta untuk tugas chat:
    /// "pakai/gunakan/lewat/via/dengan engine X",
    /// "engine X untuk ...", "X: tugas".
    static func explicitEngine159(prompt: String)
        -> EngineKind157? {
        let lower = prompt.lowercased()
        guard let engine = engineNamed159(lower) else {
            return nil
        }
        let markers = [
            "pakai", "gunakan", "lewat", "via", "dengan",
            "engine", "adapter", "mode",
        ]
        let toks = IntentClassifier.tokens(lower)
        if toks.contains(where: { markers.contains($0) }) {
            return engine
        }
        if lower.hasPrefix("hermes:")
            || lower.hasPrefix("deepseek:")
            || lower.hasPrefix("harness:")
            || lower.hasPrefix("muse:")
            || lower.hasPrefix("nativecore:") {
            return engine
        }
        return nil
    }
    /// Parse enabled toggle dari argumen tool: Bool, string
    /// ID/EN, atau prompt; nil = ambigu (jangan menebak).
    static func parseEnabled159(args: [String: Any],
                                prompt: String) -> Bool? {
        if let b = args["enabled"] as? Bool { return b }
        if let s = (args["enabled"] as? String)?.lowercased() {
            if ["true", "on", "aktif", "enable", "enabled",
                "nyala", "hidup", "1", "yes"].contains(s) {
                return true
            }
            if ["false", "off", "nonaktif", "disable",
                "disabled", "mati", "0", "no"].contains(s) {
                return false
            }
            return nil
        }
        let toks = IntentClassifier.tokens(
            prompt.lowercased())
        let off = toks.contains(where: {
            ["off", "matikan", "nonaktifkan", "disable",
             "mati", "nonaktif"].contains($0)
        })
        let on = toks.contains(where: {
            ["on", "aktifkan", "nyalakan", "enable",
             "aktif", "nyala"].contains($0)
        })
        if off && !on { return false }
        if on && !off { return true }
        return nil
    }
}
