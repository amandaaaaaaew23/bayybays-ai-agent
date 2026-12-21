import SwiftUI
import UIKit
import UniformTypeIdentifiers
// ronde33-clipboard-secret-expiry: teks berpola secret disalin dengan
// kadaluarsa 120 detik + localOnly; teks bersih salin biasa.
private enum Ronde33ClipboardChat {
    static func copy(_ text: String) {
        let looksSecret = text.count > 500_000
            || PrivacyGate.redactForDiagnosticExport(text) != text
            || text.range(of: #"(?i)(api[_-]?key|access[_-]?token|auth[_-]?token|password|passwd|private[_-]?key|BEGIN [A-Z ]*PRIVATE KEY|sk-[A-Za-z0-9_-]{16,}|gh[pousr]_[A-Za-z0-9]{20,}|Bearer\s+\S+)"#,
                          options: .regularExpression) != nil
        if looksSecret {
            UIPasteboard.general.setItems(
                [[UTType.plainText.identifier: text]],
                options: [.expirationDate: Date().addingTimeInterval(120),
                          .localOnly: true])
        } else {
            UIPasteboard.general.string = text
        }
    }
}


private struct ChatBottomMaxYKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

// MARK: - Model Pengelompokan Giliran Percakapan (1 Giliran Asisten = 1 Header Persona)

struct AssistantTurnGroup: Identifiable, Equatable {
    let id: UUID
    let messages: [Message]

    var firstMessage: Message { messages[0] }
    var lastMessage: Message { messages[messages.count - 1] }
    var messageIDs: Set<UUID> { Set(messages.map(\.id)) }

    var allToolCalls: [ToolCallRecord] {
        messages.flatMap(\.toolCalls)
    }

    var browserToolCalls: [ToolCallRecord] {
        allToolCalls.filter { $0.name.hasPrefix("browser_") }
    }

    var combinedReasoning: String {
        messages
            .compactMap { $0.reasoning?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n\n")
    }

    var combinedContent: String {
        messages
            .map(\.content)
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .joined(separator: "\n\n")
    }

    var usedMemoryCount: Int {
        messages.map(\.usedMemoryCount).max() ?? 0
    }

    var isCancelled: Bool {
        messages.contains(where: \.isCancelled)
    }

    var modelUsed: String? {
        messages.last(where: { !($0.modelUsed ?? "").isEmpty })?.modelUsed
    }
}

private enum ChatDisplayTurn: Identifiable, Equatable {
    case user(Message)
    case assistant(AssistantTurnGroup)

    var id: UUID {
        switch self {
        case .user(let m): return m.id
        case .assistant(let g): return g.id
        }
    }
}

// MARK: - Layar Utama Thread Chat (Clean Ala Muse)

struct ChatThreadView: View {
    var onOpenSidebar: (() -> Void)? = nil

    @Environment(AppStore.self) private var store
    @Environment(SpeechService.self) private var speech
    @Environment(\.baysBottomBarInset) private var bottomBarInset
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    @State private var showProviderKeySheet = false
    @State private var editingMessage: Message?
    @State private var editText = ""
    @State private var shareText: ShareText?
    @State private var selectingTextItem: ShareText?
    @State private var isPinnedToBottom = true
    @State private var lastAutoScrollAt: Date = .distantPast
    @State private var visibleTurnLimit: Int = 60

    private var currentChat: Chat { store.activeChat }
    private var theme: ThemeConfig { store.settings.theme }

    private var displayTurns: [ChatDisplayTurn] {
        var result: [ChatDisplayTurn] = []
        var assistantBatch: [Message] = []

        func flushAssistantBatch() {
            guard !assistantBatch.isEmpty else { return }
            result.append(.assistant(AssistantTurnGroup(id: assistantBatch[0].id, messages: assistantBatch)))
            assistantBatch.removeAll(keepingCapacity: true)
        }

        for msg in currentChat.messages {
            switch msg.role {
            case .user:
                flushAssistantBatch()
                result.append(.user(msg))
            case .assistant:
                assistantBatch.append(msg)
            case .tool, .system:
                // Pesan .tool berada di sela iterasi jawaban asisten yang sama
                continue
            }
        }
        flushAssistantBatch()
        return result
    }

    private var lastAssistantTurnID: UUID? {
        for item in displayTurns.reversed() {
            if case .assistant(let group) = item {
                return group.id
            }
        }
        return nil
    }

    private var isCurrentChatGenerating: Bool {
        store.isGenerating && store.generatingChatID == currentChat.id
    }

    /// True bila generasi baru dimulai dan pesan .assistant pertama belum masuk ke array
    private var isAwaitingFirstAssistantRecord: Bool {
        guard isCurrentChatGenerating else { return false }
        guard let lastTurn = displayTurns.last else { return true }
        if case .user = lastTurn { return true }
        return false
    }

    private var headerAvatarExpression: AvatarExpression {
        if speech.isSpeaking { return .speaking }
        if speech.isRecording { return .listening }
        if isCurrentChatGenerating { return .thinking }
        return .idle
    }

    private var threadSpacing: CGFloat {
        switch theme.density {
        case "compact": return 10
        case "relaxed": return 22
        default:
            switch store.settings.advanced.messageDensity {
            case "rapat": return 10
            case "lega": return 22
            default: return 16
            }
        }
    }

