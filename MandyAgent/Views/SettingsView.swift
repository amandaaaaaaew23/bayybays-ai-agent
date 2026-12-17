import SwiftUI
import AVFoundation
import Speech
import UserNotifications
import UniformTypeIdentifiers
import CoreLocation
import Contacts
import EventKit
import Photos

/// Input angka langsung pengganti Stepper bernilai besar agar ergonomis di iPhone.
struct NumberInputRow: View {
    let label: String
    var unit: String = ""
    @Binding var value: Int
    let range: ClosedRange<Int>
    @State private var text: String = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 8) {
            Text(label)
            Spacer()
            TextField("", text: $text)
                .keyboardType(.numberPad)
                .multilineTextAlignment(.trailing)
                .font(.callout.monospaced())
                .focused($isFocused)
                .frame(width: 96)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
                .onChange(of: text) { _, newValue in
                    let digits = newValue.filter(\.isNumber)
                    if let parsed = Int(digits) {
                        value = min(max(parsed, range.lowerBound), range.upperBound)
                    }
                }
                .onChange(of: isFocused) { _, focused in
                    if !focused {
                        text = "\(value)"
                    }
                }
            if !unit.isEmpty {
                Text(unit)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .onAppear {
            text = "\(value)"
        }
        .onChange(of: value) { _, newVal in
            if !isFocused {
                text = "\(newVal)"
            }
        }
    }
}

