import SwiftUI
import UniformTypeIdentifiers
import EventKit
import UIKit

// MARK: - 1. Health Dashboard Provider & Smart Router (SystemHealthView)

struct SystemHealthView: View {
    @Environment(AppStore.self) private var store
    @State private var isProbing = false
    @State private var probeNotes: [String: String] = [:]

    var body: some View {
        @Bindable var store = store
        List {
            Section("Privacy Gate & Mode Default") {
                Picker("Privasi Chat Baru", selection: $store.settings.defaultPrivacyLevel) {
                    ForEach(PrivacyLevel.allCases) { p in
                        Label(p.label, systemImage: p.icon).tag(p)
                    }
                }
                Text(store.settings.defaultPrivacyLevel.explanation)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                LabeledContent("Jaringan iPhone", value: "\(store.syncService.connectionLabel) (\(store.syncService.isOnline ? "Online" : "Offline"))")
                    .font(.caption)
            }

            Section {
                Button {
                    Task { await probeAllFreeModels() }
                } label: {
                    if isProbing {
                        HStack { ProgressView(); Text("Menguji latensi & kesehatan provider…") }
                    } else {
                        Label("Probe Kesehatan Semua Gateway Gratis", systemImage: "waveform.path.ecg")
                    }
                }
                .disabled(isProbing)

                Button("Reset Semua Circuit Breaker / Cooldown") {
                    store.freeRouter.resetAllCooldowns()
                    probeNotes.removeAll()
                    store.haptic()
                }
                .font(.caption.weight(.semibold))

                ForEach(store.settings.freeModels) { cand in
                    let cool = store.freeRouter.cooldownRemaining(for: cand.id)
                    let st = store.freeRouter.states[cand.id]
                    HStack {
                        Circle()
                            .fill(!cand.enabled ? Color.gray : (cool > 0 ? Color.orange : Color.green))
                            .frame(width: 9, height: 9)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text("\(cand.providerName) · \(cand.shortName)")
                                    .font(.subheadline.weight(.semibold))
                                if cand.isZeroRetention {
                                    Text("ZDR").font(.caption2)
                                        .padding(.horizontal, 5).padding(.vertical, 1)
                                        .background(Color.green.opacity(0.16), in: Capsule())
                                }
                            }
                            if cool > 0 {
                                Text("OPEN (Cooldown \(cool) dtk) · Gagal \(st?.consecutiveFailures ?? 1)x")
                                    .font(.caption2).foregroundStyle(.orange)
                            } else {
                                let lat = st?.lastLatencyMs.map { "\($0) ms" } ?? "belum diuji"
                                Text("CLOSED (Sehat) · Latensi: \(lat)")
                                    .font(.caption2).foregroundStyle(.secondary)
                            }
                            if let note = probeNotes[cand.id] ?? st?.lastError {
                                Text(note).font(.caption2).foregroundStyle(.tertiary).lineLimit(1)
                            }
                        }
                        Spacer()
                    }
                }
            } header: { Text("Circuit Breaker Gateway Gratis") }

            Section("Use Model API & Ollama PC Lokal") {
                ForEach(store.settings.profiles) { prof in
                    let hasKey = !(KeychainStore.loadStatus(account: prof.keychainAccount).value ?? "").isEmpty
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(prof.name) · \(prof.model)").font(.subheadline.weight(.semibold))
                            Text(prof.baseURL).font(.caption2.monospaced()).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 2) {
                            Text((prof.isLocalOrPrivateEndpoint || hasKey) ? "Siap" : "Tanpa Key")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle((prof.isLocalOrPrivateEndpoint || hasKey) ? .green : .orange)
                            if prof.canHandleSecretChat {
                                Text("Secret-Safe 🔒").font(.caption2).foregroundStyle(.green)
                            }
                        }
                    }
                }

                if let pc = store.settings.activePC {
                    let online = store.pcService.onlineByPC[pc.id] == true
                    let ollama = store.pcService.ollamaStatusByPC[pc.id]
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("PC Daemon: \(pc.name)").font(.subheadline.weight(.semibold))
                            Text("Ollama: \(ollama?.running == true ? "Aktif (\(ollama?.models.count ?? 0) model)" : "Belum jalan")")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(online ? "Online ✅" : "Offline")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(online ? .green : .secondary)
                    }
                } else {
                    Text("Belum ada PC Ubuntu terdaftar untuk fallback Ollama lokal.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("Health Dashboard")
        .baysScrollBottomInset()
    }

    private func probeAllFreeModels() async {
        isProbing = true
        for cand in store.settings.freeModels where cand.enabled {
            let res = await store.freeRouter.probeCandidate(cand)
            probeNotes[cand.id] = "\(res.note) (\(res.latencyMs) ms)"
        }
        isProbing = false
    }
}

// MARK: - 2. Memori Sejati 5 Lapis (MemoryView)

struct MemoryView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    var isEmbeddedInTab: Bool = false

    @State private var searchText = ""
    @State private var selectedCategory: MemoryCategory? = nil
    @State private var editingItem: MemoryItem? = nil
    @State private var showAddSheet = false
    @State private var showImportMarkdown = false
    @State private var exportFile: ExportFile?
    @State private var statusMessage: String?
    @State private var syncingPC = false

    private var filteredItems: [MemoryItem] {
        MemoryManager.search(items: store.memoriesV3, query: searchText, category: selectedCategory)
    }

    var body: some View {
        @Bindable var store = store
        NavigationStack {
            List {
                // Filter Kategori 5 Lapis
                Section {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            categoryChip(title: "Semua (\(store.memoriesV3.count))", icon: "tray.full", active: selectedCategory == nil) {
                                selectedCategory = nil
                            }
                            ForEach(MemoryCategory.allCases) { cat in
                                let cnt = store.memoriesV3.filter { $0.category == cat }.count
                                categoryChip(title: "\(cat.label) (\(cnt))", icon: cat.icon, active: selectedCategory == cat) {
                                    selectedCategory = cat
                                }
                            }
                        }
                        .padding(.vertical, 4)
                    }

                    Toggle("Suntikkan memori relevan ke system prompt", isOn: $store.settings.memoryEnabled)
                    NumberInputRow(label: "Batas karakter suntik prompt", unit: "chars",
                                   value: $store.settings.memoryMaxChars, range: 200...32000)
                }

                if let statusMessage {
                    Section {
                        Text(statusMessage).font(.caption).foregroundStyle(.secondary)
                    }
                }

                Section("Daftar Memori (\(filteredItems.count))") {
                    if filteredItems.isEmpty {
                        Text("Belum ada memori pada filter ini. Ketuk + untuk menambah fakta/orang/proyek/preferensi, atau impor file Markdown (MEMORY.md).")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    ForEach(filteredItems) { item in
                        Button {
                            editingItem = item
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 6) {
                                    Label(item.category.label, systemImage: item.category.icon)
                                        .font(.caption2.weight(.bold))
                                        .foregroundStyle(store.accentColor)
                                    if item.pinned {
                                        Image(systemName: "pin.fill").font(.caption2).foregroundStyle(.orange)
                                    }
                                    if item.sensitivity == .secret {
                                        Label("Secret", systemImage: "lock.fill")
                                            .font(.caption2.weight(.semibold))
                                            .foregroundStyle(.red)
                                    }
                                    Spacer()
                                    Text(item.sourceRef)
                                        .font(.caption2)
                                        .foregroundStyle(.tertiary)
                                        .lineLimit(1)
                                }
                                Text(item.content)
                                    .font(.callout)
                                    .foregroundStyle(.primary)
                                    .multilineTextAlignment(.leading)
                            }
                            .padding(.vertical, 2)
                        }
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) {
                                store.memoriesV3.removeAll { $0.id == item.id }
                                store.settings.memories.removeAll {
                                    $0.lowercased() == item.content.lowercased()
                                }
                            } label: { Label("Hapus", systemImage: "trash") }

                            Button {
                                if let idx = store.memoriesV3.firstIndex(where: { $0.id == item.id }) {
                                    store.memoriesV3[idx].pinned.toggle()
                                    store.memoriesV3[idx].updatedAt = Date()
                                }
                            } label: {
                                Label(item.pinned ? "Lepas Pin" : "Pin", systemImage: "pin")
                            }
                            .tint(.orange)
                        }
                    }
                }

                Section("Impor Markdown, Ekspor & Sync PC") {
                    Button {
                        showImportMarkdown = true
                    } label: {
                        Label("Impor Markdown (Tempel / File .md + Saring Secret)", systemImage: "doc.badge.plus")
                    }

                    Button {
                        // ronde31-export-checked-memories-md
                        let md = MemoryManager.exportMarkdown(items: store.memoriesV3)
                        let url = FileManager.default.temporaryDirectory
                            .appendingPathComponent("bays-memories-\(UUID().uuidString).md")
                        do {
                            try md.write(to: url, atomically: true, encoding: .utf8)
                            exportFile = ExportFile(url: url)
                        } catch {
                            statusMessage = "Gagal ekspor Markdown: \(error.localizedDescription)"
                        }
                    } label: {
                        Label("Ekspor sebagai Markdown (.md)", systemImage: "doc.richtext")
                    }

                    Button {
                        // ronde31-export-checked-memories-json
                        let enc = JSONEncoder()
                        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
                        enc.dateEncodingStrategy = .iso8601
                        do {
                            let data = try enc.encode(store.memoriesV3)
                            let url = FileManager.default.temporaryDirectory
                                .appendingPathComponent("bays-memories-\(UUID().uuidString).json")
                            try data.write(to: url, options: .atomic)
                            exportFile = ExportFile(url: url)
                        } catch {
                            statusMessage = "Gagal ekspor JSON: \(error.localizedDescription)"
                        }
                    } label: {
                        Label("Ekspor sebagai JSON", systemImage: "curlybraces")
                    }

                    if let pc = store.settings.activePC {
                        Button {
                            Task { await syncWithPC(pc: pc) }
                        } label: {
                            if syncingPC {
                                HStack { ProgressView(); Text("Menyinkronkan ke \(pc.name)…") }
                            } else {
                                Label("Sinkronkan Memori ke PC Daemon (\(pc.name))", systemImage: "arrow.triangle.2.circlepath")
                            }
                        }
                        .disabled(syncingPC)
                    }
                }
            }
            .searchable(text: $searchText, prompt: "Cari fakta, orang, proyek, preferensi…")
            .navigationTitle("Memori Sejati")
            .baysScrollBottomInset()
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if !isEmbeddedInTab {
                        Button("Tutup") { dismiss() }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showAddSheet = true
                    } label: { Image(systemName: "plus.circle.fill") }
                }
            }
            .sheet(isPresented: $showAddSheet) {
                MemoryItemEditorSheet(existing: nil)
            }
            .sheet(item: $editingItem) { item in
                MemoryItemEditorSheet(existing: item)
            }
            .sheet(isPresented: $showImportMarkdown) {
                MemoryMarkdownImportSheet { msg in statusMessage = msg }
            }
            .sheet(item: $exportFile) { f in ShareSheet(items: [f.url]) }
        }
    }

    private func categoryChip(title: String, icon: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.caption.weight(.semibold))
                .foregroundStyle(active ? store.accentForegroundColor : .primary)
                .padding(.horizontal, 11).padding(.vertical, 7)
                .background(active ? store.accentColor : Color.primary.opacity(0.07), in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private func syncWithPC(pc: PCProfile) async {
        syncingPC = true
        do {
            let merged = try await store.pcService.syncMemories(pc: pc, localItems: store.memoriesV3)
            store.memoriesV3 = merged
            store.settings.lastPCSyncAt = Date()
            statusMessage = "✅ Tersinkron dengan \(pc.name): total \(merged.count) memori."
        } catch {
            statusMessage = "⚠️ Gagal sync PC: \(error.localizedDescription)"
        }
        syncingPC = false
    }
}

