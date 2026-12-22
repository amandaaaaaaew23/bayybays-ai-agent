import Foundation
// Orkestrator graf dinamis: tanpa caps kaku. Node/depth/iterasi boleh
// mengembang selama bukti maju (ΔE > 0). Cabang 0 progres 3 siklus dibekukan.
//
// Model kanban: PENDING -> RUNNING -> SUCCEEDED | FAILED | FROZEN |
// BLOCKED_AUTH. Gelombang (wave) = node PENDING yang semua dependensinya
// SUCCEEDED, dibatasi fisika governor (paralelisme/WebView), bukan angka
// kaku. Spawn anak hanya sah bila scope menyempit nyata dari leluhurnya
// dan ada kriteria penerimaan terukur. Heartbeat menandai node RUNNING
// yang basi (executor mati/timeout) agar tidak menggantung selamanya;
// node basi kembali PENDING, dan setelah 3 siklus nol progres dibekukan
// (FROZEN) untuk re-plan, bukan loop mati.
struct V3Node: Identifiable, Codable, Equatable {
    var id: String; var title: String; var profile: String
    var task: String; var dependsOn: [String] = []; var browser: Bool = false
    // PENDING/RUNNING/SUCCEEDED/FAILED/FROZEN/BLOCKED_AUTH
    var status: String = "PENDING"; var deltaE: Double = 0; var zeroCycles: Int = 0
    var artifactSummary: String = ""
    // Kolom tambahan CoreV3 (semua ber-default; init lama tetap sah).
    var acceptance: String = ""; var parentID: String = ""; var depth: Int = 0
    // ronde151: override tool node (riset paralel tanpa browser_*).
    var toolOverride: [String] = []
    var priority: Int = 0; var attempts: Int = 0; var heartbeatAt: Double = 0
    var createdAt: Double = 0
    init(id: String, title: String, profile: String, task: String, dependsOn: [String] = [], browser: Bool = false,
         status: String = "PENDING", deltaE: Double = 0, zeroCycles: Int = 0, artifactSummary: String = "",
         acceptance: String = "", parentID: String = "", depth: Int = 0, priority: Int = 0, attempts: Int = 0, heartbeatAt: Double = 0, createdAt: Double = 0, toolOverride: [String] = []) {
        self.id = id; self.title = title; self.profile = profile; self.task = task; self.dependsOn = dependsOn; self.browser = browser
        self.status = status; self.deltaE = deltaE; self.zeroCycles = zeroCycles
        self.artifactSummary = artifactSummary; self.acceptance = acceptance; self.parentID = parentID
        self.depth = depth; self.priority = priority; self.attempts = attempts; self.heartbeatAt = heartbeatAt; self.createdAt = createdAt; self.toolOverride = toolOverride
    }
    private enum CodingKeys: String, CodingKey {
        case id, title, profile, task, dependsOn, browser, status, deltaE
        case zeroCycles, artifactSummary, acceptance, parentID, depth
        case priority, attempts, heartbeatAt, createdAt, toolOverride
    }
    /// Decode toleran: snapshot lama tanpa kolom baru tetap terbaca.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id); title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        profile = try c.decodeIfPresent(String.self, forKey: .profile) ?? "researcher"; task = try c.decodeIfPresent(String.self, forKey: .task) ?? ""
        dependsOn = try c.decodeIfPresent([String].self, forKey: .dependsOn) ?? []; browser = try c.decodeIfPresent(Bool.self, forKey: .browser) ?? false
        status = try c.decodeIfPresent(String.self, forKey: .status) ?? "PENDING"; deltaE = try c.decodeIfPresent(Double.self, forKey: .deltaE) ?? 0
        zeroCycles = try c.decodeIfPresent(Int.self, forKey: .zeroCycles) ?? 0; artifactSummary = try c.decodeIfPresent(String.self, forKey: .artifactSummary) ?? ""
        acceptance = try c.decodeIfPresent(String.self, forKey: .acceptance) ?? ""; parentID = try c.decodeIfPresent(String.self, forKey: .parentID) ?? ""
        depth = try c.decodeIfPresent(Int.self, forKey: .depth) ?? 0; priority = try c.decodeIfPresent(Int.self, forKey: .priority) ?? 0
        attempts = try c.decodeIfPresent(Int.self, forKey: .attempts) ?? 0; heartbeatAt = try c.decodeIfPresent(Double.self, forKey: .heartbeatAt) ?? 0
        createdAt = try c.decodeIfPresent(Double.self, forKey: .createdAt) ?? 0
        toolOverride = try c.decodeIfPresent([String].self, forKey: .toolOverride) ?? []
    }
    var goalHash: String { "\(profile)|\(task.lowercased().prefix(120))" }
    var isTerminal: Bool { ["SUCCEEDED", "FAILED", "FROZEN", "BLOCKED_AUTH"].contains(status) }
    /// Token bermakna tugas (untuk ukur penyempitan scope saat spawn).
    var scopeTokens: Set<String> {
        Set(task.lowercased() .split(whereSeparator: { !$0.isLetter && !$0.isNumber }) .map(String.init) .filter { $0.count >= 3 })
    }
    var scopeScore: Int { scopeTokens.count }
}
/// Satu entri ledger ΔE (bukti maju per pencatatan hasil).
struct V3DeltaEEntry: Codable, Equatable {
    var at: Double; var nodeID: String; var deltaE: Double; var status: String
}
/// Satu peristiwa graf untuk audit/replay lokal.
struct V3GraphEvent: Codable, Equatable {
    var at: Double; var nodeID: String; var kind: String; var detail: String
}
/// Snapshot graf utuh untuk resume setelah relaunch.
struct V3GraphSnapshot: Codable {
    var runID: String; var nodes: [V3Node]; var totalDeltaE: Double; var savedAt: Double
}
@MainActor
final class DynamicGraphOrchestrator {
    private(set) var nodes: [V3Node] = []; private(set) var runID = UUID().uuidString; private(set) var events: [V3GraphEvent] = []
    private(set) var deltaELedger: [V3DeltaEEntry] = []; private(set) var startedAt: Double = 0; private var heartbeatTask: Task<Void, Never>?
    static let ronde31Marker = "ronde31-graph-terminal-immutable"
    private var persistChain: Task<Void, Never>?
    // RONDE40_GRAPH_EPOCH: generation ditangkap di load()/restore()
    // (bukan saat persist) agar persist antrean graf pra-restore
    // ter-drop sesudah swap, bukan menulis node lama ke DB baru.
    private var generation = PersistenceStore.currentRestoreGeneration
    var restoreGeneration: Int { generation }
    // RONDE146_GRAPH_RESTORE_GATE: mutator graf tidak punya
    // gate sendiri (pemanggil AppStore ter-gate ronde144 di
    // level loop, heartbeatTask otonom tidak); fase artefak
    // staging/rollback/jurnal Drive (generasi belum bump)
    // dan generasi basi sesudah swap tetap memutasi graf,
    // readyWave tetap melepas node dunia lama untuk
    // di-dispatch, persist saja yang ter-drop gate SQLite.
    // Gate = recovery ronde51 (sama ronde138-145) + generasi
    // instance yang diikat load/restore (ronde40).
    nonisolated static var restoreBlocked146: Bool {
        PersistenceStore.launchRecoveryPending51
    }
    private var restoreCrossed146: Bool {
        Self.restoreBlocked146
            || generation != PersistenceStore.currentRestoreGeneration
    }
    nonisolated static let restoreHeldText146 =
        "RESTORE_IN_PROGRESS_RONDE146: restore berjalan; graf ditahan, coba lagi sesudah restore selesai."
    static let statuses = ["PENDING", "RUNNING", "SUCCEEDED", "FAILED", "FROZEN", "BLOCKED_AUTH"]
    /// Siklus nol progres berturut sebelum cabang dibekukan.
    static let freezeAfterZeroCycles = 3