struct SettingsView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    var isEmbeddedInTab: Bool = false
    @State private var searchQuery: String = ""

    private func matches(_ terms: String...) -> Bool {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return true }
        return terms.contains { $0.localizedCaseInsensitiveContains(q) }
    }

    var body: some View {
        NavigationStack {
            List {
                if searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Section {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 10) {
                                quickHubTile("Aktivitas", subtitle: "\(store.activityItems.count) log", icon: "waveform.path.ecg") {
                                    store.showActivitySheet = true
                                }
                                quickHubTile("Browser", subtitle: "\(store.browser.tabs.count) tab · Mises", icon: "globe") {
                                    store.openBrowser()
                                }
                                quickHubTile("Suara", subtitle: "2-Arah + Avatar", icon: "waveform") {
                                    store.showVoiceCallSheet = true
                                }
                                quickHubTile("Memori", subtitle: "\(store.memoriesV3.count) item", icon: "brain.head.profile") {
                                    store.showMemorySheet = true
                                }
                                quickHubTile("Jobs 24/7", subtitle: "Cron Daemon", icon: "clock.badge.checkmark") {
                                    store.showJobsSheet = true
                                }
                                quickHubTile("Market", subtitle: "SHA-256", icon: "shippingbox") {
                                    store.showMarketplaceSheet = true
                                }
                                quickHubTile("Evaluasi", subtitle: "Self-Review", icon: "chart.bar.doc.horizontal") {
                                    store.showEvaluationSheet = true
                                }
                            }
                            .padding(.vertical, 4)
                        }
                        .listRowInsets(EdgeInsets(top: 6, leading: 14, bottom: 6, trailing: 14))
                    } header: { Text("Halaman & Fitur Cepat") }
                }

                if matches(" Tampilan", "Nav Bar", "Liquid Glass", "Tema", "Warna", "Font", "Suara", "Avatar", "Izin") {
                    Section {
                        if matches("Tampilan", "Mode Gelap", "Dark Mode", "Font", "Nav Bar") {
                            NavigationLink { AppearanceSettingsView() } label: {
                                settingRow("sparkles.rectangle.stack", "Tampilan",
                                           "Mode gelap/terang, Nav Bar, ukuran font, haptic")
                            }
                        }
                        if matches("Nav Bar", "Liquid Glass", "Tab Bar", "Kapsul", "Tampilan") {
                            NavigationLink { NavBarSettingsView() } label: {
                                settingRow("capsule.portrait.bottomhalf.filled", "Nav Bar (iOS 27 Liquid Glass)",
                                           "4 tab, ukuran, blur kaca, warna biru Muse, preset, preview")
                            }
                        }
                        if matches("Tema", "Custom UI", "Warna", "Hex", "Wallpaper", "Bubble") {
                            NavigationLink { ThemeStudioView() } label: {
                                settingRow("paintpalette", "Studio Tema & Geometri Chat",
                                           store.settings.theme.useCustomColors ? "Palet Hex Custom Aktif" : "6 preset, warna hex, wallpaper, bubble")
                            }
                        }
                        if matches("Suara", "Avatar", "Voice Call", "STT", "TTS") {
                            NavigationLink { VoiceAndAvatarSettingsSheet() } label: {
                                settingRow("waveform.circle.fill", "Panggilan Suara 2-Arah & Avatar 60fps",
                                           "STT \(store.settings.voiceCallConfig.sttMode) · Barge-in · Lip-sync")
                            }
                        }
                        if matches("Dikte", "TTS", "Suara", "Bahasa") {
                            NavigationLink { VoiceSettingsView() } label: {
                                settingRow("speaker.wave.2", "Dikte & TTS Bubble Chat", store.settings.ttsLanguage)
                            }
                        }
                        if matches("Izin", "Permission", "Mikrofon", "Lokasi", "Kamera", "Kalender") {
                            NavigationLink { FullPermissionSettingsView() } label: {
                                settingRow("lock.shield", "Izin iOS", "Mikrofon, lokasi, kontak, kalender, foto, kamera")
                            }
                        }
                    } header: { Text("Tampilan, Nav Bar & Suara") }
                }

                if matches("Model", "Gratis", "Health", "Privacy", "Secret", "Provider", "API Key", "Persona", "Pengetahuan", "Knowledge", "Parameter", "Temperature") {
                    Section {
                        if matches("Pilih Model", "Gratis", "OpenRouter", "Gemini", "Groq") {
                            Button {
                                store.showModelSelectorSheet = true
                            } label: {
                                settingRow("sparkles", "Pilih Model & Mode Gratis",
                                           store.activeModelPillTitle)
                            }
                            .foregroundStyle(.primary)
                        }
                        if matches("Penggunaan", "Limit", "Kuota", "Token", "Usage", "Rate Limit", "429") {
                            NavigationLink { ModelUsageSettingsView() } label: {
                                settingRow("chart.bar.fill", "Penggunaan & Limit Model",
                                           store.activeModelUsageBadge.isEmpty
                                               ? "Request, token, limit per model"
                                               : "\(store.activeModelPillTitle) · \(store.activeModelUsageBadge)")
                            }
                        }
                        if matches("Health", "Privacy", "Secret", "Ollama", "Circuit Breaker") {
                            NavigationLink { SystemHealthView() } label: {
                                settingRow("waveform.path.ecg", "Health Dashboard & Privacy Gate",
                                           "Privasi default: \(store.settings.defaultPrivacyLevel.shortBadge) · Circuit breaker")
                            }
                        }
                        if matches("Provider", "API Key", "OpenAI", "Claude", "Gemini", "Ollama") {
                            NavigationLink { ProviderSettingsView() } label: {
                                settingRow("cpu", "Provider & API Key Custom",
                                           "\(store.settings.activeProfile.name) · \(store.settings.activeProfile.model)")
                            }
                        }
                        if matches("Persona", "System Prompt", "Mandy", "Coder") {
                            NavigationLink { PersonaSettingsView() } label: {
                                settingRow("person.text.rectangle", "Persona & System Prompt",
                                           "\(store.settings.activePersona.emoji) \(store.settings.activePersona.name)")
                            }
                        }
                        if matches("Pengetahuan", "Knowledge", "Bawaan", "bays.Ai", "Persona", "System") {
                            NavigationLink { BaysKnowledgeInspectorView() } label: {
                                settingRow("book.closed.fill", "Pengetahuan Bawaan bays.Ai",
                                           store.settings.injectAppKnowledge
                                               ? "Aktif (v\(BaysAppKnowledgeBase.version) · \(store.settings.appKnowledgeMode))"
                                               : "Nonaktif")
                            }
                        }
                        if matches("Parameter", "Gaya Jawaban", "Temperature", "Token", "Reasoning") {
                            NavigationLink { ParameterSettingsView() } label: {
                                settingRow("slider.horizontal.3", "Gaya Jawaban & Parameter Model",
                                           "Presisi / Seimbang / Kreatif, token, reasoning")
                            }
                        }
                    } header: { Text("Model, Smart Router & Privasi") }
                }

                if matches("Browser", "Mises", "Userscript", "Web3", "Wallet", "Adblock", "Memori", "Tim Agent", "Skills", "JavaScript", "Marketplace", "Evaluasi", "Tools") {
                    Section {
                        if matches("Browser", "Mises", "Userscript", "Web3", "Wallet", "Adblock") {
                            Button {
                                store.openBrowser()
                            } label: {
                                settingRow("globe", "Buka Browser Rasa Mises",
                                           "\(store.browser.tabs.count) tab · Adblock · Userscript GM_* · Web3 EIP-6963")
                            }
                            .foregroundStyle(.primary)
                        }
                        if matches("Memori", "Markdown", "Fakta", "Preferensi") {
                            NavigationLink { MemoryView(isEmbeddedInTab: true) } label: {
                                settingRow("brain.head.profile", "Memori Sejati (5 Lapis + Markdown)",
                                           "\(store.memoriesV3.count) memori · batas \(store.settings.memoryMaxChars) chars")
                            }
                        }
                        if matches("Tim Agent", "Multi-Agent", "Paralel", "Sub-Agent") {
                            NavigationLink { TeamAgentSettingsView() } label: {
                                settingRow("person.3.fill", "Tim Agent (Multi-Agent Paralel)",
                                           "Riset, Coder, Reviewer · maks \(store.settings.teamConfig.maxStepsPerAgent) langkah")
                            }
                        }
                        if matches("Skills", "Instruksi", "Coding", "Web3") {
                            NavigationLink { SkillsSettingsView() } label: {
                                settingRow("puzzlepiece.extension", "Skills Agent (Default + Custom)",
                                           "\(store.activeSkills().count) aktif dari \(store.settings.skills.count) skill")
                            }
                        }
                        if matches("Tool", "JavaScript", "Custom JS") {
                            NavigationLink { JSToolsSettingsView() } label: {
                                settingRow("curlybraces.square", "Tool Custom User (JavaScript)",
                                           "\(store.settings.customJSTools.filter(\.enabled).count) tool JS aktif")
                            }
                        }
                        if matches("Marketplace", "Paket", "SHA-256") {
                            NavigationLink { MarketplaceView() } label: {
                                settingRow("shippingbox.fill", "Marketplace Skill & Tool Lokal",
                                           "Pasang 1-tap · Verifikasi SHA-256 · Terbitkan JSON")
                            }
                        }
                        if matches("Evaluasi", "Self-Improvement", "Rating") {
                            NavigationLink { EvaluationView() } label: {
                                settingRow("chart.bar.doc.horizontal", "Evaluasi & Self-Improvement",
                                           "Sukses tool \(store.evalService.toolSuccessRatePercent)% · \(store.evalService.proposals.count) usulan")
                            }
                        }
                        if matches("Agent", "Loop", "Tools", "Browser Tool") {
                            NavigationLink { AgentSettingsView() } label: {
                                let totalTools = LocalTools.allAvailableSpecs(settings: store.settings).count
                                settingRow("wrench.and.screwdriver", "Agent Loop & Semua Tools",
                                           store.settings.toolsEnabled ? "\(totalTools - store.settings.disabledTools.count) dari \(totalTools) tool aktif" : "Tools mati")
                            }
                        }
                    } header: { Text("Browser Mises, Memori, Skills & Tools") }
                }

                if matches("Konektor", "GitHub", "Telegram", "Notion", "Discord", "Gmail", "MCP", "Jobs", "Cron", "Browser", "Search", "Remote", "Test", "Mandy", "MQTT", "Latar", "Background", "Dynamic", "Island") {
                    Section {
                        if matches("Konektor", "GitHub", "Telegram", "Notion", "Discord", "Gmail", "MCP") {
                            NavigationLink { ConnectorsHubView() } label: {
                                settingRow("link.badge.plus", "Katalog Konektor 1-Klik & MCP Hub",
                                           "GitHub, Telegram, Notion, Discord, Gmail PC, EventKit, MCP")
                            }
                        }
                        if matches("MCP Server", "OpenCode", "Claude", "QR") {
                            NavigationLink { MCPServerSettingsView() } label: {
                                settingRow("antenna.radiowaves.left.and.right", "Dikontrol AI Lain (MCP Server iPhone)",
                                           store.mcpServer.isListening ? "Aktif di port \(store.settings.mcpServer.port)" : "Nonaktif · QR, Token, Relay")
                            }
                        }
                        if matches("Remote", "Test", "Mandy", "Kontrol", "MQTT", "Pairing") {
                            NavigationLink { RemoteTestSettingsView() } label: {
                                settingRow("antenna.radiowaves.left.and.right.circle", "Remote Test Mandy",
                                           store.remoteTest.isEnabled ? store.remoteTest.statusLabel : "Mati · kode pairing untuk uji jarak jauh")
                            }
                        }
                        if matches("Latar", "Belakang", "Background", "Dynamic", "Island", "Live", "Activity") {
                            NavigationLink { BackgroundSettingsView() } label: {
                                settingRow("moon.zzz.fill", "Latar Belakang & Dynamic Island",
                                           store.background.statusLabel)
                            }
                        }
                        if matches("Jobs", "Automation", "Cron", "24/7", "ntfy", "Telegram") {
                            NavigationLink { JobsView(isEmbeddedInTab: true) } label: {
                                settingRow("clock.badge.checkmark", "Jobs & Automation 24/7",
                                           "Cron Daemon PC · Telegram/ntfy · \(store.settings.automations.count) rule lokal")
                            }
                        }
                        if matches("Browser", "Search", "DuckDuckGo", "Adblock", "User-Agent") {
                            NavigationLink { BrowserSettingsView() } label: {
                                settingRow("safari", "Pengaturan Browser & Web Search",
                                           "\(store.settings.advanced.searchEngine) · Adblock \(store.settings.browserAdblockEnabled ? "Aktif" : "Mati")")
                            }
                        }
                    } header: { Text("Konektor, MCP & Jobs 24/7") }
                }

                if matches("Sinkronisasi", "Offline", "Outbox", "Backup", "Lanjutan", "System", "Data", "Reset", "Debug") {
                    Section {
                        NavigationLink { SyncBackupView() } label: {
                            settingRow("arrow.triangle.2.circlepath.icloud", "Sinkronisasi, Offline & Backup PC",
                                       "\(store.syncService.connectionLabel) · \(store.syncService.outbox.count) outbox · AES-GCM")
                        }
                        NavigationLink { DeepSettingsView() } label: {
                            settingRow("slider.horizontal.2.square.on.square", "Lanjutan (Sampling & Konteks)",
                                       "Sampling lanjutan, auth, konteks, perilaku agent")
                        }
                        NavigationLink { SystemSettingsView() } label: {
                            settingRow("terminal", "System (Full Akses)",
                                       "Override system prompt, injeksi konteks, sandbox, Keychain")
                        }
                        NavigationLink { DataSettingsView() } label: {
                            settingRow("externaldrive", "Data & Reset", "Ekspor, impor, atau reset")
                        }
                        NavigationLink { DebugSettingsView() } label: {
                            settingRow("ladybug", "Debug & Tentang", "Payload, SSE mentah, log aktivitas")
                        }
                    } header: { Text("Sinkronisasi & Sistem") }
                }

                Section {
                    Text("bays.Ai v3.0 — Aplikasi AI Agent pribadi. API key & token tersimpan eksklusif di Keychain iPhone ini. Semua chat, pengaturan, memori, unduhan browser, dan workspace agent berada di Files > MandyAgent.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .searchable(text: $searchQuery, prompt: "Cari menu, Nav Bar, Browser, API…")
            .navigationTitle("Atur")
            .baysScrollBottomInset()
            .toolbar {
                if !isEmbeddedInTab {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Selesai") { dismiss() }.fontWeight(.semibold)
                    }
                }
            }
        }
        .tint(store.prominentTint)
    }

    private func quickHubTile(_ title: String, subtitle: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(ColorHex.color(store.settings.navBar.activeColorHex))
                Text(title)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.primary)
                Text(subtitle)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(width: 98, alignment: .leading)
            .padding(10)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Color.primary.opacity(0.08), lineWidth: 0.8))
        }
        .buttonStyle(.plain)
    }

    private func settingRow(_ icon: String, _ title: String, _ subtitle: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .frame(width: 30, height: 30)
                .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                .foregroundStyle(store.accentColor)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
    }
}

