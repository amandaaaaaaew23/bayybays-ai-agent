import SwiftUI

// MARK: - State plugin (toggle nyata ke tool/setting terkait)

@MainActor enum HermesPluginState {
    @MainActor static func isEnabled(_ def: HermesPluginDefinition, store: AppStore) -> Bool {
        switch def.id {
        case "browser-userscript": return store.settings.browserUserscriptsEnabled
        case "browser-adblock": return store.settings.browserAdblockEnabled
        case "mcp-server": return store.settings.mcpServer.enabled
        case "memory": return store.settings.memoryEnabled && !store.settings.disabledTools.contains("memory")
        case "voice": return store.settings.advanced.autoSpeakReplies
        case "js-plugins": return store.settings.toolsEnabled && store.settings.jsPluginsEnabled
        case "remote-test": return store.remoteTest.isEnabled
        default:
            guard store.settings.toolsEnabled else { return false }
            return !def.toolNames.allSatisfy { store.settings.disabledTools.contains($0) }
        }
    }

    @MainActor static func setEnabled(_ def: HermesPluginDefinition, on: Bool, store: AppStore) {
        switch def.id {
        case "browser-userscript":
            store.settings.browserUserscriptsEnabled = on
        case "browser-adblock":
            store.settings.browserAdblockEnabled = on
        case "mcp-server":
            store.settings.mcpServer.enabled = on
            store.mcpServer.applyConfig(store.settings.mcpServer)
        case "memory":
            store.settings.memoryEnabled = on
            store.settings.injectMemory = on
            setTools(def.toolNames, on: on, store: store)
        case "voice":
            store.settings.advanced.autoSpeakReplies = on
        case "js-plugins":
            // Ronde 25: master switch; state individual tidak disentuh.
            if on { store.settings.toolsEnabled = true }
            store.settings.jsPluginsEnabled = on
        case "remote-test":
            store.remoteTest.setEnabled(on)
        default:
            if on { store.settings.toolsEnabled = true }
            setTools(def.toolNames, on: on, store: store)
        }
        store.hapticSelection()
    }

    @MainActor private static func setTools(_ names: [String], on: Bool, store: AppStore) {
        if on {
            store.settings.disabledTools.removeAll { names.contains($0) }
        } else {
            for name in names where !store.settings.disabledTools.contains(name) {
                store.settings.disabledTools.append(name)
            }
        }
    }

    static func enabledCount(store: AppStore) -> Int {
        HermesPluginCatalog.definitions.filter { isEnabled($0, store: store) }.count
    }
}

// MARK: - Skills gaya Hermes

struct HermesSkillsView: View {
    @Environment(\.hermesPalette) private var palette
    @Environment(AppStore.self) private var store
    @State private var searchQuery: String = ""
    @State private var showCreate = false

    private var installed: [AgentSkill] {
        store.settings.skills.filter { matches($0.name + " " + $0.summary) }
    }

    private var available: [HermesSkillCatalogEntry] {
        let installedIDs = Set(store.settings.skills.map(\.id))
        let installedNames = Set(store.settings.skills.map { $0.name.uppercased() })
        return HermesSkillCatalog.entries.filter {
            !installedIDs.contains($0.id) && !installedNames.contains($0.name.uppercased())
                && matches($0.name + " " + $0.summary + " " + $0.category)
        }
    }

    private var activeCount: Int {
        store.settings.skills.filter { skill in
            store.activeSkills().contains(where: { $0.id == skill.id })
        }.count
    }

