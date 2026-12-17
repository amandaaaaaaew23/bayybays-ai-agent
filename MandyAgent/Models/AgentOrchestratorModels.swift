import Foundation

// MARK: - 1. Intent Tugas vs Obrolan Ringan

enum AgentTaskIntent: Equatable {
    case casualChat
    case actionTask(domains: Set<String>)

    var isActionTask: Bool {
        if case .actionTask = self { return true }
        return false
    }

    var domainsList: [String] {
        switch self {
        case .casualChat:
            return []
        case .actionTask(let set):
            return Array(set).sorted()
        }
    }
}

// MARK: - 2. Model Rencana Todo Agent & State Eksekusi (Planner-Executor-Verifier)

enum AgentTodoStatus: String, Codable, CaseIterable, Equatable {
    case pending = "pending"
    case inProgress = "in_progress"
    case done = "done"
    case blocked = "blocked"
    case cancelled = "cancelled"

    var label: String {
        switch self {
        case .pending: return "Menunggu"
        case .inProgress: return "Dikerjakan"
        case .done: return "Selesai"
        case .blocked: return "Butuh User"
        case .cancelled: return "Dibatalkan"
        }
    }

    var icon: String {
        switch self {
        case .pending: return "circle"
        case .inProgress: return "arrow.triangle.2.circlepath.circle.fill"
        case .done: return "checkmark.circle.fill"
        case .blocked: return "hand.raised.circle.fill"
        case .cancelled: return "xmark.circle"
        }
    }
}

struct AgentTodoItem: Identifiable, Codable, Equatable {
    var id: String
    var title: String
    var status: AgentTodoStatus
    var note: String
    var evidence: String
    var updatedAt: Date

    init(
        id: String,
        title: String,
        status: AgentTodoStatus = .pending,
        note: String = "",
        evidence: String = "",
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.title = title
        self.status = status
        self.note = note
        self.evidence = evidence
        self.updatedAt = updatedAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? "t1"
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? "Langkah tugas"
        status = try c.decodeIfPresent(AgentTodoStatus.self, forKey: .status) ?? .pending
        note = try c.decodeIfPresent(String.self, forKey: .note) ?? ""
        evidence = try c.decodeIfPresent(String.self, forKey: .evidence) ?? ""
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
    }
}

struct AgentRunState: Identifiable, Codable, Equatable {
    var id: UUID { runID }
    var runID: UUID
    var chatID: UUID
    var goal: String
    var isActionTask: Bool
    var taskDomains: [String]
    var todos: [AgentTodoItem]
    var workingNotes: [String]
    var evidenceItems: [String]
    var iteration: Int
    var maxIterations: Int
    var executedToolCount: Int
    var noToolRejectionCount: Int
    var prematureGiveUpCount: Int
    var handoffRejectionCount: Int
    var discussionSendCount: Int
    var fallbackParseCount: Int
    var lastActionHashes: [String]
    var consecutiveNoChangeActions: Int
    var isWaitingUserTakeover: Bool
    var takeoverReason: String
    var isCompleted: Bool
    var wasInterruptedInBackground: Bool
    var startedAt: Date
    var updatedAt: Date

    init(
        runID: UUID = UUID(),
        chatID: UUID,
        goal: String,
        isActionTask: Bool,
        taskDomains: [String] = [],
        todos: [AgentTodoItem] = [],
        maxIterations: Int = 25
    ) {
        self.runID = runID
        self.chatID = chatID
        self.goal = goal
        self.isActionTask = isActionTask
        self.taskDomains = taskDomains
        self.todos = todos
        self.workingNotes = []
        self.evidenceItems = []
        self.iteration = 0
        self.maxIterations = max(maxIterations, 1)
        self.executedToolCount = 0
        self.noToolRejectionCount = 0
        self.prematureGiveUpCount = 0
        self.handoffRejectionCount = 0
        self.discussionSendCount = 0
        self.fallbackParseCount = 0
        self.lastActionHashes = []
        self.consecutiveNoChangeActions = 0
        self.isWaitingUserTakeover = false
        self.takeoverReason = ""
        self.isCompleted = false
        self.wasInterruptedInBackground = false
        self.startedAt = Date()
        self.updatedAt = Date()
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        runID = try c.decodeIfPresent(UUID.self, forKey: .runID) ?? UUID()
        chatID = try c.decodeIfPresent(UUID.self, forKey: .chatID) ?? UUID()
        goal = try c.decodeIfPresent(String.self, forKey: .goal) ?? ""
        isActionTask = try c.decodeIfPresent(Bool.self, forKey: .isActionTask) ?? true
        taskDomains = try c.decodeIfPresent([String].self, forKey: .taskDomains) ?? []
        todos = try c.decodeIfPresent([AgentTodoItem].self, forKey: .todos) ?? []
        workingNotes = try c.decodeIfPresent([String].self, forKey: .workingNotes) ?? []
        evidenceItems = try c.decodeIfPresent([String].self, forKey: .evidenceItems) ?? []
        iteration = try c.decodeIfPresent(Int.self, forKey: .iteration) ?? 0
        maxIterations = try c.decodeIfPresent(Int.self, forKey: .maxIterations) ?? 25
        executedToolCount = try c.decodeIfPresent(Int.self, forKey: .executedToolCount) ?? 0
        noToolRejectionCount = try c.decodeIfPresent(Int.self, forKey: .noToolRejectionCount) ?? 0
        prematureGiveUpCount = try c.decodeIfPresent(Int.self, forKey: .prematureGiveUpCount) ?? 0
        handoffRejectionCount = try c.decodeIfPresent(Int.self, forKey: .handoffRejectionCount) ?? 0
        discussionSendCount = try c.decodeIfPresent(Int.self, forKey: .discussionSendCount) ?? 0
        fallbackParseCount = try c.decodeIfPresent(Int.self, forKey: .fallbackParseCount) ?? 0
        lastActionHashes = try c.decodeIfPresent([String].self, forKey: .lastActionHashes) ?? []
        consecutiveNoChangeActions = try c.decodeIfPresent(Int.self, forKey: .consecutiveNoChangeActions) ?? 0
        isWaitingUserTakeover = try c.decodeIfPresent(Bool.self, forKey: .isWaitingUserTakeover) ?? false
        takeoverReason = try c.decodeIfPresent(String.self, forKey: .takeoverReason) ?? ""
        isCompleted = try c.decodeIfPresent(Bool.self, forKey: .isCompleted) ?? false
        wasInterruptedInBackground = try c.decodeIfPresent(Bool.self, forKey: .wasInterruptedInBackground) ?? false
        startedAt = try c.decodeIfPresent(Date.self, forKey: .startedAt) ?? Date()
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
    }