// MARK: - Provider

struct ProviderSettingsView: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        List {
            Section {
                ForEach(store.settings.profiles) { profile in
                    let hasKey = profile.isLocalOrPrivateEndpoint || !KeychainStore.load(account: profile.keychainAccount).isEmpty
                    NavigationLink { ProviderEditorView(profileID: profile.id) } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    Text(profile.name).fontWeight(.semibold)
                                    Label(hasKey ? "Siap" : "Perlu API Key",
                                          systemImage: hasKey ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(hasKey ? .green : .orange)
                                }
                                Text("\(profile.kind.label) · \(profile.model)")
                                    .font(.caption).foregroundStyle(.secondary)
                                Text(profile.baseURL).font(.caption2).foregroundStyle(.tertiary).lineLimit(1)
                            }
                            Spacer()
                            if !store.isFreeMode && profile.id == store.settings.activeProfile.id {
                                Image(systemName: "checkmark.circle.fill").foregroundStyle(store.accentColor)
                            }
                        }
                    }
                    .swipeActions {
                        Button("Pakai") { store.settings.activeProfileID = profile.id }
                            .tint(store.prominentTint)
                        if store.settings.profiles.count > 1 {
                            Button(role: .destructive) { delete(profile) } label: { Text("Hapus") }
                        }
                    }
                }
            } header: { Text("Profil provider — geser untuk memakai") }
            footer: { Text("OpenAI-compatible mencakup OpenAI, OpenRouter, Groq, Together, DeepSeek, Ollama, LM Studio, dan proxy apa pun yang bicara format /chat/completions.") }

            Section("Tambah profil") {
                ForEach(ProviderKind.allCases) { kind in
                    Button {
                        let p = ProviderProfile.preset(kind, name: "\(kind.label) baru")
                        store.settings.profiles.append(p)
                    } label: { Label(kind.label, systemImage: "plus.circle") }
                }
            }
        }
        .navigationTitle("Provider & API")
    }

    private func delete(_ profile: ProviderProfile) {
        KeychainStore.delete(account: profile.keychainAccount)
        store.settings.profiles.removeAll { $0.id == profile.id }
        if store.settings.activeProfileID == profile.id {
            store.settings.activeProfileID = store.settings.profiles.first?.id
        }
    }
}

struct ProviderEditorView: View {
    let profileID: UUID
    @Environment(AppStore.self) private var store
    @State private var apiKey = ""
    @State private var showKey = false
    @State private var fetchedModels: [String] = []
    @State private var status: String?
    @State private var busy = false

    private var index: Int? { store.settings.profiles.firstIndex(where: { $0.id == profileID }) }

    private func profileBinding<T>(_ keyPath: WritableKeyPath<ProviderProfile, T>, fallback: T) -> Binding<T> {
        Binding(
            get: { store.settings.profiles.first(where: { $0.id == profileID })?[keyPath: keyPath] ?? fallback },
            set: { newValue in
                if let i = store.settings.profiles.firstIndex(where: { $0.id == profileID }) {
                    store.settings.profiles[i][keyPath: keyPath] = newValue
                }
            })
    }

