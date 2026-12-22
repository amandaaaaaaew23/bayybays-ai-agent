import Foundation; import SQLite3
// Frozen Build Manifest v1.1 — CoreV3. Pola Hermes (kanban SQLite WAL + FTS5),
// implementasi native Apple SDK, 0 dependency eksternal.
//
// SQLiteStoreEngine adalah satu-satunya pintu penyimpanan orkestrasi,
// memori jangka panjang, playbook, benchmark, artefak, dan submit journal.
// Chat & settings lama tetap JSON (PersistenceStore), tidak disentuh di sini.
//
// Desain:
// - actor: semua akses DB terserialisasi, tidak ada lock manual.
// - WAL + synchronous NORMAL: tulis cepat, tahan crash, baca tidak memblokir.
// - Prepared statement cache: SQL yang sama tidak di-parse ulang.
// - Semua nilai lewat bind parameter (tidak ada interpolasi string ke SQL),
//   kecuali nama tabel/kolom internal dari whitelist migrasi.
// - Secret mentah diredaksi sebelum masuk DB (Governor.redact).
// - Retention terjadwal: run/artefak/journal lama dibersihkan, memori
//   FTS5 dibatasi jumlah baris, WAL di-checkpoint.
/// Satu baris node untuk insert batch (satu transaksi).
struct SQLiteNodeRecord: Sendable {
    var id: String; var runID: String; var title: String; var profile: String; var status: String; var deltaE: Double
    var artifact: String; var parentID: String = ""; var depth: Int = 0; var attempts: Int = 0
}
/// Keadaan submit journal (idempotensi aksi eksternal non-idempoten).
/// reserved -> completed | rejected | unknown. rejected bersifat terminal,
/// unknown wajib diverifikasi ke sumber sebelum retry.
enum SubmitJournalState: String, Sendable { case reserved, completed, rejected, unknown }
actor SQLiteStoreEngine {
    static let shared = SQLiteStoreEngine(); private var db: OpaquePointer?; private var statementCache: [String: OpaquePointer] = [:]
    private var hasMemoryCreatedColumn = false; private var lastRetentionAt: Double = 0; private(set) var lastError: String = ""
    /// ronde31-reserve-outcome-distinguished: "reserved"|"ronde31-reserve-conflict-existing"|"ronde31-reserve-db-error:..."
    private(set) var lastReserveSubmitOutcome: String = ""
    /// SQLITE_TRANSIENT: SQLite menyalin teks saat bind.
    private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    private enum BindValue {
        case text(String)
        case int(Int)
        case double(Double)
        case null
    }
    private init() { openDatabase() }
    var isOpen: Bool { db != nil }

    // MARK: - Buka / tutup / migrasi
    private func openDatabase() {
        guard db == nil else { return }
        let url = PersistenceStore.root.appendingPathComponent("bays_core.sqlite")
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(url.path, &db, flags, nil) == SQLITE_OK, db != nil else {
            captureError()
            if let db { sqlite3_close(db) }
            db = nil; return
        }
        // File DB terenkripsi at-rest oleh iOS, bisa dibuka setelah unlock pertama
        // (agar resume marathon tetap jalan saat app bangun di background).
        try? FileManager.default.setAttributes( [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: url.path)
        let pragmaOK = exec("PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL; PRAGMA foreign_keys=ON; PRAGMA busy_timeout=5000; PRAGMA cache_size=-4096; PRAGMA temp_store=MEMORY; PRAGMA wal_autocheckpoint=512;")
        // ronde31-sqlite-user-version-only-after-migration-ok
        if pragmaOK, createSchema(), migrate() {
            if !exec("PRAGMA user_version=3;") { NSLog("SQLite ronde31-user-version-write-failed: %@", lastError) }
        } else {
            NSLog("SQLite ronde31-schema-migration-failed user_version tidak dinaikkan: %@", lastError)
        }
    }
    @discardableResult private func createSchema() -> Bool {
        exec("""
        CREATE TABLE IF NOT EXISTS runs( id TEXT PRIMARY KEY, goal TEXT NOT NULL DEFAULT '', verdict TEXT NOT NULL DEFAULT '', started REAL
        NOT NULL DEFAULT 0, finished REAL NOT NULL DEFAULT 0, evidence TEXT NOT NULL DEFAULT '', updated REAL NOT NULL DEFAULT 0);
        CREATE TABLE IF NOT EXISTS nodes( id TEXT PRIMARY KEY, run_id TEXT, title TEXT NOT NULL DEFAULT '', profile TEXT NOT NULL DEFAULT '',
        status TEXT NOT NULL DEFAULT 'PENDING', delta_e REAL NOT NULL DEFAULT 0, artifact TEXT NOT NULL DEFAULT '', parent_id TEXT NOT NULL
        DEFAULT '', depth INTEGER NOT NULL DEFAULT 0, attempts INTEGER NOT NULL DEFAULT 0, heartbeat REAL NOT NULL DEFAULT 0, FOREIGN
        KEY(run_id) REFERENCES runs(id));
        CREATE TABLE IF NOT EXISTS artifacts( id TEXT PRIMARY KEY, node_id TEXT NOT NULL DEFAULT '', kind TEXT NOT NULL DEFAULT '', summary
        TEXT NOT NULL DEFAULT '', body TEXT NOT NULL DEFAULT '', created REAL NOT NULL DEFAULT 0);
        CREATE TABLE IF NOT EXISTS playbooks( domain TEXT PRIMARY KEY, body TEXT NOT NULL DEFAULT '', failures INTEGER NOT NULL DEFAULT 0,
        successes INTEGER NOT NULL DEFAULT 0, updated REAL NOT NULL DEFAULT 0);
        CREATE TABLE IF NOT EXISTS benchmark( case_id TEXT PRIMARY KEY, passed INTEGER NOT NULL DEFAULT 0, ms INTEGER NOT NULL DEFAULT 0,
        detail TEXT NOT NULL DEFAULT '', at REAL NOT NULL DEFAULT 0);
        CREATE TABLE IF NOT EXISTS submit_journal( key TEXT PRIMARY KEY, tool TEXT NOT NULL DEFAULT '', payload_hash TEXT NOT NULL DEFAULT '',
        state TEXT NOT NULL DEFAULT 'reserved', result TEXT NOT NULL DEFAULT '', created REAL NOT NULL DEFAULT 0, updated REAL NOT NULL
        DEFAULT 0);
        CREATE VIRTUAL TABLE IF NOT EXISTS memory_fts USING fts5(title, body, tags, created UNINDEXED);
        CREATE INDEX IF NOT EXISTS idx_nodes_run ON nodes(run_id, status);
        CREATE INDEX IF NOT EXISTS idx_nodes_status ON nodes(status, heartbeat);
        CREATE INDEX IF NOT EXISTS idx_artifacts_node ON artifacts(node_id, created);
        CREATE INDEX IF NOT EXISTS idx_runs_started ON runs(started DESC);
        CREATE INDEX IF NOT EXISTS idx_journal_state ON submit_journal(state, updated);
        """)
    }
    /// Migrasi DB lama (skema v1 tanpa kolom tambahan). Nama tabel/kolom di
    /// sini konstanta internal, bukan input pengguna.
    @discardableResult private func migrate() -> Bool {
        var ok = true
        ok = addColumnIfMissing(table: "runs", column: "updated", definition: "REAL NOT NULL DEFAULT 0") && ok
        ok = addColumnIfMissing(table: "nodes", column: "parent_id", definition: "TEXT NOT NULL DEFAULT ''") && ok
        ok = addColumnIfMissing(table: "nodes", column: "depth", definition: "INTEGER NOT NULL DEFAULT 0") && ok
        ok = addColumnIfMissing(table: "nodes", column: "attempts", definition: "INTEGER NOT NULL DEFAULT 0") && ok
        ok = addColumnIfMissing(table: "nodes", column: "heartbeat", definition: "REAL NOT NULL DEFAULT 0") && ok
        ok = addColumnIfMissing(table: "nodes", column: "tool_count", definition: "INTEGER NOT NULL DEFAULT 0") && ok
        ok = addColumnIfMissing(table: "artifacts", column: "tool_count", definition: "INTEGER NOT NULL DEFAULT 0") && ok
        ok = addColumnIfMissing(table: "playbooks", column: "successes", definition: "INTEGER NOT NULL DEFAULT 0") && ok
        // memory_fts lama mungkin tanpa kolom created; FTS5 tidak bisa
        // ALTER ADD COLUMN, jadi catat keberadaannya dan sesuaikan INSERT.
        hasMemoryCreatedColumn = tableColumns("memory_fts").contains("created")
        return ok
    }
    private func tableColumns(_ table: String) -> [String] {
        query("PRAGMA table_info(\(table))").compactMap { $0.count > 1 ? $0[1] : nil }
    }
    @discardableResult private func addColumnIfMissing(table: String, column: String, definition: String) -> Bool {
        guard !tableColumns(table).contains(column) else { return true }
        return exec("ALTER TABLE \(table) ADD COLUMN \(column) \(definition);")
    }
    func close() {
        for stmt in statementCache.values { sqlite3_finalize(stmt) }
        statementCache.removeAll()
        if let db { sqlite3_close(db) }
        db = nil
    }
    func reopen() { if db == nil { openDatabase() } }

    // MARK: - Primitif SQL (prepared cache + bind)
    // RONDE40_SQLITE_EPOCH: exec private — tidak ada pemanggil
    // eksternal (grep ronde40); jalur sah hanya openDatabase/
    // migrasi/transaction internal. Mutasi eksternal wajib lewat
    // mutator publik ber-generation di bawah.
    @discardableResult
    private func exec(_ sql: String) -> Bool {
        guard let db else { return false }
        let ok = sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK
        if !ok { captureError() }
        let upper = sql.uppercased()
        if upper.contains("DROP ") || upper.contains("ALTER ") {
            for stmt in statementCache.values { sqlite3_finalize(stmt) }
            statementCache.removeAll()
        }
        return ok
    }
    private func captureError() {
        guard let db, let msg = sqlite3_errmsg(db) else { return }
        lastError = String(cString: msg)
    }
    private func statement(for sql: String) -> OpaquePointer? {
        guard let db else { return nil }
        if let cached = statementCache[sql] {
            sqlite3_reset(cached); sqlite3_clear_bindings(cached); return cached
        }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            captureError(); return nil
        }
        statementCache[sql] = stmt; return stmt
    }
    @discardableResult private func bind(_ stmt: OpaquePointer, _ values: [BindValue]) -> Bool {
        var ok = true
        for (i, value) in values.enumerated() {
            let idx = Int32(i + 1)
            let rc: Int32
            switch value {
            case .text(let s): rc = sqlite3_bind_text(stmt, idx, s, -1, transient)
            case .int(let n): rc = sqlite3_bind_int64(stmt, idx, Int64(n))
            case .double(let d): rc = sqlite3_bind_double(stmt, idx, d.isFinite ? d : 0)
            case .null: rc = sqlite3_bind_null(stmt, idx)
            }
            if rc != SQLITE_OK { ok = false; captureError() }
        }
        return ok
    }
    /// Jalankan tulis; kembalikan jumlah baris berubah (-1 bila gagal).
    @discardableResult
    private func write(_ sql: String, _ values: [BindValue] = [], generation: Int) -> Int {
        // RONDE39_SQLITE_FENCE: tulis saat restore ditolak terang,
        // bukan hanya mengandalkan close() (antrean pra-restore yang
        // jalan sesudah reopen tidak boleh menimpa DB hasil restore
        // selama fence masih aktif).
        guard !PersistenceStore.isRestoreFenced else {
            lastError = "RESTORE_FENCE: tulis SQLite ditolak selama restore"
            NSLog("SQLite %@", lastError)
            return -1
        }
        // RONDE40_SQLITE_EPOCH: sesudah fence dibuka lagi, tulisan
        // generasi basi (ditangkap sebelum swap commit) tetap
        // di-drop terang, bukan menimpa DB hasil restore.
        guard generation == PersistenceStore.currentRestoreGeneration else {
            lastError = "RESTORE_EPOCH: tulis SQLite generasi \(generation) basi, kini \(PersistenceStore.currentRestoreGeneration)"
            NSLog("SQLite %@", lastError)
            return -1
        }
        guard let db, let stmt = statement(for: sql) else {
            NSLog("SQLite ronde31-write-failed-propagated prepare: %@", lastError); return -1
        }
        guard bind(stmt, values) else {
            sqlite3_reset(stmt); sqlite3_clear_bindings(stmt)
            NSLog("SQLite ronde31-write-failed-propagated bind: %@", lastError); return -1
        }
        let rc = sqlite3_step(stmt); let changes = Int(sqlite3_changes(db))
        sqlite3_reset(stmt); sqlite3_clear_bindings(stmt)
        guard rc == SQLITE_DONE || rc == SQLITE_ROW else {
            captureError()
            NSLog("SQLite ronde31-write-failed-propagated step rc=%d: %@", rc, lastError)
            return -1
        }
        return changes
    }
    private func query(_ sql: String, _ values: [BindValue] = []) -> [[String]] {
        guard let stmt = statement(for: sql) else { return [] }
        bind(stmt, values); var rows: [[String]] = []
        var stepRC: Int32 = SQLITE_ROW
        while true {
            stepRC = sqlite3_step(stmt)
            if stepRC != SQLITE_ROW { break }
            let cols = sqlite3_column_count(stmt); var row: [String] = []; row.reserveCapacity(Int(cols))
            for c in 0..<cols {
                if let text = sqlite3_column_text(stmt, c) {
                    row.append(String(cString: text))
                } else { row.append("") }
            }
            rows.append(row)
        }
        if stepRC != SQLITE_DONE { captureError(); NSLog("SQLite ronde31-query-failed rc=%d: %@", stepRC, lastError) }
        sqlite3_reset(stmt); sqlite3_clear_bindings(stmt); return rows
    }
    private func scalarInt(_ sql: String, _ values: [BindValue] = []) -> Int {
        query(sql, values).first?.first.flatMap { Int($0) } ?? 0
    }
    private func transaction(generation: Int, _ body: () -> Bool) -> Bool {
        // RONDE40_SQLITE_EPOCH: cek fence+generation SEBELUM BEGIN
        // agar transaksi basi tidak mengambil reserved lock;
        // BEGIN/COMMIT/ROLLBACK via exec private di dalam sah.
        guard !PersistenceStore.isRestoreFenced,
              generation == PersistenceStore.currentRestoreGeneration else {
            lastError = "RESTORE_EPOCH: transaksi SQLite generasi \(generation) ditolak"
            NSLog("SQLite %@", lastError)
            return false
        }
        // ronde31-sqlite-transaction-rollback-on-any-failure
        guard exec("BEGIN IMMEDIATE;") else { return false }
        if body() {
            if exec("COMMIT;") { return true }
            NSLog("SQLite ronde31-commit-failed-rollback: %@", lastError)
            exec("ROLLBACK;"); return false
        }
        exec("ROLLBACK;"); return false
    }
    private func clean(_ text: String, limit: Int) -> String { String(PhysicalAndSecurityGovernor.redact(text).prefix(limit)) }
    private var now: Double { Date().timeIntervalSince1970 }

    // MARK: - Runs
    @discardableResult
    func recordRun(id: String, goal: String, verdict: String, evidence: String, generation: Int) -> Bool {
        let t = now
        let ok = write("""
        INSERT INTO runs(id, goal, verdict, started, finished, evidence, updated) VALUES(?,?,?,?,?,?,?) ON CONFLICT(id) DO UPDATE SET
        goal=excluded.goal, verdict=excluded.verdict, finished=excluded.finished, evidence=excluded.evidence, updated=excluded.updated
        """, [.text(id), .text(clean(goal, limit: 1000)), .text(verdict),
              .double(t), .double(t), .text(clean(evidence, limit: 4000)), .double(t)], generation: generation) >= 0
        if ok { maybeRunRetention(generation: generation) }
        return ok
    }
    func runVerdict(id: String) -> String? { query("SELECT verdict FROM runs WHERE id=?", [.text(id)]).first?.first }
    /// Baris "id|verdict|goal" run terbaru dulu.
    func recentRuns(limit: Int = 20) -> [String] {
        query("SELECT id, verdict, goal FROM runs ORDER BY started DESC LIMIT ?", [.int(max(1, min(limit, 200)))]) .map { $0.joined(separator: "|") }
    }

    // MARK: - Nodes (kanban)
    @discardableResult
    func recordNode(id: String, runID: String, title: String, profile: String, status: String, deltaE: Double, artifact: String, generation: Int) -> Bool {
        recordNodeFull(SQLiteNodeRecord( id: id, runID: runID, title: title, profile: profile, status: status, deltaE: deltaE, artifact: artifact), generation: generation)
    }
    @discardableResult func recordNodeFull(_ node: SQLiteNodeRecord, generation: Int) -> Bool {
        // FK nodes.run_id -> runs.id: pastikan baris run ada (orkestrator
        // mencatat node sebelum run selesai/verdict diketahui).
        if !node.runID.isEmpty {
            guard write("INSERT OR IGNORE INTO runs(id, started, updated) VALUES(?,?,?)", [.text(node.runID), .double(now), .double(now)], generation: generation) >= 0 else { return false }
        }
        return write("""
        INSERT INTO nodes(id, run_id, title, profile, status, delta_e, artifact, parent_id, depth, attempts, heartbeat)
        VALUES(?,?,?,?,?,?,?,?,?,?,?) ON CONFLICT(id) DO UPDATE SET run_id=excluded.run_id, title=excluded.title, profile=excluded.profile,
        status=excluded.status, delta_e=excluded.delta_e, artifact=excluded.artifact, parent_id=excluded.parent_id, depth=excluded.depth,
        attempts=excluded.attempts, heartbeat=excluded.heartbeat
        """, [.text(node.id), .text(node.runID),
              .text(clean(node.title, limit: 300)), .text(node.profile), .text(node.status), .double(node.deltaE),
              .text(clean(node.artifact, limit: 2000)), .text(node.parentID), .int(node.depth), .int(node.attempts), .double(now)], generation: generation) >= 0
    }
    /// Banyak node dalam satu transaksi (snapshot graf utuh).
    @discardableResult
    func recordNodes(_ nodes: [SQLiteNodeRecord], generation: Int) -> Bool {
        transaction(generation: generation) {
            for node in nodes where !recordNodeFull(node, generation: generation) { return false }
            return true
        }
    }
    @discardableResult
    func heartbeatNode(id: String, generation: Int) -> Bool { write("UPDATE nodes SET heartbeat=? WHERE id=?", [.double(now), .text(id)], generation: generation) >= 0 }
    func nodeStatus(id: String) -> String? { query("SELECT status FROM nodes WHERE id=?", [.text(id)]).first?.first }
    /// Node yang belum selesai — untuk resume marathon setelah relaunch.
    /// Format lama dipertahankan: "id|title|status".
    func unfinishedNodes() -> [String] {
        query("SELECT id, title, status FROM nodes WHERE status NOT IN ('SUCCEEDED','FAILED') ORDER BY heartbeat DESC LIMIT 100").map { $0.joined(separator: "|") }
    }
    /// Versi kaya: "id|run_id|title|profile|status|delta_e|parent_id|depth".
    func unfinishedNodeRecords() -> [String] {
        query("""
        SELECT id, COALESCE(run_id,''), title, profile, status, delta_e, parent_id, depth FROM nodes WHERE status NOT IN
        ('SUCCEEDED','FAILED') ORDER BY heartbeat DESC LIMIT 100
        """).map { $0.joined(separator: "|") }
    }
    func nodes(forRun runID: String) -> [String] {
        query("SELECT id, title, profile, status, delta_e, artifact FROM nodes WHERE run_id=? ORDER BY heartbeat ASC", [.text(runID)]).map { $0.joined(separator: "|") }
    }

    // MARK: - Artefak
    @discardableResult
    func recordArtifact(id: String, nodeID: String, kind: String, summary: String, body: String, generation: Int) -> Bool {
        write("INSERT OR REPLACE INTO artifacts(id, node_id, kind, summary, body, created) VALUES(?,?,?,?,?,?)", [.text(id), .text(nodeID), .text(kind),
              .text(clean(summary, limit: 600)), .text(clean(body, limit: 8000)), .double(now)], generation: generation) >= 0
    }
    /// Baris "kind|summary|body" artefak satu node, terbaru dulu.
    func artifacts(nodeID: String, limit: Int = 10) -> [String] {
        query("SELECT kind, summary, body FROM artifacts WHERE node_id=? ORDER BY created DESC LIMIT ?", [.text(nodeID), .int(max(1, min(limit, 100)))]) .map { $0.joined(separator: "|") }
    }

    // MARK: - Playbook prosedural
    @discardableResult
    func savePlaybook(domain: String, body: String, generation: Int) -> Bool {
        // Upsert mempertahankan penghitung sukses/gagal yang sudah terkumpul.
        write("""
        INSERT INTO playbooks(domain, body, failures, successes, updated) VALUES(?,?,0,0,?) ON CONFLICT(domain) DO UPDATE SET
        body=excluded.body, updated=excluded.updated
        """, [.text(domain), .text(clean(body, limit: 8000)), .double(now)], generation: generation) >= 0
    }
    func playbook(domain: String) -> String? { query("SELECT body FROM playbooks WHERE domain=?", [.text(domain)]).first?.first }
    @discardableResult
    func recordPlaybookOutcome(domain: String, success: Bool, generation: Int) -> Bool {
        if success {
            return write("""
        INSERT INTO playbooks(domain, body, failures, successes, updated) VALUES(?,'',0,1,?) ON CONFLICT(domain) DO UPDATE SET
        successes=successes+1, updated=excluded.updated
        """, [.text(domain), .double(now)], generation: generation) >= 0
        } else {
            return write("""
        INSERT INTO playbooks(domain, body, failures, successes, updated) VALUES(?,'',1,0,?) ON CONFLICT(domain) DO UPDATE SET
        failures=failures+1, updated=excluded.updated
        """, [.text(domain), .double(now)], generation: generation) >= 0
        }
    }
    /// Baris "domain|successes|failures" semua playbook.
    func playbookStats() -> [String] {
        query("SELECT domain, successes, failures FROM playbooks ORDER BY domain") .map { $0.joined(separator: "|") }
    }

    // MARK: - Benchmark
    @discardableResult
    func recordBenchmark(caseID: String, passed: Bool, ms: Int, detail: String, generation: Int) -> Bool {
        write("INSERT OR REPLACE INTO benchmark(case_id, passed, ms, detail, at) VALUES(?,?,?,?,?)", [.text(caseID), .int(passed ? 1 : 0), .int(ms),
              .text(clean(detail, limit: 500)), .double(now)], generation: generation) >= 0
    }
    /// Baris "case_id|passed|ms|detail".
    func benchmarkHistory(limit: Int = 50) -> [String] {
        query("SELECT case_id, passed, ms, detail FROM benchmark ORDER BY at DESC LIMIT ?", [.int(max(1, min(limit, 500)))]) .map { $0.joined(separator: "|") }
    }
    func benchmarkPassRate() -> Double {
        let row = query("SELECT COALESCE(SUM(passed),0), COUNT(*) FROM benchmark").first ?? []
        guard row.count == 2, let passed = Double(row[0]), let total = Double(row[1]), total > 0 else { return 0 }
        return passed / total
    }

    // MARK: - Memori FTS5
    @discardableResult
    func remember(title: String, body: String, tags: String, generation: Int) -> Bool {
        let t = clean(title, limit: 300); let b = clean(body, limit: 4000); let g = clean(tags, limit: 300)
        // ronde151 dedupe hash: judul+isi identik tidak
        // digandakan di FTS (audit: remember duplikat).
        let hash151 = Self.payloadHash(t + "|" + b)
        let existing151 = query(
            "SELECT title, body FROM memory_fts WHERE title=? LIMIT 20",
            [.text(t)])
        if existing151.contains(where: {
            $0.count >= 2 && Self.payloadHash($0[0] + "|" + $0[1]) == hash151
        }) { return true }
        if hasMemoryCreatedColumn {
            return write("INSERT INTO memory_fts(title, body, tags, created) VALUES(?,?,?,?)", [.text(t), .text(b), .text(g), .double(now)], generation: generation) >= 0
        } else { return write("INSERT INTO memory_fts(title, body, tags) VALUES(?,?,?)", [.text(t), .text(b), .text(g)], generation: generation) >= 0 }
    }
    /// Query FTS5 disanitasi: token alfanumerik saja, tiap token dikutip dan
    /// dijadikan prefix-match, digabung OR agar recall tinggi. Operator FTS
    /// dari input mentah tidak pernah diteruskan (anti error sintaks/injeksi).
    static func ftsQuery(from raw: String) -> String {
        let tokens = raw.lowercased() .split(whereSeparator: { !$0.isLetter && !$0.isNumber }) .map(String.init) .filter { $0.count >= 2 } .prefix(12)
        return tokens.map { "\"\($0)\"*" }.joined(separator: " OR ")
    }
    func searchMemory(_ queryText: String, limit: Int = 8) -> [(text: String, sensitivity: PrivacyLevel)] {
        let fts = Self.ftsQuery(from: queryText)
        guard !fts.isEmpty else { return [] }
        // ronde151: baris bertag failed151 tidak ter-recall
        // sebagai fakta; query masuk sini mentah satu kali
        // (double-FTS diperbaiki di MemoryPromptEngine.recall).
        return query("SELECT title, body, tags FROM memory_fts WHERE memory_fts MATCH ? ORDER BY rank LIMIT ?", [.text(fts), .int(max(1, min(limit, 50)))])
            .filter { $0.count < 3 || !$0[2].contains("failed151") }
            .map { row in
                // Ronde156: label di tags; tanpa label = Personal.
                let tags156 = row.count >= 3 ? row[2] : ""
                let sens156: PrivacyLevel = tags156.contains("privacy156:secret") ? .secret
                    : tags156.contains("privacy156:personal") ? .personal
                    : tags156.contains("privacy156:public") ? .publicMode : .personal
                return (text: "\(row[0]): \(row[1])", sensitivity: sens156)
            }
    }
    func memoryCount() -> Int { scalarInt("SELECT COUNT(*) FROM memory_fts") }

    // MARK: - Submit journal (idempotensi)
    /// Hash payload stabil (FNV-1a 64) untuk kunci journal.
    nonisolated static func payloadHash(_ text: String) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in text.utf8 {
            hash ^= UInt64(byte); hash = hash &* 0x0000_0100_0000_01b3
        }
        return String(hash, radix: 16)
    }
    /// Reservasi sebelum eksekusi. false = kunci sudah ada (jangan eksekusi
    /// ulang; cek submitState untuk memutuskan verifikasi/retry).
    func reserveSubmit(key: String, tool: String, payloadHash: String, generation: Int) -> Bool {
        let t = now
        let changes = write("""
        INSERT INTO submit_journal(key, tool, payload_hash, state, result, created, updated) VALUES(?,?,?,'reserved','',?,?) ON CONFLICT(key)
        DO NOTHING
        """, [.text(key), .text(tool), .text(payloadHash), .double(t), .double(t)], generation: generation)
        if changes == 1 { lastReserveSubmitOutcome = "reserved"; return true }
        if changes == 0 {
            lastReserveSubmitOutcome = "ronde31-reserve-conflict-existing"
            lastError = lastReserveSubmitOutcome
        } else {
            lastReserveSubmitOutcome = "ronde31-reserve-db-error:\(lastError)"
            NSLog("SQLite %@", lastReserveSubmitOutcome)
        }
        return false
    }
    func submitState(key: String) -> SubmitJournalState? {
        query("SELECT state FROM submit_journal WHERE key=?", [.text(key)]) .first?.first.flatMap { SubmitJournalState(rawValue: $0) }
    }
    /// RONDE39_SAVE_BOOL: transisi terminal dilaporkan; false =
    /// entri tetap reserved/unknown dan wajib diverifikasi, bukan
    /// dianggap terminal.
    @discardableResult
    func completeSubmit(key: String, result: String, generation: Int) -> Bool { transitionSubmit(key: key, state: .completed, result: result, generation: generation) }
    @discardableResult
    func rejectSubmit(key: String, reason: String, generation: Int) -> Bool { transitionSubmit(key: key, state: .rejected, result: reason, generation: generation) }
    @discardableResult
    func markSubmitUnknown(key: String, note: String = "", generation: Int) -> Bool { transitionSubmit(key: key, state: .unknown, result: note, generation: generation) }
    @discardableResult private func transitionSubmit(key: String, state: SubmitJournalState, result: String, generation: Int) -> Bool {
        // ronde31-submit-transition-failure-propagated
        let changes = write("UPDATE submit_journal SET state=?, result=?, updated=? WHERE key=?", [.text(state.rawValue), .text(clean(result, limit: 1000)), .double(now), .text(key)], generation: generation)
        if changes != 1 { NSLog("SQLite ronde31-submit-transition-failed changes=%d %@", changes, lastError); return false }
        return true
    }
    /// Baris "key|tool|state" yang masih reserved/unknown (perlu verifikasi).
    func pendingSubmits() -> [String] {
        query("SELECT key, tool, state FROM submit_journal WHERE state IN ('reserved','unknown') ORDER BY created ASC LIMIT 100").map { $0.joined(separator: "|") }
    }

    // MARK: - Retention, checkpoint, statistik
    private func maybeRunRetention(generation: Int) {
        guard now - lastRetentionAt > 86_400 else { return }
        lastRetentionAt = now; _ = pruneRetention(generation: generation)
    }
    /// Bersihkan data lama. Run dengan node belum selesai tidak pernah
    /// dihapus. Kembalikan ringkasan jumlah baris terhapus per tabel.
    @discardableResult
    func pruneRetention(maxRuns: Int = 500, artifactDays: Double = 30, journalDays: Double = 30, memoryCap: Int = 5000, generation: Int) -> String {
        let t = now; var removed: [String] = []; let artifactCutoff = t - artifactDays * 86_400
        removed.append("artifacts=\(max(0, write( "DELETE FROM artifacts WHERE created < ? AND created > 0", [.double(artifactCutoff)], generation: generation)))")
        let journalCutoff = t - journalDays * 86_400
        removed.append("journal=\(max(0, write("DELETE FROM submit_journal WHERE state IN ('completed','rejected') AND updated < ?", [.double(journalCutoff)], generation: generation)))")
        // Node terminal milik run lama dihapus dulu (FK tanpa CASCADE),
        // run dengan node belum selesai tetap dipertahankan utuh.
        _ = write("DELETE FROM nodes WHERE status IN ('SUCCEEDED','FAILED','FROZEN') AND run_id IN ( SELECT id FROM runs ORDER BY started DESC LIMIT -1 OFFSET ?)", [.int(max(10, maxRuns))], generation: generation)
        removed.append("runs=\(max(0, write("""
        DELETE FROM runs WHERE id IN ( SELECT id FROM runs ORDER BY started DESC LIMIT -1 OFFSET ?) AND NOT EXISTS ( SELECT 1 FROM nodes WHERE
        nodes.run_id = runs.id)
        """, [.int(max(10, maxRuns))], generation: generation)))")
        removed.append("nodes=\(max(0, write("DELETE FROM nodes WHERE status IN ('SUCCEEDED','FAILED','FROZEN') AND run_id NOT IN (SELECT id FROM runs)", generation: generation)))")
        removed.append("memory=\(max(0, write("DELETE FROM memory_fts WHERE rowid NOT IN ( SELECT rowid FROM memory_fts ORDER BY rowid DESC LIMIT ?)", [.int(max(100, memoryCap))], generation: generation)))")
        checkpoint(); return "retention " + removed.joined(separator: " ")
    }
    /// Lipat WAL kembali ke file utama (aman dipanggil kapan saja).
    /// RONDE40_SQLITE_EPOCH: checkpoint sengaja TIDAK di-guard
    /// fence/generation — WAL checkpoint bukan mutasi logis dan
    /// jalur restore sah memanggilnya pra-swap sebelum close
    /// (GoogleBackupService); memblokirnya merusak restore.
    func checkpoint() { _ = query("PRAGMA wal_checkpoint(TRUNCATE)") }
    func integrityOK() -> Bool { query("PRAGMA integrity_check").first?.first == "ok" }
    /// "runs=N nodes=N artifacts=N playbooks=N benchmark=N memory=N journal=N"
    func statsLine() -> String {
        let row = query("""
        SELECT (SELECT COUNT(*) FROM runs), (SELECT COUNT(*) FROM nodes), (SELECT COUNT(*) FROM artifacts), (SELECT COUNT(*) FROM playbooks),
        (SELECT COUNT(*) FROM benchmark), (SELECT COUNT(*) FROM memory_fts), (SELECT COUNT(*) FROM submit_journal)
        """).first ?? []
        let labels = ["runs", "nodes", "artifacts", "playbooks", "benchmark", "memory", "journal"]
        guard row.count == labels.count else { return "sqlite tertutup" }
        return zip(labels, row).map { "\($0)=\($1)" }.joined(separator: " ")
    }
    func databaseSizeBytes() -> Int {
        let root = PersistenceStore.root
        let names = ["bays_core.sqlite", "bays_core.sqlite-wal", "bays_core.sqlite-shm"]
        return names.reduce(0) { sum, name in
            let path = root.appendingPathComponent(name).path; let attrs = try? FileManager.default.attributesOfItem(atPath: path)
            return sum + ((attrs?[.size] as? NSNumber)?.intValue ?? 0)
        }
    }
}
