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
        status = c.ronde31Enum(AgentTodoStatus.self, forKey: .status, default: .pending)
        note = try c.decodeIfPresent(String.self, forKey: .note) ?? ""
        evidence = try c.decodeIfPresent(String.self, forKey: .evidence) ?? ""
        updatedAt = c.ronde31Date(forKey: .updatedAt, default: Date())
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
        todos = c.ronde31LossyArray(AgentTodoItem.self, forKey: .todos, default: [])
        workingNotes = try c.decodeIfPresent([String].self, forKey: .workingNotes) ?? []
        evidenceItems = try c.decodeIfPresent([String].self, forKey: .evidenceItems) ?? []
        iteration = c.ronde31Int(forKey: .iteration, default: 0, range: 0...100000)
        maxIterations = c.ronde31Int(forKey: .maxIterations, default: 25, range: 1...100000)
        executedToolCount = c.ronde31Int(forKey: .executedToolCount, default: 0, range: 0...100000)
        noToolRejectionCount = c.ronde31Int(forKey: .noToolRejectionCount, default: 0, range: 0...100000)
        prematureGiveUpCount = c.ronde31Int(forKey: .prematureGiveUpCount, default: 0, range: 0...100000)
        handoffRejectionCount = c.ronde31Int(forKey: .handoffRejectionCount, default: 0, range: 0...100000)
        discussionSendCount = c.ronde31Int(forKey: .discussionSendCount, default: 0, range: 0...100000)
        fallbackParseCount = c.ronde31Int(forKey: .fallbackParseCount, default: 0, range: 0...100000)
        lastActionHashes = try c.decodeIfPresent([String].self, forKey: .lastActionHashes) ?? []
        consecutiveNoChangeActions = c.ronde31Int(forKey: .consecutiveNoChangeActions, default: 0, range: 0...100000)
        isWaitingUserTakeover = try c.decodeIfPresent(Bool.self, forKey: .isWaitingUserTakeover) ?? false
        takeoverReason = try c.decodeIfPresent(String.self, forKey: .takeoverReason) ?? ""
        isCompleted = try c.decodeIfPresent(Bool.self, forKey: .isCompleted) ?? false
        wasInterruptedInBackground = try c.decodeIfPresent(Bool.self, forKey: .wasInterruptedInBackground) ?? false
        startedAt = c.ronde31Date(forKey: .startedAt, default: Date())
        updatedAt = c.ronde31Date(forKey: .updatedAt, default: startedAt)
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
    // ronde31-queued-mode-unknown-steer-tolerant
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decodeIfPresent(UUID.self, forKey: .id)) ?? nil ?? UUID()
        chatID = (try? c.decodeIfPresent(UUID.self, forKey: .chatID)) ?? nil ?? UUID()
        text = (try? c.decodeIfPresent(String.self, forKey: .text)) ?? nil ?? ""
        attachments = c.ronde31LossyArray(Attachment.self, forKey: .attachments, default: [])
        createdAt = c.ronde31Date(forKey: .createdAt, default: Date())
        mode = c.ronde31Enum(QueuedMessageMode.self, forKey: .mode, default: .steer)
    }
}