    var body: some View {
        ZStack {
            chatBackgroundLayer
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture {
                    KeyboardHelper.dismiss()
                }

            VStack(spacing: 0) {
                // Maksimal 1 baris banner tipis di atas layar chat
                singleTopBannerIfNeeded

                GeometryReader { outerGeo in
                    let viewportHeight = outerGeo.size.height
                    let viewportWidth = outerGeo.size.width
                    ScrollViewReader { proxy in
                        ScrollView {
                            let allTurns = displayTurns
                            let hiddenTurnCount = max(allTurns.count - visibleTurnLimit, 0)
                            let visibleTurns = hiddenTurnCount > 0 ? Array(allTurns.suffix(visibleTurnLimit)) : allTurns

                            LazyVStack(alignment: .leading, spacing: threadSpacing) {
                                if allTurns.isEmpty && !isCurrentChatGenerating {
                                    emptyState
                                }

                                if hiddenTurnCount > 0 {
                                    Button {
                                        visibleTurnLimit += 60
                                        store.hapticSelection()
                                    } label: {
                                        HStack(spacing: 6) {
                                            Image(systemName: "clock.arrow.circlepath")
                                                .font(.caption)
                                            Text("Muat percakapan sebelumnya (\(hiddenTurnCount) giliran lebih lama)")
                                                .font(.caption.weight(.semibold))
                                        }
                                        .foregroundStyle(.secondary)
                                        .frame(maxWidth: .infinity, minHeight: 38)
                                        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                    }
                                    .buttonStyle(.plain)
                                }

                                if let contract = store.lastWorkContract, !store.isGenerating {
                                    WorkContractCard(contract: contract)
                                }
                                ForEach(visibleTurns) { turn in
                                    switch turn {
                                    case .user(let message):
                                        UserMessageBubble(
                                            message: message,
                                            chatID: currentChat.id,
                                            containerWidth: min(viewportWidth, 760),
                                            onEdit: {
                                                editText = message.content
                                                editingMessage = message
                                            },
                                            onShare: {
                                                shareText = ShareText(text: message.content)
                                            },
                                            onSelectPartialText: {
                                                selectingTextItem = ShareText(text: message.content)
                                            }
                                        )
                                        .id(message.id)

                                    case .assistant(let group):
                                        let isLastTurn = (group.id == lastAssistantTurnID)
                                        let streamingThisTurn = isCurrentChatGenerating && (
                                            isLastTurn ||
                                            (store.streamingMessageID.map { group.messageIDs.contains($0) } ?? false)
                                        )
                                        AssistantTurnView(
                                            turn: group,
                                            chatID: currentChat.id,
                                            isStreaming: streamingThisTurn,
                                            isLastAssistant: isLastTurn,
                                            onShare: {
                                                shareText = ShareText(text: group.combinedContent)
                                            },
                                            onSelectPartialText: {
                                                selectingTextItem = ShareText(text: group.combinedContent)
                                            }
                                        )
                                        .id(group.id)
                                        .transaction { txn in
                                            if streamingThisTurn {
                                                txn.disablesAnimations = true
                                                txn.animation = nil
                                            }
                                        }
                                    }
                                }

                                if isAwaitingFirstAssistantRecord {
                                    pendingTurnPlaceholder
                                        .id("pending-turn")
                                        .transaction { txn in
                                            txn.disablesAnimations = true
                                            txn.animation = nil
                                        }
                                }

                                // Ruang napas bawah: konten terakhir tidak tertutup composer/nav
                                Color.clear
                                    .frame(height: 28)
                                Color.clear
                                    .frame(height: 1)
                                    .id("bottom")
                                    .background(
                                        GeometryReader { bottomGeo in
                                            Color.clear.preference(
                                                key: ChatBottomMaxYKey.self,
                                                value: bottomGeo.frame(in: .named("chatScroll")).maxY
                                            )
                                        }
                                    )
                            }
                            .frame(maxWidth: 760, alignment: .leading)
                            .frame(maxWidth: .infinity)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 16)
                            .background(
                                Color.clear
                                    .contentShape(Rectangle())
                                    .onTapGesture {
                                        KeyboardHelper.dismiss()
                                    }
                            )
                        }
                        .coordinateSpace(name: "chatScroll")
                        .scrollDismissesKeyboard(.interactively)
                        .simultaneousGesture(
                            DragGesture(minimumDistance: 8).onChanged { value in
                                if value.translation.height > 10 {
                                    isPinnedToBottom = false
                                }
                            }
                        )
                        .onPreferenceChange(ChatBottomMaxYKey.self) { maxY in
                            guard maxY > 0 else { return }
                            let nearBottom = maxY <= viewportHeight + 36
                            if nearBottom && !isPinnedToBottom {
                                isPinnedToBottom = true
                            } else if !isCurrentChatGenerating && maxY > viewportHeight + 140 && isPinnedToBottom {
                                isPinnedToBottom = false
                            }
                        }
                        .onChange(of: currentChat.messages.last?.content) { _, _ in
                            throttledAutoScroll(proxy: proxy)
                        }
                        .onChange(of: currentChat.messages.last?.toolCalls.count) { _, _ in
                            if currentChat.messages.last?.toolCalls.last?.name.hasPrefix("browser_") == true {
                                throttledAutoScroll(proxy: proxy)
                            }
                        }
                        .onChange(of: currentChat.messages.count) { oldCount, newCount in
                            if newCount > oldCount {
                                if currentChat.messages.last?.role == .user {
                                    isPinnedToBottom = true
                                    scrollToBottomInstantly(proxy: proxy)
                                } else if isCurrentChatGenerating {
                                    throttledAutoScroll(proxy: proxy)
                                } else {
                                    isPinnedToBottom = true
                                    scrollToBottomInstantly(proxy: proxy)
                                }
                            }
                        }
                        .onChange(of: isCurrentChatGenerating) { wasGenerating, nowGenerating in
                            if wasGenerating && !nowGenerating && store.settings.autoScroll && isPinnedToBottom {
                                scrollToBottomInstantly(proxy: proxy)
                            }
                        }
                        .task(id: store.selectedChatID) {
                            isPinnedToBottom = true
                            try? await Task.sleep(nanoseconds: 60_000_000)
                            scrollToBottomInstantly(proxy: proxy)
                        }
                        .onChange(of: store.selectedChatID) { _, _ in
                            visibleTurnLimit = 60
                            isPinnedToBottom = true
                            scrollToBottomInstantly(proxy: proxy)
                        }
                        .overlay(alignment: .bottomTrailing) {
                            if !isPinnedToBottom && !displayTurns.isEmpty {
                                Button {
                                    isPinnedToBottom = true
                                    store.hapticSelection()
                                    if theme.animationsEnabled && !isCurrentChatGenerating {
                                        withAnimation(.easeOut(duration: 0.2)) {
                                            proxy.scrollTo("bottom", anchor: .bottom)
                                        }
                                    } else {
                                        scrollToBottomInstantly(proxy: proxy)
                                    }
                                } label: {
                                    Image(systemName: "chevron.down")
                                        .font(.system(size: 15, weight: .semibold))
                                        .foregroundStyle(.primary)
                                        .frame(width: 40, height: 40)
                                        .background(.regularMaterial, in: Circle())
                                        .overlay(Circle().stroke(Color.primary.opacity(0.12), lineWidth: 0.9))
                                        .shadow(color: .black.opacity(0.14), radius: 8, x: 0, y: 3)
                                }
                                .buttonStyle(.plain)
                                .padding(.trailing, 16)
                                .padding(.bottom, 12)
                                .accessibilityLabel("Lompat ke pesan paling bawah")
                            }
                        }
                    }
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                ComposerView()
                    .background(
                        LinearGradient(
                            // RONDE96: halo ikut latar tema efektif, bukan
                            // systemBackground terang di atas chat hitam.
                            colors: [Color.clear, composerHaloColor.opacity(0.92)],
                            startPoint: .top, endPoint: .bottom
                        )
                        .padding(.top, -18)
                        .allowsHitTesting(false)
                    )
                if bottomBarInset > 0 {
                    Color.clear
                        .frame(height: bottomBarInset)
                        .allowsHitTesting(false)
                }
            }
        }
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(horizontalSizeClass == .compact && onOpenSidebar != nil)
        .toolbar {
            if horizontalSizeClass == .compact, let onOpenSidebar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        KeyboardHelper.dismiss()
                        onOpenSidebar()
                        store.hapticSelection()
                    } label: {
                        Image(systemName: "sidebar.left")
                            .font(.system(size: 17, weight: .medium))
                            .foregroundStyle(.primary)
                            .frame(width: 36, height: 36)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Buka daftar percakapan")
                }
            }

            ToolbarItem(placement: .principal) {
                headerModelPill
            }