    var body: some View {
        Form {
            if let idx = index {
                Section("Profil") {
                    TextField("Nama profil", text: profileBinding(\.name, fallback: ""))
                    Picker("Jenis API", selection: profileBinding(\.kind, fallback: .openAI)) {
                        ForEach(ProviderKind.allCases) { kind in Text(kind.label).tag(kind) }
                    }
                    Toggle("Izinkan profil ini untuk Chat Mode 🔒 Secret",
                           isOn: profileBinding(\.allowSecretMode, fallback: false))
                    Button {
                        store.settings.activeProfileID = profileID
                        store.settings.modelMode = "custom"
                        status = "Profil ini sekarang aktif."
                    } label: {
                        Label((!store.isFreeMode && store.settings.activeProfile.id == profileID) ? "Profil aktif" : "Jadikan profil aktif",
                              systemImage: "checkmark.circle")
                    }
                }
                Section {
                    TextField("Base URL", text: profileBinding(\.baseURL, fallback: ""))
                        .autocapitalization(.none).autocorrectionDisabled()
                        .keyboardType(.URL).font(.callout.monospaced())
                    TextField("Custom path (opsional, {model} bisa dipakai)", text: profileBinding(\.customPath, fallback: ""))
                        .autocapitalization(.none).autocorrectionDisabled()
                        .font(.callout.monospaced())
                    Text("Endpoint akhir: \(PayloadBuilder.endpoint(profile: store.settings.profiles[idx], stream: store.settings.streamEnabled))")
                        .font(.caption.monospaced()).foregroundStyle(.secondary)
                } header: { Text("Endpoint") }
                footer: { Text("Kosongkan custom path untuk path bawaan provider. Contoh base URL OpenRouter: https://openrouter.ai/api/v1") }

                Section {
                    HStack {
                        if showKey {
                            TextField("API key", text: $apiKey)
                                .autocapitalization(.none).autocorrectionDisabled()
                        } else {
                            SecureField("API key", text: $apiKey)
                        }
                        Button { showKey.toggle() } label: {
                            Image(systemName: showKey ? "eye.slash" : "eye")
                        }
                    }
                    .onChange(of: apiKey) { _, newValue in
                        if let p = store.settings.profiles.first(where: { $0.id == profileID }) {
                            KeychainStore.save(newValue, account: p.keychainAccount)
                        }
                    }
                    Text(apiKey.isEmpty ? "Belum ada key. Ollama lokal biasanya tidak butuh key." :
                            "Key tersimpan di Keychain (\(apiKey.count) karakter), tidak ikut export.")
                        .font(.caption).foregroundStyle(.secondary)
                } header: { Text("API key") }

                Section {
                    TextField("Nama model", text: profileBinding(\.model, fallback: ""))
                        .autocapitalization(.none).autocorrectionDisabled()
                        .font(.callout.monospaced())
                    Button {
                        Task { await fetchModels() }
                    } label: {
                        if busy { ProgressView() } else { Label("Ambil daftar model dari provider", systemImage: "list.bullet") }
                    }
                    .disabled(busy)
                    if !fetchedModels.isEmpty {
                        Picker("Pilih model", selection: profileBinding(\.model, fallback: "")) {
                            ForEach(fetchedModels, id: \.self) { Text($0).tag($0) }
                        }
                    }
                } header: { Text("Model") }

                Section {
                    Button {
                        Task { await testConnection() }
                    } label: { Label("Tes koneksi", systemImage: "antenna.radiowaves.left.and.right") }
                    .disabled(busy)
                    if let status {
                        Text(status).font(.caption).foregroundStyle(.secondary)
                    }
                }
            } else {
                Text("Profil tidak ditemukan.")
            }
        }
        .navigationTitle("Edit provider")
        .onAppear {
            if let p = store.settings.profiles.first(where: { $0.id == profileID }) {
                apiKey = KeychainStore.load(account: p.keychainAccount)
            }
        }
    }

    private func fetchModels() async {
        guard let profile = store.settings.profiles.first(where: { $0.id == profileID }) else { return }
        busy = true; status = nil
        do {
            fetchedModels = try await LLMClient.fetchModels(
                settings: store.settings, profile: profile,
                apiKey: KeychainStore.load(account: profile.keychainAccount))
            status = fetchedModels.isEmpty ? "Provider tidak mengembalikan daftar model. Ketik nama model manual." :
                "\(fetchedModels.count) model ditemukan."
        } catch {
            status = "Gagal: \(error.localizedDescription)"
        }
        busy = false
    }

    private func testConnection() async {
        await fetchModels()
        if status?.contains("model ditemukan") == true {
            status = "✅ Koneksi OK. \(status ?? "")"
        }
    }
}

// MARK: - Persona

struct PersonaSettingsView: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        List {
            Section {
                ForEach(store.settings.personas) { persona in
                    NavigationLink { PersonaEditorView(personaID: persona.id) } label: {
                        HStack {
                            Text(persona.emoji).font(.title3)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(persona.name).fontWeight(.semibold)
                                Text(persona.systemPrompt).font(.caption)
                                    .foregroundStyle(.secondary).lineLimit(2)
                            }
                            Spacer()
                            if persona.id == store.settings.activePersona.id {
                                Image(systemName: "checkmark.circle.fill").foregroundStyle(store.accentColor)
                            }
                        }
                    }
                    .swipeActions {
                        Button("Pakai") { store.selectPersona(persona.id) }
                            .tint(store.prominentTint)
                        if store.settings.personas.count > 1 {
                            Button(role: .destructive) {
                                store.settings.personas.removeAll { $0.id == persona.id }
                            } label: { Text("Hapus") }
                        }
                    }
                }
            } header: { Text("Persona — geser untuk memakai") }
            footer: { Text("System prompt dikirim apa adanya ke model, ditambah pengetahuan bawaan bays.Ai, waktu saat ini, dan memori jangka panjang (bila masing-masing aktif di Pengaturan).") }

            Section {
                Toggle("Suntikkan pengetahuan bawaan bays.Ai", isOn: Binding(
                    get: { store.settings.injectAppKnowledge },
                    set: { store.settings.injectAppKnowledge = $0 }
                ))
                .disabled(store.settings.systemPromptOverrideEnabled)

                NavigationLink {
                    BaysKnowledgeInspectorView()
                } label: {
                    HStack {
                        Label("Atur Kedalaman & Lihat Isi Basis Pengetahuan", systemImage: "book.closed")
                        Spacer()
                        Text("v\(BaysAppKnowledgeBase.version)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            } header: {
                Text("Pengetahuan Bawaan bays.Ai (Semua Persona)")
            } footer: {
                Text("Membuat semua persona mengenali fitur, navigasi, tool, dan batas jujur bays.Ai secara menyeluruh tanpa membengkakkan konteks (< 2.500 token).")
            }

            Section {
                Button {
                    store.settings.personas.append(Persona(name: "Persona baru", emoji: "🤖",
                                                           systemPrompt: "Kamu adalah asisten AI yang membantu."))
                } label: { Label("Tambah persona", systemImage: "plus.circle") }
            }
        }
        .navigationTitle("Persona & system")
    }
}

struct PersonaEditorView: View {
    let personaID: UUID
    @Environment(AppStore.self) private var store

    private func personaBinding<T>(_ keyPath: WritableKeyPath<Persona, T>, fallback: T) -> Binding<T> {
        Binding(
            get: { store.settings.personas.first(where: { $0.id == personaID })?[keyPath: keyPath] ?? fallback },
            set: { newValue in
                if let i = store.settings.personas.firstIndex(where: { $0.id == personaID }) {
                    store.settings.personas[i][keyPath: keyPath] = newValue
                }
            })
    }

