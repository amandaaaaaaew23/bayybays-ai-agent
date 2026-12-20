import Foundation

/// Ronde 24: sanitasi tema/avatar di semua titik masuk (impor file,
/// boot, restore Drive, simpan preset, app_control, ekspor).
/// Keputusan Carbon 19 Des 2026, diaudit Mandy terhadap kode nyata:
/// tab dikenal = 9 AppTabKind (bukan 4), bubbleMaxWidthPercent =
/// persen 50...100 (default 85), media root = PersistenceStore.root.
/// Impor/app_control fail-closed untuk hex/enum/numerik rusak;
/// boot/restore fallback default agar settings.json tetap termuat.
enum ThemeSecurityPolicy {
    static let maxImportFileBytes = 65_536
    static let maxImportDepth = 8
    static let maxSavedThemes = 24
    static let maxPresetNameBytes = 48
    static let maxPersonaNameBytes = 48
    static let maxAvatarEmojiBytes = 64
    static let schema = "bays.theme.v1"

    enum Mode { case local, externalImport, export }

    struct Bundle: Codable {
        var schema: String
        var version: Int
        var exportedAt: String
        var theme: ThemeConfig
        var avatar: AvatarConfig?
    }

    static func error(_ code: String) -> NSError {
        NSError(domain: "bays.theme", code: 400,
                userInfo: [NSLocalizedDescriptionKey: code])
    }

    static func clampedInt(_ v: Double, min lo: Int, max hi: Int, fallback: Int) -> Int {
        guard v.isFinite else { return fallback }
        return Int(min(max(v, Double(lo)), Double(hi)))
    }

    private static func clamp(_ v: Double, _ lo: Double, _ hi: Double, _ dflt: Double) -> Double {
        v.isFinite ? min(max(v, lo), hi) : dflt
    }

