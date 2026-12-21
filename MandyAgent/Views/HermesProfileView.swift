import SwiftUI

// MARK: - Komponen gaya Hermes (kartu gelap rounded, baris ikon + chevron)

/// Palet kartu pengaturan mengikuti tema aktif (ThemeConfig), bukan warna hardcode.
struct HermesPalette: Equatable {
    var navy: Color
    var card: Color
    var cardStroke: Color
    var muted: Color
    var accentBlue: Color
    var text: Color

    init(theme: ThemeConfig = ThemeConfig(), appearance: String = "system", systemDark: Bool = true) {
        // Tema custom: hormati hex user. Tema adaptif: ikut mode terang/gelap aktif,
        // jangan selalu gelap saat chat sudah terang.
        if theme.useCustomColors {
            navy = ColorHex.color(theme.backgroundHex)
            card = ColorHex.color(theme.surfaceHex)
            text = ColorHex.readableTextColor(on: theme.surfaceHex, preferredHex: theme.textHex, autoContrast: theme.autoContrastText)
            muted = ColorHex.readableTextColor(on: theme.surfaceHex, preferredHex: theme.mutedTextHex, autoContrast: theme.autoContrastText)
            // RONDE96: aksen putih di atas kartu terang hilang.
            accentBlue = (ColorHex.relativeLuminance(theme.accentHex) > 0.80
                          && ColorHex.relativeLuminance(theme.surfaceHex) > 0.179)
                ? ColorHex.color("#2563EB") : ColorHex.color(theme.accentHex)
        } else {
            let dark = appearance == "dark" || (appearance != "light" && systemDark)
            navy = dark ? ColorHex.color("#05051A") : ColorHex.color("#F2F2F7")
            card = dark ? ColorHex.color("#17172B") : Color.white
            text = dark ? ColorHex.color("#F3F4F6") : ColorHex.color("#111827")
            muted = dark ? ColorHex.color("#9CA3AF") : ColorHex.color("#6B7280")
            accentBlue = ColorHex.color(theme.accentHex == "#FFFFFF" && !dark ? "#3B82F6" : theme.accentHex)
        }
        cardStroke = text.opacity(0.09)
    }
}

private struct HermesPaletteKey: EnvironmentKey {
    static let defaultValue = HermesPalette()
}

extension EnvironmentValues {
    var hermesPalette: HermesPalette {
        get { self[HermesPaletteKey.self] }
        set { self[HermesPaletteKey.self] = newValue }
    }
}

struct HermesCard<Content: View>: View {
    @Environment(\.hermesPalette) private var palette
    @ViewBuilder var content: Content
    var body: some View {
        VStack(spacing: 0) { content }
            .background(palette.card, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous)
                .stroke(palette.cardStroke, lineWidth: 0.8))
    }
}

struct HermesRow: View {
    @Environment(\.hermesPalette) private var palette
    let icon: String
    let title: String
    var value: String = ""
    var subValue: String = ""
    var showsChevron: Bool = true

