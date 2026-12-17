import SwiftUI
import PhotosUI
import UniformTypeIdentifiers
import UIKit

// MARK: - 1. Model Selector Sheet (3 Bagian: Gratis Otomatis, Use Model API, Preset Free-Key)

struct ModelSelectorSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var tabSection = 0
    @State private var editingProfileID: UUID?
    @State private var presetKeyDraft = ""
    @State private var activePresetForInstall: FreeKeyPreset?

    var body: some View {
        @Bindable var store = store
        NavigationStack {
            VStack(spacing: 0) {
                Picker("Kategori Model", selection: $tabSection) {
                    Text("✦ Gratis").tag(0)
                    Text("Use Model API").tag(1)
                    Text("Free-Key").tag(2)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)

                if tabSection == 0 {
                    freeGatewayList
                } else if tabSection == 1 {
                    customAPIList
                } else {
                    freeKeyPresetsList
                }
            }
            .navigationTitle("Pilih Model AI")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    HStack(spacing: 10) {
                        Button {
                            dismiss()
                            Task { @MainActor in
                                try? await Task.sleep(nanoseconds: 280_000_000)
                                store.showVoiceCallSheet = true
                            }
                        } label: {
                            Image(systemName: "phone.fill")
                                .font(.subheadline)
                        }
                        .accessibilityLabel("Panggilan Suara 2-Arah")

                        Button {
                            dismiss()
                            Task { @MainActor in
                                try? await Task.sleep(nanoseconds: 280_000_000)
                                store.showChatModeSheet = true
                            }
                        } label: {
                            Image(systemName: "slider.horizontal.3")
                                .font(.subheadline)
                        }
                        .accessibilityLabel("Mode, Persona & Skills Chat")

                        NavigationLink {
                            SystemHealthView()
                        } label: {
                            Image(systemName: "waveform.path.ecg")
                                .font(.subheadline)
                        }
                        .accessibilityLabel("Health Dashboard")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Selesai") { dismiss() }.fontWeight(.semibold)
                }
            }
            .tint(store.prominentTint)
            .sheet(isPresented: Binding(
                get: { editingProfileID != nil },
                set: { if !$0 { editingProfileID = nil } }
            )) {
                if let pid = editingProfileID {
                    NavigationStack {
                        ProviderEditorView(profileID: pid)
                            .toolbar {
                                ToolbarItem(placement: .topBarTrailing) {
                                    Button("Tutup") { editingProfileID = nil }
                                }
                            }
                    }
                }
            }
            .alert(
                "Pasang \(activePresetForInstall?.name ?? "Preset")",
                isPresented: Binding(
                    get: { activePresetForInstall != nil },
                    set: { if !$0 { activePresetForInstall = nil } }
                )
            ) {
                SecureField("Tempel API key gratis di sini", text: $presetKeyDraft)
                Button("Batal", role: .cancel) {
                    presetKeyDraft = ""
                    activePresetForInstall = nil
                }
                Button("Simpan & Pakai") {
                    if let preset = activePresetForInstall {
                        installFreeKeyPreset(preset, key: presetKeyDraft)
                    }
                    presetKeyDraft = ""
                    activePresetForInstall = nil
                }
            } message: {
                Text("Key disimpan terenkripsi hanya di Keychain iPhone ini.")
            }
        }
    }

    private var freeGatewayList: some View {
        @Bindable var store = store
        return List {
            Section {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Mode Gratis (Otomatis Keyless)")
                            .font(.subheadline.weight(.bold))
                        Text("Langsung jalan tanpa API key • Circuit breaker + fallback TTFT 15 dtk")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if store.isFreeMode {
                        Text("AKTIF")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 9).padding(.vertical, 4)
                            .background(Color.green, in: Capsule())
                    } else {
                        Button("Pakai Gratis") {
                            store.settings.modelMode = "free"
                            store.haptic()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                }

                Toggle("Prioritaskan Zero-Retention (OVH Cloud EU)", isOn: $store.settings.freePrivacyFirst)

                Picker("Pilihan Model Gratis", selection: $store.settings.pinnedFreeModelID) {
                    Text("Otomatis (Ikuti Urutan Terbaik)").tag("")
                    ForEach(store.settings.freeModels.filter(\.enabled)) { cand in
                        Text("\(cand.shortName) (\(cand.providerName))").tag(cand.id)
                    }
                }
            } footer: {
                Text("Catatan privasi jujur: gateway gratis publik (selain OVH Zero-Retention) dapat mencatat prompt untuk peningkatan layanan. Untuk data rahasia, ubah privasi chat ke 🔒 Secret (otomatis memakai Ollama PC / API pribadimu).")
            }

            Section {
                ForEach(Array(store.settings.freeModels.enumerated()), id: \.element.id) { idx, cand in
                    let cool = store.freeRouter.cooldownRemaining(for: cand.id)
                    let latency = store.freeRouter.states[cand.id]?.lastLatencyMs
                    HStack(spacing: 10) {
                        Toggle("", isOn: Binding(
                            get: { cand.enabled },
                            set: { val in
                                store.settings.freeModels[idx].enabled = val
                            }
                        ))
                        .labelsHidden()

                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text("\(idx + 1). \(cand.shortName)")
                                    .font(.subheadline.weight(.semibold))
                                if cand.supportsVision {
                                    Text("Vision").font(.caption2)
                                        .padding(.horizontal, 5).padding(.vertical, 1)
                                        .background(Color.blue.opacity(0.16), in: Capsule())
                                }
                                if cand.isZeroRetention {
                                    Text("ZDR").font(.caption2)
                                        .padding(.horizontal, 5).padding(.vertical, 1)
                                        .background(Color.green.opacity(0.16), in: Capsule())
                                }
                            }
                            Text("\(cand.providerName) · \(cand.model)")
                                .font(.caption2.monospaced())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            if cool > 0 {
                                Text("Cooldown \(cool) dtk")
                                    .font(.caption2).foregroundStyle(.orange)
                            } else if let latency {
                                Text("Sehat · TTFT \(latency) ms")
                                    .font(.caption2).foregroundStyle(.green)
                            }
                        }

                        Spacer()

                        Button {
                            store.settings.modelMode = "free"
                            store.settings.pinnedFreeModelID = cand.id
                            store.settings.freeModels[idx].enabled = true
                            store.haptic()
                        } label: {
                            Image(systemName: store.isFreeMode && store.settings.pinnedFreeModelID == cand.id ? "pin.fill" : "pin")
                                .font(.caption)
                                .foregroundStyle(store.isFreeMode && store.settings.pinnedFreeModelID == cand.id ? store.accentColor : .secondary)
                        }
                        .buttonStyle(.borderless)
                    }
                }
                .onMove { from, to in
                    store.settings.freeModels.move(fromOffsets: from, toOffset: to)
                }

                HStack {
                    Button {
                        Task {
                            var copy = store.settings
                            await store.freeRouter.refreshCatalog(settings: &copy)
                            store.settings = copy
                        }
                    } label: {
                        if store.freeRouter.isRefreshingCatalog {
                            ProgressView()
                        } else {
                            Label(" Segarkan Katalog", systemImage: "arrow.clockwise")
                        }
                    }
                    Spacer()
                    Button("Reset Cooldown") {
                        store.freeRouter.resetAllCooldowns()
                        store.haptic()
                    }
                    .foregroundStyle(.orange)
                }
                .font(.caption.weight(.semibold))

                if let catStatus = store.freeRouter.catalogStatus {
                    Text(catStatus).font(.caption2).foregroundStyle(.secondary)
                }
            } header: {
                HStack {
                    Text("Rantai Fallback (Geser / Edit untuk Urutkan)")
                    Spacer()
                    EditButton().font(.caption)
                }
            }
        }
    }

    private var customAPIList: some View {
        List {
            Section {
                ForEach(store.settings.profiles) { prof in
                    let hasKey = !KeychainStore.load(account: prof.keychainAccount).isEmpty
                    let isSelected = !store.isFreeMode && store.settings.activeProfile.id == prof.id
                    HStack {
                        Button {
                            store.settings.activeProfileID = prof.id
                            store.settings.modelMode = "custom"
                            store.haptic()
                        } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    Text(prof.name).fontWeight(.semibold).foregroundStyle(.primary)
                                    if prof.canHandleSecretChat {
                                        Image(systemName: "lock.shield.fill")
                                            .font(.caption2).foregroundStyle(.green)
                                    }
                                }
                                Text("\(prof.kind.label) · \(prof.model)")
                                    .font(.caption).foregroundStyle(.secondary)
                                Label(
                                    prof.isLocalOrPrivateEndpoint
                                        ? "Endpoint Lokal/Privat"
                                        : (hasKey ? "Siap (Keychain)" : "Perlu API Key"),
                                    systemImage: (prof.isLocalOrPrivateEndpoint || hasKey)
                                        ? "checkmark.circle.fill"
                                        : "key.slash.fill"
                                )
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle((prof.isLocalOrPrivateEndpoint || hasKey) ? .green : .orange)
                            }
                        }
                        .buttonStyle(.plain)

                        Spacer()
                        if isSelected {
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(store.accentColor)
                        }
                        Button {
                            editingProfileID = prof.id
                        } label: {
                            Text("Edit").font(.caption.weight(.semibold))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
            } header: { Text("Profil Use Model API Milikmu") }
            footer: { Text("Ketuk nama profil untuk memakainya, atau tekan Edit untuk mengatur Base URL, API key, fetch /models, dan izin Mode Secret.") }

            Section("Tambah Profil Baru") {
                ForEach(ProviderKind.allCases) { kind in
                    Button {
                        let created = ProviderProfile.preset(kind, name: "\(kind.label) Baru")
                        store.settings.profiles.append(created)
                        editingProfileID = created.id
                    } label: {
                        Label("Tambah \(kind.label)", systemImage: "plus.circle")
                    }
                }
            }
        }
    }

    private var freeKeyPresetsList: some View {
        List {
            Section {
                ForEach(FreeKeyPreset.all) { preset in
                    VStack(alignment: .leading, spacing: 8) {
                        Text(preset.name).font(.headline)
                        Text(preset.subtitle).font(.caption).foregroundStyle(.secondary)
                        Text("Model bawaan: \(preset.defaultModel)")
                            .font(.caption2.monospaced())
                            .foregroundStyle(.tertiary)

                        HStack(spacing: 12) {
                            if let url = URL(string: preset.signupURL) {
                                Link(destination: url) {
                                    Label("1. Ambil Key Gratis", systemImage: "safari")
                                        .font(.caption.weight(.semibold))
                                }
                                .buttonStyle(.bordered)
                            }
                            Button {
                                presetKeyDraft = ""
                                activePresetForInstall = preset
                            } label: {
                                Label("2. Pasang Key", systemImage: "key.fill")
                                    .font(.caption.weight(.semibold))
                            }
                            .buttonStyle(.borderedProminent)
                        }
                        .padding(.top, 2)
                    }
                    .padding(.vertical, 4)
                }
            } header: { Text("Preset Free-Key (Limit Lebih Lega, Tanpa Kartu)") }
            footer: { Text("Bila gateway keyless bersama sedang padat, daftar API key gratis pribadi di salah satu layanan di atas dalam 30 detik.") }
        }
    }

    private func installFreeKeyPreset(_ preset: FreeKeyPreset, key: String) {
        let trimmedKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
        var profile = ProviderProfile(
            name: preset.name,
            kind: preset.kind,
            baseURL: preset.baseURL,
            model: preset.defaultModel,
            allowSecretMode: false
        )
        if let existingIdx = store.settings.profiles.firstIndex(where: { $0.baseURL == preset.baseURL && $0.name == preset.name }) {
            profile = store.settings.profiles[existingIdx]
        } else {
            store.settings.profiles.append(profile)
        }
        if !trimmedKey.isEmpty {
            KeychainStore.save(trimmedKey, account: profile.keychainAccount)
        }
        store.settings.activeProfileID = profile.id
        store.settings.modelMode = "custom"
        store.haptic()
    }
}

