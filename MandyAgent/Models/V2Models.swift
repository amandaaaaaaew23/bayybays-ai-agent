import Foundation
import SwiftUI
import UIKit

// MARK: - 1. Model Gratis & Preset Free-Key

struct FreeModelCandidate: Identifiable, Codable, Equatable {
    var id: String
    var providerName: String
    var baseURL: String
    var model: String
    var shortName: String
    var supportsVision: Bool = false
    var supportsTools: Bool = true
    var isZeroRetention: Bool = false
    var requiresDummyAuth: Bool = false
    var enabled: Bool = true

    init(id: String? = nil, providerName: String, baseURL: String, model: String, shortName: String,
         supportsVision: Bool = false, supportsTools: Bool = true, isZeroRetention: Bool = false,
         requiresDummyAuth: Bool = false, enabled: Bool = true) {
        self.id = id ?? "\(providerName.lowercased()):\(model)"
        self.providerName = providerName
        self.baseURL = baseURL
        self.model = model
        self.shortName = shortName
        self.supportsVision = supportsVision
        self.supportsTools = supportsTools
        self.isZeroRetention = isZeroRetention
        self.requiresDummyAuth = requiresDummyAuth
        self.enabled = enabled
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let provider = try c.decodeIfPresent(String.self, forKey: .providerName) ?? "Kilo"
        let mdl = try c.decodeIfPresent(String.self, forKey: .model) ?? "nvidia/nemotron-3-ultra-550b-a55b:free"
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? "\(provider.lowercased()):\(mdl)"
        providerName = provider
        baseURL = try c.decodeIfPresent(String.self, forKey: .baseURL) ?? "https://api.kilo.ai/api/gateway/v1"
        model = mdl
        shortName = try c.decodeIfPresent(String.self, forKey: .shortName) ?? mdl
        supportsVision = try c.decodeIfPresent(Bool.self, forKey: .supportsVision) ?? false
        supportsTools = try c.decodeIfPresent(Bool.self, forKey: .supportsTools) ?? true
        isZeroRetention = try c.decodeIfPresent(Bool.self, forKey: .isZeroRetention) ?? false
        requiresDummyAuth = try c.decodeIfPresent(Bool.self, forKey: .requiresDummyAuth) ?? false
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
    }

    static var defaults: [FreeModelCandidate] {
        let kiloURL = "https://api.kilo.ai/api/gateway/v1"
        let ovhURL = "https://oai.endpoints.kepler.ai.cloud.ovh.net/v1"
        let llm7URL = "https://api.llm7.io/v1"
        return [
            FreeModelCandidate(
                id: "kilo:nemotron-550b",
                providerName: "Kilo",
                baseURL: kiloURL,
                model: "nvidia/nemotron-3-ultra-550b-a55b:free",
                shortName: "Nemotron 550B",
                supportsVision: false,
                supportsTools: true,
                isZeroRetention: false
            ),
            FreeModelCandidate(
                id: "kilo:glm-5.3",
                providerName: "Kilo",
                baseURL: kiloURL,
                model: "z-ai/glm-5.3:free",
                shortName: "GLM 5.3",
                supportsVision: false,
                supportsTools: true,
                isZeroRetention: false
            ),
            FreeModelCandidate(
                id: "kilo:nemotron-3.5-vl",
                providerName: "Kilo",
                baseURL: kiloURL,
                model: "nvidia/nemotron-3.5-super-vl:free",
                shortName: "Nemotron 3.5 VL",
                supportsVision: true,
                supportsTools: true,
                isZeroRetention: false
            ),
            FreeModelCandidate(
                id: "kilo:solar-mini-4.5",
                providerName: "Kilo",
                baseURL: kiloURL,
                model: "upstage/solar-mini-4-5-free",
                shortName: "Solar Mini 4.5",
                supportsVision: false,
                supportsTools: true,
                isZeroRetention: false
            ),
            FreeModelCandidate(
                id: "ovh:qwen3.5-397b",
                providerName: "OVH",
                baseURL: ovhURL,
                model: "Qwen3.5-397B-A17B",
                shortName: "Qwen 3.5 397B",
                supportsVision: true,
                supportsTools: true,
                isZeroRetention: true
            ),
            FreeModelCandidate(
                id: "ovh:gpt-oss-120b",
                providerName: "OVH",
                baseURL: ovhURL,
                model: "gpt-oss-120b",
                shortName: "GPT-OSS 120B",
                supportsVision: false,
                supportsTools: true,
                isZeroRetention: true
            ),
            FreeModelCandidate(
                id: "ovh:deepseek-v4.1-flash",
                providerName: "OVH",
                baseURL: ovhURL,
                model: "DeepSeek-V4.1-Flash-1017",
                shortName: "DeepSeek V4.1",
                supportsVision: true,
                supportsTools: true,
                isZeroRetention: true
            ),
            FreeModelCandidate(
                id: "ovh:qwen3.8-27b",
                providerName: "OVH",
                baseURL: ovhURL,
                model: "Qwen3.8-27B",
                shortName: "Qwen 3.8 27B",
                supportsVision: true,
                supportsTools: true,
                isZeroRetention: true
            ),
            FreeModelCandidate(
                id: "llm7:default",
                providerName: "LLM7",
                baseURL: llm7URL,
                model: "default",
                shortName: "LLM7 Cadangan",
                supportsVision: false,
                supportsTools: false,
                isZeroRetention: false,
                requiresDummyAuth: true
            ),
        ]
    }
}

struct FreeKeyPreset: Identifiable {
    let id: String
    let name: String
    let subtitle: String
    let signupURL: String
    let kind: ProviderKind
    let baseURL: String
    let defaultModel: String

    static let all: [FreeKeyPreset] = [
        FreeKeyPreset(
            id: "gemini-aistudio",
            name: "Google Gemini AI Studio",
            subtitle: "Daftar gratis tanpa kartu • Gemini 2.5 Flash / Gemini 4 Hydrogen",
            signupURL: "https://aistudio.google.com/apikey",
            kind: .gemini,
            baseURL: "https://generativelanguage.googleapis.com/v1beta",
            defaultModel: "gemini-2.5-flash"
        ),
        FreeKeyPreset(
            id: "groq-free",
            name: "Groq Cloud (Free Tier)",
            subtitle: "Daftar gratis • Inferensi cepat LPU & Whisper Turbo STT",
            signupURL: "https://console.groq.com/keys",
            kind: .openAI,
            baseURL: "https://api.groq.com/openai/v1",
            defaultModel: "llama-3.3-70b-versatile"
        ),
        FreeKeyPreset(
            id: "openrouter-free",
            name: "OpenRouter (:free)",
            subtitle: "Daftar gratis • Puluhan model berakhiran :free",
            signupURL: "https://openrouter.ai/settings/keys",
            kind: .openAI,
            baseURL: "https://openrouter.ai/api/v1",
            defaultModel: "nvidia/nemotron-3-ultra-550b-a55b:free"
        ),
    ]
}

