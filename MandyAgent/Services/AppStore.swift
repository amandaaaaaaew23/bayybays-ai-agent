import Foundation
import Observation
import SwiftUI
import UIKit
import UserNotifications

@Observable
@MainActor
final class AppStore {
    var settings: AppSettings {
        didSet { PersistenceStore.saveSettings(settings) }
    }
    var chats: [Chat] = []
    var selectedChatID: UUID?
    var isGenerating = false
    var generatingChatID: UUID?
    var streamingMessageID: UUID?
    var toolStatus: String?
    var lastDebugPayload: String = ""
    var rawStreamLines: [String] = []
    var activityLogs: [String] = []
    var errorBanner: String?
    var composerDraft: String = ""

    /// Dipanggil saat balasan final selesai dan autoSpeakReplies aktif: (teks, bahasa, rate, messageID)
    var onReplyFinished: ((String, String, Double, UUID) -> Void)?

    // Konfirmasi tool mutasi
    var pendingToolConfirmation: ToolCallRecord?
    private var confirmationContinuation: CheckedContinuation<Bool, Never>?

    private var generationTask: Task<Void, Never>?
    private var backgroundTaskID: UIBackgroundTaskIdentifier = .invalid

    init() {
        let loadedSettings = PersistenceStore.loadSettings()
        settings = loadedSettings
        if settings.activeProfileID == nil { settings.activeProfileID = settings.profiles.first?.id }
        if settings.activePersonaID == nil { settings.activePersonaID = settings.personas.first?.id }
        chats = PersistenceStore.loadChats()
        if chats.isEmpty {
            let chat = Chat(personaID: settings.activePersonaID)
            chats = [chat]
            PersistenceStore.saveChat(chat)
        }
        sortChats()
        selectedChatID = chats.first?.id
    }

    var selectedChat: Chat? {
        get { chats.first(where: { $0.id == selectedChatID }) }
        set {
            guard let newValue, let idx = chats.firstIndex(where: { $0.id == newValue.id }) else { return }
            chats[idx] = newValue
        }
    }

    var accentColor: Color {
        switch settings.accentName {
        case "blue": return .blue
        case "green": return .green
        case "orange": return .orange
        case "pink": return .pink
        case "teal": return .teal
        case "red": return .red
        default: return .purple
        }
    }

    var colorScheme: ColorScheme? {
        switch settings.appearance {
        case "light": return .light
        case "dark": return .dark
        default: return nil
        }
    }

    func persona(for chat: Chat?) -> Persona {
        if let pid = chat?.personaID,
           let found = settings.personas.first(where: { $0.id == pid }) {
            return found
        }
        return settings.activePersona
    }

    func displayEmoji(for chat: Chat? = nil) -> String {
        let custom = settings.advanced.customAvatarEmoji.trimmingCharacters(in: .whitespacesAndNewlines)
        if !custom.isEmpty { return custom }
        return persona(for: chat ?? selectedChat).emoji
    }

    func selectPersona(_ personaID: UUID) {
        settings.activePersonaID = personaID
        if let id = selectedChatID {
            mutateChat(id: id) { $0.personaID = personaID }
            persistChat(id: id)
        }
    }

    // MARK: Logging & debug

    func logActivity(_ entry: String) {
        guard settings.advanced.logEnabled else { return }
        let df = DateFormatter()
        df.dateFormat = "HH:mm:ss"
        activityLogs.append("\(df.string(from: Date())) \(entry)")
        if activityLogs.count > 200 {
            activityLogs.removeFirst(activityLogs.count - 200)
        }
    }

    private func appendRawStreamLine(_ line: String) {
        guard settings.showRawStreamLog else { return }
        rawStreamLines.append(line)
        if rawStreamLines.count > 120 {
            rawStreamLines.removeFirst(rawStreamLines.count - 120)
        }
    }

    // MARK: Chat management

    func newChat() {
        let chat = Chat(personaID: settings.activePersonaID)
        chats.insert(chat, at: 0)
        sortChats()
        selectedChatID = chat.id
        PersistenceStore.saveChat(chat)
        haptic()
    }

