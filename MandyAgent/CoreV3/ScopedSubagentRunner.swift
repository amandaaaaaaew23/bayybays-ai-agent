import Foundation

// Sub-agen ter-scope: SOUL mengikat 3 kunci keras — allowlist tool,
// filter konteks, skema output JSON. Komunikasi via artefak, bukan riwayat chat.

struct V3SubagentResult: Codable {
    var profile: String
    var status: String          // SUCCEEDED/FAILED/BLOCKED_AUTH
    var toolsUsed: [String]
    var evidence: String
    var summary: String         // <= 600 karakter untuk induk
}

enum ScopedSubagentRunner {
    /// Profil bawaan dari SpecialistProfile, allowlist dipangkas 4-6 tool.
    static func scopedTools(profileID: String, available: [String]) -> [String] {
        let profile = SpecialistProfile.resolve(profileID)
        let allowed = profile.allowedTools.filter { available.contains($0) }
        return Array(allowed.prefix(6))
    }

    static func contextFilter(profileID: String, artifacts: [String]) -> String {
        // Hanya artefak dependensi langsung, diringkas; tanpa riwayat chat penuh.
        let joined = artifacts.map { String($0.prefix(600)) }.joined(separator: "\n---\n")
        return "Konteks ter-scope (\(profileID)):\n\(joined)"
    }

    static func parseResult(_ raw: String, profileID: String,
                            toolsUsed: [String]) -> V3SubagentResult {
        if let data = raw.data(using: .utf8),
           let decoded = try? JSONDecoder().decode(V3SubagentResult.self, from: data) {
            return decoded
        }
        let blocked = raw.contains("AUTH_WALL") || raw.contains("Ambil Alih")
        return V3SubagentResult(
            profile: profileID,
            status: blocked ? "BLOCKED_AUTH" : (raw.isEmpty ? "FAILED" : "SUCCEEDED"),
            toolsUsed: toolsUsed,
            evidence: String(raw.prefix(1200)),
            summary: String(raw.prefix(600)))
    }

    /// Jalankan satu node. Eksekutor model/tool disuntik AppStore (satu pintu),
    /// runner hanya menegakkan scope + skema + artefak.
    @MainActor
    static func run(node: V3Node, dependencyArtifacts: [String],
                    executor: (SpecialistProfile, String, [String]) async -> (String, [String])
    ) async -> V3SubagentResult {
        let profile = SpecialistProfile.resolve(node.profile)
        let tools = Array(profile.allowedTools.prefix(6))
        let prompt = """
        \(profile.soul)
        Tugas: \(node.task)
        \(contextFilter(profileID: node.profile, artifacts: dependencyArtifacts))
        Output akhir WAJIB JSON: {"profile":"\(node.profile)","status":"SUCCEEDED|FAILED|BLOCKED_AUTH","toolsUsed":[],"evidence":"bukti nyata","summary":"ringkas"}
        """
        let (raw, trace) = await executor(profile, prompt, tools)
        let result = parseResult(raw, profileID: node.profile, toolsUsed: trace)
        await SQLiteStoreEngine.shared.remember(
            title: "node \(node.id) \(node.title)",
            body: result.summary, tags: node.profile)
        return result
    }
}