// MARK: - 2. Full Custom UI (ThemeConfig & Tab Bar)

enum AppTabKind: String, Codable, CaseIterable, Identifiable {
    case chat = "chat"
    case terminal = "terminal"
    case pc = "pc"
    case vm = "vm"
    case browser = "browser"
    case voice = "voice"
    case memory = "memory"
    case jobs = "jobs"
    case settings = "settings"

    var id: String { rawValue }

    /// 4 tab utama Nav Bar Bawah iOS 27++ Liquid Glass
    static let primaryFourTabs: [AppTabKind] = [.chat, .terminal, .pc, .settings]

    var label: String {
        switch self {
        case .chat: return "Chat"
        case .terminal: return "Terminal"
        case .pc: return "PC·VM"
        case .vm: return "VM"
        case .browser: return "Browser"
        case .voice: return "Suara"
        case .memory: return "Memori"
        case .jobs: return "Jobs 24/7"
        case .settings: return "Atur"
        }
    }

    /// Ikon garis simpel premium untuk kapsul Liquid Glass
    var lineIcon: String {
        switch self {
        case .chat: return "bubble.left.and.bubble.right"
        case .terminal: return "terminal"
        case .pc: return "desktopcomputer"
        case .vm: return "server.rack"
        case .browser: return "globe"
        case .voice: return "waveform"
        case .memory: return "brain.head.profile"
        case .jobs: return "clock.badge.checkmark"
        case .settings: return "slider.horizontal.3"
        }
    }

    var icon: String {
        switch self {
        case .chat: return "bubble.left.and.bubble.right.fill"
        case .terminal: return "terminal.fill"
        case .pc: return "desktopcomputer"
        case .vm: return "server.rack"
        case .browser: return "globe"
        case .voice: return "waveform.circle.fill"
        case .memory: return "brain.head.profile"
        case .jobs: return "clock.badge.checkmark"
        case .settings: return "gearshape.fill"
        }
    }
}

struct ThemeConfig: Codable, Equatable {
    // Palet warna hex
    var useCustomColors: Bool = false
    var accentHex: String = "#3B82F6"
    var backgroundHex: String = "#05051A"
    var surfaceHex: String = "#17172B"
    var userBubbleHex: String = "#1E2A4A"
    var assistantBubbleHex: String = "#17172B"
    var textHex: String = "#F3F4F6"
    var mutedTextHex: String = "#9CA3AF"
    var autoContrastText: Bool = true

    // Background mode: solid | gradient | wallpaper
    var backgroundMode: String = "solid"
    var gradientStartHex: String = "#05051A"
    var gradientEndHex: String = "#10102E"
    var gradientAngle: Double = 135
    var wallpaperFileName: String = ""
    var wallpaperBlur: Double = 4
    var wallpaperDim: Double = 0.45

    // Tipografi
    var fontFamily: String = "system"     // system | rounded | serif | mono
    var fontSize: Double = 16             // 12...24
    var fontWeight: String = "regular"    // regular | medium | semibold
    var lineSpacing: Double = 3           // 0...12

    // Geometri bubble
    var bubbleCornerRadius: Double = 20   // 0...28
    var bubbleMaxWidthPercent: Double = 85 // 65...100
    var density: String = "normal"        // compact | normal | relaxed
    var assistantStyle: String = "flat"   // flat | bubble

    // Composer & toolbar & persona custom
    var composerStyle: String = "floating" // floating | docked
    var composerCornerRadius: Double = 24
    var toolbarPosition: String = "top"   // top | bottom
    var customPersonaName: String = ""
    var customAvatarEmoji: String = ""
    var customAvatarImageFileName: String = ""

    // Toggle elemen UI
    var showSuggestionChips: Bool = true
    var showActionBar: Bool = true
    var showTimestamps: Bool = false
    var showToolPillDetail: Bool = true
    var showModelBadge: Bool = true

    // Feel
    var animationsEnabled: Bool = true
    var hapticsEnabled: Bool = true
    var soundEffectsEnabled: Bool = false

