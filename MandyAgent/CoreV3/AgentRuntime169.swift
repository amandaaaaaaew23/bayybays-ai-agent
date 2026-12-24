import Foundation

// Ronde169 — fondasi autonomous agent runtime (adapter native):
// checkpoint/resume koordinasi, execution history + pelajaran
// kegagalan, skill/workflow reusable, katalog tool dinamis.
// Semua persisten di workspace agent-runtime/, tersanitasi
// (redactForLog + cap), tanpa secret/PII mentah.

struct CheckpointSubtask169: Codable, Equatable {
    var id: String
    var title: String
    var task: String
    var profile: String
    var dependsOn: [String]
    var toolName: String
    var toolArgsJSON: String
    var status: String        // pending | done | failed
    var resultSummary: String
    var durationMs: Int

    init(_ s: Subtask168) {
        id = s.id; title = s.title; task = s.task
        profile = s.profile; dependsOn = s.dependsOn
        toolName = s.toolName; toolArgsJSON = s.toolArgsJSON
        status = "pending"; resultSummary = ""; durationMs = 0
    }

    var asSubtask: Subtask168 {
        Subtask168(id: id, title: title, task: task,
                   profile: profile, dependsOn: dependsOn,
                   toolName: toolName, toolArgsJSON: toolArgsJSON)
    }
}

struct Checkpoint169: Codable, Equatable {
    var id: String
    var goal: String
    var createdAt: Double
    var updatedAt: Double
    var subtasks: [CheckpointSubtask169]

    var doneCount: Int { subtasks.filter { $0.status == "done" }.count }
    var isComplete: Bool {
        !subtasks.isEmpty && doneCount == subtasks.count
    }
    /// Subtask yang perlu dijalankan saat resume: belum done.
    /// Dependensi yang sudah done dianggap terpenuhi.
    var pendingSubtasks: [Subtask168] {
        subtasks.filter { $0.status != "done" }.map(\.asSubtask)
    }
}

struct HistoryEntry169: Codable, Equatable {
    var timestamp: Double
    var goal: String
    var tools: [String]
    var okCount: Int
    var failCount: Int
    var errorSummary: String
}

struct Skill169: Codable, Equatable {
    var name: String
    var description: String
    var goal: String
    var subtasks: [CheckpointSubtask169]
    var updatedAt: Double
}

enum AgentRuntime169 {
    static let maxCheckpoints = 10
    static let maxHistory = 50
    static let maxSkills = 30
    static let maxSkillBytes = 32 * 1024

    static func sanitize(_ text: String, cap: Int) -> String {
        String(PhysicalAndSecurityGovernor.redactForLog(text)
            .prefix(cap))
    }

    // MARK: - IO persisten workspace

    private static func fileURL(_ name: String) -> URL? {
        try? WorkspaceFS.resolveSafeURL("agent-runtime/\(name)")
    }