    func deleteChat(_ chat: Chat) {
        if generatingChatID == chat.id { stopGeneration() }
        chats.removeAll { $0.id == chat.id }
        PersistenceStore.deleteChat(id: chat.id)
        if selectedChatID == chat.id { selectedChatID = chats.first?.id }
        if chats.isEmpty { newChat() }
    }

    func renameChat(_ chat: Chat, title: String) {
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, let idx = chats.firstIndex(where: { $0.id == chat.id }) else { return }
        chats[idx].title = clean
        PersistenceStore.saveChat(chats[idx])
    }

    func togglePin(_ chat: Chat) {
        guard let idx = chats.firstIndex(where: { $0.id == chat.id }) else { return }
        chats[idx].pinned.toggle()
        PersistenceStore.saveChat(chats[idx])
        sortChats()
    }

    func sortChats() {
        chats.sort {
            if $0.pinned != $1.pinned { return $0.pinned && !$1.pinned }
            return $0.updatedAt > $1.updatedAt
        }
    }

    func chat(for id: UUID) -> Chat? {
        chats.first(where: { $0.id == id })
    }

    private func mutateChat(id: UUID, _ transform: (inout Chat) -> Void) {
        guard let idx = chats.firstIndex(where: { $0.id == id }) else { return }
        var copy = chats[idx]
        transform(&copy)
        chats[idx] = copy
    }

    private func persistChat(id: UUID) {
        guard let idx = chats.firstIndex(where: { $0.id == id }) else { return }
        var chat = chats[idx]
        chat.updatedAt = Date()
        if chat.title == "Chat baru",
           let firstUser = chat.messages.first(where: { $0.role == .user }) {
            let textTitle = String(firstUser.content.prefix(48)).trimmingCharacters(in: .whitespacesAndNewlines)
            if !textTitle.isEmpty {
                chat.title = textTitle
            } else if let attName = firstUser.attachments.first?.fileName {
                chat.title = "📎 \(attName)"
            }
        }
        chats[idx] = chat
        PersistenceStore.saveChat(chat)
        sortChats()
    }

    func haptic() {
        guard settings.hapticsEnabled else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    // MARK: Sideload reminder

    func syncSideloadReminder(forceReschedule: Bool = false) async {
        let center = UNUserNotificationCenter.current()
        if !settings.advanced.sideloadReminder {
            center.removePendingNotificationRequests(withIdentifiers: ["sideload-refresh"])
            return
        }
        if !forceReschedule {
            let pending = await center.pendingNotificationRequests()
            if pending.contains(where: { $0.identifier == "sideload-refresh" }) {
                return
            }
        }
        center.removePendingNotificationRequests(withIdentifiers: ["sideload-refresh"])
        _ = try? await center.requestAuthorization(options: [.alert, .sound])
        let content = UNMutableNotificationContent()
        content.title = "Refresh Mandy Agent"
        content.body = "Buka AltStore/SideStore dan refresh aplikasi sebelum kedaluwarsa 7 hari."
        content.sound = .default
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 6 * 24 * 3600, repeats: true)
        try? await center.add(UNNotificationRequest(identifier: "sideload-refresh",
                                                    content: content, trigger: trigger))
    }

    // MARK: System prompt