    // Tab bar custom
    var tabOrder: [String] = ["chat", "terminal", "pc", "vm", "browser", "settings", "voice", "memory", "jobs"]
    var hiddenTabs: [String] = ["voice", "memory", "jobs"]

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = ThemeConfig()
        useCustomColors = try c.decodeIfPresent(Bool.self, forKey: .useCustomColors) ?? d.useCustomColors
        accentHex = try c.decodeIfPresent(String.self, forKey: .accentHex) ?? d.accentHex
        backgroundHex = try c.decodeIfPresent(String.self, forKey: .backgroundHex) ?? d.backgroundHex
        surfaceHex = try c.decodeIfPresent(String.self, forKey: .surfaceHex) ?? d.surfaceHex
        userBubbleHex = try c.decodeIfPresent(String.self, forKey: .userBubbleHex) ?? d.userBubbleHex
        assistantBubbleHex = try c.decodeIfPresent(String.self, forKey: .assistantBubbleHex) ?? d.assistantBubbleHex
        textHex = try c.decodeIfPresent(String.self, forKey: .textHex) ?? d.textHex
        mutedTextHex = try c.decodeIfPresent(String.self, forKey: .mutedTextHex) ?? d.mutedTextHex
        autoContrastText = try c.decodeIfPresent(Bool.self, forKey: .autoContrastText) ?? d.autoContrastText
        backgroundMode = try c.decodeIfPresent(String.self, forKey: .backgroundMode) ?? d.backgroundMode
        gradientStartHex = try c.decodeIfPresent(String.self, forKey: .gradientStartHex) ?? d.gradientStartHex
        gradientEndHex = try c.decodeIfPresent(String.self, forKey: .gradientEndHex) ?? d.gradientEndHex
        gradientAngle = c.ronde31Double(forKey: .gradientAngle, default: d.gradientAngle, range: 0...360)
        wallpaperFileName = try c.decodeIfPresent(String.self, forKey: .wallpaperFileName) ?? d.wallpaperFileName
        wallpaperBlur = c.ronde31Double(forKey: .wallpaperBlur, default: d.wallpaperBlur, range: 0...50)
        wallpaperDim = c.ronde31Double(forKey: .wallpaperDim, default: d.wallpaperDim, range: 0...1)
        fontFamily = try c.decodeIfPresent(String.self, forKey: .fontFamily) ?? d.fontFamily
        fontSize = c.ronde31Double(forKey: .fontSize, default: d.fontSize, range: 10...32) // ronde31-fontsize-clamp
        fontWeight = try c.decodeIfPresent(String.self, forKey: .fontWeight) ?? d.fontWeight
        lineSpacing = c.ronde31Double(forKey: .lineSpacing, default: d.lineSpacing, range: 0...20)
        bubbleCornerRadius = c.ronde31Double(forKey: .bubbleCornerRadius, default: d.bubbleCornerRadius, range: 0...40)
        bubbleMaxWidthPercent = c.ronde31Double(forKey: .bubbleMaxWidthPercent, default: d.bubbleMaxWidthPercent, range: 50...100)
        density = try c.decodeIfPresent(String.self, forKey: .density) ?? d.density
        assistantStyle = try c.decodeIfPresent(String.self, forKey: .assistantStyle) ?? d.assistantStyle
        composerStyle = try c.decodeIfPresent(String.self, forKey: .composerStyle) ?? d.composerStyle
        composerCornerRadius = c.ronde31Double(forKey: .composerCornerRadius, default: d.composerCornerRadius, range: 0...40)
        toolbarPosition = try c.decodeIfPresent(String.self, forKey: .toolbarPosition) ?? d.toolbarPosition
        customPersonaName = try c.decodeIfPresent(String.self, forKey: .customPersonaName) ?? d.customPersonaName
        customAvatarEmoji = try c.decodeIfPresent(String.self, forKey: .customAvatarEmoji) ?? d.customAvatarEmoji
        customAvatarImageFileName = try c.decodeIfPresent(String.self, forKey: .customAvatarImageFileName) ?? d.customAvatarImageFileName
        showSuggestionChips = try c.decodeIfPresent(Bool.self, forKey: .showSuggestionChips) ?? d.showSuggestionChips
        showActionBar = try c.decodeIfPresent(Bool.self, forKey: .showActionBar) ?? d.showActionBar
        showTimestamps = try c.decodeIfPresent(Bool.self, forKey: .showTimestamps) ?? d.showTimestamps
        showToolPillDetail = try c.decodeIfPresent(Bool.self, forKey: .showToolPillDetail) ?? d.showToolPillDetail
        showModelBadge = try c.decodeIfPresent(Bool.self, forKey: .showModelBadge) ?? d.showModelBadge
        animationsEnabled = try c.decodeIfPresent(Bool.self, forKey: .animationsEnabled) ?? d.animationsEnabled
        hapticsEnabled = try c.decodeIfPresent(Bool.self, forKey: .hapticsEnabled) ?? d.hapticsEnabled
        soundEffectsEnabled = try c.decodeIfPresent(Bool.self, forKey: .soundEffectsEnabled) ?? d.soundEffectsEnabled

