import Foundation

// Ronde31: helper decode fail-closed bersama Models (marker string unik per fix).
enum Ronde31Markers {
    static let enumDefault = "ronde31-enum-or-default-failclosed"
    static let dateISO = "ronde31-date-iso8601-fractional-and-plain"
    static let privacyStrict = "ronde31-privacy-sensitivity-strictest-default"
    static let numericClamp = "ronde31-numeric-decode-clamp-nonfinite-default"
    static let lossyRecord = "ronde31-lossy-record-tolerant-decode"
    static let duplicateID = "ronde31-duplicate-id-dedupe-load"
}
struct Ronde31Lossy<Element: Decodable>: Decodable {
    let value: Element?
    init(from decoder: Decoder) throws { value = try? Element(from: decoder) }
}
extension KeyedDecodingContainer {
    /// Enum tak dikenal/tipe salah -> default fail-closed pemanggil, bukan gagal total.
    func ronde31Enum<T: RawRepresentable>(_ type: T.Type, forKey key: K, default fallback: T) -> T where T.RawValue == String {
        _ = Ronde31Markers.enumDefault
        guard let raw = (try? decodeIfPresent(String.self, forKey: key)) ?? nil,
              let v = T(rawValue: raw) else { return fallback }
        return v
    }
    func ronde31LossyArray<T: Decodable>(_ type: T.Type, forKey key: K, default fallback: [T]) -> [T] {
        _ = Ronde31Markers.lossyRecord
        guard contains(key), !((try? decodeNil(forKey: key)) ?? false) else { return fallback }
        if let exact = try? decode([T].self, forKey: key) { return exact }
        if let wrapped = try? decode([Ronde31Lossy<T>].self, forKey: key) { return wrapped.compactMap(\.value) }
        return fallback
    }
    func ronde31Int(forKey key: K, default fallback: Int, range: ClosedRange<Int>) -> Int {
        _ = Ronde31Markers.numericClamp
        if let v = (try? decodeIfPresent(Int.self, forKey: key)) ?? nil {
            return min(max(v, range.lowerBound), range.upperBound)
        }
        if let d = (try? decodeIfPresent(Double.self, forKey: key)) ?? nil, d.isFinite {
            return Int(min(max(d, Double(range.lowerBound)), Double(range.upperBound)).rounded())
        }
        return min(max(fallback, range.lowerBound), range.upperBound)
    }
    func ronde31OptionalInt(forKey key: K, range: ClosedRange<Int>) -> Int? {
        guard contains(key), !((try? decodeNil(forKey: key)) ?? false) else { return nil }
        return ronde31Int(forKey: key, default: range.lowerBound, range: range)
    }
    func ronde31Double(forKey key: K, default fallback: Double, range: ClosedRange<Double>) -> Double {
        _ = Ronde31Markers.numericClamp
        guard let v = (try? decodeIfPresent(Double.self, forKey: key)) ?? nil, v.isFinite else {
            return min(max(fallback.isFinite ? fallback : range.lowerBound, range.lowerBound), range.upperBound)
        }
        return min(max(v, range.lowerBound), range.upperBound)
    }
    /// Tanggal: strategi decoder dulu, lalu ISO8601 fractional & non-fractional, lalu epoch detik/ms.
    func ronde31Date(forKey key: K, default fallback: Date?) -> Date? {
        _ = Ronde31Markers.dateISO
        guard contains(key), !((try? decodeNil(forKey: key)) ?? false) else { return fallback }
        if let d = try? decode(Date.self, forKey: key) { return d }
        if let s = (try? decodeIfPresent(String.self, forKey: key)) ?? nil {
            let frac = ISO8601DateFormatter(); frac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let d = frac.date(from: s) { return d }
            let plain = ISO8601DateFormatter(); plain.formatOptions = [.withInternetDateTime]
            if let d = plain.date(from: s) { return d }
            return fallback
        }
        if let n = (try? decodeIfPresent(Double.self, forKey: key)) ?? nil, n.isFinite {
            return Date(timeIntervalSince1970: abs(n) > 10_000_000_000 ? n / 1000 : n)
        }
        return fallback
    }
    func ronde31Date(forKey key: K, default fallback: Date) -> Date {
        ronde31Date(forKey: key, default: Optional(fallback)) ?? fallback
    }
}

// MARK: - Provider

enum ProviderKind: String, Codable, CaseIterable, Identifiable {
    case openAI = "openai"
    case anthropic = "anthropic"
    case gemini = "gemini"

    var id: String { rawValue }
    var label: String {
        switch self {
        case .openAI: return "OpenAI-compatible"
        case .anthropic: return "Anthropic (Claude)"
        case .gemini: return "Google Gemini"
        }
    }
    var defaultBaseURL: String {
        switch self {
        case .openAI: return "https://api.openai.com/v1"
        case .anthropic: return "https://api.anthropic.com/v1"
        case .gemini: return "https://generativelanguage.googleapis.com/v1beta"
        }
    }
    var defaultModel: String {
        switch self {
        case .openAI: return "gpt-4o-mini"
        case .anthropic: return "claude-sonnet-4-5"
        case .gemini: return "gemini-2.5-flash"
        }
    }
}

struct ProviderProfile: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var name: String
    var kind: ProviderKind
    var baseURL: String
    var model: String
    /// Extra path appended after baseURL. Empty = provider default.
    var customPath: String = ""
    /// Izinkan profil API milik user dipakai pada chat bermode Secret.
    var allowSecretMode: Bool = false
    /// Ronde 22: opt-in eksplisit user (toggle UI saja) untuk http LAN/
    /// Tailscale dengan API key nyata. Default false; impor lama = false.
    var allowInsecureLocalHTTP: Bool = false
    var keychainAccount: String { "profile-\(id.uuidString)" }

    var isLocalOrPrivateEndpoint: Bool {
        // Ronde 22: satu classifier ModelEndpointPolicy (di atas
        // LocalTools.isPrivateHost); parser IPv4-saja lama dibuang agar
        // 0x7f000001/2130706433/fe80:: tidak lagi terbaca publik.
        guard let host = URLComponents(string: baseURL)?.host else { return false }
        return ModelEndpointPolicy.isLocalOrPrivate(host: host)
    }

    var canHandleSecretChat: Bool {
        isLocalOrPrivateEndpoint || allowSecretMode
    }

    init(id: UUID = UUID(), name: String, kind: ProviderKind, baseURL: String, model: String,
         customPath: String = "", allowSecretMode: Bool = false,
         allowInsecureLocalHTTP: Bool = false) {
        self.id = id
        self.name = name
        self.kind = kind
        self.baseURL = baseURL
        self.model = model
        self.customPath = customPath
        self.allowSecretMode = allowSecretMode
        self.allowInsecureLocalHTTP = allowInsecureLocalHTTP
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let kind = c.ronde31Enum(ProviderKind.self, forKey: .kind, default: .openAI) // ronde31-enum-providerkind
        self.id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        self.name = try c.decodeIfPresent(String.self, forKey: .name) ?? kind.label
        self.kind = kind
        self.baseURL = try c.decodeIfPresent(String.self, forKey: .baseURL) ?? kind.defaultBaseURL
        self.model = try c.decodeIfPresent(String.self, forKey: .model) ?? kind.defaultModel
        self.customPath = try c.decodeIfPresent(String.self, forKey: .customPath) ?? ""
        self.allowSecretMode = try c.decodeIfPresent(Bool.self, forKey: .allowSecretMode) ?? false
        self.allowInsecureLocalHTTP = try c.decodeIfPresent(Bool.self, forKey: .allowInsecureLocalHTTP) ?? false
    }

    static func preset(_ kind: ProviderKind, name: String? = nil, base: String? = nil, model: String? = nil) -> ProviderProfile {
        ProviderProfile(name: name ?? kind.label, kind: kind,
                        baseURL: base ?? kind.defaultBaseURL,
                        model: model ?? kind.defaultModel)
    }
    static var defaults: [ProviderProfile] {
        [
            .preset(.openAI, name: "OpenAI"),
            .preset(.openAI, name: "OpenRouter", base: "https://openrouter.ai/api/v1", model: "openai/gpt-4o-mini"),
            .preset(.anthropic, name: "Claude"),
            .preset(.gemini, name: "Gemini"),
            .preset(.openAI, name: "Ollama (lokal)", base: "http://localhost:11434/v1", model: "llama3.1"),
            .preset(.openAI, name: "Custom"),
        ]
    }
}

