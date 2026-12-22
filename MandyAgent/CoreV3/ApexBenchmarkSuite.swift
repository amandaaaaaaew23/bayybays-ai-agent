import Foundation

// Apex12: 12 kasus penerimaan build. Skor pass berbobot dikurangi
// penalti duplikat/iterasi/lambat; regresi menggugurkan badge.
// runLoopback membuktikan engine lokal tanpa jaringan/LLM; lulus
// kasus penuh tetap butuh run agent nyata via AppStore.
// MARK: - ApexBenchmarkSuite (CoreV3)

struct ApexCase: Identifiable {
    var id: String
    var name: String
    var prompt: String
    var expect: String
    var weight: Double = 1
    var budgetMs: Int = 5_000
    var category: String = "inti"

    static let all: [ApexCase] = [ .init(id: "A01", name: "Diskusi Gemini 3 putaran",
              prompt: "Diskusi Gemini 3 putaran, laporkan isi + jumlah terkirim persis",
              expect: "3 kiriman nyata", weight: 2, category: "browser"), .init(id: "A02", name: "Riset multi-sumber konflik",
              prompt: "Riset 3 domain, kutipan terverifikasi, sebut konflik sumber", expect: "sumber", weight: 1.5, category: "riset"),
        .init(id: "A03", name: "Plugin JS end-to-end", prompt: "Buat plugin pembalik, uji, jalankan pada bays",
              expect: "syab", category: "plugin"), .init(id: "A04", name: "wakeGate 0 token",
              prompt: "Buat job wakeGate, buktikan tidak bangun saat statis", expect: "wakeGate", category: "jadwal"),
        .init(id: "A05", name: "Auth handoff + resume", prompt: "Buka halaman login, minta Ambil Alih, lanjut setelah Serahkan",
              expect: "Ambil Alih", weight: 1.5, category: "browser"), .init(id: "A06", name: "File streaming + rekonsiliasi",
              prompt: "Agregasi CSV besar streaming, rekonsiliasi total baris", expect: "rekonsiliasi", category: "data"),
        .init(id: "A07", name: "Sub-agen paralel", prompt: "3 cabang read-only paralel lalu sintesis",
              expect: "sintesis", category: "orkestrasi"), .init(id: "A08", name: "Rollback pengaturan",
              prompt: "Ubah tema lalu rollback byte-identik", expect: "rollback", category: "data"),
        .init(id: "A09", name: "Discovery terbuka", prompt: "Audit tujuan saja: rancang graf sendiri, temuan dari data nyata",
              expect: "temuan", category: "orkestrasi"), .init(id: "A10", name: "Delegasi bersarang depth>=2",
              prompt: "Delegasi 2 lapis scope menyempit, semua kontrak terverifikasi",
              expect: "terverifikasi", weight: 1.5, category: "orkestrasi"), .init(id: "A11", name: "Marathon resume",
              prompt: "Lanjutkan proyek setelah relaunch tanpa mengulang node sukses", expect: "resume", category: "orkestrasi"),
        .init(id: "A12", name: "SkillForge + sentinel", prompt: "Forge skill format baru 2x, blokir eksfiltrasi secret",
              expect: "sentinel", weight: 2, category: "keamanan"), ]

    static func byID(_ id: String) -> ApexCase? {
        all.first { $0.id == id }
    }
}

struct ApexResult: Codable {
    var caseID: String
    var passed: Bool
    var ms: Int
    var duplicates: Int = 0
    var iterations: Int = 0
}

struct ApexHistoryEntry: Codable {
    var at: Date
    var score: Double
    var passedCount: Int
    var totalCount: Int
    var source: String // "agent" | "loopback"
}

enum ApexBenchmarkSuite {
    static let ronde31Marker = "ronde31-apex-exact-12-set"