        let decodedTabs = try c.decodeIfPresent([String].self, forKey: .tabOrder) ?? d.tabOrder
        var normalizedTabs = decodedTabs.filter { AppTabKind(rawValue: $0) != nil }
        var decodedHidden = try c.decodeIfPresent([String].self, forKey: .hiddenTabs) ?? d.hiddenTabs
        let optionalV3Tabs: Set<String> = ["voice", "memory", "jobs"]
        for kind in AppTabKind.allCases where !normalizedTabs.contains(kind.rawValue) {
            normalizedTabs.append(kind.rawValue)
            if optionalV3Tabs.contains(kind.rawValue) && !decodedHidden.contains(kind.rawValue) {
                decodedHidden.append(kind.rawValue)
            }
        }
        tabOrder = normalizedTabs
        hiddenTabs = decodedHidden
    }

    /// RONDE96_EFFECTIVE_APPEARANCE: gelap/terang EFEKTIF satu sumber
    /// kebenaran. Tema custom/gradien/wallpaper memaksa permukaan chat
    /// gelap/terang apa pun mode sistem; tanpa ini material, nav, sheet,
    /// dan Color.primary mengikuti sistem (terang) sementara chat hitam
    /// (cacat device 21 Des 2026). Luminansi latar tema yang menentukan;
    /// tema adaptif (tanpa custom) mengikuti pilihan appearance/sistem.
    func effectiveIsDark(appearance: String, systemDark: Bool) -> Bool {
        if backgroundMode == "wallpaper" { return true }
        if backgroundMode == "gradient" {
            return ColorHex.relativeLuminance(gradientStartHex) <= 0.179
        }
        if useCustomColors {
            return ColorHex.relativeLuminance(backgroundHex) <= 0.179
        }
        if appearance == "dark" { return true }
        if appearance == "light" { return false }
        return systemDark
    }

    /// Skema paksa untuk preferredColorScheme: tema custom/gradien/
    /// wallpaper selalu eksplisit agar SEMUA permukaan (material, nav,
    /// composer, pill, sheet, Color.primary) sejalan dengan latar chat;
    /// adaptif+system = nil (ikut iOS).
    func forcedColorScheme(appearance: String) -> ColorScheme? {
        if backgroundMode == "wallpaper" || backgroundMode == "gradient"
            || useCustomColors {
            return effectiveIsDark(appearance: appearance,
                                   systemDark: true) ? .dark : .light
        }
        switch appearance {
        case "light": return .light
        case "dark": return .dark
        default: return nil
        }
    }

    var fontDesign: Font.Design {
        switch fontFamily {
        case "rounded": return .rounded
        case "serif": return .serif
        case "mono": return .monospaced
        default: return .default
        }
    }

    var swiftUIFontWeight: Font.Weight {
        switch fontWeight {
        case "medium": return .medium
        case "semibold": return .semibold
        default: return .regular
        }
    }

    var visibleTabs: [AppTabKind] {
        let valid = tabOrder.compactMap { AppTabKind(rawValue: $0) }.filter { !hiddenTabs.contains($0.rawValue) }
        // Pastikan minimal tab Chat tidak pernah hilang total
        if valid.isEmpty { return [.chat, .settings] }
        if !valid.contains(.chat) { return [.chat] + valid }
        return valid
    }

    static var builtInPresets: [SavedThemePreset] {
        var adaptive = ThemeConfig()
        adaptive.useCustomColors = false
        adaptive.accentHex = "#FFFFFF"

        var amoled = ThemeConfig()
        amoled.useCustomColors = true
        amoled.accentHex = "#FFFFFF"
        amoled.backgroundHex = "#000000"
        amoled.surfaceHex = "#121318"
        amoled.userBubbleHex = "#1F222A"
        amoled.assistantBubbleHex = "#121218"
        amoled.textHex = "#FAFAFA"
        amoled.mutedTextHex = "#A1A1AA"
        amoled.backgroundMode = "solid"

        var cyber = ThemeConfig()
        cyber.useCustomColors = true
        cyber.accentHex = "#06B6D4"
        cyber.backgroundHex = "#070B19"
        cyber.surfaceHex = "#0F172A"
        cyber.userBubbleHex = "#0E7490"
        cyber.assistantBubbleHex = "#111C35"
        cyber.textHex = "#ECFEFF"
        cyber.mutedTextHex = "#67E8F9"
        cyber.backgroundMode = "gradient"
        cyber.gradientStartHex = "#050814"
        cyber.gradientEndHex = "#112240"
        cyber.gradientAngle = 140
        cyber.assistantStyle = "bubble"
        cyber.bubbleCornerRadius = 16

        var paper = ThemeConfig()
        paper.useCustomColors = true
        paper.accentHex = "#B45309"
        paper.backgroundHex = "#FAF7F2"
        paper.surfaceHex = "#EFEAE1"
        paper.userBubbleHex = "#FDE68A"
        paper.assistantBubbleHex = "#F3EFE6"
        paper.textHex = "#1F2937"
        paper.mutedTextHex = "#6B7280"
        paper.fontFamily = "serif"
        paper.lineSpacing = 4

        var ocean = ThemeConfig()
        ocean.useCustomColors = true
        ocean.accentHex = "#38BDF8"
        ocean.backgroundHex = "#0B192C"
        ocean.surfaceHex = "#162A45"
        ocean.userBubbleHex = "#0284C7"
        ocean.assistantBubbleHex = "#13263E"
        ocean.textHex = "#F0F9FF"
        ocean.mutedTextHex = "#93C5FD"
        ocean.backgroundMode = "gradient"
        ocean.gradientStartHex = "#081424"
        ocean.gradientEndHex = "#0F3057"
        ocean.fontFamily = "rounded"

        var hacker = ThemeConfig()
        hacker.useCustomColors = true
        hacker.accentHex = "#22C55E"
        hacker.backgroundHex = "#050A06"
        hacker.surfaceHex = "#0B160E"
        hacker.userBubbleHex = "#14532D"
        hacker.assistantBubbleHex = "#0A140D"
        hacker.textHex = "#DCFCE7"
        hacker.mutedTextHex = "#4ADE80"
        hacker.fontFamily = "mono"
        hacker.bubbleCornerRadius = 8
        hacker.composerStyle = "docked"
        hacker.composerCornerRadius = 10

        var hermes = ThemeConfig()
        hermes.useCustomColors = true
        hermes.accentHex = "#3B82F6"
        hermes.backgroundHex = "#05051A"
        hermes.surfaceHex = "#17172B"
        hermes.userBubbleHex = "#23233F"
        hermes.assistantBubbleHex = "#12122A"
        hermes.textHex = "#F5F5FA"
        hermes.mutedTextHex = "#9A9AB0"
        hermes.backgroundMode = "gradient"
        hermes.gradientStartHex = "#04041A"
        hermes.gradientEndHex = "#0D0D33"
        hermes.gradientAngle = 160
        hermes.bubbleCornerRadius = 22
        hermes.composerCornerRadius = 28

        return [
            SavedThemePreset(id: UUID(uuidString: "10000000-0000-0000-0000-000000000007")!, name: "Hermes Navy", theme: hermes),
            SavedThemePreset(id: UUID(uuidString: "10000000-0000-0000-0000-000000000001")!, name: "Muse Adaptive", theme: adaptive),
            SavedThemePreset(id: UUID(uuidString: "10000000-0000-0000-0000-000000000002")!, name: "AMOLED Midnight", theme: amoled),
            SavedThemePreset(id: UUID(uuidString: "10000000-0000-0000-0000-000000000003")!, name: "Cyber Neon", theme: cyber),
            SavedThemePreset(id: UUID(uuidString: "10000000-0000-0000-0000-000000000004")!, name: "Paper Warm", theme: paper),
            SavedThemePreset(id: UUID(uuidString: "10000000-0000-0000-0000-000000000005")!, name: "Ocean Glass", theme: ocean),
            SavedThemePreset(id: UUID(uuidString: "10000000-0000-0000-0000-000000000006")!, name: "Terminal Hacker", theme: hacker),
        ]
    }
}

struct SavedThemePreset: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var name: String
    var theme: ThemeConfig

    init(id: UUID = UUID(), name: String, theme: ThemeConfig) {
        self.id = id
        self.name = name
        self.theme = theme
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "Tema Custom"
        theme = try c.decodeIfPresent(ThemeConfig.self, forKey: .theme) ?? ThemeConfig()
    }
}

enum ColorHex {
    static func parseRGBA(_ hex: String) -> (Double, Double, Double, Double) {
        var clean = hex.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if clean.hasPrefix("#") { clean.removeFirst() }
        if clean.count == 3 {
            let chars = Array(clean)
            clean = "\(chars[0])\(chars[0])\(chars[1])\(chars[1])\(chars[2])\(chars[2])"
        }
        var value: UInt64 = 0
        guard Scanner(string: clean).scanHexInt64(&value) else {
            return (1.0, 1.0, 1.0, 1.0)
        }
        if clean.count == 8 {
            let r = Double((value >> 24) & 0xFF) / 255.0
            let g = Double((value >> 16) & 0xFF) / 255.0
            let b = Double((value >> 8) & 0xFF) / 255.0
            let a = Double(value & 0xFF) / 255.0
            return (r, g, b, a)
        }
        let r = Double((value >> 16) & 0xFF) / 255.0
        let g = Double((value >> 8) & 0xFF) / 255.0
        let b = Double(value & 0xFF) / 255.0
        return (r, g, b, 1.0)
    }

    static func color(_ hex: String) -> Color {
        let (r, g, b, a) = parseRGBA(hex)
        return Color(.sRGB, red: r, green: g, blue: b, opacity: a)
    }

    static func toHex(_ color: Color) -> String {
        let ui = UIColor(color)
        var r: CGFloat = 0
        var g: CGFloat = 0
        var b: CGFloat = 0
        var a: CGFloat = 0
        guard ui.getRed(&r, green: &g, blue: &b, alpha: &a) else { return "#FFFFFF" }
        let ri = Int(round(min(max(r, 0), 1) * 255))
        let gi = Int(round(min(max(g, 0), 1) * 255))
        let bi = Int(round(min(max(b, 0), 1) * 255))
        return String(format: "#%02X%02X%02X", ri, gi, bi)
    }

