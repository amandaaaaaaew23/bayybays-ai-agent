import SwiftUI

// MARK: - Profil Agent (config/SOUL/skills/routines per persona)

struct HermesAgentProfilesView: View {
    @Environment(AppStore.self) private var store
    var body: some View {
        List {
            Section {
                ForEach(store.settings.personas) { persona in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 10) {
                            Text(persona.emoji).font(.title3)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(persona.name).fontWeight(.bold)
                                Text(store.activeModelPillTitle).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if store.settings.activePersonaID == persona.id {
                                Text("Aktif").font(.caption.weight(.bold)).foregroundStyle(.blue)
                            } else {
                                Button("Pakai") { store.selectPersona(persona.id) }
                                    .buttonStyle(.bordered)
                            }
                        }
                        Text("Skills bawaan profil: \(persona.defaultSkillIDs.count) · Skills aktif: \(store.activeSkills().count) · Memori: \(store.memoriesV3.count) · Routines: \(store.settings.automations.filter(\.enabled).count)")
                            .font(.caption).foregroundStyle(.secondary)
                        Text(persona.systemPrompt).font(.caption).foregroundStyle(.secondary).lineLimit(3)
                    }
                    .padding(.vertical, 4)
                }
            } header: { Text("Profil Agent") }
            footer: {
                Text("Di iOS sandbox profil berbagi satu aplikasi: SOUL/skills per persona, model & memori bersama. Isolasi penuh per profil (proses/config terpisah) tidak bisa di iOS tanpa PC daemon.")
            }
            Section("Kelola Profil") {
                NavigationLink { HermesSoulView() } label: { Label("Soul / System Prompt", systemImage: "sparkles") }
                NavigationLink { HermesSkillsView() } label: { Label("Skills Hub", systemImage: "cube") }
                NavigationLink { MemoryView(isEmbeddedInTab: true) } label: { Label("Memory Editor", systemImage: "brain") }
                NavigationLink { HermesRoutinesView() } label: { Label("Routines / Cron", systemImage: "clock") }
                NavigationLink { PersonaSettingsView() } label: { Label("Editor Persona", systemImage: "person.text.rectangle") }
            }
        }
        .navigationTitle("Agent Profiles")
        .baysScrollBottomInset()
    }
}

// MARK: - Bots Mode (teammate + @handoff)

struct HermesBotsView: View {
    @Environment(AppStore.self) private var store
    @State private var handoffText: String = ""
    @State private var selectedBot: String = "Riset"

    private let bots = ["Riset", "Coder", "Reviewer", "Konten", "Data"]