struct MemoryItemEditorSheet: View {
    let existing: MemoryItem?
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    @State private var category: MemoryCategory = .fact
    @State private var content: String = ""
    @State private var sensitivity: PrivacyLevel = .personal
    @State private var pinned: Bool = false
    @State private var saveError58: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("Kategori & Sensitivitas") {
                    Picker("Kategori", selection: $category) {
                        ForEach(MemoryCategory.allCases) { c in
                            Label(c.label, systemImage: c.icon).tag(c)
                        }
                    }
                    Picker("Privasi Memori", selection: $sensitivity) {
                        ForEach(PrivacyLevel.allCases) { p in
                            Label(p.label, systemImage: p.icon).tag(p)
                        }
                    }
                    Toggle("Sematkan (Selalu Prioritas Disuntikkan)", isOn: $pinned)
                }
                Section {
                    TextEditor(text: $content)
                        .frame(minHeight: 140)
                } header: { Text("Isi Memori") }
                footer: { Text(saveError58 ?? "Memori berlabel Secret tidak pernah disuntikkan saat chat memakai Gateway Gratis publik.") }
            }
            .navigationTitle(existing == nil ? "Tambah Memori" : "Edit Memori")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Batal") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Simpan") {
                        let clean = content.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !clean.isEmpty else { return }
                        // RONDE58_MEMORY_EDITOR_CAPS: editor manual
                        // dulu tanpa cap; paste raksasa membuat save
                        // requireAll gagal selamanya. Tolak terang
                        // tanpa dismiss; edit yang mengecilkan item
                        // lama tetap boleh (jalur pemulihan).
                        let isShrink58 = existing.map {
                            clean.utf8.count < $0.content.utf8.count
                        } ?? false
                        if clean.utf8.count > 16_384 && !isShrink58 {
                            saveError58 = "MEMORY_TOO_LARGE: satu memori maks 16 KB; ringkas dulu, tidak ada yang disimpan."
                            return
                        }
                        if existing == nil && store.memoriesV3.count >= 2_000 {
                            saveError58 = "MEMORY_FULL: sudah 2.000 memori; hapus yang lama dulu, tidak ada yang disimpan."
                            return
                        }
                        saveError58 = nil
                        if let ex = existing,
                           let idx = store.memoriesV3.firstIndex(where: { $0.id == ex.id }) {
                            store.memoriesV3[idx].category = category
                            store.memoriesV3[idx].content = clean
                            // Ronde156 sensitivitas tidak turun di editor.
                            store.memoriesV3[idx].sensitivity =
                                MemoryManager.sensitivityRank(sensitivity) > MemoryManager.sensitivityRank(store.memoriesV3[idx].sensitivity)
                                ? sensitivity : store.memoriesV3[idx].sensitivity
                            store.memoriesV3[idx].pinned = pinned
                            store.memoriesV3[idx].updatedAt = Date()
                            if store.memoriesV3[idx].sensitivity == .secret {
                                store.settings.memories.removeAll {
                                    $0.lowercased() == clean.lowercased()
                                }
                            }
                        } else {
                            store.memoriesV3.insert(MemoryItem(
                                category: category,
                                content: clean,
                                sensitivity: sensitivity,
                                pinned: pinned,
                                sourceRef: "manual"
                            ), at: 0)
                        }
                        dismiss()
                    }
                    .fontWeight(.semibold)
                    .disabled(content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .onAppear {
                if let ex = existing {
                    category = ex.category
                    content = ex.content
                    sensitivity = ex.sensitivity
                    pinned = ex.pinned
                }
            }
        }
    }
}

struct MemoryMarkdownImportSheet: View {
    var onImported: (String) -> Void
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    @State private var markdownText = ""
    @State private var sourceName = "MEMORY.md"
    @State private var redactSecrets = true
    @State private var showFileImporter = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Sumber Markdown (MEMORY.md / USER.md / Catatan)") {
                    TextField("Label sumber", text: $sourceName)
                    Button {
                        showFileImporter = true
                    } label: {
                        Label("Pilih File Markdown (.md / .txt)", systemImage: "doc.text")
                    }
                    Toggle("Saring & Sensor Pola Secret (sk-, ghp_, seed phrase)", isOn: $redactSecrets)
                }
                Section {
                    TextEditor(text: $markdownText)
                        .frame(minHeight: 220)
                        .font(.caption.monospaced())
                } header: { Text("Tempel Isi Markdown") }
                footer: { Text("Heading seperti ## Preferensi, ## Proyek, ## Orang otomatis dikelompokkan ke kategorinya. Bila toggle sensor dimatikan, baris berpola secret otomatis dikunci ke level Secret (hanya lokal).") }
            }
            .navigationTitle("Impor Markdown")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Batal") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Impor") {
                        let res = MemoryManager.importMarkdown(
                            markdownText,
                            sourceName: sourceName,
                            redactSecrets: redactSecrets,
                            existing: store.memoriesV3
                        )
                        store.memoriesV3.insert(contentsOf: res.added, at: 0)
                        // RONDE58_MEMORY_IMPORT_CAPS: laporan jujur —
                        // kelebihan cap + status persist disebut,
                        // bukan ✅ polos saat belum tertulis.
                        let persist58 = store.memoriesPersistDirty
                            ? " ⚠️ Belum tertulis ke disk, akan dicoba lagi saat background."
                            : ""
                        onImported("✅ Diimpor \(res.added.count) memori baru · \(res.skippedDuplicates) duplikat dilewati · \(res.secretsFiltered) pola secret disaring · \(res.skippedOverLimit) melewati batas (maks total 2.000, per item 16 KB).\(persist58)")
                        dismiss()
                    }
                    .fontWeight(.semibold)
                    .disabled(markdownText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .fileImporter(isPresented: $showFileImporter, allowedContentTypes: [.plainText, .text, .item]) { res in
                guard case .success(let url) = res else { return }
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                if let text = try? CappedFile.text(at: url, maxBytes: CappedFile.textMaxBytes) {
                    sourceName = url.lastPathComponent
                    markdownText = text
                }
            }
        }
    }
}

// MARK: - 3. Katalog Konektor Satu-Klik & MCP Client Hub (ConnectorsHubView)

struct ConnectorsHubView: View {
    @Environment(AppStore.self) private var store
    @State private var quickTokenDraft = ""
    @State private var quickTargetDraft = ""
    @State private var activePresetKey: String?
    @State private var gmailEmail = ""
    @State private var gmailAppPassword = ""
    @State private var statusBanner: String?
    @State private var showGmailSheet = false
    @State private var newMCPName = ""
    @State private var newMCPURL = ""
    @State private var newMCPToken = ""
    @State private var discoveringID: UUID?