    func assembledSystemPrompt(for chat: Chat? = nil, personaOverride: Persona? = nil) -> String {
        if settings.systemPromptOverrideEnabled {
            return settings.systemPromptOverride
        }
        let targetChat = chat ?? selectedChat
        let activeP = personaOverride ?? persona(for: targetChat)
        var prompt = activeP.systemPrompt
        if settings.injectDateTime {
            let f = DateFormatter()
            f.locale = Locale(identifier: "id_ID")
            f.dateFormat = "EEEE, d MMMM yyyy HH:mm"
            prompt += "\n\nWaktu saat ini: \(f.string(from: Date())) (\(TimeZone.current.identifier))."
        }
        if settings.injectMemory && settings.memoryEnabled && !settings.memories.isEmpty {
            prompt += "\n\nMemori jangka panjang tentang user:\n"
            prompt += settings.memories.map { "- \($0)" }.joined(separator: "\n")
        }
        if settings.injectToolsInstruction && settings.toolsEnabled {
            prompt += "\n\nKamu punya tools lokal di iPhone user. Pakai tool bila butuh data nyata (waktu, hitungan, web, file, clipboard, memori). Setelah tool selesai, jawab berdasarkan hasilnya."
        }
        let adv = settings.advanced
        if adv.planMode {
            prompt += "\n\nMode rencana: sebelum menjalankan tool atau memberi jawaban panjang, tulis rencana singkat bernomor, lalu jalankan."
        }
        if adv.selfCheck {
            prompt += "\n\nSebelum jawaban final, periksa ulang fakta, angka, dan kesimpulanmu sendiri; koreksi bila ada yang keliru."
        }
        switch adv.verbosity {
        case "singkat": prompt += "\n\nJawab sangat singkat, langsung inti."
        case "detail": prompt += "\n\nJawab detail dan lengkap dengan penjelasan."
        default: break
        }
        if !adv.responseLanguage.isEmpty {
            prompt += "\n\nBahasa jawaban: \(adv.responseLanguage)."
        }
        if adv.autoSaveMemory {
            prompt += "\n\nBila user menyebut fakta penting tentang dirinya, simpan otomatis dengan tool memory."
        }
        if personaOverride == nil, let summary = targetChat?.contextSummary, !summary.isEmpty {
            prompt += "\n\nRingkasan percakapan sebelumnya:\n\(summary)"
        }
        return prompt
    }

    // MARK: Send / agent loop

    func send(text: String, attachments: [Attachment]) {
        guard !isGenerating, let targetID = selectedChatID, chat(for: targetID) != nil else { return }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || !attachments.isEmpty else { return }
        mutateChat(id: targetID) {
            $0.messages.append(Message(role: .user, content: trimmed, attachments: attachments))
        }
        persistChat(id: targetID)
        haptic()
        runAgentLoop(targetChatID: targetID)
    }

    func regenerateLast() {
        guard !isGenerating, let targetID = selectedChatID, var current = chat(for: targetID) else { return }
        while let last = current.messages.last, last.role != .user {
            current.messages.removeLast()
        }
        guard !current.messages.isEmpty else { return }
        let updatedMessages = current.messages
        mutateChat(id: targetID) { $0.messages = updatedMessages }
        persistChat(id: targetID)
        runAgentLoop(targetChatID: targetID)
    }

    func editAndResend(messageID: UUID, newText: String) {
        let trimmed = newText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !isGenerating, !trimmed.isEmpty,
              let targetID = selectedChatID,
              var current = chat(for: targetID),
              let idx = current.messages.firstIndex(where: { $0.id == messageID }) else { return }
        current.messages[idx].content = trimmed
        current.messages = Array(current.messages.prefix(idx + 1))
        let updatedMessages = current.messages
        mutateChat(id: targetID) {
            $0.messages = updatedMessages
            if idx < $0.summarizedCount {
                $0.contextSummary = nil
                $0.summarizedCount = 0
            }
        }
        persistChat(id: targetID)
        runAgentLoop(targetChatID: targetID)
    }

    func stopGeneration() {
        generationTask?.cancel()
        resolveToolConfirmation(false)
    }

    func resolveToolConfirmation(_ approved: Bool) {
        let continuation = confirmationContinuation
        confirmationContinuation = nil
        pendingToolConfirmation = nil
        continuation?.resume(returning: approved)
    }

    private func runAgentLoop(targetChatID: UUID) {
        isGenerating = true
        generatingChatID = targetChatID
        errorBanner = nil
        beginBackgroundTask()
        generationTask = Task { [weak self] in
            await self?.agentLoop(targetChatID: targetChatID)
            self?.isGenerating = false
            self?.generatingChatID = nil
            self?.streamingMessageID = nil
            self?.toolStatus = nil
            self?.endBackgroundTask()
            self?.persistChat(id: targetChatID)
        }
    }