    var body: some View {
        Form {
            if let idx = store.settings.personas.firstIndex(where: { $0.id == personaID }) {
                let editingPersona = store.settings.personas[idx]
                Section("Persona") {
                    HStack {
                        TextField("Emoji", text: personaBinding(\.emoji, fallback: "🤖"))
                            .frame(width: 60).multilineTextAlignment(.center)
                        TextField("Nama", text: personaBinding(\.name, fallback: ""))
                    }
                    Button {
                        store.selectPersona(personaID)
                    } label: {
                        Label(store.settings.activePersona.id == personaID ? "Persona aktif" : "Jadikan persona aktif",
                              systemImage: "checkmark.circle")
                    }
                }
                Section {
                    TextEditor(text: personaBinding(\.systemPrompt, fallback: ""))
                        .frame(minHeight: 260)
                        .font(.callout)
                    Text("\(editingPersona.systemPrompt.count) karakter · ~\(editingPersona.systemPrompt.count / 4) token")
                        .font(.caption).foregroundStyle(.secondary)
                } header: { Text("System prompt (full akses)") }

                Section("Skills otomatis untuk persona ini") {
                    ForEach(store.settings.skills) { sk in
                        let active = editingPersona.defaultSkillIDs.contains(sk.id)
                        Button {
                            var ids = editingPersona.defaultSkillIDs
                            if active { ids.removeAll { $0 == sk.id } }
                            else { ids.append(sk.id) }
                            store.settings.personas[idx].defaultSkillIDs = ids
                        } label: {
                            HStack {
                                Text("\(sk.emoji) \(sk.name)").foregroundStyle(.primary)
                                Spacer()
                                Image(systemName: active ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(active ? store.accentColor : .secondary)
                            }
                        }
                    }
                }

                Section("Pratinjau untuk persona ini") {
                    Text(store.assembledSystemPrompt(personaOverride: editingPersona))
                        .font(.caption.monospaced()).textSelection(.enabled)
                }
            }
        }
        .navigationTitle("Edit persona")
    }
}

// MARK: - Parameter

struct ParameterSettingsView: View {
    @Environment(AppStore.self) private var store

    private var humanStyleTag: String {
        let t = store.settings.temperature
        if t <= 0.35 { return "precise" }
        if t >= 0.95 { return "creative" }
        return "balanced"
    }

    var body: some View {
        @Bindable var store = store
        Form {
            Section {
                Picker("Gaya Jawaban", selection: Binding(
                    get: { humanStyleTag },
                    set: { tag in
                        store.settings.useTemperature = true
                        switch tag {
                        case "precise": store.settings.temperature = 0.2
                        case "creative": store.settings.temperature = 1.1
                        default: store.settings.temperature = 0.7
                        }
                        store.hapticSelection()
                    }
                )) {
                    Text("Presisi").tag("precise")
                    Text("Seimbang").tag("balanced")
                    Text("Kreatif").tag("creative")
                }
                .pickerStyle(.segmented)

                Text(humanStyleTag == "precise"
                     ? "Presisi (0.2): konsisten, tajam, cocok untuk koding, hitungan, dan analisis fakta."
                     : (humanStyleTag == "creative"
                        ? "Kreatif (1.1): bervariasi dan ekspresif, cocok untuk ide konten dan penulisan."
                        : "Seimbang (0.7): natural untuk percakapan harian dan tugas umum."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } header: { Text("Gaya Jawaban") }

            Section("Lanjutan (Sampling Teknis)") {
                Toggle("Kirim temperature", isOn: $store.settings.useTemperature)
                if store.settings.useTemperature {
                    sliderRow("Temperature", value: $store.settings.temperature, range: 0...2)
                }
                Toggle("Kirim top_p", isOn: $store.settings.useTopP)
                if store.settings.useTopP {
                    sliderRow("Top P", value: $store.settings.topP, range: 0...1)
                }
                Toggle("Batasi max tokens", isOn: $store.settings.useMaxTokens)
                if store.settings.useMaxTokens {
                    NumberInputRow(label: "Max tokens", unit: "token",
                                   value: $store.settings.maxTokens, range: 64...200_000)
                }
                Toggle("Kirim penalty", isOn: $store.settings.usePenalties)
                if store.settings.usePenalties {
                    sliderRow("Frequency penalty", value: $store.settings.frequencyPenalty, range: -2...2)
                    sliderRow("Presence penalty", value: $store.settings.presencePenalty, range: -2...2)
                }
                Picker("Reasoning effort", selection: $store.settings.reasoningEffort) {
                    Text("Bawaan provider").tag("")
                    Text("Low").tag("low")
                    Text("Medium").tag("medium")
                    Text("High").tag("high")
                }
                TextField("Seed (kosong = acak)", text: $store.settings.seed)
                    .keyboardType(.numberPad)
                VStack(alignment: .leading) {
                    Text("Stop sequences (satu per baris)").font(.caption).foregroundStyle(.secondary)
                    TextEditor(text: $store.settings.stopSequences).frame(height: 70)
                }
            }
            Section("Request") {
                Toggle("Streaming", isOn: $store.settings.streamEnabled)
                Stepper("Timeout: \(Int(store.settings.timeoutSeconds)) detik",
                        value: $store.settings.timeoutSeconds, in: 10...600, step: 10)
                Stepper("Retry otomatis: \(store.settings.maxRetries)x",
                        value: $store.settings.maxRetries, in: 0...5)
                NumberInputRow(label: "Batas pesan konteks",
                               unit: store.settings.contextMessageLimit == 0 ? "(semua)" : "pesan",
                               value: $store.settings.contextMessageLimit, range: 0...500)
                TextField("anthropic-version", text: $store.settings.anthropicVersion)
                    .autocapitalization(.none).autocorrectionDisabled()
            }
            Section {
                jsonEditor(title: "Custom headers (JSON)", text: $store.settings.customHeadersJSON,
                           hint: "Contoh: {\"HTTP-Referer\": \"https://…\", \"X-Title\": \"Mandy\"}")
                jsonEditor(title: "Extra body (JSON, menimpa field apa pun)", text: $store.settings.extraBodyJSON,
                           hint: "Contoh: {\"provider\": {\"order\": [\"Groq\"]}} untuk OpenRouter, atau parameter provider mana pun.")
            } header: { Text("Override bebas") }
            footer: { Text("Extra body digabung terakhir, jadi bisa menimpa temperature, tools, bahkan messages. Tanggung jawab penuh di kamu.") }

            Section {
                Button(role: .destructive) {
                    let def = AppSettings()
                    store.settings.temperature = def.temperature
                    store.settings.useTemperature = def.useTemperature
                    store.settings.topP = def.topP
                    store.settings.useTopP = def.useTopP
                    store.settings.maxTokens = def.maxTokens
                    store.settings.useMaxTokens = def.useMaxTokens
                    store.settings.usePenalties = false
                    store.settings.reasoningEffort = ""
                    store.settings.stopSequences = ""
                    store.settings.seed = ""
                    store.settings.customHeadersJSON = "{}"
                    store.settings.extraBodyJSON = "{}"
                    store.hapticSuccess()
                    store.showToast("Parameter direset ke bawaan", icon: "arrow.counterclockwise")
                } label: {
                    Label("Reset Parameter ke Bawaan", systemImage: "arrow.counterclockwise")
                }
            }
        }
        .navigationTitle("Gaya & Parameter")
    }

    private func sliderRow(_ label: String, value: Binding<Double>, range: ClosedRange<Double>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(label)
                Spacer()
                Text(String(format: "%.2f", value.wrappedValue))
                    .font(.callout.monospaced()).foregroundStyle(.secondary)
            }
            Slider(value: value, in: range)
        }
    }