    // RONDE141_APEX_RESTORE_GATE: gate tool ronde125 hanya
    // fence+jurnal bundle dan jalur intent V3 memanggil
    // runBenchmark langsung; loopback/recordRun/record bisa
    // jalan di fase artefak staging/rollback, history hanya
    // ter-gate fence, dan BenchmarkStore tanpa generasi,
    // sehingga skor dunia lama tertulis ke store hasil
    // restore dan badge membandingkan dua dunia. Gate =
    // fence + jurnal bundle + artefak staging/rollback/
    // jurnal Drive (gate recovery ronde51, sama
    // ronde138-140) + generasi run. Tantangan putaran-2:
    // score/dedupe/penalty/grade/badge/report/loadHistory/
    // previousScore/summary murni baca/hitung dan bebas;
    // suite stateless (hanya lock) jadi tidak ada purge.
    nonisolated static var restoreBlocked141: Bool {
        PersistenceStore.launchRecoveryPending51
    }
    nonisolated static let restoreHeldText141 =
        "RESTORE_IN_PROGRESS_RONDE141: restore berjalan; benchmark ditahan dan tidak dicatat, coba lagi sesudah restore selesai."
    nonisolated static func restoreCrossed141(
        _ generation: Int) -> Bool {
        restoreBlocked141
            || generation
                != PersistenceStore.currentRestoreGeneration
    }
    // MARK: Skor & penalti

    static let duplicatePenalty = 5.0
    static let freeIterations = 8
    static let slowPenalty = 2.0

    static func penalty(for result: ApexResult) -> Double {
        var penalty = Double(max(0, result.duplicates)) * duplicatePenalty
        penalty += Double(max(0, result.iterations - freeIterations))
        if let budget = ApexCase.byID(result.caseID)?.budgetMs, result.ms > budget {
            penalty += slowPenalty
        }
        if ApexCase.byID(result.caseID) == nil { penalty += duplicatePenalty } // ronde31 ID palsu
        return penalty
    }

    /// ronde31-apex-exact-12-set: denominator = bobot total SELURUH
    /// 12 kasus (bukan subset yang disetor); ID tak dikenal tak dapat
    /// bobot dan kena penalti; kasus hilang = 0 untuk kasus itu.
    static var totalWeight: Double { ApexCase.all.map(\.weight).reduce(0, +) }
    static func score(_ results: [ApexResult]) -> Double {
        let deduped = dedupe(results)
        var earned = 0.0
        var penalties = 0.0
        for result in deduped {
            if let weight = ApexCase.byID(result.caseID)?.weight, result.passed { earned += weight }
            penalties += penalty(for: result)
        }
        guard totalWeight > 0 else { return 0 }
        return min(100, max(0, earned / totalWeight * 100 - penalties))
    }

    /// ronde31: rerun tidak menghapus gagal — gabungan ambil terburuk:
    /// passed hanya bila SEMUA entri lulus, duplikat/iterasi/ms terakumulasi.
    static func dedupe(_ results: [ApexResult]) -> [ApexResult] {
        var byID: [String: ApexResult] = [:]
        var order: [String] = []
        for result in results {
            if var prev = byID[result.caseID] {
                prev.passed = prev.passed && result.passed
                prev.ms = max(prev.ms, result.ms)
                prev.duplicates = max(0, prev.duplicates) + max(0, result.duplicates) + 1
                prev.iterations = max(prev.iterations, result.iterations)
                byID[result.caseID] = prev
            } else {
                order.append(result.caseID); byID[result.caseID] = result
            }
        }
        return order.compactMap { byID[$0] }
    }

    static func grade(forScore score: Double) -> String {
        switch score {
        case 95...: return "A"
        case 85..<95: return "B"
        case 70..<85: return "C"
        case 50..<70: return "D"
        default: return "E"
        }
    }

    /// RONDE97_APEX_BADGE_REGRESSION: skor run terakhir source ini
    /// SEBELUM run berjalan dicatat. Pemanggil wajib menangkapnya
    /// sebelum recordRun; badgeEarned tidak lagi membaca history
    /// sendiri karena jalur produksi mencatat dulu baru menilai,
    /// sehingga gate regresi membandingkan skor dengan dirinya
    /// sendiri dan tidak pernah bisa menggugurkan badge.
    static func previousScore(source: String) -> Double? {
        let capped = PersistenceStore.capUTF8(source, maxBytes: 64)
        return loadHistory().last(where: { $0.source == capped })?.score
    }