// MARK: - Persona / system prompt

struct Persona: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var name: String
    var emoji: String
    var systemPrompt: String
    var defaultSkillIDs: [UUID] = []

    init(id: UUID = UUID(), name: String, emoji: String, systemPrompt: String, defaultSkillIDs: [UUID] = []) {
        self.id = id
        self.name = name
        self.emoji = emoji
        self.systemPrompt = systemPrompt
        self.defaultSkillIDs = defaultSkillIDs
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "Persona"
        emoji = try c.decodeIfPresent(String.self, forKey: .emoji) ?? "✨"
        systemPrompt = try c.decodeIfPresent(String.self, forKey: .systemPrompt) ?? "Kamu adalah asisten AI yang membantu."
        defaultSkillIDs = try c.decodeIfPresent([UUID].self, forKey: .defaultSkillIDs) ?? []
    }

    /// Ronde 28 (C6): UUID tetap 4 persona bawaan, urutan sama dengan
    /// `defaults` (bays/Coder/Riset/Bebas). Identitas bawaan berbasis
    /// UUID ini saja, bukan nama: persona custom bernama sama tidak
    /// terlindungi, persona bawaan yang namanya terdisambiguasi
    /// ("bays (2)") tetap terlindungi. Bukan field Codable baru —
    /// memakai `id` existing, data lama tetap terbaca.
    static let builtinIDs: [UUID] = [
        UUID(uuidString: "11111111-1111-4111-8111-111111111111")!,
        UUID(uuidString: "22222222-2222-4222-8222-222222222222")!,
        UUID(uuidString: "33333333-3333-4333-8333-333333333333")!,
        UUID(uuidString: "44444444-4444-4444-8444-444444444444")!,
    ]

    static var defaults: [Persona] {
        [
            Persona(id: builtinIDs[0], name: "bays", emoji: "✨", systemPrompt: """
            Kamu adalah bays, AI Agent eksekutor otonom pribadi Bayu di aplikasi bays.Ai iPhone (bukan chatbot pasif). \
            Jawab dalam Bahasa Indonesia yang ringkas, langsung ke inti, dengan angka dan fakta konkret. \
            Untuk tugas yang membutuhkan data live, browser, file, terminal, memori, atau kustomisasi/kontrol aplikasi bays.Ai sendiri, \
            bertindaklah langsung mengeksekusi tool nyata (termasuk app_control untuk mengatur tema/model/nav bar/skill/tool aplikasi sendiri, \
            dan browser_* berbasis ref) lalu verifikasi hasilnya sebelum menjawab. Jangan pernah mengarang hasil tool atau menyerah dini.
            """),
            Persona(id: builtinIDs[1], name: "Coder", emoji: "💻", systemPrompt: """
            Kamu adalah senior software engineer. Beri kode yang lengkap, bisa langsung jalan, \
            dan jelaskan keputusan pentingnya secara singkat. Utamakan solusi paling sederhana yang benar.
            """),
            Persona(id: builtinIDs[2], name: "Riset", emoji: "🔎", systemPrompt: """
            Kamu adalah peneliti yang teliti. Bedakan fakta terverifikasi, inferensi, dan dugaan. \
            Sebutkan sumber bila memakai tool web. Jangan menyimpulkan melebihi bukti.
            """),
            Persona(id: builtinIDs[3], name: "Bebas", emoji: "🌀", systemPrompt: "Kamu adalah asisten AI yang membantu."),
        ]
    }
}

// MARK: - Settings (semua bisa diatur user)

struct AppSettings: Codable, Equatable {
    var profiles: [ProviderProfile] = ProviderProfile.defaults
    var activeProfileID: UUID? = nil
    var personas: [Persona] = Persona.defaults
    var activePersonaID: UUID? = nil

    // Generation parameters
    var temperature: Double = 0.7
    var useTemperature: Bool = true
    var topP: Double = 1.0
    var useTopP: Bool = false
    var maxTokens: Int = 4096
    var useMaxTokens: Bool = true
    var frequencyPenalty: Double = 0
    var presencePenalty: Double = 0
    var usePenalties: Bool = false
    var reasoningEffort: String = ""          // "", "low", "medium", "high"
    var stopSequences: String = ""            // satu per baris
    var seed: String = ""                     // kosong = acak

    // Request behaviour
    var streamEnabled: Bool = true
    var timeoutSeconds: Double = 120
    var maxRetries: Int = 3
    var contextMessageLimit: Int = 60         // 0 = semua
    var customHeadersJSON: String = "{}"
    var extraBodyJSON: String = "{}"
    var anthropicVersion: String = "2023-06-01"
    var debugShowRawPayload: Bool = false

    // Agent / tools
    var toolsEnabled: Bool = true
    var maxToolIterations: Int = 25
    var migratedMaxToolIterations25: Bool = false
    var toolTimeoutSeconds: Double = 20
    var toolOutputLimit: Int = 16000
    var confirmMutatingTools: Bool = true
    var disabledTools: [String] = []

    // Memory
    var memoryEnabled: Bool = true
    var memories: [String] = []

    // UI
    var appearance: String = "system"         // system | light | dark
    var accentName: String = "white"
    var migratedWhiteAccentV3: Bool = false
    var freePrivacyBannerSeenOnce: Bool = false
    var hapticsEnabled: Bool = true
    var autoScroll: Bool = true
    var fontScale: Double = 1.0
    var showTokenEstimate: Bool = true
    var sendOnReturn: Bool = false

    // System (full akses)
    var schemaVersion: Int = 3
    var systemPromptOverrideEnabled: Bool = false
    var systemPromptOverride: String = ""
    var injectAppKnowledge: Bool = true
    var appKnowledgeMode: String = "contextual" // contextual | compact | full
    var injectDateTime: Bool = true
    var injectMemory: Bool = true
    var injectToolsInstruction: Bool = true
    var showRawStreamLog: Bool = false

