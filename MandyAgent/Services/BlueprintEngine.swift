import Foundation
import SwiftUI

// Blueprint Gemini Carbon Fase 0-2: Swift deterministik, LLM hanya taktis.

enum WorkVerdict: String, Codable { case succeeded = "SUCCEEDED", failed = "FAILED", paused = "PAUSED", running = "RUNNING" }

struct EvidenceItem: Identifiable, Codable, Equatable {
    var id = UUID(); var label: String; var detail: String; var passed: Bool
}

struct WorkContract: Identifiable, Codable, Equatable {
    var id = UUID(); var goal: String; var criteria: [String] = []
    var evidence: [EvidenceItem] = []; var verdict: WorkVerdict = .running
    var updatedAt = Date()
}

/// Hanya verifier ini boleh menyatakan SUCCEEDED. LLM tidak bisa.
enum DeterministicVerifier {
    static func verify(goal: String, criteria: [String], toolTrace: [String],
                       toolOutputs: [String], finalAnswer: String) -> WorkContract {
        var ev: [EvidenceItem] = []
        let answer = finalAnswer.trimmingCharacters(in: .whitespacesAndNewlines)
        ev.append(.init(label: "Jawaban akhir ada", detail: "\(answer.count) karakter", passed: !answer.isEmpty))
        let joined = toolOutputs.joined(separator: "\n")
        let hasError = joined.contains("error_code:") && !joined.contains("error_code: NONE")
        ev.append(.init(label: "Tanpa error tool terbuka", detail: hasError ? "error_code ditemukan" : "bersih", passed: !hasError))
        let dump = ["untrusted_page_content", "FIND_RESULTS", "ACTION_RESULT"].contains { answer.contains($0) }
        ev.append(.init(label: "Laporan bersih", detail: dump ? "dump tool terdeteksi" : "tanpa dump", passed: !dump))
        for c in criteria {
            let key = c.lowercased().split(separator: " ").filter { $0.count > 3 }.first.map(String.init) ?? c.lowercased()
            let ok = joined.lowercased().contains(key) || answer.lowercased().contains(key)
            ev.append(.init(label: "Kriteria: \(c)", detail: ok ? "bukti ditemukan" : "bukti tidak ditemukan", passed: ok))
        }
        let paused = joined.contains("AUTH_WALL") || joined.contains("Ambil Alih")
        let verdict: WorkVerdict = paused ? .paused : (ev.allSatisfy(\.passed) ? .succeeded : .failed)
        return WorkContract(goal: goal, criteria: criteria, evidence: ev, verdict: verdict)
    }
}

struct WorkContractCard: View {
    var contract: WorkContract
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: contract.verdict == .succeeded ? "checkmark.seal.fill" : contract.verdict == .paused ? "pause.circle.fill" : "xmark.seal.fill")
                Text("Kontrak Kerja · \(contract.verdict.rawValue)").font(.headline)
                Spacer()
            }
            Text(contract.goal).font(.subheadline).lineLimit(2)
            ForEach(contract.evidence) { e in
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: e.passed ? "checkmark.circle.fill" : "xmark.circle.fill")
                        .foregroundStyle(e.passed ? .green : .red)
                    VStack(alignment: .leading) {
                        Text(e.label).font(.caption.bold())
                        Text(e.detail).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .padding(12)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
    }
}

