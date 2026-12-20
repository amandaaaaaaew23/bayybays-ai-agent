import SwiftUI

// MARK: - Projects (chat/proyek nyata)

struct HermesProjectsView: View {
    @Environment(\.hermesPalette) private var palette
    @Environment(AppStore.self) private var store
    var body: some View {
        List {
            Section {
                ForEach(store.chats.sorted { $0.updatedAt > $1.updatedAt }) { chat in
                    Button {
                        store.selectedChatID = chat.id
                        store.selectedTab = .chat
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                if chat.pinned {
                                    Image(systemName: "pin.fill").font(.caption).foregroundStyle(.orange)
                                }
                                Text(chat.title).fontWeight(.semibold).foregroundStyle(.primary).lineLimit(1)
                            }
                            Text("\(chat.messages.count) pesan · \(chat.updatedAt.formatted(date: .abbreviated, time: .shortened))")
                                .font(.caption).foregroundStyle(.secondary)
                            if let last = chat.messages.last {
                                Text(last.content).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                            }
                        }
                    }
                }
                if store.chats.isEmpty {
                    Text("Belum ada proyek/chat. Mulai chat baru di tab Chat.")
                        .foregroundStyle(.secondary)
                }
            } header: { Text("Proyek & Chat (\(store.chats.count))") }
            footer: { Text("Ketuk proyek untuk membukanya di tab Chat.") }
        }
        .navigationTitle("Projects")
        .baysScrollBottomInset()
    }
}

// MARK: - Routines (jobs lokal + 24/7)

struct HermesRoutinesView: View {
    @Environment(\.hermesPalette) private var palette
    @Environment(AppStore.self) private var store
    var body: some View {
        List {
            Section {
                ForEach(store.settings.automations) { rule in
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(rule.name).fontWeight(.semibold)
                            Text(scheduleLabel(rule)).font(.caption).foregroundStyle(.secondary)
                            if let last = rule.lastRunAt {
                                Text("Terakhir: \(last.formatted(date: .abbreviated, time: .shortened))")
                                    .font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        Toggle("", isOn: Binding(
                            get: { rule.enabled },
                            set: { on in
                                if let i = store.settings.automations.firstIndex(where: { $0.id == rule.id }) {
                                    store.settings.automations[i].enabled = on
                                }
                            }
                        ))
                        .labelsHidden()
                    }
                }
                if store.settings.automations.isEmpty {
                    Text("Belum ada rutinitas lokal. Minta agent: “buat job pengingat besok jam 9”.")
                        .foregroundStyle(.secondary)
                }
            } header: { Text("Rutinitas Lokal (\(store.settings.automations.filter(\.enabled).count) aktif)") }
            footer: { Text("Rutinitas lokal jalan saat aplikasi aktif. Untuk 24/7 layar mati pakai Jobs PC Daemon.") }

            Section("Kelola") {
                NavigationLink { AutomationSettingsView() } label: {
                    Label("Editor Rutinitas Lokal", systemImage: "clock.badge.checkmark")
                }
                NavigationLink { JobsView(isEmbeddedInTab: true) } label: {
                    Label("Jobs 24/7 (PC Daemon)", systemImage: "server.rack")
                }
            }
        }
        .navigationTitle("Routines")
        .baysScrollBottomInset()
    }

    private func scheduleLabel(_ rule: AutomationRule) -> String {
        switch rule.triggerKind {
        case "daily": return String(format: "Harian %02d:%02d · %@", rule.dailyHour, rule.dailyMinute, rule.actionKind)
        case "interval": return "Tiap \(rule.intervalMinutes) menit · \(rule.actionKind)"
        case "onLaunch": return "Saat aplikasi dibuka · \(rule.actionKind)"
        default: return "Manual · \(rule.actionKind)"
        }
    }
}

// MARK: - Artifacts (file workspace nyata)

struct HermesArtifactsView: View {
    @Environment(\.hermesPalette) private var palette
    @State private var files: [HermesArtifactFile] = []
    @State private var shareFile: ExportFile?