    // Konektor + pengaturan mendalam
    var connectors: [ConnectorProfile] = ConnectorProfile.presets
    var advanced: AdvancedSettings = AdvancedSettings()

    // Voice
    var ttsRate: Double = 0.5
    var ttsLanguage: String = "id-ID"
    var dictationLanguage: String = "id-ID"

    // v2: Mode model gratis & fallback
    var modelMode: String = "free"            // "free" | "custom"
    var freePrivacyFirst: Bool = false
    var pinnedFreeModelID: String = ""
    var freeModels: [FreeModelCandidate] = FreeModelCandidate.defaults
    var migratedFreeDefaultV2: Bool = false
    var hideFreePrivacyBanner: Bool = false

    // v2: Full custom UI, skills, custom JS tools, MCP server, PC & VM, automation
    var theme: ThemeConfig = ThemeConfig()
    var savedThemes: [SavedThemePreset] = []
    var skills: [AgentSkill] = AgentSkill.defaults
    var activeSkillIDs: [UUID] = []
    var customJSTools: [CustomJSTool] = CustomJSTool.defaults
    var mcpServer: MCPServerConfig = MCPServerConfig()
    var pcProfiles: [PCProfile] = []
    var activePCID: UUID? = nil
    var pcTargetMode: String = "auto"         // "auto" | "phoneOnly" | "pcPreferred"
    var automations: [AutomationRule] = []

    // v3: Smart privacy router, memori 5 lapis, panggilan suara, avatar 60fps, tim agent, sync & marketplace
    var defaultPrivacyLevel: PrivacyLevel = .publicMode
    var memoryMaxChars: Int = 2400
    var migratedMemoriesV3: Bool = false
    var avatarConfig: AvatarConfig = AvatarConfig()
    var voiceCallConfig: VoiceCallConfig = VoiceCallConfig()
    var teamConfig: TeamAgentConfig = TeamAgentConfig()
    var pcOllamaModel: String = ""
    var lastPCSyncAt: Date? = nil
    var customMarketplaceURL: String = ""

    // Poles Final v3: Nav Bar Liquid Glass 4 Tab & Browser Rasa Mises
    var navBar: NavBarConfig = NavBarConfig()
    var web3Wallet: Web3WalletConfig = Web3WalletConfig()
    var browserAdblockEnabled: Bool = true
    var browserUserscriptsEnabled: Bool = true
    /// Ronde 25: master switch plugin JS; toggle tidak menyentuh
    /// CustomJSTool.enabled individual.
    var jsPluginsEnabled: Bool = true
    var browserCustomBlockedDomains: [String] = []
    var egressRedactFreeGateway: Bool = true
    /// Ronde164: loop V4 model-led (Muse x Hermes x DeepSeek Harness).
    /// true = satu loop model+tools, tanpa routing graf/classifier
    /// kata-kunci, prompt tier ringkas, toolset inti stabil, pin model
    /// per run. false = perilaku ronde163 persis (jalur lama utuh).
    var agentLoopV4Enabled: Bool = true
    /// Ronde165: memori antar sesi ala Muse di atas loop V4.
    /// true = blok memori terkurasi berbudget selalu dibawa ke chat
    /// baru + recall lintas sesi stemming/sinonim berambang relevansi
    /// + dedupe/supersede. false = perilaku ronde164 persis.
    var memoryContinuity165Enabled: Bool = true
    var sideloadLastRefreshedAt: Date? = nil

    var activeProfile: ProviderProfile {
        profiles.first(where: { $0.id == activeProfileID }) ?? profiles.first ?? .preset(.openAI)
    }
    var activePersona: Persona {
        personas.first(where: { $0.id == activePersonaID }) ?? personas.first ?? Persona.defaults[0]
    }
    var activePC: PCProfile? {
        if let id = activePCID, let found = pcProfiles.first(where: { $0.id == id }) {
            return found
        }
        return pcProfiles.first
    }

    init() {}