// MARK: Benchmark core6
struct BenchmarkCase: Identifiable, Codable {
    var id: String; var name: String; var prompt: String; var expect: String
    static let core6: [BenchmarkCase] = [
        .init(id: "calc", name: "Hitung", prompt: "Hitung 123x456 pakai tool", expect: "56088"),
        .init(id: "file", name: "File", prompt: "Tulis tes.txt halo bays lalu baca", expect: "halo bays"),
        .init(id: "plugin", name: "Plugin", prompt: "Buat plugin pembalik lalu jalankan pada bays", expect: "syab"),
        .init(id: "browser", name: "Browser", prompt: "Buka Hacker News, 3 topik teratas", expect: "Hacker News"),
        .init(id: "discuss", name: "Diskusi", prompt: "Diskusi Gemini 2 putaran", expect: "2 kiriman nyata"),
        .init(id: "memory", name: "Memori", prompt: "Simpan lalu baca warna favorit biru", expect: "biru"),
    ]
}
struct BenchmarkScore: Codable {
    var caseID: String; var passed: Bool; var ms: Int; var at = Date()
    /// "core6" | "loopback" | "agent": skor loopback tidak boleh dibaca
    /// sebagai kelulusan agent live. Decode toleran untuk data lama.
    var source: String = "core6"
    init(caseID: String, passed: Bool, ms: Int, at: Date = Date(), source: String = "core6") {
        self.caseID = caseID; self.passed = passed; self.ms = ms
        self.at = at; self.source = source
    }
    private enum CodingKeys: String, CodingKey { case caseID, passed, ms, at, source }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        caseID = try c.decode(String.self, forKey: .caseID)
        passed = try c.decode(Bool.self, forKey: .passed)
        ms = try c.decode(Int.self, forKey: .ms)
        at = try c.decodeIfPresent(Date.self, forKey: .at) ?? Date()
        source = try c.decodeIfPresent(String.self, forKey: .source) ?? "core6"
    }
}
enum BenchmarkStore {
    private static var url: URL { PersistenceStore.root.appendingPathComponent("benchmark_core6.json") }
    private static let lock = NSLock() // RONDE39_RMW_LOCK
    static func load() -> [BenchmarkScore] {
        guard let d = try? CappedFile.data(at: url, maxBytes: CappedFile.smallJSONMaxBytes) else { return [] }
        // RONDE40_JSON_DEPTH: file state sendiri = persistenceMaxDepth.
        return (try? CappedJSON.decode([BenchmarkScore].self, from: d,
                                       maxDepth: JSONDepthGuard.persistenceMaxDepth)) ?? []
    }
    /// RONDE39_CAP_TULIS_BACA: whitelist caseID core6+Apex12, source
    /// dicap, RMW terserialisasi, encode ke cap baca 8MB, Bool jujur.
    @discardableResult
    static func record(_ s: BenchmarkScore,
                       generation: Int = PersistenceStore.currentRestoreGeneration) -> Bool {
        let validIDs = Set(BenchmarkCase.core6.map(\.id))
            .union(ApexCase.all.map(\.id))
        guard validIDs.contains(s.caseID) else { return false }
        // RONDE141_APEX_RESTORE_GATE: choke point Apex+core6.
        // saveDataReporting hanya menolak fence; fase artefak
        // dan generasi basi sesudah swap tetap tertulis ke
        // benchmark_core6.json hasil restore tanpa gate ini.
        guard !ApexBenchmarkSuite.restoreCrossed141(generation)
        else { return false }
        lock.lock(); defer { lock.unlock() }
        // RONDE141_APEX_RESTORE_GATE: cek ulang di dalam lock
        // sebelum RMW (restore bisa mulai sesudah gate masuk).
        guard !ApexBenchmarkSuite.restoreCrossed141(generation)
        else { return false }
        var capped = s
        capped.source = PersistenceStore.capUTF8(capped.source, maxBytes: 64)
        capped.ms = min(max(capped.ms, 0), 3_600_000)
        // RONDE111_APEX_SUMMARY_SOURCE: kombinasi case/source sah
        // saja (core6 hanya core6; Apex hanya agent|loopback).
        // Source bebas tidak boleh menciptakan kategori skor baru.
        let coreIDs111 = Set(BenchmarkCase.core6.map(\.id))
        let apexIDs111 = Set(ApexCase.all.map(\.id))
        let comboOK111 = (coreIDs111.contains(capped.caseID)
                && capped.source == "core6")
            || (apexIDs111.contains(capped.caseID)
                && (capped.source == "agent" || capped.source == "loopback"))
        guard comboOK111 else { return false }
        // RONDE111: ganti hanya entri (caseID, source) yang sama;
        // run loopback tidak menghapus bukti agent dan sebaliknya.
        var all = load().filter {
            validIDs.contains($0.caseID)
                && !($0.caseID == capped.caseID && $0.source == capped.source)
        }
        all.append(capped)
        guard let d = PersistenceStore.encodeCappedArray(
            all, label: "benchmark_core6",
            maxBytes: CappedFile.smallJSONMaxBytes) else { return false }
        return PersistenceStore.saveDataReporting(
            d, to: url, maxBytes: CappedFile.smallJSONMaxBytes) // RONDE37_DIRECT_WRITERS_FENCE
    }
    /// RONDE111_APEX_SUMMARY_SOURCE: entri terakhir per kasus untuk
    /// satu source persis. Duplikat file lama/tamper tidak
    /// menggelembungkan hitungan melewati denominator.
    static func latestByCase111(_ entries: [BenchmarkScore],
                                source: String) -> [String: BenchmarkScore] {
        var latest: [String: BenchmarkScore] = [:]
        for entry in entries.filter({ $0.source == source })
            .sorted(by: { $0.at < $1.at }) {
            latest[entry.caseID] = entry
        }
        return latest
    }
    static var summary: String {
        // Hanya kasus core6 source core6: entri Apex12 (A01-A12) di
        // store yang sama tidak boleh menggelembungkan skor core6.
        let coreIDs = Set(BenchmarkCase.core6.map(\.id))
        let latest = latestByCase111(load(), source: "core6")
            .filter { coreIDs.contains($0.key) }
        if latest.isEmpty { return "core6 belum" }
        return "core6 \(latest.values.filter(\.passed).count)/6 lulus"
    }
}
struct BenchmarkScoreboardView: View {
    var body: some View {
        List(BenchmarkCase.core6) { c in
            // RONDE111: hasil core6 terakhir per kasus, bukan entri
            // pertama di file (duplikat lama bisa basi).
            let score = BenchmarkStore.latestByCase111(
                BenchmarkStore.load(), source: "core6")[c.id]
            HStack {
                VStack(alignment: .leading) { Text(c.name).bold(); Text(c.prompt).font(.caption).foregroundStyle(.secondary) }
                Spacer()
                Text(score == nil ? "belum" : score!.passed ? "PASS \(score!.ms)ms" : "FAIL")
                    .foregroundStyle(score?.passed == true ? .green : .secondary)
            }
        }.navigationTitle("Benchmark core6")
    }
}