    var body: some View {
        List {
            if let statusBanner {
                Section {
                    Text(statusBanner).font(.caption).foregroundStyle(.secondary)
                }
            }

            Section {
                oneClickRow(
                    icon: "chevron.left.forwardslash.chevron.right",
                    title: "GitHub (Fine-Grained PAT)",
                    subtitle: "Akses repo, issue, & PR langsung dari iPhone (Keychain).",
                    presetKey: "github"
                )
                oneClickRow(
                    icon: "paperplane.fill",
                    title: "Telegram Bot",
                    subtitle: "Kirim pesan & notifikasi 24/7 via Bot API resmi (token di Keychain).",
                    presetKey: "telegram"
                )
                oneClickRow(
                    icon: "doc.richtext",
                    title: "Notion Integration",
                    subtitle: "Baca/tulis database & halaman Notion (Internal Integration Secret).",
                    presetKey: "notion"
                )
                oneClickRow(
                    icon: "bubble.left.and.exclamationmark.bubble.right.fill",
                    title: "Discord Bot / Webhook",
                    subtitle: "Kirim laporan atau interaksi server Discord pribadi.",
                    presetKey: "discord"
                )

                // Gmail via PC Daemon (Penjelasan jujur batas iOS)
                Button {
                    showGmailSheet = true
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "envelope.badge.shield.half.filled")
                            .font(.title3)
                            .foregroundStyle(store.accentColor)
                            .frame(width: 32)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Gmail (via PC Ubuntu Daemon)")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary)
                            Text("Jujur teknis: iOS murni tanpa backend berbayar terkena blokir IMAP mentah & batas Google OAuth Testing 7 hari. Solusi stabil permanen: IMAP/SMTP App Password di PC Daemon.")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                // Apple EventKit Kalender & Reminder Native
                Button {
                    Task { await testNativeEventKit() }
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "calendar.badge.checkmark")
                            .font(.title3)
                            .foregroundStyle(.green)
                            .frame(width: 32)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Kalender & Pengingat (Native Apple EventKit)")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary)
                            Text("Sudah aktif sebagai tool agent tanpa OAuth & tidak pernah expired (otomatis mencakup Google Calendar/iCloud yang login di iPhone). Ketuk untuk tes.")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            } header: { Text("Katalog Konektor Satu-Klik") }

            // MCP Client Hub
            Section {
                let mcpConnectors = store.settings.connectors.filter { $0.kind == .mcp }
                if mcpConnectors.isEmpty {
                    Text("Belum ada server MCP HTTP terdaftar.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                ForEach(mcpConnectors) { conn in
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            NavigationLink {
                                ConnectorEditorView(connectorID: conn.id)
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(conn.name).font(.subheadline.weight(.bold))
                                    // ronde31-connector-host-only
                                    Text(URLComponents(string: conn.baseURL)?.host ?? conn.kind.label)
                                        .font(.caption2.monospaced()).foregroundStyle(.secondary).lineLimit(1)
                                }
                            }
                            Toggle("", isOn: Binding(
                                get: { conn.enabled },
                                set: { on in
                                    guard let i = store.settings.connectors.firstIndex(where: { $0.id == conn.id }) else { return }
                                    if on, !conn.isConfigured(
                                        token: KeychainStore.loadStatus(
                                            account: conn.keychainAccount).value ?? "") {
                                        statusBanner = "CONNECTOR_DISABLED_OR_UNCONFIGURED: isi URL/token nyata dulu."
                                        return
                                    }
                                    store.settings.connectors[i].enabled = on
                                    if !on { LocalTools.mcpSessions.clearConnector(conn.id) }
                                }
                            ))
                            .labelsHidden()
                        }

                        HStack(spacing: 10) {
                            Button {
                                Task { await runMCPDiscovery(connector: conn) }
                            } label: {
                                if discoveringID == conn.id {
                                    HStack(spacing: 4) { ProgressView().controlSize(.mini); Text("Memuat…") }
                                } else {
                                    Label("Muat tools/list (\(conn.discoveredTools.count))", systemImage: "arrow.triangle.2.circlepath")
                                }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)

                            Toggle("Ekspos ke Agent", isOn: Binding(
                                get: { conn.exposeMCPToolsToAgent },
                                set: { val in
                                    if let i = store.settings.connectors.firstIndex(where: { $0.id == conn.id }) {
                                        store.settings.connectors[i].exposeMCPToolsToAgent = val
                                        if !val { LocalTools.mcpSessions.clearConnector(conn.id) }
                                    }
                                }
                            ))
                            .font(.caption2)
                        }

                        if !conn.discoveredTools.isEmpty {
                            Text("Tools ditemukan: " + conn.discoveredTools.map(\.remoteName).joined(separator: ", "))
                                .font(.caption2.monospaced())
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text("Tambah Server MCP HTTP Baru").font(.caption.weight(.bold))
                    TextField("Nama Server MCP", text: $newMCPName)
                    TextField("URL Endpoint (https://.../mcp)", text: $newMCPURL)
                        .autocapitalization(.none).autocorrectionDisabled()
                        .font(.caption.monospaced())
                    SecureField("Bearer Token (opsional, disimpan di Keychain)", text: $newMCPToken)
                    HStack {
                        Button("Tambah & Discover Tools") {
                            addCustomMCPServer()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(newMCPURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                        if let pc = store.settings.activePC {
                            Spacer()
                            Button("Tambah MCP PC Daemon") {
                                addPCDaemonMCPServer(pc: pc)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }
                }
                .padding(.vertical, 4)
            } header: { Text("MCP Client Hub (Streamable HTTP JSON-RPC)") }
            footer: { Text("Setiap tool yang ditemukan dari tools/list otomatis terdaftar ke agent sehingga AI dapat memanggilnya langsung.") }

            Section("Semua Konektor Terdaftar") {
                NavigationLink {
                    ConnectorSettingsView()
                } label: {
                    Label("Kelola Semua Konektor HTTP / Webhook / MCP (\(store.settings.connectors.count))", systemImage: "slider.horizontal.3")
                }
            }
        }
        .navigationTitle("Konektor & MCP Hub")
        .sheet(isPresented: Binding(
            get: { activePresetKey != nil },
            set: { if !$0 { activePresetKey = nil } }
        )) {
            if let key = activePresetKey {
                OneClickConnectorSetupSheet(presetKey: key) { msg in
                    statusBanner = msg
                }
            }
        }
        .sheet(isPresented: $showGmailSheet) {
            GmailPCDaemonSetupSheet { msg in statusBanner = msg }
        }
        .onDisappear {
            // ronde33-clear-secret-state
            gmailAppPassword = ""
            quickTokenDraft = ""
            newMCPToken = ""
        }
    }

    private func oneClickRow(icon: String, title: String, subtitle: String, presetKey: String) -> some View {
        let configured = store.settings.connectors.first { $0.servicePreset == presetKey }
            .map { !(KeychainStore.loadStatus(account: $0.keychainAccount).value ?? "").isEmpty } ?? false
        return Button {
            activePresetKey = presetKey
        } label: {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.title3)
                    .foregroundStyle(store.accentColor)
                    .frame(width: 32)
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                        if configured {
                            Text("Aktif ✅").font(.caption2.weight(.bold)).foregroundStyle(.green)
                        }
                    }
                    Text(subtitle).font(.caption2).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
            }
        }
    }

    private func testNativeEventKit() async {
        do {
            let events = try await LocalTools.calendarEvents(days: 3)
            statusBanner = "✅ EventKit Kalender Siap:\n\(String(events.prefix(240)))"
        } catch {
            statusBanner = "⚠️ EventKit: \(error.localizedDescription)"
        }
    }

    private func runMCPDiscovery(connector: ConnectorProfile) async {
        // Preset contoh belum diatur: jangan dipanggil, jangan dilaporkan rusak.
        guard !ConnectorProfile.isPlaceholderValue(connector.baseURL) else {
            statusBanner = "ℹ️ Server MCP '\(connector.name)' belum diatur — isi URL endpoint nyata dulu di editor konektor."
            return
        }
        discoveringID = connector.id
        // RONDE55_DISCOVERY_FINGERPRINT: hasil discovery basi (endpoint
        // sudah diedit user selama await) tidak boleh menimpa hasil baru.
        let fingerprint55 = connector.baseURL + "|" + connector.auth.rawValue
            + "|" + connector.headersJSON
        do {
            let tools = try await MCPClientHub.discoverTools(connector: connector)
            if let idx = store.settings.connectors.firstIndex(where: { $0.id == connector.id }),
               store.settings.connectors[idx].baseURL + "|"
                   + store.settings.connectors[idx].auth.rawValue + "|"
                   + store.settings.connectors[idx].headersJSON == fingerprint55 {
                store.settings.connectors[idx].discoveredTools = tools
                // Ronde 23: discovery sukses user = boleh aktif hanya bila
                // terkonfigurasi nyata (URL/token), bukan paksa enabled.
                var probe = store.settings.connectors[idx]
                probe.enabled = true
                if probe.isConfigured(token: KeychainStore.loadStatus(
                    account: probe.keychainAccount).value ?? "") {
                    store.settings.connectors[idx].enabled = true
                }
            }
            statusBanner = "✅ Server MCP '\(connector.name)' mengekspos \(tools.count) tool ke agent."
        } catch {
            statusBanner = "⚠️ Gagal tools/list '\(connector.name)': \(error.localizedDescription)"
        }
        // RONDE55_DISCOVERY_FINGERPRINT: hanya pemilik indikator yang
        // mematikannya; discovery lama tidak mematikan yang baru.
        if discoveringID == connector.id { discoveringID = nil }
    }

    private func addCustomMCPServer() {
        guard store.settings.connectors.count < ConnectorLimits.maxConnectors else {
            statusBanner = "CONNECTOR_LIMIT_EXCEEDED: maks \(ConnectorLimits.maxConnectors) konektor."
            return
        }
        let rawName = newMCPName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "MCP Custom" : newMCPName
        let name = ConnectorSecurityPolicy.disambiguatedName(
            rawName, taken: Set(store.settings.connectors.map { $0.name.lowercased() }))
        let url = newMCPURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let tok = newMCPToken.trimmingCharacters(in: .whitespacesAndNewlines)
        // Ronde 23: preset "mcp" hanya satu; server tambahan = custom.
        let presetTaken = store.settings.connectors.contains {
            $0.servicePreset == "mcp"
        }
        let conn = ConnectorProfile(
            name: name,
            kind: .mcp,
            baseURL: url,
            auth: tok.isEmpty ? .none : .bearer,
            enabled: true,
            notes: "Server MCP HTTP",
            servicePreset: presetTaken ? "custom" : "mcp"
        )
        do {
            _ = try ConnectorSecurityPolicy.validateDraftForSave(
                conn, existing: store.settings.connectors, pendingToken: tok)
        } catch {
            statusBanner = "⚠️ \(error.localizedDescription)"
            return
        }
        // RONDE39_KEYCHAIN_BOOL: token terbukti tersimpan sebelum
        // konektor ditambah/form dikosongkan/discovery jalan.
        if !tok.isEmpty,
           !KeychainStore.save(tok, account: conn.keychainAccount) {
            statusBanner = "KEYCHAIN_SAVE_FAILED: token MCP gagal disimpan; konektor tidak ditambahkan, token tetap di form."
            return
        }
        store.settings.connectors.append(conn)
        newMCPName = ""
        newMCPURL = ""
        newMCPToken = ""
        Task { await runMCPDiscovery(connector: conn) }
    }

    private func addPCDaemonMCPServer(pc: PCProfile) {
        guard store.settings.connectors.count < ConnectorLimits.maxConnectors else {
            statusBanner = "CONNECTOR_LIMIT_EXCEEDED: maks \(ConnectorLimits.maxConnectors) konektor."
            return
        }
        let presetTaken = store.settings.connectors.contains {
            $0.servicePreset == "mcp"
        }
        let conn = ConnectorProfile(
            name: ConnectorSecurityPolicy.disambiguatedName(
                "PCHub-\(pc.name)",
                taken: Set(store.settings.connectors.map { $0.name.lowercased() })),
            kind: .mcp,
            baseURL: "\(pc.baseHTTPURL)/mcp",
            auth: .bearer,
            enabled: true,
            notes: "MCP Hub dari PC Ubuntu Daemon",
            servicePreset: presetTaken ? "custom" : "mcp"
        )
        // Ronde 27: token PC kosong/terkunci tidak disimpan sebagai kosong.
        let pcToken = store.pcService.token(for: pc)
        if !pcToken.isEmpty,
           !KeychainStore.save(pcToken, account: conn.keychainAccount) {
            statusBanner = "KEYCHAIN_SAVE_FAILED: token PC daemon gagal disimpan ke Keychain konektor; konektor tidak ditambahkan."
            return
        }
        store.settings.connectors.append(conn)
        Task { await runMCPDiscovery(connector: conn) }
    }
}

struct OneClickConnectorSetupSheet: View {
    let presetKey: String
    var onSaved: (String) -> Void
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    @State private var token = ""
    /// Token hasil load terakhir; draft utuh bila token == loadedToken.
    @State private var loadedToken = ""
    // Ronde 27: token existing terkunci sementara -> field dikunci dan
    // saveAndTest berhenti, tidak menimpa/menghapus token.
    @State private var tokenTemporarilyUnavailable = false
    @State private var extraTarget = ""
    @State private var webhookURL = ""
    @State private var testing = false
    @State private var testStatus: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("Konfigurasi \(presetTitle)") {
                    Text(presetHelp).font(.caption).foregroundStyle(.secondary)
                    if presetKey == "discord" {
                        // ronde31-webhook-securefield: URL webhook = kredensial.
                        SecureField("Opsional: Full Discord Webhook URL", text: $webhookURL)
                            .autocapitalization(.none).autocorrectionDisabled()
                            .font(.caption.monospaced())
                    }
                    SecureField(tokenPlaceholder, text: $token)
                        .autocapitalization(.none).autocorrectionDisabled()
                        .disabled(tokenTemporarilyUnavailable)
                    if tokenTemporarilyUnavailable {
                        Text("Keychain terkunci sementara — token tidak ditampilkan dan tidak akan diubah. Buka lagi setelah perangkat ter-unlock.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if presetKey == "telegram" {
                        TextField("Default Chat ID (opsional, mis. 123456789)", text: $extraTarget)
                            .keyboardType(.numbersAndPunctuation)
                    }
                }
                Section {
                    Button {
                        Task { await saveAndTest(closeAfter: false) }
                    } label: {
                        if testing { ProgressView() }
                        else { Label("Simpan ke Keychain & Tes Koneksi", systemImage: "checkmark.shield") }
                    }
                    .disabled(testing || tokenTemporarilyUnavailable
                              || (token.isEmpty && webhookURL.isEmpty))

                    if let testStatus {
                        Text(testStatus).font(.caption.monospaced())
                    }
                }
            }
            .navigationTitle("Setup \(presetTitle)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Batal") { dismiss() }.disabled(testing)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Selesai") {
                        Task { await saveAndTest(closeAfter: true) }
                    }
                    .fontWeight(.semibold)
                    .disabled(testing || tokenTemporarilyUnavailable
                              || (token.isEmpty && webhookURL.isEmpty))
                }
            }
            .onAppear {
                if let existing = store.settings.connectors.first(where: { $0.servicePreset == presetKey }) {
                    let tokenStatus = KeychainStore.loadStatus(
                        account: existing.keychainAccount)
                    tokenTemporarilyUnavailable = tokenStatus.isTemporarilyUnavailable
                    loadedToken = tokenStatus.value ?? ""
                    token = loadedToken
                    extraTarget = existing.defaultTarget
                }
            }
            // Ronde 28 (C5): reload token sesudah unlock, hanya bila
            // draft belum disentuh user (token == loadedToken).
            .onReceive(NotificationCenter.default.publisher(
                for: UIApplication.protectedDataDidBecomeAvailableNotification)) { _ in
                guard tokenTemporarilyUnavailable, token == loadedToken,
                      let existing = store.settings.connectors.first(
                          where: { $0.servicePreset == presetKey }) else { return }
                let tokenStatus = KeychainStore.loadStatus(
                    account: existing.keychainAccount)
                tokenTemporarilyUnavailable = tokenStatus.isTemporarilyUnavailable
                loadedToken = tokenStatus.value ?? ""
                token = loadedToken
            }
        }
    }

    private var presetTitle: String {
        switch presetKey {
        case "github": return "GitHub PAT"
        case "telegram": return "Telegram Bot"
        case "notion": return "Notion"
        case "discord": return "Discord"
        default: return "Konektor"
        }
    }

    private var tokenPlaceholder: String {
        switch presetKey {
        case "github": return "github_pat_... atau ghp_..."
        case "telegram": return "123456789:AAH... (BotFather Token)"
        case "notion": return "ntn_... atau secret_..."
        case "discord": return "Bot <DISCORD_BOT_TOKEN>"
        default: return "Token"
        }
    }

    private var presetHelp: String {
        switch presetKey {
        case "github": return "Buat Fine-Grained Personal Access Token di GitHub > Settings > Developer settings. Disimpan terenkripsi di Keychain."
        case "telegram": return "Salin token dari @BotFather. Token disimpan aman di Keychain dan otomatis disuntikkan ke path /bot{token}/..."
        case "notion": return "Buat Internal Integration di notion.so/my-integrations lalu share halaman target ke integrasi tersebut."
        case "discord": return "Tempel URL Webhook channel Discord, ATAU isi token bot dengan awalan 'Bot '."
        default: return ""
        }
    }

    private func saveAndTest(closeAfter: Bool) async {
        // ronde31-saveandtest-guard: tap ganda tidak menjalankan dua kali.
        guard !testing else { return }
        // Ronde 27: terkunci = jangan simpan/aktifkan apa pun dari
        // nilai kosong hasil load gagal.
        guard !tokenTemporarilyUnavailable else {
            testStatus = "Keychain terkunci sementara — token tidak diubah."
            return
        }
        // ronde31-webhook-keychain: segmen terakhir URL webhook adalah
        // secret; hanya prefix + {token} yang masuk baseURL plaintext,
        // secret-nya disimpan ke Keychain konektor (builder mengganti
        // {token} saat request). Validasi sebelum mutasi apa pun.
        var webhookPrefix: String?
        var webhookSecret: String?
        let rawWebhook = webhookURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if presetKey == "discord" && !rawWebhook.isEmpty {
            guard let comps = URLComponents(string: rawWebhook),
                  comps.scheme?.lowercased() == "https", let host = comps.host,
                  comps.user == nil, comps.password == nil else {
                testStatus = "URL webhook tidak valid (wajib https tanpa userinfo)."
                return
            }
            let segments = comps.path.split(separator: "/").map(String.init)
            guard segments.count >= 2, let secret = segments.last,
                  secret.count >= 8, secret != "{token}" else {
                testStatus = "URL webhook tidak valid (segmen secret tidak ditemukan)."
                return
            }
            var prefix = "https://\(host)"
            if let port = comps.port { prefix += ":\(port)" }
            prefix += "/" + segments.dropLast().joined(separator: "/") + "/{token}"
            // Query (mis. ?wait=true) dibuang: validateBaseURL menolak
            // query di baseURL, menyimpannya membuat request gagal.
            webhookPrefix = prefix
            webhookSecret = secret.removingPercentEncoding ?? secret
        }
        testing = true
        var conn: ConnectorProfile
        if let idx = store.settings.connectors.firstIndex(where: { $0.servicePreset == presetKey }) {
            conn = store.settings.connectors[idx]
        } else {
            guard store.settings.connectors.count < ConnectorLimits.maxConnectors else {
                testing = false
                testStatus = "CONNECTOR_LIMIT_EXCEEDED: maks \(ConnectorLimits.maxConnectors) konektor."
                return
            }
            conn = ConnectorProfile.presets.first(where: { $0.servicePreset == presetKey })
                ?? ConnectorProfile(name: presetTitle, baseURL: "https://", servicePreset: presetKey)
            store.settings.connectors.append(conn)
        }

        if let webhookPrefix, let webhookSecret {
            conn.kind = .webhook
            conn.baseURL = webhookPrefix
            conn.auth = .none
            guard KeychainStore.save(webhookSecret, account: conn.keychainAccount) else {
                testing = false
                testStatus = "Gagal menyimpan secret webhook ke Keychain; konektor tidak diubah."
                return
            }
            loadedToken = webhookSecret
            token = webhookSecret
        }
        conn.enabled = true
        conn.defaultTarget = extraTarget.trimmingCharacters(in: .whitespacesAndNewlines)

        let cleanTok = token.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleanTok.utf8.count > ConnectorLimits.tokenMaxBytes
            || cleanTok.contains("\r") || cleanTok.contains("\n") {
            testing = false
            testStatus = "CONNECTOR_HEADER_VALUE_INVALID: token terlalu panjang/berisi CR-LF."
            return
        }
        if !cleanTok.isEmpty && webhookSecret == nil {
            let formattedTok = (presetKey == "discord" && !cleanTok.lowercased().hasPrefix("bot ") && conn.kind != .webhook)
                ? "Bot \(cleanTok)" : cleanTok
            // RONDE39_KEYCHAIN_BOOL: jangan klaim tersimpan/dismiss
            // bila save ditolak Keychain.
            guard KeychainStore.save(formattedTok, account: conn.keychainAccount) else {
                testing = false
                testStatus = "KEYCHAIN_SAVE_FAILED: token gagal disimpan ke Keychain; konektor tidak diklaim tersimpan."
                return
            }
            loadedToken = formattedTok
        }
        if let idx = store.settings.connectors.firstIndex(where: { $0.id == conn.id }) {
            store.settings.connectors[idx] = conn
        }

        if closeAfter {
            testing = false
            onSaved("✅ Konektor \(presetTitle) tersimpan di Keychain.")
            dismiss()
            return
        }

        // Tes endpoint baca ringan
        let ctx = ToolContext(outputLimit: 1200, timeoutSeconds: 15, connectors: [conn], blockPrivateHosts: false)
        do {
            let testPath: String
            switch presetKey {
            case "github": testPath = "/user"
            case "telegram": testPath = "/getMe"
            case "notion": testPath = "/users/me"
            case "discord": testPath = conn.kind == .webhook ? "" : "/users/@me"
            default: testPath = "/"
            }
            let out = try await LocalTools.connectorRequest(
                args: ["connector": conn.name, "method": "GET", "path": testPath],
                context: ctx
            )
            testStatus = "✅ Berhasil:\n" + String(out.prefix(320))
        } catch {
            testStatus = "⚠️ Gagal tes: \(error.localizedDescription)"
        }
        testing = false
    }
}

