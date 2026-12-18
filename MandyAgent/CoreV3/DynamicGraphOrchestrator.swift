import Foundation

// Orkestrator graf dinamis: tanpa caps kaku. Node/depth/iterasi boleh
// mengembang selama bukti maju (ΔE > 0). Cabang 0 progres 3 siklus dibekukan.

struct V3Node: Identifiable, Codable, Equatable {
    var id: String
    var title: String
    var profile: String
    var task: String
    var dependsOn: [String] = []
    var browser: Bool = false
    var status: String = "PENDING"   // PENDING/RUNNING/SUCCEEDED/FAILED/FROZEN/BLOCKED_AUTH
    var deltaE: Double = 0
    var zeroCycles: Int = 0
    var artifactSummary: String = ""
    var goalHash: String { "\(profile)|\(task.lowercased().prefix(120))" }
}

@MainActor
final class DynamicGraphOrchestrator {
    private(set) var nodes: [V3Node] = []
    let runID = UUID().uuidString

    /// Validasi: dependensi dikenal, tanpa siklus. Tidak ada batas jumlah/depth.
    func load(_ newNodes: [V3Node]) -> String? {
        let ids = Set(newNodes.map(\.id))
        for n in newNodes {
            if !Set(n.dependsOn).isSubset(of: ids) { return "Dependensi tak dikenal: \(n.id)" }
            if n.dependsOn.contains(n.id) { return "Siklus: \(n.id)" }
        }
        // Deteksi siklus DFS.
        var state: [String: Int] = [:]
        func visit(_ id: String) -> Bool {
            if state[id] == 1 { return false }
            if state[id] == 2 { return true }
            state[id] = 1
            for d in newNodes.first(where: { $0.id == id })?.dependsOn ?? [] {
                if !visit(d) { return false }
            }
            state[id] = 2
            return true
        }
        for n in newNodes where !visit(n.id) { return "Siklus graf pada \(n.id)" }
        nodes = newNodes
        return nil
    }

    /// Spawn anak hanya bila scope menyempit nyata (goalHash beda dari leluhur)
    /// dan ada kriteria penerimaan terukur.
    func spawnChild(parentID: String, child: V3Node, acceptance: String) -> String? {
        guard !acceptance.trimmingCharacters(in: .whitespaces).isEmpty else {
            return "Kriteria penerimaan wajib"
        }
        var ancestors: [V3Node] = []
        var cursor = nodes.first { $0.id == parentID }
        while let c = cursor {
            ancestors.append(c)
            cursor = c.dependsOn.first.flatMap { dep in nodes.first { $0.id == dep } }
        }
        if ancestors.contains(where: { $0.goalHash == child.goalHash }) {
            return "Scope tidak menyempit: goal sama dengan leluhur"
        }
        guard PhysicalAndSecurityGovernor.shared.canSpawn else {
            return "Governor fisik: zona merah/termal, spawn ditunda"
        }
        nodes.append(child)
        return nil
    }

    /// Gelombang siap: paralel mengikuti governor; browser serial sendirian
    /// kecuali zona hijau (maks 2 WebView).
    func readyWave() -> [V3Node] {
        let done = Set(nodes.filter { $0.status == "SUCCEEDED" }.map(\.id))
        let ready = nodes.filter {
            $0.status == "PENDING" && Set($0.dependsOn).isSubset(of: done)
        }
        let gov = PhysicalAndSecurityGovernor.shared
        let browsers = ready.filter(\.browser)
        if !browsers.isEmpty && ready.count == browsers.count {
            return Array(browsers.prefix(gov.maxWebViews))
        }
        if let b = browsers.first, gov.zone == .red { return [b] }
        return Array(ready.prefix(gov.maxParallelWorkers))
    }

    /// Catat hasil node. ΔE = bukti baru (artefak/fakta terverifikasi/kriteria lulus).
    /// 0 progres 3 siklus berturut -> FROZEN, wajib re-plan, bukan loop mati.
    func record(nodeID: String, succeeded: Bool, deltaE: Double, summary: String) {
        guard let i = nodes.firstIndex(where: { $0.id == nodeID }) else { return }
        nodes[i].deltaE += deltaE
        nodes[i].artifactSummary = String(summary.prefix(600))
        if succeeded {
            nodes[i].status = "SUCCEEDED"
            nodes[i].zeroCycles = 0
        } else if deltaE > 0 {
            nodes[i].status = "PENDING"   // maju walau belum selesai: lanjut
            nodes[i].zeroCycles = 0
        } else {
            nodes[i].zeroCycles += 1
            nodes[i].status = nodes[i].zeroCycles >= 3 ? "FROZEN" : "PENDING"
        }
        let n = nodes[i]
        Task { await SQLiteStoreEngine.shared.recordNode(
            id: n.id, runID: runID, title: n.title, profile: n.profile,
            status: n.status, deltaE: n.deltaE, artifact: n.artifactSummary) }
    }

    var isComplete: Bool {
        !nodes.isEmpty && nodes.allSatisfy { ["SUCCEEDED", "FAILED", "FROZEN"].contains($0.status) }
    }
    var progressLine: String {
        let ok = nodes.filter { $0.status == "SUCCEEDED" }.count
        return "graf \(ok)/\(nodes.count) node sukses, ΔE total \(nodes.map(\.deltaE).reduce(0, +))"
    }
}