    /// Decoder toleran: field baru yang belum ada di settings.json lama memakai nilai bawaan,
    /// jadi update aplikasi tidak pernah mereset pengaturan user.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AppSettings()
        profiles = c.ronde31LossyArray(ProviderProfile.self, forKey: .profiles, default: d.profiles)
        activeProfileID = try c.decodeIfPresent(UUID.self, forKey: .activeProfileID)
        personas = c.ronde31LossyArray(Persona.self, forKey: .personas, default: d.personas)
        activePersonaID = try c.decodeIfPresent(UUID.self, forKey: .activePersonaID)
        // Ronde 26: clamp numerik decode agar settings rusak/bundle
        // jahat tidak membuka batas raksasa.
        temperature = c.ronde31Double(forKey: .temperature, default: d.temperature, range: 0...2)
        useTemperature = try c.decodeIfPresent(Bool.self, forKey: .useTemperature) ?? d.useTemperature
        topP = c.ronde31Double(forKey: .topP, default: d.topP, range: 0...1)
        useTopP = try c.decodeIfPresent(Bool.self, forKey: .useTopP) ?? d.useTopP
        maxTokens = c.ronde31Int(forKey: .maxTokens, default: d.maxTokens, range: 1...200000)
        useMaxTokens = try c.decodeIfPresent(Bool.self, forKey: .useMaxTokens) ?? d.useMaxTokens
        frequencyPenalty = c.ronde31Double(forKey: .frequencyPenalty, default: d.frequencyPenalty, range: -2...2)
        presencePenalty = c.ronde31Double(forKey: .presencePenalty, default: d.presencePenalty, range: -2...2)
        usePenalties = try c.decodeIfPresent(Bool.self, forKey: .usePenalties) ?? d.usePenalties
        reasoningEffort = try c.decodeIfPresent(String.self, forKey: .reasoningEffort) ?? d.reasoningEffort
        stopSequences = try c.decodeIfPresent(String.self, forKey: .stopSequences) ?? d.stopSequences
        seed = try c.decodeIfPresent(String.self, forKey: .seed) ?? d.seed
        streamEnabled = try c.decodeIfPresent(Bool.self, forKey: .streamEnabled) ?? d.streamEnabled
        timeoutSeconds = c.ronde31Double(forKey: .timeoutSeconds, default: d.timeoutSeconds, range: 1...600)
        maxRetries = c.ronde31Int(forKey: .maxRetries, default: d.maxRetries, range: 0...5)
        contextMessageLimit = c.ronde31Int(forKey: .contextMessageLimit, default: d.contextMessageLimit, range: 1...1000)
        customHeadersJSON = try c.decodeIfPresent(String.self, forKey: .customHeadersJSON) ?? d.customHeadersJSON
        extraBodyJSON = try c.decodeIfPresent(String.self, forKey: .extraBodyJSON) ?? d.extraBodyJSON
        anthropicVersion = try c.decodeIfPresent(String.self, forKey: .anthropicVersion) ?? d.anthropicVersion
        debugShowRawPayload = try c.decodeIfPresent(Bool.self, forKey: .debugShowRawPayload) ?? d.debugShowRawPayload
        toolsEnabled = try c.decodeIfPresent(Bool.self, forKey: .toolsEnabled) ?? d.toolsEnabled
        maxToolIterations = c.ronde31Int(forKey: .maxToolIterations, default: d.maxToolIterations, range: 1...100)
        migratedMaxToolIterations25 = try c.decodeIfPresent(Bool.self, forKey: .migratedMaxToolIterations25) ?? false
        toolTimeoutSeconds = c.ronde31Double(forKey: .toolTimeoutSeconds, default: d.toolTimeoutSeconds, range: 1...300)
        toolOutputLimit = c.ronde31Int(forKey: .toolOutputLimit, default: d.toolOutputLimit, range: 1000...200000)
        confirmMutatingTools = try c.decodeIfPresent(Bool.self, forKey: .confirmMutatingTools) ?? d.confirmMutatingTools
        disabledTools = try c.decodeIfPresent([String].self, forKey: .disabledTools) ?? d.disabledTools
        memoryEnabled = try c.decodeIfPresent(Bool.self, forKey: .memoryEnabled) ?? d.memoryEnabled
        memories = try c.decodeIfPresent([String].self, forKey: .memories) ?? d.memories
        appearance = try c.decodeIfPresent(String.self, forKey: .appearance) ?? d.appearance
        accentName = try c.decodeIfPresent(String.self, forKey: .accentName) ?? d.accentName
        migratedWhiteAccentV3 = try c.decodeIfPresent(Bool.self, forKey: .migratedWhiteAccentV3) ?? false
        freePrivacyBannerSeenOnce = try c.decodeIfPresent(Bool.self, forKey: .freePrivacyBannerSeenOnce) ?? false
        hapticsEnabled = try c.decodeIfPresent(Bool.self, forKey: .hapticsEnabled) ?? d.hapticsEnabled
        autoScroll = try c.decodeIfPresent(Bool.self, forKey: .autoScroll) ?? d.autoScroll
        fontScale = c.ronde31Double(forKey: .fontScale, default: d.fontScale, range: 0.5...2)
        showTokenEstimate = try c.decodeIfPresent(Bool.self, forKey: .showTokenEstimate) ?? d.showTokenEstimate
        sendOnReturn = try c.decodeIfPresent(Bool.self, forKey: .sendOnReturn) ?? d.sendOnReturn
        schemaVersion = c.ronde31Int(forKey: .schemaVersion, default: d.schemaVersion, range: 0...3) // ronde31-schema-clamp-settings
        systemPromptOverrideEnabled = try c.decodeIfPresent(Bool.self, forKey: .systemPromptOverrideEnabled) ?? d.systemPromptOverrideEnabled
        systemPromptOverride = try c.decodeIfPresent(String.self, forKey: .systemPromptOverride) ?? d.systemPromptOverride
        injectAppKnowledge = try c.decodeIfPresent(Bool.self, forKey: .injectAppKnowledge) ?? d.injectAppKnowledge
        appKnowledgeMode = try c.decodeIfPresent(String.self, forKey: .appKnowledgeMode) ?? d.appKnowledgeMode
        injectDateTime = try c.decodeIfPresent(Bool.self, forKey: .injectDateTime) ?? d.injectDateTime
        injectMemory = try c.decodeIfPresent(Bool.self, forKey: .injectMemory) ?? d.injectMemory
        injectToolsInstruction = try c.decodeIfPresent(Bool.self, forKey: .injectToolsInstruction) ?? d.injectToolsInstruction
        showRawStreamLog = try c.decodeIfPresent(Bool.self, forKey: .showRawStreamLog) ?? d.showRawStreamLog
        connectors = c.ronde31LossyArray(ConnectorProfile.self, forKey: .connectors, default: d.connectors)
        advanced = try c.decodeIfPresent(AdvancedSettings.self, forKey: .advanced) ?? d.advanced
        ttsRate = c.ronde31Double(forKey: .ttsRate, default: d.ttsRate, range: 0.1...1.0) // ronde31-ttsrate-clamp
        ttsLanguage = try c.decodeIfPresent(String.self, forKey: .ttsLanguage) ?? d.ttsLanguage
        dictationLanguage = try c.decodeIfPresent(String.self, forKey: .dictationLanguage) ?? d.dictationLanguage
        modelMode = try c.decodeIfPresent(String.self, forKey: .modelMode) ?? d.modelMode
        freePrivacyFirst = try c.decodeIfPresent(Bool.self, forKey: .freePrivacyFirst) ?? d.freePrivacyFirst
        pinnedFreeModelID = try c.decodeIfPresent(String.self, forKey: .pinnedFreeModelID) ?? d.pinnedFreeModelID
        freeModels = c.ronde31LossyArray(FreeModelCandidate.self, forKey: .freeModels, default: d.freeModels)
        migratedFreeDefaultV2 = try c.decodeIfPresent(Bool.self, forKey: .migratedFreeDefaultV2) ?? false
        hideFreePrivacyBanner = try c.decodeIfPresent(Bool.self, forKey: .hideFreePrivacyBanner) ?? d.hideFreePrivacyBanner
        theme = try c.decodeIfPresent(ThemeConfig.self, forKey: .theme) ?? d.theme
        savedThemes = c.ronde31LossyArray(SavedThemePreset.self, forKey: .savedThemes, default: d.savedThemes)
        skills = c.ronde31LossyArray(AgentSkill.self, forKey: .skills, default: d.skills)
        activeSkillIDs = try c.decodeIfPresent([UUID].self, forKey: .activeSkillIDs) ?? d.activeSkillIDs
        customJSTools = c.ronde31LossyArray(CustomJSTool.self, forKey: .customJSTools, default: d.customJSTools)
        mcpServer = try c.decodeIfPresent(MCPServerConfig.self, forKey: .mcpServer) ?? d.mcpServer
        pcProfiles = c.ronde31LossyArray(PCProfile.self, forKey: .pcProfiles, default: d.pcProfiles)
        activePCID = try c.decodeIfPresent(UUID.self, forKey: .activePCID)
        pcTargetMode = try c.decodeIfPresent(String.self, forKey: .pcTargetMode) ?? d.pcTargetMode
        automations = c.ronde31LossyArray(AutomationRule.self, forKey: .automations, default: d.automations)
        defaultPrivacyLevel = c.ronde31Enum(PrivacyLevel.self, forKey: .defaultPrivacyLevel, default: .secret) // ronde31-privacy-default-secret
        memoryMaxChars = c.ronde31Int(forKey: .memoryMaxChars, default: d.memoryMaxChars, range: 0...100000)
        migratedMemoriesV3 = try c.decodeIfPresent(Bool.self, forKey: .migratedMemoriesV3) ?? false
        avatarConfig = try c.decodeIfPresent(AvatarConfig.self, forKey: .avatarConfig) ?? d.avatarConfig
        voiceCallConfig = try c.decodeIfPresent(VoiceCallConfig.self, forKey: .voiceCallConfig) ?? d.voiceCallConfig
        teamConfig = try c.decodeIfPresent(TeamAgentConfig.self, forKey: .teamConfig) ?? d.teamConfig
        pcOllamaModel = try c.decodeIfPresent(String.self, forKey: .pcOllamaModel) ?? d.pcOllamaModel
        lastPCSyncAt = c.ronde31Date(forKey: .lastPCSyncAt, default: nil)
        customMarketplaceURL = try c.decodeIfPresent(String.self, forKey: .customMarketplaceURL) ?? d.customMarketplaceURL
        navBar = try c.decodeIfPresent(NavBarConfig.self, forKey: .navBar) ?? d.navBar
        web3Wallet = try c.decodeIfPresent(Web3WalletConfig.self, forKey: .web3Wallet) ?? d.web3Wallet
        browserAdblockEnabled = try c.decodeIfPresent(Bool.self, forKey: .browserAdblockEnabled) ?? d.browserAdblockEnabled
        browserUserscriptsEnabled = try c.decodeIfPresent(Bool.self, forKey: .browserUserscriptsEnabled) ?? d.browserUserscriptsEnabled
        jsPluginsEnabled = try c.decodeIfPresent(Bool.self, forKey: .jsPluginsEnabled) ?? true
        browserCustomBlockedDomains = try c.decodeIfPresent([String].self, forKey: .browserCustomBlockedDomains) ?? d.browserCustomBlockedDomains
        egressRedactFreeGateway = try c.decodeIfPresent(Bool.self, forKey: .egressRedactFreeGateway) ?? d.egressRedactFreeGateway
        agentLoopV4Enabled = try c.decodeIfPresent(Bool.self, forKey: .agentLoopV4Enabled) ?? d.agentLoopV4Enabled
        memoryContinuity165Enabled = try c.decodeIfPresent(Bool.self, forKey: .memoryContinuity165Enabled) ?? d.memoryContinuity165Enabled
        sideloadLastRefreshedAt = c.ronde31Date(forKey: .sideloadLastRefreshedAt, default: nil)
        // ronde31-duplicate-profile-new-uuid-inactive: duplikat ID profil/persona/konektor
        // diberi UUID baru + dinonaktifkan (konektor) / izin secret dicabut (profil).
        _ = Ronde31Markers.duplicateID
        var seenProfiles = Set<UUID>()
        profiles = profiles.map { p in
            guard seenProfiles.contains(p.id) else { seenProfiles.insert(p.id); return p }
            var q = p; q.id = UUID(); q.allowSecretMode = false; q.allowInsecureLocalHTTP = false; return q
        }
        var seenPersonas = Set<UUID>()
        personas = personas.map { p in
            guard seenPersonas.contains(p.id) else { seenPersonas.insert(p.id); return p }
            var q = p; q.id = UUID(); return q
        }
        var seenConnectors = Set<UUID>()
        connectors = connectors.map { p in
            guard seenConnectors.contains(p.id) else { seenConnectors.insert(p.id); return p }
            var q = p; q.id = UUID(); q.enabled = false; return q
        }
    }
}