    private func matches(_ text: String) -> Bool {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        return q.isEmpty || text.localizedCaseInsensitiveContains(q)
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 22) {
                installedSection
                if !available.isEmpty { availableSection }
                manageSection
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 16)
        }
        .background(palette.navy.ignoresSafeArea())
        .searchable(text: $searchQuery, prompt: "Cari skill…")
        .navigationTitle("Skills")
        .navigationBarTitleDisplayMode(.inline)
        .baysScrollBottomInset()
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { createSkill(); showCreate = true } label: { Image(systemName: "plus") }
            }
        }
        .sheet(isPresented: $showCreate) {
            NavigationStack {
                SkillEditorView(skillID: store.settings.skills.last(where: { $0.name == "Skill Baru" })?.id ?? store.settings.skills.last?.id ?? UUID())
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("Selesai") { showCreate = false }
                        }
                    }
            }
        }
    }

    private func createSkill() -> UUID {
        if let existing = store.settings.skills.last(where: { $0.name == "Skill Baru" }) {
            return existing.id
        }
        let created = AgentSkill(name: "Skill Baru", emoji: "⚡️",
                                 summary: "Paket instruksi custom",
                                 instruction: "[SKILL CUSTOM]\nTulis instruksi khusus untuk agent di sini.")
        store.settings.skills.append(created)
        return created.id
    }

    private var installedSection: some View {
        HermesCard {
            HStack {
                Text("Installed").font(.system(size: 16)).foregroundStyle(palette.text)
                Spacer()
                Text("\(store.settings.skills.count)   \(activeCount) on")
                    .font(.system(size: 15)).foregroundStyle(palette.muted)
            }
            .padding(.horizontal, 20).padding(.top, 16).padding(.bottom, 4)
            ForEach(Array(installed.enumerated()), id: \.element.id) { idx, skill in
                if idx > 0 { HermesDivider() }
                HermesSkillRow(skill: skill)
            }
            if installed.isEmpty {
                Text("Belum ada skill terpasang. Install dari katalog di bawah.")
                    .font(.subheadline).foregroundStyle(palette.muted)
                    .padding(20)
            }
        }
    }

    private var availableSection: some View {
        HermesCard {
            HStack {
                Text("Available to Install").font(.system(size: 16)).foregroundStyle(palette.text)
                Spacer()
                Text("\(available.count)").font(.system(size: 15)).foregroundStyle(palette.muted)
            }
            .padding(.horizontal, 20).padding(.top, 16).padding(.bottom, 4)
            ForEach(Array(available.enumerated()), id: \.element.id) { idx, entry in
                if idx > 0 { HermesDivider() }
                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(entry.name)
                            .font(.system(size: 16, weight: .medium))
                            .foregroundStyle(palette.text)
                            .tracking(0.6)
                        Text(entry.summary)
                            .font(.system(size: 14)).foregroundStyle(palette.muted)
                        Text(entry.category)
                            .font(.system(size: 13)).foregroundStyle(palette.muted.opacity(0.75))
                    }
                    Spacer()
                    Button { install(entry) } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "arrow.down.circle")
                            Text("Install").fontWeight(.semibold)
                        }
                        .font(.system(size: 15))
                        .foregroundStyle(palette.text)
                        .padding(.horizontal, 16).padding(.vertical, 9)
                        .background(palette.text.opacity(0.14), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 20).padding(.vertical, 14)
            }
        }
    }

    private func install(_ entry: HermesSkillCatalogEntry) {
        // Ronde 25: idempoten (double-tap / nama sama UUID lain) + cap 64.
        if let existing = store.settings.skills.first(where: {
            $0.id == entry.id
                || $0.name.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
                    == entry.name.uppercased()
        }) {
            if !store.settings.activeSkillIDs.contains(existing.id) {
                store.settings.activeSkillIDs.append(existing.id)
            }
            store.hapticSuccess()
            return
        }
        guard store.settings.skills.count < PersonaAndCatalogPolicy.maxSkills else { return }
        let skill = entry.makeSkill()
        store.settings.skills.append(skill)
        if !store.settings.activeSkillIDs.contains(skill.id) {
            store.settings.activeSkillIDs.append(skill.id)
        }
        store.hapticSuccess()
    }

    private var manageSection: some View {
        HermesCard {
            NavigationLink { MarketplaceView() } label: {
                HermesRow(icon: "shippingbox", title: "Marketplace")
            }
            .buttonStyle(.plain)
            HermesDivider()
            Button {
                let existingIDs = Set(store.settings.skills.map(\.id))
                for def in AgentSkill.defaults where !existingIDs.contains(def.id) {
                    store.settings.skills.append(def)
                }
                store.hapticSuccess()
            } label: {
                HermesRow(icon: "arrow.counterclockwise", title: "Pulihkan Skill Bawaan", showsChevron: false)
            }
            .buttonStyle(.plain)
        }
    }
}

