import SwiftUI
import UIKit

private struct ChatBottomMaxYKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

struct ChatThreadView: View {
    @Environment(AppStore.self) private var store
    @Environment(SpeechService.self) private var speech
    @State private var showProviderKeySheet = false
    @State private var editingMessage: Message?
    @State private var editText = ""
    @State private var shareText: ShareText?
    @State private var selectingTextItem: ShareText?
    @State private var isPinnedToBottom = true
    @State private var lastAutoScrollAt: Date = .distantPast

    private var currentChat: Chat { store.activeChat }
    private var theme: ThemeConfig { store.settings.theme }

    private var visibleMessages: [Message] {
        currentChat.messages.filter { $0.role != .tool }
    }

    private var lastAssistantID: UUID? {
        visibleMessages.last(where: { $0.role == .assistant })?.id
    }

    private var isCurrentChatGenerating: Bool {
        store.isGenerating && store.generatingChatID == currentChat.id
    }

    private var headerAvatarExpression: AvatarExpression {
        if speech.isSpeaking { return .speaking }
        if speech.isRecording { return .listening }
        if isCurrentChatGenerating { return .thinking }
        return .idle
    }

    private var streamingPhaseLabel: String {
        if let tool = store.toolStatus, !tool.isEmpty {
            return tool
        }
        if let last = visibleMessages.last, last.role == .assistant {
            if !last.content.isEmpty {
                return "\(store.displayPersonaName(for: currentChat)) menulis jawaban…"
            }
            if let r = last.reasoning, !r.isEmpty {
                return "\(store.displayPersonaName(for: currentChat)) sedang bernalar…"
            }
        }
        return "Menghubungkan ke \(store.isFreeMode ? "model" : store.settings.activeProfile.name)…"
    }

