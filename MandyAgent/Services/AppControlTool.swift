import Foundation

// Kontrol diri aplikasi: agent mengcustom & mengoperasikan bays.Ai sendiri.
// API key/secret tidak pernah dibaca/ditulis di sini.
extension AppStore {
    /// Identitas model terpisah tegas: mode, model aktif sesuai mode,
    /// model gratis terakhir dipakai router, dan profil custom tersimpan.
    /// Profil custom TIDAK aktif bila mode free (dan sebaliknya).
    var modelIdentityLines: [String] {
        let mode = settings.modelMode
        let customStored = "\(settings.activeProfile.name)/\(settings.activeProfile.model)"
        let lastFree = freeRouter.lastUsedFreeModelDescription
        if mode == "free" {
            return [
                "Mode model: free (Gratis Otomatis)",
                "Model aktif: \(activeModelPillTitle)",
                "Model gratis terakhir dipakai router: \(lastFree)",
                "Profil custom tersimpan (TIDAK aktif, mode sedang free): \(customStored)",
            ]
        }
        return [
            "Mode model: custom (Use Model API)",
            "Model aktif: \(customStored)",
            "Model gratis terakhir dipakai router (tidak aktif, mode sedang custom): \(lastFree)",
            "Profil custom tersimpan: \(customStored) (sedang aktif)",
        ]
    }

    /// Versi objek JSON untuk Remote Test ping/state (kunci `model` lama dipertahankan).
    func modelIdentityObject() -> [String: Any] {
        let mode = settings.modelMode
        let customStored = "\(settings.activeProfile.name)/\(settings.activeProfile.model)"
        var obj: [String: Any] = [
            "model": activeModelPillTitle,
            "modelMode": mode,
            "activeModel": activeModelPillTitle,
            "lastUsedFreeModel": freeRouter.lastUsedFreeModelDescription,
            "lastUsedFreeModelID": freeRouter.lastUsedFreeModelID,
            "customProfileStored": customStored,
            "customProfileActive": mode != "free",
        ]
        if let at = freeRouter.lastUsedFreeModelAt {
            obj["lastUsedFreeModelAt"] = ISO8601DateFormatter().string(from: at)
        }
        return obj
    }