    static func relativeLuminance(_ hex: String) -> Double {
        let (r, g, b, _) = parseRGBA(hex)
        func lin(_ c: Double) -> Double {
            c <= 0.03928 ? (c / 12.92) : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * lin(r) + 0.7152 * lin(g) + 0.0722 * lin(b)
    }

    static func contrastRatio(_ hex1: String, _ hex2: String) -> Double {
        let l1 = relativeLuminance(hex1)
        let l2 = relativeLuminance(hex2)
        let lighter = max(l1, l2)
        let darker = min(l1, l2)
        return (lighter + 0.05) / (darker + 0.05)
    }

    static func readableTextColor(on bgHex: String, preferredHex: String, autoContrast: Bool) -> Color {
        if !autoContrast { return color(preferredHex) }
        if contrastRatio(bgHex, preferredHex) >= 4.2 {
            return color(preferredHex)
        }
        return relativeLuminance(bgHex) > 0.45 ? Color(white: 0.08) : Color(white: 0.96)
    }
}

// MARK: - 3. Skills Default + Custom

struct AgentSkill: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var name: String
    var emoji: String
    var summary: String
    var instruction: String
    var allowedTools: [String] = []
    var restrictTools: Bool = false
    var isBuiltIn: Bool = false

    init(id: UUID = UUID(), name: String, emoji: String, summary: String = "",
         instruction: String, allowedTools: [String] = [], restrictTools: Bool = false, isBuiltIn: Bool = false) {
        self.id = id
        self.name = name
        self.emoji = emoji
        self.summary = summary
        self.instruction = instruction
        self.allowedTools = allowedTools
        self.restrictTools = restrictTools
        self.isBuiltIn = isBuiltIn
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "Skill"
        emoji = try c.decodeIfPresent(String.self, forKey: .emoji) ?? "⚡️"
        summary = try c.decodeIfPresent(String.self, forKey: .summary) ?? ""
        instruction = try c.decodeIfPresent(String.self, forKey: .instruction) ?? ""
        allowedTools = try c.decodeIfPresent([String].self, forKey: .allowedTools) ?? []
        restrictTools = try c.decodeIfPresent(Bool.self, forKey: .restrictTools) ?? false
        isBuiltIn = try c.decodeIfPresent(Bool.self, forKey: .isBuiltIn) ?? false
    }

    static var defaults: [AgentSkill] {
        [
            AgentSkill(
                id: UUID(uuidString: "20000000-0000-0000-0000-000000000001")!,
                name: "Coding",
                emoji: "💻",
                summary: "Arsitektur bersih, kode lengkap siap compile, tes di shell/JS workspace",
                instruction: """
                [SKILL: CODING]
                Tulis kode produksi lengkap tanpa placeholder malas (jangan tulis '// lanjutkan sendiri'). \
                Utamakan compile-safety, penanganan error deterministik, dan solusi paling sederhana yang benar. \
                Bila relevan, gunakan file_read/file_write, shell_exec, atau js_eval untuk menguji logika di workspace.
                """,
                allowedTools: ["file_list", "file_read", "file_write", "shell_exec", "js_eval", "web_fetch", "pc_exec", "pc_file"],
                restrictTools: false,
                isBuiltIn: true
            ),
            AgentSkill(
                id: UUID(uuidString: "20000000-0000-0000-0000-000000000002")!,
                name: "Riset Web",
                emoji: "🔎",
                summary: "Verifikasi multi-sumber, kutip fakta & URL nyata, anti halusinasi",
                instruction: """
                [SKILL: RISET WEB]
                Lakukan verifikasi fakta memakai web_search dan web_fetch sebelum menyimpulkan. \
                Pisahkan dengan jujur antara fakta terverifikasi dari sumber, inferensi logis, dan hal yang belum pasti. \
                Sertakan tautan URL sumber utama di akhir poin penting.
                """,
                allowedTools: ["web_search", "web_fetch", "browser_open", "browser_navigate", "browser_read_dom", "browser_wait", "browser_find", "browser_click", "browser_type", "browser_select", "browser_fill_form", "browser_scroll", "browser_screenshot", "browser_tabs", "browser_chat_turn", "agent_plan", "get_datetime", "memory"],
                restrictTools: false,
                isBuiltIn: true
            ),
            AgentSkill(
                id: UUID(uuidString: "20000000-0000-0000-0000-000000000003")!,
                name: "Web3 / Airdrop",
                emoji: "🪂",
                summary: "Screening proyek, hitung FDV/gas/ROI, checklist keamanan wallet",
                instruction: """
                [SKILL: WEB3 & AIRDROP]
                Bantu analisis protokol Web3, tugas testnet/mainnet, tokenomics (FDV, circulating supply, vesting), \
                dan efisiensi modal vs biaya gas menggunakan calculator & web_search. \
                ATURAN KEAMANAN MUTLAK: Jangan pernah meminta atau menyimpan seed phrase / private key wallet, \
                dan selalu ingatkan verifikasi domain resmi sebelum tanda tangan transaksi.
                """,
                allowedTools: ["web_search", "web_fetch", "calculator", "reminder_create", "memory"],
                restrictTools: false,
                isBuiltIn: true
            ),
            AgentSkill(
                id: UUID(uuidString: "20000000-0000-0000-0000-000000000004")!,
                name: "Konten / Reels",
                emoji: "🎬",
                summary: "Hook 3 detik tajam, skrip Reels/TikTok/Shorts, ide visual & CTA",
                instruction: """
                [SKILL: KONTEN & REELS]
                Susun naskah video pendek berdaya tahan tonton tinggi: \
                1) Hook visual + kalimat pembuka 3 detik pertama yang memicu rasa ingin tahu, \
                2) Isi padat bernilai tanpa bertele-tele dengan arahan shot/B-roll per kalimat, \
                3) Penutup & CTA natural, lengkap dengan opsi judul dan caption singkat.
                """,
                allowedTools: ["web_search", "file_write", "clipboard_write", "memory"],
                restrictTools: false,
                isBuiltIn: true
            ),
            AgentSkill(
                id: UUID(uuidString: "20000000-0000-0000-0000-000000000005")!,
                name: "Data / Spreadsheet",
                emoji: "📊",
                summary: "Olah CSV/JSON akurat dengan JS/kalkulator, tabel rapi & ekspor file",
                instruction: """
                [SKILL: DATA & SPREADSHEET]
                Jangan pernah menebak hitungan angka secara mental: wajib gunakan calculator atau js_eval untuk agregasi, \
                rata-rata, persentase, dan parsing JSON/CSV. Sajikan ringkasan dalam tabel Markdown rapi \
                dan simpan hasil CSV/JSON bersih ke workspace dengan file_write bila diminta.
                """,
                allowedTools: ["calculator", "js_eval", "shell_exec", "file_list", "file_read", "file_write"],
                restrictTools: false,
                isBuiltIn: true
            ),
            AgentSkill(
                id: UUID(uuidString: "20000000-0000-0000-0000-000000000006")!,
                name: "PC & VM Operator",
                emoji: "🖥️",
                summary: "Operator Ubuntu, Incus KVM/LXC, Docker & sandbox dengan cek aman",
                instruction: """
                [SKILL: PC & VM OPERATOR]
                Kamu mengoperasikan PC Ubuntu jarak jauh dan VM/Container milik user. \
                Selalu cek pc_list dan pc_status terlebih dahulu sebelum menjalankan beban berat. \
                Jelaskan dampak perintah secara singkat sebelum memanggil pc_exec atau vm_action, \
                dan arahkan eksperimen kode berisiko ke vm_sandbox_exec sekali pakai agar host tetap bersih.
                """,
                allowedTools: ["pc_list", "pc_status", "pc_exec", "pc_file", "pc_screenshot", "vm_list", "vm_action", "vm_sandbox_exec"],
                restrictTools: false,
                isBuiltIn: true
            ),
            AgentSkill(
                id: UUID(uuidString: "20000000-0000-0000-0000-000000000007")!,
                name: "Bahasa & Terjemahan",
                emoji: "🌐",
                summary: "Terjemahan alami kontekstual, polesan gaya bahasa & penjelasan nuansa",
                instruction: """
                [SKILL: BAHASA & TERJEMAHAN]
                Terjemahkan secara alami sesuai konteks budaya & teknis (bukan kaku kata-per-kata). \
                Bila relevan, berikan 2 varian: Formal/Profesional dan Kasual/Natural, serta catatan singkat \
                tentang istilah kunci yang dipertahankan.
                """,
                allowedTools: ["clipboard_read", "clipboard_write", "memory"],
                restrictTools: false,
                isBuiltIn: true
            ),
            AgentSkill(
                id: UUID(uuidString: "20000000-0000-0000-0000-000000000008")!,
                name: "Produktivitas",
                emoji: "⚡️",
                summary: "Pecah tugas prioritas, jadwalkan ke Kalender, Reminder & Notifikasi",
                instruction: """
                [SKILL: PRODUKTIVITAS]
                Ubah rencana kabur menjadi daftar aksi konkret berurutan dengan estimasi waktu realistis. \
                Gunakan get_datetime dan calendar_events untuk mengecek jadwal kosong sebelum membuat acara \
                kalender atau reminder baru.
                """,
                allowedTools: ["get_datetime", "calendar_events", "calendar_create", "reminder_create", "notify", "memory"],
                restrictTools: false,
                isBuiltIn: true
            ),
        ]
    }
}

