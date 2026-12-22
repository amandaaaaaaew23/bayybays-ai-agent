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
    var isEmbeddedInTab: Bool = false
    var body: some View {
        HermesProfileView(isEmbeddedInTab: isEmbeddedInTab)
    }
}

// MARK: - Provider

struct ProviderSettingsView: View {
    @Environment(AppStore.self) private var store
    // ronde33-confirm-delete-secret
    @State private var pendingDeleteProfile: ProviderProfile?

    var body: some View {
        List {
            Section {
                ForEach(store.settings.profiles) { profile in
                    let keyStatus = KeychainStore.loadStatus(account: profile.keychainAccount)
                    let hasKey = profile.isLocalOrPrivateEndpoint || !(keyStatus.value ?? "").isEmpty
                    NavigationLink { ProviderEditorView(profileID: profile.id) } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    Text(profile.name).fontWeight(.semibold)
                                    Label(keyStatus.isTemporarilyUnavailable ? "Keychain terkunci" : (hasKey ? "Siap" : "Perlu API Key"),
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
                            // ronde33-confirm-delete-secret
                            Button(role: .destructive) { pendingDeleteProfile = profile } label: { Text("Hapus") }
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
        .confirmationDialog(
            "Hapus profil \(pendingDeleteProfile?.name ?? "")?",
            isPresented: Binding(get: { pendingDeleteProfile != nil },
                                 set: { if !$0 { pendingDeleteProfile = nil } }),
            titleVisibility: .visible) {
            Button("Hapus Profil & API Key", role: .destructive) {
                if let profile = pendingDeleteProfile {
                    pendingDeleteProfile = nil
                    delete(profile)
                }
            }
            Button("Batal", role: .cancel) { pendingDeleteProfile = nil }
        } message: {
            Text("Profil \(pendingDeleteProfile?.name ?? "") beserta API key-nya di Keychain ikut terhapus permanen dan tidak bisa dipulihkan.")
        }
    }

    private func delete(_ profile: ProviderProfile) {
        // RONDE39_KEYCHAIN_BOOL: profil hanya dihapus sesudah API key
        // terbukti terhapus dari Keychain; gagal = batal + toast error,
        // tidak ada klaim "terhapus permanen" tanpa bukti.
        guard KeychainStore.delete(account: profile.keychainAccount) else {
            store.showToast("API key gagal dihapus dari Keychain; profil dipertahankan. Buka kunci perangkat lalu coba lagi.",
                            icon: "exclamationmark.triangle.fill", isError: true)
            return
        }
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
    /// Keychain terkunci sementara (perangkat belum dibuka): field API key
    /// dikunci dan onChange TIDAK boleh menyimpan apa pun — menyimpan
    /// string kosong saat terkunci akan menghapus item key yang sah.
    @State private var keychainLocked = false
    /// Pengisian programatik dari load/reload tidak boleh memicu save.
    @State private var suppressNextAPIKeySave = false
    /// RONDE39_KEYCHAIN_BOOL: hasil autosave terakhir; caption hanya
    /// mengklaim tersimpan bila save terakhir benar-benar sukses.
    @State private var apiKeySaveFailed = false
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
                    Toggle("Izinkan http LAN/Tailscale dengan API key (tidak terenkripsi)",
                           isOn: profileBinding(\.allowInsecureLocalHTTP, fallback: false))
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
                    .disabled(keychainLocked)
                    .onChange(of: apiKey) { _, newValue in
                        if suppressNextAPIKeySave {
                            suppressNextAPIKeySave = false
                            return
                        }
                        // Terkunci: jangan simpan (terutama string kosong
                        // dari load gagal) agar item key tidak terhapus.
                        guard !keychainLocked,
                              let p = store.settings.profiles.first(where: { $0.id == profileID })
                        else { return }
                        apiKeySaveFailed = !KeychainStore.save(newValue, account: p.keychainAccount)
                    }
                    Text(keychainLocked ? "Keychain terkunci sementara. Buka kunci perangkat; key dimuat ulang otomatis di layar ini dan key lama tidak diubah." :
                            apiKeySaveFailed ? "GAGAL menyimpan ke Keychain — key lama masih berlaku. Periksa panjang key (maks 16 KB) / buka kunci perangkat, lalu ketik ulang." :
                            (apiKey.isEmpty ? "Belum ada key. Ollama lokal biasanya tidak butuh key." :
                            "Key tersimpan di Keychain (\(apiKey.count) karakter), tidak ikut export."))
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
        .onAppear { reloadAPIKeyFromKeychain() }
        // Ronde 28 (C5): sesudah unlock, reload key tanpa harus keluar
        // layar. Hanya bila sebelumnya terkunci — field nonaktif saat
        // terkunci, jadi draft pasti belum disentuh user.
        .onReceive(NotificationCenter.default.publisher(
            for: UIApplication.protectedDataDidBecomeAvailableNotification)) { _ in
            if keychainLocked { reloadAPIKeyFromKeychain() }
        }
    }

    private func reloadAPIKeyFromKeychain() {
        guard let p = store.settings.profiles.first(where: { $0.id == profileID })
        else { return }
        let keyStatus = KeychainStore.loadStatus(account: p.keychainAccount)
        // Set kunci DULU sebelum apiKey agar onChange yang terpicu
        // oleh pengisian tidak menyimpan string kosong.
        keychainLocked = keyStatus.isTemporarilyUnavailable
        let loaded = keyStatus.value ?? ""
        if loaded != apiKey {
            suppressNextAPIKeySave = true
            apiKey = loaded
        }
    }

    private func fetchModels() async {
        guard let profile = store.settings.profiles.first(where: { $0.id == profileID }) else { return }
        busy = true; status = nil
        do {
            fetchedModels = try await LLMClient.fetchModels(
                settings: store.settings, profile: profile,
                apiKey: KeychainStore.loadStatus(account: profile.keychainAccount).value ?? "")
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
                                HStack(spacing: 6) {
                                    Text(persona.name).fontWeight(.semibold)
                                    if PersonaAndCatalogPolicy.isBuiltinPersona(persona) {
                                        Text("Bawaan").font(.caption2.weight(.semibold))
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                // ronde31-persona-redacted: pratinjau daftar
                                // teredaksi; teks utuh hanya di editor persona.
                                Text(PrivacyGate.redactForDiagnosticExport(persona.systemPrompt)).font(.caption)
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
                        // Persona bawaan dilindungi: tidak ada tombol hapus
                        // (PERSONA_BUILTIN_PROTECTED).
                        if store.settings.personas.count > 1,
                           PersonaAndCatalogPolicy.canDeletePersona(persona) {
                            Button(role: .destructive) {
                                let wasActive = store.settings.activePersonaID == persona.id
                                store.settings.personas.removeAll { $0.id == persona.id }
                                if wasActive {
                                    store.settings.activePersonaID =
                                        store.settings.personas.first?.id
                                }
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
                    guard store.settings.personas.count
                            < PersonaAndCatalogPolicy.maxPersonas else { return }
                    let taken = Set(store.settings.personas.map { $0.name.lowercased() })
                    let name = PersonaAndCatalogPolicy.disambiguated(
                        "Persona baru", taken: taken,
                        maxBytes: PersonaAndCatalogPolicy.maxPersonaNameBytes)
                    store.settings.personas.append(Persona(name: name, emoji: "🤖",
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

    // Draft lokal: ketikan TIDAK menulis langsung ke
    // store.settings.personas. Perubahan hanya masuk lewat tombol Simpan
    // eksplisit sesudah lolos validasi PersonaAndCatalogPolicy.
    @State private var draftName = ""
    @State private var draftEmoji = ""
    @State private var draftPrompt = ""
    @State private var draftSkillIDs: [UUID] = []
    @State private var draftLoaded = false
    @State private var saveError: String?
    @State private var saveMessage: String?

    private var storedPersona: Persona? {
        store.settings.personas.first(where: { $0.id == personaID })
    }

    private var isDirty: Bool {
        guard let stored = storedPersona else { return false }
        return draftName != stored.name || draftEmoji != stored.emoji
            || draftPrompt != stored.systemPrompt
            || draftSkillIDs != stored.defaultSkillIDs
    }

    private func loadDraft(from persona: Persona) {
        draftName = persona.name
        draftEmoji = persona.emoji
        draftPrompt = persona.systemPrompt
        draftSkillIDs = persona.defaultSkillIDs
        draftLoaded = true
    }

    /// Simpan draft: tolak dengan kode jelas bila melanggar cap/proteksi,
    /// nilai sah disimpan lewat jalur pembersihan policy existing.
    private func saveDraft() {
        guard let idx = store.settings.personas.firstIndex(where: { $0.id == personaID })
        else { return }
        let editing = store.settings.personas[idx]
        if let code = PersonaAndCatalogPolicy.validatePersonaEdit(
            draftName: draftName, draftEmoji: draftEmoji,
            draftPrompt: draftPrompt, draftSkillIDs: draftSkillIDs,
            editing: editing, existing: store.settings.personas) {
            saveMessage = nil
            switch code {
            case "PERSONA_BUILTIN_PROTECTED":
                saveError = "PERSONA_BUILTIN_PROTECTED: persona bawaan tidak boleh diganti nama atau dihapus. Prompt, emoji, dan skill tetap boleh diedit."
            case "PERSONA_NAME_INVALID":
                saveError = "PERSONA_NAME_INVALID: nama kosong atau lebih dari \(PersonaAndCatalogPolicy.maxPersonaNameBytes) byte UTF-8 sesudah dibersihkan."
            case "PERSONA_NAME_DUPLICATE":
                saveError = "PERSONA_NAME_DUPLICATE: nama sudah dipakai persona lain (tidak peka huruf besar/kecil)."
            case "PERSONA_EMOJI_INVALID":
                saveError = "PERSONA_EMOJI_INVALID: emoji harus tepat 1 grapheme dan maksimal \(PersonaAndCatalogPolicy.maxEmojiBytes) byte."
            case "PERSONA_PROMPT_TOO_LARGE":
                saveError = "PERSONA_PROMPT_TOO_LARGE: system prompt \(draftPrompt.utf8.count) byte, batas \(PersonaAndCatalogPolicy.maxPromptBytes) byte."
            case "PERSONA_SKILL_LIMIT_EXCEEDED":
                saveError = "PERSONA_SKILL_LIMIT_EXCEEDED: skill otomatis maksimal \(PersonaAndCatalogPolicy.maxDefaultSkillIDs)."
            default:
                saveError = code
            }
            return
        }
        let saved = PersonaAndCatalogPolicy.applyingPersonaEdit(
            draftName: draftName, draftEmoji: draftEmoji,
            draftPrompt: draftPrompt, draftSkillIDs: draftSkillIDs,
            to: editing)
        store.settings.personas[idx] = saved
        // Samakan draft dengan hasil pembersihan agar status kotor akurat.
        loadDraft(from: saved)
        saveError = nil
        saveMessage = "Persona tersimpan."
    }

    var body: some View {
        Form {
            if let stored = storedPersona {
                let isBuiltin = PersonaAndCatalogPolicy.isBuiltinPersona(stored)
                Section("Persona") {
                    HStack {
                        TextField("Emoji", text: $draftEmoji)
                            .frame(width: 60).multilineTextAlignment(.center)
                        TextField("Nama", text: $draftName)
                            .disabled(isBuiltin)
                    }
                    if isBuiltin {
                        Text("PERSONA_BUILTIN_PROTECTED: persona bawaan tidak boleh diganti nama atau dihapus. Prompt, emoji, dan skill tetap boleh diedit dalam batas.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Button {
                        store.selectPersona(personaID)
                    } label: {
                        Label(store.settings.activePersona.id == personaID ? "Persona aktif" : "Jadikan persona aktif",
                              systemImage: "checkmark.circle")
                    }
                }
                Section {
                    TextEditor(text: $draftPrompt)
                        .frame(minHeight: 260)
                        .font(.callout)
                    Text("\(draftPrompt.count) karakter · \(draftPrompt.utf8.count)/\(PersonaAndCatalogPolicy.maxPromptBytes) byte · ~\(draftPrompt.count / 4) token")
                        .font(.caption)
                        .foregroundStyle(draftPrompt.utf8.count > PersonaAndCatalogPolicy.maxPromptBytes ? .red : .secondary)
                } header: { Text("System prompt (full akses)") }

                Section("Skills otomatis untuk persona ini (maks \(PersonaAndCatalogPolicy.maxDefaultSkillIDs))") {
                    ForEach(store.settings.skills) { sk in
                        let active = draftSkillIDs.contains(sk.id)
                        Button {
                            if active { draftSkillIDs.removeAll { $0 == sk.id } }
                            else { draftSkillIDs.append(sk.id) }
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

                Section {
                    Button {
                        saveDraft()
                    } label: {
                        Label(isDirty ? "Simpan perubahan" : "Simpan (belum ada perubahan)",
                              systemImage: "checkmark.circle.fill")
                    }
                    .disabled(!isDirty)
                    if isDirty {
                        Button(role: .destructive) {
                            loadDraft(from: stored)
                            saveError = nil
                            saveMessage = nil
                        } label: { Label("Batalkan perubahan draft", systemImage: "arrow.uturn.backward") }
                    }
                    if let saveError {
                        Text(saveError).font(.caption).foregroundStyle(.red)
                    }
                    if let saveMessage {
                        Text(saveMessage).font(.caption).foregroundStyle(.green)
                    }
                } footer: {
                    Text("Perubahan draft belum tersimpan sampai tombol Simpan ditekan dan lolos validasi.")
                }

                Section("Pratinjau untuk persona ini (draft)") {
                    // Pratinjau memakai draft agar terlihat sebelum disimpan;
                    // persona tersimpan tidak berubah sampai Simpan lolos.
                    let draftPersona = Persona(id: stored.id, name: draftName,
                                               emoji: draftEmoji,
                                               systemPrompt: draftPrompt,
                                               defaultSkillIDs: draftSkillIDs)
                    Text(store.assembledSystemPrompt(personaOverride: draftPersona))
                        .font(.caption.monospaced()).textSelection(.enabled)
                }
            } else {
                Text("Persona tidak ditemukan.")
            }
        }
        .navigationTitle("Edit persona")
        .onAppear {
            if !draftLoaded, let stored = storedPersona {
                loadDraft(from: stored)
            }
        }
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
                           hint: "Contoh: {\"HTTP-Referer\": \"https://…\", \"X-Title\": \"bays\"}")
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
        let rawJSON = Data(text.wrappedValue.utf8)
        let parsed = JSONDepthGuard.validateData(rawJSON,
                                                 maxBytes: JSONDepthGuard.settingsMaxBytes,
                                                 maxDepth: JSONDepthGuard.settingsMaxDepth)
            ? try? CappedJSON.parseObject(with: rawJSON) : nil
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
            footer: { Text("Tool file hanya bisa menyentuh Documents/bays/AgentWorkspace (terlihat di aplikasi Files). iOS tidak mengizinkan aplikasi mana pun mengakses sistem di luar sandbox-nya tanpa jailbreak — ini batas Apple, bukan batas aplikasi ini.") }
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
    // Ronde31: hasil parse impor ditahan dulu, belum diterapkan.
    @State private var pendingImportSettings: AppSettings?
    @State private var pendingImportChats: [Chat] = []
    @State private var showImportConfirm = false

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
        Form {
            Section("Cadangan") {
                Button {
                    // ronde31-export-checked-settings
                    if let data = PersistenceStore.exportAll(settings: store.settings, chats: store.chats) {
                        let url = FileManager.default.temporaryDirectory
                            .appendingPathComponent("mandy-agent-backup-\(UUID().uuidString).json")
                        do {
                            try data.write(to: url, options: .atomic)
                            exportFile = ExportFile(url: url)
                        } catch {
                            status = "Gagal ekspor: \(error.localizedDescription)"
                        }
                    } else {
                        status = "Gagal ekspor: data cadangan tidak dapat dirakit."
                    }
                } label: { Label("Export settings + semua chat", systemImage: "square.and.arrow.up") }
                .disabled(restoreBlocked) // RONDE50_HISTORY_GATE: export tanpa chat bila riwayat belum termuat
                Button { showImporter = true } label: {
                    Label("Import cadangan", systemImage: "square.and.arrow.down")
                }
                .disabled(restoreBlocked)
                if restoreBlocked {
                    Text("Import / hapus / reset nonaktif saat agent sedang bekerja / ada persetujuan tool menunggu.")
                        .font(.caption).foregroundStyle(.orange)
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
                .disabled(restoreBlocked)
                Button(role: .destructive) { confirmReset = true } label: {
                    Label("Reset semua pengaturan", systemImage: "arrow.counterclockwise")
                }
                .disabled(restoreBlocked)
            }
        }
        .navigationTitle("Data")
        .sheet(item: $exportFile) { file in ShareSheet(items: [file.url]) }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.json]) { result in
            // ronde33-restore-blocked-while-generating
            guard !restoreBlocked else {
                status = "Import dibatalkan: agent sedang bekerja / ada persetujuan tool menunggu."
                return
            }
            guard case .success(let url) = result else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            guard let data = try? CappedFile.data(at: url, maxBytes: CappedFile.importBundleMaxBytes),
                  let (settings, chats) = PersistenceStore.importAll(data: data) else {
                status = "File cadangan tidak valid."
                return
            }
            // Parse saja dulu; penerapan menunggu konfirmasi user.
            pendingImportSettings = settings
            pendingImportChats = chats.filter { !$0.messages.isEmpty }
            showImportConfirm = true
        }
        .confirmationDialog("Impor cadangan ini?", isPresented: $showImportConfirm, titleVisibility: .visible) {
            Button("Impor & Timpa Data Saat Ini", role: .destructive) { applyPendingImport() }
                .disabled(restoreBlocked)
            Button("Batal", role: .cancel) {
                pendingImportSettings = nil
                pendingImportChats = []
            }
        } message: {
            Text("Cadangan berisi \(pendingImportChats.count) chat (\(pendingImportChats.reduce(0) { $0 + $1.messages.count }) pesan), \(pendingImportSettings?.personas.count ?? 0) persona, \(pendingImportSettings?.profiles.count ?? 0) profil, \(pendingImportSettings?.memories.count ?? 0) memori. Data saat ini (\(store.chats.count) chat) akan ditimpa. API key Keychain tidak berubah.")
        }
        .accessibilityIdentifier("ronde31-pending-import")
        .confirmationDialog("Hapus semua chat?", isPresented: $confirmWipe, titleVisibility: .visible) {
            Button("Hapus semua", role: .destructive) {
                // ronde33-restore-blocked-while-generating
                guard !restoreBlocked else { return }
                // RONDE39_SAVE_BOOL: enumerasi dari disk (file yatim
                // ikut), hanya yang terhapus dibuang dari daftar,
                // draft yatim dibersihkan, kegagalan dilaporkan.
                let diskChats = PersistenceStore.loadChats()
                var failed = 0
                var deletedIDs: [UUID] = []
                for chat in diskChats {
                    if PersistenceStore.deleteChat(id: chat.id) {
                        deletedIDs.append(chat.id)
                    } else { failed += 1 }
                }
                store.chats.removeAll { deletedIDs.contains($0.id) }
                store.removeDrafts(forChatIDs: deletedIDs)
                // RONDE124: wipe juga membersihkan steering/
                // outbox/checkpoint chat terhapus.
                store.purgeDeletedChatState124(
                    deletedIDs, purgeAllOutbox124: true)
                if failed > 0 {
                    status = "WIPE_PARTIAL: \(failed) chat gagal dihapus dari disk dan dipertahankan."
                } else {
                    store.clearAllDrafts70()
                    store.newChat()
                }
            }
        }
        .confirmationDialog("Reset semua pengaturan ke bawaan?", isPresented: $confirmReset, titleVisibility: .visible) {
            Button("Reset", role: .destructive) {
                // ronde33-restore-blocked-while-generating
                guard !restoreBlocked else { return }
                store.settings = AppSettings()
                store.settings.activeProfileID = store.settings.profiles.first?.id
                store.settings.activePersonaID = store.settings.personas.first?.id
            }
        }
    }
}

extension DataSettingsView {
    /// Ronde31: simpan + verifikasi chat baru terbaca dari disk
    /// SEBELUM chat lama (yang id-nya tidak ada di cadangan) dihapus.
    fileprivate func applyPendingImport() {
        // ronde33-restore-blocked-while-generating
        guard !restoreBlocked else {
            status = "Import dibatalkan: agent sedang bekerja / ada persetujuan tool menunggu."
            return
        }
        guard let settings = pendingImportSettings else { return }
        let newChats = pendingImportChats
        pendingImportSettings = nil
        pendingImportChats = []
        // RONDE55_IMPORT_VERIFY_CONTENT: cek return tiap saveChat +
        // verifikasi ISI (jumlah pesan) dari disk, bukan keberadaan ID;
        // file lama ber-ID sama tidak boleh membuat verifikasi lolos
        // palsu saat saveChat impor gagal (cap/disk).
        var saveFailed55 = false
        for chat in newChats where !chat.messages.isEmpty {
            if !PersistenceStore.saveChat(chat) { saveFailed55 = true }
        }
        let persistedByID55 = Dictionary(
            PersistenceStore.loadChats().map { ($0.id, $0) },
            uniquingKeysWith: { _, last in last })
        let contentOK55 = newChats.allSatisfy { chat in
            chat.messages.isEmpty
                || persistedByID55[chat.id]?.messages.count == chat.messages.count
        }
        guard !saveFailed55 && contentOK55 else {
            status = "Impor dibatalkan: chat baru gagal terverifikasi tersimpan; data lama tidak dihapus."
            return
        }
        let newIDs = Set(newChats.map(\.id))
        var failedDeletes = 0
        var deletedIDs: [UUID] = []
        for chat in store.chats where !newIDs.contains(chat.id) {
            if PersistenceStore.deleteChat(id: chat.id) {
                deletedIDs.append(chat.id)
            } else { failedDeletes += 1 }
        }
        store.removeDrafts(forChatIDs: deletedIDs)
        // RONDE124: chat lama yang tidak ada di cadangan ikut
        // dibersihkan state per-chat-nya (outbox/checkpoint).
        store.purgeDeletedChatState124(deletedIDs)
        store.settings = settings
        store.chats = newChats
        store.sortChats()
        store.selectedChatID = store.chats.first?.id
        status = failedDeletes > 0
            ? "Import selesai: \(newChats.count) chat; \(failedDeletes) chat lama gagal dihapus dari disk (mungkin bangkit sesudah restart)."
            : "Import selesai: \(newChats.count) chat berisi pesan."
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
    @State private var revealSystemPrompt = false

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
                // ronde31-prompt-redacted: default teredaksi, mentah
                // hanya sesudah reveal eksplisit; copy selalu teredaksi.
                let assembled = store.assembledSystemPrompt()
                Text(revealSystemPrompt ? assembled
                     : PrivacyGate.redactForDiagnosticExport(assembled))
                    .font(.caption.monospaced()).textSelection(.enabled)
                Toggle("Tampilkan mentah (bisa berisi memori/rahasia)", isOn: $revealSystemPrompt)
                    .font(.caption)
                Button {
                    UIPasteboard.general.string =
                        PrivacyGate.redactForDiagnosticExport(assembled)
                } label: { Label("Copy system prompt (tersensor aman)", systemImage: "doc.on.doc") }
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
                        let keyStatus = KeychainStore.loadStatus(account: profile.keychainAccount)
                        let hasKey = !(keyStatus.value ?? "").isEmpty
                        Label(keyStatus.isTemporarilyUnavailable ? "keychain terkunci" : (hasKey ? "key tersimpan" : "tanpa key"),
                              systemImage: hasKey ? "key.fill" : "key.slash")
                            .font(.caption)
                            .foregroundStyle(hasKey ? .green : .secondary)
                    }
                }
            }

            Section("Sandbox & file aplikasi") {
                LabeledContent("Folder data", value: "Files > bays")
                LabeledContent("Workspace agent", value: "bays/AgentWorkspace")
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
            workspaceFiles = ((try? CappedEnumeration.shallowList(
                at: dir, maxItems: CappedEnumeration.shellListMaxItems).items
                .map(\.lastPathComponent)) ?? []).sorted()
        }
    }
}