struct GmailPCDaemonSetupSheet: View {
    var onDone: (String) -> Void
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    @State private var email = ""
    @State private var appPassword = ""
    @State private var statusText: String?
    @State private var busy = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Mengapa Gmail via PC Daemon?") {
                    Text("1. Sandbox iOS murni tanpa library berbayar tidak menyediakan klien IMAP TLS penuh.\n2. Google Cloud OAuth personal (Testing Mode) mencabut refresh token setiap 7 hari.\n\nDengan Google App Password (16 huruf di Akun Google > Keamanan > Verifikasi 2 Langkah > Sandi Aplikasi) yang disimpan lokal `0600` di PC Ubuntu Daemon, agent bisa membaca & mengirim email lewat tool `gmail_pc` tanpa pernah kedaluwarsa 7 hari!")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let pc = store.settings.activePC {
                    Section("Konfigurasi di PC '\(pc.name)'") {
                        TextField("Alamat Gmail (kamu@gmail.com)", text: $email)
                            .keyboardType(.emailAddress)
                            .autocapitalization(.none).autocorrectionDisabled()
                        SecureField("Google App Password (16 karakter)", text: $appPassword)
                            .autocapitalization(.none).autocorrectionDisabled()
                        Button {
                            Task { await configureAndTest(pc: pc) }
                        } label: {
                            if busy { ProgressView() }
                            else { Label("Simpan di PC Daemon & Tes Baca Inbox", systemImage: "envelope.open.fill") }
                        }
                        .disabled(busy || email.isEmpty || appPassword.isEmpty)
                    }
                } else {
                    Section {
                        Text("Hubungkan PC Ubuntu terlebih dahulu di tab 'PC Saya'.")
                            .font(.caption).foregroundStyle(.orange)
                    }
                }
                if let statusText {
                    Section("Hasil") {
                        Text(statusText).font(.caption.monospaced())
                    }
                }
            }
            .navigationTitle("Gmail via PC Daemon")
            .navigationBarTitleDisplayMode(.inline)
            .onDisappear { appPassword = "" } // ronde33-clear-secret-state
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Tutup") { dismiss() }
                }
            }
        }
    }

    private func configureAndTest(pc: PCProfile) async {
        // ronde33-clear-secret-state
        defer { appPassword = ""; busy = false }
        busy = true
        do {
            _ = try await store.pcService.gmailProxyRequest(pc: pc, op: "configure", params: [
                "email": email.trimmingCharacters(in: .whitespacesAndNewlines),
                "appPassword": appPassword.replacingOccurrences(of: " ", with: ""),
            ])
            let inbox = try await store.pcService.gmailProxyRequest(pc: pc, op: "recent", params: ["limit": 3])
            statusText = "✅ Terhubung!\n\(inbox)"
            onDone("✅ Konektor Gmail aktif di PC \(pc.name).")
        } catch {
            statusText = "⚠️ Gagal: \(error.localizedDescription)"
        }
    }
}

// MARK: - 4. Jobs & Automation 24/7 via Daemon PC + Notifier Telegram/ntfy (JobsView)