    private var threadSpacing: CGFloat {
        switch theme.density {
        case "compact": return 10
        case "relaxed": return 26
        default:
            switch store.settings.advanced.messageDensity {
            case "rapat": return 10
            case "lega": return 26
            default: return 18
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
                if !store.syncService.isOnline {
                    offlineNonBlockingPill
                }

                if theme.toolbarPosition != "bottom" {
                    quickContextBar
                }

                if store.browser.controlMode != .userIdle {
                    liveBrowserOperatorBanner
                }

                if store.isFreeMode && !store.settings.hideFreePrivacyBanner && currentChat.privacyLevel != .secret {
                    freeGatewayPrivacyBanner
                }

                if let humanErr = store.lastHumanError {
                    humanErrorActionCard(humanErr)
                } else if let banner = store.errorBanner {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        Text(banner).font(.caption).lineLimit(3)
                        Spacer()
                        Button {
                            store.errorBanner = nil
                        } label: {
                            Image(systemName: "xmark")
                                .frame(width: 34, height: 34)
                        }
                    }
                    .padding(.horizontal, 14).padding(.vertical, 6)
                    .background(Color.orange.opacity(0.14))
                }

                GeometryReader { outerGeo in
                    let viewportHeight = outerGeo.size.height
                    let viewportWidth = outerGeo.size.width
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: threadSpacing) {
                                if visibleMessages.isEmpty {
                                    emptyState
                                }
                                ForEach(visibleMessages) { message in
                                    let streamingThis = isCurrentChatGenerating && store.streamingMessageID == message.id
                                    MessageBubble(
                                        message: message,
                                        chatID: currentChat.id,
                                        containerWidth: min(viewportWidth, 760),
                                        isStreaming: streamingThis,
                                        isLastAssistant: message.id == lastAssistantID,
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
                                }

                                if !store.teamProgress.isEmpty && isCurrentChatGenerating {
                                    teamAgentProgressCard
                                }

                                if isCurrentChatGenerating {
                                    ShimmerStatusRow(
                                        text: streamingPhaseLabel,
                                        accentColor: store.accentColor
                                    )
                                    .id("typing")
                                }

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
                            .padding(.vertical, 14)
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
                                // Drag jari ke bawah = user sedang menggulir naik membaca teks atas -> kunci jangan tarik paksa!
                                if value.translation.height > 10 {
                                    isPinnedToBottom = false
                                }
                            }
                        )
                        .onPreferenceChange(ChatBottomMaxYKey.self) { maxY in
                            guard maxY > 0 else { return }
                            let nearBottom = maxY <= viewportHeight + 52
                            if nearBottom && !isPinnedToBottom {
                                isPinnedToBottom = true
                            } else if maxY > viewportHeight + 120 && isPinnedToBottom && !isCurrentChatGenerating {
                                isPinnedToBottom = false
                            }
                        }
                        .onChange(of: visibleMessages.last?.content) { _, _ in
                            throttledAutoScroll(proxy: proxy)
                        }
                        .onChange(of: visibleMessages.last?.reasoning) { _, _ in
                            throttledAutoScroll(proxy: proxy)
                        }
                        .onChange(of: visibleMessages.count) { oldCount, newCount in
                            if newCount > oldCount {
                                isPinnedToBottom = true
                                proxy.scrollTo("bottom", anchor: .bottom)
                            }
                        }
                        .onChange(of: store.selectedChatID) { _, _ in
                            isPinnedToBottom = true
                            proxy.scrollTo("bottom", anchor: .bottom)
                        }
                        .overlay(alignment: .bottomTrailing) {
                            if !isPinnedToBottom && !visibleMessages.isEmpty {
                                Button {
                                    isPinnedToBottom = true
                                    store.hapticSelection()
                                    if theme.animationsEnabled {
                                        withAnimation(.easeOut(duration: 0.2)) {
                                            proxy.scrollTo("bottom", anchor: .bottom)
                                        }
                                    } else {
                                        proxy.scrollTo("bottom", anchor: .bottom)
                                    }
                                } label: {
                                    Image(systemName: "chevron.down")
                                        .font(.system(size: 16, weight: .bold))
                                        .foregroundStyle(.primary)
                                        .frame(width: 44, height: 44)
                                        .background(.regularMaterial, in: Circle())
                                        .overlay(Circle().stroke(Color.primary.opacity(0.12), lineWidth: 0.9))
                                        .shadow(color: .black.opacity(0.12), radius: 8, x: 0, y: 3)
                                }
                                .buttonStyle(.plain)
                                .padding(.trailing, 16)
                                .padding(.bottom, 12)
                                .transition(.scale(scale: 0.85).combined(with: .opacity))
                                .accessibilityLabel("Lompat ke pesan paling bawah")
                            }
                        }
                        .animation(.easeOut(duration: 0.18), value: isPinnedToBottom)
                    }
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                if theme.toolbarPosition == "bottom" {
                    quickContextBar
                        .background(.ultraThinMaterial)
                }
                ComposerView()
            }
        }
        .navigationTitle(currentChat.title == "Chat baru" ? "bays.Ai" : currentChat.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) { headerModelPill }
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    store.openBrowser()
                } label: {
                    ZStack(alignment: .topTrailing) {
                        Image(systemName: "globe")
                        if store.browser.controlMode == .agentWorking {
                            Circle()
                                .fill(ColorHex.color("#0A84FF"))
                                .frame(width: 7, height: 7)
                                .offset(x: 3, y: -2)
                        }
                    }
                    .frame(minWidth: 38, minHeight: 44)
                }
                .accessibilityLabel("Buka Browser Mises")

                Button {
                    store.showVoiceCallSheet = true
                    store.hapticSelection()
                } label: {
                    Image(systemName: "phone.circle")
                        .frame(minWidth: 38, minHeight: 44)
                }
                .accessibilityLabel("Panggilan Suara Dua Arah")

                Button {
                    store.newChat()
                } label: {
                    Image(systemName: "square.and.pencil")
                        .frame(minWidth: 38, minHeight: 44)
                }
                .accessibilityLabel("Chat Baru")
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
        // 1. Konfirmasi Tool Mutasi + Target PC Banner
        .alert("Izinkan eksekusi tool?", isPresented: Binding(
            get: { store.pendingToolConfirmation != nil },
            set: { if !$0 { store.resolveToolConfirmation(false) } }
        )) {
            Button("Tolak", role: .cancel) { store.resolveToolConfirmation(false) }
            Button("Izinkan") { store.resolveToolConfirmation(true) }
        } message: {
            if let call = store.pendingToolConfirmation {
                let targetPrefix = store.pendingToolTargetBanner.map { "[\($0)]\n\n" } ?? ""
                let label = LocalTools.spec(call.name, settings: store.settings)?.label ?? call.name
                Text("\(targetPrefix)\(label)\n\n\(String(call.argumentsJSON.prefix(380)))")
            }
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
        guard now.timeIntervalSince(lastAutoScrollAt) >= 0.08 else { return }
        lastAutoScrollAt = now
        proxy.scrollTo("bottom", anchor: .bottom)
    }

    // MARK: - Pill Offline, Live Browser Banner, & Human Error Action Card

    private var offlineNonBlockingPill: some View {
        HStack(spacing: 6) {
            Image(systemName: "wifi.slash")
                .font(.caption2.weight(.bold))
            Text("Offline · Pesan baru akan masuk Antrean Outbox otomatis")
                .font(.caption2.weight(.semibold))
            Spacer()
        }
        .foregroundStyle(.orange)
        .padding(.horizontal, 14)
        .padding(.vertical, 5)
        .background(Color.orange.opacity(0.12))
    }

    private var liveBrowserOperatorBanner: some View {
        let isWorking = (store.browser.controlMode == .agentWorking)
        return HStack(spacing: 8) {
            Image(systemName: isWorking ? "globe.badge.chevron.backward" : "hand.raised.fill")
                .font(.caption.weight(.bold))
                .foregroundStyle(isWorking ? ColorHex.color("#0A84FF") : .orange)

            VStack(alignment: .leading, spacing: 1) {
                Text(isWorking ? "Agent sedang bekerja di Browser" : "Browser dalam mode Ambil Alih manual")
                    .font(.caption.weight(.bold))
                Text(isWorking ? store.browser.currentAgentActionLabel : store.browser.activeTab.title)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer()

            Button {
                store.openBrowser()
            } label: {
                Text("Lihat Tab")
                    .font(.caption2.weight(.bold))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                    .background(Color.primary.opacity(0.08), in: Capsule())
            }
            .buttonStyle(.plain)

            if isWorking {
                Button {
                    store.takeOverBrowserFromAgent()
                    store.openBrowser()
                } label: {
                    Text("Ambil Alih")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(ColorHex.color("#0A84FF"), in: Capsule())
                }
                .buttonStyle(.plain)
            } else {
                Button {
                    store.handOverBrowserToAgent(autoContinueInChat: false)
                } label: {
                    Text("Serahkan")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color.orange, in: Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .overlay(alignment: .bottom) { Divider() }
    }

    private func humanErrorActionCard(_ info: HumanErrorInfo) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.circle.fill")
                    .foregroundStyle(.orange)
                Text(info.title)
                    .font(.caption.weight(.bold))
                Spacer()
                Button {
                    store.lastHumanError = nil
                    store.errorBanner = nil
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption2.weight(.bold))
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)
            }

            Text(info.message)
                .font(.caption2)
                .foregroundStyle(.secondary)

            HStack(spacing: 8) {
                if info.needsAPIKey {
                    Button {
                        showProviderKeySheet = true
                    } label: {
                        Label("Pasang API Key", systemImage: "key.fill")
                            .font(.caption2.weight(.bold))
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }

                if info.suggestFreeMode {
                    Button {
                        store.settings.modelMode = "free"
                        store.lastHumanError = nil
                        store.errorBanner = nil
                        store.regenerateLast()
                    } label: {
                        Label("Pakai Gratis", systemImage: "sparkles")
                            .font(.caption2.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                if info.canRetry && !visibleMessages.isEmpty {
                    Button {
                        store.lastHumanError = nil
                        store.errorBanner = nil
                        store.regenerateLast()
                    } label: {
                        Label("Coba Lagi", systemImage: "arrow.clockwise")
                            .font(.caption2.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .overlay(alignment: .bottom) { Divider() }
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

    // MARK: - Header Pill, Quick Context Bar, Privacy Banner & Team Progress

    private var headerModelPill: some View {
        Button {
            store.showModelSelectorSheet = true
            store.hapticSelection()
        } label: {
            HStack(spacing: 6) {
                if store.settings.avatarConfig.showInChatHeader {
                    AvatarCanvasView(
                        expression: headerAvatarExpression,
                        audioLevel: speech.isSpeaking ? 0.62 : 0.12,
                        config: store.settings.avatarConfig,
                        overrideSize: 24
                    )
                } else {
                    Text(store.displayEmoji(for: currentChat))
                        .font(.system(size: 13))
                }

                if store.activeProfileNeedsKey {
                    Image(systemName: "key.slash.fill")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.orange)
                }

                Text(store.activeModelPillTitle)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .frame(minHeight: 36)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(Capsule().stroke(Color.primary.opacity(0.08), lineWidth: 0.8))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Pilih Model AI, saat ini \(store.activeModelPillTitle)")
    }

    private var quickContextBar: some View {
        let activeSkillsList = store.activeSkills(for: currentChat)
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                // Tombol Cepat Browser Mises
                Button {
                    store.openBrowser()
                } label: {
                    Label("Browser", systemImage: "globe")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(Color(uiColor: .secondarySystemGroupedBackground), in: Capsule())
                        .overlay(Capsule().stroke(Color.primary.opacity(0.08), lineWidth: 0.8))
                }
                .buttonStyle(.plain)

                // Privacy Gate Picker per Chat
                Menu {
                    ForEach(PrivacyLevel.allCases) { lvl in
                        Button {
                            store.setCurrentChatPrivacy(lvl)
                        } label: {
                            Label(lvl.label, systemImage: currentChat.privacyLevel == lvl ? "checkmark" : lvl.icon)
                        }
                    }
                } label: {
                    Label(currentChat.privacyLevel.shortBadge, systemImage: currentChat.privacyLevel.icon)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(currentChat.privacyLevel == .secret ? .red : .primary)
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(
                            currentChat.privacyLevel == .secret
                                ? Color.red.opacity(0.15)
                                : Color(uiColor: .secondarySystemGroupedBackground),
                            in: Capsule()
                        )
                        .overlay(Capsule().stroke(Color.primary.opacity(0.08), lineWidth: 0.8))
                }

                // Multi-Agent "Tim Agent" Toggle
                Button {
                    store.toggleCurrentChatTeamMode()
                } label: {
                    Label("Tim Agent", systemImage: currentChat.teamModeEnabled ? "person.3.fill" : "person.3")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(currentChat.teamModeEnabled ? .white : .primary)
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(
                            currentChat.teamModeEnabled
                                ? store.accentColor
                                : Color(uiColor: .secondarySystemGroupedBackground),
                            in: Capsule()
                        )
                        .overlay(Capsule().stroke(Color.primary.opacity(0.08), lineWidth: 0.8))
                }
                .buttonStyle(.plain)

                // Persona Picker
                Menu {
                    ForEach(store.settings.personas) { p in
                        Button {
                            store.selectPersona(p.id)
                        } label: {
                            Label("\(p.emoji) \(p.name)", systemImage: p.id == store.persona(for: currentChat).id ? "checkmark" : "person")
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(store.displayEmoji(for: currentChat))
                        Text(store.displayPersonaName(for: currentChat))
                    }
                    .font(.caption2.weight(.medium))
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(Color(uiColor: .secondarySystemGroupedBackground), in: Capsule())
                    .overlay(Capsule().stroke(Color.primary.opacity(0.08), lineWidth: 0.8))
                }

                // Skills Menu per Chat
                Menu {
                    ForEach(store.settings.skills) { sk in
                        let on = activeSkillsList.contains(where: { $0.id == sk.id })
                        Button {
                            store.toggleSkillForCurrentChat(sk.id)
                        } label: {
                            Label("\(sk.emoji) \(sk.name)", systemImage: on ? "checkmark.circle.fill" : "circle")
                        }
                    }
                } label: {
                    Label(activeSkillsList.isEmpty ? "Skills" : "Skills (\(activeSkillsList.count))",
                          systemImage: "sparkles")
                        .font(.caption2.weight(.medium))
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(
                            activeSkillsList.isEmpty
                                ? Color(uiColor: .secondarySystemGroupedBackground)
                                : store.accentColor.opacity(0.16),
                            in: Capsule()
                        )
                        .overlay(Capsule().stroke(Color.primary.opacity(0.08), lineWidth: 0.8))
                }

                // Memori
                Button {
                    store.showMemorySheet = true
                } label: {
                    Label("Memori (\(store.memoriesV3.count))", systemImage: "brain.head.profile")
                        .font(.caption2.weight(.medium))
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(Color(uiColor: .secondarySystemGroupedBackground), in: Capsule())
                        .overlay(Capsule().stroke(Color.primary.opacity(0.08), lineWidth: 0.8))
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
        }
    }

    private var freeGatewayPrivacyBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "info.circle.fill").foregroundStyle(store.accentColor).font(.caption)
            Text("Mode Gratis memakai gateway publik. Ubah ke Mode Secret untuk data sensitif (otomatis ke Ollama PC / API milikmu).")
                .font(.caption2)
                .foregroundStyle(.secondary)
            Spacer()
            Button {
                store.settings.hideFreePrivacyBanner = true
            } label: {
                Image(systemName: "xmark")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .frame(width: 28, height: 28)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 4)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
    }

    private var teamAgentProgressCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Tim Agent Paralel Berjalan", systemImage: "person.3.sequence.fill")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(store.accentColor)
                Spacer()
            }
            ForEach(store.teamProgress) { item in
                HStack(spacing: 8) {
                    Image(systemName: item.role == .researcher ? "magnifyingglass" : (item.role == .coder ? "chevron.left.forwardslash.chevron.right" : "checkmark.shield"))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(store.accentColor)
                        .frame(width: 20)
                    VStack(alignment: .leading, spacing: 1) {
                        HStack {
                            Text(item.role.label).font(.caption.weight(.semibold))
                            if !item.modelLabel.isEmpty {
                                Text("· \(item.modelLabel)").font(.caption2).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(item.stepInfo)
                                .font(.caption2.monospaced())
                                .foregroundStyle(item.status == "done" ? .green : (item.status == "error" ? .red : .orange))
                        }
                        if !item.output.isEmpty {
                            Text(item.output).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                }
            }
        }
        .padding(12)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Color.primary.opacity(0.08)))
    }

    private var emptyState: some View {
        let fgColor: Color = theme.useCustomColors
            ? ColorHex.readableTextColor(on: theme.backgroundHex, preferredHex: theme.textHex, autoContrast: theme.autoContrastText)
            : .primary
        let mutedColor: Color = theme.useCustomColors ? ColorHex.color(theme.mutedTextHex) : .secondary

        return VStack(alignment: .leading, spacing: 16) {
            Spacer().frame(height: 18)
            HStack(spacing: 14) {
                if store.settings.avatarConfig.showInChatHeader {
                    AvatarCanvasView(
                        expression: .idle,
                        audioLevel: 0.05,
                        config: store.settings.avatarConfig,
                        overrideSize: 60
                    )
                } else {
                    Text(store.displayEmoji(for: currentChat)).font(.system(size: 44))
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("Halo, Bayu.")
                        .font(.system(size: 26, weight: .bold, design: theme.fontDesign))
                        .foregroundStyle(fgColor)
                    Text("bays.Ai v3.0 · \(store.activeModelPillTitle)")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(store.accentColor)
                }
            }

            Text("Aku \(store.displayPersonaName(for: currentChat)). Privasi chat ini: \(currentChat.privacyLevel.label). Aku juga bisa mengoperasikan Browser multi-tab secara langsung dan kamu bisa Ambil Alih kapan saja.")
                .font(.system(size: max(theme.fontSize - 1, 13), design: theme.fontDesign))
                .foregroundStyle(mutedColor)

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
                            HStack {
                                Text(s)
                                    .font(.system(size: max(theme.fontSize - 2, 13), design: theme.fontDesign))
                                    .foregroundStyle(fgColor)
                                    .multilineTextAlignment(.leading)
                                Spacer()
                                Image(systemName: "arrow.up.right").font(.caption).foregroundStyle(store.accentColor)
                            }
                            .padding(.horizontal, 14).padding(.vertical, 12)
                            .background(
                                theme.useCustomColors
                                    ? ColorHex.color(theme.surfaceHex)
                                    : Color(uiColor: .secondarySystemGroupedBackground),
                                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                            )
                            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Color.primary.opacity(0.08)))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Bubble Pesan (Solid Content Layer, Auto-Collapse Reasoning, Pilih Teks, Stop/Lanjutkan)

struct MessageBubble: View {
    let message: Message
    let chatID: UUID
    let containerWidth: CGFloat
    let isStreaming: Bool
    let isLastAssistant: Bool
    var onEdit: () -> Void
    var onShare: () -> Void
    var onSelectPartialText: () -> Void

    @Environment(AppStore.self) private var store
    @Environment(SpeechService.self) private var speech
    @State private var manualReasoningExpanded: Bool? = nil
    @State private var expandedTools: Set<String> = []
    @State private var showCopiedCheck = false

    private var theme: ThemeConfig { store.settings.theme }

    private var userVerticalPadding: CGFloat {
        switch theme.density {
        case "compact": return 7
        case "relaxed": return 13
        default: return 10
        }
    }

    private var showTime: Bool {
        theme.showTimestamps || store.settings.advanced.showTimestamps
    }

    private var isSpeakingThisMessage: Bool {
        speech.isSpeaking && speech.speakingMessageID == message.id
    }

    /// Otomatis terbuka saat model sedang berpikir live (konten jawaban masih kosong), lalu otomatis collapse saat jawaban mengalir.
    private var isReasoningExpanded: Bool {
        if let manual = manualReasoningExpanded {
            return manual
        }
        return isStreaming && message.content.isEmpty
    }

    var body: some View {
        if message.role == .user {
            userView
        } else {
            assistantView
        }
    }

    private var userView: some View {
        let imageAttachments = message.attachments.filter { $0.kind == "image" && $0.imageBase64 != nil }
        let fileAttachments = message.attachments.filter { $0.kind != "image" || $0.imageBase64 == nil }
        let maxBubbleWidth = max(containerWidth * CGFloat(theme.bubbleMaxWidthPercent / 100.0) - 32, 180)
        let userTextCol: Color? = theme.useCustomColors
            ? ColorHex.readableTextColor(on: theme.userBubbleHex, preferredHex: theme.textHex, autoContrast: theme.autoContrastText)
            : nil

        return HStack {
            Spacer(minLength: max(containerWidth - maxBubbleWidth - 32, 24))
            VStack(alignment: .trailing, spacing: 6) {
                if !imageAttachments.isEmpty {
                    VStack(alignment: .trailing, spacing: 6) {
                        ForEach(imageAttachments) { att in
                            if let b64 = att.imageBase64 {
                                Base64ImageView(
                                    id: att.id,
                                    base64: b64,
                                    squareSize: nil,
                                    maxBubbleDimension: 200,
                                    cornerRadius: CGFloat(theme.bubbleCornerRadius)
                                )
                            }
                        }
                    }
                }
                if !fileAttachments.isEmpty {
                    HStack(spacing: 6) {
                        ForEach(fileAttachments) { att in
                            Label(att.fileName, systemImage: "doc.text")
                                .font(.caption2)
                                .padding(.horizontal, 8).padding(.vertical, 4)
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
                    copyMessageToClipboard()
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
                .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).stroke(store.accentColor.opacity(0.45), lineWidth: 1.1))
        default:
            content
                .background(fillCol, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).stroke(Color.primary.opacity(0.07), lineWidth: 0.8))
        }
    }

    private var assistantView: some View {
        let isCardBubble = (theme.assistantStyle == "bubble")
        let radius = CGFloat(theme.bubbleCornerRadius)
        let bgHexForContrast = isCardBubble ? theme.assistantBubbleHex : theme.backgroundHex
        let asstTextCol: Color? = theme.useCustomColors
            ? ColorHex.readableTextColor(on: bgHexForContrast, preferredHex: theme.textHex, autoContrast: theme.autoContrastText)
            : nil
        let mutedCol: Color = theme.useCustomColors ? ColorHex.color(theme.mutedTextHex) : .secondary

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                if let customImg = PersistenceStore.loadMediaImage(fileName: theme.customAvatarImageFileName) {
                    Image(uiImage: customImg)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 22, height: 22)
                        .clipShape(Circle())
                } else {
                    Text(store.displayEmoji())
                        .font(.system(size: 12))
                        .frame(width: 22, height: 22)
                        .background(store.accentColor.opacity(0.15), in: Circle())
                }
                Text(store.displayPersonaName())
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(mutedCol)

                if message.usedMemoryCount > 0 {
                    Button {
                        store.showMemorySheet = true
                    } label: {
                        Label("Memori (\(message.usedMemoryCount))", systemImage: "brain")
                            .font(.caption2)
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(store.accentColor.opacity(0.14), in: Capsule())
                            .foregroundStyle(store.accentColor)
                    }
                    .buttonStyle(.plain)
                }

                if showTime {
                    Text("· \(message.createdAt.formatted(date: .omitted, time: .shortened))")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(mutedCol.opacity(0.8))
                }
            }

            if let reasoning = message.reasoning, !reasoning.isEmpty {
                DisclosureGroup(
                    isExpanded: Binding(
                        get: { isReasoningExpanded },
                        set: { manualReasoningExpanded = $0 }
                    )
                ) {
                    Text(reasoning)
                        .font(.caption)
                        .foregroundStyle(mutedCol)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 4)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "brain")
                        Text(message.modelUsed?.contains("Tim Agent") == true
                             ? "Rincian Sub-Agent"
                             : (isStreaming && message.content.isEmpty ? "Sedang bernalar…" : "Penalaran selesai"))
                    }
                    .font(.caption.weight(.medium))
                    .foregroundStyle(mutedCol)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }

            ForEach(message.toolCalls) { call in
                toolPill(call)
            }

            if !message.content.isEmpty {
                MarkdownView(text: message.content, fontScale: store.settings.fontScale, overrideTextColor: asstTextCol)
                    .padding(isCardBubble ? 12 : 0)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        isCardBubble
                            ? (theme.useCustomColors ? ColorHex.color(theme.assistantBubbleHex) : Color(uiColor: .secondarySystemGroupedBackground))
                            : Color.clear,
                        in: RoundedRectangle(cornerRadius: radius, style: .continuous)
                    )
            }

            // Tombol Lanjutkan & Ulangi saat generasi dihentikan (Stop)
            if message.isCancelled && isLastAssistant && !isStreaming {
                HStack(spacing: 8) {
                    Button {
                        store.continueInterruptedGeneration()
                    } label: {
                        Label("Lanjutkan", systemImage: "play.fill")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.borderedProminent)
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

            if theme.showActionBar && !isStreaming && !message.content.isEmpty {
                HStack(spacing: 6) {
                    actionIconButton(
                        icon: showCopiedCheck ? "checkmark" : "doc.on.doc",
                        tint: showCopiedCheck ? .green : mutedCol,
                        label: "Salin jawaban"
                    ) {
                        copyMessageToClipboard()
                    }

                    actionIconButton(
                        icon: isSpeakingThisMessage ? "stop.circle.fill" : "speaker.wave.2",
                        tint: isSpeakingThisMessage ? store.accentColor : mutedCol,
                        label: isSpeakingThisMessage ? "Hentikan pembacaan suara" : "Bacakan jawaban"
                    ) {
                        if isSpeakingThisMessage {
                            speech.stopSpeaking()
                        } else {
                            speech.speak(message.content,
                                         language: store.settings.ttsLanguage,
                                         rate: store.settings.ttsRate,
                                         messageID: message.id)
                        }
                    }

                    actionIconButton(
                        icon: "selection.pin.in.out",
                        tint: mutedCol,
                        label: "Pilih sebagian teks"
                    ) {
                        onSelectPartialText()
                    }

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
                        icon: message.userRating == 1 ? "hand.thumbsup.fill" : "hand.thumbsup",
                        tint: message.userRating == 1 ? .green : mutedCol,
                        label: "Beri nilai bagus"
                    ) {
                        store.rateMessage(chatID: chatID, messageID: message.id, rating: 1)
                    }

                    actionIconButton(
                        icon: message.userRating == -1 ? "hand.thumbsdown.fill" : "hand.thumbsdown",
                        tint: message.userRating == -1 ? .orange : mutedCol,
                        label: "Beri nilai kurang"
                    ) {
                        store.rateMessage(chatID: chatID, messageID: message.id, rating: -1)
                    }

                    Spacer(minLength: 4)

                    if theme.showModelBadge && store.settings.showTokenEstimate, let model = message.modelUsed {
                        Text("\(model) · ~\(max(message.content.count / 4, 1)) tok")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(mutedCol.opacity(0.8))
                            .lineLimit(1)
                    }
                }
                .font(.caption)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contextMenu {
            if !message.content.isEmpty {
                Button {
                    copyMessageToClipboard()
                } label: {
                    Label("Salin Jawaban", systemImage: "doc.on.doc")
                }
                Button(action: onSelectPartialText) {
                    Label("Pilih Sebagian Teks", systemImage: "selection.pin.in.out")
                }
                Button {
                    if isSpeakingThisMessage {
                        speech.stopSpeaking()
                    } else {
                        speech.speak(message.content,
                                     language: store.settings.ttsLanguage,
                                     rate: store.settings.ttsRate,
                                     messageID: message.id)
                    }
                } label: {
                    Label(isSpeakingThisMessage ? "Hentikan Suara" : "Bacakan Suara", systemImage: "speaker.wave.2")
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
            Divider()
            Button(role: .destructive) {
                store.deleteMessage(chatID: chatID, messageID: message.id)
            } label: {
                Label("Hapus Pesan", systemImage: "trash")
            }
        }
    }

    private func actionIconButton(icon: String, tint: Color, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .foregroundStyle(tint)
                .frame(width: 34, height: 38)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private func copyMessageToClipboard() {
        UIPasteboard.general.string = message.content
        showCopiedCheck = true
        store.hapticSuccess()
        Task {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            showCopiedCheck = false
        }
    }

    private func toolPill(_ call: ToolCallRecord) -> some View {
        let spec = LocalTools.spec(call.name, settings: store.settings)
        let expanded = expandedTools.contains(call.id)
        return VStack(alignment: .leading, spacing: 6) {
            Button {
                guard theme.showToolPillDetail else { return }
                if expanded { expandedTools.remove(call.id) } else { expandedTools.insert(call.id) }
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: call.status == "running" ? "gearshape.2.fill" :
                            call.status == "denied" ? "hand.raised.fill" :
                            call.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .foregroundStyle(call.status == "running" ? .blue : (call.isError ? .orange : .green))
                    Text(spec?.label ?? call.name).font(.caption.weight(.semibold))
                    Text(call.status == "running" ? "berjalan…" : call.status == "denied" ? "ditolak" : "selesai")
                        .font(.caption2).foregroundStyle(.secondary)
                    if theme.showToolPillDetail {
                        Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.caption2)
                    }
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
                .frame(minHeight: 36)
                .background(Color(uiColor: .secondarySystemGroupedBackground), in: Capsule())
                .overlay(Capsule().stroke(Color.primary.opacity(0.08), lineWidth: 0.8))
            }
            .buttonStyle(.plain)
            if expanded && theme.showToolPillDetail {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Argumen").font(.caption2.weight(.bold)).foregroundStyle(.secondary)
                    Text(call.argumentsJSON).font(.caption.monospaced()).textSelection(.enabled)
                    if let result = call.result {
                        Text("Hasil").font(.caption2.weight(.bold)).foregroundStyle(.secondary)
                        Text(String(result.prefix(3000))).font(.caption).textSelection(.enabled)
                    }
                }
                .padding(10)
                .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Color.primary.opacity(0.08), lineWidth: 0.8))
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