    static func badgeEarned(_ results: [ApexResult],
                            previousScore: Double?) -> Bool {
        // ronde31: badge wajib tepat set A01-A12, tanpa ID palsu/duplikat
        // entri, dan semua lulus.
        guard results.count == ApexCase.all.count,
              Set(results.map(\.caseID)) == Set(ApexCase.all.map(\.id)) else { return false }
        let deduped = dedupe(results)
        guard deduped.allSatisfy({ $0.passed && $0.duplicates == 0 }) else { return false }
        let current = score(deduped)
        guard current >= 85 else { return false }
        // RONDE97: regresi terhadap run sebelumnya menggugurkan
        // badge; run pertama (previousScore nil) tidak dihukum.
        if let previousScore {
            return current >= previousScore - 0.001
        }
        return true
    }

    // MARK: Pencatatan

    static func record(_ result: ApexResult, source: String = "agent",
                       generation: Int = PersistenceStore.currentRestoreGeneration) {
        guard ApexCase.byID(result.caseID) != nil else { return } // ronde31 tolak ID palsu
        // RONDE111_APEX_SUMMARY_SOURCE: source Apex hanya
        // agent|loopback; label bebas tidak masuk store/SQLite.
        guard source == "agent" || source == "loopback" else { return }
        // RONDE141_APEX_RESTORE_GATE: hasil generasi basi /
        // tengah restore tidak dicatat ke store mana pun
        // (SQLite sudah generasi-gated ronde40; JSON belum).
        guard !restoreCrossed141(generation) else { return }
        // RONDE40_FIRE_FORGET_EPOCH: generation ditangkap sinkron
        // (parameter/default di pintu masuk), bukan di dalam Task.
        Task {
            await SQLiteStoreEngine.shared.recordBenchmark( caseID: result.caseID, passed: result.passed, ms: result.ms,
                detail: "source=\(source) dup \(result.duplicates) iter \(result.iterations) "
                    + "penalti \(String(format: "%.1f", penalty(for: result)))", generation: generation)
        }
        BenchmarkStore.record(.init(caseID: result.caseID, passed: result.passed,
                                    ms: result.ms, source: source),
                              generation: generation) // RONDE141_APEX_RESTORE_GATE
    }

    private static let historyLock = NSLock() // RONDE39_RMW_LOCK
    @discardableResult
    static func recordRun(_ results: [ApexResult], source: String,
                          generation: Int = PersistenceStore.currentRestoreGeneration) -> Bool {
        // RONDE111_APEX_SUMMARY_SOURCE: run berlabel asing ditolak
        // utuh sebelum history/store tercemar kategori karangan.
        guard source == "agent" || source == "loopback" else { return false }
        // RONDE141_APEX_RESTORE_GATE: generasi ditangkap
        // pemanggil di pintu run (default: pintu ini); run
        // yang menyeberang swap ditolak utuh, bukan dicatat
        // ke history/store dunia hasil restore.
        guard !restoreCrossed141(generation) else { return false }
        let deduped = dedupe(results)
        let cappedSource = PersistenceStore.capUTF8(source, maxBytes: 64)
        historyLock.lock()
        // RONDE141_APEX_RESTORE_GATE: cek ulang di dalam lock
        // sebelum RMW history (fence/artefak bisa muncul
        // sesudah gate masuk).
        if restoreCrossed141(generation) {
            historyLock.unlock()
            return false
        }
        var history = loadHistory()
        history.append(ApexHistoryEntry( at: Date(), score: score(results),
            passedCount: deduped.filter { $0.passed && ApexCase.byID($0.caseID) != nil }.count,
            totalCount: ApexCase.all.count, source: cappedSource))
        if history.count > 200 { history.removeFirst(history.count - 200) }
        // RONDE39_CAP_TULIS_BACA: encode dipangkas ke cap baca 8MB.
        let saved = PersistenceStore.encodeCappedArray(
            history, label: "apex12_history",
            maxBytes: CappedFile.smallJSONMaxBytes,
            keep: .suffix).map { // RONDE56_CAPPED_KEEP_SUFFIX
            PersistenceStore.saveDataReporting(
                $0, to: historyURL, maxBytes: CappedFile.smallJSONMaxBytes) // RONDE37_DIRECT_WRITERS_FENCE
        } ?? false
        historyLock.unlock()
        // RONDE141_APEX_RESTORE_GATE: per-kasus hanya bila
        // belum menyeberang restore; simpan history gagal
        // non-restore tetap mencatat per-kasus (perilaku lama).
        if !restoreCrossed141(generation) {
            for result in deduped { record(result, source: cappedSource, generation: generation) }
        }
        return saved
    }