    private func agentLoop(targetChatID: UUID) async {
        let profile = settings.activeProfile
        let apiKey = KeychainStore.load(account: profile.keychainAccount)
        var iteration = 0
        var lastCallSignature = ""
        logActivity("Mulai request ke \(profile.name) (\(profile.model))")

        while iteration < max(settings.maxToolIterations, 1) {
            iteration += 1
            guard let existingChat = chat(for: targetChatID) else { return }

            // Siapkan histori sebelum menambahkan placeholder assistant
            let history = await prepareHistory(for: existingChat, targetChatID: targetChatID,
                                               profile: profile, apiKey: apiKey)
            guard let refreshedChat = chat(for: targetChatID) else { return }
            let sysPrompt = assembledSystemPrompt(for: refreshedChat)

            // Placeholder pesan assistant untuk streaming di chat target
            var assistant = Message(role: .assistant, content: "", modelUsed: "\(profile.name) · \(profile.model)")
            mutateChat(id: targetChatID) { $0.messages.append(assistant) }
            streamingMessageID = assistant.id

            var toolCalls: [ToolCallRecord] = []
            var thinkingBlocks: [ThinkingBlock] = []
            var attempt = 0
            var succeeded = false
            var lastError: Error?

            while attempt <= settings.maxRetries && !succeeded {
                attempt += 1
                // Reset state parsial sebelum percobaan baru
                assistant.reasoning = nil
                assistant.thinkingBlocks = nil
                assistant.thoughtSignature = nil
                toolCalls = []
                thinkingBlocks = []

                if settings.showRawStreamLog && attempt == 1 && iteration == 1 {
                    rawStreamLines = []
                }

                do {
                    let stream = LLMClient.stream(
                        settings: settings, profile: profile, apiKey: apiKey,
                        systemPrompt: sysPrompt, messages: history,
                        onDebugPayload: { [weak self] payload in
                            Task { @MainActor in self?.lastDebugPayload = payload }
                        },
                        onRawStreamLine: { [weak self] rawLine in
                            Task { @MainActor in self?.appendRawStreamLine(rawLine) }
                        })
                    var lastFlush = Date.distantPast
                    for try await event in stream {
                        switch event {
                        case .text(let chunk):
                            assistant.content += chunk
                        case .reasoning(let chunk):
                            assistant.reasoning = (assistant.reasoning ?? "") + chunk
                        case .toolCall(let call):
                            toolCalls.append(call)
                        case .thinkingBlock(let tb):
                            thinkingBlocks.append(tb)
                        case .thoughtSignature(let sig):
                            assistant.thoughtSignature = sig
                        }
                        // Throttle update UI ~30ms agar tidak stutter/panas
                        if Date().timeIntervalSince(lastFlush) > 0.03 {
                            updateStreamingMessage(assistant, in: targetChatID)
                            lastFlush = Date()
                        }
                    }
                    if !thinkingBlocks.isEmpty {
                        assistant.thinkingBlocks = thinkingBlocks
                    }
                    succeeded = true
                } catch is CancellationError {
                    assistant.isCancelled = true
                    if assistant.content.isEmpty { assistant.content = "_(dihentikan)_" }
                    updateStreamingMessage(assistant, in: targetChatID)
                    logActivity("Generasi dihentikan user")
                    return
                } catch {
                    lastError = error
                    // Retry hanya bila belum ada teks ter-stream dan error bersifat transien
                    if !assistant.content.isEmpty || attempt > settings.maxRetries || !Self.isTransientError(error) {
                        break
                    }
                    let backoffNs = UInt64(800_000_000) * UInt64(1 << min(attempt - 1, 4))
                    logActivity("Retry \(attempt)/\(settings.maxRetries): \(error.localizedDescription)")
                    do {
                        try await Task.sleep(nanoseconds: backoffNs)
                    } catch {
                        assistant.isCancelled = true
                        if assistant.content.isEmpty { assistant.content = "_(dihentikan)_" }
                        updateStreamingMessage(assistant, in: targetChatID)
                        logActivity("Generasi dihentikan saat menunggu retry")
                        return
                    }
                }
            }

            if !succeeded {
                let errText = "⚠️ \(lastError?.localizedDescription ?? "Gagal menghubungi provider.")\n\nCek Base URL, API key, dan nama model di Pengaturan > Provider."
                if assistant.content.isEmpty {
                    assistant.isError = true
                    assistant.content = errText
                } else {
                    // Pertahankan teks parsial yang sudah keluar, tambahkan catatan error di bawah
                    assistant.content += "\n\n---\n\(errText)"
                }
                updateStreamingMessage(assistant, in: targetChatID)
                errorBanner = "Gagal: \(lastError?.localizedDescription ?? "error tidak dikenal")"
                logActivity("Gagal: \(lastError?.localizedDescription ?? "error")")
                return
            }

            assistant.toolCalls = toolCalls
            updateStreamingMessage(assistant, in: targetChatID)
            persistChat(id: targetChatID)

            if toolCalls.isEmpty || !settings.toolsEnabled {
                logActivity("Selesai (\(assistant.content.count) karakter)")
                if settings.advanced.autoSpeakReplies && !assistant.content.isEmpty {
                    onReplyFinished?(assistant.content, settings.ttsLanguage, settings.ttsRate, assistant.id)
                }
                return
            }

            // Anti infinite-loop: panggilan identik beruntun — update status toolCall + tulis tool_result
            let signature = toolCalls.map { "\($0.name):\($0.argumentsJSON)" }.joined(separator: "|")
            if signature == lastCallSignature {
                var dupResults: [Message] = []
                for var tc in toolCalls {
                    let msg = "Panggilan tool identik berulang, dihentikan. Jawab dengan data yang sudah ada."
                    tc.status = "done"
                    tc.isError = true
                    tc.result = msg
                    updateToolCallStatus(tc, in: assistant.id, chatID: targetChatID)
                    dupResults.append(Message(role: .tool, content: msg,
                                              toolCallID: tc.id, toolName: tc.name, isError: true))
                }
                appendToolResults(dupResults, to: targetChatID)
                logActivity("Anti-loop menghentikan tool duplikat")
                continue
            }
            lastCallSignature = signature

            // Eksekusi tools dengan jaminan semua toolCalls selalu punya tool_result
            var results: [Message] = []

            func cancelRemainingTools(from startIndex: Int) {
                for j in startIndex..<toolCalls.count {
                    var cancelled = toolCalls[j]
                    cancelled.status = "denied"
                    cancelled.isError = true
                    cancelled.result = "cancelled"
                    updateToolCallStatus(cancelled, in: assistant.id, chatID: targetChatID)
                    results.append(Message(role: .tool, content: "cancelled",
                                           toolCallID: cancelled.id, toolName: cancelled.name,
                                           isError: true, isCancelled: true))
                }
                toolStatus = nil
                appendToolResults(results, to: targetChatID)
            }

            for i in toolCalls.indices {
                if Task.isCancelled {
                    cancelRemainingTools(from: i)
                    logActivity("Eksekusi tool dibatalkan user")
                    return
                }
                var call = toolCalls[i]
                let spec = LocalTools.spec(call.name)

                // Validasi argumentsJSON sebelum konfirmasi/eksekusi
                if case .failure(let parseErr) = LocalTools.parseArguments(call.argumentsJSON) {
                    let errMsg = "Error: argumentsJSON bukan JSON object valid (\(parseErr.localizedDescription))."
                    call.status = "done"
                    call.isError = true
                    call.result = errMsg
                    updateToolCallStatus(call, in: assistant.id, chatID: targetChatID)
                    results.append(Message(role: .tool, content: errMsg,
                                           toolCallID: call.id, toolName: call.name, isError: true))
                    logActivity("Tool \(call.name): JSON argumen rusak")
                    continue
                }

                if settings.confirmMutatingTools, spec?.isMutating == true {
                    toolStatus = "Menunggu izin: \(spec?.label ?? call.name)"
                    let approved = await requestToolConfirmation(call)
                    if Task.isCancelled {
                        cancelRemainingTools(from: i)
                        logActivity("Konfirmasi tool dibatalkan")
                        return
                    }
                    if !approved {
                        call.status = "denied"
                        call.isError = true
                        call.result = "Ditolak user"
                        updateToolCallStatus(call, in: assistant.id, chatID: targetChatID)
                        results.append(Message(role: .tool,
                                               content: "User menolak menjalankan tool ini. Jangan ulangi; jelaskan alternatifnya.",
                                               toolCallID: call.id, toolName: call.name, isError: true))
                        logActivity("Tool \(call.name) ditolak user")
                        continue
                    }
                }

                call.status = "running"
                updateToolCallStatus(call, in: assistant.id, chatID: targetChatID)
                toolStatus = "Menjalankan \(spec?.label ?? call.name)…"
                logActivity("Tool \(call.name) jalan")

                let adv = settings.advanced
                let context = ToolContext(
                    outputLimit: settings.toolOutputLimit,
                    timeoutSeconds: settings.toolTimeoutSeconds,
                    connectors: settings.connectors,
                    searchEngine: adv.searchEngine,
                    searchEndpoint: adv.searchEndpoint,
                    blockPrivateHosts: adv.blockPrivateHosts,
                    maxFetchKB: adv.maxFetchKB,
                    webUserAgent: adv.webUserAgent,
                    memoryHandler: { [weak self] action, text in
                        guard let self else { return "Memori tidak tersedia." }
                        return self.handleMemory(action: action, text: text)
                    })
                let (output, isError) = await LocalTools.execute(
                    name: call.name, argumentsJSON: call.argumentsJSON, context: context)

                if Task.isCancelled {
                    cancelRemainingTools(from: i)
                    logActivity("Tool \(call.name) dihentikan saat berjalan")
                    return
                }

                call.result = output
                call.isError = isError
                call.status = "done"
                updateToolCallStatus(call, in: assistant.id, chatID: targetChatID)
                results.append(Message(role: .tool, content: output,
                                       toolCallID: call.id, toolName: call.name, isError: isError))
                logActivity("Tool \(call.name) selesai (\(output.count) chars, error=\(isError))")
            }
            toolStatus = nil
            appendToolResults(results, to: targetChatID)
        }

        // Batas iterasi tercapai
        mutateChat(id: targetChatID) {
            $0.messages.append(Message(role: .assistant,
                                       content: "Batas iterasi tool (\(settings.maxToolIterations)) tercapai. Naikkan di Pengaturan > Agent bila perlu."))
        }
        logActivity("Batas iterasi tool tercapai")
    }

