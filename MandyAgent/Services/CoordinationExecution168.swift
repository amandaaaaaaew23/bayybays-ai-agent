import Foundation

// Ronde168 — Muse Coordination yang BENAR dieksekusi runtime.
// agent_plan action=execute: subtask terstruktur dijalankan
// per gelombang dependensi; paralel hanya tool read-only;
// subagent spesialis sekuensial; hasil digabung jujur termasuk
// kegagalan parsial; trace muse-coordination/ok tercatat dari
// eksekusi aktual, bukan narasi model.

extension AppStore {

    struct SubtaskResult168 {
        var subtask: Subtask168
        var output: String
        var isError: Bool
        var durationMs: Int
    }

    func runCoordination168(args: [String: Any]) async -> (String, Bool) {
        let subtasks: [Subtask168]
        switch Coordination168.parseSubtasks(args: args) {
        case .success(let parsed): subtasks = parsed
        case .failure(let error):
            return ("COORDINATION_INVALID168: \(error.message)", true)
        }
        guard let waves = Coordination168.waves(subtasks) else {
            return ("COORDINATION_INVALID168: siklus dependensi.", true)
        }
        let goal = (args["goal"] as? String) ?? ""
        // Ronde169: checkpoint persisten sebelum eksekusi;
        // resume memakai id yang sama agar tidak dobel.
        let checkpointID = (args["checkpoint_id"] as? String)
            .flatMap { $0.isEmpty ? nil : $0 }
            ?? "cp-\(Int(Date().timeIntervalSince1970))"
        var checkpoint = Checkpoint169(
            id: checkpointID, goal: goal,
            createdAt: Date().timeIntervalSince1970,
            updatedAt: Date().timeIntervalSince1970,
            subtasks: subtasks.map(CheckpointSubtask169.init))
        // Pertahankan status done dari checkpoint lama (resume).
        if let old = AgentRuntime169.loadCheckpoints()
            .first(where: { $0.id == checkpointID }) {
            for i in checkpoint.subtasks.indices {
                if let prev = old.subtasks.first(where: {
                    $0.id == checkpoint.subtasks[i].id }),
                   prev.status == "done" {
                    checkpoint.subtasks[i] = prev
                }
            }
            checkpoint.createdAt = old.createdAt
        }
        checkpoint = AgentRuntime169.saveCheckpoint(checkpoint)
        recordTrace167(component: .museCoordination,
                       status: "ok", toolName: "agent_plan",
                       note: "checkpoint-save")
        recordTrace167(component: .museCoordination, status: "ok",
                       toolName: "agent_plan",
                       note: "decompose-\(subtasks.count)-subtasks")
        logActivity("Koordinasi168: \(subtasks.count) subtask, "
            + "\(waves.count) gelombang dependensi")

        // Cerminkan ke todo run aktif agar UI progres nyata.
        if var run = activeAgentRun {
            run.todos = subtasks.map {
                AgentTodoItem(id: $0.id, title: $0.title,
                              status: .pending)
            }
            run.updatedAt = Date()
            activeAgentRun = run
            recordAgentPlanActivity(run)
        }

        var results: [String: SubtaskResult168] = [:]
        for wave in waves {
            if Task.isCancelled { break }
            if Coordination168.waveIsParallelSafe(wave) {
                // Paralel: hanya tool read-only independen.
                let waveResults = await withTaskGroup(
                    of: SubtaskResult168.self
                ) { group in
                    for subtask in wave {
                        group.addTask { [weak self] in
                            guard let self else {
                                return SubtaskResult168(
                                    subtask: subtask,
                                    output: "unavailable",
                                    isError: true, durationMs: 0)
                            }
                            return await self.executeSubtask168(
                                subtask, prior: results)
                        }
                    }
                    var collected: [SubtaskResult168] = []
                    for await r in group { collected.append(r) }
                    return collected
                }
                for r in waveResults { results[r.subtask.id] = r }
            } else {
                for subtask in wave {
                    if Task.isCancelled { break }
                    let r = await executeSubtask168(
                        subtask, prior: results)
                    results[subtask.id] = r
                    // Terminal security menghentikan koordinasi;
                    // hasil parsial tetap dilaporkan jujur.
                    if SecretDetector161.isTerminalBlocked161(
                        output: r.output, isError: r.isError) {
                        recordTrace167(
                            component: .museCoordination,
                            status: "blocked",
                            toolName: "agent_plan",
                            note: "terminal-security")
                        return (r.output, true)
                    }
                }
            }
            updateCoordinationTodos168(results: results)
            for i in checkpoint.subtasks.indices {
                if let r = results[checkpoint.subtasks[i].id] {
                    checkpoint.subtasks[i].status =
                        r.isError ? "failed" : "done"
                    checkpoint.subtasks[i].resultSummary =
                        String(r.output.prefix(800))
                    checkpoint.subtasks[i].durationMs =
                        r.durationMs
                }
            }
            checkpoint = AgentRuntime169
                .saveCheckpoint(checkpoint)
        }

        let ordered = subtasks.compactMap { results[$0.id] }
        let okCount = ordered.filter { !$0.isError }.count
        let failCount = ordered.count - okCount
        recordTrace167(
            component: .museCoordination,
            status: failCount == 0 ? "ok" : "error",
            toolName: "agent_plan",
            note: "subtasks-\(ordered.count)-ok\(okCount)-fail\(failCount)")
        var lines: [String] = []
        lines.append("KOORDINASI168 selesai: \(okCount)/"
            + "\(subtasks.count) subtask sukses"
            + (goal.isEmpty ? "" : " untuk tujuan: \(goal)"))
        for r in ordered {
            lines.append("[\(r.subtask.id)] "
                + "\(r.isError ? "GAGAL" : "SUKSES") "
                + "\(r.subtask.title) (\(r.durationMs)ms):\n"
                + String(r.output.prefix(1500)))
        }
        if ordered.count < subtasks.count {
            lines.append("CATATAN: \(subtasks.count - ordered.count) "
                + "subtask tidak dijalankan (dibatalkan).")
        }
        // Ronde169 cross-agent verification: verifikator
        // spesialis memeriksa hasil terhadap goal; bukan
        // token-overlap, dan tidak menulis ulang jawaban.
        if (args["verify"] as? Bool) == true, okCount > 0 {
            let evidence = ordered.map {
                "[\($0.subtask.id)] "
                    + "\($0.isError ? "GAGAL" : "SUKSES") "
                    + String($0.output.prefix(600))
            }.joined(separator: "\n")
            let verifyTask = "Verifikasi hasil koordinasi "
                + "terhadap tujuan: \(goal)\nKriteria: "
                + "\((args["criteria"] as? String) ?? "tujuan tercapai berdasarkan bukti hasil, bukan klaim.")"
                + "\nHasil subtask:\n\(evidence)\n"
                + "Jawab format: VERDICT: LULUS atau "
                + "PERLU_PERBAIKAN, lalu alasan berbasis "
                + "bukti dan perbaikan spesifik bila perlu."
            let (vOut, vErr) = await withSubtaskTimeout168 {
                await self.runSpecialistSubagent(
                    args: ["profile": "security",
                           "task": verifyTask],
                    chatID: Self.toolExecutionContext?.chatID,
                    privacyLevel: Self.toolExecutionContext?
                        .boundPrivacy)
            }
            recordTrace167(
                component: .museCoordination,
                status: vErr ? "error" : "ok",
                toolName: "agent_plan",
                note: "cross-verify")
            lines.append("[verifikasi] "
                + (vErr ? "GAGAL dijalankan: " : "")
                + String(vOut.prefix(1200)))
        }
        AgentRuntime169.recordHistory(
            goal: goal,
            tools: ordered.map {
                $0.subtask.isDirectTool
                    ? $0.subtask.toolName : "subagent"
            },
            okCount: okCount, failCount: failCount,
            errorSummary: ordered.first {
                $0.isError
            }.map { String($0.output.prefix(200)) } ?? "")
        lines.append("Checkpoint: \(checkpoint.id) "
            + "(agent_checkpoint action=resume untuk "
            + "melanjutkan yang belum selesai).")
        lines.append("Gabungkan hasil di atas jadi jawaban akhir; "
            + "sebut kegagalan parsial apa adanya, jangan klaim "
            + "subtask gagal sebagai sukses.")
        // Error hanya bila semua gagal; parsial = hasil nyata.
        return (lines.joined(separator: "\n---\n"), okCount == 0)
    }