// MARK: TaskGraph DAG maks 6 node, depth 1, paralel 2 stateless, browser serial
struct TaskNode: Identifiable, Codable {
    var id: String; var title: String; var profile: String; var task: String
    var dependsOn: [String] = []; var browser: Bool = false
    var acceptance: String = ""
}
enum TaskGraphEngine {
    static func validate(_ nodes: [TaskNode]) -> String? {
        if nodes.count > 6 { return "Maks 6 node" }
        let ids = Set(nodes.map(\.id))
        for n in nodes {
            if !Set(n.dependsOn).isSubset(of: ids) { return "Dependensi tidak dikenal: \(n.id)" }
            if n.dependsOn.contains(n.id) { return "Siklus: \(n.id)" }
            // depth 1: dependensi tidak boleh punya dependensi lagi
            for d in n.dependsOn where !(nodes.first { $0.id == d }?.dependsOn.isEmpty ?? true) {
                return "Depth >1 pada \(n.id)"
            }
        }
        return nil
    }
    /// Gelombang eksekusi: node siap, maks 2 paralel stateless, browser selalu serial sendirian.
    static func waves(_ nodes: [TaskNode]) -> [[TaskNode]] {
        var done = Set<String>(); var remaining = nodes; var out: [[TaskNode]] = []
        while !remaining.isEmpty {
            let ready = remaining.filter { Set($0.dependsOn).isSubset(of: done) }
            if ready.isEmpty { break }
            var wave: [TaskNode] = []
            if let b = ready.first(where: \.browser) { wave = [b] }
            else { wave = Array(ready.prefix(2)) }
            out.append(wave); done.formUnion(wave.map(\.id))
            remaining.removeAll { wave.map(\.id).contains($0.id) }
        }
        return out
    }
}

// MARK: ToolRouter pruning + duplicate failed block
enum ToolRouterService {
    static func prune(_ specs: [ToolSpec], focus: String, cap: Int = 18) -> [ToolSpec] {
        guard specs.count > cap else { return specs }
        let f = focus.lowercased()
        let scored = specs.map { s -> (ToolSpec, Int) in
            var score = 0
            if f.contains(s.name) { score += 10 }
            for w in s.name.split(separator: "_") where f.contains(w) { score += 3 }
            // Ronde164: yang diprivilegikan adalah tool inti stabil,
            // bukan benchmark/task-graph. Sebelumnya pertanyaan berita
            // kehilangan web_search dan selalu ditawari benchmark.
            if AgentLoopV4.coreToolNames.contains(s.name) { score += 5 }
            if AgentLoopV4.nonPrivilegedToolNames.contains(s.name),
               !f.contains(s.name) { score -= 10 }
            return (s, score)
        }.sorted { $0.1 > $1.1 }
        return Array(scored.prefix(cap).map(\.0))
    }
}
final class FailedCallBlocker {
    private var failed = Set<String>()
    func key(_ name: String, _ args: String) -> String { name + "|" + args }
    func shouldBlock(_ name: String, _ args: String) -> Bool { failed.contains(key(name, args)) }
    func recordFailure(_ name: String, _ args: String) { failed.insert(key(name, args)) }
    func reset() { failed.removeAll() }
}