    // MARK: - Pemotongan konteks, ringkasan, dan sanitasi histori

    private func prepareHistory(for chat: Chat, targetChatID: UUID,
                                profile: ProviderProfile, apiKey: String) async -> [Message] {
        // Buang pesan assistant yang gagal tanpa toolCalls, tapi pertahankan tool result error
        let usable = chat.messages.filter { msg in
            if msg.role == .assistant && msg.isError && msg.toolCalls.isEmpty { return false }
            return true
        }
        guard !usable.isEmpty else { return [] }

        let adv = settings.advanced
        var slice = usable

        // 1. Auto-summarize berdasarkan jumlah pesan bila diaktifkan
        if adv.autoSummarize && usable.count >= max(adv.summarizeThreshold, 10) {
            let keepCount = max(adv.summarizeThreshold / 2, 6)
            if usable.count > keepCount {
                let dropCount = usable.count - keepCount
                if dropCount >= chat.summarizedCount + 4 {
                    let toSummarize = Array(usable.prefix(dropCount))
                    if let summary = await summarizeMessages(toSummarize, existing: chat.contextSummary,
                                                             profile: profile, apiKey: apiKey) {
                        mutateChat(id: targetChatID) {
                            $0.contextSummary = summary
                            $0.summarizedCount = dropCount
                        }
                        logActivity("Auto-ringkas \(dropCount) pesan lama")
                    }
                }
                slice = Array(usable.suffix(keepCount))
            }
        }

        // 2. Batas jumlah pesan (contextMessageLimit)
        if settings.contextMessageLimit > 0 && slice.count > settings.contextMessageLimit {
            slice = Array(slice.suffix(settings.contextMessageLimit))
        }

        // 3. Batas contextWindowTokens berbasis estimasi karakter (chars / 4)
        let windowTokens = max(adv.contextWindowTokens, 2048)
        let reservedOutput = settings.useMaxTokens ? min(settings.maxTokens, windowTokens / 2) : min(4096, windowTokens / 3)
        let maxInputChars = max((windowTokens - reservedOutput) * 4, 4096)
        let sysChars = assembledSystemPrompt(for: chat).count

        var usedChars = sysChars
        var tokenTrimmed: [Message] = []
        for msg in slice.reversed() {
            let msgChars = Self.estimatedCharCount(of: msg)
            if !tokenTrimmed.isEmpty && (usedChars + msgChars > maxInputChars) {
                break
            }
            tokenTrimmed.append(msg)
            usedChars += msgChars
        }
        tokenTrimmed.reverse()

        // 4. Bila strategi pemotongan "summarize" dan ada pesan yang terbuang karena limit pesan/token
        let droppedTotal = usable.count - tokenTrimmed.count
        if adv.truncateStrategy == "summarize" && droppedTotal > 0 && droppedTotal >= chat.summarizedCount + 4 {
            let droppedMessages = Array(usable.prefix(droppedTotal))
            if let summary = await summarizeMessages(droppedMessages, existing: chat.contextSummary,
                                                     profile: profile, apiKey: apiKey) {
                mutateChat(id: targetChatID) {
                    $0.contextSummary = summary
                    $0.summarizedCount = droppedTotal
                }
                logActivity("Ringkas \(droppedTotal) pesan yang terpotong")
            }
        }

        return Self.sanitizeHistory(tokenTrimmed)
    }