    private func updateCoordinationTodos168(
        results: [String: SubtaskResult168]) {
        guard var run = activeAgentRun else { return }
        for i in run.todos.indices {
            if let r = results[run.todos[i].id] {
                run.todos[i].status = r.isError ? .blocked : .done
                run.todos[i].evidence = String(r.output.prefix(240))
                run.todos[i].updatedAt = Date()
            }
        }
        run.updatedAt = Date()
        activeAgentRun = run
        recordAgentPlanActivity(run)
    }

    private func executeSubtask168(
        _ subtask: Subtask168,
        prior: [String: SubtaskResult168]) async -> SubtaskResult168 {
        let started = Date()
        recordTrace167(component: .museCoordination, status: "ok",
                       toolName: "agent_plan",
                       note: "start-\(subtask.id)")
        let output: String
        let isError: Bool
        if subtask.isDirectTool {
            let (out, err) = await withSubtaskTimeout168 {
                await self.executeSingleToolDirect(
                    name: subtask.toolName,
                    argumentsJSON: subtask.toolArgsJSON)
            }
            output = out; isError = err
        } else {
            var task = subtask.task
            let depContext = subtask.dependsOn.compactMap { dep
                -> String? in
                guard let r = prior[dep] else { return nil }
                return "Hasil subtask \(dep) "
                    + "(\(r.isError ? "GAGAL" : "SUKSES")): "
                    + String(r.output.prefix(800))
            }
            if !depContext.isEmpty {
                task += "\n\nKonteks hasil subtask sebelumnya:\n"
                    + depContext.joined(separator: "\n")
            }
            let (out, err) = await withSubtaskTimeout168 {
                await self.runSpecialistSubagent(
                    args: ["profile": subtask.profile,
                           "task": task],
                    chatID: Self.toolExecutionContext?.chatID,
                    privacyLevel: Self.toolExecutionContext?
                        .boundPrivacy)
            }
            output = out; isError = err
        }
        let ms = Int(Date().timeIntervalSince(started) * 1000)
        recordTrace167(
            component: .museCoordination,
            status: isError ? "error" : "ok",
            toolName: "agent_plan", durationMs: ms,
            note: "done-\(subtask.id)")
        return SubtaskResult168(subtask: subtask, output: output,
                                isError: isError, durationMs: ms)
    }

    /// Timeout subtask: hasil yang lewat batas dilaporkan
    /// gagal timeout; pekerjaan latar yang tidak kooperatif
    /// tidak diklaim selesai.
    private func withSubtaskTimeout168(
        _ work: @escaping () async -> (String, Bool)
    ) async -> (String, Bool) {
        await withTaskGroup(of: (String, Bool)?.self) { group in
            group.addTask { await work() }
            group.addTask {
                try? await Task.sleep(
                    nanoseconds: UInt64(
                        Coordination168.subtaskTimeoutSeconds
                            * 1_000_000_000))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            if let first {
                return first
            }
            return ("SUBTASK_TIMEOUT168: subtask melewati "
                + "\(Int(Coordination168.subtaskTimeoutSeconds)) "
                + "detik dan dilaporkan gagal.", true)
        }
    }
}
