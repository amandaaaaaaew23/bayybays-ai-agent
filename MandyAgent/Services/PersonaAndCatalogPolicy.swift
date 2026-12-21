import Foundation

/// Ronde 25 (Neon memetakan, Carbon memutuskan, Mandy mengaudit kode):
/// sanitasi persona/SOUL-katalog/skill/CustomJSTool di semua titik masuk.
/// Boot/restore fallback aman (settings tetap termuat, tidak fail-closed
/// total); app_control/impor fail-closed berkode. Koreksi audit Mandy atas
/// asumsi Carbon: tidak ada isTainted/RootApprovalCoordinator di kode —
/// gate nyata = LocalTools.requiresMandatoryConfirmation untuk
/// set_persona/set_system_prompt/create_js_tool (sudah ada), dan cap byte
/// tanpa marker = ModelEndpointPolicy.capUTF8 (PersistenceStore.capUTF8
/// menambah marker "[truncated]", tidak dipakai di sini).
enum PersonaAndCatalogPolicy {
    static let maxPersonas = 16
    static let maxPersonaNameBytes = 48
    static let maxEmojiBytes = 64
    static let maxPromptBytes = 8_192
    static let maxDefaultSkillIDs = 16
    static let maxSkills = 64
    static let maxSkillNameBytes = 64
    static let maxSkillSummaryBytes = 512
    static let maxSkillInstructionBytes = 16_384
    static let maxCustomJSTools = 32
    static let maxJSToolNameBytes = 64
    static let maxSanitizedNameBytes = 48
    static let maxJSToolDescriptionBytes = 512
    static let maxJSToolCodeBytes = 65_536
    static let maxJSToolParamsBytes = 8_192
    static let maxJSToolImportBytes = 524_288

    static func cap(_ s: String, _ maxBytes: Int) -> String {
        ModelEndpointPolicy.capUTF8(s, maxBytes)
    }

    /// Buang kontrol ASCII + Bidi; newline/tab dipertahankan hanya bila
    /// `keepNewlines` (prompt), selain itu jadi spasi (nama satu baris).
    static func stripControls(_ raw: String, keepNewlines: Bool) -> String {
        var scalars: [UnicodeScalar] = []
        for sc in raw.unicodeScalars {
            let v = sc.value
            if (0x202A...0x202E).contains(v) || (0x2066...0x2069).contains(v) { continue }
            if v == 0x7F { continue }
            if v < 0x20 {
                if keepNewlines && (sc == "\n" || sc == "\t") { scalars.append(sc) }
                else if !keepNewlines { scalars.append(" ") }
                continue
            }
            scalars.append(sc)
        }
        var out = ""
        out.unicodeScalars.append(contentsOf: scalars)
        return out
    }