            ToolbarItem(placement: .topBarTrailing) {
                HStack(spacing: 2) {
                    Button {
                        KeyboardHelper.dismiss()
                        store.showActivitySheet = true
                        store.hapticSelection()
                    } label: {
                        ZStack(alignment: .topTrailing) {
                            Image(systemName: "waveform.path.ecg")
                                .font(.system(size: 16, weight: .medium))
                                .foregroundStyle(.primary)
                            if store.isGenerating {
                                Circle()
                                    .fill(store.brandBlueColor)
                                    .frame(width: 6.5, height: 6.5)
                                    .offset(x: 3, y: -2)
                            }
                        }
                        .frame(width: 34, height: 36)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Buka Halaman Aktivitas")

                    Button {
                        store.openBrowser()
                    } label: {
                        ZStack(alignment: .topTrailing) {
                            Image(systemName: "globe")
                                .font(.system(size: 17, weight: .medium))
                                .foregroundStyle(.primary)
                            if store.browser.controlMode == .agentWorking {
                                Circle()
                                    .fill(store.brandBlueColor)
                                    .frame(width: 7, height: 7)
                                    .offset(x: 3, y: -2)
                            } else if store.browser.controlMode == .userTakeover {
                                Circle()
                                    .fill(Color.orange)
                                    .frame(width: 7, height: 7)
                                    .offset(x: 3, y: -2)
                            }
                        }
                        .frame(width: 34, height: 36)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Buka Browser")

                    Button {
                        store.newChat()
                    } label: {
                        Image(systemName: "square.and.pencil")
                            .font(.system(size: 17, weight: .medium))
                            .foregroundStyle(.primary)
                            .frame(width: 34, height: 36)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Chat Baru")
                }
            }
        }
        .sheet(isPresented: $showProviderKeySheet) {
            NavigationStack {
                ProviderEditorView(profileID: store.settings.activeProfile.id)
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("Selesai") { showProviderKeySheet = false }.fontWeight(.semibold)
                        }
                    }
            }
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
        .sheet(item: $shareText) { item in ShareSheet(items: [item.text]) }
        .sheet(item: $selectingTextItem) { item in
            SelectableTextSheet(title: "Pilih & Salin Teks", text: item.text)
        }
        .sheet(item: $editingMessage) { msg in
            NavigationStack {
                VStack(spacing: 0) {
                    TextEditor(text: $editText)
                        .font(.body)
                        .padding(12)
                }
                .navigationTitle("Edit Pesan")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("Batal") { editingMessage = nil }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Kirim Ulang") {
                            store.editAndResend(messageID: msg.id, newText: editText)
                            editingMessage = nil
                        }
                        .fontWeight(.semibold)
                        .disabled(editText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
        // 1. Sheet Konfirmasi Native Out-of-Band untuk Tool Mutasi & PC Ubuntu (Argumen Utuh + Dynamic Type Safe)
        .sheet(item: Binding(
            get: { store.pendingToolConfirmation },
            set: { if $0 == nil { store.resolveToolConfirmation(false) } }
        )) { call in
            ToolConfirmationSheet(
                call: call,
                targetBanner: store.pendingToolTargetBanner,
                onApprove: { store.resolveToolConfirmation(true) },
                onDeny: { store.resolveToolConfirmation(false) }
            )
            .environment(store)
        }
        // 2. Pre-Flight API Key Kosong
        .alert("Model Ini Membutuhkan API Key", isPresented: Binding(
            get: { store.showPreFlightKeyAlert },
            set: { store.showPreFlightKeyAlert = $0 }
        )) {
            Button("Pasang API Key") {
                showProviderKeySheet = true
            }
            Button("Pakai Mode Gratis (Tanpa Key)") {
                store.settings.modelMode = "free"
                store.hapticSuccess()
            }
            Button("Batal", role: .cancel) {}
        } message: {
            Text("Profil '\(store.settings.activeProfile.name)' belum memiliki API key di Keychain. Pesan ketikanmu tetap utuh dan siap dikirim setelah memilih.")
        }
        // 3. Peringatan Pola Secret sebelum kirim ke Gateway Gratis
        .alert("Peringatan Privasi: Pola Rahasia Terdeteksi", isPresented: Binding(
            get: { store.pendingSecretWarningText != nil },
            set: { if !$0 { store.cancelSecretWarning() } }
        )) {
            Button("Ubah Chat ke Mode Secret") {
                store.switchToSecretFromWarning()
            }
            Button("Batal & Edit Pesan", role: .cancel) {
                store.cancelSecretWarning()
            }
            Button("Tetap Kirim ke Gratis", role: .destructive) {
                store.confirmSendDespiteSecretWarning()
            }
        } message: {
            let kinds = store.detectedSecretsInDraft.joined(separator: ", ")
            Text("Terdeteksi: \(kinds.isEmpty ? "Token / Kunci Rahasia" : kinds).\n\nGateway gratis publik dapat mencatat prompt. Disarankan beralih ke Mode Secret (Ollama PC Lokal / API milikmu).")
        }
    }

    private func throttledAutoScroll(proxy: ScrollViewProxy) {
        guard store.settings.autoScroll, isPinnedToBottom else { return }
        let now = Date()
        guard now.timeIntervalSince(lastAutoScrollAt) >= 0.085 else { return }
        lastAutoScrollAt = now
        scrollToBottomInstantly(proxy: proxy)
    }

    private func scrollToBottomInstantly(proxy: ScrollViewProxy) {
        var txn = Transaction()
        txn.disablesAnimations = true
        txn.animation = nil
        withTransaction(txn) {
            proxy.scrollTo("bottom", anchor: .bottom)
        }
    }

    // MARK: - Maksimal 1 Baris Banner Tipis di Atas Chat

    @ViewBuilder
    private var singleTopBannerIfNeeded: some View {
        if let humanErr = store.lastHumanError {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
                Text(humanErr.title)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if humanErr.needsAPIKey {
                    Button("API Key") {
                        showProviderKeySheet = true
                    }
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(store.brandBlueColor)
                } else if humanErr.suggestFreeMode {
                    Button("Pakai Gratis") {
                        store.settings.modelMode = "free"
                        store.lastHumanError = nil
                        store.errorBanner = nil
                        store.regenerateLast()
                    }
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(store.brandBlueColor)
                } else if humanErr.canRetry && !displayTurns.isEmpty {
                    Button("Coba Lagi") {
                        store.lastHumanError = nil
                        store.errorBanner = nil
                        store.regenerateLast()
                    }
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.primary)
                }
                Button {
                    store.lastHumanError = nil
                    store.errorBanner = nil
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 5)
            .background(Color(uiColor: .secondarySystemGroupedBackground))
            .overlay(alignment: .bottom) { Divider() }
        } else if let banner = store.errorBanner {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.caption2)
                    .foregroundStyle(.orange)
                Text(banner)
                    .font(.caption2)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Button {
                    store.errorBanner = nil
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 5)
            .background(Color.orange.opacity(0.12))
            .overlay(alignment: .bottom) { Divider() }
        } else if !store.syncService.isOnline {
            HStack(spacing: 6) {
                Image(systemName: "wifi.slash")
                    .font(.caption2.weight(.bold))
                Text("Offline · Pesan baru otomatis masuk Antrean Outbox")
                    .font(.caption2.weight(.medium))
                    .lineLimit(1)
                Spacer()
            }
            .foregroundStyle(.orange)
            .padding(.horizontal, 16)
            .padding(.vertical, 5)
            .background(Color.orange.opacity(0.10))
            .overlay(alignment: .bottom) { Divider() }
        } else if store.shouldShowSideloadH2Warning {
            let daysLeft = store.daysUntilSideloadExpiry ?? 2
            HStack(spacing: 8) {
                Image(systemName: "clock.badge.exclamationmark")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.orange)
                Text(daysLeft <= 0
                     ? "Sertifikat 7 hari AltStore perlu di-refresh hari ini"
                     : "Sisa ~\(daysLeft) hari sertifikat AltStore · Refresh sebelum habis")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Button("Sudah Refresh") {
                    store.markSideloadRefreshedToday()
                }
                .font(.caption2.weight(.bold))
                .foregroundStyle(store.brandBlueColor)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 5)
            .background(Color.orange.opacity(0.11))
            .overlay(alignment: .bottom) { Divider() }
        } else if store.shouldShowFreePrivacyBanner {
            HStack(spacing: 6) {
                Image(systemName: "info.circle")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Text("Mode Gratis (gateway publik) · Pakai Secret untuk data sensitif")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                Spacer(minLength: 4)
                Button {
                    store.dismissFreePrivacyBannerPermanently()
                    store.hapticSelection()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Tutup permanen info privasi")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 4)
            .background(Color(uiColor: .secondarySystemGroupedBackground).opacity(0.85))
            .overlay(alignment: .bottom) { Divider() }
            .onAppear {
                if !store.settings.freePrivacyBannerSeenOnce {
                    store.settings.freePrivacyBannerSeenOnce = true
                }
            }
        }
    }

    // MARK: - Placeholder Giliran Baru (Identik dengan AssistantTurnView — Nol Pergeseran)

    private var pendingTurnPlaceholder: some View {
        let mutedCol: Color = theme.useCustomColors ? ColorHex.color(theme.mutedTextHex) : .secondary
        return VStack(alignment: .leading, spacing: 10) {
            Button {
                store.showActivitySheet = true
                store.hapticSelection()
            } label: {
                HStack(spacing: 8) {
                    if let customImg = PersistenceStore.loadMediaImage(fileName: theme.customAvatarImageFileName) {
                        Image(uiImage: customImg)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 22, height: 22)
                            .clipShape(Circle())
                    } else {
                        Text(store.displayEmoji(for: currentChat))
                            .font(.system(size: 12))
                            .frame(width: 22, height: 22)
                            .background(Color.primary.opacity(0.08), in: Circle())
                    }
                    Text(store.displayPersonaName(for: currentChat))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                }
            }
            .buttonStyle(.plain)

            CalmWorkingIndicatorView(mutedColor: mutedCol) {
                store.showActivitySheet = true
                store.hapticSelection()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Background Layer (Solid / Gradien / Wallpaper Foto)

    @ViewBuilder
    private var chatBackgroundLayer: some View {
        if theme.backgroundMode == "wallpaper",
           let img = PersistenceStore.loadMediaImage(fileName: theme.wallpaperFileName) {
            GeometryReader { geo in
                Image(uiImage: img)
                    .resizable()
                    .scaledToFill()
                    .frame(width: geo.size.width, height: geo.size.height)
                    .blur(radius: theme.wallpaperBlur)
                    .overlay(Color.black.opacity(theme.wallpaperDim))
                    .clipped()
            }
        } else if theme.backgroundMode == "gradient" {
            let rad = theme.gradientAngle * .pi / 180.0
            let dx = cos(rad) * 0.5
            let dy = sin(rad) * 0.5
            LinearGradient(
                colors: [ColorHex.color(theme.gradientStartHex), ColorHex.color(theme.gradientEndHex)],
                startPoint: UnitPoint(x: 0.5 - dx, y: 0.5 - dy),
                endPoint: UnitPoint(x: 0.5 + dx, y: 0.5 + dy)
            )
        } else if theme.useCustomColors {
            ColorHex.color(theme.backgroundHex)
        } else {
            Color(uiColor: .systemBackground)
        }
    }

    /// RONDE96: warna halo di belakang composer = latar chat efektif.
    private var composerHaloColor: Color {
        if theme.backgroundMode == "gradient" {
            return ColorHex.color(theme.gradientEndHex)
        }
        if theme.useCustomColors || theme.backgroundMode == "wallpaper" {
            return ColorHex.color(theme.backgroundHex)
        }
        return Color(uiColor: .systemBackground)
    }

    // MARK: - Header Pill Model Ringkas & Bersih (Muat Utuh + Menu Telepon/Mode)

    private var headerModelPill: some View {
        Button {
            store.showModelSelectorSheet = true
            store.hapticSelection()
        } label: {
            HStack(spacing: 5) {
                if store.settings.avatarConfig.showInChatHeader {
                    AvatarCanvasView(
                        expression: headerAvatarExpression,
                        audioLevel: speech.isSpeaking ? 0.62 : 0.12,
                        config: store.settings.avatarConfig,
                        overrideSize: 16
                    )
                }

                if currentChat.privacyLevel == .secret {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.red)
                } else if store.activeProfileNeedsKey {
                    Image(systemName: "key.slash.fill")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.orange)
                } else if currentChat.teamModeEnabled {
                    Image(systemName: "person.3.fill")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                }

                Text(store.compactHeaderModelTitle)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)

                if !store.activeModelUsageBadge.isEmpty {
                    Text(store.activeModelUsageBadge)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(store.activeModelUsageBadge.contains("429") ? .red : .secondary)
                        .lineLimit(1)
                }

                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .frame(minHeight: 34)
            // RONDE96: pil model permukaan tema (material sistem terang
            // membuat pil abu terang di chat hitam).
            .background(theme.useCustomColors
                        ? ColorHex.color(theme.surfaceHex)
                        : Color(uiColor: .secondarySystemBackground),
                        in: Capsule())
            .overlay(Capsule().stroke(Color.primary.opacity(0.10), lineWidth: 0.8))
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button {
                store.showActivitySheet = true
            } label: {
                Label("Aktivitas & Profil Persona", systemImage: "waveform.path.ecg")
            }
            Button {
                store.showModelSelectorSheet = true
            } label: {
                Label("Pilih Model AI", systemImage: "sparkles")
            }
            Button {
                store.showVoiceCallSheet = true
            } label: {
                Label("Panggilan Suara 2-Arah", systemImage: "phone.fill")
            }
            Button {
                store.showChatModeSheet = true
            } label: {
                Label("Mode, Persona & Skills Chat", systemImage: "slider.horizontal.3")
            }
            Divider()
            Menu("Persona: \(store.displayPersonaName(for: currentChat))") {
                ForEach(store.settings.personas) { p in
                    Button {
                        store.selectPersona(p.id)
                    } label: {
                        Label("\(p.emoji) \(p.name)", systemImage: p.id == store.persona(for: currentChat).id ? "checkmark" : "person")
                    }
                }
            }
            Menu("Privasi: \(currentChat.privacyLevel.shortBadge)") {
                ForEach(PrivacyLevel.allCases) { lvl in
                    Button {
                        store.setCurrentChatPrivacy(lvl)
                    } label: {
                        Label(lvl.label, systemImage: currentChat.privacyLevel == lvl ? "checkmark" : lvl.icon)
                    }
                }
            }
        }
        .accessibilityLabel("Pilih Model AI, saat ini \(store.compactHeaderModelTitle)")
    }

    // MARK: - Empty State Bersih

    private var emptyState: some View {
        let fgColor: Color = theme.useCustomColors
            ? ColorHex.readableTextColor(on: theme.backgroundHex, preferredHex: theme.textHex, autoContrast: theme.autoContrastText)
            : .primary
        let mutedColor: Color = theme.useCustomColors ? ColorHex.color(theme.mutedTextHex) : .secondary

        return VStack(alignment: .leading, spacing: 16) {
            Spacer().frame(height: 16)
            VStack(alignment: .leading, spacing: 4) {
                Text("Halo, Bayu.")
                    .font(.system(size: 26, weight: .bold, design: theme.fontDesign))
                    .foregroundStyle(fgColor)
                Text("\(store.displayPersonaName(for: currentChat)) · \(store.compactHeaderModelTitle)")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(mutedColor)
            }

            if theme.showSuggestionChips {
                let suggestions = [
                    "Buka browser ke news.ycombinator.com, baca 5 topik teratas, dan ringkas untukku",
                    "Jam berapa sekarang dan cek info baterai + sisa storage iPhone-ku",
                    "Simpan ke memori preferensi: aku suka jawaban ringkas Bahasa Indonesia dengan angka konkret",
                    "Bantu rancang arsitektur otomasi 24/7 di PC Ubuntu milikku",
                ]
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(suggestions, id: \.self) { s in
                        Button { store.send(text: s, attachments: []) } label: {
                            HStack(spacing: 10) {
                                Text(s)
                                    .font(.system(size: max(theme.fontSize - 2, 13), design: theme.fontDesign))
                                    .foregroundStyle(fgColor)
                                    .multilineTextAlignment(.leading)
                                Spacer(minLength: 4)
                                Image(systemName: "arrow.up.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(mutedColor)
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 12)
                            .background(
                                theme.useCustomColors
                                    ? ColorHex.color(theme.surfaceHex)
                                    : Color(uiColor: .secondarySystemGroupedBackground),
                                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .stroke(Color.primary.opacity(0.08), lineWidth: 0.8)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Bubble Pesan User Rapi

private struct UserMessageBubble: View {
    let message: Message
    let chatID: UUID
    let containerWidth: CGFloat
    var onEdit: () -> Void
    var onShare: () -> Void
    var onSelectPartialText: () -> Void

    @Environment(AppStore.self) private var store

    private var theme: ThemeConfig { store.settings.theme }

    private var userVerticalPadding: CGFloat {
        switch theme.density {
        case "compact": return 7
        case "relaxed": return 12
        default: return 10
        }
    }

    private var showTime: Bool {
        theme.showTimestamps || store.settings.advanced.showTimestamps
    }

    var body: some View {
        let imageAttachments = message.attachments.filter(\.hasImagePayload)
        let fileAttachments = message.attachments.filter { !$0.hasImagePayload }
        let maxBubbleWidth = max(containerWidth * CGFloat(theme.bubbleMaxWidthPercent / 100.0) - 32, 180)
        let userTextCol: Color? = theme.useCustomColors
            ? ColorHex.readableTextColor(on: theme.userBubbleHex, preferredHex: theme.textHex, autoContrast: theme.autoContrastText)
            : nil

        HStack {
            Spacer(minLength: max(containerWidth - maxBubbleWidth - 32, 28))
            VStack(alignment: .trailing, spacing: 6) {
                if !imageAttachments.isEmpty {
                    VStack(alignment: .trailing, spacing: 6) {
                        ForEach(imageAttachments) { att in
                            Base64ImageView(
                                id: att.id,
                                mediaFileName: att.mediaFileName,
                                base64: att.imageBase64,
                                squareSize: nil,
                                maxBubbleDimension: 200,
                                cornerRadius: CGFloat(theme.bubbleCornerRadius)
                            )
                        }
                    }
                }
                if !fileAttachments.isEmpty {
                    HStack(spacing: 6) {
                        ForEach(fileAttachments) { att in
                            Label(att.fileName, systemImage: "doc.text")
                                .font(.caption2)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(Color(uiColor: .secondarySystemGroupedBackground), in: Capsule())
                        }
                    }
                }
                if !message.content.isEmpty {
                    styledUserBubble(
                        MarkdownView(text: message.content, fontScale: store.settings.fontScale, overrideTextColor: userTextCol)
                            .padding(.horizontal, 14)
                            .padding(.vertical, userVerticalPadding)
                    )
                    .frame(maxWidth: maxBubbleWidth, alignment: .trailing)
                }
                if showTime {
                    Text(message.createdAt.formatted(date: .omitted, time: .shortened))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.tertiary)
                }
            }
        }
        .contextMenu {
            if !message.content.isEmpty {
                Button {
                    Ronde33ClipboardChat.copy(message.content) // ronde33-clipboard-secret-expiry
                    store.hapticSuccess()
                } label: {
                    Label("Salin Pesan", systemImage: "doc.on.doc")
                }
                Button(action: onSelectPartialText) {
                    Label("Pilih Sebagian Teks", systemImage: "selection.pin.in.out")
                }
                Button(action: onEdit) {
                    Label("Edit & Kirim Ulang", systemImage: "pencil")
                }
                Button(action: onShare) {
                    Label("Bagikan", systemImage: "square.and.arrow.up")
                }
            }
            Divider()
            Button(role: .destructive) {
                store.deleteMessage(chatID: chatID, messageID: message.id)
            } label: {
                Label("Hapus Pesan", systemImage: "trash")
            }
        }
    }

    @ViewBuilder
    private func styledUserBubble<Content: View>(_ content: Content) -> some View {
        let radius = CGFloat(theme.bubbleCornerRadius)
        let fillCol = theme.useCustomColors
            ? ColorHex.color(theme.userBubbleHex)
            : Color(uiColor: .secondarySystemGroupedBackground)
        switch store.settings.advanced.bubbleStyle {
        case "flat":
            content.background(fillCol, in: RoundedRectangle(cornerRadius: min(radius, 10), style: .continuous))
        case "outline":
            content
                .background(fillCol, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).stroke(Color.primary.opacity(0.22), lineWidth: 1.0))
        default:
            content
                .background(fillCol, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).stroke(Color.primary.opacity(0.08), lineWidth: 0.8))
        }
    }
}

// MARK: - Satu Giliran Jawaban Asisten (Clean Total Ala Muse: Hanya Persona, Card Browser, Jawaban Akhir & Action Bar)

private struct AssistantTurnView: View {
    let turn: AssistantTurnGroup
    let chatID: UUID
    let isStreaming: Bool
    let isLastAssistant: Bool
    var onShare: () -> Void
    var onSelectPartialText: () -> Void

    @Environment(AppStore.self) private var store
    @Environment(SpeechService.self) private var speech

    @State private var showCopiedCheck = false

    private var theme: ThemeConfig { store.settings.theme }
    private var currentChat: Chat { store.activeChat }

    private var showTime: Bool {
        theme.showTimestamps || store.settings.advanced.showTimestamps
    }

    private var isSpeakingThisTurn: Bool {
        speech.isSpeaking && speech.speakingMessageID == turn.lastMessage.id
    }

    private var shouldShowBrowserCard: Bool {
        if !turn.browserToolCalls.isEmpty { return true }
        if isLastAssistant && store.browser.controlMode != .userIdle { return true }
        return false
    }

    var body: some View {
        let isCardBubble = (theme.assistantStyle == "bubble")
        let radius = CGFloat(theme.bubbleCornerRadius)
        let bgHexForContrast = isCardBubble ? theme.assistantBubbleHex : theme.backgroundHex
        let asstTextCol: Color? = theme.useCustomColors
            ? ColorHex.readableTextColor(on: bgHexForContrast, preferredHex: theme.textHex, autoContrast: theme.autoContrastText)
            : nil
        let mutedCol: Color = theme.useCustomColors ? ColorHex.color(theme.mutedTextHex) : .secondary
        let fullText = turn.combinedContent

        VStack(alignment: .leading, spacing: 10) {
            // 1. Nama + Avatar Persona tampil SEKALI per giliran jawaban (tap buka Aktivitas)
            HStack(spacing: 8) {
                Button {
                    store.showActivitySheet = true
                    store.hapticSelection()
                } label: {
                    HStack(spacing: 8) {
                        if let customImg = PersistenceStore.loadMediaImage(fileName: theme.customAvatarImageFileName) {
                            Image(uiImage: customImg)
                                .resizable()
                                .scaledToFill()
                                .frame(width: 22, height: 22)
                                .clipShape(Circle())
                        } else {
                            Text(store.displayEmoji(for: currentChat))
                                .font(.system(size: 12))
                                .frame(width: 22, height: 22)
                                .background(Color.primary.opacity(0.08), in: Circle())
                        }

                        Text(store.displayPersonaName(for: currentChat))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                    }
                }
                .buttonStyle(.plain)

                if turn.usedMemoryCount > 0 {
                    Button {
                        store.showMemorySheet = true
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "brain")
                            Text("\(turn.usedMemoryCount)")
                        }
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(mutedCol)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.primary.opacity(0.07), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }

                if showTime {
                    Text("· \(turn.lastMessage.createdAt.formatted(date: .omitted, time: .shortened))")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(mutedCol.opacity(0.8))
                }
            }

            // 2. Card Browser seperti Muse tetap tampil langsung di dalam chat
            if shouldShowBrowserCard {
                BrowserChatCardView(
                    browserCalls: turn.browserToolCalls,
                    isStreamingTurn: isStreaming,
                    isLatestTurn: isLastAssistant
                )
            }

            // 3. Teks Jawaban Akhir bersih, atau indikator halus satu baris "Bekerja…" saat agent bekerja
            if !fullText.isEmpty {
                MarkdownView(
                    text: fullText,
                    fontScale: store.settings.fontScale,
                    overrideTextColor: asstTextCol,
                    isStreaming: isStreaming
                )
                .padding(isCardBubble ? 12 : 0)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    isCardBubble
                        ? (theme.useCustomColors ? ColorHex.color(theme.assistantBubbleHex) : Color(uiColor: .secondarySystemGroupedBackground))
                        : Color.clear,
                    in: RoundedRectangle(cornerRadius: radius, style: .continuous)
                )
            } else if isStreaming {
                CalmWorkingIndicatorView(mutedColor: mutedCol) {
                    store.showActivitySheet = true
                    store.hapticSelection()
                }
            } else if !shouldShowBrowserCard {
                if turn.isCancelled {
                    Text("_(dihentikan)_")
                        .font(.caption)
                        .foregroundStyle(mutedCol)
                } else if !turn.allToolCalls.isEmpty || !turn.combinedReasoning.isEmpty {
                    Button {
                        store.showActivitySheet = true
                        store.hapticSelection()
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "waveform.path.ecg")
                                .font(.caption2)
                            Text("Selesai · Lihat detail di Aktivitas")
                                .font(.caption)
                            Image(systemName: "chevron.right")
                                .font(.system(size: 9, weight: .semibold))
                        }
                        .foregroundStyle(mutedCol)
                    }
                    .buttonStyle(.plain)
                }
            }

            // 4. Tombol Lanjutkan & Ulangi saat generasi dihentikan user
            if turn.isCancelled && isLastAssistant && !isStreaming {
                HStack(spacing: 8) {
                    Button {
                        store.continueInterruptedGeneration()
                    } label: {
                        Label("Lanjutkan", systemImage: "play.fill")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(store.prominentTint)
                    .controlSize(.small)

                    Button {
                        store.regenerateLast()
                    } label: {
                        Label("Ulangi", systemImage: "arrow.clockwise")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                .padding(.top, 2)
            }

            // 5. Action Bar bawah jawaban (bebas teks kepotong dengan ViewThatFits)
            if theme.showActionBar && !isStreaming && !fullText.isEmpty {
                assistantActionBar(fullText: fullText, mutedCol: mutedCol)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contextMenu {
            if !fullText.isEmpty {
                Button {
                    copyTurnToClipboard(fullText)
                } label: {
                    Label("Salin Jawaban", systemImage: "doc.on.doc")
                }
                Button(action: onSelectPartialText) {
                    Label("Pilih Sebagian Teks", systemImage: "selection.pin.in.out")
                }
                Button {
                    toggleSpeak(fullText)
                } label: {
                    Label(isSpeakingThisTurn ? "Hentikan Suara" : "Bacakan Suara", systemImage: "speaker.wave.2")
                }
                if isLastAssistant && !store.isGenerating {
                    Button {
                        store.regenerateLast()
                    } label: {
                        Label("Ulangi Jawaban", systemImage: "arrow.clockwise")
                    }
                }
                Button(action: onShare) {
                    Label("Bagikan", systemImage: "square.and.arrow.up")
                }
            }
            if !turn.allToolCalls.isEmpty || !turn.combinedReasoning.isEmpty {
                Button {
                    store.showActivitySheet = true
                } label: {
                    Label("Lihat Aktivitas & Penalaran", systemImage: "waveform.path.ecg")
                }
            }
            Divider()
            Button(role: .destructive) {
                store.deleteMessages(chatID: chatID, messageIDs: turn.messageIDs)
            } label: {
                Label("Hapus Pesan", systemImage: "trash")
            }
        }
    }

    // MARK: - Action Bar & Helpers

    @ViewBuilder
    private func assistantActionBar(fullText: String, mutedCol: Color) -> some View {
        let buttonsRow = HStack(spacing: 4) {
            actionIconButton(
                icon: showCopiedCheck ? "checkmark" : "doc.on.doc",
                tint: showCopiedCheck ? .green : mutedCol,
                label: "Salin jawaban"
            ) {
                copyTurnToClipboard(fullText)
            }

            actionIconButton(
                icon: isSpeakingThisTurn ? "stop.circle.fill" : "speaker.wave.2",
                tint: isSpeakingThisTurn ? .primary : mutedCol,
                label: isSpeakingThisTurn ? "Hentikan pembacaan suara" : "Bacakan jawaban"
            ) {
                toggleSpeak(fullText)
            }

            actionIconButton(
                icon: "selection.pin.in.out",
                tint: mutedCol,
                label: "Pilih sebagian teks",
                action: onSelectPartialText
            )

            if isLastAssistant {
                actionIconButton(
                    icon: "arrow.clockwise",
                    tint: mutedCol,
                    label: "Ulangi jawaban"
                ) {
                    store.regenerateLast()
                }
                .disabled(store.isGenerating)
            }

            actionIconButton(
                icon: "square.and.arrow.up",
                tint: mutedCol,
                label: "Bagikan jawaban",
                action: onShare
            )

            actionIconButton(
                icon: turn.lastMessage.userRating == 1 ? "hand.thumbsup.fill" : "hand.thumbsup",
                tint: turn.lastMessage.userRating == 1 ? .primary : mutedCol,
                label: "Beri nilai bagus"
            ) {
                store.rateMessage(chatID: chatID, messageID: turn.lastMessage.id, rating: 1)
            }

            actionIconButton(
                icon: turn.lastMessage.userRating == -1 ? "hand.thumbsdown.fill" : "hand.thumbsdown",
                tint: turn.lastMessage.userRating == -1 ? .orange : mutedCol,
                label: "Beri nilai kurang"
            ) {
                store.rateMessage(chatID: chatID, messageID: turn.lastMessage.id, rating: -1)
            }
        }
        .font(.caption)

        if theme.showModelBadge && store.settings.showTokenEstimate, let model = turn.modelUsed {
            let shortBadge = cleanedModelFooterBadge(model: model, charCount: fullText.count)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) {
                    buttonsRow
                    Spacer(minLength: 6)
                    Text(shortBadge)
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(mutedCol.opacity(0.75))
                        .lineLimit(1)
                }
                VStack(alignment: .leading, spacing: 2) {
                    buttonsRow
                    Text(shortBadge)
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(mutedCol.opacity(0.75))
                        .lineLimit(1)
                }
            }
        } else {
            buttonsRow
        }
    }

    private func cleanedModelFooterBadge(model: String, charCount: Int) -> String {
        let stripped = model
            .replacingOccurrences(of: "✦ Gratis · ", with: "")
            .replacingOccurrences(of: "Gratis · ", with: "")
        return "\(stripped) · ~\(max(charCount / 4, 1)) tok"
    }

    private func actionIconButton(icon: String, tint: Color, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .foregroundStyle(tint)
                .frame(width: 30, height: 34)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private func toggleSpeak(_ text: String) {
        if isSpeakingThisTurn {
            speech.stopSpeaking()
        } else {
            speech.speak(
                text,
                language: store.settings.ttsLanguage,
                rate: store.settings.ttsRate,
                messageID: turn.lastMessage.id
            )
        }
    }

    private func copyTurnToClipboard(_ text: String) {
        Ronde33ClipboardChat.copy(text) // ronde33-clipboard-secret-expiry
        showCopiedCheck = true
        store.hapticSuccess()
        Task {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            showCopiedCheck = false
        }
    }
}

// MARK: - Indikator Satu Baris Halus "Bekerja…" (Tinggi Kaku, Bebas repeatForever Bocor)

private struct CalmWorkingIndicatorView: View {
    let mutedColor: Color
    var onTap: (() -> Void)? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button {
            onTap?()
        } label: {
            HStack(spacing: 7) {
                if reduceMotion {
                    Circle()
                        .fill(Color.primary.opacity(0.55))
                        .frame(width: 6, height: 6)
                } else {
                    TimelineView(.animation(minimumInterval: 0.10)) { timeline in
                        let t = timeline.date.timeIntervalSinceReferenceDate
                        let alpha = 0.30 + 0.55 * (0.5 + 0.5 * sin(t * 3.4))
                        Circle()
                            .fill(Color.primary.opacity(alpha))
                            .frame(width: 6, height: 6)
                    }
                    .frame(width: 6, height: 6)
                }

                Text("Bekerja…")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(mutedColor)
                    .lineLimit(1)
            }
            .frame(height: 20, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Agent sedang bekerja. Ketuk untuk membuka halaman Aktivitas")
    }
}

// MARK: - Card Browser di Dalam Chat seperti Muse

struct BrowserChatCardView: View {
    let browserCalls: [ToolCallRecord]
    let isStreamingTurn: Bool
    let isLatestTurn: Bool

    @Environment(AppStore.self) private var store

    private struct CardMeta {
        var title: String
        var url: String
        var host: String
        var statusText: String
        var isRunning: Bool
        var isTakeover: Bool
        var hasError: Bool
        var snapshot: UIImage?
    }

    private var meta: CardMeta {
        let browser = store.browser
        let liveActive = isLatestTurn && (isStreamingTurn || browser.controlMode != .userIdle)
        let runningCall = browserCalls.last(where: { $0.status == "running" || $0.status == "pending" })

        var extractedURL = ""
        var extractedTitle = ""

        for call in browserCalls {
            if case .success(let args) = LocalTools.parseArguments(call.argumentsJSON),
               let argURL = args["url"] as? String,
               !argURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                extractedURL = argURL.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if let res = call.result {
                if let parsedURL = Self.extractLineValue(in: res, prefixes: ["URL: ", "URL sekarang: "]) {
                    extractedURL = parsedURL
                } else if let tagURL = Self.extractXMLAttr(in: res, attr: "url") {
                    extractedURL = tagURL
                }
                if let parsedTitle = Self.extractLineValue(in: res, prefixes: ["Judul: "]) {
                    extractedTitle = parsedTitle
                } else if let tagTitle = Self.extractXMLAttr(in: res, attr: "title") {
                    extractedTitle = tagTitle
                }
            }
        }

        if liveActive || extractedURL.isEmpty {
            let liveURL = browser.activeTab.urlString.trimmingCharacters(in: .whitespacesAndNewlines)
            if !liveURL.isEmpty && (extractedURL.isEmpty || liveActive) {
                extractedURL = liveURL
            }
        }
        if liveActive || extractedTitle.isEmpty {
            let liveTitle = browser.activeTab.title.trimmingCharacters(in: .whitespacesAndNewlines)
            if !liveTitle.isEmpty && liveTitle != "Tab Baru" && (extractedTitle.isEmpty || liveActive) {
                extractedTitle = liveTitle
            }
        }

        let normalizedURL: String = {
            if extractedURL.isEmpty { return "" }
            if extractedURL.contains("://") { return extractedURL }
            return "https://" + extractedURL
        }()

        let host: String = {
            if let h = URL(string: normalizedURL)?.host, !h.isEmpty {
                return h.hasPrefix("www.") ? String(h.dropFirst(4)) : h
            }
            return extractedURL.isEmpty ? "Browser" : extractedURL
        }()

        let cleanTitle = extractedTitle.isEmpty ? host : extractedTitle
        let isTakeover = isLatestTurn && browser.controlMode == .userTakeover
        let isWorking = (isStreamingTurn && runningCall != nil) || (isLatestTurn && browser.controlMode == .agentWorking)
        let hasError = !isWorking && browserCalls.last?.isError == true

        let stepStatus: String = {
            if isTakeover {
                return "Mode Ambil Alih manual"
            }
            if isWorking {
                if isLatestTurn && !browser.currentAgentActionLabel.isEmpty {
                    return browser.currentAgentActionLabel
                }
                return Self.stepLabel(for: runningCall?.name ?? browserCalls.last?.name ?? "")
            }
            if hasError {
                return "Perlu dicek di tab"
            }
            return "Selesai"
        }()

        // Cari thumbnail screenshot dari tab yang cocok atau snapshot workspace
        let matchedSnapshot: UIImage? = {
            if isLatestTurn, let snap = browser.activeTab.snapshotImage {
                return snap
            }
            if !host.isEmpty,
               let tab = browser.tabs.first(where: { $0.urlString.localizedCaseInsensitiveContains(host) }),
               let snap = tab.snapshotImage {
                return snap
            }
            if browserCalls.contains(where: { $0.name == "browser_screenshot" && !$0.isError }) {
                let fileURL = PersistenceStore.agentWorkspace.appendingPathComponent("browser_snapshot.jpg")
                if let data = try? CappedFile.data(at: fileURL, maxBytes: CappedFile.snapshotMaxBytes),
                   let img = CappedImage.decode(data, maxPixelSize: CappedImage.chatMediaMaxPixel,
                                                maxInputBytes: CappedFile.snapshotMaxBytes) {
                    return img
                }
            }
            return nil
        }()

        return CardMeta(
            title: cleanTitle,
            url: normalizedURL,
            host: host,
            statusText: stepStatus,
            isRunning: isWorking,
            isTakeover: isTakeover,
            hasError: hasError,
            snapshot: matchedSnapshot
        )
    }

    var body: some View {
        let info = meta
        let theme = store.settings.theme
        let cardBg = theme.useCustomColors
            ? ColorHex.color(theme.surfaceHex)
            : Color(uiColor: .secondarySystemGroupedBackground)

        VStack(alignment: .leading, spacing: 10) {
            // Header kartu: Favicon / inisial situs + Judul + URL
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.primary.opacity(0.08))
                        .frame(width: 34, height: 34)
                    if let firstChar = info.host.first, firstChar.isLetter {
                        Text(String(firstChar).uppercased())
                            .font(.system(size: 14, weight: .bold, design: .rounded))
                            .foregroundStyle(.primary)
                    } else {
                        Image(systemName: "globe")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.primary)
                    }
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(info.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(info.host)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                Image(systemName: "globe")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(info.isRunning ? store.brandBlueColor : .secondary)
            }

            // Thumbnail screenshot bila tersedia
            if let snapshot = info.snapshot {
                Button {
                    openCardTab(url: info.url)
                } label: {
                    Image(uiImage: snapshot)
                        .resizable()
                        .scaledToFill()
                        .frame(maxWidth: .infinity)
                        .frame(height: 112)
                        .clipped()
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .stroke(Color.primary.opacity(0.08), lineWidth: 0.8)
                        )
                }
                .buttonStyle(.plain)
            }

            // Baris bawah: Status langkah + Tombol Lihat Tab & Ambil Alih (Adaptif Dynamic Type AX3)
            let statusIndicator = HStack(spacing: 6) {
                if info.isRunning {
                    ProgressView()
                        .controlSize(.mini)
                } else {
                    Circle()
                        .fill(info.isTakeover ? Color.orange : (info.hasError ? Color.orange : Color.green))
                        .frame(width: 6, height: 6)
                }
                Text(info.statusText)
                    .font(.caption)
                    .foregroundStyle(info.isTakeover ? .orange : .secondary)
                    .lineLimit(2)
            }

            let cardActionButtons = HStack(spacing: 8) {
                Button {
                    openCardTab(url: info.url)
                } label: {
                    Text("Lihat Tab")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 12)
                        .frame(minHeight: 36)
                        .background(Color.primary.opacity(0.09), in: Capsule())
                }
                .buttonStyle(.plain)

                if info.isTakeover {
                    Button {
                        store.handOverBrowserToAgent(autoContinueInChat: true)
                    } label: {
                        Text("Serahkan")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12)
                            .frame(minHeight: 36)
                            .background(Color.orange, in: Capsule())
                    }
                    .buttonStyle(.plain)
                } else {
                    Button {
                        if !isLatestTurn && !info.url.isEmpty {
                            store.browser.activeTab.load(info.url)
                        }
                        store.takeOverBrowserFromAgent()
                        store.openBrowser()
                    } label: {
                        Text("Ambil Alih")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(info.isRunning ? .white : store.accentForegroundColor)
                            .padding(.horizontal, 12)
                            .frame(minHeight: 36)
                            .background(
                                info.isRunning ? store.brandBlueColor : store.accentColor,
                                in: Capsule()
                            )
                    }
                    .buttonStyle(.plain)
                }
            }

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    statusIndicator
                    Spacer(minLength: 4)
                    cardActionButtons
                }
                VStack(alignment: .leading, spacing: 8) {
                    statusIndicator
                    cardActionButtons
                }
            }
        }
        .padding(12)
        .background(cardBg, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(
                    info.isRunning ? store.brandBlueColor.opacity(0.45) : Color.primary.opacity(0.10),
                    lineWidth: info.isRunning ? 1.1 : 0.8
                )
        )
    }