    private static func load<T: Decodable>(_ type: T.Type,
                                           _ name: String) -> T? {
        guard let url = fileURL(name),
              let data = try? Data(contentsOf: url),
              data.count <= 512 * 1024 else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    private static func save<T: Encodable>(_ value: T,
                                           _ name: String) {
        guard let url = fileURL(name),
              let data = try? JSONEncoder().encode(value),
              data.count <= 512 * 1024 else { return }
        let generation = PersistenceStore.currentRestoreGeneration
        try? WorkspaceFS.mutate(generation: generation) {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
        }
    }

    // MARK: - Checkpoint

    static func loadCheckpoints() -> [Checkpoint169] {
        load([Checkpoint169].self, "checkpoints.json") ?? []
    }

    @discardableResult
    static func saveCheckpoint(_ checkpoint: Checkpoint169)
        -> Checkpoint169 {
        var cp = checkpoint
        cp.goal = sanitize(cp.goal, cap: 300)
        cp.updatedAt = Date().timeIntervalSince1970
        for i in cp.subtasks.indices {
            cp.subtasks[i].resultSummary = sanitize(
                cp.subtasks[i].resultSummary, cap: 800)
            cp.subtasks[i].task = sanitize(
                cp.subtasks[i].task, cap: 2000)
        }
        var all = loadCheckpoints()
        if let idx = all.firstIndex(where: { $0.id == cp.id }) {
            all[idx] = cp
        } else {
            all.append(cp)
        }
        all.sort { $0.updatedAt > $1.updatedAt }
        save(Array(all.prefix(maxCheckpoints)), "checkpoints.json")
        return cp
    }

    static func latestIncompleteCheckpoint() -> Checkpoint169? {
        loadCheckpoints().first { !$0.isComplete }
    }

    static func clearCheckpoints(id: String?) {
        if let id, !id.isEmpty {
            save(loadCheckpoints().filter { $0.id != id },
                 "checkpoints.json")
        } else {
            save([Checkpoint169](), "checkpoints.json")
        }
    }

    // MARK: - Execution history + learning

    static func loadHistory() -> [HistoryEntry169] {
        load([HistoryEntry169].self, "history.json") ?? []
    }

    static func recordHistory(goal: String, tools: [String],
                              okCount: Int, failCount: Int,
                              errorSummary: String) {
        let entry = HistoryEntry169(
            timestamp: Date().timeIntervalSince1970,
            goal: sanitize(goal, cap: 200),
            tools: Array(Set(tools)).sorted().prefix(12)
                .map { String($0.prefix(48)) },
            okCount: okCount, failCount: failCount,
            errorSummary: sanitize(errorSummary, cap: 300))
        var all = loadHistory()
        all.append(entry)
        save(Array(all.suffix(maxHistory)), "history.json")
    }

    /// Pelajaran kegagalan berulang untuk directive run
    /// berikutnya: maks 3 baris, budget kecil, tanpa secret.
    static func lessonsBlock(maxChars: Int = 600) -> String {
        let failures = loadHistory().filter { $0.failCount > 0 }
        guard !failures.isEmpty else { return "" }
        var counts: [String: Int] = [:]
        for f in failures where !f.errorSummary.isEmpty {
            counts[String(f.errorSummary.prefix(80)),
                   default: 0] += 1
        }
        let top = counts.sorted { $0.value > $1.value }.prefix(3)
        guard !top.isEmpty else { return "" }
        var lines = ["Pelajaran eksekusi sebelumnya "
            + "(hindari mengulang kegagalan yang sama):"]
        for (error, count) in top {
            lines.append("- \(count)x gagal: \(error)")
        }
        return String(lines.joined(separator: "\n")
            .prefix(maxChars))
    }

    // MARK: - Skill / workflow reusable

    static func loadSkills() -> [Skill169] {
        load([Skill169].self, "skills.json") ?? []
    }

    static func validSkillName(_ raw: String) -> String? {
        let name = raw.lowercased()
            .trimmingCharacters(in: .whitespaces)
        guard name.count >= 2, name.count <= 48,
              name.allSatisfy({
                  $0.isLetter || $0.isNumber
                      || $0 == "-" || $0 == "_"
              }) else { return nil }
        return name
    }

    static func saveSkill(_ skill: Skill169) -> Bool {
        guard validSkillName(skill.name) != nil,
              !skill.subtasks.isEmpty,
              skill.subtasks.count <= Coordination168.maxSubtasks
        else { return false }
        var s = skill
        s.goal = sanitize(s.goal, cap: 300)
        s.description = sanitize(s.description, cap: 300)
        s.updatedAt = Date().timeIntervalSince1970
        guard let data = try? JSONEncoder().encode(s),
              data.count <= maxSkillBytes else { return false }
        var all = loadSkills()
        if let idx = all.firstIndex(where: { $0.name == s.name }) {
            all[idx] = s
        } else {
            guard all.count < maxSkills else { return false }
            all.append(s)
        }
        save(all, "skills.json")
        return true
    }

    static func skill(named raw: String) -> Skill169? {
        guard let name = validSkillName(raw) else { return nil }
        return loadSkills().first { $0.name == name }
    }
}