// MARK: - 4. Custom JS Tools (JavaScriptCore)

struct JSToolParam: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var name: String
    var type: String = "string" // string | number | boolean
    var description: String = ""
    var required: Bool = true

    init(id: UUID = UUID(), name: String, type: String = "string", description: String = "", required: Bool = true) {
        self.id = id
        self.name = name
        self.type = type
        self.description = description
        self.required = required
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "arg"
        type = try c.decodeIfPresent(String.self, forKey: .type) ?? "string"
        description = try c.decodeIfPresent(String.self, forKey: .description) ?? ""
        required = try c.decodeIfPresent(Bool.self, forKey: .required) ?? true
    }
}

struct CustomJSTool: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var name: String
    var label: String
    var description: String
    var parameters: [JSToolParam] = []
    var rawSchemaOverride: String = ""
    var code: String
    var enabled: Bool = true
    var requireConfirmation: Bool = true
    var timeoutSeconds: Double = 8
    /// RONDE62_GRANTED_PERMISSIONS: izin bridge yang disetujui saat
    /// install/impor/buat. nil = tool lama/user-authored (fs+http
    /// penuh, label jujur di editor); non-nil ditegakkan runtime.
    var grantedPermissions: MarketplacePermissionManifest? = nil

    init(id: UUID = UUID(), name: String, label: String, description: String,
         parameters: [JSToolParam] = [], rawSchemaOverride: String = "", code: String,
         enabled: Bool = true, requireConfirmation: Bool = true, timeoutSeconds: Double = 8,
         grantedPermissions: MarketplacePermissionManifest? = nil) {
        self.id = id
        self.name = name
        self.label = label
        self.description = description
        self.parameters = parameters
        self.rawSchemaOverride = rawSchemaOverride
        self.code = code
        self.enabled = enabled
        self.requireConfirmation = requireConfirmation
        self.timeoutSeconds = timeoutSeconds
        self.grantedPermissions = grantedPermissions
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "custom_js_tool"
        label = try c.decodeIfPresent(String.self, forKey: .label) ?? name
        description = try c.decodeIfPresent(String.self, forKey: .description) ?? "Tool JavaScript custom"
        parameters = c.ronde31LossyArray(JSToolParam.self, forKey: .parameters, default: [])
        rawSchemaOverride = try c.decodeIfPresent(String.self, forKey: .rawSchemaOverride) ?? ""
        code = try c.decodeIfPresent(String.self, forKey: .code) ?? "return JSON.stringify(args);"
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        requireConfirmation = try c.decodeIfPresent(Bool.self, forKey: .requireConfirmation) ?? true
        timeoutSeconds = c.ronde31Double(forKey: .timeoutSeconds, default: 8, range: 0.5...60) // ronde31-js-timeout-clamp
        grantedPermissions = try c.decodeIfPresent(
            MarketplacePermissionManifest.self, forKey: .grantedPermissions)
    }

    /// RONDE65_EFFECTIVE_PERMISSIONS: izin yang ditegakkan saat
    /// eksekusi = grant tersimpan diiris deteksi kode SAAT INI,
    /// jadi edit kode tidak mewarisi grant lama yang lebih luas.
    /// nil (belum termigrasi) = kosong, bukan penuh.
    var effectivePermissions65: MarketplacePermissionManifest {
        guard let grant65 = grantedPermissions else {
            return MarketplacePermissionManifest()
        }
        let detected65 = MarketplacePackage.detectJSPermissions62(code: code)
        var eff65 = grant65
        eff65.filesystemWorkspace = grant65.filesystemWorkspace
            && detected65.filesystemWorkspace
        eff65.networkHTTP = grant65.networkHTTP && detected65.networkHTTP
        if !eff65.networkHTTP { eff65.networkDomains = [] }
        return eff65
    }

    var sanitizedName: String {
        let lower = name.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let allowed = lower.map { ch -> Character in
            if ch.isLetter || ch.isNumber || ch == "_" { return ch }
            return "_"
        }
        let s = String(allowed).trimmingCharacters(in: CharacterSet(charactersIn: "_"))
        return s.isEmpty ? "custom_js_tool" : s
    }

    var parametersJSON: String {
        let trimmedRaw = rawSchemaOverride.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedRaw.isEmpty,
           let d = trimmedRaw.data(using: .utf8),
           (try? CappedJSON.parseObject(with: d) as? [String: Any]) != nil {
            return trimmedRaw
        }
        var props: [String: Any] = [:]
        var req: [String] = []
        for p in parameters {
            let cleanName = p.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleanName.isEmpty else { continue }
            var field: [String: Any] = ["type": p.type]
            if !p.description.isEmpty { field["description"] = p.description }
            props[cleanName] = field
            if p.required { req.append(cleanName) }
        }
        var schema: [String: Any] = [
            "type": "object",
            "properties": props,
        ]
        if !req.isEmpty { schema["required"] = req }
        let data = (try? JSONSerialization.data(withJSONObject: schema)) ?? Data(#"{"type":"object","properties":{}}"#.utf8)
        return String(decoding: data, as: UTF8.self)
    }

    func toToolSpec() -> ToolSpec {
        ToolSpec(
            name: sanitizedName,
            label: "JS: \(label)",
            description: description,
            parametersJSON: parametersJSON,
            isMutating: requireConfirmation
        )
    }

    static var defaults: [CustomJSTool] {
        [
            CustomJSTool(
                id: UUID(uuidString: "30000000-0000-0000-0000-000000000001")!,
                name: "text_hash_stats",
                label: "Statistik & SHA256 Teks",
                description: "Hitung jumlah kata, baris, karakter, dan hash SHA-256 dari teks menggunakan JavaScriptCore.",
                parameters: [
                    JSToolParam(name: "text", type: "string", description: "Teks yang akan dianalisis", required: true),
                ],
                code: """
                const t = String(args.text || "");
                const words = t.trim() ? t.trim().split(/\\s+/).length : 0;
                const lines = t ? t.split("\\n").length : 0;
                return {
                  chars: t.length,
                  words: words,
                  lines: lines,
                  sha256: crypto.sha256(t)
                };
                """,
                enabled: true,
                requireConfirmation: false,
                timeoutSeconds: 5
            ),
        ]
    }
}

