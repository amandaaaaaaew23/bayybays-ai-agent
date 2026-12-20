import SwiftUI
import UIKit

// MARK: - Tab Ikon Halaman Profil & Aktivitas Ala Muse

private enum MuseActivityTab: String, CaseIterable, Identifiable {
    case activity = "activity"
    case security = "security"
    case devices = "devices"
    case history = "history"
    case privacy = "privacy"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .activity: return "Aktivitas"
        case .security: return "Izin"
        case .devices: return "Perangkat"
        case .history: return "Riwayat"
        case .privacy: return "Privasi"
        }
    }

    var icon: String {
        switch self {
        case .activity: return "waveform.path.ecg"
        case .security: return "lock.shield"
        case .devices: return "desktopcomputer"
        case .history: return "clock.arrow.circlepath"
        case .privacy: return "touchid"
        }
    }
}

private struct ActivityDateGroup: Identifiable {
    let id: String
    let title: String
    let items: [AgentActivityItem]
}

// MARK: - Halaman Utama Profil & Aktivitas (Gaya Muse)

struct ActivityView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    @State private var selectedTab: MuseActivityTab = .activity
    @State private var filterKind: AgentActivityKind? = nil
    @State private var selectedEntry: AgentActivityItem? = nil
    @State private var confirmClearLogs = false
    @State private var showInlineMemorySheet = false
    @State private var refreshingPCID: UUID? = nil
    @State private var maxActivitiesPerSection: Int = 80

    private var theme: ThemeConfig { store.settings.theme }

    private var combinedActivityItems: [AgentActivityItem] {
        var items = store.activityItems
        let existingIDs = Set(items.map(\.id))

        // Gabungkan pula job daemon PC 24/7 yang sudah pernah jalan bila belum tercatat
        if let pc = store.settings.activePC,
           let pcJobs = store.pcService.v3JobsByPC[pc.id] {
            for job in pcJobs {
                let jID = "pcjob-\(pc.id.uuidString)-\(job.id)"
                guard !existingIDs.contains(jID),
                      let preview = job.lastOutputPreview,
                      !preview.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                items.append(AgentActivityItem(
                    id: jID,
                    kind: .jobs,
                    title: "Job PC: \(job.name)",
                    summary: String(preview.replacingOccurrences(of: "\n", with: " ").prefix(160)),
                    detailText: preview,
                    argumentsText: "Jadwal: \(job.schedule)\nPerintah: \(job.command)",
                    timestamp: Date(),
                    status: job.status == "failed" ? "error" : (job.status == "running" ? "running" : "done")
                ))
            }
        }

        if let filterKind {
            items = items.filter { $0.kind == filterKind }
        }
        return items.sorted { $0.timestamp > $1.timestamp }
    }

    private var groupedActivities: [ActivityDateGroup] {
        let cal = Calendar.current
        let df = DateFormatter()
        df.locale = Locale(identifier: "id_ID")
        df.dateFormat = "d MMM yyyy"

        var buckets: [(key: String, title: String, list: [AgentActivityItem])] = []
        var indexByKey: [String: Int] = [:]

        for item in combinedActivityItems {
            let dayStart = cal.startOfDay(for: item.timestamp)
            let key: String
            let title: String
            if cal.isDateInToday(item.timestamp) {
                key = "today"
                title = "Hari ini"
            } else if cal.isDateInYesterday(item.timestamp) {
                key = "yesterday"
                title = "Kemarin"
            } else {
                key = "\(Int(dayStart.timeIntervalSince1970))"
                title = df.string(from: item.timestamp)
            }
            if let existingIdx = indexByKey[key] {
                buckets[existingIdx].list.append(item)
            } else {
                indexByKey[key] = buckets.count
                buckets.append((key: key, title: title, list: [item]))
            }
        }

        // Pastikan bagian "Hari ini" selalu tampil rapi di atas seperti Muse
        if indexByKey["today"] == nil {
            buckets.insert((key: "today", title: "Hari ini", list: []), at: 0)
        }
        return buckets.map { ActivityDateGroup(id: $0.key, title: $0.title, items: $0.list) }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                personaProfileHeader
                iconTabBar
                Divider()

                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        switch selectedTab {
                        case .activity:
                            activityTabContent
                        case .security:
                            securityTabContent
                        case .devices:
                            devicesTabContent
                        case .history:
                            historyTabContent
                        case .privacy:
                            privacyTabContent
                        }
                    }
                    .frame(maxWidth: 720, alignment: .leading)
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 16)
                    .padding(.top, 14)
                    .padding(.bottom, 32)
                }
            }
            .background(Color(uiColor: .systemBackground))
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if selectedTab == .activity && !store.activityItems.isEmpty {
                        Button {
                            confirmClearLogs = true
                        } label: {
                            Image(systemName: "trash")
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(.secondary)
                        }
                        .accessibilityLabel("Bersihkan log aktivitas")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(.secondary)
                            .frame(width: 30, height: 30)
                            .background(Color.primary.opacity(0.08), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Tutup halaman Aktivitas")
                }
            }
            .sheet(item: $selectedEntry) { entry in
                ActivityEntryDetailSheet(
                    initialEntry: entry,
                    onOpenChat: { chatID in
                        store.selectedTab = .chat
                        store.selectedChatID = chatID
                        selectedEntry = nil
                        dismiss()
                    }
                )
                .environment(store)
            }
            .sheet(isPresented: $showInlineMemorySheet) {
                MemoryView()
                    .environment(store)
            }
            .confirmationDialog(
                "Bersihkan semua log aktivitas tersimpan?",
                isPresented: $confirmClearLogs,
                titleVisibility: .visible
            ) {
                Button("Bersihkan Log Aktivitas", role: .destructive) {
                    store.clearActivityItems()
                }
                Button("Batal", role: .cancel) {}
            }
        }
    }

    // MARK: - 1. Header Profil Persona di Atas (Avatar, Nama, Status Terhubung)

    private var personaProfileHeader: some View {
        let statusInfo = connectionStatusTuple
        return HStack(spacing: 14) {
            ZStack(alignment: .bottomTrailing) {
                if let customImg = PersistenceStore.loadMediaImage(fileName: theme.customAvatarImageFileName) {
                    Image(uiImage: customImg)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 56, height: 56)
                        .clipShape(Circle())
                        .overlay(Circle().stroke(Color.primary.opacity(0.10), lineWidth: 1))
                } else {
                    Text(store.displayEmoji())
                        .font(.system(size: 26))
                        .frame(width: 56, height: 56)
                        .background(Color.primary.opacity(0.07), in: Circle())
                        .overlay(Circle().stroke(Color.primary.opacity(0.10), lineWidth: 0.8))
                }

                Circle()
                    .fill(statusInfo.color)
                    .frame(width: 13, height: 13)
                    .overlay(Circle().stroke(Color(uiColor: .systemBackground), lineWidth: 2.2))
                    .offset(x: 1, y: 1)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(store.displayPersonaName())
                    .font(.title3.weight(.bold))
                    .foregroundStyle(.primary)

                HStack(spacing: 6) {
                    Circle()
                        .fill(statusInfo.color)
                        .frame(width: 6.5, height: 6.5)
                    Text(statusInfo.label)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(statusInfo.color == .green ? .secondary : statusInfo.color)
                    Text("·")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                    Text(store.compactHeaderModelTitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 4)
        }
        .padding(.horizontal, 18)
        .padding(.top, 8)
        .padding(.bottom, 14)
    }

    private var connectionStatusTuple: (label: String, color: Color) {
        if store.isGenerating {
            return ("Terhubung · Bekerja…", store.brandBlueColor)
        }
        if !store.syncService.isOnline {
            return ("Offline", .orange)
        }
        if store.activeProfileNeedsKey {
            return ("Perlu API Key", .orange)
        }
        return ("Terhubung", .green)
    }

    // MARK: - 2. Bar Tab Ikon seperti Muse

    private var iconTabBar: some View {
        HStack(spacing: 4) {
            ForEach(MuseActivityTab.allCases) { tab in
                let isSelected = (selectedTab == tab)
                Button {
                    if selectedTab != tab {
                        selectedTab = tab
                        store.hapticSelection()
                    }
                } label: {
                    VStack(spacing: 6) {
                        Image(systemName: tab.icon)
                            .font(.system(size: 17, weight: isSelected ? .semibold : .regular))
                            .foregroundStyle(isSelected ? .primary : .secondary)
                            .frame(height: 22)

                        Text(tab.title)
                            .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                            .foregroundStyle(isSelected ? .primary : .secondary)
                            .lineLimit(1)

                        Capsule()
                            .fill(isSelected ? Color.primary : Color.clear)
                            .frame(width: 24, height: 2.2)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 6)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(tab.title)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(.horizontal, 12)
    }

    // MARK: - 3. Tab 1: Daftar Aktivitas ("Hari ini", Penalaran, Tool, Browser, Terminal, PC/VM, Jobs)

    @ViewBuilder
    private var activityTabContent: some View {
        // Filter kategori ringkas
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 7) {
                filterPill(title: "Semua", icon: nil, isSelected: filterKind == nil) {
                    filterKind = nil
                }
                ForEach(AgentActivityKind.allCases) { kind in
                    filterPill(
                        title: kind.label,
                        icon: kind.icon,
                        isSelected: filterKind == kind
                    ) {
                        filterKind = (filterKind == kind) ? nil : kind
                    }
                }
            }
        }

        ForEach(groupedActivities) { section in
            VStack(alignment: .leading, spacing: 10) {
                Text(section.title)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 2)

                if section.items.isEmpty {
                    HStack(spacing: 12) {
                        ZStack {
                            Circle()
                                .fill(Color.primary.opacity(0.06))
                                .frame(width: 38, height: 38)
                            Image(systemName: "waveform.path.ecg")
                                .font(.system(size: 15, weight: .medium))
                                .foregroundStyle(.secondary)
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Belum ada aktivitas hari ini")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary)
                            Text("Penalaran AI, langkah tool, operasi browser, terminal, PC/VM, dan jobs tercatat otomatis di sini.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        Color(uiColor: .secondarySystemGroupedBackground),
                        in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                    )
                } else {
                    let visibleSlice = Array(section.items.prefix(maxActivitiesPerSection))
                    LazyVStack(spacing: 0) {
                        ForEach(Array(visibleSlice.enumerated()), id: \.element.id) { idx, item in
                            MuseActivityRow(item: item) {
                                selectedEntry = item
                                store.hapticSelection()
                            }
                            if idx < visibleSlice.count - 1 {
                                Divider()
                                    .padding(.leading, 62)
                            }
                        }
                        if section.items.count > visibleSlice.count {
                            Divider()
                            Button {
                                maxActivitiesPerSection += 120
                                store.hapticSelection()
                            } label: {
                                Text("Tampilkan \(section.items.count - visibleSlice.count) aktivitas lainnya")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(store.brandBlueColor)
                                    .frame(maxWidth: .infinity, minHeight: 42)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .background(
                        Color(uiColor: .secondarySystemGroupedBackground),
                        in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .stroke(Color.primary.opacity(0.06), lineWidth: 0.8)
                    )
                }
            }
        }
    }

    private func filterPill(title: String, icon: String?, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let icon {
                    Image(systemName: icon)
                        .font(.system(size: 11, weight: .semibold))
                }
                Text(title)
                    .font(.caption.weight(.semibold))
            }
            .foregroundStyle(isSelected ? Color(uiColor: .systemBackground) : .primary)
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .background(
                isSelected ? Color.primary : Color(uiColor: .secondarySystemGroupedBackground),
                in: Capsule()
            )
            .overlay(
                Capsule().stroke(Color.primary.opacity(isSelected ? 0 : 0.08), lineWidth: 0.8)
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: - 4. Tab 2: Izin & Keamanan

    private var securityTabContent: some View {
        @Bindable var store = store
        let totalTools = LocalTools.allAvailableSpecs(settings: store.settings).count
        let activeTools = max(totalTools - store.settings.disabledTools.count, 0)

        return VStack(alignment: .leading, spacing: 14) {
            Text("Kontrol Izin & Keamanan Agent")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)

            VStack(spacing: 12) {
                Toggle("Izinkan Eksekusi Tools Agent", isOn: $store.settings.toolsEnabled)
                Divider()
                Toggle("Konfirmasi Sebelum Tool Mutasi", isOn: $store.settings.confirmMutatingTools)
                Divider()
                Toggle("Adblock Native Browser", isOn: $store.settings.browserAdblockEnabled)
                Divider()
                Toggle("Blokir Host Lokal/Privat di Web Fetch", isOn: $store.settings.advanced.blockPrivateHosts)
            }
            .font(.subheadline)
            .tint(store.prominentTint)
            .padding(14)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))

            VStack(spacing: 0) {
                NavigationLink {
                    AgentSettingsView()
                } label: {
                    infoNavRow(
                        icon: "wrench.and.screwdriver",
                        title: "Kelola Izin Per Tool & Iterasi",
                        subtitle: "\(activeTools) dari \(totalTools) tool diizinkan · Maks \(store.settings.maxToolIterations) iterasi"
                    )
                }
                Divider().padding(.leading, 54)
                NavigationLink {
                    FullPermissionSettingsView()
                } label: {
                    infoNavRow(
                        icon: "checkmark.shield",
                        title: "Izin Sistem iOS",
                        subtitle: "Mikrofon, pengenalan suara, kamera, lokasi, kalender, kontak"
                    )
                }
            }
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))

            if !store.mcpServer.auditLogs.isEmpty {
                Text("Log Audit MCP Inbound Terbaru")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)

                VStack(spacing: 0) {
                    ForEach(Array(store.mcpServer.auditLogs.prefix(6).enumerated()), id: \.element.id) { idx, log in
                        HStack(spacing: 10) {
                            Image(systemName: "antenna.radiowaves.left.and.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .frame(width: 28, height: 28)
                                .background(Color.primary.opacity(0.06), in: Circle())
                            VStack(alignment: .leading, spacing: 2) {
                                Text(log.toolName)
                                    .font(.subheadline.weight(.semibold))
                                Text("\(log.source) · \(log.decision) · \(log.durationMs) ms")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(log.timestamp.formatted(date: .omitted, time: .shortened))
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.tertiary)
                        }
                        .padding(12)
                        if idx < min(store.mcpServer.auditLogs.count, 6) - 1 {
                            Divider().padding(.leading, 50)
                        }
                    }
                }
                .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
        }
    }

    // MARK: - 5. Tab 3: Perangkat (iPhone & PC Ubuntu Daemon / VM)

    private var devicesTabContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Perangkat Aktif")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)

            // Perangkat Lokal iPhone
            HStack(spacing: 12) {
                ZStack {
                    Circle()
                        .fill(Color.green.opacity(0.14))
                        .frame(width: 40, height: 40)
                    Image(systemName: "iphone")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(.green)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text("\(UIDevice.current.model) · iOS \(UIDevice.current.systemVersion)")
                        .font(.subheadline.weight(.semibold))
                    Text("Jaringan: \(store.syncService.connectionLabel) · Workspace Sandbox Aktif")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text("Lokal")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.green)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.green.opacity(0.14), in: Capsule())
            }
            .padding(14)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))

            Text("PC Ubuntu & VM Terdaftar (\(store.settings.pcProfiles.count))")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)

            if store.settings.pcProfiles.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Belum ada PC Ubuntu jarak jauh yang dipasangkan.")
                        .font(.subheadline.weight(.medium))
                    Text("Pasang bays-daemon di PC Ubuntu untuk kontrol terminal, container Docker/Incus, cron 24/7, dan fallback Ollama lokal.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button {
                        dismiss()
                        store.selectedTab = .pc
                    } label: {
                        Label("Buka Tab PC·VM", systemImage: "desktopcomputer")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(store.prominentTint)
                    .controlSize(.small)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            } else {
                ForEach(store.settings.pcProfiles) { pc in
                    let isOnline = (store.pcService.onlineByPC[pc.id] == true)
                    let st = store.pcService.statusByPC[pc.id]
                    let ollama = store.pcService.ollamaStatusByPC[pc.id]
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 12) {
                            ZStack {
                                Circle()
                                    .fill((isOnline ? Color.green : Color.secondary).opacity(0.14))
                                    .frame(width: 40, height: 40)
                                Image(systemName: "desktopcomputer")
                                    .font(.system(size: 16, weight: .semibold))
                                    .foregroundStyle(isOnline ? .green : .secondary)
                            }
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(pc.name)
                                        .font(.subheadline.weight(.semibold))
                                    if pc.id == store.settings.activePC?.id {
                                        Text("Utama")
                                            .font(.caption2.weight(.bold))
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(Color.primary.opacity(0.08), in: Capsule())
                                    }
                                }
                                Text("\(pc.host):\(pc.port)")
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button {
                                Task {
                                    refreshingPCID = pc.id
                                    _ = await store.pcService.refreshStatus(for: pc)
                                    refreshingPCID = nil
                                }
                            } label: {
                                if refreshingPCID == pc.id {
                                    ProgressView().controlSize(.small)
                                } else {
                                    Text(isOnline ? "Online" : "Cek")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(isOnline ? .green : .primary)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 5)
                                        .background(Color.primary.opacity(0.07), in: Capsule())
                                }
                            }
                            .buttonStyle(.plain)
                        }

                        if let st {
                            Text("CPU \(String(format: "%.1f", st.cpuPercent))% · RAM \(st.ramUsedMB)/\(st.ramTotalMB) MB · Uptime \(st.uptimeHuman)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        if let ollama, ollama.running {
                            Text("Ollama Lokal Aktif (\(ollama.models.count) model)")
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(.green)
                        }
                    }
                    .padding(14)
                    .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
            }
        }
    }

    // MARK: - 6. Tab 4: Riwayat (Percakapan, Browser, & Statistik Evaluasi)

    private var historyTabContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                metricCard(
                    title: "Percakapan",
                    value: "\(store.chats.count)",
                    icon: "bubble.left.and.bubble.right"
                )
                metricCard(
                    title: "Sukses Tool",
                    value: "\(store.evalService.toolSuccessRatePercent)%",
                    icon: "checkmark.circle"
                )
                metricCard(
                    title: "Log Aktivitas",
                    value: "\(store.activityItems.count)",
                    icon: "waveform.path.ecg"
                )
            }

            Text("Percakapan Terbaru")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)

            if store.chats.isEmpty {
                Text("Belum ada riwayat percakapan tersimpan.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(store.chats.prefix(12).enumerated()), id: \.element.id) { idx, chat in
                        Button {
                            store.selectedTab = .chat
                            store.selectedChatID = chat.id
                            store.hapticSelection()
                            dismiss()
                        } label: {
                            HStack(spacing: 12) {
                                ZStack {
                                    Circle()
                                        .fill(Color.primary.opacity(0.06))
                                        .frame(width: 36, height: 36)
                                    Image(systemName: chat.pinned ? "pin.fill" : "bubble.left")
                                        .font(.system(size: 14, weight: .medium))
                                        .foregroundStyle(.primary)
                                }
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(chat.title)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    Text("\(chat.messages.filter { $0.role == .user || $0.role == .assistant }.count) pesan")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text(chat.updatedAt.formatted(date: .abbreviated, time: .shortened))
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.tertiary)
                            }
                            .padding(12)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        if idx < min(store.chats.count, 12) - 1 {
                            Divider().padding(.leading, 60)
                        }
                    }
                }
                .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }

            if !store.browser.history.isEmpty {
                Text("Kunjungan Browser Terbaru")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)

                VStack(spacing: 0) {
                    ForEach(Array(store.browser.history.prefix(8).enumerated()), id: \.element.id) { idx, visit in
                        Button {
                            dismiss()
                            Task { @MainActor in
                                try? await Task.sleep(nanoseconds: 250_000_000)
                                store.openBrowser(url: visit.urlString)
                            }
                        } label: {
                            HStack(spacing: 12) {
                                ZStack {
                                    Circle()
                                        .fill(store.brandBlueColor.opacity(0.12))
                                        .frame(width: 36, height: 36)
                                    Image(systemName: "globe")
                                        .font(.system(size: 14, weight: .medium))
                                        .foregroundStyle(store.brandBlueColor)
                                }
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(visit.title)
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    Text(visit.urlString)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer()
                                Text(visit.visitedAt.formatted(date: .omitted, time: .shortened))
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.tertiary)
                            }
                            .padding(12)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        if idx < min(store.browser.history.count, 8) - 1 {
                            Divider().padding(.leading, 60)
                        }
                    }
                }
                .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
        }
    }

    // MARK: - 7. Tab 5: Sidik / Privasi & Memori

    private var privacyTabContent: some View {
        @Bindable var store = store
        let currentLevel = store.activeChat.privacyLevel

        return VStack(alignment: .leading, spacing: 14) {
            Text("Mode Privasi Percakapan Aktif")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)

            VStack(spacing: 0) {
                ForEach(Array(PrivacyLevel.allCases.enumerated()), id: \.element.id) { idx, level in
                    let isCurrent = (currentLevel == level)
                    Button {
                        store.setCurrentChatPrivacy(level)
                    } label: {
                        HStack(spacing: 12) {
                            ZStack {
                                Circle()
                                    .fill((level == .secret ? Color.red : store.brandBlueColor).opacity(0.12))
                                    .frame(width: 36, height: 36)
                                Image(systemName: level.icon)
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(level == .secret ? .red : store.brandBlueColor)
                            }
                            VStack(alignment: .leading, spacing: 2) {
                                Text(level.label)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                Text(level.explanation)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .multilineTextAlignment(.leading)
                            }
                            Spacer(minLength: 6)
                            if isCurrent {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(.primary)
                            }
                        }
                        .padding(12)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    if idx < PrivacyLevel.allCases.count - 1 {
                        Divider().padding(.leading, 60)
                    }
                }
            }
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))

            VStack(spacing: 12) {
                Toggle("Prioritaskan Zero-Retention (OVH EU) pada Mode Gratis", isOn: $store.settings.freePrivacyFirst)
                    .font(.subheadline)
                    .tint(store.prominentTint)
            }
            .padding(14)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))

            VStack(spacing: 0) {
                Button {
                    showInlineMemorySheet = true
                    store.hapticSelection()
                } label: {
                    infoNavRow(
                        icon: "brain.head.profile",
                        title: "Memori Sejati 5 Lapis",
                        subtitle: "\(store.memoriesV3.count) item tersimpan lokal · Penyaringan secret otomatis"
                    )
                }
                .buttonStyle(.plain)
                Divider().padding(.leading, 54)
                NavigationLink {
                    SystemHealthView()
                } label: {
                    infoNavRow(
                        icon: "waveform.path.ecg",
                        title: "Health Dashboard & Circuit Breaker",
                        subtitle: "Status semua gateway gratis, API Keychain, & Ollama PC"
                    )
                }
            }
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
    }

    private func metricCard(title: String, value: String, icon: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Image(systemName: icon)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.headline.monospacedDigit())
                .foregroundStyle(.primary)
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func infoNavRow(icon: String, title: String, subtitle: String) -> some View {
        HStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill(Color.primary.opacity(0.06))
                    .frame(width: 34, height: 34)
                Image(systemName: icon)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.primary)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            }
            Spacer()
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .padding(12)
    }
}