struct JobsView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    var isEmbeddedInTab: Bool = false

    @State private var showCreateJob = false
    @State private var showNotifierSheet = false
    @State private var selectedJobForRuns: PCJobItem?
    @State private var statusBanner: String?
    @State private var loading = false
    // ronde33-confirm-pc-job
    @State private var pendingJobAction: (job: PCJobItem, op: String)?

    private var activePC: PCProfile? { store.settings.activePC }
    private var pcJobs: [PCJobItem] {
        guard let pc = activePC else { return [] }
        return store.pcService.v3JobsByPC[pc.id] ?? []
    }

    var body: some View {
        NavigationStack {
            List {
                if let pc = activePC {
                    if let statusBanner {
                        Section { Text(statusBanner).font(.caption).foregroundStyle(.secondary) }
                    }

                    Section {
                        Button {
                            showNotifierSheet = true
                        } label: {
                            Label("Atur Notifikasi 24/7 (Telegram Bot & ntfy)", systemImage: "bell.badge.fill")
                        }
                        Button {
                            Task { await reloadJobs(pc: pc) }
                        } label: {
                            Label(loading ? "Memuat…" : "Segarkan Daftar Job Daemon", systemImage: "arrow.clockwise")
                        }
                    } header: { Text("Daemon 24/7 di \(pc.name)") }

                    Section("Daftar Job & Cron 24/7 (\(pcJobs.count))") {
                        if pcJobs.isEmpty {
                            Text("Belum ada job terjadwal di PC Daemon. Ketuk + di kanan atas untuk membuat cron bash atau prompt Ollama lokal 24/7.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        ForEach(pcJobs) { job in
                            jobRow(job, pc: pc)
                        }
                    }
                } else {
                    Section {
                        VStack(alignment: .leading, spacing: 10) {
                            Label("Butuh PC Ubuntu untuk Cron 24/7 Sejati", systemImage: "clock.badge.exclamationmark")
                                .font(.headline)
                            Text("Aplikasi iOS sideload tanpa entitlement berbayar dibekukan iOS saat layar terkunci lama. Untuk job yang tetap jalan 24/7 + kirim push ke Telegram/ntfy, pasangkan bays-daemon di PC Ubuntu.")
                                .font(.caption).foregroundStyle(.secondary)
                            Button("Buka Tab PC Saya") {
                                dismiss()
                                store.selectedTab = .pc
                            }
                            .buttonStyle(.borderedProminent)
                        }
                        .padding(.vertical, 4)
                    }
                }

                Section("Automation Lokal iPhone (Saat App Terbuka)") {
                    NavigationLink {
                        AutomationSettingsView()
                    } label: {
                        Label("Kelola Automation Lokal iPhone (\(store.settings.automations.count))", systemImage: "bolt.circle")
                    }
                }
            }
            .navigationTitle("Jobs 24/7")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if !isEmbeddedInTab {
                        Button("Tutup") { dismiss() }
                    }
                }
                if activePC != nil {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button { showCreateJob = true } label: {
                            Image(systemName: "plus.circle.fill")
                        }
                    }
                }
            }
            .task(id: activePC?.id) {
                if let pc = activePC {
                    await reloadJobs(pc: pc)
                }
            }
            .sheet(isPresented: $showCreateJob) {
                if let pc = activePC {
                    PCJobCreateSheet(pc: pc) { msg in statusBanner = msg }
                }
            }
            .sheet(isPresented: $showNotifierSheet) {
                if let pc = activePC {
                    PCNotifierConfigSheet(pc: pc) { msg in statusBanner = msg }
                }
            }
            .sheet(item: $selectedJobForRuns) { job in
                if let pc = activePC {
                    PCJobRunsHistorySheet(pc: pc, job: job)
                }
            }
            // ronde33-confirm-pc-job: command utuh di dialog.
            .confirmationDialog(
                "\(pendingJobAction?.op == "delete" ? "Hapus" : pendingJobAction?.op == "approve" ? "Approve" : "Jalankan") job \(pendingJobAction?.job.name ?? "")?",
                isPresented: Binding(get: { pendingJobAction != nil },
                                     set: { if !$0 { pendingJobAction = nil } }),
                titleVisibility: .visible) {
                Button(pendingJobAction?.op == "delete" ? "Hapus Job" :
                       pendingJobAction?.op == "approve" ? "Approve & Aktifkan" : "Jalankan Sekarang",
                       role: pendingJobAction?.op == "delete" ? .destructive : nil) {
                    if let pending = pendingJobAction, let pc = activePC {
                        pendingJobAction = nil
                        Task { await mutate(pc: pc, op: pending.op, id: pending.job.id) }
                    } else {
                        pendingJobAction = nil
                    }
                }
                Button("Batal", role: .cancel) { pendingJobAction = nil }
            } message: {
                Text("[\(pendingJobAction?.job.kind ?? "")] \(pendingJobAction?.job.schedule ?? "")\n\(pendingJobAction?.job.command ?? "")")
            }
        }
    }

    private func jobRow(_ job: PCJobItem, pc: PCProfile) -> some View {
        let isHighlighted = (store.deepLinkJobID == job.id)
        return VStack(alignment: .leading, spacing: 7) {
            HStack {
                Circle()
                    .fill(!job.enabled ? Color.gray : (job.status == "awaiting_approval" ? Color.orange : Color.green))
                    .frame(width: 9, height: 9)
                Text(job.name).font(.subheadline.weight(.bold))
                if isHighlighted {
                    Text("DEEP-LINK").font(.caption2.bold()).foregroundStyle(.orange)
                }
                Spacer()
                Text("\(job.schedule) · \(job.status)")
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
            }
            // ronde33-confirm-pc-job: command utuh terlihat.
            Text("[\(job.kind)] \(job.command)")
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .textSelection(.enabled)

            if let preview = job.lastOutputPreview, !preview.isEmpty {
                Text("Hasil: \(preview)")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .lineLimit(2)
            }

            HStack(spacing: 10) {
                if job.status == "awaiting_approval" {
                    Button("Approve") {
                        pendingJobAction = (job, "approve")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.green)
                    .controlSize(.small)

                    Button("Reject") {
                        Task { await mutate(pc: pc, op: "reject", id: job.id) }
                    }
                    .buttonStyle(.bordered)
                    .tint(.red)
                    .controlSize(.small)
                } else {
                    Button("Jalankan") {
                        pendingJobAction = (job, "run_now")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }

                Button(job.enabled ? "Jeda" : "Lanjut") {
                    Task { await mutate(pc: pc, op: job.enabled ? "pause" : "resume", id: job.id) }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button("Riwayat") {
                    selectedJobForRuns = job
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Spacer()

                Button(role: .destructive) {
                    pendingJobAction = (job, "delete")
                } label: { Image(systemName: "trash") }
                .buttonStyle(.borderless)
            }
        }
        .padding(.vertical, 4)
    }

    private func reloadJobs(pc: PCProfile) async {
        loading = true
        do {
            _ = try await store.pcService.refreshV3Jobs(for: pc)
        } catch {
            statusBanner = "Info: \(error.localizedDescription)"
        }
        loading = false
    }

    private func mutate(pc: PCProfile, op: String, id: String) async {
        do {
            statusBanner = try await store.pcService.mutateV3Job(pc: pc, op: op, id: id)
        } catch {
            statusBanner = "Error: \(error.localizedDescription)"
        }
    }
}

struct PCJobCreateSheet: View {
    let pc: PCProfile
    var onCreated: (String) -> Void
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    @State private var name = "Cek Kesehatan Server"
    @State private var schedule = "every:60m"
    @State private var kind = "shell"
    @State private var command = "df -h / && free -m"
    @State private var tier = "auto"
    @State private var notifyOnFinish = true
    @State private var saving = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Detail Job 24/7") {
                    TextField("Nama Job", text: $name)
                    TextField("Jadwal (every:30m / daily:07:30 / once)", text: $schedule)
                        .autocapitalization(.none).autocorrectionDisabled()
                        .font(.callout.monospaced())
                    Picker("Jenis Eksekusi", selection: $kind) {
                        Text("Perintah Bash Ubuntu").tag("shell")
                        Text("Prompt AI Lokal (Ollama PC)").tag("ollama_prompt")
                    }
                    Picker("Gate Izin", selection: $tier) {
                        Text("Otomatis 24/7 (Tier 0/1)").tag("auto")
                        Text("Tunggu Persetujuan HP/Telegram (Tier 2)").tag("approval")
                    }
                    Toggle("Kirim notifikasi hasil ke Telegram / ntfy", isOn: $notifyOnFinish)
                }
                Section(kind == "shell" ? "Perintah Bash" : "Prompt untuk Ollama Lokal") {
                    TextEditor(text: $command)
                        .frame(minHeight: 120)
                        .font(.callout.monospaced())
                        .autocapitalization(.none).autocorrectionDisabled()
                }
            }
            .navigationTitle("Buat Job 24/7")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("Batal") { dismiss() } }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(saving ? "Menyimpan…" : "Buat") {
                        Task {
                            saving = true
                            let msg = (try? await store.pcService.mutateV3Job(
                                pc: pc,
                                op: "create",
                                name: name,
                                schedule: schedule,
                                kind: kind,
                                command: command,
                                tier: tier,
                                enabled: true,
                                notifyOnFinish: notifyOnFinish
                            )) ?? "Gagal membuat job."
                            saving = false
                            onCreated(msg)
                            dismiss()
                        }
                    }
                    .fontWeight(.semibold)
                    .disabled(saving || command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}

struct PCJobRunsHistorySheet: View {
    let pc: PCProfile
    let job: PCJobItem
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var runs: [PCJobRunItem] = []
    @State private var loading = true

    var body: some View {
        NavigationStack {
            List {
                if loading {
                    HStack { ProgressView(); Text("Memuat riwayat eksekusi…") }
                } else if runs.isEmpty {
                    Text("Belum ada riwayat eksekusi untuk '\(job.name)'.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                ForEach(runs) { r in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(r.status.uppercased())
                                .font(.caption.weight(.bold))
                                .foregroundStyle(r.exitCode == 0 ? .green : .orange)
                            Text("Exit \(r.exitCode)").font(.caption2.monospaced())
                            Spacer()
                            Text(r.startedAt).font(.caption2).foregroundStyle(.secondary)
                        }
                        if !r.output.isEmpty {
                            Text(r.output)
                                .font(.caption2.monospaced())
                                .textSelection(.enabled)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
            .navigationTitle("Riwayat: \(job.name)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button("Tutup") { dismiss() } }
            }
            .task {
                runs = (try? await store.pcService.fetchV3JobRuns(pc: pc, jobId: job.id)) ?? []
                loading = false
            }
        }
    }
}

struct PCNotifierConfigSheet: View {
    let pc: PCProfile
    var onSaved: (String) -> Void
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    @State private var config = PCNotifierConfig()
    @State private var statusMsg: String?
    @State private var busy = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("Aktifkan Push via Telegram Bot", isOn: $config.telegramEnabled)
                    SecureField("Telegram Bot Token", text: $config.telegramBotToken)
                        .autocapitalization(.none).autocorrectionDisabled()
                    TextField("Telegram Chat ID", text: $config.telegramChatId)
                        .keyboardType(.numbersAndPunctuation)
                } header: { Text("Kanal 1: Telegram Bot (Relay APNs Resmi)") }

                Section {
                    Toggle("Aktifkan Push via ntfy", isOn: $config.ntfyEnabled)
                    TextField("Server ntfy", text: $config.ntfyServerUrl)
                        .autocapitalization(.none).autocorrectionDisabled()
                    TextField("Nama Topik Unik (mis. baysai-bayu-9912)", text: $config.ntfyTopic)
                        .autocapitalization(.none).autocorrectionDisabled()
                    SecureField("Token Auth ntfy (opsional)", text: $config.ntfyToken)
                } header: { Text("Kanal 2: ntfy (Deep-Link baysai://job/<id>)") }

                Section {
                    Button {
                        Task {
                            busy = true
                            _ = try? await store.pcService.saveNotifierConfig(pc: pc, config: config)
                            statusMsg = (try? await store.pcService.testNotifier(pc: pc)) ?? "Gagal mengirim tes."
                            busy = false
                        }
                    } label: {
                        if busy { ProgressView() }
                        else { Label("Simpan & Kirim Notifikasi Tes ke iPhone", systemImage: "paperplane.fill") }
                    }
                    if let statusMsg {
                        Text(statusMsg).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("Notifikasi 24/7 Daemon")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("Batal") { dismiss() } }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Simpan") {
                        Task {
                            let msg = (try? await store.pcService.saveNotifierConfig(pc: pc, config: config)) ?? "Tersimpan."
                            onSaved(msg)
                            dismiss()
                        }
                    }
                    .fontWeight(.semibold)
                }
            }
            .task {
                if let fetched = try? await store.pcService.fetchNotifierConfig(for: pc) {
                    config = fetched
                }
            }
        }
    }
}

// MARK: - 5. Sinkronisasi, Offline Outbox, & Full App Backup (SyncBackupView)

struct SyncBackupView: View {
    @Environment(AppStore.self) private var store
    @State private var passphrase = ""
    @State private var encryptBackup = false
    @State private var includeKeychainSecrets = false
    @State private var exportFile: ExportFile?
    @State private var showImporter = false
    @State private var statusMsg: String?
    @State private var busyPC = false
    // Ronde31: bundle hasil parse ditahan, belum diterapkan.
    @State private var pendingBundle: FullAppBackupBundle?
    @State private var pendingFromPC = false
    @State private var showRestoreConfirm = false
    // ronde33-clear-secret-state: konfirmasi ekspor tanpa enkripsi.
    @State private var showUnencryptedExportConfirm = false
    @State private var showUnencryptedPCBackupConfirm = false

    // ronde33-restore-blocked-while-generating
    private var restoreBlocked: Bool {
        // RONDE39_RESTORE_BLOCKED_FENCE: wipe/import/restore tidak
        // boleh jalan di tengah fence/jurnal (delete-nya di-drop).
        store.isGenerating || store.hasPendingToolApprovals125
            || PersistenceStore.isRestoreFenced
            || PersistenceStore.bundleJournalPending
            || !store.historyLoaded // RONDE50_HISTORY_GATE
    }