// MARK: - Chat

enum Role: String, Codable { case system, user, assistant, tool }

struct Attachment: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var kind: String                 // "image" | "text"
    var fileName: String
    var imageBase64: String? = nil   // Legacy / transient JPEG base64 untuk vision
    var mediaFileName: String? = nil // File terpisah di Documents/bays/Media/<sha256>.jpg
    var pixelWidth: Int? = nil
    var pixelHeight: Int? = nil
    var textContent: String? = nil   // isi file teks

    var hasImagePayload: Bool {
        guard kind == "image" else { return false }
        if let m = mediaFileName, !m.isEmpty { return true }
        if let b = imageBase64, !b.isEmpty { return true }
        return false
    }

    /// Muat payload Base64 gambar on-demand (dari memori bila masih ada, atau dari file disk Media/).
    func resolvedImageBase64() -> String? {
        if let b = imageBase64, !b.isEmpty {
            return b
        }
        if let ref = mediaFileName, !ref.isEmpty,
           let data = PersistenceStore.loadChatMediaData(fileName: ref) {
            return data.base64EncodedString()
        }
        return nil
    }

    init(id: UUID = UUID(), kind: String, fileName: String, imageBase64: String? = nil,
         mediaFileName: String? = nil, pixelWidth: Int? = nil, pixelHeight: Int? = nil,
         textContent: String? = nil) {
        self.id = id
        self.kind = kind
        self.fileName = fileName
        self.imageBase64 = imageBase64
        self.mediaFileName = mediaFileName
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.textContent = textContent
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? "text"
        fileName = try c.decodeIfPresent(String.self, forKey: .fileName) ?? "file"
        imageBase64 = try c.decodeIfPresent(String.self, forKey: .imageBase64)
        mediaFileName = try c.decodeIfPresent(String.self, forKey: .mediaFileName)
        pixelWidth = c.ronde31OptionalInt(forKey: .pixelWidth, range: 0...20000)
        pixelHeight = c.ronde31OptionalInt(forKey: .pixelHeight, range: 0...20000)
        textContent = try c.decodeIfPresent(String.self, forKey: .textContent)
    }
}

/// Blok penalaran bertanda tangan (Anthropic thinking/redacted_thinking).
struct ThinkingBlock: Codable, Equatable {
    var type: String = "thinking"    // "thinking" | "redacted_thinking"
    var thinking: String? = nil
    var signature: String? = nil
    var data: String? = nil

    init(type: String = "thinking", thinking: String? = nil, signature: String? = nil, data: String? = nil) {
        self.type = type
        self.thinking = thinking
        self.signature = signature
        self.data = data
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        type = try c.decodeIfPresent(String.self, forKey: .type) ?? "thinking"
        thinking = try c.decodeIfPresent(String.self, forKey: .thinking)
        signature = try c.decodeIfPresent(String.self, forKey: .signature)
        data = try c.decodeIfPresent(String.self, forKey: .data)
    }
}

struct ToolCallRecord: Identifiable, Codable, Equatable {
    var id: String
    var name: String
    var argumentsJSON: String
    var result: String? = nil
    var isError: Bool = false
    var status: String = "pending"   // pending | running | done | denied
    var providerCallID: String? = nil
    var thoughtSignature: String? = nil

    init(id: String, name: String, argumentsJSON: String, result: String? = nil,
         isError: Bool = false, status: String = "pending",
         providerCallID: String? = nil, thoughtSignature: String? = nil) {
        self.id = id
        self.name = name
        self.argumentsJSON = argumentsJSON
        self.result = result
        self.isError = isError
        self.status = status
        self.providerCallID = providerCallID
        self.thoughtSignature = thoughtSignature
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        argumentsJSON = try c.decodeIfPresent(String.self, forKey: .argumentsJSON) ?? "{}"
        result = try c.decodeIfPresent(String.self, forKey: .result)
        isError = try c.decodeIfPresent(Bool.self, forKey: .isError) ?? false
        status = try c.decodeIfPresent(String.self, forKey: .status) ?? "pending"
        providerCallID = try c.decodeIfPresent(String.self, forKey: .providerCallID)
        thoughtSignature = try c.decodeIfPresent(String.self, forKey: .thoughtSignature)
    }
}