    private func openCardTab(url: String) {
        if isLatestTurn || url.isEmpty {
            store.openBrowser()
        } else {
            store.openBrowser(url: url)
        }
    }

    private static func stepLabel(for toolName: String) -> String {
        switch toolName {
        case "browser_navigate", "browser_open": return "Membuka halaman…"
        case "browser_read_dom": return "Membaca halaman…"
        case "browser_wait": return "Menunggu balasan halaman…"
        case "browser_click": return "Mengklik elemen…"
        case "browser_type": return "Mengetik input…"
        case "browser_scroll": return "Menggulir halaman…"
        case "browser_screenshot": return "Mengambil tangkapan layar…"
        case "browser_chat_turn": return "Diskusi satu putaran…"
        case "browser_tabs": return "Mengelola tab…"
        default: return "Mengoperasikan browser…"
        }
    }

    private static func extractLineValue(in text: String, prefixes: [String]) -> String? {
        for rawLine in text.components(separatedBy: .newlines).prefix(10) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            for p in prefixes where trimmed.hasPrefix(p) {
                let val = String(trimmed.dropFirst(p.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                if !val.isEmpty { return val }
            }
        }
        return nil
    }

    private static func extractXMLAttr(in text: String, attr: String) -> String? {
        let token = "\(attr)=\""
        guard let range = text.range(of: token) else { return nil }
        let tail = text[range.upperBound...]
        guard let endQuote = tail.firstIndex(of: "\"") else { return nil }
        let val = String(tail[..<endQuote]).trimmingCharacters(in: .whitespacesAndNewlines)
        return val.isEmpty ? nil : val
    }
}

// MARK: - Sheet Mode & Konteks Chat (Pengganti Baris Chip di Bawah Header)

struct ChatModeOptionsSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let currentChat = store.activeChat
        let activeSkillsList = store.activeSkills(for: currentChat)