    var body: some View {
        @Bindable var store = store
        List {
            Section("Status Jaringan & Sync") {
                HStack {
                    Circle()
                        .fill(store.syncService.isOnline ? Color.green : Color.orange)
                        .frame(width: 10, height: 10)
                    Text(store.syncService.isOnline ? "Online (\(store.syncService.connectionLabel))" : "Mode Offline Aktif")
                        .font(.subheadline.weight(.semibold))
                }
                if let lastSync = store.settings.lastPCSyncAt {
                    LabeledContent("Backup/Sync PC Terakhir", value: lastSync.formatted(date: .abbreviated, time: .shortened))
                        .font(.caption)
                }
                if let statusMsg {
                    Text(statusMsg).font(.caption).foregroundStyle(.secondary)
                }
            }

            Section("Outbox Antrean Offline (\(store.syncService.outbox.count))") {
                if store.syncService.outbox.isEmpty {
                    Text("Antrean kosong. Saat tidak ada sinyal, pesan chat otomatis ditampung di sini dan dikirim begitu online.")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Button {
                        Task { await store.flushOfflineOutbox() }
                    } label: {
                        Label("Kirim Antrean Sekarang", systemImage: "paperplane.fill")
                    }
                    .disabled(!store.syncService.isOnline || store.isGenerating)

                    ForEach(store.syncService.outbox) { item in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(item.text).font(.callout).lineLimit(2)
                            Text("\(item.privacyLevel) · \(item.createdAt.formatted(date: .omitted, time: .shortened))")
                                .font(.caption2).foregroundStyle(.secondary)
                        }
                        .swipeActions {
                            Button(role: .destructive) {
                                store.syncService.removeOutboxItem(id: item.id)
                            } label: { Text("Hapus") }
                        }
                    }
                }
            }

            Section {
                Toggle("Enkripsi Vault AES-256-GCM (PBKDF2-HMAC-SHA256)", isOn: $encryptBackup)
                if encryptBackup {
                    Toggle("Sertakan Vault API Key & Token Keychain", isOn: $includeKeychainSecrets)
                }
                if encryptBackup || !passphrase.isEmpty {
                    SecureField("Passphrase enkripsi / dekripsi", text: $passphrase)
                }

                Button {
                    // ronde33-clear-secret-state
                    if encryptBackup { exportWholeApp() }
                    else { showUnencryptedExportConfirm = true }
                } label: {
                    Label("Ekspor Seluruh Data App (Vault Backup)", systemImage: "square.and.arrow.up")
                }

                Button {
                    showImporter = true
                } label: {
                    Label("Impor Seluruh Data App (File Backup)", systemImage: "square.and.arrow.down")
                }
                .disabled(restoreBlocked)
                if restoreBlocked {
                    Text("Impor / restore nonaktif saat agent sedang bekerja / ada persetujuan tool menunggu.")
                        .font(.caption).foregroundStyle(.orange)
                }
            } header: { Text("Ekspor / Impor Lengkap (Settings + Chat + Memori + Skill + Tema)") }
            footer: { Text("Saat enkripsi AES-256-GCM aktif, kamu bisa menyertakan API key & token Keychain secara terenkripsi agar tetap pulih sempurna meski ganti Apple ID / Team ID di AltStore.") }

            Section {
                if let remaining = store.daysUntilSideloadExpiry {
                    LabeledContent("Estimasi Sisa Sertifikat 7 Hari", value: remaining <= 0 ? "Perlu Refresh Hari Ini" : "\(remaining) hari")
                        .foregroundStyle(remaining <= 2 ? .orange : .primary)
                }
                if let lastRef = store.settings.sideloadLastRefreshedAt {
                    LabeledContent("Refresh Terakhir Dicatat", value: lastRef.formatted(date: .abbreviated, time: .shortened))
                        .font(.caption)
                }
                Toggle("Pengingat Notifikasi H-2 Sebelum Habis", isOn: $store.settings.advanced.sideloadReminder)
                    .onChange(of: store.settings.advanced.sideloadReminder) { _, _ in
                        Task { await store.syncSideloadReminder(forceReschedule: true) }
                    }
                Button {
                    store.markSideloadRefreshedToday()
                } label: {
                    Label("Tandai Sudah Refresh di AltStore / SideStore Hari Ini", systemImage: "checkmark.seal")
                }
            } header: { Text("Sideload AltStore / SideStore (7 Hari)") }

            Section("Backup & Restore ke PC Ubuntu via Daemon") {
                if let pc = store.settings.activePC {
                    Button {
                        // ronde33-clear-secret-state
                        if encryptBackup { Task { await backupToPC(pc: pc) } }
                        else { showUnencryptedPCBackupConfirm = true }
                    } label: {
                        if busyPC { ProgressView() }
                        else { Label("Backup Sekarang ke PC (\(pc.name))", systemImage: "externaldrive.fill.badge.icloud") }
                    }
                    .disabled(busyPC)

                    Button {
                        Task { await restoreFromPC(pc: pc) }
                    } label: {
                        Label("Pulihkan Cadangan Terakhir dari PC (\(pc.name))", systemImage: "arrow.down.doc.fill")
                    }
                    .disabled(busyPC || restoreBlocked)
                } else {
                    Text("Hubungkan PC di tab 'PC Saya' untuk backup 1-klik ke server rumahmu lewat Tailscale.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("Sinkronisasi & Offline")
        .sheet(item: $exportFile) { f in ShareSheet(items: [f.url]) }
        .onDisappear { passphrase = "" } // ronde33-clear-secret-state
        .confirmationDialog("Ekspor backup TANPA enkripsi?",
                            isPresented: $showUnencryptedExportConfirm,
                            titleVisibility: .visible) {
            Button("Ekspor Tanpa Enkripsi", role: .destructive) { exportWholeApp() }
            Button("Batal", role: .cancel) {}
        } message: {
            Text("File backup tidak terenkripsi: siapa pun yang memegang file bisa membaca chat, memori, dan pengaturan di dalamnya. Aktifkan enkripsi Vault bila file akan dibagikan/disimpan di luar perangkat.")
        }
        .confirmationDialog("Backup ke PC TANPA enkripsi?",
                            isPresented: $showUnencryptedPCBackupConfirm,
                            titleVisibility: .visible) {
            Button("Backup Tanpa Enkripsi", role: .destructive) {
                if let pc = store.settings.activePC {
                    Task { await backupToPC(pc: pc) }
                }
            }
            Button("Batal", role: .cancel) {}
        } message: {
            Text("Payload backup dikirim dan disimpan di PC tanpa enkripsi Vault; siapa pun dengan akses file di PC bisa membacanya.")
        }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.json, .data]) { res in
            // ronde33-restore-blocked-while-generating
            guard !restoreBlocked else {
                statusMsg = "⚠️ Impor dibatalkan: agent sedang bekerja / ada persetujuan tool menunggu."
                return
            }
            guard case .success(let url) = res else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            guard let raw = try? CappedFile.data(at: url, maxBytes: CappedFile.importBundleMaxBytes) else {
                statusMsg = "⚠️ File cadangan tidak dapat dibaca / terlalu besar."
                return
            }
            importWholeAppData(raw, fromPC: false)
        }
        .confirmationDialog("Pulihkan cadangan ini?", isPresented: $showRestoreConfirm, titleVisibility: .visible) {
            Button("Pulihkan & Timpa Data Saat Ini", role: .destructive) { applyPendingBundle() }
                .disabled(restoreBlocked)
            Button("Batal", role: .cancel) { pendingBundle = nil }
        } message: {
            Text("Cadangan berisi \(pendingBundle?.chats.count ?? 0) chat, \(pendingBundle?.memories.count ?? 0) memori, \(pendingBundle?.settings.skills.count ?? 0) skill, \(pendingBundle?.settings.personas.count ?? 0) persona\(pendingBundle?.keychainVault == nil ? "" : ", termasuk vault Keychain terenkripsi"). Data saat ini (\(store.chats.count) chat) akan ditimpa.")
        }
        .accessibilityIdentifier("ronde31-pending-restore")
    }

    private func buildExportPayload() throws -> Data {
        // Ronde 28 (C1): makeFullBackupBundle throw bila secret Keychain
        // terkunci (BACKUP_KEYCHAIN_LOCKED) — error diteruskan apa
        // adanya ke statusMsg pemanggil, backup parsial tidak pernah
        // diklaim "lengkap". Passphrase dicek sebelum secret dikumpulkan.
        if encryptBackup, passphrase.isEmpty {
            throw NSError(domain: "backup", code: 2, userInfo: [NSLocalizedDescriptionKey: "Isi passphrase untuk enkripsi AES-GCM."])
        }
        let withVault = encryptBackup && includeKeychainSecrets
        let bundle = try store.makeFullBackupBundle(includeKeychainSecrets: withVault)
        guard let plain = PersistenceStore.exportFullBundle(bundle) else {
            throw NSError(domain: "backup", code: 1, userInfo: [NSLocalizedDescriptionKey: "Gagal merakit JSON backup."])
        }
        if encryptBackup {
            return try NetworkSyncService.encryptAESGCM(plainData: plain, passphrase: passphrase)
        }
        return plain
    }

    private func exportWholeApp() {
        // ronde33-clear-secret-state
        defer { passphrase = "" }
        do {
            let data = try buildExportPayload()
            let ext = encryptBackup ? "baysbackup.json" : "json"
            // ronde31-export-checked-vault
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("bays-ai-v3-vault-\(UUID().uuidString).\(ext)")
            try data.write(to: url, options: .atomic)
            exportFile = ExportFile(url: url)
            statusMsg = "✅ File cadangan lengkap siap dibagikan (\(data.count / 1024) KB)."
        } catch {
            statusMsg = "⚠️ \(error.localizedDescription)"
        }
    }

    /// Parse/dekripsi saja; penerapan menunggu konfirmasi user.
    private func importWholeAppData(_ raw: Data, fromPC: Bool) {
        // ronde33-clear-secret-state + ronde33-restore-blocked-while-generating
        defer { passphrase = "" }
        guard !restoreBlocked else {
            statusMsg = "⚠️ Restore dibatalkan: agent sedang bekerja / ada persetujuan tool menunggu."
            return
        }
        do {
            let decrypted = try NetworkSyncService.decryptAESGCMIfNeeded(rawData: raw, passphrase: passphrase)
            guard let bundle = PersistenceStore.importFullBundle(data: decrypted) else {
                statusMsg = "⚠️ Format file cadangan tidak valid."
                return
            }
            pendingBundle = bundle
            pendingFromPC = fromPC
            showRestoreConfirm = true
        } catch {
            statusMsg = "⚠️ Gagal impor: \(error.localizedDescription)"
        }
    }

    private func applyPendingBundle() {
        // ronde33-restore-blocked-while-generating
        guard !restoreBlocked else {
            statusMsg = "⚠️ Restore dibatalkan: agent sedang bekerja / ada persetujuan tool menunggu."
            return
        }
        guard let bundle = pendingBundle else { return }
        let fromPC = pendingFromPC
        pendingBundle = nil
        pendingFromPC = false
        // RONDE37_BUNDLE_RESTORE_ROLLBACK: apply memverifikasi tiap
        // tulisan + rollback snapshot sendiri; pre-save chat di sini
        // dihapus (dulu mengotori disk pra-commit: union chat baru+lama
        // tertinggal bila guard/apply gagal). -1 = gagal, bukan sukses.
        let restoredSecrets = store.applyFullBackupBundle(bundle)
        guard restoredSecrets >= 0 else {
            statusMsg = "⚠️ Restore gagal dan dibatalkan; data lama dipulihkan sejauh mungkin. Detail di banner error."
            return
        }
        if fromPC { store.settings.lastPCSyncAt = Date() }
        let vaultNote = restoredSecrets > 0 ? ", \(restoredSecrets) kunci Keychain" : ""
        statusMsg = "✅ Pulih sempurna: \(bundle.chats.count) chat, \(bundle.memories.count) memori, \(bundle.settings.skills.count) skill\(vaultNote)."
    }

    private func backupToPC(pc: PCProfile) async {
        // ronde33-clear-secret-state
        defer { passphrase = "" }
        busyPC = true
        do {
            let payload = try buildExportPayload()
            let msg = try await store.pcService.pushAppBackup(pc: pc, payloadData: payload, encrypted: encryptBackup)
            store.settings.lastPCSyncAt = Date()
            statusMsg = "✅ \(msg)"
        } catch {
            statusMsg = "⚠️ Gagal backup ke PC: \(error.localizedDescription)"
        }
        busyPC = false
    }

    private func restoreFromPC(pc: PCProfile) async {
        // ronde33-restore-blocked-while-generating
        guard !restoreBlocked else {
            statusMsg = "⚠️ Restore dibatalkan: agent sedang bekerja / ada persetujuan tool menunggu."
            return
        }
        busyPC = true
        do {
            let raw = try await store.pcService.pullLatestAppBackup(pc: pc)
            importWholeAppData(raw, fromPC: true)
        } catch {
            statusMsg = "⚠️ Gagal restore dari PC: \(error.localizedDescription)"
        }
        busyPC = false
    }
}

// MARK: - 6. Marketplace Skill & Tool Lokal Terverifikasi SHA-256 (MarketplaceView)

struct MarketplaceView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    @State private var remotePackages: [MarketplacePackage] = []
    @State private var pendingInstallPackage: MarketplacePackage?
    @State private var showPublishSheet = false
    @State private var showFileImporter = false
    @State private var loadingURL = false
    @State private var statusBanner: String?