    private func jsonEditor(title: String, text: Binding<String>, hint: String) -> some View {
        let parsed = try? JSONSerialization.jsonObject(with: Data(text.wrappedValue.utf8))
        let valid = parsed as? [String: Any] != nil
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title).font(.subheadline.weight(.semibold))
                Spacer()
                Label(valid ? "JSON valid" : "JSON tidak valid",
                      systemImage: valid ? "checkmark.circle.fill" : "xmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(valid ? .green : .red)
            }
            TextEditor(text: text)
                .frame(height: 90)
                .font(.callout.monospaced())
                .autocapitalization(.none).autocorrectionDisabled()
            Text(hint).font(.caption).foregroundStyle(.secondary)
        }
    }
}

// MARK: - Agent & tools

struct AgentSettingsView: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        @Bindable var store = store
        Form {
            Section {
                Toggle("Tools aktif", isOn: $store.settings.toolsEnabled)
                Toggle("Minta izin sebelum tool mutasi", isOn: $store.settings.confirmMutatingTools)
                Stepper("Maks iterasi tool: \(store.settings.maxToolIterations)",
                        value: $store.settings.maxToolIterations, in: 1...100)
                Stepper("Timeout per tool: \(Int(store.settings.toolTimeoutSeconds)) detik",
                        value: $store.settings.toolTimeoutSeconds, in: 5...120, step: 5)
                NumberInputRow(label: "Batas output tool", unit: "chars",
                               value: $store.settings.toolOutputLimit, range: 1000...100_000)
            } header: { Text("Agent loop") }
            footer: { Text("Default 25 iterasi. Saat batas iterasi tercapai, agent otomatis menyusun jawaban ringkas dari hasil tool yang sudah terkumpul.") }
            Section {
                ForEach(LocalTools.allAvailableSpecs(settings: store.settings)) { tool in
                    Toggle(isOn: Binding(
                        get: { !store.settings.disabledTools.contains(tool.name) },
                        set: { on in
                            if on { store.settings.disabledTools.removeAll { $0 == tool.name } }
                            else if !store.settings.disabledTools.contains(tool.name) {
                                store.settings.disabledTools.append(tool.name)
                            }
                        })) {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(tool.label)
                                if tool.isMutating {
                                    Text("mutasi").font(.caption2.weight(.bold))
                                        .padding(.horizontal, 6).padding(.vertical, 2)
                                        .background(Color.orange.opacity(0.2), in: Capsule())
                                }
                            }
                            Text(tool.description).font(.caption).foregroundStyle(.secondary)
                            Text(tool.name).font(.caption2.monospaced()).foregroundStyle(.tertiary)
                        }
                    }
                }
            } header: { Text("Tools lokal di iPhone") }
            footer: { Text("Tool file hanya bisa menyentuh Documents/MandyAgent/AgentWorkspace (terlihat di aplikasi Files). iOS tidak mengizinkan aplikasi mana pun mengakses sistem di luar sandbox-nya tanpa jailbreak — ini batas Apple, bukan batas aplikasi ini.") }
        }
        .navigationTitle("Agent & tools")
    }
}

// MARK: - Memory

struct MemorySettingsView: View {
    @Environment(AppStore.self) private var store
    @State private var newMemory = ""

