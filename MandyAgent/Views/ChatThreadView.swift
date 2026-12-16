import SwiftUI

private struct ChatBottomMaxYKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

struct ChatThreadView: View {
    @Environment(AppStore.self) private var store
    @Environment(SpeechService.self) private var speech
    @State private var showSettings = false
    @State private var editingMessage: Message?
    @State private var editText = ""
    @State private var shareText: ShareText?
    @State private var userScrolledUp = false
    @State private var browserURL: ShareText?

    private var visibleMessages: [Message] {
        (store.selectedChat?.messages ?? []).filter { $0.role != .tool }
    }

    private var lastAssistantID: UUID? {
        visibleMessages.last(where: { $0.role == .assistant })?.id
    }

    private var isCurrentChatGenerating: Bool {
        store.isGenerating && store.generatingChatID == store.selectedChatID
    }

    private var threadSpacing: CGFloat {
        switch store.settings.advanced.messageDensity {
        case "rapat": return 10
        case "lega": return 26
        default: return 18
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            if let banner = store.errorBanner {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text(banner).font(.caption).lineLimit(3)
                    Spacer()
                    Button { store.errorBanner = nil } label: { Image(systemName: "xmark") }
                }
                .padding(.horizontal, 14).padding(.vertical, 8)
                .background(Color.orange.opacity(0.12))
            }

            GeometryReader { outerGeo in
                let viewportHeight = outerGeo.size.height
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
                                    isStreaming: streamingThis,
                                    isLastAssistant: message.id == lastAssistantID,
                                    onEdit: {
                                        editText = message.content
                                        editingMessage = message
                                    },
                                    onShare: {
                                        shareText = ShareText(text: message.content)
                                    }
                                )
                                .id(message.id)
                            }
                            if isCurrentChatGenerating {
                                HStack(spacing: 8) {
                                    ProgressView().controlSize(.small)
                                    Text(store.toolStatus ?? "\(store.persona(for: store.selectedChat).name) berpikir…")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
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
                        .padding(.horizontal, 16)
                        .padding(.vertical, 14)
                    }
                    .coordinateSpace(name: "chatScroll")
                    .scrollDismissesKeyboard(.interactively)
                    .simultaneousGesture(
                        DragGesture().onChanged { value in
                            if value.translation.height > 14 {
                                userScrolledUp = true
                            }
                        }
                    )
                    .onPreferenceChange(ChatBottomMaxYKey.self) { maxY in
                        // Reset userScrolledUp otomatis ketika posisi bawah kembali masuk ke viewport
                        if userScrolledUp && maxY > 0 && maxY <= viewportHeight + 64 {
                            userScrolledUp = false
                        }
                    }
                    .onChange(of: visibleMessages.last?.content) { _, _ in
                        guard store.settings.autoScroll, !userScrolledUp else { return }
                        proxy.scrollTo("bottom", anchor: .bottom)
                    }
                    .onChange(of: visibleMessages.last?.reasoning) { _, _ in
                        guard store.settings.autoScroll, !userScrolledUp else { return }
                        proxy.scrollTo("bottom", anchor: .bottom)
                    }
                    .onChange(of: visibleMessages.count) { _, _ in
                        userScrolledUp = false
                        proxy.scrollTo("bottom", anchor: .bottom)
                    }
                    .onChange(of: store.selectedChatID) { _, _ in
                        userScrolledUp = false
                        proxy.scrollTo("bottom", anchor: .bottom)
                    }
                    .overlay(alignment: .bottomTrailing) {
                        if userScrolledUp && (!visibleMessages.isEmpty) {
                            Button {
                                userScrolledUp = false
                                withAnimation(.easeOut(duration: 0.2)) {
                                    proxy.scrollTo("bottom", anchor: .bottom)
                                }
                            } label: {
                                Image(systemName: "arrow.down.circle.fill")
                                    .font(.system(size: 32))
                                    .symbolRenderingMode(.palette)
                                    .foregroundStyle(.white, store.accentColor)
                                    .shadow(color: .black.opacity(0.15), radius: 6, x: 0, y: 2)
                            }
                            .padding(14)
                        }
                    }
                }
            }

            ComposerView()
        }
        .navigationTitle(store.selectedChat?.title ?? "Mandy Agent")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) { headerMenu }
            ToolbarItem(placement: .topBarTrailing) {
                Button { store.newChat() } label: { Image(systemName: "square.and.pencil") }
            }
        }
        .sheet(isPresented: $showSettings) { SettingsView() }
        .sheet(item: $browserURL) { item in BrowserView(initialURL: item.text) }
        .onReceive(NotificationCenter.default.publisher(for: .mandyOpenBrowser)) { note in
            if let url = note.object as? String {
                browserURL = ShareText(text: url)
            }
        }
        .sheet(item: $shareText) { item in ShareSheet(items: [item.text]) }
        .sheet(item: $editingMessage) { msg in
            NavigationStack {
                VStack(spacing: 0) {
                    TextEditor(text: $editText)
                        .font(.body)
                        .padding(12)
                }
                .navigationTitle("Edit pesan")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("Batal") { editingMessage = nil }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Kirim ulang") {
                            store.editAndResend(messageID: msg.id, newText: editText)
                            editingMessage = nil
                        }
                        .fontWeight(.semibold)
                        .disabled(editText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
            .presentationDetents([.medium, .large])
        }
        .alert("Izinkan tool ini?", isPresented: Binding(
            get: { store.pendingToolConfirmation != nil },
            set: { if !$0 { store.resolveToolConfirmation(false) } })) {
            Button("Tolak", role: .cancel) { store.resolveToolConfirmation(false) }
            Button("Izinkan") { store.resolveToolConfirmation(true) }
        } message: {
            if let call = store.pendingToolConfirmation {
                Text("\(LocalTools.spec(call.name)?.label ?? call.name)\n\n\(String(call.argumentsJSON.prefix(400)))")
            }
        }
    }

    private var headerMenu: some View {
        let activePersona = store.persona(for: store.selectedChat)
        let activeProfile = store.settings.activeProfile
        return Menu {
            Section("Provider / model") {
                ForEach(store.settings.profiles) { profile in
                    Button {
                        store.settings.activeProfileID = profile.id
                        store.haptic()
                    } label: {
                        Label("\(profile.name) · \(profile.model)",
                              systemImage: profile.id == activeProfile.id ? "checkmark" : "cpu")
                    }
                }
            }
            Section("Persona / system prompt") {
                ForEach(store.settings.personas) { persona in
                    Button {
                        store.selectPersona(persona.id)
                        store.haptic()
                    } label: {
                        Label("\(persona.emoji) \(persona.name)",
                              systemImage: persona.id == activePersona.id ? "checkmark" : "person")
                    }
                }
            }
            Divider()
            Button {
                browserURL = ShareText(text: store.settings.advanced.browserHomepage)
            } label: {
                Label("Browser dalam aplikasi", systemImage: "globe")
            }
            Button {
                showSettings = true
            } label: {
                Label("Pengaturan lengkap", systemImage: "gearshape")
            }
        } label: {
            HStack(spacing: 6) {
                Text(store.displayEmoji(for: store.selectedChat))
                    .font(.system(size: 14))
                Text(activePersona.name)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .layoutPriority(1)
                Text("·")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                Text(activeProfile.model)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Image(systemName: "chevron.down")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Color.primary.opacity(0.06), in: Capsule())
        }
    }

    private var emptyState: some View {
        let activePersona = store.persona(for: store.selectedChat)
        return VStack(alignment: .leading, spacing: 16) {
            Spacer().frame(height: 36)
            Text(store.displayEmoji(for: store.selectedChat)).font(.system(size: 50))
            Text("Halo, Bayu.")
                .font(.system(size: 30, weight: .bold))
            Text("Aku \(activePersona.name). Model: \(store.settings.activeProfile.model) via \(store.settings.activeProfile.name). Semua pengaturan, system prompt, dan API ada di tanganmu.")
                .foregroundStyle(.secondary)
            let suggestions = [
                "Jam berapa sekarang dan baterai HP-ku berapa?",
                "Hitung 15% dari 3.400.000 lalu jelaskan singkat",
                "Ambil https://example.com dan ringkas isinya",
                "Simpan ke memori: aku suka jawaban ringkas Bahasa Indonesia",
            ]
            VStack(alignment: .leading, spacing: 8) {
                ForEach(suggestions, id: \.self) { s in
                    Button { store.send(text: s, attachments: []) } label: {
                        HStack {
                            Text(s).font(.subheadline).multilineTextAlignment(.leading)
                            Spacer()
                            Image(systemName: "arrow.up.right").font(.caption)
                        }
                        .padding(.horizontal, 14).padding(.vertical, 11)
                        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 14))
                        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.primary.opacity(0.07)))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Bubble

struct MessageBubble: View {
    let message: Message
    let isStreaming: Bool
    let isLastAssistant: Bool
    var onEdit: () -> Void
    var onShare: () -> Void
    @Environment(AppStore.self) private var store
    @Environment(SpeechService.self) private var speech
    @State private var showReasoning = false
    @State private var expandedTools: Set<String> = []

    private var userVerticalPadding: CGFloat {
        switch store.settings.advanced.messageDensity {
        case "rapat": return 7
        case "lega": return 13
        default: return 10
        }
    }

    private var isSpeakingThisMessage: Bool {
        speech.isSpeaking && speech.speakingMessageID == message.id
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

        return HStack {
            Spacer(minLength: 48)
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
                                    cornerRadius: 16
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
                                .background(Color.primary.opacity(0.08), in: Capsule())
                        }
                    }
                }
                if !message.content.isEmpty {
                    styledUserBubble(
                        MarkdownView(text: message.content, fontScale: store.settings.fontScale)
                            .padding(.horizontal, 14)
                            .padding(.vertical, userVerticalPadding)
                    )
                }
                if store.settings.advanced.showTimestamps {
                    Text(message.createdAt.formatted(date: .omitted, time: .shortened))
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
        }
        .contextMenu {
            if !message.content.isEmpty {
                Button { UIPasteboard.general.string = message.content } label: { Label("Copy", systemImage: "doc.on.doc") }
                Button(action: onEdit) { Label("Edit & kirim ulang", systemImage: "pencil") }
                Button(action: onShare) { Label("Bagikan", systemImage: "square.and.arrow.up") }
            }
        }
    }

    @ViewBuilder
    private func styledUserBubble<Content: View>(_ content: Content) -> some View {
        switch store.settings.advanced.bubbleStyle {
        case "flat":
            content
                .background(store.accentColor.opacity(0.13),
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        case "outline":
            content
                .background(store.accentColor.opacity(0.03),
                            in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .stroke(store.accentColor.opacity(0.45), lineWidth: 1.2)
                )
        default:
            content
                .background(store.accentColor.opacity(0.16),
                            in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
    }

    private var assistantView: some View {
        let activePersona = store.persona(for: store.selectedChat)
        return VStack(alignment: .leading, spacing: 8) {
            // Badge persona kecil di baris atas (full-width ala Muse)
            HStack(spacing: 6) {
                Text(store.displayEmoji(for: store.selectedChat))
                    .font(.system(size: 12))
                    .frame(width: 22, height: 22)
                    .background(store.accentColor.opacity(0.15), in: Circle())
                Text(activePersona.name)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                if store.settings.advanced.showTimestamps {
                    Text("· \(message.createdAt.formatted(date: .omitted, time: .shortened))")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }

            if let reasoning = message.reasoning, !reasoning.isEmpty {
                DisclosureGroup(isExpanded: $showReasoning) {
                    Text(reasoning)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 4)
                } label: {
                    Label("Penalaran", systemImage: "brain")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            ForEach(message.toolCalls) { call in
                toolPill(call)
            }

            if !message.content.isEmpty {
                MarkdownView(text: message.content, fontScale: store.settings.fontScale)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            // Action bar hanya tampil setelah stream selesai dan konten tidak kosong
            if !isStreaming && !message.content.isEmpty {
                HStack(spacing: 14) {
                    Button {
                        UIPasteboard.general.string = message.content
                        store.haptic()
                    } label: {
                        Image(systemName: "doc.on.doc")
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
                        Image(systemName: isSpeakingThisMessage ? "stop.circle.fill" : "speaker.wave.2")
                            .foregroundStyle(isSpeakingThisMessage ? store.accentColor : .secondary)
                    }
                    if isLastAssistant {
                        Button { store.regenerateLast() } label: { Image(systemName: "arrow.clockwise") }
                            .disabled(store.isGenerating)
                    }
                    Button(action: onShare) { Image(systemName: "square.and.arrow.up") }
                    if store.settings.showTokenEstimate, let model = message.modelUsed {
                        Text("\(model) · ~\(max(message.content.count / 4, 1)) token")
                            .font(.caption2).foregroundStyle(.tertiary).lineLimit(1)
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.top, 2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contextMenu {
            if !message.content.isEmpty {
                Button { UIPasteboard.general.string = message.content } label: { Label("Copy", systemImage: "doc.on.doc") }
                Button(action: onShare) { Label("Bagikan", systemImage: "square.and.arrow.up") }
            }
        }
    }

    private func toolPill(_ call: ToolCallRecord) -> some View {
        let spec = LocalTools.spec(call.name)
        let expanded = expandedTools.contains(call.id)
        return VStack(alignment: .leading, spacing: 6) {
            Button {
                if expanded { expandedTools.remove(call.id) } else { expandedTools.insert(call.id) }
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: call.status == "running" ? "gearshape.2" :
                            call.status == "denied" ? "hand.raised" :
                            call.isError ? "exclamationmark.triangle" : "wrench.and.screwdriver")
                    Text(spec?.label ?? call.name).font(.caption.weight(.semibold))
                    Text(call.status == "running" ? "jalan…" : call.status == "denied" ? "dibatalkan" : "selesai")
                        .font(.caption2).foregroundStyle(.secondary)
                    Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.caption2)
                }
                .padding(.horizontal, 11).padding(.vertical, 7)
                .background(Color.primary.opacity(0.06), in: Capsule())
            }
            .buttonStyle(.plain)
            if expanded {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Argumen").font(.caption2.weight(.bold)).foregroundStyle(.secondary)
                    Text(call.argumentsJSON).font(.caption.monospaced()).textSelection(.enabled)
                    if let result = call.result {
                        Text("Hasil").font(.caption2.weight(.bold)).foregroundStyle(.secondary)
                        Text(String(result.prefix(3000))).font(.caption).textSelection(.enabled)
                    }
                }
                .padding(10)
                .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 12))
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