    /// Normalisasi hex: trim, # opsional, #RGB -> #RRGGBB, uppercase.
    /// Hasil sah hanya #RRGGBB / #RRGGBBAA; selain itu nil.
    static func normalizedHex(_ raw: String, forceOpaque: Bool = false) -> String? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if s.hasPrefix("#") { s.removeFirst() }
        if s.count == 3 { s = s.map { "\($0)\($0)" }.joined() }
        guard s.count == 6 || s.count == 8,
              s.allSatisfy({ $0.isHexDigit }) else { return nil }
        if s.count == 8 {
            var aa = Int(s.suffix(2), radix: 16) ?? 255
            if forceOpaque { aa = 255 } else { aa = max(aa, 0x80) }
            s = String(s.prefix(6)) + String(format: "%02X", aa)
        }
        return "#" + s
    }

    private static func hexOrDefault(_ raw: String, _ dflt: String, forceOpaque: Bool = false) -> String {
        normalizedHex(raw, forceOpaque: forceOpaque) ?? dflt
    }

    /// Nama file media aman: satu komponen, tanpa traversal/symlink
    /// dicek pemanggil. Hanya nama yang pernah ditulis app sendiri
    /// (theme_wallpaper.jpg / custom_avatar.jpg) yang lolos pola ini.
    static func isSafeMediaFileName(_ name: String) -> Bool {
        guard name.utf8.count >= 5, name.utf8.count <= 128,
              !name.contains("/"), !name.contains("\\"),
              !name.contains(".."), !name.hasPrefix(".") else { return false }
        let lower = name.lowercased()
        guard [".jpg", ".jpeg", ".png", ".webp", ".heic"].contains(where: { lower.hasSuffix($0) })
        else { return false }
        return name.allSatisfy { $0.isLetter || $0.isNumber || $0 == "." || $0 == "_" || $0 == "-" }
            && name.unicodeScalars.allSatisfy { $0.value >= 0x21 && $0.value != 0x7F }
    }

    private static func cleanLine(_ raw: String, maxBytes: Int) -> String {
        var scalars: [UnicodeScalar] = []
        for sc in raw.unicodeScalars {
            if sc == "\r" || sc == "\n" || sc == "\t" { scalars.append(" "); continue }
            if sc.value < 0x20 || sc.value == 0x7F { continue }
            if (0x202A...0x202E).contains(sc.value) || (0x2066...0x2069).contains(sc.value) { continue }
            scalars.append(sc)
        }
        var out = ""
        for sc in String(String.UnicodeScalarView(scalars))
            .trimmingCharacters(in: .whitespaces).unicodeScalars {
            if out.utf8.count + String(sc).utf8.count > maxBytes { break }
            out.unicodeScalars.append(sc)
        }
        return out.trimmingCharacters(in: .whitespaces)
    }

    private static func cleanEmoji(_ raw: String) -> String {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = t.first else { return "" }
        let one = String(first)
        return one.utf8.count <= maxAvatarEmojiBytes ? one : ""
    }

    private static func pick(_ raw: String, _ allowed: [String], _ dflt: String) -> String {
        allowed.contains(raw) ? raw : dflt
    }

    static func sanitizedTheme(_ input: ThemeConfig, mode: Mode,
                               keepPersonaName: String? = nil,
                               mediaExists: (String) -> Bool = { _ in true }) -> ThemeConfig {
        let d = ThemeConfig()
        var t = input
        t.accentHex = hexOrDefault(t.accentHex, d.accentHex)
        t.backgroundHex = hexOrDefault(t.backgroundHex, d.backgroundHex, forceOpaque: true)
        t.surfaceHex = hexOrDefault(t.surfaceHex, d.surfaceHex)
        t.userBubbleHex = hexOrDefault(t.userBubbleHex, d.userBubbleHex)
        t.assistantBubbleHex = hexOrDefault(t.assistantBubbleHex, d.assistantBubbleHex)
        t.textHex = hexOrDefault(t.textHex, d.textHex, forceOpaque: true)
        t.mutedTextHex = hexOrDefault(t.mutedTextHex, d.mutedTextHex)
        t.gradientStartHex = hexOrDefault(t.gradientStartHex, d.gradientStartHex)
        t.gradientEndHex = hexOrDefault(t.gradientEndHex, d.gradientEndHex)
        // Teks nyaris identik dengan latar solid = tidak terbaca.
        if t.useCustomColors, t.backgroundMode == "solid",
           let bg = normalizedHex(t.backgroundHex), let tx = normalizedHex(t.textHex) {
            func ch(_ s: String, _ i: Int) -> Int {
                Int(s.dropFirst().prefix(6).dropFirst(i * 2).prefix(2), radix: 16) ?? 0
            }
            if (0..<3).map({ abs(ch(bg, $0) - ch(tx, $0)) }).max() ?? 0 < 16 {
                t.textHex = d.textHex
            }
        }
        t.backgroundMode = pick(t.backgroundMode, ["solid", "gradient", "wallpaper"], d.backgroundMode)
        t.gradientAngle = clamp(t.gradientAngle, 0, 360, d.gradientAngle)
        t.wallpaperBlur = clamp(t.wallpaperBlur, 0, 40, d.wallpaperBlur)
        t.wallpaperDim = clamp(t.wallpaperDim, 0, 0.90, d.wallpaperDim)
        t.fontFamily = pick(t.fontFamily, ["system", "rounded", "serif", "mono"], d.fontFamily)
        t.fontSize = clamp(t.fontSize, 11, 28, d.fontSize)
        t.fontWeight = pick(t.fontWeight, ["regular", "medium", "semibold"], d.fontWeight)
        t.lineSpacing = clamp(t.lineSpacing, 0, 16, d.lineSpacing)
        t.bubbleCornerRadius = clamp(t.bubbleCornerRadius, 0, 32, d.bubbleCornerRadius)
        t.bubbleMaxWidthPercent = clamp(t.bubbleMaxWidthPercent, 50, 100, d.bubbleMaxWidthPercent)
        t.density = pick(t.density, ["compact", "normal", "relaxed"], d.density)
        t.assistantStyle = pick(t.assistantStyle, ["flat", "bubble"], d.assistantStyle)
        t.composerStyle = pick(t.composerStyle, ["floating", "docked"], d.composerStyle)
        t.composerCornerRadius = clamp(t.composerCornerRadius, 0, 32, d.composerCornerRadius)
        t.toolbarPosition = pick(t.toolbarPosition, ["top", "bottom"], d.toolbarPosition)
        t.customAvatarEmoji = cleanEmoji(t.customAvatarEmoji)
        switch mode {
        case .export:
            t.customPersonaName = ""
            t.wallpaperFileName = ""
            t.customAvatarImageFileName = ""
            if t.backgroundMode == "wallpaper" { t.backgroundMode = "solid" }
        case .externalImport:
            t.customPersonaName = cleanLine(keepPersonaName ?? "", maxBytes: maxPersonaNameBytes)
            t.wallpaperFileName = ""
            t.customAvatarImageFileName = ""
            if t.backgroundMode == "wallpaper" { t.backgroundMode = "solid" }
        case .local:
            t.customPersonaName = cleanLine(t.customPersonaName, maxBytes: maxPersonaNameBytes)
            if !isSafeMediaFileName(t.wallpaperFileName) || !mediaExists(t.wallpaperFileName) {
                t.wallpaperFileName = ""
                if t.backgroundMode == "wallpaper" { t.backgroundMode = "solid" }
            }
            if !isSafeMediaFileName(t.customAvatarImageFileName)
                || !mediaExists(t.customAvatarImageFileName) {
                t.customAvatarImageFileName = ""
            }
        }
        // Tab: dedupe, lengkapi yang hilang, chat/settings tak bisa disembunyi.
        let known = AppTabKind.allCases.map(\.rawValue)
        var order: [String] = []
        for tab in t.tabOrder where known.contains(tab) && !order.contains(tab) { order.append(tab) }
        for tab in known where !order.contains(tab) { order.append(tab) }
        t.tabOrder = order
        var hidden: [String] = []
        for tab in t.hiddenTabs where known.contains(tab) && tab != "chat" && tab != "settings"
            && !hidden.contains(tab) { hidden.append(tab) }
        t.hiddenTabs = Array(hidden.prefix(max(0, known.count - 2)))
        return t
    }

    static func sanitizedAvatar(_ input: AvatarConfig) -> AvatarConfig {
        let d = AvatarConfig()
        var a = input
        a.primaryColorHex = hexOrDefault(a.primaryColorHex, d.primaryColorHex)
        a.secondaryColorHex = hexOrDefault(a.secondaryColorHex, d.secondaryColorHex)
        a.size = clamp(a.size, 80, 320, d.size)
        a.faceStyle = pick(a.faceStyle, ["orb", "visor", "minimal"], d.faceStyle)
        return a
    }

    static func sanitizedSavedThemes(_ input: [SavedThemePreset],
                                     mediaExists: (String) -> Bool = { _ in true }) -> [SavedThemePreset] {
        var out: [SavedThemePreset] = []
        var taken = Set<String>()
        var seenIDs = Set<UUID>()
        for var preset in input.prefix(maxSavedThemes) {
            var name = cleanLine(preset.name, maxBytes: maxPresetNameBytes)
            if name.isEmpty { name = "Tema" }
            var n = 2
            while taken.contains(name.lowercased()) {
                let suffix = " (\(n))"
                name = cleanLine(preset.name, maxBytes: maxPresetNameBytes - suffix.utf8.count) + suffix
                n += 1
            }
            taken.insert(name.lowercased())
            preset.name = name
            if seenIDs.contains(preset.id) { preset.id = UUID() }
            seenIDs.insert(preset.id)
            preset.theme = sanitizedTheme(preset.theme, mode: .local, mediaExists: mediaExists)
            out.append(preset)
        }
        return out
    }

    static func exportData(theme: ThemeConfig, avatar: AvatarConfig) throws -> Data {
        let bundle = Bundle(schema: schema, version: 1,
                            exportedAt: ISO8601DateFormatter().string(from: Date()),
                            theme: sanitizedTheme(theme, mode: .export),
                            avatar: sanitizedAvatar(avatar))
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try enc.encode(bundle)
    }

    private static let themeHexKeys = ["accentHex", "backgroundHex", "surfaceHex",
        "userBubbleHex", "assistantBubbleHex", "textHex", "mutedTextHex",
        "gradientStartHex", "gradientEndHex"]
    private static let themeEnumKeys: [String: [String]] = [
        "backgroundMode": ["solid", "gradient", "wallpaper"],
        "fontFamily": ["system", "rounded", "serif", "mono"],
        "fontWeight": ["regular", "medium", "semibold"],
        "density": ["compact", "normal", "relaxed"],
        "assistantStyle": ["flat", "bubble"],
        "composerStyle": ["floating", "docked"],
        "toolbarPosition": ["top", "bottom"],
    ]
    private static let themeNumericKeys = ["gradientAngle", "wallpaperBlur", "wallpaperDim",
        "fontSize", "lineSpacing", "bubbleCornerRadius", "bubbleMaxWidthPercent",
        "composerCornerRadius"]
    static let knownThemeKeys = Set(themeHexKeys + Array(themeEnumKeys.keys) + themeNumericKeys
        + ["useCustomColors", "autoContrastText", "wallpaperFileName", "customPersonaName",
           "customAvatarEmoji", "customAvatarImageFileName", "showSuggestionChips",
           "showActionBar", "showTimestamps", "showToolPillDetail", "showModelBadge",
           "animationsEnabled", "hapticsEnabled", "soundEffectsEnabled",
           "tabOrder", "hiddenTabs"])

    /// Validasi ketat jalur eksternal: hex/enum/numerik rusak = tolak,
    /// bukan fallback diam-diam (keputusan Carbon).
    private static func validateStrictTheme(_ dict: [String: Any]) throws {
        for key in themeHexKeys {
            guard let v = dict[key] else { continue }
            guard let s = v as? String else { throw error("THEME_HEX_INVALID") }
            if !s.trimmingCharacters(in: .whitespaces).isEmpty, normalizedHex(s) == nil {
                throw error("THEME_HEX_INVALID")
            }
        }
        for (key, allowed) in themeEnumKeys {
            guard let v = dict[key] else { continue }
            guard let s = v as? String, allowed.contains(s) else {
                throw error("THEME_ENUM_INVALID")
            }
        }
        for key in themeNumericKeys {
            guard let v = dict[key] else { continue }
            guard let num = v as? NSNumber, !(v is Bool), num.doubleValue.isFinite else {
                throw error("THEME_NUMERIC_INVALID")
            }
        }
    }

    private static func validateStrictAvatar(_ dict: [String: Any]) throws {
        for key in ["primaryColorHex", "secondaryColorHex"] {
            guard let v = dict[key] else { continue }
            guard let s = v as? String,
                  s.trimmingCharacters(in: .whitespaces).isEmpty || normalizedHex(s) != nil
            else { throw error("THEME_HEX_INVALID") }
        }
        if let v = dict["faceStyle"] {
            guard let s = v as? String, ["orb", "visor", "minimal"].contains(s) else {
                throw error("THEME_ENUM_INVALID")
            }
        }
        if let v = dict["size"] {
            guard let num = v as? NSNumber, !(v is Bool), num.doubleValue.isFinite else {
                throw error("THEME_NUMERIC_INVALID")
            }
        }
    }

    /// Impor dual-mode: bundle bays.theme.v1 atau ThemeConfig mentah
    /// lama (>=3 kunci resmi). Avatar lokal dipertahankan pada legacy.
    static func importData(_ data: Data, currentTheme: ThemeConfig)
        throws -> (theme: ThemeConfig, avatar: AvatarConfig?) {
        guard data.count <= maxImportFileBytes else { throw error("THEME_IMPORT_TOO_LARGE") }
        let parsed = try CappedJSON.parseObject(with: data, maxDepth: maxImportDepth)
        guard let root = parsed as? [String: Any] else { throw error("THEME_IMPORT_INVALID") }
        if root["schema"] != nil {
            guard (root["schema"] as? String) == schema,
                  (root["version"] as? NSNumber)?.intValue == 1 else {
                throw error("THEME_IMPORT_UNSUPPORTED_VERSION")
            }
            guard let themeDict = root["theme"] as? [String: Any] else {
                throw error("THEME_IMPORT_INVALID")
            }
            try validateStrictTheme(themeDict)
            if let avatarDict = root["avatar"] as? [String: Any] {
                try validateStrictAvatar(avatarDict)
            } else if root["avatar"] != nil {
                throw error("THEME_IMPORT_INVALID")
            }
            let bundle = try CappedJSON.decode(Bundle.self, from: data, maxDepth: maxImportDepth)
            return (sanitizedTheme(bundle.theme, mode: .externalImport,
                                   keepPersonaName: currentTheme.customPersonaName),
                    bundle.avatar.map { sanitizedAvatar($0) })
        }
        guard root.keys.filter({ knownThemeKeys.contains($0) }).count >= 3 else {
            throw error("THEME_IMPORT_INVALID")
        }
        try validateStrictTheme(root)
        let legacy = try CappedJSON.decode(ThemeConfig.self, from: data, maxDepth: maxImportDepth)
        return (sanitizedTheme(legacy, mode: .externalImport,
                               keepPersonaName: currentTheme.customPersonaName), nil)
    }
}