// MARK: - Baris Entri Aktivitas Gaya Muse (Ikon Lingkaran, Judul, Ringkasan 1-2 Baris, Jam)

private struct MuseActivityRow: View {
    let item: AgentActivityItem
    let onTap: () -> Void

    private var isWarningState: Bool {
        item.status == "error" || item.status == "denied"
    }

    private var isRunningState: Bool {
        item.status == "running"
    }

    private var circleTint: Color {
        if isWarningState { return .orange }
        return item.kind.tintColor
    }

    var body: some View {
        Button(action: onTap) {
            HStack(alignment: .top, spacing: 12) {
                ZStack(alignment: .bottomTrailing) {
                    Circle()
                        .fill(circleTint.opacity(0.12))
                        .frame(width: 38, height: 38)

                    Image(systemName: item.kind.icon)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(circleTint)

                    if isRunningState {
                        Circle()
                            .fill(ColorHex.color("#0A84FF"))
                            .frame(width: 9, height: 9)
                            .overlay(Circle().stroke(Color(uiColor: .secondarySystemGroupedBackground), lineWidth: 1.8))
                    } else if isWarningState {
                        Circle()
                            .fill(Color.orange)
                            .frame(width: 9, height: 9)
                            .overlay(Circle().stroke(Color(uiColor: .secondarySystemGroupedBackground), lineWidth: 1.8))
                    }
                }
                .padding(.top, 1)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(item.title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)

                        Spacer(minLength: 4)

                        Text(item.timestamp.formatted(date: .omitted, time: .shortened))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.tertiary)
                    }

                    // ronde31-activity-redacted
                    Text(PrivacyGate.redactForDiagnosticExport(item.summary))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 11)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Sheet Detail Aktivitas (Isi Penalaran & Input/Output Tool Lengkap)

private struct ActivityEntryDetailSheet: View {
    let initialEntry: AgentActivityItem
    var onOpenChat: (UUID) -> Void

    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var copiedDetail = false
    @State private var copiedArgs = false
    @State private var revealRawDetail = false
    @State private var selectingPartialText: ShareText? = nil