    private func summarizeMessages(_ messages: [Message], existing: String?,
                                   profile: ProviderProfile, apiKey: String) async -> String? {
        let lines = messages.compactMap { m -> String? in
            guard m.role == .user || m.role == .assistant else { return nil }
            let snippet = String(m.content.prefix(600)).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !snippet.isEmpty else { return nil }
            return "\(m.role == .user ? "User" : "Asisten"): \(snippet)"
        }
        guard !lines.isEmpty else { return existing }

        var sumSettings = settings
        sumSettings.toolsEnabled = false
        sumSettings.useMaxTokens = true
        sumSettings.maxTokens = 512
        sumSettings.reasoningEffort = ""
        sumSettings.maxRetries = 0

        var prompt = "Ringkas konteks percakapan berikut menjadi poin padat (pertahankan fakta, angka, nama, dan keputusan penting):\n\n"
        if let existing, !existing.isEmpty {
            prompt += "Ringkasan sebelumnya:\n\(existing)\n\nPercakapan tambahan:\n"
        }
        prompt += String(lines.joined(separator: "\n").prefix(12_000))

        let reqMessages = [Message(role: .user, content: prompt)]
        var collected = ""
        do {
            let stream = LLMClient.stream(
                settings: sumSettings, profile: profile, apiKey: apiKey,
                systemPrompt: "Kamu meringkas konteks percakapan secara akurat dan singkat dalam Bahasa Indonesia.",
                messages: reqMessages,
                onDebugPayload: { _ in })
            for try await event in stream {
                if case .text(let chunk) = event { collected += chunk }
            }
            let trimmed = collected.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        } catch {
            return nil
        }
    }

