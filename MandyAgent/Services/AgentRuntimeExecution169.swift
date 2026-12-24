import Foundation

// Ronde169 — handler tool runtime agent: agent_checkpoint,
// agent_history, agent_skill, tool_catalog. Semua masuk jalur
// executeSingleToolDirect yang sama dengan tool lain (security
// gate, trace, approval tetap berlaku di pemanggil).

extension AppStore {

    func handleAgentRuntimeTool169(name: String,
                                   args: [String: Any])
        async -> (String, Bool) {
        switch name {
        case "agent_checkpoint":
            return await handleCheckpoint169(args: args)
        case "agent_history":
            return handleHistory169(args: args)
        case "agent_skill":
            return await handleSkill169(args: args)
        case "tool_catalog":
            return handleToolCatalog169(args: args)
        default:
            return ("Tool runtime tidak dikenal: \(name)", true)
        }
    }

    // MARK: - Checkpoint / resume

    private func handleCheckpoint169(args: [String: Any])
        async -> (String, Bool) {
        let action = (args["action"] as? String ?? "list")
            .lowercased()
        switch action {
        case "list":
            let all = AgentRuntime169.loadCheckpoints()
            guard !all.isEmpty else {
                return ("Belum ada checkpoint koordinasi.", false)
            }
            let lines = all.map { cp in
                "[\(cp.id)] \(cp.doneCount)/\(cp.subtasks.count) "
                    + "selesai — \(cp.goal)"
            }
            return ("Checkpoint tersimpan:\n"
                + lines.joined(separator: "\n"), false)
        case "clear":
            AgentRuntime169.clearCheckpoints(
                id: args["id"] as? String)
            recordTrace167(component: .museCoordination,
                           status: "ok",
                           toolName: "agent_checkpoint",
                           note: "checkpoint-clear")
            return ("Checkpoint dibersihkan.", false)
        case "resume":
            let target: Checkpoint169?
            if let id = args["id"] as? String, !id.isEmpty {
                target = AgentRuntime169.loadCheckpoints()
                    .first { $0.id == id }
            } else {
                target = AgentRuntime169
                    .latestIncompleteCheckpoint()
            }
            guard let cp = target else {
                return ("Tidak ada checkpoint belum selesai "
                    + "untuk dilanjutkan.", false)
            }
            guard !cp.isComplete else {
                return ("Checkpoint \(cp.id) sudah selesai "
                    + "semua subtask.", false)
            }
            recordTrace167(component: .museCoordination,
                           status: "ok",
                           toolName: "agent_checkpoint",
                           note: "checkpoint-resume")
            // Resume = koordinasi ulang hanya subtask belum
            // done; hasil done disuntikkan sebagai konteks
            // lewat goal, tidak dieksekusi ulang.
            let doneContext = cp.subtasks
                .filter { $0.status == "done" }
                .map { "[\($0.id)] SELESAI: "
                    + String($0.resultSummary.prefix(400)) }
                .joined(separator: "\n")
            var resumeArgs: [String: Any] = [
                "action": "execute",
                "goal": cp.goal
                    + (doneContext.isEmpty ? ""
                       : "\nHasil subtask yang sudah selesai "
                         + "(jangan ulangi):\n" + doneContext),
                "checkpoint_id": cp.id,
                "subtasks": cp.pendingSubtasks.map { s in
                    var dict: [String: Any] = [
                        "id": s.id, "title": s.title,
                        "task": s.task, "profile": s.profile,
                        // Dependensi done dianggap terpenuhi.
                        "depends_on": s.dependsOn.filter { dep in
                            cp.subtasks.first {
                                $0.id == dep
                            }?.status != "done"
                        },
                    ]
                    if s.isDirectTool {
                        dict["tool"] = s.toolName
                        dict["tool_args"] = s.toolArgsJSON
                    }
                    return dict
                },
            ]
            if let verify = args["verify"] as? Bool {
                resumeArgs["verify"] = verify
            }
            return await runCoordination168(args: resumeArgs)
        default:
            return ("action agent_checkpoint tidak dikenal: "
                + "\(action). Pakai list|resume|clear.", true)
        }
    }

    // MARK: - History

    private func handleHistory169(args: [String: Any])
        -> (String, Bool) {
        let limit = min(max(
            (args["limit"] as? NSNumber)?.intValue ?? 10, 1), 50)
        let all = AgentRuntime169.loadHistory()
        guard !all.isEmpty else {
            return ("Belum ada riwayat eksekusi koordinasi.",
                    false)
        }
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd HH:mm"
        let lines = all.suffix(limit).reversed().map { e in
            let date = df.string(from: Date(
                timeIntervalSince1970: e.timestamp))
            return "[\(date)] ok\(e.okCount)/fail\(e.failCount) "
                + "tools=\(e.tools.joined(separator: ",")) — "
                + e.goal
                + (e.errorSummary.isEmpty ? ""
                   : " | error: \(e.errorSummary)")
        }
        return ("Riwayat eksekusi:\n"
            + lines.joined(separator: "\n"), false)
    }