    var body: some View {
        @Bindable var store = store
        NavigationStack {
            List {
                if let statusBanner {
                    Section { Text(statusBanner).font(.caption).foregroundStyle(.secondary) }
                }

                Section("Katalog Bawaan Siap Pasang (Terverifikasi SHA-256)") {
                    ForEach(MarketplacePackage.builtInCatalog) { pkg in
                        packageRow(pkg)
                    }
                }

                Section("Impor Katalog / Paket dari URL JSON Custom") {
                    TextField("https://raw.githubusercontent.com/.../index.json", text: $store.settings.customMarketplaceURL)
                        .autocapitalization(.none).autocorrectionDisabled()
                        .font(.caption.monospaced())
                    HStack {
                        Button {
                            Task { await fetchCustomURL() }
                        } label: {
                            if loadingURL { ProgressView() }
                            else { Label("Muat dari URL", systemImage: "icloud.and.arrow.down") }
                        }
                        .disabled(loadingURL || store.settings.customMarketplaceURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                        Spacer()

                        Button {
                            showFileImporter = true
                        } label: {
                            Label("Impor File JSON", systemImage: "doc.badge.plus")
                        }
                    }
                    .font(.caption.weight(.semibold))

                    ForEach(remotePackages) { pkg in
                        packageRow(pkg)
                    }
                }

                Section("Terbitkan Skill / Tool Milikmu") {
                    Button {
                        showPublishSheet = true
                    } label: {
                        Label("Terbitkan Paket JSON + Checksum SHA-256", systemImage: "paperplane.circle.fill")
                    }
                }
            }
            .navigationTitle("Marketplace Lokal")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Selesai") { dismiss() }.fontWeight(.semibold)
                }
            }
            .sheet(item: $pendingInstallPackage) { pkg in
                MarketplaceManifestConfirmSheet(pkg: pkg) { msg in
                    statusBanner = msg
                }
            }
            .sheet(isPresented: $showPublishSheet) {
                MarketplacePublishSheet()
            }
            .fileImporter(isPresented: $showFileImporter, allowedContentTypes: [.json]) { res in
                guard case .success(let url) = res else { return }
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                if let data = try? CappedFile.data(at: url, maxBytes: CappedFile.importSmallMaxBytes) {
                    parseIncomingCatalogData(data)
                }
            }
        }
    }

    private func packageRow(_ pkg: MarketplacePackage) -> some View {
        let isInstalled = (pkg.jsTool != nil && store.settings.customJSTools.contains(where: { $0.sanitizedName == pkg.jsTool?.sanitizedName }))
            || (pkg.skill != nil && store.settings.skills.contains(where: { $0.name == pkg.skill?.name }))

        return HStack(alignment: .top, spacing: 12) {
            Text(pkg.emoji).font(.title2)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(pkg.name).font(.subheadline.weight(.bold))
                    Text("v\(pkg.version)").font(.caption2).foregroundStyle(.secondary)
                }
                Text(pkg.summary).font(.caption).foregroundStyle(.secondary)
                Text("Oleh \(pkg.author) · SHA-256: \(pkg.sha256.isEmpty ? "tanpa checksum" : String(pkg.sha256.prefix(12)) + "…")")
                    .font(.caption2.monospaced())
                    .foregroundStyle(.tertiary)
            }
            Spacer()
            Button(isInstalled ? "Pasang Ulang" : "Pasang") {
                pendingInstallPackage = pkg
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        }
        .padding(.vertical, 4)
    }

    private func fetchCustomURL() async {
        let raw = store.settings.customMarketplaceURL.trimmingCharacters(in: .whitespacesAndNewlines)
        // RONDE59_MARKETPLACE_URL_GATE: dulu URL apa pun (http/LAN/
        // loopback/rebinding, redirect tak terbatas) diterima.
        // Kini https publik saja, tanpa kredensial di URL.
        guard let url = URL(string: raw),
              url.scheme?.lowercased() == "https",
              let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil else {
            statusBanner = "URL tidak valid: wajib https publik tanpa kredensial."
            return
        }
        loadingURL = true
        do {
            var req = URLRequest(url: url)
            req.timeoutInterval = 20
            let (data, status) = try await LocalTools.fetchLimited(
                req: req, maxKB: 1024, blockPrivateRedirects: true,
                maxRedirectHops: 3, hostPolicy: .publicOnly)
            guard (200...299).contains(status) else {
                statusBanner = "Gagal memuat URL: HTTP \(status)."
                loadingURL = false
                return
            }
            parseIncomingCatalogData(data)
        } catch {
            statusBanner = "Gagal memuat URL: \(error.localizedDescription)"
        }
        loadingURL = false
    }

    private func parseIncomingCatalogData(_ data: Data) {
        if let list = try? CappedJSON.decode([MarketplacePackage].self, from: data) {
            // RONDE59_MARKETPLACE_URL_GATE: cap jumlah paket katalog
            // (1 MB JSON bisa berisi puluhan ribu entri -> UI berat).
            remotePackages = Array(list.prefix(200))
            statusBanner = list.count > 200
                ? "✅ Ditemukan \(list.count) paket, ditampilkan 200 pertama."
                : "✅ Ditemukan \(list.count) paket dari katalog."
        } else if let single = try? CappedJSON.decode(MarketplacePackage.self, from: data) {
            pendingInstallPackage = single
        } else {
            statusBanner = "⚠️ JSON bukan format MarketplacePackage yang valid."
        }
    }
}

struct MarketplaceManifestConfirmSheet: View {
    let pkg: MarketplacePackage
    var onInstalled: (String) -> Void
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    // ronde33-marketplace-unsigned-ack
    @State private var acknowledgedRisk = false

    private var conflictingNames: [String] {
        var names: [String] = []
        if let skill = pkg.skill,
           store.settings.skills.contains(where: { $0.name == skill.name }) {
            names.append("skill '\(skill.name)'")
        }
        if let tool = pkg.jsTool,
           store.settings.customJSTools.contains(where: { $0.sanitizedName == tool.sanitizedName }) {
            names.append("tool '\(tool.sanitizedName)'")
        }
        return names
    }

    private var needsAcknowledgement: Bool {
        pkg.sha256.isEmpty || !conflictingNames.isEmpty
    }

    var body: some View {
        let check = pkg.verifyIntegrity()
        NavigationStack {
            List {
                Section("Paket") {
                    HStack(spacing: 12) {
                        Text(pkg.emoji).font(.largeTitle)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(pkg.name).font(.headline)
                            Text("v\(pkg.version) · \(pkg.author)").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Text(pkg.summary).font(.callout)
                }

                Section("Verifikasi Integritas SHA-256") {
                    if check.ok {
                        Label(pkg.sha256.isEmpty ? "Tanpa Checksum (Lanjutkan dengan Hati-hati)" : "SHA-256 Cocok & Terverifikasi",
                              systemImage: pkg.sha256.isEmpty ? "exclamationmark.shield" : "checkmark.shield.fill")
                            .foregroundStyle(pkg.sha256.isEmpty ? .orange : .green)
                            .font(.subheadline.weight(.semibold))
                    } else {
                        Label("DITOLAK: SHA-256 MISMATCH (File Telah Dimodifikasi!)", systemImage: "xmark.octagon.fill")
                            .foregroundStyle(.red)
                            .font(.subheadline.weight(.bold))
                    }
                    Text("Aktual: \(check.actual)").font(.caption2.monospaced())
                    if !pkg.sha256.isEmpty {
                        Text("Manifest: \(check.expected)").font(.caption2.monospaced())
                    }
                }

                Section("Izin yang Diminta (Permission Manifest)") {
                    // RONDE54_MARKETPLACE_INSTALL_SANITIZE: izin ditampilkan
                    // dari hasil hitung ulang kode, bukan manifest kiriman
                    // paket yang bisa mengaku tanpa izin.
                    ForEach(MarketplacePackage.displayPermissions62(
                        for: pkg).summaryLines,
                        id: \.self) { line in
                        Text(line).font(.callout)
                    }
                    if let tool = pkg.jsTool {
                        DisclosureGroup("Tinjau Kode JS (\(tool.sanitizedName))") {
                            Text(tool.code).font(.caption2.monospaced())
                        }
                    }
                    if let skill = pkg.skill {
                        DisclosureGroup("Tinjau Instruksi Skill (\(skill.name))") {
                            Text(skill.instruction).font(.caption2)
                        }
                    }
                }

                if needsAcknowledgement {
                    // ronde33-marketplace-unsigned-ack
                    Section("Pengakuan Risiko") {
                        if pkg.sha256.isEmpty {
                            Label("Paket ini TANPA checksum SHA-256: integritasnya tidak terverifikasi.",
                                  systemImage: "exclamationmark.shield")
                                .foregroundStyle(.orange)
                                .font(.subheadline.weight(.semibold))
                        }
                        if !conflictingNames.isEmpty {
                            Label("Pemasangan akan MENIMPA \(conflictingNames.joined(separator: " dan ")) yang sudah ada.",
                                  systemImage: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                                .font(.subheadline.weight(.semibold))
                        }
                        Toggle("Saya paham risiko di atas dan tetap memasang paket ini",
                               isOn: $acknowledgedRisk)
                    }
                }

                Section {
                    Button {
                        installNow()
                    } label: {
                        Label("Setujui Izin & Pasang Sekarang", systemImage: "arrow.down.circle.fill")
                            .fontWeight(.bold)
                            .frame(maxWidth: .infinity)
                    }
                    .disabled(!check.ok || (needsAcknowledgement && !acknowledgedRisk))
                }
            }
            .navigationTitle("Tinjau Izin Paket")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button("Batal") { dismiss() } }
            }
        }
    }