    var completedTodoCount: Int {
        todos.filter { $0.status == .done }.count
    }

    var activeValidTodoCount: Int {
        todos.filter { $0.status != .cancelled }.count
    }

    var currentActiveTodo: AgentTodoItem? {
        todos.first(where: { $0.status == .inProgress })
            ?? todos.first(where: { $0.status == .blocked })
            ?? todos.first(where: { $0.status == .pending })
    }

    var hasPendingOrInProgressTodos: Bool {
        todos.contains { $0.status == .pending || $0.status == .inProgress }
    }

    var progressFraction: Double {
        let total = activeValidTodoCount
        guard total > 0 else { return isCompleted ? 1.0 : 0.0 }
        return min(max(Double(completedTodoCount) / Double(total), 0.0), 1.0)
    }

    /// Ringkasan 1 baris halus untuk indikator progres di chat utama
    var compactProgressLabel: String? {
        if isWaitingUserTakeover {
            return takeoverReason.isEmpty ? "Menunggu Ambil Alih user…" : takeoverReason
        }
        let total = activeValidTodoCount
        guard total > 0 else { return nil }
        let done = completedTodoCount
        if let active = currentActiveTodo {
            let stepIndex = min(done + 1, total)
            let shortTitle = String(active.title.prefix(42))
            return "Langkah \(stepIndex)/\(total) · \(shortTitle)"
        }
        return "Selesai \(done)/\(total) langkah"
    }

    mutating func appendWorkingNote(_ note: String) {
        let clean = String(note.trimmingCharacters(in: .whitespacesAndNewlines).prefix(140))
        guard !clean.isEmpty else { return }
        if !workingNotes.contains(clean) {
            workingNotes.append(clean)
            if workingNotes.count > 8 {
                workingNotes.removeFirst(workingNotes.count - 8)
            }
        }
        updatedAt = Date()
    }

    mutating func appendEvidence(_ item: String) {
        let clean = String(item.trimmingCharacters(in: .whitespacesAndNewlines).prefix(200))
        guard !clean.isEmpty else { return }
        if !evidenceItems.contains(clean) {
            evidenceItems.append(clean)
            if evidenceItems.count > 14 {
                evidenceItems.removeFirst(evidenceItems.count - 14)
            }
        }
        updatedAt = Date()
    }
}

// MARK: - 3. Multi-Pesan Antrean & Steering (Muse-Style)

enum QueuedMessageMode: String, Codable, CaseIterable, Equatable {
    case steer = "steer"
    case followUp = "follow_up"

    var badgeLabel: String {
        switch self {
        case .steer: return "Arahkan"
        case .followUp: return "Setelah ini"
        }
    }

    var icon: String {
        switch self {
        case .steer: return "arrow.triangle.branch"
        case .followUp: return "clock.arrow.circlepath"
        }
    }
}

struct QueuedUserMessage: Identifiable, Codable, Equatable {
    var id: UUID
    var chatID: UUID
    var text: String
    var attachments: [Attachment]
    var createdAt: Date
    var mode: QueuedMessageMode

    init(
        id: UUID = UUID(),
        chatID: UUID,
        text: String,
        attachments: [Attachment] = [],
        createdAt: Date = Date(),
        mode: QueuedMessageMode = .steer
    ) {
        self.id = id
        self.chatID = chatID
        self.text = text
        self.attachments = attachments
        self.createdAt = createdAt
        self.mode = mode
    }
}