    var body: some View {
        List {
            Section {
                ForEach(files) { file in
                    Button { shareFile = ExportFile(url: file.url) } label: {
                        HStack(spacing: 12) {
                            Image(systemName: file.icon).frame(width: 28).foregroundStyle(.blue)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(file.name).foregroundStyle(.primary).lineLimit(1)
                                Text("\(file.folder) · \(file.sizeLabel) · \(file.modified.formatted(date: .abbreviated, time: .shortened))")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "square.and.arrow.up").foregroundStyle(.secondary)
                        }
                    }
                }
                if files.isEmpty {
                    Text("Belum ada artefak. File yang dibuat agent di workspace akan muncul di sini.")
                        .foregroundStyle(.secondary)
                }
            } header: { Text("Artefak Workspace & Unduhan (\(files.count))") }
            footer: { Text("Ketuk file untuk membagikan/menyimpan. Lokasi: Files > bays > AgentWorkspace & Downloads.") }
        }
        .navigationTitle("Artifacts")
        .baysScrollBottomInset()
        .onAppear(perform: reload)
        .refreshable { reload() }
        .sheet(item: $shareFile) { f in ShareSheet(items: [f.url]) }
    }

    private func reload() {
        var result: [HermesArtifactFile] = []
        let fm = FileManager.default
        for (folder, dir) in [("AgentWorkspace", PersistenceStore.agentWorkspace),
                              ("Downloads", PersistenceStore.downloadsDir)] {
            let urls = (try? CappedEnumeration.shallowList(
                at: dir, maxItems: CappedEnumeration.shellListMaxItems).items) ?? []
            for url in urls {
                let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey, .isDirectoryKey])
                if values?.isDirectory == true { continue }
                result.append(HermesArtifactFile(
                    url: url, name: url.lastPathComponent, folder: folder,
                    size: values?.fileSize ?? 0,
                    modified: values?.contentModificationDate ?? Date()))
            }
        }
        files = result.sorted { $0.modified > $1.modified }
    }
}

struct HermesArtifactFile: Identifiable {
    let url: URL
    let name: String
    let folder: String
    let size: Int
    let modified: Date
    var id: String { url.path }
    var sizeLabel: String {
        ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)
    }
    var icon: String {
        switch url.pathExtension.lowercased() {
        case "png", "jpg", "jpeg", "gif", "webp": return "photo"
        case "pdf": return "doc.richtext"
        case "json", "js", "swift", "py", "html", "css": return "curlybraces"
        case "md", "txt": return "doc.text"
        case "zip", "ipa": return "archivebox"
        case "mp3", "wav", "m4a": return "waveform"
        case "mp4", "mov": return "film"
        default: return "doc"
        }
    }
}

// MARK: - Kanban (todo/aktivitas nyata)

struct HermesKanbanView: View {
    @Environment(\.hermesPalette) private var palette
    @Environment(AppStore.self) private var store

    private func items(status: String) -> [AgentActivityItem] {
        store.activityItems.filter { $0.status == status }
    }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(alignment: .top, spacing: 14) {
                column("Berjalan", icon: "play.circle.fill", color: .blue, items: items(status: "running"))
                column("Selesai", icon: "checkmark.circle.fill", color: .green, items: items(status: "done"))
                column("Error / Ditolak", icon: "exclamationmark.circle.fill", color: .red,
                       items: items(status: "error") + items(status: "denied"))
            }
            .padding(16)
        }
        .background(palette.navy.ignoresSafeArea())
        .navigationTitle("Kanban")
        .navigationBarTitleDisplayMode(.inline)
        .baysScrollBottomInset()
    }

    private func column(_ title: String, icon: String, color: Color, items: [AgentActivityItem]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: icon).foregroundStyle(color)
                Text(title).fontWeight(.bold).foregroundStyle(palette.text)
                Text("\(items.count)").foregroundStyle(palette.muted)
            }
            if items.isEmpty {
                Text("Kosong").font(.caption).foregroundStyle(palette.muted)
            }
            ForEach(items.prefix(30)) { item in
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Image(systemName: item.kind.icon).font(.caption).foregroundStyle(color)
                        Text(item.kind.label).font(.caption2).foregroundStyle(palette.muted)
                        Spacer()
                        Text(item.timestamp.formatted(date: .omitted, time: .shortened))
                            .font(.caption2).foregroundStyle(palette.muted)
                    }
                    Text(item.title).font(.subheadline.weight(.semibold)).foregroundStyle(palette.text).lineLimit(2)
                    if !item.summary.isEmpty {
                        Text(item.summary).font(.caption).foregroundStyle(palette.muted).lineLimit(3)
                    }
                }
                .padding(12)
                .frame(width: 250, alignment: .leading)
                .background(palette.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(palette.cardStroke))
            }
        }
        .frame(width: 250, alignment: .leading)
    }
}