    private static func estimatedCharCount(of m: Message) -> Int {
        var total = m.content.count + (m.reasoning?.count ?? 0)
        for tc in m.toolCalls {
            total += tc.name.count + tc.argumentsJSON.count
        }
        for att in m.attachments {
            total += att.textContent?.count ?? 400
        }
        return max(total, 16)
    }

    /// Sanitasi histori: wajib mulai dari role user, tidak ada orphan toolCalls, tidak ada tool result yatim.
    static func sanitizeHistory(_ raw: [Message]) -> [Message] {
        var input = raw
        while let first = input.first, first.role != .user {
            input.removeFirst()
        }
        var clean: [Message] = []
        var idx = 0
        while idx < input.count {
            let msg = input[idx]
            switch msg.role {
            case .system:
                idx += 1
            case .user:
                clean.append(msg)
                idx += 1
            case .tool:
                // Tool result yatim (tidak didahului assistant.toolCalls yang cocok) -> buang
                idx += 1
            case .assistant:
                if msg.toolCalls.isEmpty {
                    if !msg.content.isEmpty || (!msg.isError && !msg.isCancelled) {
                        clean.append(msg)
                    }
                    idx += 1
                } else {
                    // Kumpulkan pesan .tool berurutan tepat sesudah assistant ini
                    let validIDs = Set(msg.toolCalls.map(\.id))
                    var matchedByID: [String: Message] = [:]
                    var lookahead = idx + 1
                    while lookahead < input.count && input[lookahead].role == .tool {
                        let tMsg = input[lookahead]
                        if let cid = tMsg.toolCallID, validIDs.contains(cid), matchedByID[cid] == nil {
                            matchedByID[cid] = tMsg
                        }
                        lookahead += 1
                    }
                    if matchedByID.isEmpty {
                        // Orphan toolCalls tanpa satu pun tool result sesudahnya -> strip toolCalls
                        var stripped = msg
                        stripped.toolCalls = []
                        if !stripped.content.isEmpty {
                            clean.append(stripped)
                        }
                    } else {
                        clean.append(msg)
                        // Pastikan setiap toolCall diikuti tepat 1 tool result sesuai urutan
                        for tc in msg.toolCalls {
                            if let found = matchedByID[tc.id] {
                                clean.append(found)
                            } else {
                                clean.append(Message(role: .tool, content: "cancelled",
                                                     toolCallID: tc.id, toolName: tc.name,
                                                     isError: true, isCancelled: true))
                            }
                        }
                    }
                    idx = lookahead
                }
            }
        }
        while let first = clean.first, first.role != .user {
            clean.removeFirst()
        }
        return clean
    }