    func handleAppControl(args: [String: Any]) -> (String, Bool) {
        let action = (args["action"] as? String ?? "").lowercased()
        let value = (args["value"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let name = (args["name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let hex = (args["hex"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        var s = settings
        func commit(_ msg: String) -> (String, Bool) {
            settings = s
            logActivity("app_control \(action): \(msg)")
            showToast(msg, icon: "slider.horizontal.3")
            return (msg, false)
        }
        switch action {
        case "get_state", "self_analyze":
            let persona = s.activePersona
            let connectorStatus = s.connectors.isEmpty
                ? "(tidak ada)"
                : s.connectors.map { "\($0.name): \($0.configurationStatusLabel)" }.joined(separator: "; ")
            var lines = [
                "bays.Ai v3 — analisis diri",
            ]
            lines += modelIdentityLines
            lines += [
                "Persona: \(persona.name)",
                "Tema: accent=\(s.theme.accentHex) bg=\(s.theme.backgroundHex) font=\(s.theme.fontFamily) \(Int(s.theme.fontSize))pt customColors=\(s.theme.useCustomColors)",
                "NavBar: preset=\(s.navBar.preset) size=\(s.navBar.sizePreset) height=\(Int(s.navBar.height)) labels=\(s.navBar.showLabels) active=\(s.navBar.activeColorHex)",
                "Agent: tools=\(s.toolsEnabled) maxIterasi=\(s.maxToolIterations) confirmMutating=\(s.confirmMutatingTools) disabledTools=\(s.disabledTools.joined(separator: ","))",
                "Privasi default: \(s.defaultPrivacyLevel.rawValue); chat aktif: \(activeChat.privacyLevel.rawValue)",
                "Skills: \(s.skills.count) (aktif \(s.activeSkillIDs.count)); JS tools: \(s.customJSTools.count); PC: \(s.pcProfiles.count); job lokal: \(s.automations.count)",
                "Konektor (\(s.connectors.count)): \(connectorStatus). Yang berstatus belum diatur bukan rusak dan tidak boleh dipanggil.",
                "Chat: \(chats.count) tersimpan; aktivitas tercatat: \(activityItems.count); generating=\(isGenerating)",
                "Browser: tab=\(browser.tabs.count) aktif=\(browser.activeTab.title) \(browser.activeTab.urlString)"
            ]
            return (lines.joined(separator: "\n"), false)
        case "set_theme":
            let preset = ((args["preset"] as? String) ?? value).lowercased()
            if preset.contains("amoled") || preset.contains("hitam") {
                s.theme.useCustomColors = true; s.theme.backgroundHex = "#000000"
                s.theme.surfaceHex = "#0A0A0C"; s.theme.userBubbleHex = "#1C1C22"; s.theme.accentHex = "#FFFFFF"
                s.appearance = "dark"
            } else if preset.contains("terang") || preset.contains("light") || preset.contains("paper") {
                s.theme.useCustomColors = true; s.theme.backgroundHex = "#F7F5F0"
                s.theme.surfaceHex = "#FFFFFF"; s.theme.textHex = "#171717"; s.theme.accentHex = "#111111"
                s.appearance = "light"
            } else if preset.contains("ocean") || preset.contains("biru") {
                s.theme.useCustomColors = true; s.theme.backgroundHex = "#07131F"
                s.theme.surfaceHex = "#0E2233"; s.theme.accentHex = "#38BDF8"; s.appearance = "dark"
            } else if preset.contains("neon") || preset.contains("cyber") {
                s.theme.useCustomColors = true; s.theme.backgroundHex = "#05060A"
                s.theme.surfaceHex = "#101322"; s.theme.accentHex = "#22D3EE"; s.appearance = "dark"
            } else if preset.contains("gelap") || preset.contains("dark") {
                s.appearance = "dark"
            } else if !hex.isEmpty {
                s.theme.useCustomColors = true; s.theme.accentHex = hex.hasPrefix("#") ? hex : "#\(hex)"
            } else if !value.isEmpty {
                s.theme.useCustomColors = true; s.theme.accentHex = value.hasPrefix("#") ? value : "#\(value)"
            } else {
                return ("Sebut preset (amoled/terang/ocean/neon/gelap) atau hex aksen.", true)
            }
            if let fs = (args["number"] as? NSNumber)?.doubleValue, fs >= 12, fs <= 24 {
                s.theme.fontSize = fs
            }
            return commit("Tema diterapkan: \(preset.isEmpty ? s.theme.accentHex : preset), aksen \(s.theme.accentHex), bg \(s.theme.backgroundHex).")
        case "set_navbar":
            let v = value.lowercased()
            if v.contains("kecil") || v == "small" { s.navBar.sizePreset = "small"; s.navBar.height = 46 }
            else if v.contains("sedang") || v == "medium" { s.navBar.sizePreset = "medium"; s.navBar.height = 54 }
            else if v.contains("besar") || v == "large" { s.navBar.sizePreset = "large"; s.navBar.height = 62 }
            if let h = (args["number"] as? NSNumber)?.doubleValue { s.navBar.height = min(max(h, 40), 72) }
            if let labels = args["enabled"] as? Bool { s.navBar.showLabels = labels }
            if !hex.isEmpty { s.navBar.activeColorHex = hex.hasPrefix("#") ? hex : "#\(hex)" }
            if let preset = args["preset"] as? String, !preset.isEmpty { s.navBar.preset = preset }
            return commit("Nav bar diatur: size=\(s.navBar.sizePreset) height=\(Int(s.navBar.height)) labels=\(s.navBar.showLabels) aktif=\(s.navBar.activeColorHex).")
        case "set_model":
            let v = (value.isEmpty ? name : value).lowercased()
            if v.contains("gratis") || v == "free" {
                s.modelMode = "free"
                return commit("Model aktif: Gratis (Otomatis).")
            }
            if v.contains("custom") || v.contains("api") {
                s.modelMode = "custom"
                return commit("Model aktif: Use Model API (\(s.activeProfile.name)/\(s.activeProfile.model)).")
            }
            if let prof = s.profiles.first(where: { $0.name.lowercased().contains(v) || $0.model.lowercased().contains(v) }) {
                s.activeProfileID = prof.id; s.modelMode = "custom"
                return commit("Model aktif: \(prof.name)/\(prof.model).")
            }
            if let cand = s.freeModels.first(where: { $0.providerName.lowercased().contains(v) || $0.model.lowercased().contains(v) }) {
                s.modelMode = "free"; s.pinnedFreeModelID = cand.id
                return commit("Model gratis dipin: \(cand.providerName).")
            }
            return ("Model '\(v)' tidak ditemukan. Pilihan: gratis, custom, \(s.profiles.map(\.name).joined(separator: ", ")).", true)
        case "set_persona":
            let target = name.isEmpty ? value : name
            if let idx = s.personas.firstIndex(where: { $0.name.lowercased() == target.lowercased() }) {
                s.activePersonaID = s.personas[idx].id
                if let instr = args["instruction"] as? String, !instr.isEmpty {
                    s.personas[idx].systemPrompt = instr
                }
                return commit("Persona aktif: \(s.personas[idx].name).")
            }
            let instr = (args["instruction"] as? String) ?? ""
            guard !target.isEmpty, !instr.isEmpty else {
                return ("Persona tidak ditemukan. Untuk buat baru isi name + instruction.", true)
            }
            let p = Persona(name: target, emoji: (args["emoji"] as? String) ?? "✨", systemPrompt: instr)
            s.personas.append(p); s.activePersonaID = p.id
            return commit("Persona baru dibuat & diaktifkan: \(target).")
        case "set_system_prompt":
            let instr = (args["instruction"] as? String) ?? value
            guard !instr.isEmpty else { return ("instruction kosong.", true) }
            if let idx = s.personas.firstIndex(where: { $0.id == s.activePersonaID }) {
                s.personas[idx].systemPrompt = instr
                return commit("System prompt persona \(s.personas[idx].name) diperbarui (\(instr.count) karakter).")
            }
            return ("Persona aktif tidak ditemukan.", true)
        case "set_privacy":
            let v = value.lowercased()
            let level: PrivacyLevel = v.contains("secret") ? .secret
                : (v.contains("personal") ? .personal : .publicMode)
            s.defaultPrivacyLevel = level
            settings = s
            setCurrentChatPrivacy(level)
            logActivity("app_control set_privacy: \(level.rawValue)")
            return ("Privacy gate chat ini + default: \(level.rawValue).", false)
        case "set_agent_limits":
            if let n = (args["number"] as? NSNumber)?.intValue {
                s.maxToolIterations = min(max(n, 1), 100)
            }
            if let en = args["enabled"] as? Bool { s.toolsEnabled = en }
            return commit("Batas agent: maxIterasi=\(s.maxToolIterations) tools=\(s.toolsEnabled).")
        case "toggle_tool":
            let tool = name.isEmpty ? value : name
            guard !tool.isEmpty else { return ("name tool kosong.", true) }
            let enable = (args["enabled"] as? Bool) ?? !s.disabledTools.contains(tool)
            if enable { s.disabledTools.removeAll { $0 == tool } }
            else if !s.disabledTools.contains(tool) { s.disabledTools.append(tool) }
            return commit("Tool \(tool) \(enable ? "diaktifkan" : "dimatikan").")
        case "create_skill", "edit_skill":
            let skillName = name.isEmpty ? value : name
            let instr = (args["instruction"] as? String) ?? ""
            guard !skillName.isEmpty, !instr.isEmpty else {
                return ("Isi name + instruction skill.", true)
            }
            if let idx = s.skills.firstIndex(where: { $0.name.lowercased() == skillName.lowercased() }) {
                s.skills[idx].instruction = instr
                if let d = args["description"] as? String { s.skills[idx].summary = d }
                if !s.activeSkillIDs.contains(s.skills[idx].id) { s.activeSkillIDs.append(s.skills[idx].id) }
                return commit("Skill diperbarui & diaktifkan: \(skillName).")
            }
            let skill = AgentSkill(name: skillName, emoji: (args["emoji"] as? String) ?? "🧩",
                                   summary: (args["description"] as? String) ?? "",
                                   instruction: instr)
            s.skills.append(skill); s.activeSkillIDs.append(skill.id)
            return commit("Skill baru dibuat & diaktifkan: \(skillName).")
        case "create_js_tool", "edit_js_tool":
            let toolName = (name.isEmpty ? value : name)
                .lowercased().replacingOccurrences(of: " ", with: "_")
            let code = (args["code"] as? String) ?? ""
            guard !toolName.isEmpty, !code.isEmpty else {
                return ("Isi name + code JavaScript.", true)
            }
            if let idx = s.customJSTools.firstIndex(where: { $0.name == toolName }) {
                s.customJSTools[idx].code = code; s.customJSTools[idx].enabled = true
                return commit("JS tool diperbarui: \(toolName).")
            }
            s.customJSTools.append(CustomJSTool(
                name: toolName, label: toolName,
                description: (args["description"] as? String) ?? "Tool JS buatan agent",
                parameters: [], code: code, enabled: true))
            return commit("JS tool baru dibuat & aktif: \(toolName).")
        case "open_page":
            let page = (value.isEmpty ? name : value).lowercased()
            settings = s
            switch page {
            case _ where page.contains("terminal"): selectedTab = .terminal
            case _ where page.contains("pc") || page.contains("vm"): selectedTab = .pc
            case _ where page.contains("atur") || page.contains("pengaturan") || page.contains("setting"): selectedTab = .settings
            case _ where page.contains("browser"): showBrowserSheet = true
            case _ where page.contains("aktivitas") || page.contains("activity"): showActivitySheet = true
            case _ where page.contains("memori") || page.contains("memory"): showMemorySheet = true
            case _ where page.contains("model"): showModelSelectorSheet = true
            case _ where page.contains("suara") || page.contains("voice") || page.contains("telepon"): showVoiceCallSheet = true
            case _ where page.contains("jobs") || page.contains("jadwal"): showJobsSheet = true
            case _ where page.contains("market"): showMarketplaceSheet = true
            case _ where page.contains("evaluasi"): showEvaluationSheet = true
            default: selectedTab = .chat
            }
            logActivity("app_control open_page: \(page)")
            return ("Halaman dibuka: \(page).", false)
        default:
            return ("action app_control tidak dikenal: \(action). Pakai get_state/set_theme/set_navbar/set_model/set_persona/set_system_prompt/set_privacy/set_agent_limits/toggle_tool/create_skill/create_js_tool/open_page/self_analyze.", true)
        }
    }

    /// Tool job lokal aplikasi: mengelola AutomationRule yang sama dengan
    /// halaman Jobs, dieksekusi AutomationService (scheduler foreground:
    /// interval/daily dicek tiap 30 dtk saat app aktif, onLaunch saat dibuka).
    func handleJobTool(name: String, args: [String: Any]) -> (String, Bool) {
        func str(_ key: String) -> String {
            (args[key] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        func describe(_ rule: AutomationRule) -> String {
            let trigger: String
            switch rule.triggerKind {
            case "interval": trigger = "tiap \(rule.intervalMinutes) menit"
            case "daily": trigger = String(format: "harian %02d:%02d", rule.dailyHour, rule.dailyMinute)
            case "onLaunch": trigger = "saat app dibuka"
            default: trigger = "manual"
            }
            var line = "- [\(rule.id.uuidString)] \(rule.name) | \(rule.enabled ? "aktif" : "nonaktif") | \(trigger) | aksi \(rule.actionKind)"
            if rule.actionKind == "toolCall" { line += " (\(rule.toolName))" }
            if !rule.payload.isEmpty { line += " | payload: \(String(rule.payload.prefix(80)))" }
            if let last = rule.lastRunAt {
                let f = DateFormatter()
                f.locale = Locale(identifier: "id_ID")
                f.dateFormat = "d MMM yyyy HH:mm"
                line += " | terakhir jalan \(f.string(from: last))"
                if let summary = rule.lastResultSummary, !summary.isEmpty {
                    line += ": \(String(summary.prefix(80)))"
                }
            }
            return line
        }

        switch name {
        case "job_list":
            guard !settings.automations.isEmpty else {
                return ("Belum ada job lokal aplikasi. Buat dengan job_create (jalan saat app aktif/dibuka; cron 24/7 layar mati lewat PC Daemon).", false)
            }
            let lines = settings.automations.map(describe).joined(separator: "\n")
            return ("Job lokal aplikasi (\(settings.automations.count)):\n\(lines)", false)

        case "job_create":
            let jobName = str("name")
            guard !jobName.isEmpty else { return ("name job wajib diisi.", true) }
            let triggerKind = str("trigger_kind").isEmpty ? "interval" : str("trigger_kind")
            guard ["interval", "daily", "onLaunch", "manual"].contains(triggerKind) else {
                return ("trigger_kind tidak dikenal: \(triggerKind). Pakai interval|daily|onLaunch|manual.", true)
            }
            let actionKind = str("action_kind").isEmpty ? "agentPrompt" : str("action_kind")
            guard ["agentPrompt", "shellCommand", "jsCode", "toolCall"].contains(actionKind) else {
                return ("action_kind tidak dikenal: \(actionKind). Pakai agentPrompt|shellCommand|jsCode|toolCall.", true)
            }
            let payload = str("payload")
            if actionKind != "toolCall" && payload.isEmpty {
                return ("payload wajib diisi untuk action_kind \(actionKind) (prompt/perintah shell/kode JS).", true)
            }
            let toolName = str("tool_name").isEmpty ? "get_datetime" : str("tool_name")
            if actionKind == "toolCall" && LocalTools.spec(toolName, settings: settings) == nil {
                return ("tool_name tidak dikenal: \(toolName).", true)
            }
            let interval = min(max(Int((args["interval_minutes"] as? NSNumber)?.doubleValue ?? 60), 1), 10_080)
            let dailyHour = min(max(Int((args["daily_hour"] as? NSNumber)?.doubleValue ?? 8), 0), 23)
            let dailyMinute = min(max(Int((args["daily_minute"] as? NSNumber)?.doubleValue ?? 0), 0), 59)
            let rule = AutomationRule(
                name: jobName,
                enabled: (args["enabled"] as? Bool) ?? true,
                triggerKind: triggerKind,
                intervalMinutes: interval,
                dailyHour: dailyHour,
                dailyMinute: dailyMinute,
                actionKind: actionKind,
                toolName: toolName,
                payload: payload,
                notifyOnFinish: (args["notify_on_finish"] as? Bool) ?? true
            )
            settings.automations.append(rule) // didSet settings: tersimpan + dibaca AutomationService
            automation.startForegroundScheduler()
            logActivity("job_create: \(jobName) (\(triggerKind)/\(actionKind))")
            showToast("Job dibuat: \(jobName)", icon: "clock.badge.checkmark")
            return ("Job lokal dibuat:\n\(describe(rule))\nCatatan: job lokal jalan saat app aktif/dibuka (interval dicek scheduler AutomationService), bukan saat layar mati lama — untuk 24/7 pakai Cron PC Daemon.", false)

        case "job_delete":
            let idText = str("id")
            let nameText = str("name")
            guard !idText.isEmpty || !nameText.isEmpty else {
                return ("Isi id (dari job_list) atau name persis job yang dihapus.", true)
            }
            let matches: [AutomationRule]
            if !idText.isEmpty {
                matches = settings.automations.filter { $0.id.uuidString.lowercased() == idText.lowercased() }
            } else {
                matches = settings.automations.filter { $0.name.localizedCaseInsensitiveCompare(nameText) == .orderedSame }
            }
            guard let target = matches.first else {
                return ("Job tidak ditemukan (id=\(idText) name=\(nameText)). Cek job_list dulu.", true)
            }
            guard matches.count == 1 else {
                let ids = matches.map { "[\($0.id.uuidString)] \($0.name)" }.joined(separator: "\n")
                return ("Ada \(matches.count) job bernama sama, hapus pakai id persis:\n\(ids)", true)
            }
            settings.automations.removeAll { $0.id == target.id }
            logActivity("job_delete: \(target.name)")
            showToast("Job dihapus: \(target.name)", icon: "trash")
            return ("Job lokal dihapus: [\(target.id.uuidString)] \(target.name). Sisa \(settings.automations.count) job.", false)

        default:
            return ("Tool job tidak dikenal: \(name). Pakai job_create/job_list/job_delete.", true)
        }
    }

    func handleAgentPlan(args: [String: Any]) -> (String, Bool) {
        let action = (args["action"] as? String ?? "").lowercased()
        guard var run = activeAgentRun else {
            return ("Tidak ada run agent aktif.", true)
        }
        switch action {
        case "plan":
            let todos = (args["todos"] as? [String]) ?? []
            guard !todos.isEmpty else { return ("todos kosong.", true) }
            run.todos = todos.enumerated().map { i, t in
                AgentTodoItem(id: "t\(i + 1)", title: t,
                              status: i == 0 ? .inProgress : .pending)
            }
        case "update":
            let tid = (args["todo_id"] as? String) ?? ""
            let statusRaw = (args["status"] as? String) ?? "done"
            let status = AgentTodoStatus(rawValue: statusRaw) ?? .done
            guard let idx = run.todos.firstIndex(where: { $0.id == tid }) else {
                return ("todo_id \(tid) tidak ditemukan.", true)
            }
            run.todos[idx].status = status
            if let note = args["note"] as? String { run.todos[idx].note = note }
            run.todos[idx].updatedAt = Date()
            if status == .done,
               let next = run.todos.firstIndex(where: { $0.status == .pending }) {
                run.todos[next].status = .inProgress
            }
        case "handoff":
            run.isWaitingUserTakeover = true
            run.takeoverReason = (args["reason"] as? String) ?? "Butuh Ambil Alih user"
            if let idx = run.todos.firstIndex(where: { $0.status == .inProgress || $0.status == .pending }) {
                run.todos[idx].status = .blocked
                run.todos[idx].note = run.takeoverReason
            }
        default:
            return ("action agent_plan tidak dikenal: \(action).", true)
        }
        run.updatedAt = Date()
        activeAgentRun = run
        recordAgentPlanActivity(run)
        let summary = run.todos.map { "[\($0.id)] \($0.status.label): \($0.title)" }
            .joined(separator: "\n")
        return ("Rencana agent:\n\(summary)", false)
    }

    func recordAgentPlanActivity(_ run: AgentRunState) {
        let detail = run.todos.map { "[\($0.id)] \($0.status.label) — \($0.title)\($0.evidence.isEmpty ? "" : " (bukti: \($0.evidence))")" }
            .joined(separator: "\n")
        let done = run.todos.filter { $0.status == .done }.count
        let item = AgentActivityItem(
            id: "plan-\(run.runID.uuidString)",
            kind: .reasoning,
            title: "Rencana Agent",
            summary: "\(done)/\(run.todos.count) langkah selesai — \(String(run.goal.prefix(60)))",
            detailText: detail,
            timestamp: run.startedAt,
            status: run.isCompleted ? "done" : (run.isWaitingUserTakeover ? "denied" : "running"),
            chatID: run.chatID,
            chatTitle: chat(for: run.chatID)?.title ?? "",
            modelName: ""
        )
        upsertActivityItem(item, persistNow: true)
    }
}
