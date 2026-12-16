import Foundation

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
    var keychainAccount: String { "profile-\(id.uuidString)" }

    init(id: UUID = UUID(), name: String, kind: ProviderKind, baseURL: String, model: String, customPath: String = "") {
        self.id = id
        self.name = name
        self.kind = kind
        self.baseURL = baseURL
        self.model = model
        self.customPath = customPath
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try c.decodeIfPresent(ProviderKind.self, forKey: .kind) ?? .openAI
        self.id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        self.name = try c.decodeIfPresent(String.self, forKey: .name) ?? kind.label
        self.kind = kind
        self.baseURL = try c.decodeIfPresent(String.self, forKey: .baseURL) ?? kind.defaultBaseURL
        self.model = try c.decodeIfPresent(String.self, forKey: .model) ?? kind.defaultModel
        self.customPath = try c.decodeIfPresent(String.self, forKey: .customPath) ?? ""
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

    init(id: UUID = UUID(), name: String, emoji: String, systemPrompt: String) {
        self.id = id
        self.name = name
        self.emoji = emoji
        self.systemPrompt = systemPrompt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "Persona"
        emoji = try c.decodeIfPresent(String.self, forKey: .emoji) ?? "✨"
        systemPrompt = try c.decodeIfPresent(String.self, forKey: .systemPrompt) ?? "Kamu adalah asisten AI yang membantu."
    }

    static var defaults: [Persona] {
        [
            Persona(name: "Mandy", emoji: "✨", systemPrompt: """
            Kamu adalah Mandy, asisten AI pribadi Bayu. Jawab dalam Bahasa Indonesia yang ringkas, \
            langsung ke inti, dengan angka dan fakta konkret. Kamu boleh memakai tools yang tersedia \
            untuk mengambil data nyata sebelum menjawab. Jangan mengarang: kalau tidak tahu, bilang tidak tahu. \
            Tunjukkan progres dan blokir apa adanya, tanpa basa-basi berlebihan.
            """),
            Persona(name: "Coder", emoji: "💻", systemPrompt: """
            Kamu adalah senior software engineer. Beri kode yang lengkap, bisa langsung jalan, \
            dan jelaskan keputusan pentingnya secara singkat. Utamakan solusi paling sederhana yang benar.
            """),
            Persona(name: "Riset", emoji: "🔎", systemPrompt: """
            Kamu adalah peneliti yang teliti. Bedakan fakta terverifikasi, inferensi, dan dugaan. \
            Sebutkan sumber bila memakai tool web. Jangan menyimpulkan melebihi bukti.
            """),
            Persona(name: "Bebas", emoji: "🌀", systemPrompt: "Kamu adalah asisten AI yang membantu."),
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
    var maxRetries: Int = 1
    var contextMessageLimit: Int = 60         // 0 = semua
    var customHeadersJSON: String = "{}"
    var extraBodyJSON: String = "{}"
    var anthropicVersion: String = "2023-06-01"
    var debugShowRawPayload: Bool = false

    // Agent / tools
    var toolsEnabled: Bool = true
    var maxToolIterations: Int = 6
    var toolTimeoutSeconds: Double = 20
    var toolOutputLimit: Int = 16000
    var confirmMutatingTools: Bool = true
    var disabledTools: [String] = []

    // Memory
    var memoryEnabled: Bool = true
    var memories: [String] = []

    // UI
    var appearance: String = "system"         // system | light | dark
    var accentName: String = "violet"
    var hapticsEnabled: Bool = true
    var autoScroll: Bool = true
    var fontScale: Double = 1.0
    var showTokenEstimate: Bool = true
    var sendOnReturn: Bool = false

    // System (full akses)
    var systemPromptOverrideEnabled: Bool = false
    var systemPromptOverride: String = ""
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

    var activeProfile: ProviderProfile {
        profiles.first(where: { $0.id == activeProfileID }) ?? profiles.first ?? .preset(.openAI)
    }
    var activePersona: Persona {
        personas.first(where: { $0.id == activePersonaID }) ?? personas.first ?? Persona.defaults[0]
    }

    init() {}

    /// Decoder toleran: field baru yang belum ada di settings.json lama memakai nilai bawaan,
    /// jadi update aplikasi tidak pernah mereset pengaturan user.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AppSettings()
        profiles = try c.decodeIfPresent([ProviderProfile].self, forKey: .profiles) ?? d.profiles
        activeProfileID = try c.decodeIfPresent(UUID.self, forKey: .activeProfileID)
        personas = try c.decodeIfPresent([Persona].self, forKey: .personas) ?? d.personas
        activePersonaID = try c.decodeIfPresent(UUID.self, forKey: .activePersonaID)
        temperature = try c.decodeIfPresent(Double.self, forKey: .temperature) ?? d.temperature
        useTemperature = try c.decodeIfPresent(Bool.self, forKey: .useTemperature) ?? d.useTemperature
        topP = try c.decodeIfPresent(Double.self, forKey: .topP) ?? d.topP
        useTopP = try c.decodeIfPresent(Bool.self, forKey: .useTopP) ?? d.useTopP
        maxTokens = try c.decodeIfPresent(Int.self, forKey: .maxTokens) ?? d.maxTokens
        useMaxTokens = try c.decodeIfPresent(Bool.self, forKey: .useMaxTokens) ?? d.useMaxTokens
        frequencyPenalty = try c.decodeIfPresent(Double.self, forKey: .frequencyPenalty) ?? d.frequencyPenalty
        presencePenalty = try c.decodeIfPresent(Double.self, forKey: .presencePenalty) ?? d.presencePenalty
        usePenalties = try c.decodeIfPresent(Bool.self, forKey: .usePenalties) ?? d.usePenalties
        reasoningEffort = try c.decodeIfPresent(String.self, forKey: .reasoningEffort) ?? d.reasoningEffort
        stopSequences = try c.decodeIfPresent(String.self, forKey: .stopSequences) ?? d.stopSequences
        seed = try c.decodeIfPresent(String.self, forKey: .seed) ?? d.seed
        streamEnabled = try c.decodeIfPresent(Bool.self, forKey: .streamEnabled) ?? d.streamEnabled
        timeoutSeconds = try c.decodeIfPresent(Double.self, forKey: .timeoutSeconds) ?? d.timeoutSeconds
        maxRetries = try c.decodeIfPresent(Int.self, forKey: .maxRetries) ?? d.maxRetries
        contextMessageLimit = try c.decodeIfPresent(Int.self, forKey: .contextMessageLimit) ?? d.contextMessageLimit
        customHeadersJSON = try c.decodeIfPresent(String.self, forKey: .customHeadersJSON) ?? d.customHeadersJSON
        extraBodyJSON = try c.decodeIfPresent(String.self, forKey: .extraBodyJSON) ?? d.extraBodyJSON
        anthropicVersion = try c.decodeIfPresent(String.self, forKey: .anthropicVersion) ?? d.anthropicVersion
        debugShowRawPayload = try c.decodeIfPresent(Bool.self, forKey: .debugShowRawPayload) ?? d.debugShowRawPayload
        toolsEnabled = try c.decodeIfPresent(Bool.self, forKey: .toolsEnabled) ?? d.toolsEnabled
        maxToolIterations = try c.decodeIfPresent(Int.self, forKey: .maxToolIterations) ?? d.maxToolIterations
        toolTimeoutSeconds = try c.decodeIfPresent(Double.self, forKey: .toolTimeoutSeconds) ?? d.toolTimeoutSeconds
        toolOutputLimit = try c.decodeIfPresent(Int.self, forKey: .toolOutputLimit) ?? d.toolOutputLimit
        confirmMutatingTools = try c.decodeIfPresent(Bool.self, forKey: .confirmMutatingTools) ?? d.confirmMutatingTools
        disabledTools = try c.decodeIfPresent([String].self, forKey: .disabledTools) ?? d.disabledTools
        memoryEnabled = try c.decodeIfPresent(Bool.self, forKey: .memoryEnabled) ?? d.memoryEnabled
        memories = try c.decodeIfPresent([String].self, forKey: .memories) ?? d.memories
        appearance = try c.decodeIfPresent(String.self, forKey: .appearance) ?? d.appearance
        accentName = try c.decodeIfPresent(String.self, forKey: .accentName) ?? d.accentName
        hapticsEnabled = try c.decodeIfPresent(Bool.self, forKey: .hapticsEnabled) ?? d.hapticsEnabled
        autoScroll = try c.decodeIfPresent(Bool.self, forKey: .autoScroll) ?? d.autoScroll
        fontScale = try c.decodeIfPresent(Double.self, forKey: .fontScale) ?? d.fontScale
        showTokenEstimate = try c.decodeIfPresent(Bool.self, forKey: .showTokenEstimate) ?? d.showTokenEstimate
        sendOnReturn = try c.decodeIfPresent(Bool.self, forKey: .sendOnReturn) ?? d.sendOnReturn
        systemPromptOverrideEnabled = try c.decodeIfPresent(Bool.self, forKey: .systemPromptOverrideEnabled) ?? d.systemPromptOverrideEnabled
        systemPromptOverride = try c.decodeIfPresent(String.self, forKey: .systemPromptOverride) ?? d.systemPromptOverride
        injectDateTime = try c.decodeIfPresent(Bool.self, forKey: .injectDateTime) ?? d.injectDateTime
        injectMemory = try c.decodeIfPresent(Bool.self, forKey: .injectMemory) ?? d.injectMemory
        injectToolsInstruction = try c.decodeIfPresent(Bool.self, forKey: .injectToolsInstruction) ?? d.injectToolsInstruction
        showRawStreamLog = try c.decodeIfPresent(Bool.self, forKey: .showRawStreamLog) ?? d.showRawStreamLog
        connectors = try c.decodeIfPresent([ConnectorProfile].self, forKey: .connectors) ?? d.connectors
        advanced = try c.decodeIfPresent(AdvancedSettings.self, forKey: .advanced) ?? d.advanced
        ttsRate = try c.decodeIfPresent(Double.self, forKey: .ttsRate) ?? d.ttsRate
        ttsLanguage = try c.decodeIfPresent(String.self, forKey: .ttsLanguage) ?? d.ttsLanguage
        dictationLanguage = try c.decodeIfPresent(String.self, forKey: .dictationLanguage) ?? d.dictationLanguage
    }
}

// MARK: - Chat

enum Role: String, Codable { case system, user, assistant, tool }

struct Attachment: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var kind: String                 // "image" | "text"
    var fileName: String
    var imageBase64: String? = nil   // JPEG base64 untuk vision
    var textContent: String? = nil   // isi file teks

    init(id: UUID = UUID(), kind: String, fileName: String, imageBase64: String? = nil, textContent: String? = nil) {
        self.id = id
        self.kind = kind
        self.fileName = fileName
        self.imageBase64 = imageBase64
        self.textContent = textContent
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? "text"
        fileName = try c.decodeIfPresent(String.self, forKey: .fileName) ?? "file"
        imageBase64 = try c.decodeIfPresent(String.self, forKey: .imageBase64)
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

    init(id: UUID = UUID(), role: Role, content: String, reasoning: String? = nil,
         createdAt: Date = Date(), attachments: [Attachment] = [], toolCalls: [ToolCallRecord] = [],
         toolCallID: String? = nil, toolName: String? = nil, isError: Bool = false,
         isCancelled: Bool = false, modelUsed: String? = nil,
         thinkingBlocks: [ThinkingBlock]? = nil, thoughtSignature: String? = nil) {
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
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        role = try c.decodeIfPresent(Role.self, forKey: .role) ?? .user
        content = try c.decodeIfPresent(String.self, forKey: .content) ?? ""
        reasoning = try c.decodeIfPresent(String.self, forKey: .reasoning)
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        attachments = try c.decodeIfPresent([Attachment].self, forKey: .attachments) ?? []
        toolCalls = try c.decodeIfPresent([ToolCallRecord].self, forKey: .toolCalls) ?? []
        toolCallID = try c.decodeIfPresent(String.self, forKey: .toolCallID)
        toolName = try c.decodeIfPresent(String.self, forKey: .toolName)
        isError = try c.decodeIfPresent(Bool.self, forKey: .isError) ?? false
        isCancelled = try c.decodeIfPresent(Bool.self, forKey: .isCancelled) ?? false
        modelUsed = try c.decodeIfPresent(String.self, forKey: .modelUsed)
        thinkingBlocks = try c.decodeIfPresent([ThinkingBlock].self, forKey: .thinkingBlocks)
        thoughtSignature = try c.decodeIfPresent(String.self, forKey: .thoughtSignature)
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

    init(id: UUID = UUID(), title: String = "Chat baru", createdAt: Date = Date(),
         updatedAt: Date = Date(), messages: [Message] = [], personaID: UUID? = nil,
         pinned: Bool = false, contextSummary: String? = nil, summarizedCount: Int = 0) {
        self.id = id
        self.title = title
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.messages = messages
        self.personaID = personaID
        self.pinned = pinned
        self.contextSummary = contextSummary
        self.summarizedCount = summarizedCount
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? "Chat baru"
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
        messages = try c.decodeIfPresent([Message].self, forKey: .messages) ?? []
        personaID = try c.decodeIfPresent(UUID.self, forKey: .personaID)
        pinned = try c.decodeIfPresent(Bool.self, forKey: .pinned) ?? false
        contextSummary = try c.decodeIfPresent(String.self, forKey: .contextSummary)
        summarizedCount = try c.decodeIfPresent(Int.self, forKey: .summarizedCount) ?? 0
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
    var keychainAccount: String { "connector-\(id.uuidString)" }

    init(id: UUID = UUID(), name: String, kind: ConnectorKind = .http, baseURL: String,
         auth: ConnectorAuth = .bearer, authHeaderName: String = "X-API-Key",
         headersJSON: String = "{}", enabled: Bool = true, notes: String = "") {
        self.id = id
        self.name = name
        self.kind = kind
        self.baseURL = baseURL
        self.auth = auth
        self.authHeaderName = authHeaderName
        self.headersJSON = headersJSON
        self.enabled = enabled
        self.notes = notes
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "Konektor"
        kind = try c.decodeIfPresent(ConnectorKind.self, forKey: .kind) ?? .http
        baseURL = try c.decodeIfPresent(String.self, forKey: .baseURL) ?? "https://"
        auth = try c.decodeIfPresent(ConnectorAuth.self, forKey: .auth) ?? .bearer
        authHeaderName = try c.decodeIfPresent(String.self, forKey: .authHeaderName) ?? "X-API-Key"
        headersJSON = try c.decodeIfPresent(String.self, forKey: .headersJSON) ?? "{}"
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        notes = try c.decodeIfPresent(String.self, forKey: .notes) ?? ""
    }

    static var presets: [ConnectorProfile] {
        [
            ConnectorProfile(name: "GitHub", baseURL: "https://api.github.com",
                             notes: "Token: GitHub PAT. Contoh path: /user/repos"),
            ConnectorProfile(name: "Telegram Bot", baseURL: "https://api.telegram.org",
                             auth: .none, notes: "Path: /bot<TOKEN>/sendMessage — token di path."),
            ConnectorProfile(name: "Discord Webhook", kind: .webhook, baseURL: "https://discord.com/api/webhooks",
                             auth: .none, notes: "Path: /<id>/<token>, body {\"content\":\"...\"}"),
            ConnectorProfile(name: "Notion", baseURL: "https://api.notion.com/v1",
                             notes: "Header tambahan: {\"Notion-Version\":\"2022-06-28\"}"),
            ConnectorProfile(name: "MCP Server", kind: .mcp, baseURL: "https://contoh-mcp-server.com/mcp",
                             notes: "JSON-RPC: tools/list dan tools/call lewat tool mcp_call."),
            ConnectorProfile(name: "Custom API", baseURL: "https://api.contoh.com",
                             notes: "API apa pun milikmu."),
        ]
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
    var autoSummarize: Bool = false
    var summarizeThreshold: Int = 40
    // Perilaku agent
    var planMode: Bool = false
    var selfCheck: Bool = false
    var verbosity: String = "normal"         // singkat | normal | detail
    var responseLanguage: String = "Bahasa Indonesia"
    var autoSaveMemory: Bool = false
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
        topK = try c.decodeIfPresent(Int.self, forKey: .topK) ?? d.topK
        useTopK = try c.decodeIfPresent(Bool.self, forKey: .useTopK) ?? d.useTopK
        minP = try c.decodeIfPresent(Double.self, forKey: .minP) ?? d.minP
        useMinP = try c.decodeIfPresent(Bool.self, forKey: .useMinP) ?? d.useMinP
        repetitionPenalty = try c.decodeIfPresent(Double.self, forKey: .repetitionPenalty) ?? d.repetitionPenalty
        useRepetitionPenalty = try c.decodeIfPresent(Bool.self, forKey: .useRepetitionPenalty) ?? d.useRepetitionPenalty
        logitBiasJSON = try c.decodeIfPresent(String.self, forKey: .logitBiasJSON) ?? d.logitBiasJSON
        responseFormatJSON = try c.decodeIfPresent(String.self, forKey: .responseFormatJSON) ?? d.responseFormatJSON
        toolChoice = try c.decodeIfPresent(String.self, forKey: .toolChoice) ?? d.toolChoice
        parallelToolCalls = try c.decodeIfPresent(Bool.self, forKey: .parallelToolCalls) ?? d.parallelToolCalls
        authHeaderName = try c.decodeIfPresent(String.self, forKey: .authHeaderName) ?? d.authHeaderName
        authScheme = try c.decodeIfPresent(String.self, forKey: .authScheme) ?? d.authScheme
        organizationID = try c.decodeIfPresent(String.self, forKey: .organizationID) ?? d.organizationID
        projectID = try c.decodeIfPresent(String.self, forKey: .projectID) ?? d.projectID
        contextWindowTokens = try c.decodeIfPresent(Int.self, forKey: .contextWindowTokens) ?? d.contextWindowTokens
        truncateStrategy = try c.decodeIfPresent(String.self, forKey: .truncateStrategy) ?? d.truncateStrategy
        autoSummarize = try c.decodeIfPresent(Bool.self, forKey: .autoSummarize) ?? d.autoSummarize
        summarizeThreshold = try c.decodeIfPresent(Int.self, forKey: .summarizeThreshold) ?? d.summarizeThreshold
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
        maxFetchKB = try c.decodeIfPresent(Int.self, forKey: .maxFetchKB) ?? d.maxFetchKB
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