    // MARK: - Muat & validasi
    /// Validasi: id unik & terisi, dependensi dikenal, tanpa siklus.
    /// Tidak ada batas jumlah node/depth (fisika governor yang membatasi).
    func load(_ newNodes: [V3Node]) -> String? {
        // RONDE146_GRAPH_RESTORE_GATE
        guard !Self.restoreBlocked146 else { return Self.restoreHeldText146 }
        if let error = Self.validate(newNodes) { return error }
        generation = PersistenceStore.currentRestoreGeneration // RONDE40_GRAPH_EPOCH
        let t = Date().timeIntervalSince1970
        nodes = newNodes.map { node in
            var copy = node
            if copy.createdAt == 0 { copy.createdAt = t }
            return copy
        }
        startedAt = t; events.removeAll(); deltaELedger.removeAll()
        logEvent(nodeID: "", kind: "load", detail: "\(nodes.count) node dimuat"); persistAll(); return nil
    }
    static func validate(_ candidate: [V3Node]) -> String? {
        var seen: Set<String> = []
        for node in candidate {
            if node.id.trimmingCharacters(in: .whitespaces).isEmpty { return "Node tanpa id" }
            if !seen.insert(node.id).inserted { return "Id node duplikat: \(node.id)" }
            if node.task.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "Node tanpa tugas: \(node.id)" }
        }
        let ids = Set(candidate.map(\.id))
        for node in candidate {
            if node.dependsOn.contains(node.id) { return "Siklus: \(node.id)" }
            let unknown = Set(node.dependsOn).subtracting(ids)
            if !unknown.isEmpty { return "Dependensi tak dikenal: \(node.id) -> \(unknown.sorted().joined(separator: ","))" }
        }
        if let cyclic = firstCyclicNode(candidate) { return "Siklus graf pada \(cyclic)" }
        return nil
    }
    /// DFS pewarnaan iteratif: kembalikan satu node di siklus, bila ada.
    private static func firstCyclicNode(_ candidate: [V3Node]) -> String? {
        let byID = Dictionary(uniqueKeysWithValues: candidate.map { ($0.id, $0) })
        var state: [String: Int] = [:]  // 1 = di tumpukan, 2 = selesai
        for root in candidate where state[root.id] == nil {
            var stack: [(id: String, childIndex: Int)] = [(root.id, 0)]; state[root.id] = 1
            while let top = stack.last {
                let deps = byID[top.id]?.dependsOn ?? []
                if top.childIndex >= deps.count {
                    state[top.id] = 2; stack.removeLast(); continue
                }
                stack[stack.count - 1].childIndex += 1; let dep = deps[top.childIndex]
                if state[dep] == 1 { return dep }
                if state[dep] == nil {
                    state[dep] = 1; stack.append((dep, 0))
                }
            }
        }
        return nil
    }

    // MARK: - Spawn & ekspansi dinamis
    /// Spawn anak hanya bila scope menyempit nyata dan ada kriteria
    /// penerimaan terukur. Penyempitan diukur dari goalHash leluhur dan
    /// kemiripan token tugas (Jaccard); anak yang meniru tugas leluhur
    /// hampir persis ditolak walau kata-katanya digeser sedikit.
    func spawnChild(parentID: String, child: V3Node, acceptance: String) -> String? {
        // RONDE146_GRAPH_RESTORE_GATE
        guard !restoreCrossed146 else { return Self.restoreHeldText146 }
        guard !acceptance.trimmingCharacters(in: .whitespaces).isEmpty else { return "Kriteria penerimaan wajib" }
        guard let parent = nodes.first(where: { $0.id == parentID }) else { return "Induk tidak ditemukan: \(parentID)" }
        guard !nodes.contains(where: { $0.id == child.id }) else { return "Id node duplikat: \(child.id)" }
        let ancestors = ancestorChain(of: parent)
        if ancestors.contains(where: { $0.goalHash == child.goalHash }) { return "Scope tidak menyempit: goal sama dengan leluhur" }
        for ancestor in ancestors where Self.jaccard(ancestor.scopeTokens, child.scopeTokens) > 0.9 { return "Scope tidak menyempit: tugas anak meniru \(ancestor.id)" }
        if child.scopeScore > parent.scopeScore + 12 { return "Scope melebar: tugas anak jauh lebih luas dari induk" }
        guard PhysicalAndSecurityGovernor.shared.canSpawn else {
            let reason = PhysicalAndSecurityGovernor.shared.spawnDenialReason
                ?? "zona merah/termal"
            return "Governor fisik: \(reason), spawn ditunda"
        }
        var inserted = child; inserted.parentID = parentID; inserted.depth = parent.depth + 1
        inserted.acceptance = acceptance
        if !inserted.dependsOn.contains(parentID) { inserted.dependsOn.append(parentID) }
        if inserted.createdAt == 0 { inserted.createdAt = Date().timeIntervalSince1970 }
        if let error = Self.validate(nodes + [inserted]) { return error }
        nodes.append(inserted)
        logEvent(nodeID: inserted.id, kind: "spawn", detail: "anak \(parentID) depth \(inserted.depth)")
        persist(inserted); return nil
    }
    /// Tambah node bebas (ekspansi graf dari temuan nyata), tetap tervalidasi.
    func addNode(_ node: V3Node, acceptance: String) -> String? {
        // RONDE146_GRAPH_RESTORE_GATE
        guard !restoreCrossed146 else { return Self.restoreHeldText146 }
        guard !acceptance.trimmingCharacters(in: .whitespaces).isEmpty else { return "Kriteria penerimaan wajib" }
        guard PhysicalAndSecurityGovernor.shared.canSpawn else { return "Governor fisik: spawn ditunda" }
        var inserted = node; inserted.acceptance = acceptance
        if inserted.createdAt == 0 { inserted.createdAt = Date().timeIntervalSince1970 }
        if let error = Self.validate(nodes + [inserted]) { return error }
        nodes.append(inserted); logEvent(nodeID: inserted.id, kind: "add", detail: inserted.title); persist(inserted)
        return nil
    }
    private func ancestorChain(of node: V3Node) -> [V3Node] {
        var chain: [V3Node] = []; var visited: Set<String> = []; var cursor: V3Node? = node
        while let current = cursor, visited.insert(current.id).inserted {
            chain.append(current); let nextID = current.parentID.isEmpty
                ? current.dependsOn.first : current.parentID
            cursor = nextID.flatMap { id in nodes.first { $0.id == id } }
        }
        return chain
    }
    static func jaccard(_ a: Set<String>, _ b: Set<String>) -> Double {
        guard !a.isEmpty || !b.isEmpty else { return 1 }
        let union = a.union(b).count
        guard union > 0 else { return 0 }
        return Double(a.intersection(b).count) / Double(union)
    }

    // MARK: - Gelombang siap (waves)
    /// Node siap tanpa mengubah status (untuk pratinjau UI).
    func peekReadyWave() -> [V3Node] { selectReady() }
    /// Gelombang siap berikutnya; node terpilih ditandai RUNNING +
    /// heartbeat agar tidak ter-dispatch dua kali. Paralelisme mengikuti
    /// governor; node browser dibatasi jumlah WebView yang aman.
    func readyWave() -> [V3Node] {
        // RONDE146_GRAPH_RESTORE_GATE
        guard !restoreCrossed146 else { return [] }
        let selected = selectReady(); let t = Date().timeIntervalSince1970
        for node in selected {
            guard let i = nodes.firstIndex(where: { $0.id == node.id }) else { continue }
            nodes[i].status = "RUNNING"; nodes[i].attempts += 1; nodes[i].heartbeatAt = t
            persist(nodes[i])
        }
        if !selected.isEmpty { logEvent(nodeID: "", kind: "wave", detail: selected.map(\.id).joined(separator: ",")) }
        return selected.map { node in
            nodes.first(where: { $0.id == node.id }) ?? node
        }
    }
    private func selectReady() -> [V3Node] {
        let done = Set(nodes.filter { $0.status == "SUCCEEDED" }.map(\.id))
        let ready = nodes .filter { $0.status == "PENDING" && Set($0.dependsOn).isSubset(of: done) } .sorted {
                if $0.priority != $1.priority { return $0.priority > $1.priority }
                if $0.createdAt != $1.createdAt { return $0.createdAt < $1.createdAt }
                return $0.id < $1.id
            }
        let gov = PhysicalAndSecurityGovernor.shared; var selected: [V3Node] = []; var browsers = 0
        for node in ready {
            if selected.count >= gov.maxParallelWorkers { break }
            if node.browser {
                if browsers >= gov.maxWebViews { continue }
                browsers += 1
            }
            selected.append(node)
        }
        return selected
    }
    /// Gelombang topologis penuh (perencanaan), mengabaikan status.
    func plannedWaves() -> [[V3Node]] {
        var placed: Set<String> = []; var remaining = nodes; var waves: [[V3Node]] = []
        while !remaining.isEmpty {
            let wave = remaining.filter { Set($0.dependsOn).isSubset(of: placed) }
            if wave.isEmpty { break }  // siklus; validate() mencegah ini
            waves.append(wave); placed.formUnion(wave.map(\.id)); let waveIDs = Set(wave.map(\.id))
            remaining.removeAll { waveIDs.contains($0.id) }
        }
        return waves
    }

    // MARK: - Pencatatan hasil & ΔE
    /// Catat hasil node. ΔE = bukti baru (artefak/fakta terverifikasi/
    /// kriteria lulus). 0 progres 3 siklus berturut -> FROZEN, wajib
    /// re-plan, bukan loop mati. Ringkasan BLOCKED_AUTH/AUTH_WALL adalah
    /// terminal: butuh user, retry otomatis tidak ada gunanya.
    /// ronde31-graph-terminal-immutable: hanya RUNNING attempt terkini;
    /// hasil basi/terminal tidak menimpa. Overload attempt untuk pemanggil
    /// yang memegang nomor attempt dari readyWave().
    func record(nodeID: String, succeeded: Bool, deltaE: Double, summary: String, attempt: Int) {
        // RONDE146_GRAPH_RESTORE_GATE
        guard !restoreCrossed146 else { return }
        guard let i = nodes.firstIndex(where: { $0.id == nodeID }), nodes[i].attempts == attempt else {
            logEvent(nodeID: nodeID, kind: "record-basi-ditolak", detail: "attempt \(attempt) bukan terkini"); return
        }
        record(nodeID: nodeID, succeeded: succeeded, deltaE: deltaE, summary: summary)
    }
    func record(nodeID: String, succeeded: Bool, deltaE: Double, summary: String) {
        // RONDE146_GRAPH_RESTORE_GATE
        guard !restoreCrossed146 else { return }
        guard let i = nodes.firstIndex(where: { $0.id == nodeID }) else { return }
        guard nodes[i].status == "RUNNING" else {
            logEvent(nodeID: nodeID, kind: "record-basi-ditolak", detail: "status \(nodes[i].status) bukan RUNNING"); return
        }
        let deltaE = deltaE.isFinite ? deltaE : 0
        let t = Date().timeIntervalSince1970; nodes[i].deltaE += deltaE
        nodes[i].artifactSummary = String( PhysicalAndSecurityGovernor.redact(summary).prefix(600))
        nodes[i].heartbeatAt = t
        if succeeded {
            nodes[i].status = "SUCCEEDED"; nodes[i].zeroCycles = 0
        } else if deltaE > 0 { // RONDE45_BLOCKED_AUTH_STRUCTURED: record() tidak lagi mengklasifikasi dari substring ringkasan
            // Ronde 26: deltaE pada kegagalan tidak me-reset hitungan
            // gagal; node tetap PENDING sekali lagi lalu membeku.
            nodes[i].zeroCycles += 1
            nodes[i].status = nodes[i].zeroCycles >= Self.freezeAfterZeroCycles
                ? "FROZEN" : "PENDING"
        } else {
            nodes[i].zeroCycles += 1; nodes[i].status = nodes[i].zeroCycles >= Self.freezeAfterZeroCycles
                ? "FROZEN" : "PENDING"
        }
        deltaELedger.append(V3DeltaEEntry( at: t, nodeID: nodeID, deltaE: deltaE, status: nodes[i].status))
        if deltaELedger.count > 500 { deltaELedger.removeFirst(deltaELedger.count - 500) }
        logEvent(nodeID: nodeID, kind: "record", detail: "\(nodes[i].status) ΔE \(String(format: "%.2f", deltaE))")
        persist(nodes[i]); propagateBlocked()
    }
    /// RONDE45_BLOCKED_AUTH_STRUCTURED: satu-satunya pintu terminal
    /// auth; pemanggil wajib memegang status terstruktur
    /// V3SubagentResult, bukan substring ringkasan/kutipan halaman.
    func recordBlockedAuth(nodeID: String, summary: String) {
        // RONDE146_GRAPH_RESTORE_GATE
        guard !restoreCrossed146 else { return }
        guard let i = nodes.firstIndex(where: { $0.id == nodeID }),
              nodes[i].status == "RUNNING" else { return }
        nodes[i].status = "BLOCKED_AUTH"
        nodes[i].artifactSummary = String(
            PhysicalAndSecurityGovernor.redact(summary).prefix(600))
        nodes[i].heartbeatAt = Date().timeIntervalSince1970
        logEvent(nodeID: nodeID, kind: "blocked-auth",
                 detail: nodes[i].artifactSummary)
        persist(nodes[i]); propagateBlocked()
    }
    func recordFailed(nodeID: String, summary: String) {
        // RONDE146_GRAPH_RESTORE_GATE
        guard !restoreCrossed146 else { return }
        guard let i = nodes.firstIndex(where: { $0.id == nodeID }), nodes[i].status == "RUNNING" else { return }
        nodes[i].status = "FAILED"
        nodes[i].artifactSummary = String( PhysicalAndSecurityGovernor.redact(summary).prefix(600))
        nodes[i].heartbeatAt = Date().timeIntervalSince1970
        logEvent(nodeID: nodeID, kind: "failed", detail: nodes[i].artifactSummary)
        persist(nodes[i]); propagateBlocked()
    }
    /// Dependensi FAILED/FROZEN/BLOCKED_AUTH membuat turunannya tidak akan
    /// pernah siap: bekukan berantai agar graf bisa dinyatakan selesai.
    private func propagateBlocked() {
        var changed = true
        while changed {
            changed = false
            let blocked = Set(nodes.filter { ["FAILED", "FROZEN", "BLOCKED_AUTH"].contains($0.status) }.map(\.id))
            for i in nodes.indices
            where nodes[i].status == "PENDING" && !Set(nodes[i].dependsOn).isDisjoint(with: blocked) {
                nodes[i].status = "FROZEN"
                if nodes[i].artifactSummary.isEmpty { nodes[i].artifactSummary = "Dependensi gagal/beku" }
                logEvent(nodeID: nodes[i].id, kind: "frozen-dep", detail: "dependensi terminal non-sukses")
                persist(nodes[i]); changed = true
            }
        }
    }
    /// ronde149: hidupkan dependen FROZEN sesudah recovery ditambah:
    /// dependensi diganti node recovery, status kembali PENDING.
    @discardableResult
    func reviveDependents149(of failedID: String, recoveryID: String) -> [String] {
        var revived: [String] = []
        for i in nodes.indices
        where nodes[i].status == "FROZEN" && nodes[i].dependsOn.contains(failedID) {
            nodes[i].dependsOn = nodes[i].dependsOn.map {
                $0 == failedID ? recoveryID : $0 }
            nodes[i].status = "PENDING"; nodes[i].zeroCycles = 0
            nodes[i].artifactSummary = ""
            logEvent(nodeID: nodes[i].id, kind: "revive149",
                     detail: "dependensi \(failedID) -> \(recoveryID)")
            persist(nodes[i]); revived.append(nodes[i].id)
        }
        return revived
    }
    /// Re-plan node beku/gagal-auth dengan tugas baru yang lebih sempit.
    func replan(nodeID: String, newTask: String, acceptance: String) -> String? {
        // RONDE146_GRAPH_RESTORE_GATE
        guard !restoreCrossed146 else { return Self.restoreHeldText146 }
        guard let i = nodes.firstIndex(where: { $0.id == nodeID }) else { return "Node tidak ditemukan: \(nodeID)" }
        guard ["FROZEN", "FAILED", "BLOCKED_AUTH"].contains(nodes[i].status) else { return "Hanya node FROZEN/FAILED/BLOCKED_AUTH yang bisa di-re-plan" }
        guard !newTask.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !acceptance.trimmingCharacters(in: .whitespaces).isEmpty else {
            return "Tugas baru + kriteria penerimaan wajib"
        }
        nodes[i].task = newTask; nodes[i].acceptance = acceptance; nodes[i].status = "PENDING"
        nodes[i].zeroCycles = 0; nodes[i].artifactSummary = ""
        logEvent(nodeID: nodeID, kind: "replan", detail: String(newTask.prefix(120)))
        persist(nodes[i]); return nil
    }

    // MARK: - Heartbeat & node basi
    func heartbeat(nodeID: String) {
        // RONDE146_GRAPH_RESTORE_GATE
        guard !restoreCrossed146 else { return }
        guard let i = nodes.firstIndex(where: { $0.id == nodeID }), nodes[i].status == "RUNNING" else { return }
        nodes[i].heartbeatAt = Date().timeIntervalSince1970; let id = nodeID
        let gen = generation // RONDE40_GRAPH_EPOCH
        enqueuePersist { await SQLiteStoreEngine.shared.heartbeatNode(id: id, generation: gen) }
    }
    /// Satu detak pemeliharaan: node RUNNING tanpa heartbeat melewati
    /// timeout dianggap executor mati -> kembali PENDING (siklus nol +1,
    /// bisa FROZEN). Kembalikan deskripsi kejadian untuk log/UI.
    @discardableResult
    func tick(now: Double = Date().timeIntervalSince1970, staleAfter seconds: Double = 900) -> [String] {
        // RONDE146_GRAPH_RESTORE_GATE
        guard !restoreCrossed146 else { return [] }
        var notes: [String] = []
        for i in nodes.indices where nodes[i].status == "RUNNING" {
            let last = nodes[i].heartbeatAt
            guard last > 0, now - last > seconds else { continue }
            nodes[i].zeroCycles += 1; nodes[i].status = nodes[i].zeroCycles >= Self.freezeAfterZeroCycles
                ? "FROZEN" : "PENDING"
            let note = "\(nodes[i].id) basi \(Int(now - last))s -> \(nodes[i].status)"
            notes.append(note); logEvent(nodeID: nodes[i].id, kind: "stale", detail: note); persist(nodes[i])
        }
        if !notes.isEmpty { propagateBlocked() }
        return notes
    }
    /// Heartbeat berkala selama graf berjalan (hentikan saat selesai).
    func startHeartbeat(intervalSeconds: Double = 60, staleAfter seconds: Double = 900) {
        // RONDE146_GRAPH_RESTORE_GATE
        guard !restoreCrossed146 else { stopHeartbeat(); return }
        stopHeartbeat()
        heartbeatTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep( nanoseconds: UInt64(max(5, intervalSeconds) * 1_000_000_000))
                guard let self, !Task.isCancelled else { return }
                _ = self.tick(staleAfter: seconds)
                if self.isComplete { return }
            }
        }
    }
    func stopHeartbeat() {
        heartbeatTask?.cancel(); heartbeatTask = nil
    }

    // MARK: - Kanban, progres, snapshot
    /// Kolom kanban per status (semua status selalu ada, urutan tetap).
    var kanban: [(status: String, nodes: [V3Node])] {
        Self.statuses.map { status in
            (status, nodes.filter { $0.status == status })
        }
    }
    var kanbanBoard: String {
        kanban.map { column in
            let lines = column.nodes.map { "  [\($0.id)] \($0.title) ΔE \(String(format: "%.2f", $0.deltaE))" }
            return "\(column.status) (\(column.nodes.count))"
                + (lines.isEmpty ? "" : "\n" + lines.joined(separator: "\n"))
        }.joined(separator: "\n")
    }
    var totalDeltaE: Double { nodes.map(\.deltaE).reduce(0, +) }
    var deltaEPerMinute: Double {
        guard startedAt > 0 else { return 0 }
        let minutes = max(1, (Date().timeIntervalSince1970 - startedAt) / 60); return totalDeltaE / minutes
    }
    var progressFraction: Double {
        guard !nodes.isEmpty else { return 0 }
        let done = nodes.filter { $0.status == "SUCCEEDED" }.count
        return Double(done) / Double(nodes.count)
    }
    var isComplete: Bool { !nodes.isEmpty && nodes.allSatisfy(\.isTerminal) }
    var hasFailure: Bool {
        nodes.contains { ["FAILED", "FROZEN", "BLOCKED_AUTH"].contains($0.status) }
    }
    var progressLine: String {
        let ok = nodes.filter { $0.status == "SUCCEEDED" }.count
        var line = "graf \(ok)/\(nodes.count) node sukses, "
            + "ΔE total \(String(format: "%.2f", totalDeltaE))"
        let frozen = nodes.filter { $0.status == "FROZEN" }.count
        let blocked = nodes.filter { $0.status == "BLOCKED_AUTH" }.count
        let running = nodes.filter { $0.status == "RUNNING" }.count
        if running > 0 { line += ", \(running) jalan" }
        if frozen > 0 { line += ", \(frozen) beku" }
        if blocked > 0 { line += ", \(blocked) butuh-auth" }
        return line
    }
    func snapshot() -> V3GraphSnapshot { V3GraphSnapshot(runID: runID, nodes: nodes, totalDeltaE: totalDeltaE, savedAt: Date().timeIntervalSince1970) }
    /// Pulihkan snapshot; node RUNNING saat crash kembali PENDING.
    func restore(_ snapshot: V3GraphSnapshot) -> String? {
        // RONDE146_GRAPH_RESTORE_GATE
        guard !Self.restoreBlocked146 else { return Self.restoreHeldText146 }
        if let error = Self.validate(snapshot.nodes) { return error }
        generation = PersistenceStore.currentRestoreGeneration // RONDE40_GRAPH_EPOCH
        runID = snapshot.runID
        nodes = snapshot.nodes.map { node in
            var copy = node
            if copy.status == "RUNNING" { copy.status = "PENDING" }
            return copy
        }
        startedAt = Date().timeIntervalSince1970
        logEvent(nodeID: "", kind: "restore", detail: "\(nodes.count) node dari snapshot")
        persistAll(); return nil
    }

    // MARK: - Persistensi & log
    // ronde31: persist serial berantai (bukan fire-and-forget balapan);
    // flushPersistence menunggu antrean habis.
    private func enqueuePersist(_ work: @escaping @Sendable () async -> Void) {
        let previous = persistChain
        persistChain = Task { await previous?.value; await work() }
    }
    func flushPersistence() async { await persistChain?.value }
    private func persist(_ node: V3Node) {
        let record = SQLiteNodeRecord( id: node.id, runID: runID, title: node.title,
            profile: node.profile, status: node.status, deltaE: node.deltaE, artifact: node.artifactSummary, parentID: node.parentID, depth: node.depth, attempts: node.attempts)
        let gen = generation // RONDE40_GRAPH_EPOCH
        enqueuePersist { await SQLiteStoreEngine.shared.recordNodeFull(record, generation: gen) }
    }
    private func persistAll() {
        let records = nodes.map {
            SQLiteNodeRecord( id: $0.id, runID: runID, title: $0.title, profile: $0.profile,
                status: $0.status, deltaE: $0.deltaE, artifact: $0.artifactSummary, parentID: $0.parentID, depth: $0.depth, attempts: $0.attempts)
        }
        let gen = generation // RONDE40_GRAPH_EPOCH
        enqueuePersist { await SQLiteStoreEngine.shared.recordNodes(records, generation: gen) }
    }
    private func logEvent(nodeID: String, kind: String, detail: String) {
        events.append(V3GraphEvent( at: Date().timeIntervalSince1970, nodeID: nodeID, kind: kind, detail: String(detail.prefix(300))))
        if events.count > 500 { events.removeFirst(events.count - 500) }
    }
}
