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
            "activeModelUsage": activeModelUsageSummary,
        ]
        if let at = freeRouter.lastUsedFreeModelAt {
            obj["lastUsedFreeModelAt"] = ISO8601DateFormatter().string(from: at)
        }
        return obj
    }

    func handleAppControl(args: [String: Any]) -> (String, Bool) {
        var action = (args["action"] as? String ?? "").lowercased()
        // Alias yang sering dipakai model agar rencana tidak gagal total.
        switch action {
        case "create", "start", "set", "todo", "todos", "add", "init", "begin": action = "plan"
        case "complete", "done", "finish", "mark_done", "progress": action = "update"
        case "takeover", "ask_user", "blocked": action = "handoff"
        default: break
        }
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
        case let act where act.contains("connector"):
            // Ronde 23: agent/sub-agen tidak boleh membuat/mengaktifkan/
            // mengimpor konektor; hanya user lewat UI.
            return ("CONNECTOR_MUTATION_FORBIDDEN_FOR_AGENT: mutasi konektor hanya oleh user di Atur > Konektor.", true)
        case "get_state", "self_analyze":
            let persona = s.activePersona
            let connectorStatus = s.connectors.isEmpty
                ? "(tidak ada)"
                : s.connectors.map { "\($0.name): \($0.configurationStatusLabel)" }.joined(separator: "; ")
            var lines = [
                "bays.Ai v3 — analisis diri",
            ]
            lines += modelIdentityLines
            lines.append(activeModelUsageSummary)
            lines += [
                "Persona: \(persona.name)",
                "Tema: accent=\(s.theme.accentHex) bg=\(s.theme.backgroundHex) font=\(s.theme.fontFamily) \(Int(s.theme.fontSize))pt customColors=\(s.theme.useCustomColors)",
                "NavBar: preset=\(s.navBar.preset) size=\(s.navBar.sizePreset) height=\(Int(s.navBar.height)) labels=\(s.navBar.showLabels) active=\(s.navBar.activeColorHex)",
                "Agent: tools=\(s.toolsEnabled) maxIterasi=\(s.maxToolIterations) confirmMutating=\(s.confirmMutatingTools) disabledTools=\(s.disabledTools.joined(separator: ","))",
                "Privasi default: \(s.defaultPrivacyLevel.rawValue); chat aktif: \(activeChat.privacyLevel.rawValue)",
                "Skills: \(s.skills.count) (aktif \(s.activeSkillIDs.count)); JS tools: \(s.customJSTools.count); PC: \(s.pcProfiles.count); job lokal: \(s.automations.count)",
                "Konektor (\(s.connectors.count)): \(connectorStatus). Yang berstatus belum diatur bukan rusak dan tidak boleh dipanggil.",
                "Chat: \(chats.count) tersimpan; aktivitas tercatat: \(activityItems.count); generating=\(isGenerating)",
                "Browser: tab=\(browser.tabs.count) aktif=\(browser.activeTab.title) \(browser.activeTab.urlString)",
                "Suara: STT engine=\(s.voiceCallConfig.sttMode) TTS engine=\(s.voiceCallConfig.ttsMode) bahasa=\(s.voiceCallConfig.language) ttsBahasa=\(s.ttsLanguage) dikteBahasa=\(s.dictationLanguage) rate=\(s.voiceCallConfig.rate) pitch=\(s.voiceCallConfig.pitch) bargeIn=\(s.voiceCallConfig.bargeInEnabled) autoSpeak=\(s.advanced.autoSpeakReplies) cloudVoice=\(s.voiceCallConfig.cloudTTSVoice)",
                "Avatar: tampilDiHeaderChat=\(s.avatarConfig.showInChatHeader) gaya=\(s.avatarConfig.faceStyle) ukuran=\(Int(s.avatarConfig.size)) warna=\(s.avatarConfig.primaryColorHex)/\(s.avatarConfig.secondaryColorHex)",
                "MCP Server Inbound: enabled=\(s.mcpServer.enabled) listening=\(mcpServer.isListening) status=\(mcpServer.serverStatusText) endpoint=\(mcpServer.primaryEndpointURL(port: s.mcpServer.port)) port=\(s.mcpServer.port) LAN=\(s.mcpServer.allowLANAccess) (LAN opt-in manual user) relay=\(s.mcpServer.relayEnabled) keepAwake=\(s.mcpServer.keepAwake). Token tidak pernah ditampilkan."
            ]
            return (lines.joined(separator: "\n"), false)
        case "set_theme":
            // Ronde 24: agent tidak pernah mengatur path media tema.
            if args["wallpaperFileName"] != nil || args["customAvatarImageFileName"] != nil {
                return ("THEME_MEDIA_PATH_FORBIDDEN: agent tidak boleh mengatur file wallpaper/avatar.", true)
            }
            if !hex.isEmpty, ThemeSecurityPolicy.normalizedHex(hex) == nil {
                return ("THEME_HEX_INVALID: hex aksen tidak valid.", true)
            }
            let preset = ((args["preset"] as? String) ?? value).lowercased()
            if preset.contains("elegan") || preset.contains("mewah") || preset.contains("nyaman") {
                s.theme.useCustomColors = true; s.theme.backgroundHex = "#101014"
                s.theme.surfaceHex = "#1A1A20"; s.theme.userBubbleHex = "#2A2418"
                s.theme.assistantBubbleHex = "#1A1A20"; s.theme.accentHex = "#C9A86A"
                s.theme.textHex = "#F5F0E6"; s.theme.mutedTextHex = "#A8A29E"
                s.theme.fontFamily = "serif"; s.appearance = "dark"
            } else if preset.contains("amoled") || preset.contains("hitam") {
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
            s.theme = ThemeSecurityPolicy.sanitizedTheme(s.theme, mode: .local,
                mediaExists: { PersistenceStore.mediaImageExists(fileName: $0) })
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
            // Ronde 22: matcher deterministik (exact ID/nama, lalu prefix
            // unik >=3 scalar); contains("") lama memilih profil pertama.
            // Konfirmasi wajib main-loop sudah ada (ronde 11); blok keras
            // di sini menutup jalur sub-agen/job/headless yang melewatinya.
            let v = (value.isEmpty ? name : value).lowercased()
            guard (1...128).contains(v.utf8.count) else {
                return ("MODEL_QUERY_INVALID: sebut nama/ID model yang jelas.", true)
            }
            let secretChat = activeChat.privacyLevel == .secret
            func blockedSecret() -> (String, Bool) {
                ("SECRET_CHAT_MODEL_BLOCKED: chat Secret tidak boleh dialihkan agent ke gateway gratis / profil tanpa izin Secret. User bisa mengganti manual di UI.", true)
            }
            if v == "gratis" || v == "free" {
                if secretChat { return blockedSecret() }
                s.modelMode = "free"
                return commit("Model aktif: Gratis (Otomatis).")
            }
            if v == "custom" || v == "api" {
                if secretChat && !s.activeProfile.canHandleSecretChat { return blockedSecret() }
                s.modelMode = "custom"
                return commit("Model aktif: Use Model API (\(s.activeProfile.name)/\(s.activeProfile.model)).")
            }
            let exactProfiles = s.profiles.filter {
                $0.id.uuidString.lowercased() == v || $0.model.lowercased() == v
                    || $0.name.lowercased() == v
            }
            let exactFree = ModelEndpointPolicy.sanitizedFreeCandidates(s.freeModels).filter {
                $0.id.lowercased() == v || $0.model.lowercased() == v
                    || $0.providerName.lowercased() == v
            }
            var prof: ProviderProfile? = exactProfiles.count == 1 ? exactProfiles.first : nil
            var cand: FreeModelCandidate? = exactFree.count == 1 ? exactFree.first : nil
            if exactProfiles.count + exactFree.count > 1 {
                let names = (exactProfiles.map(\.name) + exactFree.map(\.providerName))
                    .prefix(5).joined(separator: ", ")
                return ("MODEL_AMBIGUOUS: '\(v)' cocok ke beberapa model (\(names)). Sebut ID persis.", true)
            }
            if prof == nil && cand == nil {
                guard v.unicodeScalars.count >= 3 else {
                    return ("MODEL_NOT_FOUND: query terlalu pendek untuk prefix unik (min 3 karakter).", true)
                }
                let prefProfiles = s.profiles.filter {
                    $0.name.lowercased().hasPrefix(v) || $0.model.lowercased().hasPrefix(v)
                }
                let prefFree = ModelEndpointPolicy.sanitizedFreeCandidates(s.freeModels).filter {
                    $0.providerName.lowercased().hasPrefix(v) || $0.model.lowercased().hasPrefix(v)
                }
                if prefProfiles.count + prefFree.count > 1 {
                    let names = (prefProfiles.map(\.name) + prefFree.map(\.providerName))
                        .prefix(5).joined(separator: ", ")
                    return ("MODEL_AMBIGUOUS: '\(v)' cocok ke beberapa model (\(names)). Sebut ID persis.", true)
                }
                prof = prefProfiles.first
                cand = prefFree.first
            }
            if let prof {
                if secretChat && !prof.canHandleSecretChat { return blockedSecret() }
                s.activeProfileID = prof.id; s.modelMode = "custom"
                return commit("Model aktif: \(prof.name)/\(prof.model).")
            }
            if let cand {
                if secretChat { return blockedSecret() }
                s.modelMode = "free"; s.pinnedFreeModelID = cand.id
                return commit("Model gratis dipin: \(cand.providerName).")
            }
            return ("MODEL_NOT_FOUND: model '\(v)' tidak ditemukan. Pilihan: gratis, custom, \(s.profiles.map(\.name).joined(separator: ", ")).", true)
        case "set_persona":
            // Ronde 25: cap fail-closed; mutasi persona sudah wajib
            // konfirmasi user (requiresMandatoryConfirmation).
            let target = name.isEmpty ? value : name
            let instr = args["instruction"] as? String
            if let idx = s.personas.firstIndex(where: { $0.name.lowercased() == target.lowercased() }) {
                if let instr, !instr.isEmpty {
                    if let err = PersonaAndCatalogPolicy.validatePersonaMutation(
                        name: s.personas[idx].name, instruction: instr,
                        existingCount: s.personas.count, isNew: false, takenNames: []) {
                        return ("\(err): persona tidak diubah.", true)
                    }
                    s.personas[idx].systemPrompt = PersonaAndCatalogPolicy.cleanPrompt(instr)
                }
                s.activePersonaID = s.personas[idx].id
                return commit("Persona aktif: \(s.personas[idx].name).")
            }
            guard let instr, !target.isEmpty, !instr.isEmpty else {
                return ("PERSONA_NOT_FOUND: persona tidak ditemukan. Untuk buat baru isi name + instruction.", true)
            }
            if let err = PersonaAndCatalogPolicy.validatePersonaMutation(
                name: target, instruction: instr, existingCount: s.personas.count,
                isNew: true,
                takenNames: Set(s.personas.map { $0.name.lowercased() })) {
                return ("\(err): persona baru tidak dibuat.", true)
            }
            let p = Persona(
                name: PersonaAndCatalogPolicy.cleanLine(
                    target, maxBytes: PersonaAndCatalogPolicy.maxPersonaNameBytes),
                emoji: PersonaAndCatalogPolicy.cleanEmoji((args["emoji"] as? String) ?? "✨"),
                systemPrompt: PersonaAndCatalogPolicy.cleanPrompt(instr))
            s.personas.append(p); s.activePersonaID = p.id
            return commit("Persona baru dibuat & diaktifkan: \(p.name).")
        case "set_system_prompt":
            let instr = (args["instruction"] as? String) ?? value
            guard !instr.isEmpty else { return ("instruction kosong.", true) }
            guard instr.utf8.count <= PersonaAndCatalogPolicy.maxPromptBytes else {
                return ("PERSONA_PROMPT_TOO_LARGE: maks \(PersonaAndCatalogPolicy.maxPromptBytes) byte.", true)
            }
            if let idx = s.personas.firstIndex(where: { $0.id == s.activePersonaID }) {
                s.personas[idx].systemPrompt = PersonaAndCatalogPolicy.cleanPrompt(instr)
                return commit("System prompt persona \(s.personas[idx].name) diperbarui (\(instr.count) karakter).")
            }
            return ("Persona aktif tidak ditemukan.", true)
        case "set_privacy":
            // Ronde 22: agent hanya boleh MENAIKKAN privasi chat aktif;
            // penurunan + ubah defaultPrivacyLevel = hak user di UI saja.
            let v = value.lowercased()
            guard (1...16).contains(v.utf8.count),
                  let level = PrivacyLevel(rawValue: v) else {
                return ("PRIVACY_LEVEL_INVALID: pakai public/personal/secret.", true)
            }
            func rank(_ l: PrivacyLevel) -> Int {
                switch l { case .publicMode: return 0; case .personal: return 1; case .secret: return 2 }
            }
            let current = activeChat.privacyLevel
            if rank(level) < rank(current) {
                return ("PRIVACY_DOWNGRADE_FORBIDDEN_FOR_AGENT: agent tidak boleh menurunkan privasi chat \(current.rawValue) ke \(level.rawValue). User bisa mengubah manual di UI.", true)
            }
            if level == .secret && current != .secret
                && (s.modelMode == "free" || !s.activeProfile.canHandleSecretChat) {
                return ("SECRET_PROFILE_REQUIRED: naik ke Secret butuh profil custom berizin Secret yang aktif; chat tidak ditinggalkan di rute gratis.", true)
            }
            setCurrentChatPrivacy(level)
            logActivity("app_control set_privacy: \(level.rawValue) (default tidak diubah agent)")
            return ("Privacy gate chat ini: \(level.rawValue). Default privasi tidak diubah agent.", false)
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
            guard instr.utf8.count <= PersonaAndCatalogPolicy.maxSkillInstructionBytes,
                  skillName.utf8.count <= PersonaAndCatalogPolicy.maxSkillNameBytes else {
                return ("SKILL_TOO_LARGE: nama/instruksi skill melebihi cap.", true)
            }
            if let idx = s.skills.firstIndex(where: { $0.name.lowercased() == skillName.lowercased() }) {
                s.skills[idx].instruction = PersonaAndCatalogPolicy.cap(
                    PersonaAndCatalogPolicy.stripControls(instr, keepNewlines: true),
                    PersonaAndCatalogPolicy.maxSkillInstructionBytes)
                if let d = args["description"] as? String { s.skills[idx].summary = d }
                if !s.activeSkillIDs.contains(s.skills[idx].id) { s.activeSkillIDs.append(s.skills[idx].id) }
                return commit("Skill diperbarui & diaktifkan: \(skillName).")
            }
            guard s.skills.count < PersonaAndCatalogPolicy.maxSkills else {
                return ("SKILL_LIMIT_EXCEEDED: maks \(PersonaAndCatalogPolicy.maxSkills) skill.", true)
            }
            let skill = AgentSkill(name: skillName, emoji: PersonaAndCatalogPolicy.cleanEmoji((args["emoji"] as? String) ?? "🧩", fallback: "🧩"),
                                   summary: (args["description"] as? String) ?? "",
                                   instruction: instr)
            s.skills.append(skill); s.activeSkillIDs.append(skill.id)
            return commit("Skill baru dibuat & diaktifkan: \(skillName).")
        case "create_js_tool", "edit_js_tool":
            let toolName = (name.isEmpty ? value : name)
                .lowercased().replacingOccurrences(of: " ", with: "_")
            let code = JSToolSanitizer.sanitize((args["code"] as? String) ?? "")
            guard !toolName.isEmpty, !code.isEmpty else {
                return ("Isi name + code JavaScript.", true)
            }
            // Ronde 25: nama reserved native/mcp_ + cap fail-closed;
            // pembuatan sudah wajib konfirmasi user.
            if let idx = s.customJSTools.firstIndex(where: { $0.sanitizedName == toolName }) {
                guard code.utf8.count <= PersonaAndCatalogPolicy.maxJSToolCodeBytes else {
                    return ("JSTOOL_CODE_TOO_LARGE: maks \(PersonaAndCatalogPolicy.maxJSToolCodeBytes) byte.", true)
                }
                s.customJSTools[idx].code = code; s.customJSTools[idx].enabled = true
                // RONDE62_GRANTED_PERMISSIONS: kode baru = izin dihitung
                // ulang dari kode; obfuscated tidak mendapat bridge.
                s.customJSTools[idx].grantedPermissions =
                    MarketplacePackage.detectJSPermissions62(code: code)
                return commit("JS tool diperbarui: \(toolName) (export/module dibersihkan otomatis). Sekarang panggil tool `\(toolName)` sendiri untuk mengujinya dan laporkan hasil eksekusinya.")
            }
            if let err = PersonaAndCatalogPolicy.validateNewJSTool(
                name: toolName, code: code, existing: s.customJSTools, isImport: false) {
                return ("\(err): JS tool tidak dibuat.", true)
            }
            s.customJSTools.append(CustomJSTool(
                name: toolName, label: toolName,
                description: PersonaAndCatalogPolicy.cleanLine(
                    (args["description"] as? String) ?? "Tool JS buatan agent",
                    maxBytes: PersonaAndCatalogPolicy.maxJSToolDescriptionBytes),
                parameters: [], code: code, enabled: true,
                grantedPermissions: MarketplacePackage.detectJSPermissions62(code: code)))
            return commit("JS tool baru dibuat & aktif: \(toolName). Sekarang panggil tool `\(toolName)` sendiri untuk mengujinya dan laporkan hasil eksekusinya; jangan suruh user menjalankannya.")
        case "set_voice":
            let v = (value.isEmpty ? name : value).lowercased()
            if v.contains("groq") || v.contains("whisper") { s.voiceCallConfig.sttMode = "groqWhisper" }
            else if v.contains("gemini") && (v.contains("stt") || v.contains("dengar") || v.contains("audio")) { s.voiceCallConfig.sttMode = "geminiAudio" }
            else if v.contains("gemini") { s.voiceCallConfig.ttsMode = "geminiTTS" }
            else if v.contains("openai") { s.voiceCallConfig.ttsMode = "openAITTS" }
            else if v.contains("ondevice") || v.contains("on-device") || v.contains("lokal") || v.contains("perangkat") {
                s.voiceCallConfig.sttMode = "onDevice"; s.voiceCallConfig.ttsMode = "onDevice"
            }
            if let stt = args["stt_mode"] as? String, ["onDevice", "groqWhisper", "geminiAudio"].contains(stt) {
                s.voiceCallConfig.sttMode = stt
            }
            if let tts = args["tts_mode"] as? String, ["onDevice", "geminiTTS", "openAITTS"].contains(tts) {
                s.voiceCallConfig.ttsMode = tts
            }
            if let lang = args["language"] as? String, !lang.isEmpty {
                s.voiceCallConfig.language = lang; s.ttsLanguage = lang; s.dictationLanguage = lang
            } else if v.contains("id-id") || v.contains("indonesia") {
                s.voiceCallConfig.language = "id-ID"; s.ttsLanguage = "id-ID"; s.dictationLanguage = "id-ID"
            } else if v.contains("en-us") || v.contains("inggris") || v.contains("english") {
                s.voiceCallConfig.language = "en-US"; s.ttsLanguage = "en-US"; s.dictationLanguage = "en-US"
            }
            if let rate = (args["number"] as? NSNumber)?.doubleValue {
                s.voiceCallConfig.rate = min(max(rate, 0.30), 0.70); s.ttsRate = s.voiceCallConfig.rate
            }
            if let pitch = (args["pitch"] as? NSNumber)?.doubleValue {
                s.voiceCallConfig.pitch = min(max(pitch, 0.65), 1.45)
            }
            if let cloudVoice = args["voice"] as? String, !cloudVoice.isEmpty {
                s.voiceCallConfig.cloudTTSVoice = cloudVoice
            }
            if let en = args["enabled"] as? Bool { s.advanced.autoSpeakReplies = en }
            return commit("Suara diatur: STT=\(s.voiceCallConfig.sttMode) TTS=\(s.voiceCallConfig.ttsMode) bahasa=\(s.voiceCallConfig.language) rate=\(s.voiceCallConfig.rate) pitch=\(s.voiceCallConfig.pitch) autoSpeak=\(s.advanced.autoSpeakReplies).")
        case "set_avatar":
            if !hex.isEmpty, ThemeSecurityPolicy.normalizedHex(hex) == nil {
                return ("THEME_HEX_INVALID: hex avatar tidak valid.", true)
            }
            let v = (value.isEmpty ? name : value).lowercased()
            if let en = args["enabled"] as? Bool { s.avatarConfig.showInChatHeader = en }
            else if v.contains("nyala") || v.contains("tampil") || v == "on" || v.contains("aktifkan") { s.avatarConfig.showInChatHeader = true }
            else if v.contains("mati") || v.contains("sembunyi") || v == "off" || v.contains("nonaktif") { s.avatarConfig.showInChatHeader = false }
            if v.contains("visor") { s.avatarConfig.faceStyle = "visor" }
            else if v.contains("minimal") { s.avatarConfig.faceStyle = "minimal" }
            else if v.contains("orb") { s.avatarConfig.faceStyle = "orb" }
            if let style = args["preset"] as? String, ["orb", "visor", "minimal"].contains(style.lowercased()) {
                s.avatarConfig.faceStyle = style.lowercased()
            }
            if !hex.isEmpty { s.avatarConfig.primaryColorHex = hex.hasPrefix("#") ? hex : "#\(hex)" }
            if let size = (args["number"] as? NSNumber)?.doubleValue {
                s.avatarConfig.size = min(max(size, 80), 320)
            }
            s.avatarConfig = ThemeSecurityPolicy.sanitizedAvatar(s.avatarConfig)
            return commit("Avatar diatur: tampilDiHeaderChat=\(s.avatarConfig.showInChatHeader) gaya=\(s.avatarConfig.faceStyle) ukuran=\(Int(s.avatarConfig.size)) warna=\(s.avatarConfig.primaryColorHex)/\(s.avatarConfig.secondaryColorHex).")
        case "mcp_enable", "mcp_disable", "mcp_status":
            if action == "mcp_enable" {
                // RONDE39_KEYCHAIN_BOOL: token wajib terbukti ada di
                // Keychain SEBELUM settings di-commit/dinyalakan; token
                // kosong (save gagal/terkunci) tidak boleh diklaim
                // tersimpan dan server tidak dinyalakan setengah.
                let ensuredToken = mcpServer.ensureToken()
                guard ensuredToken.count >= 32 else {
                    return ("MCP Server TIDAK dinyalakan: token Bearer gagal dibuat/disimpan di Keychain (terkunci atau ditolak). Buka kunci perangkat lalu coba lagi dari Atur > Dikontrol AI Lain.", true)
                }
                s.mcpServer.enabled = true
                // LAN tetap apa adanya (opt-in manual user), agent tidak mengubahnya.
                settings = s
                mcpServer.applyConfig(settings.mcpServer)
                logActivity("app_control mcp_enable: endpoint \(mcpServer.primaryEndpointURL(port: settings.mcpServer.port))")
                showToast("MCP Server dinyalakan", icon: "antenna.radiowaves.left.and.right")
                return ("MCP Server Inbound dinyalakan. Endpoint: \(mcpServer.primaryEndpointURL(port: settings.mcpServer.port)) (loopback default; LAN=\(settings.mcpServer.allowLANAccess), hanya berubah bila user menyalakan manual di Atur > Dikontrol AI Lain). Token Bearer tersimpan di Keychain dan tidak ditampilkan; user menyalin config/token dari halaman MCP Server. Status: \(mcpServer.serverStatusText).", false)
            }
            if action == "mcp_disable" {
                s.mcpServer.enabled = false
                settings = s
                mcpServer.applyConfig(settings.mcpServer)
                logActivity("app_control mcp_disable")
                showToast("MCP Server dimatikan", icon: "antenna.radiowaves.left.and.right.slash")
                return ("MCP Server Inbound dimatikan. Endpoint terakhir: \(mcpServer.primaryEndpointURL(port: settings.mcpServer.port)).", false)
            }
            return ("MCP Server Inbound: enabled=\(s.mcpServer.enabled) listening=\(mcpServer.isListening) status=\(mcpServer.serverStatusText) endpoint=\(mcpServer.primaryEndpointURL(port: s.mcpServer.port)) port=\(s.mcpServer.port) LAN=\(s.mcpServer.allowLANAccess) relay=\(s.mcpServer.relayEnabled) keepAwake=\(s.mcpServer.keepAwake). Token tidak ditampilkan.", false)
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
            case _ where page.contains("website") || page.contains("lokal") || page.contains("preview"): showWebsiteLocalAISheet = true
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
            return ("action app_control tidak dikenal: \(action). Pakai get_state/set_theme/set_navbar/set_model/set_persona/set_system_prompt/set_privacy/set_agent_limits/toggle_tool/create_skill/create_js_tool/set_voice/set_avatar/mcp_enable/mcp_disable/mcp_status/open_page/self_analyze.", true)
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
            if !rule.wakeGateJS.isEmpty { line += " | wakeGate JS aktif" }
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
            // Ronde 26: cap 50 job lokal.
            guard settings.automations.count < 50 else {
                return ("Cap 50 job tercapai; hapus job lama dulu (job_delete).", true)
            }
            let jobName = str("name")
            guard !jobName.isEmpty else { return ("name job wajib diisi.", true) }
            // RONDE45_JOB_CREATE_CAPS: cap byte fail-closed. Tanpa
            // cap, payload/wakeGate raksasa meracuni settings
            // (persist JSON >32MB ditolak diam-diam, tool tetap
            // klaim sukses, semua perubahan settings berikutnya
            // gagal tersimpan sampai job dihapus).
            guard jobName.utf8.count <= 128 else {
                return ("name job melebihi 128 byte; persingkat.", true)
            }
            let triggerKind = str("trigger_kind").isEmpty ? "interval" : str("trigger_kind")
            guard ["interval", "daily", "onLaunch", "manual"].contains(triggerKind) else {
                return ("trigger_kind tidak dikenal: \(triggerKind). Pakai interval|daily|onLaunch|manual.", true)
            }
            let actionKind = str("action_kind").isEmpty ? "agentPrompt" : str("action_kind")
            guard ["agentPrompt", "shellCommand", "jsCode", "toolCall"].contains(actionKind) else {
                return ("action_kind tidak dikenal: \(actionKind). Pakai agentPrompt|shellCommand|jsCode|toolCall.", true)
            }
            let payload = str("payload")
            guard payload.utf8.count <= 16_384,
                  str("wake_gate_js").utf8.count <= 8_192 else {
                return ("payload job maks 16384 byte dan wake_gate_js maks 8192 byte (RONDE45_JOB_CREATE_CAPS); job tidak dibuat.", true)
            }
            if actionKind != "toolCall" && payload.isEmpty {
                return ("payload wajib diisi untuk action_kind \(actionKind) (prompt/perintah shell/kode JS).", true)
            }
            let toolName = str("tool_name").isEmpty ? "get_datetime" : str("tool_name")
            if actionKind == "toolCall" && LocalTools.spec(toolName, settings: settings) == nil {
                return ("tool_name tidak dikenal: \(toolName).", true)
            }
            // RONDE55_JOB_NUMBER_CLAMP: clamp di domain Double + finite
            // dulu; Int(1e30) trap crash sebelum clamp lama sempat jalan.
            func clampedJobInt55(_ key: String, _ fallback: Double,
                                 _ lo: Double, _ hi: Double) -> Int {
                let raw = (args[key] as? NSNumber)?.doubleValue ?? fallback
                guard raw.isFinite else { return Int(fallback) }
                return Int(min(max(raw, lo), hi))
            }
            let interval = clampedJobInt55("interval_minutes", 60, 1, 10_080)
            let dailyHour = clampedJobInt55("daily_hour", 8, 0, 23)
            let dailyMinute = clampedJobInt55("daily_minute", 0, 0, 59)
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
                notifyOnFinish: (args["notify_on_finish"] as? Bool) ?? true,
                wakeGateJS: str("wake_gate_js")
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
            var todos = (args["todos"] as? [String]) ?? []
            if todos.isEmpty, let dicts = args["todos"] as? [[String: Any]] {
                todos = dicts.compactMap { ($0["title"] as? String) ?? ($0["text"] as? String) ?? ($0["name"] as? String) }
            }
            if todos.isEmpty, let single = args["todo"] as? String { todos = [single] }
            guard !todos.isEmpty else { return ("todos kosong.", true) }
            run.todos = todos.enumerated().map { i, t in
                AgentTodoItem(id: "t\(i + 1)", title: t,
                              status: i == 0 ? .inProgress : .pending)
            }
        case "update":
            var tid = (args["todo_id"] as? String) ?? (args["id"] as? String) ?? ""
            if tid.isEmpty, let idxNum = args["index"] as? Int { tid = "t\(idxNum + 1)" }
            if tid.isEmpty { tid = run.todos.first(where: { $0.status == .inProgress })?.id ?? "" }
            let statusRaw = ((args["status"] as? String) ?? "done").lowercased()
            let status: AgentTodoStatus
            switch statusRaw {
            case "done", "complete", "completed", "selesai", "finish", "finished": status = .done
            case "in_progress", "inprogress", "running", "doing", "berjalan": status = .inProgress
            case "blocked", "terhalang", "waiting": status = .blocked
            case "pending", "todo", "menunggu": status = .pending
            default: status = AgentTodoStatus(rawValue: statusRaw) ?? .done
            }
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
            return ("action agent_plan tidak dikenal: \(action). Pakai plan (todos: [String]) | update (todo_id, status) | handoff (reason).", true)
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
