import Foundation

// Kontrol diri aplikasi: agent mengcustom & mengoperasikan bays.Ai sendiri.
// API key/secret tidak pernah dibaca/ditulis di sini.
extension AppStore {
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
            let lines = [
                "bays.Ai v3 — analisis diri",
                "Model: mode=\(s.modelMode) profil=\(s.activeProfile.name)/\(s.activeProfile.model) persona=\(persona.name)",
                "Tema: accent=\(s.theme.accentHex) bg=\(s.theme.backgroundHex) font=\(s.theme.fontFamily) \(Int(s.theme.fontSize))pt customColors=\(s.theme.useCustomColors)",
                "NavBar: preset=\(s.navBar.preset) size=\(s.navBar.sizePreset) height=\(Int(s.navBar.height)) labels=\(s.navBar.showLabels) active=\(s.navBar.activeColorHex)",
                "Agent: tools=\(s.toolsEnabled) maxIterasi=\(s.maxToolIterations) confirmMutating=\(s.confirmMutatingTools) disabledTools=\(s.disabledTools.joined(separator: ","))",
                "Privasi default: \(s.defaultPrivacyLevel.rawValue); chat aktif: \(activeChat.privacyLevel.rawValue)",
                "Skills: \(s.skills.count) (aktif \(s.activeSkillIDs.count)); JS tools: \(s.customJSTools.count); konektor: \(s.connectors.count); PC: \(s.pcProfiles.count)",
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
            if let cand = s.freeModels.first(where: { $0.displayName.lowercased().contains(v) || $0.modelID.lowercased().contains(v) }) {
                s.modelMode = "free"; s.pinnedFreeModelID = cand.id
                return commit("Model gratis dipin: \(cand.displayName).")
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