    private func installNow() {
        let check = pkg.verifyIntegrity()
        // ronde33-marketplace-unsigned-ack
        guard check.ok, !needsAcknowledgement || acknowledgedRisk else { return }
        // RONDE54_MARKETPLACE_INSTALL_SANITIZE: kandidat disanitasi
        // seperti boot (cap, rename tabrakan native/mcp_ + nonaktif,
        // cap kode) SEBELUM diterapkan; item terpotong cap = gagal
        // terang, bukan terpasang mentah lalu hilang saat restart.
        var candidate = store.settings
        if var skill = pkg.skill {
            // RONDE62_GRANTED_PERMISSIONS: skill marketplace selalu
            // terbatas allowedTools-nya; user bisa mengubah manual.
            skill.restrictTools = true
            candidate.skills.removeAll { $0.name == skill.name }
            candidate.skills.append(skill)
        }
        if var js = pkg.jsTool {
            // RONDE62_GRANTED_PERMISSIONS: izin yang disetujui user di
            // sheet disimpan dan ditegakkan runtime; grant kiriman
            // paket tidak dipercaya.
            js.grantedPermissions = MarketplacePackage.grantedPermissions62(for: pkg)
            candidate.customJSTools.removeAll { $0.sanitizedName == js.sanitizedName }
            candidate.customJSTools.append(js)
        }
        candidate.skills = PersonaAndCatalogPolicy
            .sanitizedSkills(candidate.skills).skills
        candidate.customJSTools = PersonaAndCatalogPolicy
            .sanitizedCustomJSTools(candidate.customJSTools,
                                    externalRestore: false)
        if let skill = pkg.skill,
           !candidate.skills.contains(where: { $0.id == skill.id }) {
            onInstalled("❌ Paket '\(pkg.name)' ditolak: skill melebihi batas \(PersonaAndCatalogPolicy.maxSkills) skill.")
            dismiss()
            return
        }
        if let js = pkg.jsTool,
           !candidate.customJSTools.contains(where: { $0.id == js.id }) {
            onInstalled("❌ Paket '\(pkg.name)' ditolak: JS tool melebihi batas \(PersonaAndCatalogPolicy.maxCustomJSTools) tool.")
            dismiss()
            return
        }
        store.settings = candidate
        store.haptic()
        onInstalled("✅ Paket '\(pkg.name)' berhasil dipasang!")
        dismiss()
    }
}

struct MarketplacePublishSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    @State private var author = "Bayu"
    @State private var version = "1.0.0"
    @State private var selectedSkillID: UUID?
    @State private var selectedToolID: UUID?
    @State private var exportFile: ExportFile?
    @State private var publishError: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("Metadata Penerbit") {
                    TextField("Nama Pembuat", text: $author)
                    TextField("Versi", text: $version)
                }
                Section("Pilih Komponen yang Diterbitkan") {
                    Picker("Skill (Opsional)", selection: $selectedSkillID) {
                        Text("— Tanpa Skill —").tag(UUID?.none)
                        ForEach(store.settings.skills) { s in
                            Text("\(s.emoji) \(s.name)").tag(UUID?.some(s.id))
                        }
                    }
                    Picker("Custom JS Tool (Opsional)", selection: $selectedToolID) {
                        Text("— Tanpa JS Tool —").tag(UUID?.none)
                        ForEach(store.settings.customJSTools) { t in
                            Text(t.label).tag(UUID?.some(t.id))
                        }
                    }
                }
                Section {
                    Button {
                        publishJSON()
                    } label: {
                        Label("Buat & Bagikan JSON Paket (SHA-256 Otomatis)", systemImage: "square.and.arrow.up")
                    }
                    .disabled(selectedSkillID == nil && selectedToolID == nil)
                    if let publishError {
                        Text(publishError).font(.caption).foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("Terbitkan Paket")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button("Tutup") { dismiss() } }
            }
            .sheet(item: $exportFile) { f in ShareSheet(items: [f.url]) }
        }
    }

    private func publishJSON() {
        let skill = store.settings.skills.first { $0.id == selectedSkillID }
        let tool = store.settings.customJSTools.first { $0.id == selectedToolID }
        let title = skill?.name ?? tool?.label ?? "Paket Custom"
        let emoji = skill?.emoji ?? "📦"
        let summary = skill?.summary ?? tool?.description ?? "Paket bays.Ai siap pakai."
        let perms = MarketplacePackage.detectPermissions(skill: skill, jsTool: tool)
        let slug = title.lowercased().replacingOccurrences(of: "[^a-z0-9]+", with: "-", options: .regularExpression)

        let pkg = MarketplacePackage(
            id: "user.\(slug)",
            name: title,
            emoji: emoji,
            author: author,
            version: version,
            summary: summary,
            skill: skill,
            jsTool: tool,
            permissions: perms
        )
        // ronde31-export-checked-package
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            let data = try enc.encode(pkg)
            let safeSlug = slug.isEmpty ? "paket" : slug
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("\(safeSlug)-package-\(UUID().uuidString).json")
            try data.write(to: url, options: .atomic)
            exportFile = ExportFile(url: url)
            publishError = nil
        } catch {
            exportFile = nil
            publishError = "Gagal membuat paket: \(error.localizedDescription)"
        }
    }
}

// MARK: - 7. Self-Improvement & Evaluasi + Pengaturan Tim Agent (EvaluationView & TeamAgentSettingsView)

struct EvaluationView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    private var ev: EvaluationService { store.evalService }

    var body: some View {
        NavigationStack {
            List {
                Section("Ringkasan Keandalan") {
                    HStack {
                        VStack(alignment: .leading) {
                            Text("Sukses Tool").font(.caption).foregroundStyle(.secondary)
                            Text("\(ev.toolSuccessRatePercent)%").font(.title2.bold()).foregroundStyle(.green)
                        }
                        Spacer()
                        VStack(alignment: .leading) {
                            Text("Kepuasan Jawaban").font(.caption).foregroundStyle(.secondary)
                            Text("\(ev.replySuccessRatePercent)%").font(.title2.bold()).foregroundStyle(store.accentColor)
                        }
                        Spacer()
                        VStack(alignment: .leading) {
                            Text("Total Log").font(.caption).foregroundStyle(.secondary)
                            Text("\(ev.logs.count)").font(.title2.bold())
                        }
                    }
                    .padding(.vertical, 4)

                    Button {
                        Task { await store.requestAgentSelfReview() }
                    } label: {
                        if ev.isReviewing {
                            HStack { ProgressView(); Text("Agent sedang meninjau log…") }
                        } else {
                            Label("Minta Agent Meninjau & Usulkan Perbaikan", systemImage: "sparkles")
                                .fontWeight(.semibold)
                        }
                    }
                    .disabled(ev.isReviewing)

                    if let note = ev.reviewStatus {
                        Text(note).font(.caption).foregroundStyle(.secondary)
                    }
                }

                Section {
                    if ev.proposals.isEmpty {
                        Text("Belum ada usulan perubahan. Tekan tombol di atas untuk menganalisis pola error tool/rating jawaban. Tidak ada prompt yang diubah otomatis tanpa persetujuanmu.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    ForEach(ev.proposals) { prop in
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text("[\(prop.targetKind.uppercased())] \(prop.targetName)")
                                    .font(.subheadline.weight(.bold))
                                Spacer()
                                Text(prop.status.uppercased())
                                    .font(.caption2.weight(.bold))
                                    .foregroundStyle(prop.status == "applied" ? .green : (prop.status == "pending" ? .orange : .secondary))
                            }
                            Text(prop.reason).font(.caption)

                            DisclosureGroup("Lihat Perbandingan (Sebelum vs Usulan)") {
                                VStack(alignment: .leading, spacing: 6) {
                                    Text("SEBELUMNYA:").font(.caption2.bold()).foregroundStyle(.secondary)
                                    Text(prop.previousSnapshot).font(.caption2.monospaced())
                                    Divider()
                                    Text("USULAN BARU:").font(.caption2.bold()).foregroundStyle(.green)
                                    Text(prop.proposedText).font(.caption2.monospaced())
                                }
                                .padding(.vertical, 4)
                            }
                            .font(.caption)

                            HStack(spacing: 10) {
                                if prop.status == "pending" {
                                    Button("Setujui & Terapkan") {
                                        var copy = store.settings
                                        if ev.applyProposal(id: prop.id, settings: &copy) {
                                            store.settings = copy
                                        }
                                        store.haptic()
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .tint(.green)
                                    .controlSize(.small)

                                    Button("Tolak") {
                                        ev.rejectProposal(id: prop.id)
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                } else if prop.status == "applied" {
                                    Button("Rollback 1-Tap") {
                                        var copy = store.settings
                                        if ev.rollbackProposal(id: prop.id, settings: &copy) {
                                            store.settings = copy
                                        }
                                        store.haptic()
                                    }
                                    .buttonStyle(.bordered)
                                    .tint(.orange)
                                    .controlSize(.small)
                                }
                            }
                        }
                        .padding(.vertical, 4)
                    }
                } header: { Text("Usulan Perbaikan Skill / System Prompt (Wajib Setuju Manual)") }

                Section("Log Evaluasi Tool & Jawaban (\(ev.logs.count))") {
                    if !ev.logs.isEmpty {
                        Button("Bersihkan Log Evaluasi", role: .destructive) {
                            ev.clearLogs()
                        }
                        .font(.caption)
                    }
                    ForEach(ev.logs.prefix(50)) { item in
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                Image(systemName: item.succeeded ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                    .foregroundStyle(item.succeeded ? .green : .orange)
                                    .font(.caption)
                                Text("[\(item.kind)] \(item.name)")
                                    .font(.caption.weight(.semibold))
                                if let r = item.rating, r != 0 {
                                    Text(r > 0 ? "👍" : "👎").font(.caption)
                                }
                                Spacer()
                                Text("\(item.durationMs) ms")
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.secondary)
                            }
                            if !item.detail.isEmpty {
                                Text(item.detail)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                            }
                        }
                    }
                }
            }
            .navigationTitle("Evaluasi & Self-Improve")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Selesai") { dismiss() }.fontWeight(.semibold)
                }
            }
        }
    }
}

struct TeamAgentSettingsView: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        @Bindable var store = store
        Form {
            Section {
                Toggle("Aktifkan Mode Tim Agent di Chat Saat Ini", isOn: Binding(
                    get: { store.currentChatTeamMode },
                    set: { _ in store.toggleCurrentChatTeamMode() }
                ))
                Stepper("Batas langkah tool per sub-agent: \(store.settings.teamConfig.maxStepsPerAgent)",
                        value: $store.settings.teamConfig.maxStepsPerAgent, in: 1...6)
                NumberInputRow(label: "Batas token per sub-agent", unit: "token",
                               value: $store.settings.teamConfig.maxTokensPerAgent, range: 256...16384)
            } header: { Text("Orkestrasi Multi-Agent Ringan (Maks 3 Paralel)") }
            footer: { Text("Saat aktif, Koordinator menjalankan sub-agent terpilih secara paralel lalu menyintesis hasil gabungannya.") }

            Section("Peran Sub-Agent & Pilihan Model Per Peran") {
                ForEach(TeamAgentRole.allCases) { role in
                    let isOn = store.settings.teamConfig.activeRoles.contains(role)
                    VStack(alignment: .leading, spacing: 6) {
                        Toggle("\(role.emoji) \(role.label)", isOn: Binding(
                            get: { isOn },
                            set: { enable in
                                if enable {
                                    if !store.settings.teamConfig.activeRoles.contains(role) {
                                        store.settings.teamConfig.activeRoles.append(role)
                                    }
                                } else if store.settings.teamConfig.activeRoles.count > 1 {
                                    store.settings.teamConfig.activeRoles.removeAll { $0 == role }
                                }
                            }
                        ))
                        .fontWeight(.semibold)

                        Picker("Model \(role.label)", selection: Binding(
                            get: { store.settings.teamConfig.roleProfileOverrides[role.rawValue] ?? "" },
                            set: { val in
                                if val.isEmpty {
                                    store.settings.teamConfig.roleProfileOverrides.removeValue(forKey: role.rawValue)
                                } else {
                                    store.settings.teamConfig.roleProfileOverrides[role.rawValue] = val
                                }
                            }
                        )) {
                            Text("Ikuti Model Utama Aktif").tag("")
                            ForEach(store.settings.profiles) { p in
                                Text("\(p.name) · \(p.model)").tag(p.id.uuidString)
                            }
                        }
                        .font(.caption)
                    }
                    .padding(.vertical, 2)
                }
            }
        }
        .navigationTitle("Tim Agent (Multi-Agent)")
    }
}