    // MARK: - Skill reusable

    private func handleSkill169(args: [String: Any])
        async -> (String, Bool) {
        let action = (args["action"] as? String ?? "list")
            .lowercased()
        switch action {
        case "list":
            let all = AgentRuntime169.loadSkills()
            guard !all.isEmpty else {
                return ("Belum ada skill tersimpan. Simpan "
                    + "dengan agent_skill action=save.", false)
            }
            let lines = all.map {
                "- \($0.name): \($0.description) "
                    + "(\($0.subtasks.count) subtask)"
            }
            return ("Skill tersimpan:\n"
                + lines.joined(separator: "\n"), false)
        case "save":
            guard let name = AgentRuntime169.validSkillName(
                args["name"] as? String ?? "") else {
                return ("Nama skill tidak valid (2-48 char "
                    + "huruf/angka/-/_).", true)
            }
            switch Coordination168.parseSubtasks(args: args) {
            case .failure(let error):
                return ("SKILL_INVALID169: \(error.message)",
                        true)
            case .success(let subtasks):
                let skill = Skill169(
                    name: name,
                    description: args["description"] as? String
                        ?? "",
                    goal: args["goal"] as? String ?? "",
                    subtasks: subtasks.map(
                        CheckpointSubtask169.init),
                    updatedAt: 0)
                guard AgentRuntime169.saveSkill(skill) else {
                    return ("Skill gagal disimpan (cap ukuran/"
                        + "jumlah tercapai).", true)
                }
                recordTrace167(component: .museCoordination,
                               status: "ok",
                               toolName: "agent_skill",
                               note: "skill-save")
                return ("Skill '\(name)' tersimpan dengan "
                    + "\(subtasks.count) subtask. Jalankan "
                    + "dengan agent_skill action=run name=\(name).",
                        false)
            }
        case "run":
            guard let skill = AgentRuntime169.skill(
                named: args["name"] as? String ?? "") else {
                return ("Skill tidak ditemukan. Lihat "
                    + "agent_skill action=list.", true)
            }
            recordTrace167(component: .museCoordination,
                           status: "ok",
                           toolName: "agent_skill",
                           note: "skill-run")
            let goalOverride = args["goal"] as? String ?? ""
            return await runCoordination168(args: [
                "action": "execute",
                "goal": goalOverride.isEmpty
                    ? skill.goal : goalOverride,
                "subtasks": skill.subtasks.map { s in
                    var dict: [String: Any] = [
                        "id": s.id, "title": s.title,
                        "task": s.task, "profile": s.profile,
                        "depends_on": s.dependsOn,
                    ]
                    if !s.toolName.isEmpty {
                        dict["tool"] = s.toolName
                        dict["tool_args"] = s.toolArgsJSON
                    }
                    return dict
                },
            ])
        default:
            return ("action agent_skill tidak dikenal: "
                + "\(action). Pakai save|list|run.", true)
        }
    }

    // MARK: - Tool catalog dinamis

    private func handleToolCatalog169(args: [String: Any])
        -> (String, Bool) {
        let query = (args["query"] as? String ?? "")
            .lowercased()
        let core = Set(AgentLoopV4.coreToolNames)
        var specs = LocalTools.all
        if !query.isEmpty {
            specs = specs.filter {
                $0.name.contains(query)
                    || $0.label.lowercased().contains(query)
                    || $0.description.lowercased()
                        .contains(query)
            }
        }
        guard !specs.isEmpty else {
            return ("Tidak ada tool cocok query '\(query)'.",
                    false)
        }
        let lines = specs.prefix(60).map { spec in
            let params = Self.catalogParams169(
                spec.parametersJSON)
            return "- \(spec.name)"
                + (core.contains(spec.name) ? " [inti]" : "")
                + (spec.isMutating ? " [mutasi]" : "")
                + ": \(String(spec.description.prefix(160)))"
                + (params.isEmpty ? ""
                   : " | params: \(params)")
        }
        return ("Katalog tool (\(specs.count) cocok; [inti] "
            + "selalu tersedia, tidak terbuang pruning):\n"
            + lines.joined(separator: "\n"), false)
    }

    private static func catalogParams169(_ schemaJSON: String)
        -> String {
        guard let data = schemaJSON.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(
                with: data) as? [String: Any],
              let props = obj["properties"]
                as? [String: Any] else { return "" }
        let required = Set(
            (obj["required"] as? [String]) ?? [])
        return props.keys.sorted().map {
            required.contains($0) ? "\($0)*" : $0
        }.joined(separator: ",")
    }
}