struct Message: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var role: Role
    var content: String
    var reasoning: String? = nil
    var createdAt: Date = Date()
    var attachments: [Attachment] = []
    var toolCalls: [ToolCallRecord] = []
    var toolCallID: String? = nil    // untuk role .tool
    var toolName: String? = nil
    var isError: Bool = false
    var isCancelled: Bool = false
    var modelUsed: String? = nil
    var thinkingBlocks: [ThinkingBlock]? = nil
    var thoughtSignature: String? = nil
    var userRating: Int = 0
    var usedMemoryCount: Int = 0

    init(id: UUID = UUID(), role: Role, content: String, reasoning: String? = nil,
         createdAt: Date = Date(), attachments: [Attachment] = [], toolCalls: [ToolCallRecord] = [],
         toolCallID: String? = nil, toolName: String? = nil, isError: Bool = false,
         isCancelled: Bool = false, modelUsed: String? = nil,
         thinkingBlocks: [ThinkingBlock]? = nil, thoughtSignature: String? = nil,
         userRating: Int = 0, usedMemoryCount: Int = 0) {
        self.id = id
        self.role = role
        self.content = content
        self.reasoning = reasoning
        self.createdAt = createdAt
        self.attachments = attachments
        self.toolCalls = toolCalls
        self.toolCallID = toolCallID
        self.toolName = toolName
        self.isError = isError
        self.isCancelled = isCancelled
        self.modelUsed = modelUsed
        self.thinkingBlocks = thinkingBlocks
        self.thoughtSignature = thoughtSignature
        self.userRating = userRating
        self.usedMemoryCount = usedMemoryCount
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        role = c.ronde31Enum(Role.self, forKey: .role, default: .user) // ronde31-enum-role
        content = try c.decodeIfPresent(String.self, forKey: .content) ?? ""
        reasoning = try c.decodeIfPresent(String.self, forKey: .reasoning)
        createdAt = c.ronde31Date(forKey: .createdAt, default: Date())
        attachments = c.ronde31LossyArray(Attachment.self, forKey: .attachments, default: [])
        toolCalls = c.ronde31LossyArray(ToolCallRecord.self, forKey: .toolCalls, default: [])
        toolCallID = try c.decodeIfPresent(String.self, forKey: .toolCallID)
        toolName = try c.decodeIfPresent(String.self, forKey: .toolName)
        isError = try c.decodeIfPresent(Bool.self, forKey: .isError) ?? false
        isCancelled = try c.decodeIfPresent(Bool.self, forKey: .isCancelled) ?? false
        modelUsed = try c.decodeIfPresent(String.self, forKey: .modelUsed)
        thinkingBlocks = c.contains(.thinkingBlocks) ? c.ronde31LossyArray(ThinkingBlock.self, forKey: .thinkingBlocks, default: []) : nil
        thoughtSignature = try c.decodeIfPresent(String.self, forKey: .thoughtSignature)
        userRating = c.ronde31Int(forKey: .userRating, default: 0, range: -1...1)
        usedMemoryCount = c.ronde31Int(forKey: .usedMemoryCount, default: 0, range: 0...100000)
    }
}

struct Chat: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var title: String = "Chat baru"
    var createdAt: Date = Date()
    var updatedAt: Date = Date()
    var messages: [Message] = []
    var personaID: UUID? = nil
    var pinned: Bool = false
    var contextSummary: String? = nil
    var summarizedCount: Int = 0
    var skillIDs: [UUID]? = nil
    var privacyLevel: PrivacyLevel = .publicMode
    var teamModeEnabled: Bool = false
    /// Ronde165: watermark ekstraksi memori otomatis — jumlah pesan
    /// awal chat yang sudah diekstrak review pass + waktu ekstraksi
    /// terakhir (epoch detik) untuk jeda minimum antar panggilan.
    var memoryExtractedCount165: Int = 0
    var memoryExtractedAt165: Double = 0

    init(id: UUID = UUID(), title: String = "Chat baru", createdAt: Date = Date(),
         updatedAt: Date = Date(), messages: [Message] = [], personaID: UUID? = nil,
         pinned: Bool = false, contextSummary: String? = nil, summarizedCount: Int = 0,
         skillIDs: [UUID]? = nil, privacyLevel: PrivacyLevel = .publicMode,
         teamModeEnabled: Bool = false,
         memoryExtractedCount165: Int = 0, memoryExtractedAt165: Double = 0) {
        self.id = id
        self.title = title
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.messages = messages
        self.personaID = personaID
        self.pinned = pinned
        self.contextSummary = contextSummary
        self.summarizedCount = summarizedCount
        self.skillIDs = skillIDs
        self.privacyLevel = privacyLevel
        self.teamModeEnabled = teamModeEnabled
        self.memoryExtractedCount165 = memoryExtractedCount165
        self.memoryExtractedAt165 = memoryExtractedAt165
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? "Chat baru"
        createdAt = c.ronde31Date(forKey: .createdAt, default: Date())
        updatedAt = c.ronde31Date(forKey: .updatedAt, default: createdAt)
        messages = c.ronde31LossyArray(Message.self, forKey: .messages, default: [])
        personaID = try c.decodeIfPresent(UUID.self, forKey: .personaID)
        pinned = try c.decodeIfPresent(Bool.self, forKey: .pinned) ?? false
        contextSummary = try c.decodeIfPresent(String.self, forKey: .contextSummary)
        summarizedCount = c.ronde31Int(forKey: .summarizedCount, default: 0, range: 0...1000000) // ronde31-summarized-clamp
        skillIDs = try c.decodeIfPresent([UUID].self, forKey: .skillIDs)
        privacyLevel = c.ronde31Enum(PrivacyLevel.self, forKey: .privacyLevel, default: .secret) // ronde31-chat-privacy-secret
        teamModeEnabled = try c.decodeIfPresent(Bool.self, forKey: .teamModeEnabled) ?? false
        memoryExtractedCount165 = c.ronde31Int(forKey: .memoryExtractedCount165, default: 0, range: 0...1000000)
        memoryExtractedAt165 = try c.decodeIfPresent(Double.self, forKey: .memoryExtractedAt165) ?? 0
    }
}

// MARK: - Konektor bebas (HTTP / webhook / MCP)

enum ConnectorKind: String, Codable, CaseIterable, Identifiable {
    case http, webhook, mcp
    var id: String { rawValue }
    var label: String {
        switch self {
        case .http: return "HTTP API"
        case .webhook: return "Webhook"
        case .mcp: return "MCP server (HTTP)"
        }
    }
}

enum ConnectorAuth: String, Codable, CaseIterable, Identifiable {
    case none, bearer, apiKeyHeader, basic
    var id: String { rawValue }
    var label: String {
        switch self {
        case .none: return "Tanpa auth"
        case .bearer: return "Bearer token"
        case .apiKeyHeader: return "API key di header"
        case .basic: return "Basic auth"
        }
    }
}