    /// Ambil versi terbaru secara reaktif bila aktivitas sedang berjalan live
    private var entry: AgentActivityItem {
        store.activityItems.first(where: { $0.id == initialEntry.id }) ?? initialEntry
    }

    private var statusBadge: (text: String, color: Color) {
        switch entry.status {
        case "running": return ("Sedang berjalan", store.brandBlueColor)
        case "error": return ("Error / Perlu Cek", .orange)
        case "denied": return ("Ditolak", .orange)
        default: return ("Selesai", .green)
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    // Kartu metadata atas
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 12) {
                            ZStack {
                                Circle()
                                    .fill(entry.kind.tintColor.opacity(0.14))
                                    .frame(width: 44, height: 44)
                                Image(systemName: entry.kind.icon)
                                    .font(.system(size: 18, weight: .semibold))
                                    .foregroundStyle(entry.kind.tintColor)
                            }

                            VStack(alignment: .leading, spacing: 3) {
                                Text(entry.title)
                                    .font(.headline)
                                    .foregroundStyle(.primary)

                                HStack(spacing: 6) {
                                    Text(entry.kind.label)
                                        .font(.caption2.weight(.semibold))
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 2)
                                        .background(Color.primary.opacity(0.08), in: Capsule())

                                    Text(statusBadge.text)
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(statusBadge.color)
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 2)
                                        .background(statusBadge.color.opacity(0.12), in: Capsule())

                                    if let ms = entry.durationMs {
                                        Text("\(ms) ms")
                                            .font(.caption2.monospacedDigit())
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                            Spacer()
                        }

                        Divider()

                        VStack(alignment: .leading, spacing: 6) {
                            LabeledContent("Waktu", value: entry.timestamp.formatted(date: .abbreviated, time: .standard))
                                .font(.caption)
                            if !entry.modelName.isEmpty {
                                LabeledContent("Model", value: entry.modelName)
                                    .font(.caption)
                            }
                            if let cid = entry.chatID, store.chat(for: cid) != nil {
                                HStack {
                                    Text("Percakapan")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    Spacer()
                                    Button {
                                        onOpenChat(cid)
                                    } label: {
                                        HStack(spacing: 4) {
                                            Text(entry.chatTitle.isEmpty ? "Buka Chat" : entry.chatTitle)
                                                .lineLimit(1)
                                            Image(systemName: "arrow.up.right")
                                        }
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(store.brandBlueColor)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                    .padding(14)
                    .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))

                    Toggle("Tampilkan mentah (bisa berisi rahasia)", isOn: $revealRawDetail)
                        .font(.caption)

                    // Kartu Input / Argumen bila tersedia
                    let cleanArgs = entry.argumentsText.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !cleanArgs.isEmpty && cleanArgs != "{}" {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text("Input / Argumen")
                                    .font(.footnote.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Button {
                                    UIPasteboard.general.string = PrivacyGate.redactForDiagnosticExport(cleanArgs)
                                    copiedArgs = true
                                    store.hapticSuccess()
                                    Task {
                                        try? await Task.sleep(nanoseconds: 1_400_000_000)
                                        copiedArgs = false
                                    }
                                } label: {
                                    Label(copiedArgs ? "Tersalin" : "Salin", systemImage: copiedArgs ? "checkmark" : "doc.on.doc")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(copiedArgs ? .green : .secondary)
                                }
                                .buttonStyle(.plain)
                            }

                            Text(Self.prettyPrintedJSONIfPossible(
                                revealRawDetail ? cleanArgs
                                : PrivacyGate.redactForDiagnosticExport(cleanArgs)))
                                .font(.caption.monospaced())
                                .foregroundStyle(.primary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(12)
                                .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                                .textSelection(.enabled)
                        }
                    }

                    // Isi lengkap Penalaran atau Output Tool
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(entry.kind == .reasoning ? "Isi Penalaran Lengkap" : "Hasil / Output Lengkap")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.secondary)
                            Spacer()
                            HStack(spacing: 14) {
                                Button {
                                    selectingPartialText = ShareText(text: revealRawDetail
                                        ? entry.detailText
                                        : PrivacyGate.redactForDiagnosticExport(entry.detailText))
                                } label: {
                                    Label("Pilih Teks", systemImage: "selection.pin.in.out")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)

                                Button {
                                    UIPasteboard.general.string = PrivacyGate.redactForDiagnosticExport(entry.detailText)
                                    copiedDetail = true
                                    store.hapticSuccess()
                                    Task {
                                        try? await Task.sleep(nanoseconds: 1_400_000_000)
                                        copiedDetail = false
                                    }
                                } label: {
                                    Label(copiedDetail ? "Tersalin" : "Salin", systemImage: copiedDetail ? "checkmark" : "doc.on.doc")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(copiedDetail ? .green : .primary)
                                }
                                .buttonStyle(.plain)
                            }
                        }

                        Text(entry.detailText.isEmpty ? "(kosong)"
                             : revealRawDetail ? entry.detailText
                             : PrivacyGate.redactForDiagnosticExport(entry.detailText))
                            .font(entry.kind == .reasoning ? .callout : .caption.monospaced())
                            .foregroundStyle(.primary)
                            .lineSpacing(3)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(14)
                            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                            .textSelection(.enabled)
                    }
                }
                .padding(16)
            }
            .navigationTitle("Detail \(entry.kind.label)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Selesai") { dismiss() }
                        .fontWeight(.semibold)
                }
            }
            .sheet(item: $selectingPartialText) { item in
                SelectableTextSheet(title: entry.title, text: item.text)
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private static func prettyPrintedJSONIfPossible(_ raw: String) -> String {
        guard let data = raw.data(using: .utf8),
              let obj = try? CappedJSON.parseObject(with: data),
              JSONSerialization.isValidJSONObject(obj),
              let pretty = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]),
              let str = String(data: pretty, encoding: .utf8) else {
            return raw
        }
        return str
    }
}