    var body: some View {
        List {
            Section {
                ForEach(bots, id: \.self) { bot in
                    Button { selectedBot = bot } label: {
                        HStack {
                            Image(systemName: "person.crop.circle.badge.checkmark")
                                .foregroundStyle(selectedBot == bot ? .blue : .secondary)
                            Text("@\(bot)").foregroundStyle(.primary).fontWeight(.semibold)
                            Spacer()
                            if selectedBot == bot {
                                Image(systemName: "checkmark.circle.fill").foregroundStyle(.blue)
                            }
                        }
                    }
                }
            } header: { Text("Teammate Bots") }
            footer: { Text("Bot adalah peran sub-agent di dalam aplikasi (bukan akun/proses terpisah seperti gateway Hermes).") }

            Section("@handoff") {
                TextField("Tugas untuk @\(selectedBot)…", text: $handoffText, axis: .vertical)
                    .lineLimit(3...6)
                Button {
                    let task = handoffText.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !task.isEmpty else { return }
                    store.newChat()
                    store.selectedTab = .chat
                    store.send(text: "@handoff @\(selectedBot) \(task)", attachments: [])
                    handoffText = ""
                } label: {
                    Label("Kirim Handoff ke @\(selectedBot)", systemImage: "paperplane.fill")
                }
                .disabled(handoffText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            Section("Orkestrasi") {
                NavigationLink { TeamAgentSettingsView() } label: {
                    Label("Tim Agent (model per peran)", systemImage: "person.3.fill")
                }
                NavigationLink { HermesKanbanView() } label: {
                    Label("Kanban Review", systemImage: "rectangle.split.2x1")
                }
            }
        }
        .navigationTitle("Bots Mode")
        .baysScrollBottomInset()
    }
}

// MARK: - Queue & Steer

struct HermesQueueSteerView: View {
    @Environment(AppStore.self) private var store
    @State private var steerText: String = ""
    var body: some View {
        List {
            Section {
                HStack {
                    Image(systemName: store.isGenerating ? "play.circle.fill" : "pause.circle")
                        .foregroundStyle(store.isGenerating ? .blue : .secondary)
                    Text(store.isGenerating ? "Agent sedang bekerja" : "Agent idle")
                    Spacer()
                    if store.isGenerating {
                        Button("Stop", role: .destructive) { store.stopGeneration() }
                    }
                }
                if let status = store.toolStatus, !status.isEmpty {
                    Text(status).font(.caption).foregroundStyle(.secondary)
                }
            } header: { Text("Status") }

            Section {
                ForEach(store.queuedSteeringMessages) { msg in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(msg.text).lineLimit(3)
                        Text(msg.createdAt.formatted(date: .omitted, time: .shortened))
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                    .swipeActions {
                        Button(role: .destructive) {
                            store.queuedSteeringMessages.removeAll { $0.id == msg.id }
                        } label: { Text("Hapus") }
                    }
                }
                if store.queuedSteeringMessages.isEmpty {
                    Text("Antrean kosong. Pesan saat agent bekerja masuk antrean steering.")
                        .foregroundStyle(.secondary)
                }
            } header: { Text("Antrean Steering (\(store.queuedSteeringMessages.count))") }

            Section("Kirim Arahan") {
                TextField("Arahan untuk agent…", text: $steerText, axis: .vertical)
                    .lineLimit(2...5)
                Button {
                    let text = steerText.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !text.isEmpty else { return }
                    store.send(text: text, attachments: [])
                    steerText = ""
                } label: { Label("Kirim / Antrekan", systemImage: "paperplane.fill") }
                .disabled(steerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .navigationTitle("Queue & Steer")
        .baysScrollBottomInset()
    }
}

// MARK: - Approvals

struct HermesApprovalsView: View {
    @Environment(AppStore.self) private var store
    var body: some View {
        List {
            Section {
                if let pending = store.pendingToolConfirmation {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(pending.name).font(.headline)
                        if let banner = store.pendingToolTargetBanner, !banner.isEmpty {
                            Text(banner).font(.callout)
                        }
                        Text(pending.argumentsJSON)
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(6)
                        HStack(spacing: 12) {
                            Button(role: .destructive) { store.resolveToolConfirmation(false) } label: {
                                Label("Tolak", systemImage: "xmark.circle")
                            }
                            .buttonStyle(.bordered)
                            Button { store.resolveToolConfirmation(true) } label: {
                                Label("Setujui", systemImage: "checkmark.circle.fill")
                            }
                            .buttonStyle(.borderedProminent)
                        }
                    }
                    .padding(.vertical, 4)
                } else {
                    Text("Tidak ada persetujuan menunggu.").foregroundStyle(.secondary)
                }
            } header: { Text("Menunggu Persetujuan") }
            footer: {
                Text("Tool sandbox lokal risiko rendah (file workspace, shell mini, JS, plugin) jalan tanpa tap. Tool eksternal/destruktif (PC, kirim email, konektor) tetap butuh persetujuan.")
            }
            Section("Kebijakan") {
                Toggle("Konfirmasi Tool Mutasi Eksternal", isOn: Binding(
                    get: { store.settings.confirmMutatingTools },
                    set: { store.settings.confirmMutatingTools = $0 }
                ))
                NavigationLink { HermesToolsetsView() } label: {
                    Label("Toolsets & Izin per Tool", systemImage: "hammer")
                }
                NavigationLink { MCPServerSettingsView() } label: {
                    Label("Izin MCP (Bebas/Konfirmasi/Dilarang)", systemImage: "powerplug")
                }
            }
        }
        .navigationTitle("Approvals")
        .baysScrollBottomInset()
    }
}

// MARK: - Brain Hub

struct HermesBrainView: View {
    @Environment(AppStore.self) private var store
    var body: some View {
        List {
            Section("Model") {
                Button { store.showModelSelectorSheet = true } label: {
                    HStack {
                        Label("Model & Fallback", systemImage: "cpu")
                        Spacer()
                        Text(store.activeModelPillTitle).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                NavigationLink { ParameterSettingsView() } label: {
                    Label("Effort & Parameter (reasoning, token)", systemImage: "slider.horizontal.3")
                }
                NavigationLink { ModelUsageSettingsView() } label: {
                    Label("Usage & Cost Guard", systemImage: "chart.bar")
                }
                NavigationLink { ProviderSettingsView() } label: {
                    Label("Providers", systemImage: "waveform.path")
                }
            }
            Section("Kemampuan") {
                NavigationLink { HermesSkillsView() } label: {
                    Label("Skills Hub (\(store.settings.skills.count) terpasang)", systemImage: "cube")
                }
                NavigationLink { HermesToolsetsView() } label: {
                    Label("Toolsets", systemImage: "hammer")
                }
                NavigationLink { HermesPluginsView() } label: {
                    Label("Plugin Catalog (\(HermesPluginState.enabledCount(store: store)) aktif)", systemImage: "puzzlepiece.extension")
                }
                NavigationLink { MCPServerSettingsView() } label: {
                    Label("MCP Server", systemImage: "powerplug")
                }
                NavigationLink { ConnectorsHubView() } label: {
                    Label("Connections / MCP Client", systemImage: "point.3.connected.trianglepath.dotted")
                }
            }
            Section("Ingatan & Jiwa") {
                NavigationLink { MemoryView(isEmbeddedInTab: true) } label: {
                    Label("Memory Editor (\(store.memoriesV3.count))", systemImage: "brain")
                }
                NavigationLink { HermesSoulView() } label: {
                    Label("Soul", systemImage: "sparkles")
                }
                NavigationLink { HermesSelfImprovingView() } label: {
                    Label("Self-Improving Skills", systemImage: "arrow.triangle.2.circlepath")
                }
                NavigationLink { HermesMemorySnapshotView() } label: {
                    Label("Memory Snapshot", systemImage: "camera.viewfinder")
                }
            }
        }
        .navigationTitle("Brain")
        .baysScrollBottomInset()
    }
}

// MARK: - Self-Improving Skills dari trace

struct HermesSelfImprovingView: View {
    @Environment(AppStore.self) private var store
    var body: some View {
        List {
            Section {
                ForEach(store.evalService.proposals) { proposal in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(proposal.targetName).fontWeight(.bold)
                            Spacer()
                            Text(proposal.status).font(.caption.weight(.semibold))
                                .foregroundStyle(proposal.status == "pending" ? .orange : .secondary)
                        }
                        Text(proposal.reason).font(.caption).foregroundStyle(.secondary)
                        Text(proposal.proposedText).font(.caption).lineLimit(4)
                        HStack(spacing: 10) {
                            if proposal.status == "pending" {
                                Button("Terapkan") {
                                    _ = store.evalService.applyProposal(id: proposal.id, settings: &store.settings)
                                }
                                .buttonStyle(.borderedProminent)
                                Button("Tolak", role: .destructive) {
                                    if let i = store.evalService.proposals.firstIndex(where: { $0.id == proposal.id }) {
                                        store.evalService.proposals[i].status = "rejected"
                                    }
                                }
                                .buttonStyle(.bordered)
                            }
                            if proposal.status == "applied" {
                                Button("Rollback") {
                                    _ = store.evalService.rollbackProposal(id: proposal.id, settings: &store.settings)
                                }
                                .buttonStyle(.bordered)
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }
                if store.evalService.proposals.isEmpty {
                    Text("Belum ada usulan perbaikan dari trace evaluasi.")
                        .foregroundStyle(.secondary)
                }
            } header: { Text("Usulan Perbaikan Skill/Persona") }
            footer: { Text("Usulan berasal dari evaluasi trace tool/jawaban. Terapkan hanya setelah dibaca; rollback tersedia.") }
            Section {
                NavigationLink { EvaluationView() } label: {
                    Label("Evaluasi & Self-Review", systemImage: "chart.bar.doc.horizontal")
                }
            }
        }
        .navigationTitle("Self-Improving")
        .baysScrollBottomInset()
    }
}

// MARK: - Memory Snapshot

struct HermesMemorySnapshotView: View {
    @Environment(AppStore.self) private var store
    @State private var shareFile: ExportFile?
    @State private var status: String?

    var body: some View {
        List {
            Section {
                LabeledContent("Memori", value: "\(store.memoriesV3.count) item")
                LabeledContent("Persona", value: store.settings.activePersona.name)
                LabeledContent("Skills terpasang", value: "\(store.settings.skills.count)")
                LabeledContent("Chat/proyek", value: "\(store.chats.count)")
            } header: { Text("Snapshot Saat Ini") }
            Section {
                Button { exportSnapshot() } label: {
                    Label("Ekspor Snapshot Memori (JSON)", systemImage: "square.and.arrow.up")
                }
                NavigationLink { SyncBackupView() } label: {
                    Label("Backup Terenkripsi AES-256-GCM", systemImage: "lock.shield")
                }
                if let status {
                    Text(status).font(.caption).foregroundStyle(.secondary)
                }
            } footer: { Text("Snapshot JSON tidak berisi API key/token. Backup terenkripsi untuk pemulihan penuh.") }
        }
        .navigationTitle("Memory Snapshot")
        .baysScrollBottomInset()
        .sheet(item: $shareFile) { f in ShareSheet(items: [f.url]) }
    }

    private func exportSnapshot() {
        let payload: [String: Any] = [
            "exportedAt": ISO8601DateFormatter().string(from: Date()),
            "persona": store.settings.activePersona.name,
            "memories": store.memoriesV3.map {
                ["category": $0.category.rawValue, "content": $0.content,
                 "sensitivity": $0.sensitivity.rawValue, "pinned": $0.pinned]
            },
            "skills": store.settings.skills.map(\.name),
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys]) else {
            status = "Gagal membuat snapshot."
            return
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("bays-memory-snapshot.json")
        do {
            try data.write(to: url)
            shareFile = ExportFile(url: url)
            status = "Snapshot siap dibagikan."
        } catch {
            status = "Gagal menulis snapshot: \(error.localizedDescription)"
        }
    }
}

// MARK: - Work Hub (artifacts, cron history, kanban, files, processes)

struct HermesWorkHubView: View {
    @Environment(AppStore.self) private var store
    var body: some View {
        List {
            Section("Work") {
                NavigationLink { HermesArtifactsView() } label: {
                    Label("Artifacts", systemImage: "archivebox")
                }
                NavigationLink { HermesRoutinesView() } label: {
                    Label("Routines / Cron", systemImage: "clock")
                }
                NavigationLink { HermesKanbanView() } label: {
                    Label("Kanban Review", systemImage: "rectangle.split.2x1")
                }
                NavigationLink { HermesProjectsView() } label: {
                    Label("Projects / Files Chat", systemImage: "folder.badge.gearshape")
                }
            }
            Section {
                ForEach(store.settings.automations) { rule in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(rule.name).fontWeight(.semibold)
                        Text(rule.lastRunAt.map {
                            "Terakhir jalan \($0.formatted(date: .abbreviated, time: .shortened))"
                        } ?? "Belum pernah jalan")
                        .font(.caption).foregroundStyle(.secondary)
                        if let summary = rule.lastResultSummary, !summary.isEmpty {
                            Text(summary).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                        }
                    }
                }
                if store.settings.automations.isEmpty {
                    Text("Belum ada riwayat cron lokal.").foregroundStyle(.secondary)
                }
            } header: { Text("Riwayat Trigger Cron Lokal") }
            Section {
                HStack {
                    Image(systemName: store.isGenerating ? "play.circle.fill" : "pause.circle")
                    Text(store.isGenerating ? "Proses agent berjalan" : "Tidak ada proses agent")
                    Spacer()
                    if store.isGenerating {
                        Button("Stop", role: .destructive) { store.stopGeneration() }
                    }
                }
                LabeledContent("Browser", value: "\(store.browser.tabs.count) tab")
                LabeledContent("MCP Server", value: store.mcpServer.isListening ? "Aktif" : "Mati")
                LabeledContent("Remote Test", value: store.remoteTest.isEnabled ? "Aktif" : "Mati")
                NavigationLink { HermesLogsView() } label: {
                    Label("Logs Proses", systemImage: "doc.text")
                }
            } header: { Text("Processes") }
            footer: {
                Text("iOS sandbox: tidak ada proses daemon bebas/gateway multi-platform di iPhone. Proses 24/7 dan gateway Telegram/Discord/dll butuh PC daemon; di sini statusnya ditampilkan jujur.")
            }
        }
        .navigationTitle("Work")
        .baysScrollBottomInset()
    }
}