    var body: some View {
        HStack(spacing: 16) {
            Image(systemName: icon)
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(palette.accentBlue)
                .frame(width: 34, height: 34)
                .background(palette.accentBlue.opacity(0.14), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            Text(title)
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(palette.text)
            Spacer()
            if !value.isEmpty {
                VStack(alignment: .trailing, spacing: 1) {
                    Text(value).font(.system(size: 15)).foregroundStyle(palette.muted)
                        .lineLimit(1)
                    if !subValue.isEmpty {
                        Text(subValue).font(.system(size: 13)).foregroundStyle(palette.muted.opacity(0.8))
                            .lineLimit(1)
                    }
                }
            }
            if showsChevron {
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(palette.muted)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 13)
        .contentShape(Rectangle())
    }
}

struct HermesDivider: View {
    @Environment(\.hermesPalette) private var palette
    var body: some View {
        Rectangle().fill(palette.text.opacity(0.08)).frame(height: 0.7)
            .padding(.leading, 70).padding(.trailing, 20)
    }
}

struct HermesSectionLabel: View {
    @Environment(\.hermesPalette) private var palette
    let text: String
    var body: some View {
        Text(text.uppercased())
            .font(.system(size: 12, weight: .semibold))
            .tracking(1.2)
            .foregroundStyle(palette.muted)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 6)
    }
}

/// Logo bays.Ai: huruf b putih + titik biru di blob gelap gaya Hermes.
struct BaysLogoMark: View {
    @Environment(\.hermesPalette) private var palette
    var size: CGFloat = 104
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.34, style: .continuous)
                .fill(LinearGradient(colors: [palette.card, palette.navy],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
                .frame(width: size, height: size)
                .rotationEffect(.degrees(-4))
            HStack(alignment: .firstTextBaseline, spacing: size * 0.03) {
                Text("b")
                    .font(.system(size: size * 0.52, weight: .bold, design: .rounded))
                    .foregroundStyle(palette.text)
                Circle()
                    .fill(palette.accentBlue)
                    .frame(width: size * 0.13, height: size * 0.13)
            }
        }
        .frame(width: size, height: size)
    }
}

// MARK: - Halaman Atur = Profil Agent gaya Hermes