// MARK: - Soul (persona + system prompt)

struct HermesSoulView: View {
    @Environment(\.hermesPalette) private var palette
    @Environment(AppStore.self) private var store
    var body: some View {
        List {
            Section {
                ForEach(store.settings.personas) { persona in
                    Button { store.selectPersona(persona.id) } label: {
                        HStack(spacing: 12) {
                            Text(persona.emoji).font(.title3)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(persona.name).fontWeight(.semibold).foregroundStyle(.primary)
                                // ronde31-persona-redacted
                                Text(PrivacyGate.redactForDiagnosticExport(persona.systemPrompt))
                                    .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                            }
                            Spacer()
                            if store.settings.activePersonaID == persona.id {
                                Image(systemName: "checkmark.circle.fill").foregroundStyle(.blue)
                            }
                        }
                    }
                }
            } header: { Text("Persona Aktif") }
            footer: { Text("Soul = kepribadian + system prompt agent. Ketuk untuk mengaktifkan.") }

            Section("Editor") {
                NavigationLink { PersonaSettingsView() } label: {
                    Label("Editor Persona & System Prompt", systemImage: "person.text.rectangle")
                }
                NavigationLink { SystemSettingsView() } label: {
                    Label("Override System Prompt (Full Akses)", systemImage: "terminal")
                }
                NavigationLink { BaysKnowledgeInspectorView() } label: {
                    Label("Pengetahuan Bawaan bays.Ai", systemImage: "book.closed.fill")
                }
            }
        }
        .navigationTitle("Soul")
        .baysScrollBottomInset()
    }
}

// MARK: - Toolsets (toggle tool nyata)

struct HermesToolsetsView: View {
    @Environment(\.hermesPalette) private var palette
    @Environment(AppStore.self) private var store
    @State private var searchQuery: String = ""

    private var specs: [ToolSpec] {
        let all = LocalTools.allAvailableSpecs(settings: store.settings)
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return all }
        return all.filter { ($0.name + " " + $0.label).localizedCaseInsensitiveContains(q) }
    }

    var body: some View {
        List {
            Section {
                Toggle("Semua Tools Agent", isOn: Binding(
                    get: { store.settings.toolsEnabled },
                    set: { store.settings.toolsEnabled = $0 }
                ))
                Toggle("Konfirmasi Tool Mutasi", isOn: Binding(
                    get: { store.settings.confirmMutatingTools },
                    set: { store.settings.confirmMutatingTools = $0 }
                ))
                NavigationLink { JSToolsSettingsView() } label: {
                    Label("Tool Custom JavaScript (\(store.settings.customJSTools.filter(\.enabled).count) aktif)",
                          systemImage: "curlybraces.square")
                }
                NavigationLink { HermesPluginsView() } label: {
                    Label("Plugins", systemImage: "puzzlepiece.extension")
                }
            } header: { Text("Toolset Utama") }

            Section {
                ForEach(specs) { spec in
                    Toggle(isOn: Binding(
                        get: { !store.settings.disabledTools.contains(spec.name) },
                        set: { on in
                            if on {
                                store.settings.disabledTools.removeAll { $0 == spec.name }
                            } else if !store.settings.disabledTools.contains(spec.name) {
                                store.settings.disabledTools.append(spec.name)
                            }
                        }
                    )) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(spec.label)
                            Text(spec.name).font(.caption2.monospaced()).foregroundStyle(.secondary)
                        }
                    }
                }
            } header: {
                Text("Tool (\(specs.filter { !store.settings.disabledTools.contains($0.name) }.count)/\(specs.count) aktif)")
            }
        }
        .searchable(text: $searchQuery, prompt: "Cari tool…")
        .navigationTitle("Toolsets")
        .baysScrollBottomInset()
    }
}