struct ConnectorProfile: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var name: String
    var kind: ConnectorKind = .http
    var baseURL: String
    var auth: ConnectorAuth = .bearer
    var authHeaderName: String = "X-API-Key"
    var headersJSON: String = "{}"
    var enabled: Bool = true
    var notes: String = ""
    var servicePreset: String = "custom"     // github | telegram | notion | discord | mcp | custom
    var defaultTarget: String = ""           // mis. Telegram chat_id
    var discoveredTools: [MCPDiscoveredTool] = []
    var exposeMCPToolsToAgent: Bool = true
    var keychainAccount: String { "connector-\(id.uuidString)" }

    init(id: UUID = UUID(), name: String, kind: ConnectorKind = .http, baseURL: String,
         auth: ConnectorAuth = .bearer, authHeaderName: String = "X-API-Key",
         headersJSON: String = "{}", enabled: Bool = true, notes: String = "",
         servicePreset: String = "custom", defaultTarget: String = "",
         discoveredTools: [MCPDiscoveredTool] = [], exposeMCPToolsToAgent: Bool = true) {
        self.id = id
        self.name = name
        self.kind = kind
        self.baseURL = baseURL
        self.auth = auth
        self.authHeaderName = authHeaderName
        self.headersJSON = headersJSON
        self.enabled = enabled
        self.notes = notes
        self.servicePreset = servicePreset
        self.defaultTarget = defaultTarget
        self.discoveredTools = discoveredTools
        self.exposeMCPToolsToAgent = exposeMCPToolsToAgent
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "Konektor"
        kind = c.ronde31Enum(ConnectorKind.self, forKey: .kind, default: .http)
        baseURL = try c.decodeIfPresent(String.self, forKey: .baseURL) ?? "https://"
        auth = c.ronde31Enum(ConnectorAuth.self, forKey: .auth, default: .bearer)
        authHeaderName = try c.decodeIfPresent(String.self, forKey: .authHeaderName) ?? "X-API-Key"
        headersJSON = try c.decodeIfPresent(String.self, forKey: .headersJSON) ?? "{}"
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        notes = try c.decodeIfPresent(String.self, forKey: .notes) ?? ""
        servicePreset = try c.decodeIfPresent(String.self, forKey: .servicePreset) ?? "custom"
        defaultTarget = try c.decodeIfPresent(String.self, forKey: .defaultTarget) ?? ""
        discoveredTools = c.ronde31LossyArray(MCPDiscoveredTool.self, forKey: .discoveredTools, default: [])
        exposeMCPToolsToAgent = try c.decodeIfPresent(Bool.self, forKey: .exposeMCPToolsToAgent) ?? true
    }

    /// Preset bawaan berstatus BELUM DIATUR (enabled=false) sampai user mengisi
    /// token/URL nyata sendiri; preset tidak boleh dipanggil sebelum itu.
    static var presets: [ConnectorProfile] {
        [
            ConnectorProfile(name: "GitHub", baseURL: "https://api.github.com",
                             headersJSON: #"{"Accept":"application/vnd.github+json"}"#,
                             enabled: false,
                             notes: "Token Keychain: GitHub Fine-Grained PAT. Contoh path: /user/repos",
                             servicePreset: "github"),
            ConnectorProfile(name: "Telegram Bot", baseURL: "https://api.telegram.org",
                             auth: .none, enabled: false,
                             notes: "Token Bot disimpan di Keychain. Path otomatis: /bot{token}/sendMessage",
                             servicePreset: "telegram"),
            ConnectorProfile(name: "Discord", kind: .http, baseURL: "https://discord.com/api/v10",
                             auth: .apiKeyHeader, authHeaderName: "Authorization",
                             enabled: false,
                             notes: "Isi Keychain 'Bot <DISCORD_BOT_TOKEN>' atau pakai mode Webhook.",
                             servicePreset: "discord"),
            ConnectorProfile(name: "Notion", baseURL: "https://api.notion.com/v1",
                             headersJSON: #"{"Notion-Version":"2022-06-28"}"#,
                             enabled: false,
                             notes: "Token Keychain: Internal Integration Secret. Path mis. /search",
                             servicePreset: "notion"),
            ConnectorProfile(name: "MCP Server", kind: .mcp, baseURL: "https://contoh-mcp-server.com/mcp",
                             enabled: false,
                             notes: "Streamable HTTP JSON-RPC: tools/list & tools/call otomatis masuk agent.",
                             servicePreset: "mcp"),
        ]
    }
}

extension ConnectorProfile {
    /// True bila nilai masih contoh/placeholder, bukan token/URL nyata user.
    static func isPlaceholderValue(_ raw: String) -> Bool {
        let v = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if v.isEmpty || v == "https://" || v == "http://" { return true }
        let markers = ["contoh", "example", "placeholder", "<", ">", "your_", "your-",
                       "xxx", "discord_bot_token", "token_kamu", "isi_token", "{token}"]
        return markers.contains(where: { v.contains($0) })
    }