struct HermesProfileView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.colorScheme) private var colorScheme
    private var palette: HermesPalette { HermesPalette(theme: store.settings.theme, appearance: store.settings.appearance, systemDark: colorScheme == .dark) }
    @Environment(\.dismiss) private var dismiss
    var isEmbeddedInTab: Bool = false
    @State private var searchQuery: String = ""
    @State private var advancedExpanded: Bool = false
    // RONDE49_BANNER_DEEPLINK: push Profil Google dari banner.
    @State private var showGoogleProfile = false

    private func consumeGoogleDeepLink() {
        guard store.pendingGoogleProfileDeepLink else { return }
        store.pendingGoogleProfileDeepLink = false
        searchQuery = ""
        showGoogleProfile = true
    }

    private var agentName: String {
        let custom = store.settings.theme.customPersonaName.trimmingCharacters(in: .whitespacesAndNewlines)
        return custom.isEmpty ? "bays.Ai" : custom
    }

    private var modelValue: String {
        if store.isFreeMode {
            return store.activeModelPillTitle.replacingOccurrences(of: "Gratis · ", with: "")
        }
        return store.settings.activeProfile.model
    }

    private var modelProvider: String {
        store.isFreeMode ? "Gratis Otomatis" : store.settings.activeProfile.name
    }

    private func matches(_ title: String) -> Bool {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        return q.isEmpty || title.localizedCaseInsensitiveContains(q)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    header
                    identityCard
                    integrationsSection
                    workSection
                    agentSection
                    advancedCard
                    footerNote
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 28)
            }
            .background(palette.navy.ignoresSafeArea())
            .searchable(text: $searchQuery, prompt: "Cari menu…")
            // RONDE49_BANNER_DEEPLINK: dua pemicu wajib —
            // onAppear (pindah tab, view baru lahir sesudah flag
            // terpasang) + onChange (sudah di tab Pengaturan).
            .navigationDestination(isPresented: $showGoogleProfile) {
                GoogleProfileSettingsView()
            }
            .onAppear { consumeGoogleDeepLink() }
            .onChange(of: store.pendingGoogleProfileDeepLink) { _, v in
                if v { consumeGoogleDeepLink() }
            }
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .baysScrollBottomInset()
            .toolbar {
                if !isEmbeddedInTab {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Selesai") { dismiss() }.fontWeight(.semibold)
                    }
                }
            }
        }
        .tint(palette.accentBlue)
        .environment(\.hermesPalette, palette)
    }

    private var header: some View {
        VStack(spacing: 10) {
            BaysLogoMark(size: 88)
                .padding(.top, 14)
            Text(agentName)
                .font(.system(size: 28, weight: .bold))
                .foregroundStyle(palette.text)
            Text(store.activeModelPillTitle)
                .font(.system(size: 16))
                .foregroundStyle(palette.muted)
        }
        .frame(maxWidth: .infinity)
    }

    private var identityCard: some View {
        HermesCard {
            if matches("Name") {
                NavigationLink { HermesNameView() } label: {
                    HermesRow(icon: "tag", title: "Name", value: agentName)
                }
                .buttonStyle(.plain)
                HermesDivider()
            }
            if matches("Model") {
                Button { store.showModelSelectorSheet = true } label: {
                    HermesRow(icon: "cpu", title: "Model", value: modelValue, subValue: modelProvider)
                }
                .buttonStyle(.plain)
                HermesDivider()
            }
            if matches("Providers") {
                NavigationLink { ProviderSettingsView() } label: {
                    HermesRow(icon: "waveform.path", title: "Providers")
                }
                .buttonStyle(.plain)
                HermesDivider()
            }
            if matches("Profil Google Backup") {
                NavigationLink(destination: GoogleProfileSettingsView()) {
                    HermesRow(icon: "person.crop.circle", title: "Profil Google",
                              value: store.googleBackup.isLoggedIn ? store.googleBackup.profileEmail : "Backup Drive")
                }
                .buttonStyle(.plain)
                HermesDivider()
            }
            if matches("Skills") {
                NavigationLink { HermesSkillsView() } label: {
                    HermesRow(icon: "cube", title: "Skills", value: "\(store.settings.skills.count)")
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var integrationsSection: some View {
        VStack(spacing: 10) {
            HermesSectionLabel(text: "Integrations")
            HermesCard {
                if matches("Connections") {
                    NavigationLink { ConnectorsHubView() } label: {
                        HermesRow(icon: "point.3.connected.trianglepath.dotted", title: "Connections",
                                  value: "\(store.settings.connectors.filter(\.isConfiguredWithStoredToken).count) aktif")
                    }
                    .buttonStyle(.plain)
                    HermesDivider()
                }
                if matches("Plugins") {
                    NavigationLink { HermesPluginsView() } label: {
                        HermesRow(icon: "puzzlepiece.extension", title: "Plugins",
                                  value: "\(HermesPluginState.enabledCount(store: store))")
                    }
                    .buttonStyle(.plain)
                    HermesDivider()
                }
                if matches("MCP") {
                    NavigationLink { MCPServerSettingsView() } label: {
                        HermesRow(icon: "powerplug", title: "MCP",
                                  value: store.mcpServer.isListening ? "Aktif" : "")
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var workSection: some View {
        VStack(spacing: 10) {
            HermesSectionLabel(text: "Work")
            HermesCard {
                if matches("Projects") {
                    NavigationLink { HermesProjectsView() } label: {
                        HermesRow(icon: "folder.badge.gearshape", title: "Projects", value: "\(store.chats.count)")
                    }
                    .buttonStyle(.plain)
                    HermesDivider()
                }
                if matches("Routines") {
                    NavigationLink { HermesRoutinesView() } label: {
                        HermesRow(icon: "clock", title: "Routines",
                                  value: "\(store.settings.automations.filter(\.enabled).count)")
                    }
                    .buttonStyle(.plain)
                    HermesDivider()
                }
                if matches("Artifacts") {
                    NavigationLink { HermesArtifactsView() } label: {
                        HermesRow(icon: "archivebox", title: "Artifacts")
                    }
                    .buttonStyle(.plain)
                    HermesDivider()
                }
                if matches("Kanban") {
                    NavigationLink { HermesKanbanView() } label: {
                        HermesRow(icon: "rectangle.split.2x1", title: "Kanban")
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var agentSection: some View {
        VStack(spacing: 10) {
            HermesSectionLabel(text: "Agent")
            HermesCard {
                if matches("Soul") {
                    NavigationLink { HermesSoulView() } label: {
                        HermesRow(icon: "sparkles", title: "Soul", value: store.settings.activePersona.name)
                    }
                    .buttonStyle(.plain)
                    HermesDivider()
                }
                if matches("Memory") {
                    NavigationLink { MemoryView(isEmbeddedInTab: true) } label: {
                        HermesRow(icon: "brain", title: "Memory", value: "\(store.memoriesV3.count)")
                    }
                    .buttonStyle(.plain)
                    HermesDivider()
                }
                if matches("Usage") {
                    NavigationLink { ModelUsageSettingsView() } label: {
                        HermesRow(icon: "chart.bar", title: "Usage",
                                  value: store.activeModelUsageBadge)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var advancedCard: some View {
        HermesCard {
            Button {
                withAnimation(.easeInOut(duration: 0.22)) { advancedExpanded.toggle() }
            } label: {
                HStack(spacing: 16) {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 20)).foregroundStyle(.white.opacity(0.92)).frame(width: 28)
                    Text("Advanced").font(.system(size: 18)).foregroundStyle(palette.text)
                    Spacer()
                    Image(systemName: advancedExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(palette.muted)
                }
                .padding(.horizontal, 20).padding(.vertical, 17)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if advancedExpanded {
                HermesDivider()
                if matches("Agent Profiles") {
                    NavigationLink { HermesAgentProfilesView() } label: {
                        HermesRow(icon: "person.2.badge.gearshape", title: "Agent Profiles",
                                  value: "\(store.settings.personas.count)")
                    }
                    .buttonStyle(.plain)
                    HermesDivider()
                }
                if matches("Bots Mode") {
                    NavigationLink { HermesBotsView() } label: {
                        HermesRow(icon: "person.3.fill", title: "Bots Mode", value: "@handoff")
                    }
                    .buttonStyle(.plain)
                    HermesDivider()
                }
                if matches("Brain") {
                    NavigationLink { HermesBrainView() } label: {
                        HermesRow(icon: "brain.head.profile", title: "Brain", value: "fallback")
                    }
                    .buttonStyle(.plain)
                    HermesDivider()
                }
                if matches("Queue & Steer") {
                    NavigationLink { HermesQueueSteerView() } label: {
                        HermesRow(icon: "list.bullet.clipboard", title: "Queue & Steer",
                                  value: store.queuedSteeringMessages.isEmpty ? "" : "\(store.queuedSteeringMessages.count)")
                    }
                    .buttonStyle(.plain)
                    HermesDivider()
                }
                if matches("Approvals") {
                    NavigationLink { HermesApprovalsView() } label: {
                        HermesRow(icon: "checkmark.shield", title: "Approvals",
                                  value: store.pendingToolConfirmation == nil ? "" : "1 menunggu")
                    }
                    .buttonStyle(.plain)
                    HermesDivider()
                }
                if matches("Work Hub") {
                    NavigationLink { HermesWorkHubView() } label: {
                        HermesRow(icon: "briefcase", title: "Work Hub", value: "proses")
                    }
                    .buttonStyle(.plain)
                    HermesDivider()
                }
                if matches("Voice") {
                    NavigationLink { VoiceAndAvatarSettingsSheet() } label: {
                        HermesRow(icon: "waveform", title: "Voice")
                    }
                    .buttonStyle(.plain)
                    HermesDivider()
                }
                if matches("Toolsets") {
                    NavigationLink { HermesToolsetsView() } label: {
                        HermesRow(icon: "hammer", title: "Toolsets")
                    }
                    .buttonStyle(.plain)
                    HermesDivider()
                }
                if matches("Config") {
                    NavigationLink { HermesConfigView() } label: {
                        HermesRow(icon: "gearshape", title: "Config")
                    }
                    .buttonStyle(.plain)
                    HermesDivider()
                }
                if matches("Keys") {
                    NavigationLink { HermesKeysView() } label: {
                        HermesRow(icon: "key", title: "Keys")
                    }
                    .buttonStyle(.plain)
                    HermesDivider()
                }
                if matches("Logs") {
                    NavigationLink { HermesLogsView() } label: {
                        HermesRow(icon: "doc.text", title: "Logs", value: "\(store.activityItems.count)")
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var footerNote: some View {
        Text("bays.Ai v3.0 — agent pribadi Bayu. API key & token hanya di Keychain. Data di Files > bays.")
            .font(.caption)
            .foregroundStyle(palette.muted)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 12)
    }
}

// MARK: - Name

struct HermesNameView: View {
    @Environment(AppStore.self) private var store
    var body: some View {
        Form {
            Section {
                HStack(spacing: 14) {
                    BaysLogoMark(size: 56)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(store.settings.theme.customPersonaName.isEmpty ? "bays.Ai" : store.settings.theme.customPersonaName)
                            .font(.headline)
                        Text(store.activeModelPillTitle).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            Section("Nama Agent") {
                TextField("bays.Ai", text: Binding(
                    get: { store.settings.theme.customPersonaName },
                    set: { store.settings.theme.customPersonaName = $0 }
                ))
                Text("Kosongkan untuk kembali ke nama bawaan bays.Ai. Nama ini tampil di profil dan header chat.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Avatar") {
                TextField("Emoji avatar (opsional)", text: Binding(
                    get: { store.settings.theme.customAvatarEmoji },
                    set: { store.settings.theme.customAvatarEmoji = $0 }
                ))
                NavigationLink { VoiceAndAvatarSettingsSheet() } label: {
                    Label("Pengaturan Avatar & Suara", systemImage: "person.crop.circle")
                }
            }
        }
        .navigationTitle("Name")
    }
}

// MARK: - Config (semua pengaturan lama tetap terjangkau)

struct HermesConfigView: View {
    @Environment(AppStore.self) private var store
    var body: some View {
        List {
            Section("Tampilan") {
                NavigationLink { AppearanceSettingsView() } label: { Label("Tampilan, Nav Bar & Studio Tema", systemImage: "sparkles.rectangle.stack") }
                NavigationLink { FullPermissionSettingsView() } label: { Label("Izin iOS", systemImage: "lock.shield") }
            }
            Section("Model & Agent") {
                NavigationLink { SystemHealthView() } label: { Label("Health & Privacy Gate", systemImage: "waveform.path.ecg") }
                NavigationLink { ParameterSettingsView() } label: { Label("Gaya Jawaban & Parameter", systemImage: "slider.horizontal.3") }
                NavigationLink { AgentSettingsView() } label: { Label("Agent Loop", systemImage: "wrench.and.screwdriver") }
                NavigationLink { V3EngineSettingsView(store: store) } label: { Label("Engine V3 (CoreV3)", systemImage: "cpu") }
                NavigationLink { BaysKnowledgeInspectorView() } label: { Label("Pengetahuan Bawaan bays.Ai", systemImage: "book.closed.fill") }
            }
            Section("Browser & Konektor") {
                NavigationLink { BrowserSettingsView() } label: { Label("Pengaturan Browser & Web Search", systemImage: "safari") }
                NavigationLink { JSToolsSettingsView() } label: { Label("Tool Custom JavaScript", systemImage: "curlybraces.square") }
            }
            Section("Sistem") {
                NavigationLink { RemoteTestSettingsView() } label: { Label("Remote Test bays", systemImage: "antenna.radiowaves.left.and.right.circle") }
                NavigationLink { BackgroundSettingsView() } label: { Label("Latar Belakang & Dynamic Island", systemImage: "moon.zzz.fill") }
                NavigationLink { SyncBackupView() } label: { Label("Sinkronisasi, Offline & Backup", systemImage: "arrow.triangle.2.circlepath.icloud") }
                NavigationLink { DeepSettingsView() } label: { Label("Lanjutan (Sampling & Konteks)", systemImage: "slider.horizontal.2.square.on.square") }
                NavigationLink { SystemSettingsView() } label: { Label("System (Full Akses)", systemImage: "terminal") }
                NavigationLink { DataSettingsView() } label: { Label("Data & Reset", systemImage: "externaldrive") }
                NavigationLink { DebugSettingsView() } label: { Label("Debug & Tentang", systemImage: "ladybug") }
            }
        }
        .navigationTitle("Config")
        .baysScrollBottomInset()
    }
}
