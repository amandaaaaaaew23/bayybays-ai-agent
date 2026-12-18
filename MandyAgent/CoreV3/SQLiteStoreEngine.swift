import Foundation
import SQLite3

// Frozen Build Manifest v1.1 — CoreV3. Pola Hermes (kanban SQLite WAL + FTS5),
// implementasi native Apple SDK, 0 dependency eksternal.

/// Penyimpanan orkestrasi/memori/evaluasi. Chat & settings lama tetap JSON.
actor SQLiteStoreEngine {
    static let shared = SQLiteStoreEngine()
    private var db: OpaquePointer?
    private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    private init() { open() }

    private func open() {
        let url = PersistenceStore.root.appendingPathComponent("bays_core.sqlite")
        guard sqlite3_open(url.path, &db) == SQLITE_OK else { db = nil; return }
        exec("PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL; PRAGMA foreign_keys=ON;")
        exec("""
        CREATE TABLE IF NOT EXISTS runs(id TEXT PRIMARY KEY, goal TEXT, verdict TEXT,
          started REAL, finished REAL, evidence TEXT);
        CREATE TABLE IF NOT EXISTS nodes(id TEXT PRIMARY KEY, run_id TEXT, title TEXT,
          profile TEXT, status TEXT, delta_e REAL DEFAULT 0, artifact TEXT,
          FOREIGN KEY(run_id) REFERENCES runs(id));
        CREATE TABLE IF NOT EXISTS artifacts(id TEXT PRIMARY KEY, node_id TEXT,
          kind TEXT, summary TEXT, body TEXT, created REAL);
        CREATE TABLE IF NOT EXISTS playbooks(domain TEXT PRIMARY KEY, body TEXT,
          failures INTEGER DEFAULT 0, updated REAL);
        CREATE TABLE IF NOT EXISTS benchmark(case_id TEXT PRIMARY KEY, passed INTEGER,
          ms INTEGER, detail TEXT, at REAL);
        CREATE VIRTUAL TABLE IF NOT EXISTS memory_fts USING fts5(title, body, tags);
        """)
    }

    @discardableResult
    func exec(_ sql: String) -> Bool {
        guard let db else { return false }
        return sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK
    }

    private func bindRun(_ sql: String, _ values: [String]) -> Bool {
        guard let db else { return false }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return false }
        defer { sqlite3_finalize(stmt) }
        for (i, v) in values.enumerated() {
            sqlite3_bind_text(stmt, Int32(i + 1), v, -1, transient)
        }
        return sqlite3_step(stmt) == SQLITE_DONE
    }

    func recordRun(id: String, goal: String, verdict: String, evidence: String) {
        _ = bindRun("INSERT OR REPLACE INTO runs VALUES(?,?,?,?,?,?)",
                    [id, goal, verdict, "\(Date().timeIntervalSince1970)",
                     "\(Date().timeIntervalSince1970)", evidence])
    }

    func recordNode(id: String, runID: String, title: String, profile: String,
                    status: String, deltaE: Double, artifact: String) {
        _ = bindRun("INSERT OR REPLACE INTO nodes VALUES(?,?,?,?,?,?,?)",
                    [id, runID, title, profile, status, "\(deltaE)", artifact])
    }

    func recordBenchmark(caseID: String, passed: Bool, ms: Int, detail: String) {
        _ = bindRun("INSERT OR REPLACE INTO benchmark VALUES(?,?,?,?,?)",
                    [caseID, passed ? "1" : "0", "\(ms)", detail,
                     "\(Date().timeIntervalSince1970)"])
    }

    func remember(title: String, body: String, tags: String) {
        _ = bindRun("INSERT INTO memory_fts(title,body,tags) VALUES(?,?,?)",
                    [title, body, tags])
    }

    func searchMemory(_ query: String, limit: Int = 8) -> [String] {
        guard let db else { return [] }
        var stmt: OpaquePointer?
        let sql = "SELECT title, body FROM memory_fts WHERE memory_fts MATCH ? LIMIT ?"
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, query, -1, transient)
        sqlite3_bind_int(stmt, 2, Int32(limit))
        var out: [String] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let t = sqlite3_column_text(stmt, 0).map { String(cString: $0) } ?? ""
            let b = sqlite3_column_text(stmt, 1).map { String(cString: $0) } ?? ""
            out.append("\(t): \(b)")
        }
        return out
    }

    func savePlaybook(domain: String, body: String) {
        _ = bindRun("INSERT OR REPLACE INTO playbooks VALUES(?,?,0,?)",
                    [domain, body, "\(Date().timeIntervalSince1970)"])
    }

    func playbook(domain: String) -> String? {
        guard let db else { return nil }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT body FROM playbooks WHERE domain=?",
                                 -1, &stmt, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, domain, -1, transient)
        guard sqlite3_step(stmt) == SQLITE_ROW,
              let c = sqlite3_column_text(stmt, 0) else { return nil }
        return String(cString: c)
    }

    /// Node yang belum selesai dari run terakhir — untuk resume marathon.
    func unfinishedNodes() -> [String] {
        guard let db else { return [] }
        var stmt: OpaquePointer?
        let sql = "SELECT id,title,status FROM nodes WHERE status NOT IN ('SUCCEEDED','FAILED')"
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }
        var out: [String] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            out.append((0...2).map {
                sqlite3_column_text(stmt, Int32($0)).map { String(cString: $0) } ?? ""
            }.joined(separator: "|"))
        }
        return out
    }
}