        NavigationStack {
            List {
                Section("Aksi Cepat") {
                    Button {
                        dismiss()
                        Task { @MainActor in
                            try? await Task.sleep(nanoseconds: 280_000_000)
                            store.showActivitySheet = true
                        }
                    } label: {
                        Label("Aktivitas & Log Agent (\(store.activityItems.count))", systemImage: "waveform.path.ecg")
                    }

                    Button {
                        dismiss()
                        Task { @MainActor in
                            try? await Task.sleep(nanoseconds: 280_000_000)
                            store.showVoiceCallSheet = true
                        }
                    } label: {
                        Label("Panggilan Suara 2-Arah", systemImage: "phone.fill")
                    }

                    Button {
                        dismiss()
                        Task { @MainActor in
                            try? await Task.sleep(nanoseconds: 280_000_000)
                            store.openBrowser()
                        }
                    } label: {
                        Label("Buka Browser (\(store.browser.tabs.count) tab)", systemImage: "globe")
                    }

                    Button {
                        dismiss()
                        Task { @MainActor in
                            try? await Task.sleep(nanoseconds: 280_000_000)
                            store.showMemorySheet = true
                        }
                    } label: {
                        Label("Memori Sejati (\(store.memoriesV3.count) item)", systemImage: "brain.head.profile")
                    }
                }

                Section {
                    ForEach(PrivacyLevel.allCases) { level in
                        Button {
                            store.setCurrentChatPrivacy(level)
                        } label: {
                            HStack {
                                Label(level.label, systemImage: level.icon)
                                    .foregroundStyle(level == .secret ? .red : .primary)
                                Spacer()
                                if currentChat.privacyLevel == level {
                                    Image(systemName: "checkmark")
                                        .font(.caption.weight(.bold))
                                        .foregroundStyle(.primary)
                                }
                            }
                        }
                    }
                } header: {
                    Text("Privasi Chat Ini")
                } footer: {
                    Text(currentChat.privacyLevel.explanation)
                }

                Section("Mode Multi-Agent") {
                    Toggle("Tim Agent Paralel (Riset + Coder + Reviewer)", isOn: Binding(
                        get: { store.currentChatTeamMode },
                        set: { _ in store.toggleCurrentChatTeamMode() }
                    ))
                    .tint(store.prominentTint)
                }

                Section("Persona Aktif") {
                    ForEach(store.settings.personas) { persona in
                        let isSelected = (persona.id == store.persona(for: currentChat).id)
                        Button {
                            store.selectPersona(persona.id)
                            store.hapticSelection()
                        } label: {
                            HStack(spacing: 10) {
                                Text(persona.emoji)
                                Text(persona.name)
                                    .foregroundStyle(.primary)
                                    .fontWeight(isSelected ? .semibold : .regular)
                                Spacer()
                                if isSelected {
                                    Image(systemName: "checkmark")
                                        .font(.caption.weight(.bold))
                                        .foregroundStyle(.primary)
                                }
                            }
                        }
                    }
                }

                Section("Skills Chat Ini (\(activeSkillsList.count) Aktif)") {
                    ForEach(store.settings.skills) { skill in
                        let isOn = activeSkillsList.contains(where: { $0.id == skill.id })
                        Button {
                            store.toggleSkillForCurrentChat(skill.id)
                        } label: {
                            HStack(spacing: 10) {
                                Text(skill.emoji)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(skill.name)
                                        .font(.subheadline)
                                        .foregroundStyle(.primary)
                                    if !skill.summary.isEmpty {
                                        Text(skill.summary)
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                }
                                Spacer()
                                Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(isOn ? .primary : .secondary)
                            }
                        }
                    }
                }
            }
            .navigationTitle("Mode & Konteks Chat")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Selesai") { dismiss() }
                        .fontWeight(.semibold)
                }
            }
        }
    }
}

