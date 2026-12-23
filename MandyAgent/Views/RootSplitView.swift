import SwiftUI

struct RootSplitView: View {
    @Environment(AppStore.self) private var store
    @State private var keyboardObserver = KeyboardStateObserver()
    @Environment(\.colorScheme) private var colorScheme

    private var activeFourTab: AppTabKind {
        if AppTabKind.primaryFourTabs.contains(store.selectedTab) {
            return store.selectedTab
        }
        if store.selectedTab == .vm { return .pc }
        return .chat
    }

    private var shouldHideNavBarForKeyboard: Bool {
        keyboardObserver.isVisible && store.settings.navBar.autoHideOnKeyboard
    }

    private var reservedBottomBarInset: CGFloat {
        guard !shouldHideNavBarForKeyboard else { return 0 }
        return CGFloat(store.settings.navBar.height + min(store.settings.navBar.bottomPadding, 2)) + 12
    }

    private var isAnyPCOnline: Bool {
        guard let pc = store.settings.activePC else { return false }
        return store.pcService.onlineByPC[pc.id] == true
    }

    var body: some View {
        @Bindable var store = store
        // RONDE48_RECOVERY_BANNER: baca langsung di body agar
        // tracking Observation nested terdaftar (jalur held
        // mid-session harus memunculkan banner tanpa pindah tab).
        let recoveryHeld = store.googleBackup.recoveryHeld
        let recoveryHeldMessage = store.googleBackup.recoveryHeldMessage

        ZStack(alignment: .bottom) {
            currentTabBody
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .environment(\.baysBottomBarInset, reservedBottomBarInset)

            VStack(spacing: 6) {
                if let notice = store.toast {
                    ToastOverlayView(
                        notice: notice,
                        accentColor: store.accentColor,
                        accentForeground: store.accentForegroundColor,
                        onUndo: { store.undoDeleteChat() },
                        onDismiss: { store.toast = nil }
                    )
                    .padding(.bottom, (!shouldHideNavBarForKeyboard && activeFourTab == .chat) ? 62 : 0)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }

                if !shouldHideNavBarForKeyboard {
                    LiquidGlassNavBar(
                        selectedTab: Binding(
                            get: { activeFourTab },
                            set: { store.selectedTab = $0 }
                        ),
                        config: store.settings.navBar,
                        theme: store.settings.theme,
                        isGeneratingChat: store.isGenerating,
                        isPCOnline: isAnyPCOnline
                    )
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.easeOut(duration: 0.2), value: shouldHideNavBarForKeyboard)
            .animation(.spring(response: 0.28, dampingFraction: 0.82), value: store.toast?.id)
        }
        // RONDE48_RECOVERY_BANNER: banner global 4 tab via
        // safeAreaInset (mendorong konten, tidak menutupi
        // header/composer/nav bawah), tanpa tombol tutup:
        // fence tetap aktif selama held. Sheet modal tetap
        // menutupi banner (perilaku modal normal).
        .safeAreaInset(edge: .top) {
            if recoveryHeld {
                VStack(alignment: .leading, spacing: 4) {
                    Label("Penyimpanan ditahan — recovery restore ambigu",
                          systemImage: "exclamationmark.triangle.fill")
                        .font(.subheadline.weight(.semibold))
                    Text("Perubahan mungkin tidak tertulis; backup/restore nonaktif; jurnal & rollback dipertahankan.")
                        .font(.caption)
                    if let recoveryHeldMessage {
                        Text(recoveryHeldMessage).font(.caption2)
                    }
                    HStack(spacing: 16) {
                        Button("Periksa Ulang") {
                            store.googleBackup.recheckRecoveryHeld()
                        }
                        // RONDE49_BANNER_DEEPLINK: langsung ke
                        // halaman Profil Google, bukan akar
                        // Pengaturan.
                        Button("Detail") {
                            store.selectedTab = .settings
                            store.pendingGoogleProfileDeepLink = true
                        }
                    }
                    .font(.caption.weight(.semibold))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(Color.orange.opacity(0.18))
            }
        }
        .animation(.easeOut(duration: 0.2), value: recoveryHeld)
        .tint(store.accentColor)
        .environment(\.hermesPalette, HermesPalette(theme: store.settings.theme, appearance: store.settings.appearance, systemDark: colorScheme == .dark))
        .onAppear {
            if !AppTabKind.primaryFourTabs.contains(store.selectedTab) {
                store.selectedTab = (store.selectedTab == .vm) ? .pc : .chat
            }
        }
    }

    @ViewBuilder
    private var currentTabBody: some View {
        switch activeFourTab {
        case .chat:
            ChatSplitNavigationView()
        case .terminal:
            LocalTerminalView()
        case .pc:
            PCAndVMCombinedView()
        case .settings:
            SettingsView(isEmbeddedInTab: true)
        default:
            ChatSplitNavigationView()
        }
    }
}

// MARK: - Sidebar Chat & Detail Thread (bays.Ai v3.0 Poles Final)

struct ChatSplitNavigationView: View {
    @Environment(AppStore.self) private var store
    @State private var preferredColumn: NavigationSplitViewColumn = .detail
    @State private var search = ""
    @State private var showProviderEditor = false
    @State private var renamingChat: Chat?
    @State private var renameText = ""

    private var filtered: [Chat] {
        guard !search.isEmpty else { return store.chats }
        return store.chats.filter {
            $0.title.localizedCaseInsensitiveContains(search) ||
            $0.messages.contains { $0.content.localizedCaseInsensitiveContains(search) }
        }
    }
    private var pinned: [Chat] { filtered.filter(\.pinned) }
    private var regular: [Chat] { filtered.filter { !$0.pinned } }

    var body: some View {
        @Bindable var store = store
        NavigationSplitView(preferredCompactColumn: $preferredColumn) {
            List {
                Section {
                    HStack(spacing: 12) {
                        Button {
                            store.showActivitySheet = true
                            store.hapticSelection()
                        } label: {
                            sidebarAvatarView
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Buka Profil & Aktivitas Persona")

                        VStack(alignment: .leading, spacing: 3) {
                            Button {
                                store.showActivitySheet = true
                                store.hapticSelection()
                            } label: {
                                HStack(spacing: 4) {
                                    Text(store.displayPersonaName())
                                        .font(.headline)
                                        .foregroundStyle(.primary)
                                    Image(systemName: "chevron.right")
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundStyle(.tertiary)
                                }
                            }
                            .buttonStyle(.plain)

                            Button {
                                store.showModelSelectorSheet = true
                                store.hapticSelection()
                            } label: {
                                HStack(spacing: 4) {
                                    Text(store.compactHeaderModelTitle)
                                        .font(.caption.weight(.medium))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                    Image(systemName: "chevron.down")
                                        .font(.system(size: 9, weight: .bold))
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .buttonStyle(.plain)
                            sidebarStatusView
                        }
                        Spacer()
                        Button {
                            store.showActivitySheet = true
                            store.hapticSelection()
                        } label: {
                            Image(systemName: "waveform.path.ecg")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary)
                                .frame(width: 36, height: 40)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Buka Halaman Aktivitas")

                        Button {
                            store.selectedTab = .settings
                            store.hapticSelection()
                        } label: {
                            Image(systemName: "slider.horizontal.3")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary)
                                .frame(width: 36, height: 40)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Buka tab Atur")
                    }
                    .padding(.vertical, 2)

                    Button {
                        store.newChat()
                        preferredColumn = .detail
                    } label: {
                        Label(store.isInEmptyDraft ? "Buka Draft Aktif" : "Chat Baru", systemImage: "plus")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(store.accentForegroundColor)
                            .frame(maxWidth: .infinity, minHeight: 40)
                            .background(store.accentColor, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .listRowSeparator(.hidden)

                    // Pintasan cepat Aktivitas + Browser + Fitur v3 (bebas kepotong tepi layar)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            quickActionPill("Aktivitas", icon: "waveform.path.ecg") {
                                store.showActivitySheet = true
                            }
                            quickActionPill(
                                store.browser.controlMode == .agentWorking
                                    ? "Browser (Aktif)"
                                    : "Browser (\(store.browser.tabs.count))",
                                icon: "globe"
                            ) {
                                store.openBrowser()
                            }
                            quickActionPill("Suara", icon: "phone") { store.showVoiceCallSheet = true }
                            quickActionPill("Memori (\(store.memoriesV3.count))", icon: "brain.head.profile") { store.showMemorySheet = true }
                            quickActionPill("Website & AI Lokal", icon: "macwindow") { store.showWebsiteLocalAISheet = true }
                            quickActionPill("Jobs 24/7", icon: "clock.badge.checkmark") { store.showJobsSheet = true }
                            quickActionPill("Market", icon: "shippingbox") { store.showMarketplaceSheet = true }
                            quickActionPill("Evaluasi", icon: "chart.bar.doc.horizontal") { store.showEvaluationSheet = true }
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 2)
                    }
                    .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                    .listRowSeparator(.hidden)
                }

                if !pinned.isEmpty {
                    Section("Disematkan") { rows(pinned) }
                }
                Section("Riwayat Chat (\(regular.count))") {
                    if regular.isEmpty && pinned.isEmpty {
                        if !search.isEmpty {
                            ContentUnavailableView.search(text: search)
                        } else {
                            Text("Belum ada riwayat tersimpan. Ketik pesan pertama di chat untuk menyimpannya.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    rows(regular)
                }
            }
            .searchable(text: $search, prompt: "Cari percakapan")
            .navigationTitle("bays.Ai")
            .baysScrollBottomInset()
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    HStack(spacing: 4) {
                        Button {
                            store.openBrowser()
                        } label: {
                            Image(systemName: "globe")
                                .font(.system(size: 17, weight: .medium))
                                .foregroundStyle(.primary)
                                .frame(width: 34, height: 36)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Buka Browser")

                        Button {
                            store.newChat()
                            preferredColumn = .detail
                        } label: {
                            Image(systemName: "square.and.pencil")
                                .font(.system(size: 17, weight: .medium))
                                .foregroundStyle(.primary)
                                .frame(width: 34, height: 36)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Chat baru")
                    }
                }
            }
        } detail: {
            ChatThreadView(onOpenSidebar: {
                preferredColumn = .sidebar
            })
        }
        .onChange(of: store.selectedChatID) { _, newValue in
            if newValue != nil {
                preferredColumn = .detail
            }
        }
        .sheet(isPresented: $showProviderEditor) {
            NavigationStack {
                ProviderEditorView(profileID: store.settings.activeProfile.id)
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("Selesai") { showProviderEditor = false }.fontWeight(.semibold)
                        }
                    }
            }
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
        .alert("Ganti Nama Chat", isPresented: Binding(
            get: { renamingChat != nil },
            set: { if !$0 { renamingChat = nil } }
        )) {
            TextField("Nama chat", text: $renameText)
            Button("Batal", role: .cancel) { renamingChat = nil }
            Button("Simpan") {
                if let chat = renamingChat { store.renameChat(chat, title: renameText) }
                renamingChat = nil
            }
        }
    }

    @ViewBuilder
    private var sidebarAvatarView: some View {
        if let customImg = PersistenceStore.loadMediaImage(fileName: store.settings.theme.customAvatarImageFileName) {
            Image(uiImage: customImg)
                .resizable()
                .scaledToFill()
                .frame(width: 46, height: 46)
                .clipShape(Circle())
        } else {
            Text(store.displayEmoji())
                .font(.system(size: 24))
                .frame(width: 46, height: 46)
                .background(Color.primary.opacity(0.08), in: Circle())
        }
    }

    private func quickActionPill(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 11)
                .padding(.vertical, 8)
                .background(Color(uiColor: .secondarySystemGroupedBackground), in: Capsule())
                .overlay(Capsule().stroke(Color.primary.opacity(0.08), lineWidth: 0.8))
        }
        .buttonStyle(.plain)
        .frame(minHeight: 38)
    }

    @ViewBuilder
    private var sidebarStatusView: some View {
        if store.isGenerating {
            HStack(spacing: 5) {
                Circle().fill(.blue).frame(width: 7, height: 7)
                Text("Berjalan…").font(.caption2).foregroundStyle(.blue)
            }
        } else if !store.syncService.isOnline {
            HStack(spacing: 5) {
                Circle().fill(.orange).frame(width: 7, height: 7)
                Text("Offline\(store.syncService.outbox.isEmpty ? "" : " (\(store.syncService.outbox.count) Outbox)")")
                    .font(.caption2).foregroundStyle(.orange)
            }
        } else if store.activeProfileNeedsKey {
            Button {
                showProviderEditor = true
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "key.slash.fill")
                        .font(.system(size: 9))
                        .foregroundStyle(.orange)
                    Text("Perlu API Key")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.orange)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.orange)
                }
            }
            .buttonStyle(.plain)
        } else {
            HStack(spacing: 5) {
                Circle().fill(.green).frame(width: 7, height: 7)
                Text("Terhubung · \(store.syncService.connectionLabel)")
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func rows(_ chats: [Chat]) -> some View {
        ForEach(chats) { chat in
            let isSelected = (store.selectedChatID == chat.id)
            Button {
                store.selectedChatID = chat.id
                preferredColumn = .detail
                store.hapticSelection()
            } label: {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 5) {
                            if chat.pinned {
                                Image(systemName: "pin.fill")
                                    .font(.caption2)
                                    .foregroundStyle(.primary)
                            }
                            if chat.privacyLevel == .secret {
                                Image(systemName: "lock.fill")
                                    .font(.caption2)
                                    .foregroundStyle(.red)
                            }
                            if chat.teamModeEnabled {
                                Image(systemName: "person.3.fill")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Text(chat.title)
                                .font(.subheadline.weight(isSelected ? .bold : .semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            if store.isGenerating && store.generatingChatID == chat.id {
                                ProgressView().controlSize(.mini)
                            }
                        }
                        Text(lastPreviewText(for: chat))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                        Text(chat.updatedAt.formatted(.relative(presentation: .named)))
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                    Spacer(minLength: 4)
                    if isSelected {
                        Circle()
                            .fill(store.accentColor)
                            .frame(width: 6, height: 6)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .swipeActions(edge: .leading, allowsFullSwipe: true) {
                Button {
                    store.togglePin(chat)
                    store.hapticSelection()
                } label: {
                    Label(chat.pinned ? "Lepas" : "Sematkan", systemImage: chat.pinned ? "pin.slash" : "pin")
                }
                .tint(.orange)
            }
            .swipeActions(edge: .trailing) {
                Button(role: .destructive) {
                    store.deleteChatWithUndo(chat)
                } label: {
                    Label("Hapus", systemImage: "trash")
                }
                Button {
                    renamingChat = chat
                    renameText = chat.title
                } label: {
                    Label("Nama", systemImage: "pencil")
                }
                .tint(.blue)
            }
            .contextMenu {
                Button {
                    store.togglePin(chat)
                } label: {
                    Label(chat.pinned ? "Lepas Sematan" : "Sematkan", systemImage: chat.pinned ? "pin.slash" : "pin")
                }
                Button {
                    renamingChat = chat
                    renameText = chat.title
                } label: {
                    Label("Ganti Nama", systemImage: "pencil")
                }
                Button(role: .destructive) {
                    store.deleteChatWithUndo(chat)
                } label: {
                    Label("Hapus Chat", systemImage: "trash")
                }
            }
        }
    }

    private func lastPreviewText(for chat: Chat) -> String {
        guard let last = chat.messages.last(where: { $0.role != .tool }) else {
            return "Belum ada pesan"
        }
        if !last.content.isEmpty { return last.content }
        if let firstAtt = last.attachments.first { return "Lampiran: \(firstAtt.fileName)" }
        return "Belum ada pesan"
    }
}