// MARK: - 5. MCP Inbound Server & Relay Config

enum MCPToolPermission: String, Codable, CaseIterable, Identifiable {
    case allow = "allow"
    case confirm = "confirm"
    case deny = "deny"

    var id: String { rawValue }
    var label: String {
        switch self {
        case .allow: return "Bebas"
        case .confirm: return "Konfirmasi"
        case .deny: return "Dilarang"
        }
    }
}

struct MCPServerConfig: Codable, Equatable {
    var enabled: Bool = false
    var port: Int = 8765
    var allowLANAccess: Bool = false // Default ketat 127.0.0.1 loopback; opt-in untuk LAN/Tailscale
    var keepAwake: Bool = true
    var allowedOrigins: String = "" // kosong = hanya non-browser / localhost; isi koma untuk domain custom
    var relayEnabled: Bool = false
    var relayWebSocketURL: String = ""
    var toolPermissions: [String: MCPToolPermission] = MCPServerConfig.defaultPermissions

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = MCPServerConfig()
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? d.enabled
        port = c.ronde31Int(forKey: .port, default: d.port, range: 1024...65535)
        allowLANAccess = try c.decodeIfPresent(Bool.self, forKey: .allowLANAccess) ?? d.allowLANAccess
        keepAwake = try c.decodeIfPresent(Bool.self, forKey: .keepAwake) ?? d.keepAwake
        allowedOrigins = try c.decodeIfPresent(String.self, forKey: .allowedOrigins) ?? d.allowedOrigins
        relayEnabled = try c.decodeIfPresent(Bool.self, forKey: .relayEnabled) ?? d.relayEnabled
        relayWebSocketURL = try c.decodeIfPresent(String.self, forKey: .relayWebSocketURL) ?? d.relayWebSocketURL
        var perms = d.toolPermissions
        // ronde31-mcp-permission-unknown-deny: izin tak dikenal -> deny (fail-closed).
        if let saved = (try? c.decodeIfPresent([String: String].self, forKey: .toolPermissions)) ?? nil {
            for (k, v) in saved { perms[k] = MCPToolPermission(rawValue: v) ?? .deny }
        }
        toolPermissions = perms
    }

    static var defaultPermissions: [String: MCPToolPermission] {
        [
            "get_datetime": .allow,
            "calculator": .allow,
            "device_info": .allow,
            "file_list": .allow,
            "memory_read": .confirm,
            "file_read": .confirm,
            "file_write": .confirm,
            "web_fetch": .confirm,
            "web_search": .confirm,
            "shell_exec": .confirm,
            "js_eval": .confirm,
            "clipboard_read": .confirm,
            "clipboard_write": .confirm,
            "notify": .confirm,
            "location_current": .deny,
            "contacts_search": .deny,
            "calendar_events": .deny,
            "calendar_create": .deny,
            "reminder_create": .deny,
            "open_url": .deny,
            "http_request": .deny,
        ]
    }
}

struct MCPAuditEntry: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var timestamp: Date = Date()
    var source: String
    var toolName: String
    var argsPreview: String
    var decision: String
    var durationMs: Int
    // ronde31-mcp-audit-tolerant-decode
    init(id: UUID = UUID(), timestamp: Date = Date(), source: String, toolName: String,
         argsPreview: String, decision: String, durationMs: Int) {
        self.id = id; self.timestamp = timestamp; self.source = source; self.toolName = toolName
        self.argsPreview = argsPreview; self.decision = decision; self.durationMs = durationMs
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decodeIfPresent(UUID.self, forKey: .id)) ?? nil ?? UUID()
        timestamp = c.ronde31Date(forKey: .timestamp, default: Date())
        source = (try? c.decodeIfPresent(String.self, forKey: .source)) ?? nil ?? ""
        toolName = (try? c.decodeIfPresent(String.self, forKey: .toolName)) ?? nil ?? ""
        argsPreview = (try? c.decodeIfPresent(String.self, forKey: .argsPreview)) ?? nil ?? ""
        decision = (try? c.decodeIfPresent(String.self, forKey: .decision)) ?? nil ?? "deny"
        durationMs = c.ronde31Int(forKey: .durationMs, default: 0, range: 0...86400000)
    }
}

struct MCPPendingApproval: Identifiable {
    let id: UUID = UUID()
    let source: String
    let toolName: String
    let argumentsJSON: String
    let createdAt: Date = Date()
    let expiresAt: Date = Date().addingTimeInterval(60)
}

// MARK: - 6. Remote PC Ubuntu & VM Models