struct ShareText: Identifiable {
    let id = UUID()
    let text: String
}

struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}

// MARK: - Sheet Persetujuan Native Out-of-Band untuk Tool Mutasi & PC Ubuntu (Argumen Lengkap + Dynamic Type Safe)

struct ToolConfirmationSheet: View {
    let call: ToolCallRecord
    let targetBanner: String?
    var onApprove: () -> Void
    var onDeny: () -> Void

    @Environment(AppStore.self) private var store

    private var isRemotePCTool: Bool {
        call.name.hasPrefix("pc_") || call.name.hasPrefix("vm_") || call.name == "gmail_pc"
    }

    private var detectedRiskWarning: String? {
        let policy = PCCommandPolicyGate.evaluateAgentCall(toolName: call.name, argumentsJSON: call.argumentsJSON)
        if let blockReason = policy.blockReason {
            return "Diblokir Policy Gate: \(blockReason)"
        }
        if !policy.riskWarnings.isEmpty {
            return "Perhatian Keamanan:\n• " + policy.riskWarnings.joined(separator: "\n• ")
        }
        let lower = call.argumentsJSON.lowercased()
        let highRiskTokens = ["rm ", "rm\t", "sudo ", "mkfs", "dd ", ".ssh", "curl ", "wget ", "| sh", "| bash", "delete", "chmod "]
        let matched = highRiskTokens.filter { lower.contains($0) }
        guard !matched.isEmpty else { return nil }
        return "Perhatian: argumen mengandung kata kunci sensitif/destruktif (\(matched.joined(separator: ", "))). Periksa argumen mentah di bawah dengan teliti sebelum menyetujui."
    }