// MARK: - Logs (aktivitas + error nyata)

struct HermesLogsView: View {
    @Environment(\.hermesPalette) private var palette
    @Environment(AppStore.self) private var store
    @State private var revealRawLogs = false
    var body: some View {
        List {
            if let error = store.errorBanner ?? store.lastModelErrorDescription {
                Section("Error Terakhir") {
                    Text(error).font(.callout).foregroundStyle(.red)
                }
            }
            Section {
                // ronde31-activity-redacted: default teredaksi.
                Toggle("Tampilkan log mentah", isOn: $revealRawLogs).font(.caption)
                ForEach(store.activityItems.prefix(100)) { item in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Image(systemName: item.kind.icon).font(.caption)
                                .foregroundStyle(item.status == "error" ? .red : .blue)
                            Text(item.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                            Spacer()
                            Text(item.timestamp.formatted(date: .omitted, time: .shortened))
                                .font(.caption2).foregroundStyle(.secondary)
                        }
                        if !item.summary.isEmpty {
                            Text(revealRawLogs ? item.summary
                                 : PrivacyGate.redactForDiagnosticExport(item.summary))
                                .font(.caption).foregroundStyle(.secondary).lineLimit(3)
                        }
                        Text("\(item.kind.label) · \(item.status)\(item.durationMs.map { " · \($0) ms" } ?? "")")
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                }
                if store.activityItems.isEmpty {
                    Text("Belum ada log aktivitas.").foregroundStyle(.secondary)
                }
            } header: { Text("Log Aktivitas Agent (\(store.activityItems.count))") }

            if !store.activityLogs.isEmpty {
                Section("Log Sistem") {
                    ForEach(Array(store.activityLogs.suffix(50).enumerated()), id: \.offset) { _, line in
                        Text(revealRawLogs ? line
                             : PrivacyGate.redactForDiagnosticExport(line))
                            .font(.system(.caption, design: .monospaced))
                    }
                }
            }
            Section {
                NavigationLink { DebugSettingsView() } label: {
                    Label("Debug & Payload Mentah", systemImage: "ladybug")
                }
                Button(role: .destructive) {
                    store.activityItems.removeAll()
                } label: { Label("Bersihkan Log Aktivitas", systemImage: "trash") }
            }
        }
        .navigationTitle("Logs")
        .baysScrollBottomInset()
    }
}

// MARK: - Keys (status kunci tanpa menampilkan nilai)

struct HermesKeysView: View {
    @Environment(\.hermesPalette) private var palette
    @Environment(AppStore.self) private var store
    var body: some View {
        List {
            Section {
                ForEach(store.settings.profiles) { profile in
                    let hasKey = !(KeychainStore.loadStatus(account: profile.keychainAccount).value ?? "").isEmpty
                    HStack(spacing: 12) {
                        Image(systemName: hasKey ? "key.fill" : "key")
                            .foregroundStyle(hasKey ? .green : .secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(profile.name).fontWeight(.semibold)
                            Text(profile.model).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(hasKey ? "Terisi" : "Kosong")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(hasKey ? .green : .secondary)
                    }
                }
            } header: { Text("API Key Provider (Keychain)") }
            footer: { Text("Nilai kunci tidak pernah ditampilkan. Edit di Providers.") }

            Section {
                ForEach(store.settings.connectors) { connector in
                    let hasKey = !(KeychainStore.loadStatus(account: connector.keychainAccount).value ?? "").isEmpty
                    HStack(spacing: 12) {
                        Image(systemName: hasKey ? "key.fill" : "key")
                            .foregroundStyle(hasKey ? .green : .secondary)
                        Text(connector.name)
                        Spacer()
                        Text(connector.configurationStatusLabel)
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            } header: { Text("Token Konektor (Keychain)") }

            Section("Kelola") {
                NavigationLink { ProviderSettingsView() } label: {
                    Label("Providers & API Key", systemImage: "cpu")
                }
                NavigationLink { ConnectorsHubView() } label: {
                    Label("Connections & Token", systemImage: "link.badge.plus")
                }
            }
        }
        .navigationTitle("Keys")
        .baysScrollBottomInset()
    }
}