    private static func isTransientError(_ error: Error) -> Bool {
        if error is CancellationError { return false }
        if let llmErr = error as? LLMError {
            guard let code = llmErr.statusCode else { return false }
            return code == 408 || code == 429 || (500...599).contains(code)
        }
        if let urlErr = error as? URLError {
            switch urlErr.code {
            case .timedOut, .cannotConnectToHost, .networkConnectionLost,
                 .notConnectedToInternet, .dnsLookupFailed, .cannotFindHost,
                 .resourceUnavailable:
                return true
            default:
                return false
            }
        }
        return false
    }

    // MARK: - Tool confirmation & memory

    private func requestToolConfirmation(_ call: ToolCallRecord) async -> Bool {
        if let stale = confirmationContinuation {
            confirmationContinuation = nil
            stale.resume(returning: false)
        }
        if Task.isCancelled { return false }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                if Task.isCancelled {
                    continuation.resume(returning: false)
                } else {
                    confirmationContinuation = continuation
                    pendingToolConfirmation = call
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.resolveToolConfirmation(false)
            }
        }
    }

    private func handleMemory(action: String, text: String) -> String {
        switch action {
        case "save":
            guard !text.isEmpty else { return "Teks memori kosong." }
            if !settings.memories.contains(text) {
                settings.memories.append(text)
            }
            return "Memori tersimpan. Total \(settings.memories.count) memori."
        case "list":
            return settings.memories.isEmpty ? "(belum ada memori)" :
                settings.memories.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "\n")
        case "delete":
            let before = settings.memories.count
            settings.memories.removeAll { $0.localizedCaseInsensitiveContains(text) }
            return "Terhapus \(before - settings.memories.count) memori."
        default:
            return "Action tidak dikenal: \(action). Pakai save|list|delete."
        }
    }

    private func updateStreamingMessage(_ message: Message, in chatID: UUID) {
        mutateChat(id: chatID) { chat in
            if let idx = chat.messages.firstIndex(where: { $0.id == message.id }) {
                chat.messages[idx] = message
            }
        }
    }

    private func updateToolCallStatus(_ call: ToolCallRecord, in messageID: UUID, chatID: UUID) {
        mutateChat(id: chatID) { chat in
            if let mIdx = chat.messages.firstIndex(where: { $0.id == messageID }),
               let tIdx = chat.messages[mIdx].toolCalls.firstIndex(where: { $0.id == call.id }) {
                chat.messages[mIdx].toolCalls[tIdx] = call
            }
        }
    }

    private func appendToolResults(_ results: [Message], to chatID: UUID) {
        mutateChat(id: chatID) { chat in
            chat.messages.append(contentsOf: results)
        }
        persistChat(id: chatID)
    }

    // MARK: Background keep-alive

    private func beginBackgroundTask() {
        backgroundTaskID = UIApplication.shared.beginBackgroundTask(withName: "llm-stream") { [weak self] in
            self?.endBackgroundTask()
        }
    }
    private func endBackgroundTask() {
        if backgroundTaskID != .invalid {
            UIApplication.shared.endBackgroundTask(backgroundTaskID)
            backgroundTaskID = .invalid
        }
    }
}
