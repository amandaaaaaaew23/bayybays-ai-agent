import SwiftUI

struct RootSplitView: View {
    @Environment(AppStore.self) private var store
    @State private var preferredColumn: NavigationSplitViewColumn = .detail
    @State private var search = ""
    @State private var showSettings = false
    @State private var showProviderEditor = false
    @State private var showBrowser = false
    @State private var keyCheckTick = 0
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

    private var activeProfileNeedsKey: Bool {
        _ = keyCheckTick
        let profile = store.settings.activeProfile
        let lowerURL = profile.baseURL.lowercased()
        let isLocal = lowerURL.contains("localhost") || lowerURL.contains("127.0.0.1")
        if isLocal { return false }
        return KeychainStore.load(account: profile.keychainAccount).isEmpty
    }

    var body: some View {
        @Bindable var store = store
        NavigationSplitView(preferredCompactColumn: $preferredColumn) {
            List(selection: $store.selectedChatID) {
                Section {
                    HStack(spacing: 12) {
                        Text(store.displayEmoji())
                            .font(.system(size: 24))
                            .frame(width: 46, height: 46)
                            .background(store.accentColor.opacity(0.16), in: Circle())
                        VStack(alignment: .leading, spacing: 2) {
                            Text(store.settings.activePersona.name)
                                .font(.headline)
                            Text("\(store.settings.activeProfile.name) · \(store.settings.activeProfile.model)")
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            sidebarStatusView
                        }
                        Spacer()
                        Button { showSettings = true } label: {
                            Image(systemName: "gearshape")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.vertical, 4)

                    Button {
                        store.newChat()
                        preferredColumn = .detail
                    } label: {
                        Label("Chat baru", systemImage: "plus.circle.fill")
                            .fontWeight(.semibold)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(store.accentColor)
                    .listRowSeparator(.hidden)
                }
                if !pinned.isEmpty {
                    Section("Disematkan") { rows(pinned) }
                }
                Section("Chat") { rows(regular) }
            }
            .searchable(text: $search, prompt: "Cari chat")
            .navigationTitle("Mandy Agent")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        store.newChat()
                        preferredColumn = .detail
                    } label: { Image(systemName: "square.and.pencil") }
                }
                ToolbarItem(placement: .bottomBar) {
                    HStack {
                        Button { showSettings = true } label: {
                            Label("Pengaturan", systemImage: "gearshape")
                        }
                        Spacer()
                        Button { showBrowser = true } label: {
                            Label("Browser", systemImage: "globe")
                        }
                    }
                }
            }
        } detail: {
            ChatThreadView()
        }
        .tint(store.accentColor)
        .onChange(of: store.selectedChatID) { _, newValue in
            if newValue != nil {
                preferredColumn = .detail
            }
        }
        .sheet(isPresented: $showSettings, onDismiss: { keyCheckTick += 1 }) {
            SettingsView()
        }
        .sheet(isPresented: $showProviderEditor, onDismiss: { keyCheckTick += 1 }) {
            NavigationStack {
                ProviderEditorView(profileID: store.settings.activeProfile.id)
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("Selesai") { showProviderEditor = false }.fontWeight(.semibold)
                        }
                    }
            }
        }
        .sheet(isPresented: $showBrowser) {
            BrowserView(initialURL: store.settings.advanced.browserHomepage)
        }
        .alert("Ganti nama chat", isPresented: Binding(
            get: { renamingChat != nil },
            set: { if !$0 { renamingChat = nil } })) {
            TextField("Nama chat", text: $renameText)
            Button("Batal", role: .cancel) { renamingChat = nil }
            Button("Simpan") {
                if let chat = renamingChat { store.renameChat(chat, title: renameText) }
                renamingChat = nil
            }
        }
    }

    @ViewBuilder
    private var sidebarStatusView: some View {
        if store.isGenerating {
            HStack(spacing: 5) {
                Circle().fill(.blue).frame(width: 7, height: 7)
                Text("Berjalan…").font(.caption2).foregroundStyle(.blue)
            }
        } else if activeProfileNeedsKey {
            Button {
                showProviderEditor = true
            } label: {
                HStack(spacing: 5) {
                    Circle().fill(.orange).frame(width: 7, height: 7)
                    Text("Belum ada API key")
                        .font(.caption2.weight(.medium))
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
                Text("Siap").font(.caption2).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func rows(_ chats: [Chat]) -> some View {
        ForEach(chats) { chat in
            NavigationLink(value: chat.id) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 5) {
                        if chat.pinned {
                            Image(systemName: "pin.fill")
                                .font(.caption2)
                                .foregroundStyle(store.accentColor)
                        }
                        Text(chat.title)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                        if store.isGenerating && store.generatingChatID == chat.id {
                            ProgressView().controlSize(.mini)
                        }
                    }
                    Text(lastPreviewText(for: chat))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                    Text(chat.updatedAt.formatted(date: .abbreviated, time: .shortened))
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
            .swipeActions(edge: .trailing) {
                Button(role: .destructive) { store.deleteChat(chat) } label: {
                    Label("Hapus", systemImage: "trash")
                }
                Button { store.togglePin(chat) } label: {
                    Label(chat.pinned ? "Lepas" : "Sematkan", systemImage: "pin")
                }
                .tint(.orange)
            }
            .contextMenu {
                Button { renamingChat = chat; renameText = chat.title } label: {
                    Label("Ganti nama", systemImage: "pencil")
                }
                Button { store.togglePin(chat) } label: {
                    Label(chat.pinned ? "Lepas sematan" : "Sematkan", systemImage: "pin")
                }
                Button(role: .destructive) { store.deleteChat(chat) } label: {
                    Label("Hapus", systemImage: "trash")
                }
            }
        }
    }

    private func lastPreviewText(for chat: Chat) -> String {
        guard let last = chat.messages.last(where: { $0.role != .tool }) else {
            return "Belum ada pesan"
        }
        if !last.content.isEmpty { return last.content }
        if let firstAtt = last.attachments.first { return "📎 \(firstAtt.fileName)" }
        return "Belum ada pesan"
    }
}