    static func cleanLine(_ raw: String, maxBytes: Int) -> String {
        cap(stripControls(raw, keepNewlines: false)
            .trimmingCharacters(in: .whitespacesAndNewlines), maxBytes)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func cleanPrompt(_ raw: String) -> String {
        cap(stripControls(raw, keepNewlines: true), maxPromptBytes)
    }

    /// Emoji sah: tepat 1 grapheme, <=64B; selain itu fallback.
    static func cleanEmoji(_ raw: String, fallback: String = "🤖") -> String {
        let first = raw.trimmingCharacters(in: .whitespacesAndNewlines).first
        guard let first, String(first).utf8.count <= maxEmojiBytes else { return fallback }
        let s = stripControls(String(first), keepNewlines: false)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return s.isEmpty ? fallback : s
    }

    /// Nama unik case-insensitive dengan suffix " (2)", " (3)", ... <= cap.
    static func disambiguated(_ base: String, taken: Set<String>, maxBytes: Int) -> String {
        if !taken.contains(base.lowercased()) { return base }
        var n = 2
        while true {
            let suffix = " (\(n))"
            let trimmed = cap(base, max(1, maxBytes - suffix.utf8.count))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let candidate = trimmed + suffix
            if !taken.contains(candidate.lowercased()) { return candidate }
            n += 1
        }
    }

    // MARK: - Skills + katalog

    /// Sanitasi skills boot/restore. Skill bernama sama dengan katalog
    /// Hermes (upper-trim) di bawah UUID lain digabung ke UUID katalog
    /// deterministik; return remap UUID lama -> UUID katalog agar
    /// activeSkillIDs/defaultSkillIDs bisa diarahkan ulang.
    static func sanitizedSkills(_ raw: [AgentSkill]) -> (skills: [AgentSkill], remap: [UUID: UUID]) {
        let catalogByName = Dictionary(
            HermesSkillCatalog.entries.map { ($0.name.uppercased(), $0.id) },
            uniquingKeysWith: { first, _ in first })
        var out: [AgentSkill] = []
        var seenIDs = Set<UUID>()
        var seenNames = Set<String>()
        var remap: [UUID: UUID] = [:]
        for var skill in raw {
            skill.name = cleanLine(skill.name, maxBytes: maxSkillNameBytes)
            if skill.name.isEmpty { skill.name = "Skill" }
            if let catalogID = catalogByName[skill.name.uppercased()], catalogID != skill.id {
                remap[skill.id] = catalogID
                skill.id = catalogID
            }
            if seenIDs.contains(skill.id) { continue }
            skill.name = disambiguated(skill.name, taken: seenNames, maxBytes: maxSkillNameBytes)
            seenIDs.insert(skill.id)
            seenNames.insert(skill.name.lowercased())
            skill.emoji = cleanEmoji(skill.emoji, fallback: "🧩")
            skill.summary = cleanLine(skill.summary, maxBytes: maxSkillSummaryBytes)
            skill.instruction = cap(stripControls(skill.instruction, keepNewlines: true),
                                    maxSkillInstructionBytes)
            var seenTools = Set<String>()
            skill.allowedTools = skill.allowedTools.filter {
                seenTools.insert($0).inserted && !$0.isEmpty && $0.utf8.count <= 64
            }
            out.append(skill)
            if out.count >= maxSkills { break }
        }
        return (out, remap)
    }

    /// Tool katalog/plugin/SOUL yang tidak terdaftar di registry nyata.
    /// Audit Mandy 19 Des 2026: 0 (57 nama ToolSpec); fungsi ini menjaga
    /// paritas bila katalog berubah.
    static func unregisteredCatalogTools(registeredNames: Set<String>) -> [String] {
        var names = Set<String>()
        for e in HermesSkillCatalog.entries { names.formUnion(e.allowedTools) }
        for d in HermesPluginCatalog.definitions { names.formUnion(d.toolNames) }
        for p in SpecialistProfile.defaults { names.formUnion(p.allowedTools) }
        return names.subtracting(registeredNames).sorted()
    }

    // MARK: - Persona

    /// Sanitasi personas + override boot/restore. Urutan: persona aktif
    /// dipertahankan lebih dulu saat memotong ke 16, lalu urutan asal.
    static func sanitizedPersonas(_ raw: [Persona], activeID: UUID?,
                                  validSkillIDs: Set<UUID>,
                                  remap: [UUID: UUID]) -> (personas: [Persona], activeID: UUID?) {
        guard !raw.isEmpty else {
            let defaults = Persona.defaults
            return (defaults, defaults.first?.id)
        }
        var ordered = raw
        if let activeID, let idx = ordered.firstIndex(where: { $0.id == activeID }), idx > 0 {
            let active = ordered.remove(at: idx)
            ordered.insert(active, at: 0)
        }
        var out: [Persona] = []
        var seenIDs = Set<UUID>()
        var seenNames = Set<String>()
        for var persona in ordered {
            if seenIDs.contains(persona.id) { persona.id = UUID() }
            seenIDs.insert(persona.id)
            persona.name = cleanLine(persona.name, maxBytes: maxPersonaNameBytes)
            if persona.name.isEmpty { persona.name = "Persona" }
            persona.name = disambiguated(persona.name, taken: seenNames,
                                         maxBytes: maxPersonaNameBytes)
            seenNames.insert(persona.name.lowercased())
            persona.emoji = cleanEmoji(persona.emoji)
            persona.systemPrompt = cleanPrompt(persona.systemPrompt)
            var seenSkills = Set<UUID>()
            persona.defaultSkillIDs = persona.defaultSkillIDs.compactMap { id in
                let mapped = remap[id] ?? id
                guard validSkillIDs.contains(mapped), seenSkills.insert(mapped).inserted
                else { return nil }
                return mapped
            }
            if persona.defaultSkillIDs.count > maxDefaultSkillIDs {
                persona.defaultSkillIDs = Array(persona.defaultSkillIDs.prefix(maxDefaultSkillIDs))
            }
            out.append(persona)
            if out.count >= maxPersonas { break }
        }
        let active = out.first(where: { $0.id == activeID })?.id ?? out.first?.id
        return (out, active)
    }

    /// Validasi mutasi persona dari app_control/UI. Return kode error/nil.
    static func validatePersonaMutation(name: String, instruction: String?,
                                        existingCount: Int, isNew: Bool,
                                        takenNames: Set<String>) -> String? {
        let clean = cleanLine(name, maxBytes: maxPersonaNameBytes)
        if clean.isEmpty || name.trimmingCharacters(in: .whitespacesAndNewlines).utf8.count
            > maxPersonaNameBytes { return "PERSONA_NAME_INVALID" }
        if isNew {
            if existingCount >= maxPersonas { return "PERSONA_LIMIT_EXCEEDED" }
            if takenNames.contains(clean.lowercased()) { return "PERSONA_NAME_DUPLICATE" }
        }
        if let instruction, instruction.utf8.count > maxPromptBytes {
            return "PERSONA_PROMPT_TOO_LARGE"
        }
        return nil
    }

    // MARK: - Persona bawaan + validasi edit UI (ronde 27 klaster F)

    /// Ronde 28 (C6): identifikasi persona bawaan berbasis UUID tetap
    /// `Persona.builtinIDs` SAJA, bukan nama persis (ronde 27). Persona
    /// custom bernama "Mandy"/"Coder"/"bays" tidak terlindungi dan boleh
    /// dihapus/di-rename; persona bawaan yang namanya terdisambiguasi
    /// ("bays (2)") tetap terlindungi. Data lama ber-UUID acak dimigrasi
    /// ke UUID tetap oleh AppStore; sesudah migrasi gate ini yang berlaku.
    /// Prompt/emoji/skill bawaan tetap bisa diedit dalam cap
    /// (prompt <= 8192B), hanya nama yang terkunci dan tidak bisa dihapus.
    static func isBuiltinPersona(_ persona: Persona) -> Bool {
        Persona.builtinIDs.contains(persona.id)
    }

    /// Persona bawaan tidak boleh dihapus dari UI.
    static func canDeletePersona(_ persona: Persona) -> Bool {
        !isBuiltinPersona(persona)
    }

    /// Validasi simpan draft editor persona (fail-closed). Return kode
    /// error/nil. Berbeda dari `validatePersonaMutation` (jalur
    /// app_control buat-baru): di sini duplikat dicek terhadap persona
    /// LAIN saat edit, plus emoji/skill/proteksi bawaan.
    static func validatePersonaEdit(draftName: String, draftEmoji: String,
                                    draftPrompt: String, draftSkillIDs: [UUID],
                                    editing: Persona,
                                    existing: [Persona]) -> String? {
        // Nama sesudah strip kontrol/Bidi + trim, SEBELUM cap cleanLine
        // (cleanLine memotong diam-diam; di editor kelebihan harus ditolak
        // eksplisit, bukan dipotong).
        let strippedName = stripControls(draftName, keepNewlines: false)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if isBuiltinPersona(editing), strippedName != editing.name {
            return "PERSONA_BUILTIN_PROTECTED"
        }
        if strippedName.isEmpty || strippedName.utf8.count > maxPersonaNameBytes {
            return "PERSONA_NAME_INVALID"
        }
        let takenByOthers = Set(existing.filter { $0.id != editing.id }
            .map { $0.name.lowercased() })
        if takenByOthers.contains(strippedName.lowercased()) {
            return "PERSONA_NAME_DUPLICATE"
        }
        let emoji = draftEmoji.trimmingCharacters(in: .whitespacesAndNewlines)
        if emoji.count > 1 || emoji.utf8.count > maxEmojiBytes {
            return "PERSONA_EMOJI_INVALID"
        }
        if draftPrompt.utf8.count > maxPromptBytes {
            return "PERSONA_PROMPT_TOO_LARGE"
        }
        if draftSkillIDs.count > maxDefaultSkillIDs {
            return "PERSONA_SKILL_LIMIT_EXCEEDED"
        }
        return nil
    }

    /// Terapkan draft yang sudah lolos `validatePersonaEdit` lewat jalur
    /// pembersihan policy existing (cleanLine/cleanEmoji/cleanPrompt),
    /// skill didedupe urutan dipertahankan.
    static func applyingPersonaEdit(draftName: String, draftEmoji: String,
                                    draftPrompt: String, draftSkillIDs: [UUID],
                                    to persona: Persona) -> Persona {
        var out = persona
        out.name = isBuiltinPersona(persona)
            ? persona.name
            : cleanLine(draftName, maxBytes: maxPersonaNameBytes)
        out.emoji = cleanEmoji(draftEmoji)
        out.systemPrompt = cleanPrompt(draftPrompt)
        var seen = Set<UUID>()
        out.defaultSkillIDs = draftSkillIDs.filter { seen.insert($0).inserted }
        return out
    }

    // MARK: - Custom JS tools

    static var reservedToolNames: Set<String> { Set(LocalTools.all.map(\.name)) }

    static func isReserved(_ sanitized: String) -> Bool {
        reservedToolNames.contains(sanitized) || sanitized.hasPrefix("mcp_")
    }

    /// sanitizedName sah: ^[a-z][a-z0-9_]{0,47}$
    static func isValidSanitizedName(_ s: String) -> Bool {
        guard (1...maxSanitizedNameBytes).contains(s.utf8.count),
              let first = s.first, first.isLetter, first.isLowercase else { return false }
        return s.allSatisfy { ($0.isLetter && $0.isLowercase) || $0.isNumber || $0 == "_" }
    }

    static func clampedTimeout(_ v: Double) -> Double {
        v.isFinite ? min(max(v, 0.5), 10.0) : 2.0
    }

    /// Sanitasi customJSTools boot/restore: dedupe id, disambiguasi
    /// sanitizedName "_2", tabrakan native/mcp_ -> prefix custom_ +
    /// nonaktif, cap semua field, restore eksternal semua nonaktif.
    static func sanitizedCustomJSTools(_ raw: [CustomJSTool],
                                       externalRestore: Bool) -> [CustomJSTool] {
        var out: [CustomJSTool] = []
        var seenIDs = Set<UUID>()
        var seenNames = Set<String>()
        for var tool in raw {
            if seenIDs.contains(tool.id) { tool.id = UUID() }
            seenIDs.insert(tool.id)
            tool.name = cleanLine(tool.name, maxBytes: maxJSToolNameBytes)
            tool.label = cleanLine(tool.label, maxBytes: maxJSToolNameBytes)
            if tool.label.isEmpty { tool.label = tool.name }
            tool.description = cleanLine(tool.description, maxBytes: maxJSToolDescriptionBytes)
            var invalid = false
            if tool.code.utf8.count > maxJSToolCodeBytes {
                tool.code = cap(tool.code, maxJSToolCodeBytes); invalid = true
            }
            if tool.rawSchemaOverride.utf8.count > maxJSToolParamsBytes {
                tool.rawSchemaOverride = ""; invalid = true
            }
            if tool.parameters.count > 16 { tool.parameters = Array(tool.parameters.prefix(16)) }
            if !tool.timeoutSeconds.isFinite { invalid = true }
            tool.timeoutSeconds = clampedTimeout(tool.timeoutSeconds)
            var sanitized = tool.sanitizedName
            if !isValidSanitizedName(sanitized) {
                sanitized = "custom_" + sanitized.filter { $0.isLetter || $0.isNumber || $0 == "_" }
                tool.name = cap(sanitized, maxSanitizedNameBytes); invalid = true
                sanitized = tool.sanitizedName
            }
            if isReserved(sanitized) {
                tool.name = cap("custom_" + sanitized, maxSanitizedNameBytes)
                sanitized = tool.sanitizedName
                invalid = true
            }
            if seenNames.contains(sanitized) {
                var n = 2
                while seenNames.contains(cap(sanitized, maxSanitizedNameBytes - 3) + "_\(n)") { n += 1 }
                tool.name = cap(sanitized, maxSanitizedNameBytes - 3) + "_\(n)"
                sanitized = tool.sanitizedName
            }
            seenNames.insert(sanitized)
            // RONDE62_GRANTED_PERMISSIONS: daftar izin ikut di-cap
            // seperti field lain (domain/sensor dari bundle asing).
            if var grant62 = tool.grantedPermissions {
                // RONDE65_DOMAIN_FAILCLOSED: bersihkan+dedupe DULU, cap
                // sesudahnya. Dulu prefix(32) sebelum filter: 32 kosong
                // + example.com -> [] = SEMUA domain (bypass persetujuan).
                let rawDomains65 = grant62.networkDomains
                var seen65 = Set<String>(); var domains65: [String] = []
                for raw65 in rawDomains65 {
                    let c65 = cleanLine(raw65, maxBytes: 253).lowercased()
                    if !c65.isEmpty, seen65.insert(c65).inserted {
                        domains65.append(c65); if domains65.count >= 32 { break }
                    }
                }
                grant62.networkDomains = domains65
                // Daftar terbatas seluruhnya invalid != tak terbatas.
                if !rawDomains65.isEmpty, domains65.isEmpty { grant62.networkHTTP = false }
                seen65 = []; var sensors65: [String] = []
                for raw65 in grant62.deviceSensors {
                    let c65 = cleanLine(raw65, maxBytes: 64)
                    if !c65.isEmpty, seen65.insert(c65).inserted {
                        sensors65.append(c65); if sensors65.count >= 16 { break }
                    }
                }
                grant62.deviceSensors = sensors65
                tool.grantedPermissions = grant62
            } else {
                // RONDE65_NIL_GRANT_MIGRATION: nil dulu = fs+http penuh
                // tanpa persetujuan. Bersih -> grant kosong tetap aktif;
                // menyentuh bridge -> grant kosong + nonaktif (setujui
                // ulang lewat tombol perbarui izin).
                let detected65 = MarketplacePackage.detectJSPermissions62(code: tool.code)
                tool.grantedPermissions = MarketplacePermissionManifest()
                if detected65.filesystemWorkspace || detected65.networkHTTP { tool.enabled = false }
            }
            if invalid || externalRestore { tool.enabled = false }
            out.append(tool)
            if out.count >= maxCustomJSTools { break }
        }
        return out
    }

    /// Validasi buat/impor satu JS tool (fail-closed). Return kode/nil.
    static func validateNewJSTool(name: String, code: String,
                                  existing: [CustomJSTool], isImport: Bool) -> String? {
        if existing.count >= maxCustomJSTools { return "JSTOOL_LIMIT_EXCEEDED" }
        let probe = CustomJSTool(name: name, label: name, description: "", code: code)
        let sanitized = probe.sanitizedName
        guard name.trimmingCharacters(in: .whitespacesAndNewlines).utf8.count
                <= maxJSToolNameBytes, isValidSanitizedName(sanitized) else {
            return isImport ? "JSTOOL_IMPORT_INVALID" : "JSTOOL_NAME_INVALID"
        }
        if isReserved(sanitized) { return "JSTOOL_NAME_RESERVED" }
        if existing.contains(where: { $0.sanitizedName == sanitized }) {
            return "JSTOOL_NAME_DUPLICATE"
        }
        if code.isEmpty || code.utf8.count > maxJSToolCodeBytes {
            return isImport ? "JSTOOL_IMPORT_INVALID" : "JSTOOL_CODE_TOO_LARGE"
        }
        return nil
    }

    /// Sanitasi gabungan settings boot/restore (persona+skill+JS tool+
    /// override). Dipanggil AppStore boot (external=false) dan
    /// GoogleBackupService restore (external=true).
    static func sanitizeSettings(_ settings: inout AppSettings, externalRestore: Bool) {
        let (skills, remap) = sanitizedSkills(settings.skills)
        settings.skills = skills
        var seenActive = Set<UUID>()
        settings.activeSkillIDs = settings.activeSkillIDs.compactMap { id in
            let mapped = remap[id] ?? id
            guard skills.contains(where: { $0.id == mapped }),
                  seenActive.insert(mapped).inserted else { return nil }
            return mapped
        }
        let (personas, activeID) = sanitizedPersonas(
            settings.personas, activeID: settings.activePersonaID,
            validSkillIDs: Set(skills.map(\.id)), remap: remap)
        settings.personas = personas
        settings.activePersonaID = activeID
        settings.systemPromptOverride = cleanPrompt(settings.systemPromptOverride)
        settings.customJSTools = sanitizedCustomJSTools(
            settings.customJSTools, externalRestore: externalRestore)
    }
}