    var body: some View {
        @Bindable var store = store
        Form {
            Section {
                Toggle("Memori aktif (disuntikkan ke system prompt)", isOn: $store.settings.memoryEnabled)
            }
            Section("Tambah memori") {
                HStack {
                    TextField("Fakta tentang kamu…", text: $newMemory)
                    Button("Simpan") {
                        let t = newMemory.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !t.isEmpty { store.settings.memories.append(t); newMemory = "" }
                    }
                    .disabled(newMemory.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            Section("Memori tersimpan (\(store.settings.memories.count))") {
                if store.settings.memories.isEmpty {
                    Text("Belum ada. Minta agent: “simpan ke memori: …” atau tambah manual di atas.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                ForEach(Array(store.settings.memories.enumerated()), id: \.offset) { _, memory in
                    Text(memory)
                }
                .onDelete { offsets in
                    store.settings.memories.remove(atOffsets: offsets)
                }
            }
        }
        .navigationTitle("Memori")
        .toolbar {
            if !store.settings.memories.isEmpty {
                EditButton()
            }
        }
    }
}

// MARK: - Appearance & voice

struct AppearanceSettingsView: View {
    @Environment(AppStore.self) private var store
    private let accents = ["white", "blue", "green", "orange", "teal", "pink", "red", "violet"]

    var body: some View {
        @Bindable var store = store
        Form {
            Section("Navigasi Bawah") {
                NavigationLink {
                    NavBarSettingsView()
                } label: {
                    HStack {
                        Label("Nav Bar", systemImage: "capsule.portrait.bottomhalf.filled")
                        Spacer()
                        Text("iOS 27 Liquid Glass")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                NavigationLink {
                    ThemeStudioView()
                } label: {
                    Label("Studio Tema, Warna Hex & Wallpaper", systemImage: "paintpalette")
                }
            }
            Section("Mode Tema & Warna Aksen") {
                Picker("Mode", selection: $store.settings.appearance) {
                    Text("Ikuti sistem").tag("system")
                    Text("Terang").tag("light")
                    Text("Gelap").tag("dark")
                }
                .pickerStyle(.segmented)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) {
                        ForEach(accents, id: \.self) { name in
                            let isSelected = (store.settings.accentName == name)
                            Button {
                                store.settings.accentName = name
                                if name != "custom" {
                                    store.settings.theme.useCustomColors = false
                                }
                                store.haptic()
                            } label: {
                                Circle()
                                    .fill(color(for: name))
                                    .frame(width: 34, height: 34)
                                    .overlay(
                                        Circle()
                                            .stroke(Color.primary.opacity(name == "white" ? 0.30 : 0.12),
                                                    lineWidth: isSelected ? 1.8 : 0.9)
                                    )
                                    .overlay {
                                        if isSelected {
                                            Image(systemName: "checkmark")
                                                .foregroundStyle(name == "white" ? Color.black : Color.white)
                                                .font(.caption.bold())
                                        }
                                    }
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Aksen \(name)")
                        }
                    }
                    .padding(.vertical, 4)
                    .padding(.horizontal, 2)
                }
            }
            Section("Chat") {
                VStack(alignment: .leading) {
                    HStack {
                        Text("Ukuran font chat")
                        Spacer()
                        Text(String(format: "%.0f%%", store.settings.fontScale * 100))
                            .foregroundStyle(.secondary)
                    }
                    Slider(value: $store.settings.fontScale, in: 0.8...1.4, step: 0.05)
                }
                Toggle("Auto-scroll saat streaming", isOn: $store.settings.autoScroll)
                Toggle("Kirim pesan saat tekan Return", isOn: $store.settings.sendOnReturn)
                Toggle("Haptic feedback", isOn: $store.settings.hapticsEnabled)
                Toggle("Tampilkan estimasi token", isOn: $store.settings.showTokenEstimate)
            }
        }
        .navigationTitle("Tampilan")
        .baysScrollBottomInset()
    }

    private func color(for name: String) -> Color {
        switch name {
        case "white": return .white
        case "blue": return ColorHex.color("#0A84FF")
        case "green": return .green
        case "orange": return .orange
        case "pink": return .pink
        case "teal": return .teal
        case "red": return .red
        default: return .purple
        }
    }
}

struct VoiceSettingsView: View {
    @Environment(AppStore.self) private var store
    @Environment(SpeechService.self) private var speech

    var body: some View {
        @Bindable var store = store
        Form {
            Section("Text-to-speech") {
                TextField("Bahasa suara", text: $store.settings.ttsLanguage)
                    .autocapitalization(.none).autocorrectionDisabled()
                VStack(alignment: .leading) {
                    HStack {
                        Text("Kecepatan bicara")
                        Spacer()
                        Text(String(format: "%.2f", store.settings.ttsRate)).foregroundStyle(.secondary)
                    }
                    Slider(value: $store.settings.ttsRate, in: 0.3...0.7, step: 0.01)
                }
                Toggle("Auto-bacakan jawaban selesai", isOn: $store.settings.advanced.autoSpeakReplies)
                Button {
                    speech.speak("Halo Bayu, aku \(store.settings.activePersona.name). Siap membantu.",
                                 language: store.settings.ttsLanguage, rate: store.settings.ttsRate)
                } label: { Label("Tes suara", systemImage: "play.circle") }
            }
            Section("Dikte (speech-to-text)") {
                TextField("Bahasa dikte", text: $store.settings.dictationLanguage)
                    .autocapitalization(.none).autocorrectionDisabled()
                Text("Contoh: id-ID, en-US. Dikte memakai pengenalan suara bawaan iOS.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Suara & dikte")
    }
}

// MARK: - Data & debug

struct DataSettingsView: View {
    @Environment(AppStore.self) private var store
    @State private var exportFile: ExportFile?
    @State private var showImporter = false
    @State private var status: String?
    @State private var confirmWipe = false
    @State private var confirmReset = false

    var body: some View {
        Form {
            Section("Cadangan") {
                Button {
                    if let data = PersistenceStore.exportAll(settings: store.settings, chats: store.chats) {
                        let url = FileManager.default.temporaryDirectory
                            .appendingPathComponent("mandy-agent-backup.json")
                        try? data.write(to: url)
                        exportFile = ExportFile(url: url)
                    }
                } label: { Label("Export settings + semua chat", systemImage: "square.and.arrow.up") }
                Button { showImporter = true } label: {
                    Label("Import cadangan", systemImage: "square.and.arrow.down")
                }
                Text("API key tidak ikut export (tetap di Keychain).")
                    .font(.caption).foregroundStyle(.secondary)
                if let status { Text(status).font(.caption).foregroundStyle(.secondary) }
            }
            Section("Statistik") {
                LabeledContent("Chat", value: "\(store.chats.count)")
                LabeledContent("Pesan", value: "\(store.chats.reduce(0) { $0 + $1.messages.count })")
                LabeledContent("Profil provider", value: "\(store.settings.profiles.count)")
                LabeledContent("Persona", value: "\(store.settings.personas.count)")
                LabeledContent("Memori", value: "\(store.settings.memories.count)")
            }
            Section("Zona berbahaya") {
                Button(role: .destructive) { confirmWipe = true } label: {
                    Label("Hapus semua chat", systemImage: "trash")
                }
                Button(role: .destructive) { confirmReset = true } label: {
                    Label("Reset semua pengaturan", systemImage: "arrow.counterclockwise")
                }
            }
        }
        .navigationTitle("Data")
        .sheet(item: $exportFile) { file in ShareSheet(items: [file.url]) }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.json]) { result in
            guard case .success(let url) = result else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            guard let data = try? Data(contentsOf: url),
                  let (settings, chats) = PersistenceStore.importAll(data: data) else {
                status = "File cadangan tidak valid."
                return
            }
            let nonEmptyChats = chats.filter { !$0.messages.isEmpty }
            store.settings = settings
            for chat in store.chats { PersistenceStore.deleteChat(id: chat.id) }
            store.chats = nonEmptyChats
            for chat in nonEmptyChats { PersistenceStore.saveChat(chat) }
            store.sortChats()
            store.selectedChatID = store.chats.first?.id
            status = "Import selesai: \(nonEmptyChats.count) chat berisi pesan."
        }
        .confirmationDialog("Hapus semua chat?", isPresented: $confirmWipe, titleVisibility: .visible) {
            Button("Hapus semua", role: .destructive) {
                for chat in store.chats { PersistenceStore.deleteChat(id: chat.id) }
                store.chats = []
                store.newChat()
            }
        }
        .confirmationDialog("Reset semua pengaturan ke bawaan?", isPresented: $confirmReset, titleVisibility: .visible) {
            Button("Reset", role: .destructive) {
                store.settings = AppSettings()
                store.settings.activeProfileID = store.settings.profiles.first?.id
                store.settings.activePersonaID = store.settings.personas.first?.id
            }
        }
    }
}

struct ExportFile: Identifiable {
    let id = UUID()
    let url: URL
}

struct DebugSettingsView: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        @Bindable var store = store
        Form {
            Section("Request") {
                Toggle("Mode debug payload", isOn: $store.settings.debugShowRawPayload)
                Toggle("Log stream mentah (SSE)", isOn: $store.settings.showRawStreamLog)
                Toggle("Log aktivitas agent", isOn: $store.settings.advanced.logEnabled)
                LabeledContent("Endpoint aktif",
                               value: PayloadBuilder.endpoint(profile: store.settings.activeProfile,
                                                              stream: store.settings.streamEnabled))
                    .font(.caption)
                LabeledContent("Tools terkirim",
                               value: "\(PayloadBuilder.enabledTools(settings: store.settings).count)")
            }
            Section("Payload terakhir yang dikirim") {
                if !store.settings.debugShowRawPayload && store.lastDebugPayload.isEmpty {
                    Text("Aktifkan 'Mode debug payload' lalu kirim pesan untuk merekam body request.")
                        .font(.caption).foregroundStyle(.secondary)
                } else if store.lastDebugPayload.isEmpty {
                    Text("Belum ada request di sesi ini. Kirim satu pesan dulu.")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Text(String(PrivacyGate.redactForDiagnosticExport(store.lastDebugPayload).prefix(6000)))
                        .font(.caption2.monospaced()).textSelection(.enabled)
                    Button {
                        UIPasteboard.general.string = PrivacyGate.redactForDiagnosticExport(store.lastDebugPayload)
                    } label: { Label("Copy payload (tersensor aman)", systemImage: "doc.on.doc") }
                }
            }
            Section("Log stream mentah (\(store.rawStreamLines.count) baris)") {
                if store.rawStreamLines.isEmpty {
                    Text(store.settings.showRawStreamLog ? "Belum ada stream tercatat." : "Aktifkan 'Log stream mentah (SSE)' untuk merekam baris stream.")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    let joined = PrivacyGate.redactForDiagnosticExport(store.rawStreamLines.joined(separator: "\n"))
                    Text(String(joined.suffix(6000)))
                        .font(.caption2.monospaced()).textSelection(.enabled)
                    HStack {
                        Button {
                            UIPasteboard.general.string = joined
                        } label: { Label("Copy SSE (tersensor aman)", systemImage: "doc.on.doc") }
                        Spacer()
                        Button(role: .destructive) {
                            store.rawStreamLines.removeAll()
                        } label: { Text("Bersihkan") }
                    }
                }
            }
            Section("Log aktivitas agent (\(store.activityLogs.count))") {
                if store.activityLogs.isEmpty {
                    Text(store.settings.advanced.logEnabled ? "Belum ada aktivitas di sesi ini." : "Log aktivitas dimatikan.")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    let joined = PrivacyGate.redactForDiagnosticExport(store.activityLogs.joined(separator: "\n"))
                    Text(joined)
                        .font(.caption2.monospaced()).textSelection(.enabled)
                    HStack {
                        Button {
                            UIPasteboard.general.string = joined
                        } label: { Label("Copy log (tersensor aman)", systemImage: "doc.on.doc") }
                        Spacer()
                        Button(role: .destructive) {
                            store.activityLogs.removeAll()
                        } label: { Text("Bersihkan") }
                    }
                }
            }
            Section("Tentang") {
                LabeledContent("Aplikasi", value: "bays.Ai 3.0")
                LabeledContent("Bundle ID", value: Bundle.main.bundleIdentifier ?? "—")
                LabeledContent("iOS", value: UIDevice.current.systemVersion)
                Text("bays.Ai v3.0 — Dibangun khusus untuk Bayu. UI full custom, smart router + privacy gate, memori 5 lapis, panggilan suara + avatar 60fps, multi-agent, dan remote PC Ubuntu 24/7.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Debug & tentang")
    }
}

// MARK: - System (full akses)

struct SystemSettingsView: View {
    @Environment(AppStore.self) private var store
    @State private var workspaceFiles: [String] = []

    var body: some View {
        @Bindable var store = store
        Form {
            Section {
                Toggle("Override system prompt total", isOn: $store.settings.systemPromptOverrideEnabled)
                if store.settings.systemPromptOverrideEnabled {
                    TextEditor(text: $store.settings.systemPromptOverride)
                        .frame(minHeight: 180)
                        .font(.callout.monospaced())
                        .autocapitalization(.none).autocorrectionDisabled()
                    Text("Persis teks ini yang dikirim sebagai system prompt. Persona, waktu, memori, dan instruksi tools TIDAK ditambahkan.")
                        .font(.caption).foregroundStyle(.orange)
                }
            } header: { Text("System prompt mentah") }

            Section {
                Toggle("Suntikkan pengetahuan bawaan bays.Ai", isOn: $store.settings.injectAppKnowledge)
                    .disabled(store.settings.systemPromptOverrideEnabled)
                if store.settings.injectAppKnowledge {
                    Picker("Kedalaman pengetahuan", selection: $store.settings.appKnowledgeMode) {
                        ForEach(BaysAppKnowledgeMode.allCases) { mode in
                            Text(mode.label).tag(mode.rawValue)
                        }
                    }
                    .disabled(store.settings.systemPromptOverrideEnabled)
                }
                NavigationLink {
                    BaysKnowledgeInspectorView()
                } label: {
                    Label("Inspeksi Pengetahuan Bawaan (v\(BaysAppKnowledgeBase.version))", systemImage: "book.closed")
                }
                Toggle("Suntikkan tanggal & waktu", isOn: $store.settings.injectDateTime)
                    .disabled(store.settings.systemPromptOverrideEnabled)
                Toggle("Suntikkan memori jangka panjang", isOn: $store.settings.injectMemory)
                    .disabled(store.settings.systemPromptOverrideEnabled)
                Toggle("Suntikkan instruksi tools", isOn: $store.settings.injectToolsInstruction)
                    .disabled(store.settings.systemPromptOverrideEnabled)
            } header: { Text("Injeksi konteks otomatis") }
            footer: { Text("Matikan semuanya kalau mau system prompt persona dikirim apa adanya, tanpa tambahan apa pun. Bila Override system prompt total aktif, pengetahuan bawaan dan konteks otomatis tidak disuntikkan.") }

            Section("System prompt yang benar-benar dikirim") {
                Text(store.assembledSystemPrompt())
                    .font(.caption.monospaced()).textSelection(.enabled)
                Button {
                    UIPasteboard.general.string = store.assembledSystemPrompt()
                } label: { Label("Copy system prompt final", systemImage: "doc.on.doc") }
            }

            Section("Request & jaringan") {
                LabeledContent("Endpoint aktif",
                               value: PayloadBuilder.endpoint(profile: store.settings.activeProfile,
                                                              stream: store.settings.streamEnabled))
                    .font(.caption)
                Toggle("Gate Redaksi Rahasia ke Gateway Gratis", isOn: $store.settings.egressRedactFreeGateway)
                Toggle("Tampilkan payload debug", isOn: $store.settings.debugShowRawPayload)
                Toggle("Log stream mentah", isOn: $store.settings.showRawStreamLog)
                NavigationLink { ParameterSettingsView() } label: {
                    Label("Headers & extra body JSON", systemImage: "curlybraces")
                }
            }

            Section("Keychain (API key per profil)") {
                ForEach(store.settings.profiles) { profile in
                    HStack {
                        Text(profile.name)
                        Spacer()
                        let hasKey = !KeychainStore.load(account: profile.keychainAccount).isEmpty
                        Label(hasKey ? "key tersimpan" : "tanpa key",
                              systemImage: hasKey ? "key.fill" : "key.slash")
                            .font(.caption)
                            .foregroundStyle(hasKey ? .green : .secondary)
                    }
                }
            }

            Section("Sandbox & file aplikasi") {
                LabeledContent("Folder data", value: "Files > MandyAgent")
                LabeledContent("Workspace agent", value: "MandyAgent/AgentWorkspace")
                LabeledContent("File di workspace", value: "\(workspaceFiles.count)")
                ForEach(workspaceFiles.prefix(20), id: \.self) { name in
                    Label(name, systemImage: "doc").font(.caption.monospaced())
                }
                Button {
                    if let url = URL(string: "shareddocuments://") {
                        UIApplication.shared.open(url)
                    }
                } label: { Label("Buka aplikasi Files", systemImage: "folder") }
            }

            Section("Perangkat & aplikasi") {
                LabeledContent("Bundle ID", value: Bundle.main.bundleIdentifier ?? "—")
                LabeledContent("Versi", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "—")
                LabeledContent("iOS", value: UIDevice.current.systemVersion)
                LabeledContent("Model perangkat", value: UIDevice.current.model)
                NavigationLink { FullPermissionSettingsView() } label: {
                    Label("Izin iOS maksimal", systemImage: "lock.shield")
                }
                NavigationLink { DataSettingsView() } label: {
                    Label("Export / import / reset", systemImage: "externaldrive")
                }
            }
        }
        .navigationTitle("System (full akses)")
        .onAppear {
            let dir = PersistenceStore.agentWorkspace
            workspaceFiles = ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).sorted()
        }
    }
}