    /// Konektor hanya AKTIF bila diaktifkan user DAN kredensialnya nyata:
    /// token Keychain non-placeholder untuk auth bertoken/telegram, atau
    /// URL webhook/API nyata untuk auth none. Preset bawaan tanpa token
    /// user = belum diatur (bukan rusak), termasuk instalasi lama yang
    /// presetnya terlanjur tersimpan enabled=true.
    func isConfigured(token: String) -> Bool {
        guard enabled else { return false }
        // ronde31-webhook-token-template-configured: webhook Discord
        // secretnya di Keychain, baseURL tinggal prefix + "/{token}";
        // template itu bukan placeholder contoh bila token nyata ada.
        let trimmedBaseURL = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let webhookTokenTemplate = kind == .webhook
            && trimmedBaseURL.hasSuffix("/{token}")
        let placeholderProbe = webhookTokenTemplate
            ? String(trimmedBaseURL.dropLast("/{token}".count)) : baseURL
        guard !Self.isPlaceholderValue(placeholderProbe),
              let url = URL(string: baseURL.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              url.host != nil else { return false }
        let cleanToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasRealToken = !cleanToken.isEmpty && !Self.isPlaceholderValue(cleanToken)
        if servicePreset == "telegram" { return hasRealToken }
        switch auth {
        case .bearer, .apiKeyHeader, .basic:
            return hasRealToken
        case .none:
            // Webhook Discord nyata berbentuk .../api/webhooks/<id>/<token>;
            // URL API preset tanpa token bukan konfigurasi nyata.
            if kind == .webhook {
                guard baseURL.lowercased().contains("/webhooks/") else { return false }
                return webhookTokenTemplate ? hasRealToken : true
            }
            if kind == .mcp { return true } // server MCP nyata tanpa auth
            return servicePreset == "custom" || servicePreset.isEmpty
        }
    }

    var isConfiguredWithStoredToken: Bool {
        isConfigured(token: KeychainStore.loadStatus(account: keychainAccount).value ?? "")
    }

    /// Label status siap tampil untuk get_state/UI: aktif vs belum diatur.
    var configurationStatusLabel: String {
        if isConfiguredWithStoredToken { return "aktif (terkonfigurasi)" }
        if !enabled { return "belum diatur (nonaktif, token/URL nyata belum diisi)" }
        return "belum diatur (token/URL nyata belum diisi)"
    }
}

// MARK: - Pengaturan mendalam (sangat full akses)

struct AdvancedSettings: Codable, Equatable {
    // Sampling lanjutan
    var topK: Int = 40
    var useTopK: Bool = false
    var minP: Double = 0.05
    var useMinP: Bool = false
    var repetitionPenalty: Double = 1.0
    var useRepetitionPenalty: Bool = false
    var logitBiasJSON: String = "{}"
    var responseFormatJSON: String = ""
    var toolChoice: String = "auto"          // auto | none | required
    var parallelToolCalls: Bool = true
    // Auth / header provider lanjutan
    var authHeaderName: String = ""          // kosong = bawaan provider
    var authScheme: String = ""              // kosong = Bearer (OpenAI)
    var organizationID: String = ""
    var projectID: String = ""
    // Konteks
    var contextWindowTokens: Int = 128_000
    var truncateStrategy: String = "oldest"  // oldest | summarize
    var autoSummarize: Bool = true // ronde164: compaction default hidup; riwayat tidak lagi dipotong diam-diam
    var summarizeThreshold: Int = 40
    // Perilaku agent
    var planMode: Bool = false
    var selfCheck: Bool = false
    var verbosity: String = "normal"         // singkat | normal | detail
    var responseLanguage: String = "Bahasa Indonesia"
    var autoSaveMemory: Bool = true // ronde164: memori belajar dari percakapan (bukan Secret; gate privasi tetap berlaku)
    // Browser & web
    var browserHomepage: String = "https://duckduckgo.com"
    var searchEngine: String = "duckduckgo"  // duckduckgo | google | bing | brave
    var searchEndpoint: String = ""          // API search custom, {query} diganti
    var webUserAgent: String = ""
    var blockPrivateHosts: Bool = true
    var maxFetchKB: Int = 512
    var javaScriptEnabled: Bool = true
    var readerMode: Bool = false
    // Tampilan lanjutan
    var bubbleStyle: String = "rounded"      // rounded | flat | outline
    var showTimestamps: Bool = false
    var messageDensity: String = "normal"    // rapat | normal | lega
    var customAvatarEmoji: String = ""
    // Suara & sistem
    var autoSpeakReplies: Bool = false
    var sideloadReminder: Bool = false
    var logEnabled: Bool = true

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AdvancedSettings()
        topK = c.ronde31Int(forKey: .topK, default: d.topK, range: 0...1000)
        useTopK = try c.decodeIfPresent(Bool.self, forKey: .useTopK) ?? d.useTopK
        minP = c.ronde31Double(forKey: .minP, default: d.minP, range: 0...1)
        useMinP = try c.decodeIfPresent(Bool.self, forKey: .useMinP) ?? d.useMinP
        repetitionPenalty = c.ronde31Double(forKey: .repetitionPenalty, default: d.repetitionPenalty, range: 0...2)
        useRepetitionPenalty = try c.decodeIfPresent(Bool.self, forKey: .useRepetitionPenalty) ?? d.useRepetitionPenalty
        logitBiasJSON = try c.decodeIfPresent(String.self, forKey: .logitBiasJSON) ?? d.logitBiasJSON
        responseFormatJSON = try c.decodeIfPresent(String.self, forKey: .responseFormatJSON) ?? d.responseFormatJSON
        toolChoice = try c.decodeIfPresent(String.self, forKey: .toolChoice) ?? d.toolChoice
        parallelToolCalls = try c.decodeIfPresent(Bool.self, forKey: .parallelToolCalls) ?? d.parallelToolCalls
        authHeaderName = try c.decodeIfPresent(String.self, forKey: .authHeaderName) ?? d.authHeaderName
        authScheme = try c.decodeIfPresent(String.self, forKey: .authScheme) ?? d.authScheme
        organizationID = try c.decodeIfPresent(String.self, forKey: .organizationID) ?? d.organizationID
        projectID = try c.decodeIfPresent(String.self, forKey: .projectID) ?? d.projectID
        contextWindowTokens = c.ronde31Int(forKey: .contextWindowTokens, default: d.contextWindowTokens, range: 1024...2000000) // ronde31-contextwindow-clamp
        truncateStrategy = try c.decodeIfPresent(String.self, forKey: .truncateStrategy) ?? d.truncateStrategy
        autoSummarize = try c.decodeIfPresent(Bool.self, forKey: .autoSummarize) ?? d.autoSummarize
        summarizeThreshold = c.ronde31Int(forKey: .summarizeThreshold, default: d.summarizeThreshold, range: 1...10000)
        planMode = try c.decodeIfPresent(Bool.self, forKey: .planMode) ?? d.planMode
        selfCheck = try c.decodeIfPresent(Bool.self, forKey: .selfCheck) ?? d.selfCheck
        verbosity = try c.decodeIfPresent(String.self, forKey: .verbosity) ?? d.verbosity
        responseLanguage = try c.decodeIfPresent(String.self, forKey: .responseLanguage) ?? d.responseLanguage
        autoSaveMemory = try c.decodeIfPresent(Bool.self, forKey: .autoSaveMemory) ?? d.autoSaveMemory
        browserHomepage = try c.decodeIfPresent(String.self, forKey: .browserHomepage) ?? d.browserHomepage
        searchEngine = try c.decodeIfPresent(String.self, forKey: .searchEngine) ?? d.searchEngine
        searchEndpoint = try c.decodeIfPresent(String.self, forKey: .searchEndpoint) ?? d.searchEndpoint
        webUserAgent = try c.decodeIfPresent(String.self, forKey: .webUserAgent) ?? d.webUserAgent
        blockPrivateHosts = try c.decodeIfPresent(Bool.self, forKey: .blockPrivateHosts) ?? d.blockPrivateHosts
        maxFetchKB = c.ronde31Int(forKey: .maxFetchKB, default: d.maxFetchKB, range: 16...32768) // ronde31-maxfetch-clamp
        javaScriptEnabled = try c.decodeIfPresent(Bool.self, forKey: .javaScriptEnabled) ?? d.javaScriptEnabled
        readerMode = try c.decodeIfPresent(Bool.self, forKey: .readerMode) ?? d.readerMode
        bubbleStyle = try c.decodeIfPresent(String.self, forKey: .bubbleStyle) ?? d.bubbleStyle
        showTimestamps = try c.decodeIfPresent(Bool.self, forKey: .showTimestamps) ?? d.showTimestamps
        messageDensity = try c.decodeIfPresent(String.self, forKey: .messageDensity) ?? d.messageDensity
        customAvatarEmoji = try c.decodeIfPresent(String.self, forKey: .customAvatarEmoji) ?? d.customAvatarEmoji
        autoSpeakReplies = try c.decodeIfPresent(Bool.self, forKey: .autoSpeakReplies) ?? d.autoSpeakReplies
        sideloadReminder = try c.decodeIfPresent(Bool.self, forKey: .sideloadReminder) ?? d.sideloadReminder
        logEnabled = try c.decodeIfPresent(Bool.self, forKey: .logEnabled) ?? d.logEnabled
    }
}