    private var formattedArguments: String {
        let trimmed = call.argumentsJSON.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let data = trimmed.data(using: .utf8),
              let obj = try? CappedJSON.parseObject(with: data),
              let pretty = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]),
              let str = String(data: pretty, encoding: .utf8) else {
            return trimmed.isEmpty ? "{}" : trimmed
        }
        return str
    }

    var body: some View {
        let spec = LocalTools.spec(call.name, settings: store.settings)
        NavigationStack {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: isRemotePCTool ? "desktopcomputer.trianglebadge.exclamationmark" : "exclamationmark.shield.fill")
                        .font(.title2)
                        .foregroundStyle(isRemotePCTool ? .red : .orange)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(spec?.label ?? call.name)
                            .font(.headline)
                            .lineLimit(nil)
                        Text("Tool: \(call.name)")
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                    }
                }

                if let banner = targetBanner {
                    Text(banner)
                        .font(.caption.weight(.bold))
                        .foregroundStyle(isRemotePCTool ? .red : .orange)
                        .lineLimit(nil)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background((isRemotePCTool ? Color.red : Color.orange).opacity(0.12),
                                    in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }

                if let warn = detectedRiskWarning {
                    Text(warn)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.red)
                        .lineLimit(nil)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.red.opacity(0.10), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }

                Text("Argumen Mentah Lengkap (\(formattedArguments.count) karakter)")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)

                ScrollView {
                    Text(formattedArguments)
                        .font(.caption.monospaced())
                        .foregroundStyle(.primary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                }
                .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) {
                        denyButton
                        approveButton
                    }
                    VStack(spacing: 10) {
                        approveButton
                        denyButton
                    }
                }

                if isRemotePCTool {
                    Button(role: .destructive) {
                        store.triggerPCEmergencyKillSwitch()
                    } label: {
                        Label("Kill-Switch Darurat: Putus PTY & Kunci Semua Tool PC", systemImage: "xmark.octagon.fill")
                            .font(.caption.weight(.bold))
                            .frame(maxWidth: .infinity, minHeight: 38)
                    }
                    .buttonStyle(.bordered)
                }
            }
            .padding(18)
            .navigationTitle("Konfirmasi Izin Tool")
            .navigationBarTitleDisplayMode(.inline)
        }
        .presentationDetents([.medium, .large])
        .interactiveDismissDisabled()
    }

    // ronde33-approve-disabled-when-blocked
    private var policyBlocked: Bool {
        PCCommandPolicyGate.evaluateAgentCall(toolName: call.name,
                                              argumentsJSON: call.argumentsJSON).blockReason != nil
    }

    private var denyButton: some View {
        Button(role: .cancel, action: onDeny) {
            Text("Tolak")
                .fontWeight(.semibold)
                .frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(.bordered)
    }

    private var approveButton: some View {
        // ronde33-approve-disabled-when-blocked
        Button(action: onApprove) {
            Text(policyBlocked ? "Terblokir Policy Gate" : "Setujui & Jalankan")
                .fontWeight(.bold)
                .frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(.borderedProminent)
        .tint(isRemotePCTool ? .orange : store.prominentTint)
        .disabled(policyBlocked)
    }
}