private struct HermesSkillRow: View {
    @Environment(\.hermesPalette) private var palette
    @Environment(AppStore.self) private var store
    let skill: AgentSkill

    private var isActive: Bool {
        store.activeSkills().contains(where: { $0.id == skill.id })
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            NavigationLink { SkillEditorView(skillID: skill.id) } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Text(skill.name.uppercased())
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(palette.text)
                        .tracking(0.6)
                        .multilineTextAlignment(.leading)
                    Text(skill.summary.isEmpty ? skill.instruction : skill.summary)
                        .font(.system(size: 14)).foregroundStyle(palette.muted)
                        .lineLimit(3)
                        .multilineTextAlignment(.leading)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Toggle("", isOn: Binding(
                get: { isActive },
                set: { _ in store.toggleSkillForCurrentChat(skill.id) }
            ))
            .labelsHidden()
            .tint(palette.accentBlue)
        }
        .padding(.horizontal, 20).padding(.vertical, 14)
        .contextMenu {
            Button(role: .destructive) {
                store.settings.skills.removeAll { $0.id == skill.id }
                store.settings.activeSkillIDs.removeAll { $0 == skill.id }
            } label: { Label("Hapus Skill", systemImage: "trash") }
        }
    }
}

// MARK: - Plugins gaya Hermes

struct HermesPluginsView: View {
    @Environment(\.hermesPalette) private var palette
    @Environment(AppStore.self) private var store
    @State private var searchQuery: String = ""

    private var definitions: [HermesPluginDefinition] {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return HermesPluginCatalog.definitions }
        return HermesPluginCatalog.definitions.filter {
            ($0.name + " " + $0.summary).localizedCaseInsensitiveContains(q)
        }
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 22) {
                HermesCard {
                    HStack {
                        Text("Installed").font(.system(size: 16)).foregroundStyle(palette.text)
                        Spacer()
                        Text("\(HermesPluginCatalog.definitions.count)   \(HermesPluginState.enabledCount(store: store)) enabled")
                            .font(.system(size: 15)).foregroundStyle(palette.muted)
                    }
                    .padding(.horizontal, 20).padding(.top, 16).padding(.bottom, 4)
                    ForEach(Array(definitions.enumerated()), id: \.element.id) { idx, def in
                        if idx > 0 { HermesDivider() }
                        pluginRow(def)
                    }
                }
                HermesCard {
                    NavigationLink { JSToolsSettingsView() } label: {
                        HermesRow(icon: "curlybraces.square", title: "Tool Custom JavaScript",
                                  value: "\(store.settings.customJSTools.filter(\.enabled).count) aktif")
                    }
                    .buttonStyle(.plain)
                    HermesDivider()
                    NavigationLink { MarketplaceView() } label: {
                        HermesRow(icon: "shippingbox", title: "Marketplace Plugin & Skill")
                    }
                    .buttonStyle(.plain)
                }
                Text("Toggle plugin benar-benar mengaktifkan/menonaktifkan tool dan setting terkait di agent.")
                    .font(.caption).foregroundStyle(palette.muted)
                    .multilineTextAlignment(.center)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 16)
        }
        .background(palette.navy.ignoresSafeArea())
        .searchable(text: $searchQuery, prompt: "Cari plugin…")
        .navigationTitle("Plugins")
        .navigationBarTitleDisplayMode(.inline)
        .baysScrollBottomInset()
    }

    private func pluginRow(_ def: HermesPluginDefinition) -> some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(def.name)
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(HermesPluginState.isEnabled(def, store: store) ? .white : palette.muted)
                    .tracking(0.6)
                Text(def.summary)
                    .font(.system(size: 14)).foregroundStyle(palette.muted)
                    .lineLimit(3)
                Text(def.version)
                    .font(.system(size: 13)).foregroundStyle(palette.muted.opacity(0.75))
            }
            Spacer()
            Toggle("", isOn: Binding(
                get: { HermesPluginState.isEnabled(def, store: store) },
                set: { HermesPluginState.setEnabled(def, on: $0, store: store) }
            ))
            .labelsHidden()
            .tint(palette.accentBlue)
        }
        .padding(.horizontal, 20).padding(.vertical, 14)
    }
}