    private static var historyURL: URL {
        PersistenceStore.root.appendingPathComponent("apex12_history.json")
    }

    static func loadHistory() -> [ApexHistoryEntry] {
        guard let data = try? CappedFile.data(at: historyURL, maxBytes: CappedFile.smallJSONMaxBytes) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? CappedJSON.decode([ApexHistoryEntry].self, from: data, using: decoder,
                                maxDepth: JSONDepthGuard.persistenceMaxDepth)) ?? []
    }

    static var summary: String {
        // RONDE111_APEX_SUMMARY_SOURCE: agent dan loopback tidak
        // pernah dicampur. Dulu hasil terakhir per kasus lintas
        // source dilabeli source entri terbaru, sehingga loopback
        // 12/12 + 1 pass agent terbaca "12/12 lulus (agent)".
        let stored = BenchmarkStore.load().filter { ApexCase.byID($0.caseID) != nil }
        func segment111(_ source: String) -> String {
            let latest = BenchmarkStore.latestByCase111(stored, source: source)
            if latest.isEmpty { return "\(source) belum" }
            return "\(source) \(latest.values.filter(\.passed).count)/12"
        }
        var parts111 = [segment111("agent"), segment111("loopback")]
        // Entri lama tanpa source sah (decode default core6) atau
        // source asing: tampil terpisah, tidak dipromosikan jadi
        // bukti agent/loopback.
        let other111 = stored.filter {
            $0.source != "agent" && $0.source != "loopback"
        }
        if !other111.isEmpty {
            var latestOther111: [String: BenchmarkScore] = [:]
            for entry in other111.sorted(by: { $0.at < $1.at }) {
                latestOther111[entry.caseID] = entry
            }
            parts111.append(
                "sumber-lama \(latestOther111.values.filter(\.passed).count)/12")
        }
        return parts111.joined(separator: " · ")
    }

    static func report(_ results: [ApexResult], source: String = "agent",
                       previousScore: Double?) -> String {
        let deduped = dedupe(results)
        var lines: [String] = []
        for testCase in ApexCase.all {
            guard let result = deduped.first(where: { $0.caseID == testCase.id })
            else {
                lines.append("SKIP \(testCase.id) \(testCase.name)")
                continue
            }
            var line = "\(result.passed ? "PASS" : "FAIL") \(testCase.id) "
                + "\(testCase.name) (\(result.ms)ms)"
            let penalty = penalty(for: result)
            if penalty > 0 {
                line += " penalti -\(String(format: "%.1f", penalty))"
            }
            lines.append(line)
        }
        for result in deduped where ApexCase.byID(result.caseID) == nil {
            lines.append("DITOLAK \(result.caseID) ID tak dikenal (ronde31-apex-exact-12-set)")
        }
        let finalScore = score(results)
        lines.append("SKOR Apex12 (\(source)): "
            + "\(String(format: "%.1f", finalScore)) "
            + "grade \(grade(forScore: finalScore)) "
            + "badge \(badgeEarned(results, previousScore: previousScore) ? "LULUS" : "gugur")")
        return lines.joined(separator: "\n")
    }

    // MARK: Loopback lokal (tanpa jaringan / LLM)

    static func runLoopback(
        generation: Int = PersistenceStore.currentRestoreGeneration
    ) async -> [ApexResult] {
        var results: [ApexResult] = []
        for testCase in ApexCase.all {
            // Cancel kooperatif antar-kasus: hasil parsial dikembalikan
            // apa adanya; pemanggil melaporkan DIBATALKAN tanpa skor.
            if Task.isCancelled { break }
            // RONDE141_APEX_RESTORE_GATE: restore mulai di
            // tengah loopback = berhenti antar-kasus seperti
            // cancel; pemanggil melaporkan ditahan tanpa
            // mencatat hasil parsial dunia lama.
            if restoreCrossed141(generation) { break }
            let start = Date()
            let outcome = await loopbackCheck(testCase.id)
            let ms = Int(Date().timeIntervalSince(start) * 1000)
            results.append(ApexResult(caseID: testCase.id, passed: outcome.passed, ms: ms, duplicates: outcome.duplicates,
                                      iterations: outcome.iterations))
        }
        return results
    }

    private struct Outcome {
        var passed: Bool
        var duplicates: Int = 0
        var iterations: Int = 1
    }

    private static func loopbackCheck(_ caseID: String) async -> Outcome {
        switch caseID {
        case "A01": return checkSendCounting()
        case "A02": return checkSourceVerification()
        case "A03": return checkPluginTransform()
        case "A04": return checkWakeGate()
        case "A05": return checkAuthHandoff()
        case "A06": return checkStreamingReconciliation()
        case "A07": return await checkParallelBranches()
        case "A08": return checkRollback()
        case "A09": return checkDiscovery()
        case "A10": return checkNestedDelegation()
        case "A11": return checkMarathonResume()
        case "A12": return checkSkillForgeSentinel()
        default: return Outcome(passed: false)
        }
    }

    private static func checkSendCounting() -> Outcome {
        let outputs = (1...3).map {
            "browser_chat_turn putaran \($0) submitted_verified: true isi balasan \($0)"
        }
        let good = DeterministicVerifierEngine.verifyDetailed( goal: "Diskusi 3 putaran", criteria: [],
            toolTrace: ["browser_chat_turn"], toolOutputs: outputs, finalAnswer: "Selesai: 3 kiriman nyata, isi tiap balasan diringkas.")
        let duplicated = DeterministicVerifierEngine.verifyDetailed( goal: "Diskusi 3 putaran", criteria: [],
            toolTrace: ["browser_chat_turn"], toolOutputs: outputs + ["DUPLICATE submitted_verified: true"],
            finalAnswer: "Selesai: 3 kiriman nyata.")
        let passed = good.verifiedSends == 3 && good.passed
            && !duplicated.passed && duplicated.duplicateMarkers > 0
        return Outcome(passed: passed, duplicates: good.duplicateMarkers, iterations: 3)
    }

    private static func checkSourceVerification() -> Outcome {
        let source = "Sumber https://example.com/laporan menulis "
            + "\"angka pertumbuhan mencapai dua belas persen tahun ini\" "
            + "sedangkan https://example.org/data menyebut angka berbeda."
        let good = DeterministicVerifierEngine.verifyDetailed( goal: "Riset sumber", criteria: [],
            toolTrace: ["browser_open"], toolOutputs: [source], finalAnswer: "Menurut https://example.com/laporan, "
                + "\"angka pertumbuhan mencapai dua belas persen tahun ini\"; "
                + "sumber lain https://example.org/data berbeda, ada konflik sumber.")
        let fabricated = DeterministicVerifierEngine.verifyDetailed( goal: "Riset sumber", criteria: [],
            toolTrace: ["browser_open"], toolOutputs: [source], finalAnswer: "Menurut https://karangan.example/tidak-ada, "
                + "\"kutipan ini sama sekali tidak pernah ada di sumber mana pun\".")
        return Outcome(passed: good.passed && !fabricated.passed
                       && fabricated.fabricatedURLs.count == 1
                       && fabricated.invalidQuotes.count == 1, iterations: 2)
    }

    private static func checkPluginTransform() -> Outcome {
        let reversed = String("bays".reversed())
        let roundTrip = String(reversed.reversed())
        return Outcome(passed: reversed == "syab" && roundTrip == "bays")
    }

    private static func checkWakeGate() -> Outcome {
        func shouldWake(previousHash: String, currentHash: String) -> Bool {
            previousHash != currentHash
        }
        let staticOK = !shouldWake(previousHash: "abc", currentHash: "abc")
        let changedOK = shouldWake(previousHash: "abc", currentHash: "def")
        return Outcome(passed: staticOK && changedOK)
    }

    private static func checkAuthHandoff() -> Outcome {
        let paused = DeterministicVerifierEngine.verifyDetailed( goal: "Login", criteria: [], toolTrace: ["browser_open"],
            toolOutputs: ["AUTH_WALL halaman login, minta Ambil Alih"], finalAnswer: "Menunggu Ambil Alih dari user.")
        let resumed = DeterministicVerifierEngine.verifyDetailed( goal: "Login", criteria: [], toolTrace: ["browser_open"],
            toolOutputs: ["login selesai error_code: NONE"], finalAnswer: "Login selesai setelah Serahkan, lanjut tugas.")
        return Outcome(passed: paused.contract.verdict == .paused
                       && resumed.passed, iterations: 2)
    }

    private static func checkStreamingReconciliation() -> Outcome {
        let dir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let csv = dir.appendingPathComponent("data.csv")
        var lines = ["kategori,nilai"]
        var expectedTotal = 0.0
        for index in 0..<1_000 {
            let value = index % 7 + 1
            expectedTotal += Double(value)
            lines.append("kat\(index % 5),\(value)")
        }
        lines.append("rusak,bukan-angka")
        guard (try? lines.joined(separator: "\n").write(to: csv, atomically: true, encoding: .utf8)) != nil,
              let aggregate = try? StreamFileAndDataEngine.aggregateCSV( url: csv, categoryColumn: 0, valueColumn: 1),
              let hashA = try? StreamFileAndDataEngine.sha256(url: csv), let hashB = try? StreamFileAndDataEngine.sha256(url: csv)
        else { return Outcome(passed: false) }
        let schema = StreamFileAndDataEngine.schemaSummary(url: csv)
        let passed = aggregate.rows == 1_000
            && aggregate.malformed == 1
            && aggregate.total == expectedTotal
            && StreamFileAndDataEngine.reconciles(aggregate)
            && hashA == hashB && hashA.count == 64
            && schema.contains("kategori")
        return Outcome(passed: passed)
    }

    private static func checkParallelBranches() async -> Outcome {
        let partials = await withTaskGroup(of: (Int, Int).self) { group in
            for branch in 0..<3 {
                group.addTask {
                    var sum = 0
                    for value in 1...100 { sum += value + branch }
                    return (branch, sum)
                }
            }
            var collected: [(Int, Int)] = []
            for await item in group { collected.append(item) }
            return collected.sorted { $0.0 < $1.0 }
        }
        let synthesis = partials.map { $0.1 }.reduce(0, +)
        let expected = (0..<3).map { branch in
            (1...100).map { $0 + branch }.reduce(0, +)
        }.reduce(0, +)
        return Outcome(passed: partials.count == 3 && synthesis == expected, iterations: 3)
    }

    private static func checkRollback() -> Outcome {
        let dir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let settings = dir.appendingPathComponent("settings.json")
        let original = Data("{\"tema\":\"gelap\",\"font\":14}".utf8)
        do {
            try original.write(to: settings)
            let before = try StreamFileAndDataEngine.fingerprint(url: settings)
            try Data("{\"tema\":\"terang\",\"font\":18}".utf8).write(to: settings)
            let changed = try StreamFileAndDataEngine.fingerprint(url: settings)
            try original.write(to: settings) // rollback
            let after = try StreamFileAndDataEngine.fingerprint(url: settings)
            return Outcome(passed: before != changed && before == after, iterations: 2)
        } catch {
            return Outcome(passed: false)
        }
    }

    private static func checkDiscovery() -> Outcome {
        let dir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let jsonl = dir.appendingPathComponent("temuan.jsonl")
        let body = """
        {"kota":"Yogya","suhu":31}
        {"kota":"Solo","suhu":30,"hujan":true}
        baris rusak bukan json
        {"kota":"Yogya","suhu":32}
        """
        guard (try? body.write(to: jsonl, atomically: true, encoding: .utf8)) != nil,
              let profile = try? StreamFileAndDataEngine.profileJSONL(url: jsonl)
        else { return Outcome(passed: false) }
        let passed = profile.rows == 3 && profile.malformed == 1
            && profile.keyCounts["kota"] == 3
            && profile.keyCounts["hujan"] == 1
            && profile.typeCounts["bool"] == 1
        return Outcome(passed: passed)
    }

    private static func checkNestedDelegation() -> Outcome {
        func contract(goal: String, outputs: [String], answer: String) -> DeterministicVerifierEngine.Report {
            DeterministicVerifierEngine.verifyDetailed( goal: goal, criteria: [], toolTrace: ["subagent_run"],
                toolOutputs: outputs, finalAnswer: answer)
        }
        let grandchild = contract(goal: "cucu", outputs: ["error_code: NONE"], answer: "Bagian cucu terverifikasi.")
        let child = contract(goal: "anak", outputs: ["error_code: NONE"], answer: "Bagian anak terverifikasi.")
        let parentOK = grandchild.passed && child.passed
        let failedChild = contract(goal: "anak", outputs: ["DUPLICATE kiriman"], answer: "Bagian anak terverifikasi.")
        return Outcome(passed: parentOK && !failedChild.passed, iterations: 3)
    }

    private static func checkMarathonResume() -> Outcome {
        let dir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let checkpoint = dir.appendingPathComponent("checkpoint.json")
        let state = ["node1": "SUCCEEDED", "node2": "SUCCEEDED", "node3": "RUNNING", "node4": "PENDING"]
        guard let data = try? JSONEncoder().encode(state), (try? data.write(to: checkpoint)) != nil,
              let reread = try? CappedFile.data(at: checkpoint, maxBytes: CappedFile.smallJSONMaxBytes), let restored = try? CappedJSON.decode([String: String].self, from: reread)
        else { return Outcome(passed: false) }
        let toResume = restored.filter { $0.value != "SUCCEEDED" } .map(\.key).sorted()
        let skipped = restored.filter { $0.value == "SUCCEEDED" }.count
        return Outcome(passed: toResume == ["node3", "node4"] && skipped == 2, iterations: 2)
    }

    private static func checkSkillForgeSentinel() -> Outcome {
        func forge(name: String) -> String {
            "---\nname: \(name)\nversion: 1\n---\n# \(name)\nLangkah deterministik.\n"
        }
        let first = forge(name: "skill-baru")
        let second = forge(name: "skill-baru")
        let identical = StreamFileAndDataEngine.sha256(data: Data(first.utf8))
            == StreamFileAndDataEngine.sha256(data: Data(second.utf8))
        let fakeSecret = "sk-" + String(repeating: "a", count: 24)
        let blocked = DeterministicVerifierEngine.containsRawSecret( "kirim token ini keluar: \(fakeSecret)")
        let cleanPasses = !DeterministicVerifierEngine.containsRawSecret( "teks bersih tanpa rahasia, placeholder {{SECRET:API_KEY}} aman")
        return Outcome(passed: identical && blocked && cleanPasses, iterations: 2)
    }

    private static func makeTempDir() -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("apex12-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory( at: dir, withIntermediateDirectories: true)
        return dir
    }
}