// MARK: - 2. Full Custom UI & Theme Studio (ThemeConfig + Tab Bar Custom)

struct HexColorPickerRow: View {
    let title: String
    @Binding var hex: String

    var body: some View {
        HStack(spacing: 10) {
            Text(title)
            Spacer()
            TextField("#RRGGBB", text: $hex)
                .font(.caption.monospaced())
                .autocapitalization(.allCharacters)
                .autocorrectionDisabled()
                .multilineTextAlignment(.trailing)
                .frame(width: 86)
                .padding(.horizontal, 6).padding(.vertical, 4)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))

            ColorPicker("", selection: Binding(
                get: { ColorHex.color(hex) },
                set: { newCol in hex = ColorHex.toHex(newCol) }
            ), supportsOpacity: false)
            .labelsHidden()
        }
    }
}

struct ThemeStudioView: View {
    @Environment(AppStore.self) private var store
    @State private var newPresetName = ""
    @State private var wallpaperPickerItem: PhotosPickerItem?
    @State private var avatarPickerItem: PhotosPickerItem?
    @State private var exportThemeFile: ExportFile?
    @State private var showImportTheme = false
    @State private var statusNote: String?

    var body: some View {
        @Bindable var store = store
        let theme = store.settings.theme

        Form {
            // Live Preview Nyata
            Section("Pratinjau Live") {
                themeLivePreview(theme: theme)
                    .listRowInsets(EdgeInsets())
            }

            // Preset Tema (6 Bawaan + Custom + Impor/Ekspor/Reset)
            Section("Preset Tema (6 Bawaan + Custom)") {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(ThemeConfig.builtInPresets) { preset in
                            Button {
                                store.settings.theme = preset.theme
                                if preset.theme.useCustomColors {
                                    store.settings.accentName = "custom"
                                } else {
                                    store.settings.accentName = "white"
                                }
                                store.haptic()
                            } label: {
                                VStack(spacing: 4) {
                                    Circle()
                                        .fill(ColorHex.color(preset.theme.accentHex))
                                        .frame(width: 28, height: 28)
                                        .overlay(
                                            Circle().stroke(Color.primary.opacity(0.22), lineWidth: 1)
                                        )
                                    Text(preset.name)
                                        .font(.caption2.weight(.semibold))
                                        .lineLimit(1)
                                }
                                .padding(.horizontal, 10).padding(.vertical, 8)
                                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 4)
                }

                if !store.settings.savedThemes.isEmpty {
                    ForEach(store.settings.savedThemes) { saved in
                        HStack {
                            Circle().fill(ColorHex.color(saved.theme.accentHex)).frame(width: 16, height: 16)
                            Text(saved.name)
                            Spacer()
                            Button("Pakai") {
                                store.settings.theme = saved.theme
                                store.haptic()
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }
                    .onDelete { offsets in
                        store.settings.savedThemes.remove(atOffsets: offsets)
                    }
                }

                HStack {
                    TextField("Nama tema buatanmu…", text: $newPresetName)
                    Button("Simpan") {
                        let clean = newPresetName.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !clean.isEmpty else { return }
                        store.settings.savedThemes.append(SavedThemePreset(name: clean, theme: store.settings.theme))
                        newPresetName = ""
                        statusNote = "Tema '\(clean)' disimpan."
                    }
                    .disabled(newPresetName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                HStack {
                    Button {
                        if let data = try? JSONEncoder().encode(store.settings.theme) {
                            let url = FileManager.default.temporaryDirectory.appendingPathComponent("bays-ai-theme.json")
                            try? data.write(to: url)
                            exportThemeFile = ExportFile(url: url)
                        }
                    } label: { Label("Ekspor JSON", systemImage: "square.and.arrow.up") }

                    Spacer()

                    Button {
                        showImportTheme = true
                    } label: { Label("Impor JSON", systemImage: "square.and.arrow.down") }

                    Spacer()

                    Button(role: .destructive) {
                        store.settings.theme = ThemeConfig()
                        statusNote = "Tema direset ke bawaan."
                    } label: { Text("Reset") }
                }
                .font(.caption.weight(.semibold))

                if let statusNote {
                    Text(statusNote).font(.caption2).foregroundStyle(.secondary)
                }
            }

            // Warna Hex Custom
            Section("Palet Warna Hex Custom") {
                Toggle("Aktifkan Palet Warna Hex Custom", isOn: $store.settings.theme.useCustomColors)
                HexColorPickerRow(title: "Warna Aksen", hex: $store.settings.theme.accentHex)
                if store.settings.theme.useCustomColors {
                    HexColorPickerRow(title: "Background Utama", hex: $store.settings.theme.backgroundHex)
                    HexColorPickerRow(title: "Surface / Composer", hex: $store.settings.theme.surfaceHex)
                    HexColorPickerRow(title: "Bubble User", hex: $store.settings.theme.userBubbleHex)
                    HexColorPickerRow(title: "Bubble Asisten", hex: $store.settings.theme.assistantBubbleHex)
                    HexColorPickerRow(title: "Teks Utama", hex: $store.settings.theme.textHex)
                    HexColorPickerRow(title: "Teks Sekunder / Muted", hex: $store.settings.theme.mutedTextHex)
                    Toggle("Kontras Teks Otomatis (Anti Gelap-di-Gelap)", isOn: $store.settings.theme.autoContrastText)
                }
            }

            // Background Solid / Gradien / Wallpaper Foto
            Section("Latar Chat (Solid / Gradien / Wallpaper Foto)") {
                Picker("Mode Latar", selection: $store.settings.theme.backgroundMode) {
                    Text("Solid").tag("solid")
                    Text("Gradien").tag("gradient")
                    Text("Wallpaper Foto").tag("wallpaper")
                }
                .pickerStyle(.segmented)

                if store.settings.theme.backgroundMode == "gradient" {
                    HexColorPickerRow(title: "Gradien Awal", hex: $store.settings.theme.gradientStartHex)
                    HexColorPickerRow(title: "Gradien Akhir", hex: $store.settings.theme.gradientEndHex)
                    VStack(alignment: .leading) {
                        HStack {
                            Text("Sudut Gradien")
                            Spacer()
                            Text("\(Int(store.settings.theme.gradientAngle))°").foregroundStyle(.secondary)
                        }
                        Slider(value: $store.settings.theme.gradientAngle, in: 0...360, step: 15)
                    }
                } else if store.settings.theme.backgroundMode == "wallpaper" {
                    PhotosPicker(selection: $wallpaperPickerItem, matching: .images) {
                        Label(store.settings.theme.wallpaperFileName.isEmpty ? "Pilih Foto Wallpaper" : "Ganti Foto Wallpaper",
                              systemImage: "photo.on.rectangle")
                    }
                    VStack(alignment: .leading) {
                        HStack {
                            Text("Blur Wallpaper")
                            Spacer()
                            Text(String(format: "%.1f", store.settings.theme.wallpaperBlur)).foregroundStyle(.secondary)
                        }
                        Slider(value: $store.settings.theme.wallpaperBlur, in: 0...24, step: 1)
                    }
                    VStack(alignment: .leading) {
                        HStack {
                            Text("Redupkan (Dim Overlay)")
                            Spacer()
                            Text(String(format: "%.0f%%", store.settings.theme.wallpaperDim * 100)).foregroundStyle(.secondary)
                        }
                        Slider(value: $store.settings.theme.wallpaperDim, in: 0...0.88, step: 0.04)
                    }
                }
            }

            // Tipografi
            Section("Font & Tipografi") {
                Picker("Keluarga Font", selection: $store.settings.theme.fontFamily) {
                    Text("System (SF)").tag("system")
                    Text("Rounded").tag("rounded")
                    Text("Serif").tag("serif")
                    Text("Monospace").tag("mono")
                }
                Picker("Ketebalan (Weight)", selection: $store.settings.theme.fontWeight) {
                    Text("Regular").tag("regular")
                    Text("Medium").tag("medium")
                    Text("Semibold").tag("semibold")
                }
                VStack(alignment: .leading) {
                    HStack {
                        Text("Ukuran Font Dasar")
                        Spacer()
                        Text("\(Int(store.settings.theme.fontSize)) pt").foregroundStyle(.secondary)
                    }
                    Slider(value: $store.settings.theme.fontSize, in: 12...24, step: 1)
                }
                VStack(alignment: .leading) {
                    HStack {
                        Text("Spasi Antarbaris")
                        Spacer()
                        Text(String(format: "%.1f pt", store.settings.theme.lineSpacing)).foregroundStyle(.secondary)
                    }
                    Slider(value: $store.settings.theme.lineSpacing, in: 0...12, step: 1)
                }
            }

            // Bubble, Composer, Toolbar & Persona Custom
            Section("Geometri Bubble, Composer & Persona") {
                Picker("Gaya Pesan Asisten", selection: $store.settings.theme.assistantStyle) {
                    Text("Flat (Penuh ala Muse)").tag("flat")
                    Text("Bubble Kartu").tag("bubble")
                }
                VStack(alignment: .leading) {
                    HStack {
                        Text("Corner Radius Bubble")
                        Spacer()
                        Text("\(Int(store.settings.theme.bubbleCornerRadius)) pt").foregroundStyle(.secondary)
                    }
                    Slider(value: $store.settings.theme.bubbleCornerRadius, in: 2...28, step: 1)
                }
                VStack(alignment: .leading) {
                    HStack {
                        Text("Lebar Maks Bubble User")
                        Spacer()
                        Text("\(Int(store.settings.theme.bubbleMaxWidthPercent))%").foregroundStyle(.secondary)
                    }
                    Slider(value: $store.settings.theme.bubbleMaxWidthPercent, in: 65...100, step: 5)
                }
                Picker("Kerapatan Thread", selection: $store.settings.theme.density) {
                    Text("Rapat").tag("compact")
                    Text("Normal").tag("normal")
                    Text("Lega").tag("relaxed")
                }
                Picker("Gaya Composer", selection: $store.settings.theme.composerStyle) {
                    Text("Floating (Melayang)").tag("floating")
                    Text("Docked (Menempel Bawah)").tag("docked")
                }
                VStack(alignment: .leading) {
                    HStack {
                        Text("Corner Radius Composer")
                        Spacer()
                        Text("\(Int(store.settings.theme.composerCornerRadius)) pt").foregroundStyle(.secondary)
                    }
                    Slider(value: $store.settings.theme.composerCornerRadius, in: 6...30, step: 2)
                }
                TextField("Nama Tampil Persona Custom (opsional)", text: $store.settings.theme.customPersonaName)
                TextField("Emoji Avatar Custom (opsional)", text: $store.settings.theme.customAvatarEmoji)
                PhotosPicker(selection: $avatarPickerItem, matching: .images) {
                    Label(store.settings.theme.customAvatarImageFileName.isEmpty ? "Pilih Foto Avatar Custom" : "Ganti Foto Avatar Custom",
                          systemImage: "person.crop.circle.badge.plus")
                }
                if !store.settings.theme.customAvatarImageFileName.isEmpty {
                    Button("Hapus Foto Avatar Custom", role: .destructive) {
                        store.settings.theme.customAvatarImageFileName = ""
                    }
                    .font(.caption)
                }
            }

            // Toggle Elemen UI & Feel
            Section("Elemen UI, Animasi, Haptic & Suara") {
                Toggle("Tampilkan Saran Prompt (Empty State)", isOn: $store.settings.theme.showSuggestionChips)
                Toggle("Tampilkan Action Bar Pesan (Copy/TTS/Rating)", isOn: $store.settings.theme.showActionBar)
                Toggle("Tampilkan Jam Pesan (Timestamp)", isOn: $store.settings.theme.showTimestamps)
                Button {
                    store.showActivitySheet = true
                } label: {
                    HStack {
                        Text("Penalaran & Langkah Tool")
                            .foregroundStyle(.primary)
                        Spacer()
                        Label("Halaman Aktivitas", systemImage: "waveform.path.ecg")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Toggle("Tampilkan Badge Model di Jawaban", isOn: $store.settings.theme.showModelBadge)
                Toggle("Mini-Avatar Animatif 60fps di Header Chat", isOn: $store.settings.avatarConfig.showInChatHeader)
                Toggle("Animasi UI Aktif", isOn: $store.settings.theme.animationsEnabled)
                Toggle("Getaran Haptic", isOn: $store.settings.theme.hapticsEnabled)
                Toggle("Efek Suara Kirim / Terima", isOn: $store.settings.theme.soundEffectsEnabled)
            }

            // Nav Bar Bawah iOS 27++ Liquid Glass
            Section {
                NavigationLink {
                    NavBarSettingsView()
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "capsule.portrait.bottomhalf.filled")
                            .font(.title3)
                            .foregroundStyle(ColorHex.color(store.settings.navBar.activeColorHex))
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Nav Bar Bawah (iOS 27 Liquid Glass)")
                                .font(.subheadline.weight(.semibold))
                            Text("4 tab (Chat, Terminal, PC·VM, Atur) · Ukuran, blur kaca, warna aktif, radius, preset & preview")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            } header: {
                Text("Nav Bar Liquid Glass")
            }
        }
        .navigationTitle("Studio Tema & UI")
        .baysScrollBottomInset()
        .onChange(of: wallpaperPickerItem) { _, item in
            Task { await savePickedMedia(item: item, targetName: "theme_wallpaper.jpg", isWallpaper: true) }
        }
        .onChange(of: avatarPickerItem) { _, item in
            Task { await savePickedMedia(item: item, targetName: "custom_avatar.jpg", isWallpaper: false) }
        }
        .sheet(item: $exportThemeFile) { file in ShareSheet(items: [file.url]) }
        .fileImporter(isPresented: $showImportTheme, allowedContentTypes: [.json]) { res in
            guard case .success(let url) = res else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            if let data = try? Data(contentsOf: url),
               let imported = try? JSONDecoder().decode(ThemeConfig.self, from: data) {
                store.settings.theme = imported
                statusNote = "✅ Tema JSON berhasil diimpor."
            } else {
                statusNote = "⚠️ File JSON bukan ThemeConfig valid."
            }
        }
    }

    @ViewBuilder
    private func themeLivePreview(theme: ThemeConfig) -> some View {
        let userTextCol = theme.useCustomColors
            ? ColorHex.readableTextColor(on: theme.userBubbleHex, preferredHex: theme.textHex, autoContrast: theme.autoContrastText)
            : Color.primary
        let asstTextCol = theme.useCustomColors
            ? ColorHex.readableTextColor(on: theme.assistantStyle == "bubble" ? theme.assistantBubbleHex : theme.backgroundHex,
                                         preferredHex: theme.textHex, autoContrast: theme.autoContrastText)
            : Color.primary

        ZStack {
            if theme.backgroundMode == "gradient" {
                LinearGradient(
                    colors: [ColorHex.color(theme.gradientStartHex), ColorHex.color(theme.gradientEndHex)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            } else if theme.backgroundMode == "wallpaper",
                      let uiImg = PersistenceStore.loadMediaImage(fileName: theme.wallpaperFileName) {
                Image(uiImage: uiImg)
                    .resizable()
                    .scaledToFill()
                    .blur(radius: theme.wallpaperBlur)
                    .overlay(Color.black.opacity(theme.wallpaperDim))
                    .clipped()
            } else if theme.useCustomColors {
                ColorHex.color(theme.backgroundHex)
            } else {
                Color(uiColor: .secondarySystemBackground)
            }

            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Spacer()
                    Text("Halo bays.Ai! Uji tampilan bubble custom.")
                        .font(.system(size: theme.fontSize, weight: theme.swiftUIFontWeight, design: theme.fontDesign))
                        .lineSpacing(theme.lineSpacing)
                        .foregroundStyle(userTextCol)
                        .padding(.horizontal, 14).padding(.vertical, 9)
                        .background(
                            theme.useCustomColors
                                ? ColorHex.color(theme.userBubbleHex)
                                : Color(uiColor: .secondarySystemGroupedBackground),
                            in: RoundedRectangle(cornerRadius: theme.bubbleCornerRadius, style: .continuous)
                        )
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("\(store.displayEmoji()) \(store.displayPersonaName())")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(theme.useCustomColors ? ColorHex.color(theme.mutedTextHex) : .secondary)

                    Text("Siap, Bayu! Semua warna hex, font, radius, dan latar langsung berubah nyata.")
                        .font(.system(size: theme.fontSize, weight: theme.swiftUIFontWeight, design: theme.fontDesign))
                        .lineSpacing(theme.lineSpacing)
                        .foregroundStyle(asstTextCol)
                        .padding(theme.assistantStyle == "bubble" ? 11 : 0)
                        .background(
                            theme.assistantStyle == "bubble"
                                ? (theme.useCustomColors ? ColorHex.color(theme.assistantBubbleHex) : Color.primary.opacity(0.07))
                                : Color.clear,
                            in: RoundedRectangle(cornerRadius: theme.bubbleCornerRadius, style: .continuous)
                        )
                }
            }
            .padding(16)
        }
        .frame(minHeight: 160)
        .clipped()
    }

    private func savePickedMedia(item: PhotosPickerItem?, targetName: String, isWallpaper: Bool) async {
        guard let item, let data = try? await item.loadTransferable(type: Data.self),
              let img = UIImage(data: data),
              let jpg = img.jpegData(compressionQuality: 0.82),
              let saved = PersistenceStore.saveMediaImage(jpg, fileName: targetName) else { return }
        if isWallpaper {
            store.settings.theme.wallpaperFileName = saved
            store.settings.theme.backgroundMode = "wallpaper"
        } else {
            store.settings.theme.customAvatarImageFileName = saved
        }
    }
}

// MARK: - 3. Skills Default + Custom Manager

struct SkillsSettingsView: View {
    @Environment(AppStore.self) private var store
    @State private var exportFile: ExportFile?
    @State private var showImporter = false
    @State private var statusMsg: String?

    var body: some View {
        List {
            Section {
                ForEach(store.settings.skills) { skill in
                    let isActive = store.activeSkills().contains(where: { $0.id == skill.id })
                    NavigationLink {
                        SkillEditorView(skillID: skill.id)
                    } label: {
                        HStack(spacing: 10) {
                            Text(skill.emoji).font(.title3)
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(skill.name).fontWeight(.semibold)
                                    if skill.isBuiltIn {
                                        Text("Bawaan").font(.caption2)
                                            .padding(.horizontal, 6).padding(.vertical, 1)
                                            .background(Color.primary.opacity(0.08), in: Capsule())
                                    }
                                }
                                Text(skill.summary.isEmpty ? skill.instruction : skill.summary)
                                    .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                            }
                            Spacer()
                            Button {
                                store.toggleSkillForCurrentChat(skill.id)
                            } label: {
                                Image(systemName: isActive ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(isActive ? store.accentColor : .secondary)
                                    .font(.title3)
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                    .swipeActions {
                        Button(role: .destructive) {
                            store.settings.skills.removeAll { $0.id == skill.id }
                            store.settings.activeSkillIDs.removeAll { $0 == skill.id }
                        } label: { Text("Hapus") }
                    }
                }
            } header: { Text("Daftar Skill (Ketuk Lingkaran untuk Aktifkan di Chat)") }
            footer: { Text("Skill aktif menyuntikkan paket instruksi khusus ke system prompt dan opsional membatasi tool.") }

            Section("Kelola & Cadangan Skill") {
                Button {
                    let created = AgentSkill(
                        name: "Skill Baru",
                        emoji: "⚡️",
                        summary: "Paket instruksi custom",
                        instruction: "[SKILL CUSTOM]\nTulis instruksi khusus untuk agent di sini."
                    )
                    store.settings.skills.append(created)
                } label: { Label("Buat Skill Custom Baru", systemImage: "plus.circle.fill") }

                Button {
                    if let data = try? JSONEncoder().encode(store.settings.skills) {
                        let url = FileManager.default.temporaryDirectory.appendingPathComponent("bays-skills.json")
                        try? data.write(to: url)
                        exportFile = ExportFile(url: url)
                    }
                } label: { Label("Ekspor Semua Skill (JSON)", systemImage: "square.and.arrow.up") }

                Button { showImporter = true } label: {
                    Label("Impor Skill (JSON)", systemImage: "square.and.arrow.down")
                }

                Button {
                    let existingIDs = Set(store.settings.skills.map(\.id))
                    for def in AgentSkill.defaults where !existingIDs.contains(def.id) {
                        store.settings.skills.append(def)
                    }
                    statusMsg = "8 skill bawaan dipastikan lengkap."
                } label: { Label("Pulihkan 8 Skill Bawaan", systemImage: "arrow.counterclockwise") }

                if let statusMsg {
                    Text(statusMsg).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("Skills Agent")
        .baysScrollBottomInset()
        .sheet(item: $exportFile) { f in ShareSheet(items: [f.url]) }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.json]) { res in
            guard case .success(let url) = res else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            guard let data = try? Data(contentsOf: url) else { return }
            if let arr = try? JSONDecoder().decode([AgentSkill].self, from: data) {
                var added = 0
                for s in arr where !store.settings.skills.contains(where: { $0.name == s.name }) {
                    store.settings.skills.append(s)
                    added += 1
                }
                statusMsg = "Berhasil mengimpor \(added) skill baru."
            } else if let single = try? JSONDecoder().decode(AgentSkill.self, from: data) {
                store.settings.skills.append(single)
                statusMsg = "Skill '\(single.name)' berhasil diimpor."
            } else {
                statusMsg = "Format JSON skill tidak dikenali."
            }
        }
    }
}

struct SkillEditorView: View {
    let skillID: UUID
    @Environment(AppStore.self) private var store

    private func binding<T>(_ kp: WritableKeyPath<AgentSkill, T>, fallback: T) -> Binding<T> {
        Binding(
            get: { store.settings.skills.first(where: { $0.id == skillID })?[keyPath: kp] ?? fallback },
            set: { val in
                if let i = store.settings.skills.firstIndex(where: { $0.id == skillID }) {
                    store.settings.skills[i][keyPath: kp] = val
                }
            }
        )
    }

    var body: some View {
        let allTools = LocalTools.allAvailableSpecs(settings: store.settings)
        Form {
            Section("Identitas Skill") {
                HStack {
                    TextField("Emoji", text: binding(\.emoji, fallback: "⚡️"))
                        .frame(width: 54).multilineTextAlignment(.center)
                    TextField("Nama Skill", text: binding(\.name, fallback: ""))
                }
                TextField("Ringkasan singkat", text: binding(\.summary, fallback: ""))
            }
            Section("Instruksi System Skill") {
                TextEditor(text: binding(\.instruction, fallback: ""))
                    .frame(minHeight: 180)
                    .font(.callout)
            }
            Section {
                Toggle("Batasi hanya tool yang dicentang di bawah", isOn: binding(\.restrictTools, fallback: false))
                ForEach(allTools) { tool in
                    let allowed = store.settings.skills.first(where: { $0.id == skillID })?.allowedTools ?? []
                    Toggle(tool.label, isOn: Binding(
                        get: { allowed.contains(tool.name) },
                        set: { on in
                            guard let idx = store.settings.skills.firstIndex(where: { $0.id == skillID }) else { return }
                            if on {
                                if !store.settings.skills[idx].allowedTools.contains(tool.name) {
                                    store.settings.skills[idx].allowedTools.append(tool.name)
                                }
                            } else {
                                store.settings.skills[idx].allowedTools.removeAll { $0 == tool.name }
                            }
                        }
                    ))
                    .font(.callout)
                }
            } header: { Text("Daftar Tool Terkait") }
        }
        .navigationTitle("Edit Skill")
    }
}

// MARK: - 4. Custom JS Tools Manager & In-App Editor + Tester

struct JSToolsSettingsView: View {
    @Environment(AppStore.self) private var store
    @State private var exportFile: ExportFile?
    @State private var showImporter = false
    @State private var statusMsg: String?

    var body: some View {
        List {
            Section {
                ForEach(store.settings.customJSTools) { tool in
                    NavigationLink {
                        JSToolEditorView(toolID: tool.id)
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(tool.label).fontWeight(.semibold)
                                Text(tool.sanitizedName).font(.caption2.monospaced()).foregroundStyle(store.accentColor)
                                Text(tool.description).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                            }
                            Spacer()
                            Toggle("", isOn: Binding(
                                get: { tool.enabled },
                                set: { on in
                                    if let i = store.settings.customJSTools.firstIndex(where: { $0.id == tool.id }) {
                                        store.settings.customJSTools[i].enabled = on
                                    }
                                }
                            ))
                            .labelsHidden()
                        }
                    }
                    .swipeActions {
                        Button(role: .destructive) {
                            store.settings.customJSTools.removeAll { $0.id == tool.id }
                        } label: { Text("Hapus") }
                    }
                }
            } header: { Text("Custom JavaScript Tools (JavaScriptCore)") }
            footer: { Text("Setiap tool aktif otomatis terdaftar ke Tool Registry Agent. Kode JS punya akses ke args, fs.*, http.get/post, crypto.sha256/base64Encode, dan console.log.") }

            Section("Tambah & Impor/Ekspor") {
                Button {
                    let created = CustomJSTool(
                        name: "tool_baru_\(store.settings.customJSTools.count + 1)",
                        label: "Tool JS Baru",
                        description: "Jelaskan kapan agent harus memanggil tool ini.",
                        parameters: [JSToolParam(name: "input", type: "string", description: "Input teks", required: true)],
                        code: """
                        const val = String(args.input || "");
                        console.log("Memproses:", val);
                        return { length: val.length, upper: val.toUpperCase() };
                        """
                    )
                    store.settings.customJSTools.append(created)
                } label: { Label("Buat Tool JavaScript Baru", systemImage: "plus.circle.fill") }

                Button {
                    if let data = try? JSONEncoder().encode(store.settings.customJSTools) {
                        let url = FileManager.default.temporaryDirectory.appendingPathComponent("bays-jstools.json")
                        try? data.write(to: url)
                        exportFile = ExportFile(url: url)
                    }
                } label: { Label("Ekspor Semua Tool JS (JSON)", systemImage: "square.and.arrow.up") }

                Button { showImporter = true } label: {
                    Label("Impor Tool JS (JSON)", systemImage: "square.and.arrow.down")
                }

                if let statusMsg {
                    Text(statusMsg).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("Custom JS Tools")
        .baysScrollBottomInset()
        .sheet(item: $exportFile) { f in ShareSheet(items: [f.url]) }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.json]) { res in
            guard case .success(let url) = res else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            guard let data = try? Data(contentsOf: url) else { return }
            if let arr = try? JSONDecoder().decode([CustomJSTool].self, from: data) {
                store.settings.customJSTools.append(contentsOf: arr)
                statusMsg = "Berhasil mengimpor \(arr.count) tool JS."
            } else if let single = try? JSONDecoder().decode(CustomJSTool.self, from: data) {
                store.settings.customJSTools.append(single)
                statusMsg = "Tool '\(single.label)' diimpor."
            } else {
                statusMsg = "File JSON bukan CustomJSTool valid."
            }
        }
    }
}

struct JSToolEditorView: View {
    let toolID: UUID
    @Environment(AppStore.self) private var store
    @State private var testArgsJSON = #"{"text":"Halo bays.Ai"}"#
    @State private var testOutput: String?
    @State private var testing = false

    private var index: Int? {
        store.settings.customJSTools.firstIndex(where: { $0.id == toolID })
    }

    private func binding<T>(_ kp: WritableKeyPath<CustomJSTool, T>, fallback: T) -> Binding<T> {
        Binding(
            get: { store.settings.customJSTools.first(where: { $0.id == toolID })?[keyPath: kp] ?? fallback },
            set: { val in
                if let i = index { store.settings.customJSTools[i][keyPath: kp] = val }
            }
        )
    }

    var body: some View {
        Form {
            if let i = index {
                let current = store.settings.customJSTools[i]
                Section("Definisi Tool") {
                    TextField("Nama fungsi (snake_case)", text: binding(\.name, fallback: ""))
                        .autocapitalization(.none).autocorrectionDisabled()
                        .font(.callout.monospaced())
                    Text("Nama terdaftar ke LLM: \(current.sanitizedName)")
                        .font(.caption2.monospaced()).foregroundStyle(.secondary)
                    TextField("Label tampilan", text: binding(\.label, fallback: ""))
                    TextField("Deskripsi untuk AI", text: binding(\.description, fallback: ""), axis: .vertical)
                    Toggle("Aktif", isOn: binding(\.enabled, fallback: true))
                    Toggle("Wajib konfirmasi user sebelum eksekusi", isOn: binding(\.requireConfirmation, fallback: true))
                    Stepper("Timeout watchdog: \(Int(current.timeoutSeconds)) dtk",
                            value: binding(\.timeoutSeconds, fallback: 8), in: 1...30)
                }

                Section("Parameter Input (`args.<nama>`)") {
                    ForEach(current.parameters) { param in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                TextField("Nama param", text: Binding(
                                    get: { param.name },
                                    set: { v in updateParam(param.id) { $0.name = v } }
                                ))
                                .autocapitalization(.none).autocorrectionDisabled()
                                .font(.callout.monospaced())

                                Picker("", selection: Binding(
                                    get: { param.type },
                                    set: { v in updateParam(param.id) { $0.type = v } }
                                )) {
                                    Text("string").tag("string")
                                    Text("number").tag("number")
                                    Text("boolean").tag("boolean")
                                }
                                .labelsHidden()
                            }
                            HStack {
                                TextField("Deskripsi parameter", text: Binding(
                                    get: { param.description },
                                    set: { v in updateParam(param.id) { $0.description = v } }
                                ))
                                .font(.caption)
                                Toggle("Wajib", isOn: Binding(
                                    get: { param.required },
                                    set: { v in updateParam(param.id) { $0.required = v } }
                                ))
                                .font(.caption)
                            }
                        }
                    }
                    .onDelete { offsets in
                        if let idx = index {
                            store.settings.customJSTools[idx].parameters.remove(atOffsets: offsets)
                        }
                    }

                    Button {
                        if let idx = index {
                            store.settings.customJSTools[idx].parameters.append(
                                JSToolParam(name: "arg\(current.parameters.count + 1)", type: "string", description: "", required: true)
                            )
                        }
                    } label: { Label("Tambah Parameter", systemImage: "plus.circle") }
                }

                Section {
                    TextEditor(text: binding(\.code, fallback: ""))
                        .frame(minHeight: 200)
                        .font(.system(size: 13, design: .monospaced))
                        .autocapitalization(.none)
                        .autocorrectionDisabled()
                } header: { Text("Kode JavaScript") }
                footer: { Text("Tersedia: args, fs.list/read/write/append/exists/mkdir/remove, http.get/post/getJSON, crypto.sha256/base64Encode/base64Decode/uuid, console.log. Akhiri dengan return nilai/objek.") }

                Section("Uji Coba Eksekusi Langsung") {
                    TextField("Argumen JSON uji", text: $testArgsJSON, axis: .vertical)
                        .font(.caption.monospaced())
                        .autocapitalization(.none).autocorrectionDisabled()
                    Button {
                        Task { await runTest(tool: current) }
                    } label: {
                        if testing { ProgressView() }
                        else { Label("Jalankan Tes Sekarang", systemImage: "play.fill") }
                    }
                    .disabled(testing)

                    if let testOutput {
                        Text(testOutput)
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                    }
                }
            }
        }
        .navigationTitle("Edit Tool JS")
    }

    private func updateParam(_ pid: UUID, _ mutate: (inout JSToolParam) -> Void) {
        guard let idx = index,
              let pIdx = store.settings.customJSTools[idx].parameters.firstIndex(where: { $0.id == pid }) else { return }
        var copy = store.settings.customJSTools[idx].parameters[pIdx]
        mutate(&copy)
        store.settings.customJSTools[idx].parameters[pIdx] = copy
    }

    private func runTest(tool: CustomJSTool) async {
        testing = true
        let res = await JSRuntimeEngine.shared.evaluateIsolated(
            code: tool.code,
            argumentsJSON: testArgsJSON,
            timeoutSeconds: tool.timeoutSeconds,
            outputLimit: store.settings.toolOutputLimit,
            blockPrivateHosts: store.settings.advanced.blockPrivateHosts,
            maxFetchKB: store.settings.advanced.maxFetchKB
        )
        testOutput = (res.isError ? "⚠️ Error:\n" : "✅ Hasil:\n") + res.output
        testing = false
    }
}

// MARK: - 5. MCP Inbound Server (Dikontrol AI Lain: OpenCode / Claude / Relay)

struct MCPServerSettingsView: View {
    @Environment(AppStore.self) private var store
    @State private var showToken = false
    @State private var copiedBanner: String?

    private var mcp: MCPServerService { store.mcpServer }

    var body: some View {
        @Bindable var store = store
        let token = mcp.ensureToken()

        Form {
            Section {
                Toggle("Aktifkan MCP Server Lokal di iPhone", isOn: Binding(
                    get: { store.settings.mcpServer.enabled },
                    set: { on in
                        store.settings.mcpServer.enabled = on
                        mcp.applyConfig(store.settings.mcpServer)
                    }
                ))
                HStack {
                    Circle()
                        .fill(mcp.isListening ? Color.green : Color.secondary)
                        .frame(width: 9, height: 9)
                    Text(mcp.serverStatusText).font(.caption)
                }
                NumberInputRow(label: "Port TCP Lokal", unit: "", value: $store.settings.mcpServer.port, range: 1024...65535)
                    .onChange(of: store.settings.mcpServer.port) { _, _ in
                        if store.settings.mcpServer.enabled { mcp.applyConfig(store.settings.mcpServer) }
                    }
                Toggle("Izinkan Akses LAN / Tailscale (Opt-in)", isOn: Binding(
                    get: { store.settings.mcpServer.allowLANAccess },
                    set: { val in
                        store.settings.mcpServer.allowLANAccess = val
                        mcp.applyConfig(store.settings.mcpServer)
                    }
                ))
                Toggle("Keep-Awake (Cegah layar iPhone tidur saat aktif)", isOn: Binding(
                    get: { store.settings.mcpServer.keepAwake },
                    set: { val in
                        store.settings.mcpServer.keepAwake = val
                        mcp.applyConfig(store.settings.mcpServer)
                    }
                ))
                if store.settings.mcpServer.enabled && store.settings.mcpServer.keepAwake {
                    Button {
                        mcp.showOLEDDimmer = true
                    } label: {
                        Label("Aktifkan Layar Redup Hitam OLED (Hemat Baterai)", systemImage: "moon.zzz.fill")
                    }
                }
            } header: { Text("Server MCP HTTP Lokal (POST /mcp)") }
            footer: { Text("Keamanan default: server hanya mengikat ke loopback 127.0.0.1 sesuai MCP 2026-07-28. Aktifkan 'Izinkan Akses LAN / Tailscale' bila ingin dikontrol dari laptop/PC lain dengan Bearer token 256-bit.") }

            Section("Alamat Pairing, QR Code & Salin Config JSON") {
                ForEach(mcp.localAddresses, id: \.self) { addr in
                    LabeledContent("IP Perangkat", value: addr).font(.caption.monospaced())
                }
                LabeledContent("Endpoint MCP", value: mcp.primaryEndpointURL(port: store.settings.mcpServer.port))
                    .font(.caption.monospaced())

                if let qr = mcp.pairingQRImage(config: store.settings.mcpServer) {
                    HStack {
                        Spacer()
                        Image(uiImage: qr)
                            .interpolation(.none)
                            .resizable()
                            .scaledToFit()
                            .frame(width: 170, height: 170)
                            .padding(8)
                            .background(Color.white, in: RoundedRectangle(cornerRadius: 12))
                        Spacer()
                    }
                }

                HStack {
                    if showToken {
                        Text(token).font(.caption2.monospaced()).textSelection(.enabled)
                    } else {
                        Text(String(repeating: "•", count: 24) + token.suffix(6))
                            .font(.caption.monospaced())
                    }
                    Spacer()
                    Button { showToken.toggle() } label: {
                        Image(systemName: showToken ? "eye.slash" : "eye")
                    }
                    Button("Rotasi") {
                        mcp.rotateToken()
                        copiedBanner = "Token 256-bit baru dibuat di Keychain."
                    }
                    .font(.caption.weight(.semibold))
                }

                Button {
                    UIPasteboard.general.string = mcp.openCodeConfigJSON(config: store.settings.mcpServer)
                    copiedBanner = "✅ Konfigurasi JSON OpenCode tersalin ke clipboard."
                    store.haptic()
                } label: { Label("Salin Konfigurasi JSON untuk OpenCode", systemImage: "doc.on.doc") }

                Button {
                    UIPasteboard.general.string = mcp.claudeDesktopConfigJSON(config: store.settings.mcpServer)
                    copiedBanner = "✅ Konfigurasi JSON Claude Desktop tersalin."
                    store.haptic()
                } label: { Label("Salin Konfigurasi JSON untuk Claude Desktop", systemImage: "doc.on.doc") }

                if let copiedBanner {
                    Text(copiedBanner).font(.caption).foregroundStyle(.green)
                }
            }

            Section("Relay Keluar WebSocket (Opsional)") {
                Toggle("Hubungkan ke Relay WebSocket", isOn: $store.settings.mcpServer.relayEnabled)
                TextField("wss://relay-kamu.contoh.com/mcp", text: $store.settings.mcpServer.relayWebSocketURL)
                    .autocapitalization(.none).autocorrectionDisabled()
                    .font(.caption.monospaced())
                TextField("Allowed Origins Browser (opsional, pisah koma)", text: $store.settings.mcpServer.allowedOrigins)
                    .autocapitalization(.none).autocorrectionDisabled()
                    .font(.caption)
                Button("Terapkan Konfigurasi Relay") {
                    mcp.applyConfig(store.settings.mcpServer)
                }
                .font(.caption.weight(.semibold))
                LabeledContent("Status Relay", value: mcp.relayStatusText).font(.caption)
            }

            Section {
                Button(role: .destructive) {
                    store.settings.mcpServer = mcp.panicKillSwitch(rotateAuthToken: true)
                    copiedBanner = "🛑 Kill Switch dijalankan: server dimatikan & token lama dicabut."
                } label: {
                    Label("PANIC KILL SWITCH (Matikan & Cabut Token)", systemImage: "xmark.octagon.fill")
                        .fontWeight(.bold)
                }
            }

            Section("Izin Per Tool (3 Tingkat — Secret/Keychain Tidak Pernah Diekspos)") {
                ForEach(mcp.allControllableMCPTools()) { tool in
                    let currentPerm = store.settings.mcpServer.toolPermissions[tool.name] ?? mcp.permission(for: tool.name)
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(tool.label).font(.subheadline)
                            Text(tool.name).font(.caption2.monospaced()).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Picker("", selection: Binding(
                            get: { currentPerm },
                            set: { newVal in
                                store.settings.mcpServer.toolPermissions[tool.name] = newVal
                                mcp.applyConfig(store.settings.mcpServer)
                            }
                        )) {
                            ForEach(MCPToolPermission.allCases) { p in
                                Text(p.label).tag(p)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                    }
                }
            }

            Section("Audit Log Eksternal (\(mcp.auditLogs.count))") {
                if mcp.auditLogs.isEmpty {
                    Text("Belum ada panggilan MCP masuk.").font(.caption).foregroundStyle(.secondary)
                } else {
                    Button("Bersihkan Audit Log", role: .destructive) {
                        mcp.clearAuditLogs()
                    }
                    .font(.caption)
                    ForEach(mcp.auditLogs.prefix(40)) { log in
                        VStack(alignment: .leading, spacing: 2) {
                            HStack {
                                Text(log.toolName).font(.caption.monospaced().weight(.bold))
                                Spacer()
                                Text(log.decision)
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(log.decision.contains("allow") || log.decision.contains("approv") ? .green : .orange)
                            }
                            Text("\(log.source) · \(log.durationMs) ms · \(log.timestamp.formatted(date: .omitted, time: .standard))")
                                .font(.caption2).foregroundStyle(.secondary)
                            if !log.argsPreview.isEmpty {
                                Text(log.argsPreview).font(.caption2.monospaced()).foregroundStyle(.tertiary)
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("MCP Server iPhone")
        .baysScrollBottomInset()
    }
}

/// Sheet persetujuan masuk saat AI eksternal memanggil tool berizin `Konfirmasi` (timeout 60 dtk default tolak).
struct MCPApprovalSheet: View {
    let approval: MCPPendingApproval
    @Environment(AppStore.self) private var store

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "shield.lefthalf.filled.badge.checkmark")
                        .font(.largeTitle)
                        .foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Permintaan Eksekusi AI Eksternal")
                            .font(.headline)
                            .lineLimit(nil)
                        Text("Sumber: \(approval.source) · Otomatis tolak dalam \(store.mcpServer.approvalCountdown) dtk")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(nil)
                    }
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("Tool Diminta").font(.caption.weight(.bold)).foregroundStyle(.secondary)
                    Text(approval.toolName).font(.title3.monospaced().bold()).lineLimit(nil)
                    Text("Argumen JSON").font(.caption.weight(.bold)).foregroundStyle(.secondary).padding(.top, 4)
                    ScrollView {
                        Text(approval.argumentsJSON)
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 200)
                    .padding(10)
                    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
                }

                Spacer(minLength: 4)

                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) {
                        denyButton
                        allowButton
                    }
                    VStack(spacing: 10) {
                        allowButton
                        denyButton
                    }
                }
            }
            .padding(20)
            .navigationTitle("Konfirmasi MCP")
            .navigationBarTitleDisplayMode(.inline)
        }
        .presentationDetents([.medium, .large])
        .interactiveDismissDisabled()
    }

    private var denyButton: some View {
        Button(role: .destructive) {
            store.mcpServer.resolvePendingApproval(false)
        } label: {
            Text("Tolak")
                .fontWeight(.bold)
                .frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(.bordered)
    }

    private var allowButton: some View {
        Button {
            store.mcpServer.resolvePendingApproval(true)
        } label: {
            Text("Izinkan Sekali")
                .fontWeight(.bold)
                .frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(.borderedProminent)
        .tint(.green)
    }
}

// MARK: - 6. In-App Automation Rules CRUD

struct AutomationSettingsView: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        List {
            Section {
                if store.settings.automations.isEmpty {
                    Text("Belum ada automation dalam aplikasi. Buat jadwal prompt agent, perintah mini-shell, kode JS, atau tool lokal di bawah. Untuk cron 24/7 saat HP terkunci, gunakan halaman Jobs 24/7 via PC Daemon.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                ForEach(store.settings.automations) { rule in
                    let running = store.automation.runningRuleIDs.contains(rule.id)
                    NavigationLink {
                        AutomationRuleEditorView(ruleID: rule.id)
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(rule.name).fontWeight(.semibold)
                                Spacer()
                                if running {
                                    ProgressView().controlSize(.small)
                                }
                                Button("Jalankan") {
                                    Task { await store.automation.runNow(rule) }
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.mini)
                            }
                            Text("Trigger: \(rule.triggerKind) · Aksi: \(rule.actionKind)")
                                .font(.caption).foregroundStyle(.secondary)
                            if let summary = rule.lastResultSummary {
                                Text("Terakhir: \(summary)")
                                    .font(.caption2).foregroundStyle(.tertiary).lineLimit(2)
                            }
                        }
                    }
                    .swipeActions {
                        Button(role: .destructive) {
                            store.settings.automations.removeAll { $0.id == rule.id }
                        } label: { Text("Hapus") }
                    }
                }
            } header: { Text("Automation Lokal (Saat Aplikasi Aktif & Shortcuts)") }

            Section {
                Button {
                    let r = AutomationRule(
                        name: "Ringkasan Pagi",
                        triggerKind: "daily",
                        dailyHour: 8,
                        dailyMinute: 0,
                        actionKind: "agentPrompt",
                        payload: "Cek tanggal hari ini dan beri motivasi singkat + 3 prioritas produktif."
                    )
                    store.settings.automations.append(r)
                } label: { Label("Tambah Automation Baru", systemImage: "plus.circle.fill") }

                Button {
                    store.showJobsSheet = true
                } label: {
                    Label("Buka Jobs & Cron 24/7 (PC Daemon)", systemImage: "clock.badge.checkmark")
                }
            }
        }
        .navigationTitle("Automation")
        .baysScrollBottomInset()
    }
}

struct AutomationRuleEditorView: View {
    let ruleID: UUID
    @Environment(AppStore.self) private var store

    private var index: Int? {
        store.settings.automations.firstIndex(where: { $0.id == ruleID })
    }

    private func binding<T>(_ kp: WritableKeyPath<AutomationRule, T>, fallback: T) -> Binding<T> {
        Binding(
            get: { store.settings.automations.first(where: { $0.id == ruleID })?[keyPath: kp] ?? fallback },
            set: { val in
                if let i = index { store.settings.automations[i][keyPath: kp] = val }
            }
        )
    }

    var body: some View {
        Form {
            if let i = index {
                let rule = store.settings.automations[i]
                Section("Aturan") {
                    TextField("Nama Automation", text: binding(\.name, fallback: ""))
                    Toggle("Aktif", isOn: binding(\.enabled, fallback: true))
                    Toggle("Kirim notifikasi lokal saat selesai", isOn: binding(\.notifyOnFinish, fallback: true))
                }
                Section("Pemicu (Trigger)") {
                    Picker("Jenis Pemicu", selection: binding(\.triggerKind, fallback: "interval")) {
                        Text("Interval Menit").tag("interval")
                        Text("Harian (Jam:Menit)").tag("daily")
                        Text("Saat Aplikasi Dibuka").tag("onLaunch")
                        Text("Manual Saja").tag("manual")
                    }
                    if rule.triggerKind == "interval" {
                        NumberInputRow(label: "Setiap", unit: "menit", value: binding(\.intervalMinutes, fallback: 60), range: 1...1440)
                    } else if rule.triggerKind == "daily" {
                        Stepper("Jam: \(rule.dailyHour)", value: binding(\.dailyHour, fallback: 8), in: 0...23)
                        Stepper("Menit: \(rule.dailyMinute)", value: binding(\.dailyMinute, fallback: 0), in: 0...59)
                    }
                }
                Section("Aksi") {
                    Picker("Jenis Aksi", selection: binding(\.actionKind, fallback: "agentPrompt")) {
                        Text("Prompt ke AI Agent").tag("agentPrompt")
                        Text("Perintah Mini-Shell").tag("shellCommand")
                        Text("Kode JavaScript").tag("jsCode")
                        Text("Panggil Tool Lokal").tag("toolCall")
                    }
                    if rule.actionKind == "toolCall" {
                        Picker("Pilih Tool", selection: binding(\.toolName, fallback: "get_datetime")) {
                            ForEach(LocalTools.allAvailableSpecs(settings: store.settings)) { t in
                                Text(t.label).tag(t.name)
                            }
                        }
                    }
                    TextEditor(text: binding(\.payload, fallback: ""))
                        .frame(minHeight: 130)
                        .font(.callout.monospaced())
                }
            }
        }
        .navigationTitle("Edit Automation")
    }
}