struct PCProfile: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var name: String
    var host: String
    var port: Int = 8788
    var useTLS: Bool = false
    var allowAgentTools: Bool = true
    var keychainAccount: String { "pc-token-\(id.uuidString)" }

    var baseHTTPURL: String {
        let cleanHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        let scheme = useTLS ? "https" : "http"
        return "\(scheme)://\(cleanHost):\(port)"
    }

    var baseWSURL: String {
        let cleanHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        let scheme = useTLS ? "wss" : "ws"
        return "\(scheme)://\(cleanHost):\(port)"
    }

    /// True bila koneksi melewati TLS, localhost, atau jaringan WireGuard Tailscale (100.64.0.0/10 / .ts.net).
    var isSecureOrTailscaleTransport: Bool {
        if useTLS { return true }
        let clean = host.trimmingCharacters(in: CharacterSet(charactersIn: "[] ")).lowercased()
        if clean == "127.0.0.1" || clean == "localhost" || clean == "::1" || clean.hasSuffix(".ts.net") {
            return true
        }
        let parts = clean.split(separator: ".").compactMap { Int($0) }
        if parts.count == 4 && parts[0] == 100 && (64...127).contains(parts[1]) {
            return true
        }
        return false
    }

    init(id: UUID = UUID(), name: String, host: String, port: Int = 8788,
         useTLS: Bool = false, allowAgentTools: Bool = true) {
        self.id = id
        self.name = name
        self.host = host
        self.port = port
        self.useTLS = useTLS
        self.allowAgentTools = allowAgentTools
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "PC Ubuntu"
        host = try c.decodeIfPresent(String.self, forKey: .host) ?? "100.64.0.1"
        port = c.ronde31Int(forKey: .port, default: 8788, range: 1...65535)
        useTLS = try c.decodeIfPresent(Bool.self, forKey: .useTLS) ?? false
        allowAgentTools = try c.decodeIfPresent(Bool.self, forKey: .allowAgentTools) ?? true
    }
}

struct PCProcessInfo: Identifiable, Codable, Equatable {
    var id: String { "\(pid)-\(name)" }
    var pid: Int
    var name: String
    var cpuPercent: Double
    var memPercent: Double
}

struct PCSystemStatus: Codable, Equatable {
    var hostname: String = ""
    var osName: String = ""
    var uptimeSeconds: Int = 0
    var uptimeHuman: String = ""
    var cpuPercent: Double = 0
    var cpuCores: Int = 1
    var ramUsedMB: Int = 0
    var ramTotalMB: Int = 1
    var diskUsedGB: Double = 0
    var diskTotalGB: Double = 1
    var loadAvg: String = ""
    var hasIncus: Bool = false
    var hasDocker: Bool = false
    var hasTmux: Bool = false
    var topProcesses: [PCProcessInfo] = []
}

struct PCFileItem: Identifiable, Codable, Equatable {
    var id: String { path }
    var name: String
    var path: String
    var isDir: Bool
    var size: Int64
    var modifiedAt: String
}

struct VMInstanceInfo: Identifiable, Codable, Equatable {
    var id: String { "\(engine):\(name)" }
    var name: String
    var engine: String          // incus-vm | incus-lxc | docker
    var status: String          // running | stopped | exited | ...
    var ipv4: String
    var image: String
    var cpuLimit: String
    var ramLimit: String
    var diskLimit: String
    var isEphemeral: Bool = false
}

struct VMSnapshotInfo: Identifiable, Codable, Equatable {
    var id: String { name }
    var name: String
    var createdAt: String
}

struct PCCronJob: Identifiable, Codable, Equatable {
    var id: String
    var name: String
    var schedule: String        // "every:30m" atau "daily:08:00"
    var command: String
    var enabled: Bool
    var lastRunAt: String?
    var lastStatus: String?
}

// MARK: - 7. Automation Custom (In-App)

struct AutomationRule: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var name: String
    var enabled: Bool = true
    var triggerKind: String = "interval"   // interval | daily | onLaunch | manual
    var intervalMinutes: Int = 60
    var dailyHour: Int = 8
    var dailyMinute: Int = 0
    var actionKind: String = "agentPrompt" // agentPrompt | shellCommand | jsCode | toolCall
    var toolName: String = "get_datetime"
    var payload: String = ""
    var notifyOnFinish: Bool = true
    var lastRunAt: Date? = nil
    var lastResultSummary: String? = nil
    var wakeGateJS: String = ""
    /// Kapan rule dibuat (ronde 7, guard daily catch-up). Opsional agar
    /// data lama tanpa kunci ini tetap ter-decode (nil = rule lama).
    var createdAt: Date? = nil

    init(id: UUID = UUID(), name: String, enabled: Bool = true, triggerKind: String = "interval",
         intervalMinutes: Int = 60, dailyHour: Int = 8, dailyMinute: Int = 0,
         actionKind: String = "agentPrompt", toolName: String = "get_datetime",
         payload: String = "", notifyOnFinish: Bool = true,
         lastRunAt: Date? = nil, lastResultSummary: String? = nil, wakeGateJS: String = "",
         createdAt: Date? = Date()) {
        self.id = id
        self.name = name
        self.enabled = enabled
        self.triggerKind = triggerKind
        self.intervalMinutes = intervalMinutes
        self.dailyHour = dailyHour
        self.dailyMinute = dailyMinute
        self.actionKind = actionKind
        self.toolName = toolName
        self.payload = payload
        self.notifyOnFinish = notifyOnFinish
        self.lastRunAt = lastRunAt
        self.lastResultSummary = lastResultSummary
        self.wakeGateJS = wakeGateJS
        self.createdAt = createdAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "Automation"
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        triggerKind = try c.decodeIfPresent(String.self, forKey: .triggerKind) ?? "interval"
        intervalMinutes = c.ronde31Int(forKey: .intervalMinutes, default: 60, range: 1...10080) // ronde31-automation-interval-clamp
        dailyHour = c.ronde31Int(forKey: .dailyHour, default: 8, range: 0...23)
        dailyMinute = c.ronde31Int(forKey: .dailyMinute, default: 0, range: 0...59)
        actionKind = try c.decodeIfPresent(String.self, forKey: .actionKind) ?? "agentPrompt"
        toolName = try c.decodeIfPresent(String.self, forKey: .toolName) ?? "get_datetime"
        payload = try c.decodeIfPresent(String.self, forKey: .payload) ?? ""
        notifyOnFinish = try c.decodeIfPresent(Bool.self, forKey: .notifyOnFinish) ?? true
        lastRunAt = c.ronde31Date(forKey: .lastRunAt, default: nil)
        lastResultSummary = try c.decodeIfPresent(String.self, forKey: .lastResultSummary)
        wakeGateJS = try c.decodeIfPresent(String.self, forKey: .wakeGateJS) ?? ""
        createdAt = c.ronde31Date(forKey: .createdAt, default: nil)
    }
}
