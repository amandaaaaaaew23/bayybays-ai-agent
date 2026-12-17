import SwiftUI
import Observation
import WebKit
import AVFoundation
import Speech
import UserNotifications
import CoreLocation
import Contacts
import EventKit
import Photos

// MARK: - Konektor

struct ConnectorSettingsView: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        List {
            Section {
                ForEach(store.settings.connectors) { connector in
                    NavigationLink { ConnectorEditorView(connectorID: connector.id) } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(connector.name).fontWeight(.semibold)
                                Text("\(connector.kind.label) · \(connector.baseURL)")
                                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                if !connector.notes.isEmpty {
                                    Text(connector.notes).font(.caption2)
                                        .foregroundStyle(.tertiary).lineLimit(2)
                                }
                            }
                            Spacer()
                            Toggle("", isOn: Binding(
                                get: { connector.enabled },
                                set: { on in
                                    if let i = store.settings.connectors.firstIndex(where: { $0.id == connector.id }) {
                                        store.settings.connectors[i].enabled = on
                                    }
                                }))
                                .labelsHidden()
                        }
                    }
                    .swipeActions {
                        Button(role: .destructive) {
                            KeychainStore.delete(account: connector.keychainAccount)
                            store.settings.connectors.removeAll { $0.id == connector.id }
                        } label: { Text("Hapus") }
                    }
                }
            } header: { Text("Konektor agent") }
            footer: { Text("Agent memanggil konektor lewat tool connector_request / mcp_call. Token hanya di Keychain. Contoh perintah: \"pakai konektor GitHub, GET /user/repos\".") }

            Section("Tambah konektor") {
                ForEach(ConnectorKind.allCases) { kind in
                    Button {
                        store.settings.connectors.append(
                            ConnectorProfile(name: "\(kind.label) baru", kind: kind, baseURL: "https://"))
                    } label: { Label(kind.label, systemImage: "plus.circle") }
                }
            }
        }
        .navigationTitle("Konektor")
    }
}

struct ConnectorEditorView: View {
    let connectorID: UUID
    @Environment(AppStore.self) private var store
    @State private var token = ""
    @State private var showToken = false
    @State private var testStatus: String?
    @State private var busy = false

    private var currentKind: ConnectorKind {
        store.settings.connectors.first(where: { $0.id == connectorID })?.kind ?? .http
    }

    private var testButtonLabel: String {
        switch currentKind {
        case .http: return "Tes konektor (GET /)"
        case .mcp: return "Tes MCP (POST tools/list)"
        case .webhook: return "Verifikasi URL webhook"
        }
    }

    private func binding<T>(_ keyPath: WritableKeyPath<ConnectorProfile, T>, fallback: T) -> Binding<T> {
        Binding(
            get: { store.settings.connectors.first(where: { $0.id == connectorID })?[keyPath: keyPath] ?? fallback },
            set: { newValue in
                if let i = store.settings.connectors.firstIndex(where: { $0.id == connectorID }) {
                    store.settings.connectors[i][keyPath: keyPath] = newValue
                }
            })
    }

    var body: some View {
        Form {
            Section("Konektor") {
                TextField("Nama", text: binding(\.name, fallback: ""))
                Picker("Jenis", selection: binding(\.kind, fallback: .http)) {
                    ForEach(ConnectorKind.allCases) { kind in Text(kind.label).tag(kind) }
                }
                Toggle("Aktif", isOn: binding(\.enabled, fallback: true))
            }
            Section("Endpoint") {
                TextField("Base URL", text: binding(\.baseURL, fallback: ""))
                    .autocapitalization(.none).autocorrectionDisabled()
                    .keyboardType(.URL).font(.callout.monospaced())
                TextField("Catatan (path contoh, dll)", text: binding(\.notes, fallback: ""), axis: .vertical)
            }
            Section("Auth") {
                Picker("Jenis auth", selection: binding(\.auth, fallback: .bearer)) {
                    ForEach(ConnectorAuth.allCases) { auth in Text(auth.label).tag(auth) }
                }
                TextField("Nama header API key", text: binding(\.authHeaderName, fallback: "X-API-Key"))
                    .autocapitalization(.none).autocorrectionDisabled()
                HStack {
                    if showToken {
                        TextField("Token / API key", text: $token)
                            .autocapitalization(.none).autocorrectionDisabled()
                    } else {
                        SecureField("Token / API key", text: $token)
                    }
                    Button { showToken.toggle() } label: {
                        Image(systemName: showToken ? "eye.slash" : "eye")
                    }
                }
                .onChange(of: token) { _, newValue in
                    if let c = store.settings.connectors.first(where: { $0.id == connectorID }) {
                        KeychainStore.save(newValue, account: c.keychainAccount)
                    }
                }
                Text(token.isEmpty ? "Belum ada token." : "Token di Keychain (\(token.count) karakter).")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Header tambahan (JSON)") {
                TextEditor(text: binding(\.headersJSON, fallback: "{}"))
                    .frame(height: 80).font(.callout.monospaced())
                    .autocapitalization(.none).autocorrectionDisabled()
            }
            Section {
                Button {
                    Task { await test() }
                } label: {
                    if busy {
                        ProgressView()
                    } else {
                        Label(testButtonLabel, systemImage: "antenna.radiowaves.left.and.right")
                    }
                }
                .disabled(busy)
                if let testStatus {
                    Text(testStatus).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("Edit konektor")
        .onAppear {
            if let c = store.settings.connectors.first(where: { $0.id == connectorID }) {
                token = KeychainStore.load(account: c.keychainAccount)
            }
        }
    }

    private func test() async {
        guard var connector = store.settings.connectors.first(where: { $0.id == connectorID }) else { return }
        connector.enabled = true
        busy = true
        testStatus = nil

        let adv = store.settings.advanced
        let context = ToolContext(
            outputLimit: 2000,
            timeoutSeconds: 20,
            connectors: [connector],
            searchEngine: adv.searchEngine,
            searchEndpoint: adv.searchEndpoint,
            blockPrivateHosts: adv.blockPrivateHosts,
            maxFetchKB: adv.maxFetchKB,
            webUserAgent: adv.webUserAgent
        )

        switch connector.kind {
        case .webhook:
            let base = connector.baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
            if let url = URL(string: base),
               let scheme = url.scheme?.lowercased(), (scheme == "https" || scheme == "http"),
               let host = url.host, !host.isEmpty {
                testStatus = "✅ URL webhook valid (\(host)). Webhook tidak diuji dengan GET / agar tidak gagal 405 atau mengirim pesan kosong ke channel; gunakan langsung lewat chat agent."
            } else {
                testStatus = "⚠️ Format Base URL webhook belum valid."
            }
        case .mcp:
            do {
                let result = try await LocalTools.mcpCall(
                    args: ["connector": connector.name, "method": "tools/list", "params": [String: Any]()],
                    context: context)
                testStatus = String(result.prefix(500))
            } catch {
                testStatus = "Gagal MCP: \(error.localizedDescription)"
            }
        case .http:
            do {
                let result = try await LocalTools.connectorRequest(
                    args: ["connector": connector.name, "method": "GET", "path": "/"],
                    context: context)
                testStatus = String(result.prefix(400))
            } catch {
                testStatus = "Gagal: \(error.localizedDescription)"
            }
        }
        busy = false
    }
}

// MARK: - Browser & web search

struct BrowserSettingsView: View {
    @Environment(AppStore.self) private var store
    @State private var searchKey = ""
    @State private var showBrowser = false
    @State private var cacheClearedNotice: String?

    var body: some View {
        @Bindable var store = store
        Form {
            Section("Browser dalam aplikasi") {
                TextField("Homepage", text: $store.settings.advanced.browserHomepage)
                    .autocapitalization(.none).autocorrectionDisabled().keyboardType(.URL)
                Picker("Mesin pencari", selection: $store.settings.advanced.searchEngine) {
                    Text("DuckDuckGo").tag("duckduckgo")
                    Text("Google").tag("google")
                    Text("Bing").tag("bing")
                    Text("Brave").tag("brave")
                }
                Toggle("JavaScript aktif", isOn: $store.settings.advanced.javaScriptEnabled)
                Toggle("Adblock Native (WKContentRuleList)", isOn: $store.settings.browserAdblockEnabled)
                Toggle("Mesin Userscript GM_* (WKContentWorld Terisolasi)", isOn: $store.settings.browserUserscriptsEnabled)
                Toggle("Web3 Wallet Injector (EIP-1193 & EIP-6963)", isOn: $store.settings.web3Wallet.enabled)
                Toggle("Mode baca (reader) bawaan", isOn: $store.settings.advanced.readerMode)
                TextField("User-Agent custom (kosong = bawaan)", text: $store.settings.advanced.webUserAgent)
                    .autocapitalization(.none).autocorrectionDisabled()
                    .font(.caption.monospaced())
                Button {
                    store.openBrowser()
                } label: {
                    Label("Buka Browser Rasa Mises Sekarang", systemImage: "globe")
                }
                Button(role: .destructive) {
                    clearBrowserData()
                } label: {
                    Label("Hapus cookie & cache browser", systemImage: "trash")
                }
                if let cacheClearedNotice {
                    Text(cacheClearedNotice).font(.caption).foregroundStyle(.secondary)
                }
            }
            Section {
                TextField("Search endpoint, {query} diganti kata kunci",
                          text: $store.settings.advanced.searchEndpoint)
                    .autocapitalization(.none).autocorrectionDisabled()
                    .font(.caption.monospaced())
                SecureField("API key search (Brave/Tavily/dll)", text: $searchKey)
                    .onChange(of: searchKey) { _, v in
                        KeychainStore.save(v, account: "search-api-key")
                    }
                Toggle("Blokir host lokal/private (web_fetch & http_request)",
                       isOn: $store.settings.advanced.blockPrivateHosts)
                NumberInputRow(label: "Batas unduh web/API", unit: "KB",
                               value: $store.settings.advanced.maxFetchKB, range: 64...8192)
            } header: { Text("Web search & batas jaringan agent") }
            footer: { Text("Kosongkan endpoint untuk memakai mesin pencari pilihan di atas tanpa API key. Contoh Brave API: https://api.search.brave.com/res/v1/web/search?q={query}") }
        }
        .navigationTitle("Browser & web")
        .sheet(isPresented: $showBrowser) {
            BrowserView(initialURL: store.settings.advanced.browserHomepage)
        }
        .onAppear { searchKey = KeychainStore.load(account: "search-api-key") }
    }

    private func clearBrowserData() {
        let storeData = WKWebsiteDataStore.default()
        let types = WKWebsiteDataStore.allWebsiteDataTypes()
        storeData.removeData(ofTypes: types, modifiedSince: .distantPast) {
            Task { @MainActor in
                cacheClearedNotice = "Cookie, cache, dan data situs browser telah dihapus."
            }
        }
    }
}

// MARK: - Pengaturan mendalam

struct DeepSettingsView: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        @Bindable var store = store
        Form {
            Section("Sampling lanjutan") {
                Toggle("Kirim top_k", isOn: $store.settings.advanced.useTopK)
                if store.settings.advanced.useTopK {
                    NumberInputRow(label: "top_k", unit: "",
                                   value: $store.settings.advanced.topK, range: 1...500)
                }
                Toggle("Kirim min_p", isOn: $store.settings.advanced.useMinP)
                if store.settings.advanced.useMinP {
                    slider("min_p", value: $store.settings.advanced.minP, range: 0...1)
                }
                Toggle("Repetition penalty", isOn: $store.settings.advanced.useRepetitionPenalty)
                if store.settings.advanced.useRepetitionPenalty {
                    slider("Repetition penalty", value: $store.settings.advanced.repetitionPenalty, range: 0.5...2)
                }
                VStack(alignment: .leading) {
                    Text("Logit bias (JSON)").font(.caption).foregroundStyle(.secondary)
                    TextEditor(text: $store.settings.advanced.logitBiasJSON)
                        .frame(height: 64).font(.callout.monospaced())
                        .autocapitalization(.none).autocorrectionDisabled()
                }
                VStack(alignment: .leading) {
                    Text("Response format (JSON, mis. {\"type\":\"json_object\"})").font(.caption).foregroundStyle(.secondary)
                    TextEditor(text: $store.settings.advanced.responseFormatJSON)
                        .frame(height: 64).font(.callout.monospaced())
                        .autocapitalization(.none).autocorrectionDisabled()
                }
                Picker("Tool choice", selection: $store.settings.advanced.toolChoice) {
                    Text("auto").tag("auto")
                    Text("none").tag("none")
                    Text("required").tag("required")
                }
                Toggle("Parallel tool calls", isOn: $store.settings.advanced.parallelToolCalls)
            }
            Section("Auth provider lanjutan") {
                TextField("Nama header auth (kosong = bawaan)", text: $store.settings.advanced.authHeaderName)
                    .autocapitalization(.none).autocorrectionDisabled()
                TextField("Skema auth (kosong = Bearer, \"-\" = tanpa skema)", text: $store.settings.advanced.authScheme)
                    .autocapitalization(.none).autocorrectionDisabled()
                TextField("OpenAI-Organization", text: $store.settings.advanced.organizationID)
                    .autocapitalization(.none).autocorrectionDisabled()
                TextField("OpenAI-Project", text: $store.settings.advanced.projectID)
                    .autocapitalization(.none).autocorrectionDisabled()
            }
            Section("Konteks") {
                NumberInputRow(label: "Context window", unit: "token",
                               value: $store.settings.advanced.contextWindowTokens,
                               range: 2048...2_000_000)
                Picker("Strategi pemotongan", selection: $store.settings.advanced.truncateStrategy) {
                    Text("Buang tertua").tag("oldest")
                    Text("Ringkas").tag("summarize")
                }
                Toggle("Auto-ringkas chat panjang", isOn: $store.settings.advanced.autoSummarize)
                NumberInputRow(label: "Ambang ringkas", unit: "pesan",
                               value: $store.settings.advanced.summarizeThreshold,
                               range: 10...200)
            }
            Section("Perilaku agent") {
                Toggle("Mode rencana (plan dulu)", isOn: $store.settings.advanced.planMode)
                Toggle("Self-check sebelum jawaban final", isOn: $store.settings.advanced.selfCheck)
                Picker("Verbosity", selection: $store.settings.advanced.verbosity) {
                    Text("Singkat").tag("singkat")
                    Text("Normal").tag("normal")
                    Text("Detail").tag("detail")
                }
                TextField("Bahasa jawaban", text: $store.settings.advanced.responseLanguage)
                Toggle("Auto-simpan memori penting", isOn: $store.settings.advanced.autoSaveMemory)
                Toggle("Auto-bacakan jawaban (TTS)", isOn: $store.settings.advanced.autoSpeakReplies)
            }
            Section("Tampilan lanjutan") {
                Picker("Gaya bubble", selection: $store.settings.advanced.bubbleStyle) {
                    Text("Membulat").tag("rounded")
                    Text("Datar").tag("flat")
                    Text("Outline").tag("outline")
                }
                Picker("Kerapatan pesan", selection: $store.settings.advanced.messageDensity) {
                    Text("Rapat").tag("rapat")
                    Text("Normal").tag("normal")
                    Text("Lega").tag("lega")
                }
                Toggle("Tampilkan jam per pesan", isOn: $store.settings.advanced.showTimestamps)
                TextField("Emoji avatar custom (kosong = persona)",
                          text: $store.settings.advanced.customAvatarEmoji)
            }
            Section("Sistem") {
                Toggle("Pengingat refresh AltStore/SideStore (6 hari)",
                       isOn: $store.settings.advanced.sideloadReminder)
                    .onChange(of: store.settings.advanced.sideloadReminder) { _, _ in
                        Task { await store.syncSideloadReminder(forceReschedule: true) }
                    }
                Toggle("Log aktivitas agent", isOn: $store.settings.advanced.logEnabled)
                LabeledContent("URL scheme", value: "mandyagent://chat?q=...")
                    .font(.caption)
                Text("URL scheme dari Shortcuts (mandyagent://chat?q=halo) membuka chat baru dan menaruh teks ke draft composer agar kamu tinjau sebelum dikirim.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Pengaturan mendalam")
    }

    private func slider(_ label: String, value: Binding<Double>, range: ClosedRange<Double>) -> some View {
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
}

// MARK: - Izin iOS maksimal

@Observable
@MainActor
final class PermissionLocationHelper: NSObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private var continuation: CheckedContinuation<CLAuthorizationStatus, Never>?

    override init() {
        super.init()
        manager.delegate = self
    }

    var authorizationStatus: CLAuthorizationStatus {
        manager.authorizationStatus
    }

    func requestWhenInUse() async -> CLAuthorizationStatus {
        let current = manager.authorizationStatus
        guard current == .notDetermined else { return current }
        if let stale = continuation {
            continuation = nil
            stale.resume(returning: current)
        }
        return await withCheckedContinuation { (cont: CheckedContinuation<CLAuthorizationStatus, Never>) in
            self.continuation = cont
            self.manager.requestWhenInUseAuthorization()
        }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let newStatus = manager.authorizationStatus
        Task { @MainActor in
            guard newStatus != .notDetermined else { return }
            if let cont = self.continuation {
                self.continuation = nil
                cont.resume(returning: newStatus)
            }
        }
    }
}

struct FullPermissionSettingsView: View {
    @Environment(AppStore.self) private var store
    @State private var status: [String: String] = [:]
    @State private var locationHelper = PermissionLocationHelper()

    var body: some View {
        Form {
            Section {
                row("mic", "Mikrofon", "mic") {
                    Task {
                        let ok = await AVAudioApplication.requestRecordPermission()
                        status["mic"] = ok ? "Diizinkan" : "Ditolak"
                    }
                }
                row("waveform", "Pengenalan suara", "speech") {
                    SFSpeechRecognizer.requestAuthorization { auth in
                        Task { @MainActor in status["speech"] = auth == .authorized ? "Diizinkan" : "Ditolak" }
                    }
                }
                row("bell", "Notifikasi", "notif") {
                    Task {
                        let ok = (try? await UNUserNotificationCenter.current()
                            .requestAuthorization(options: [.alert, .sound, .badge])) ?? false
                        status["notif"] = ok ? "Diizinkan" : "Ditolak"
                    }
                }
                row("location", "Lokasi (saat dipakai)", "location") {
                    Task {
                        _ = await locationHelper.requestWhenInUse()
                        await refresh()
                    }
                }
                row("person.crop.rectangle.stack", "Kontak", "contacts") {
                    Task {
                        let ok = (try? await CNContactStore().requestAccess(for: .contacts)) ?? false
                        status["contacts"] = ok ? "Diizinkan" : "Ditolak"
                    }
                }
                row("calendar", "Kalender (full access)", "calendar") {
                    Task {
                        let ok = (try? await EKEventStore().requestFullAccessToEvents()) ?? false
                        status["calendar"] = ok ? "Diizinkan" : "Ditolak"
                    }
                }
                row("checklist", "Reminder (full access)", "reminders") {
                    Task {
                        let ok = (try? await EKEventStore().requestFullAccessToReminders()) ?? false
                        status["reminders"] = ok ? "Diizinkan" : "Ditolak"
                    }
                }
                row("photo.on.rectangle", "Foto (library)", "photos") {
                    Task {
                        let auth = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
                        status["photos"] = (auth == .authorized || auth == .limited) ? "Diizinkan" : "Ditolak"
                    }
                }
                row("camera", "Kamera", "camera") {
                    Task {
                        let ok = await AVCaptureDevice.requestAccess(for: .video)
                        status["camera"] = ok ? "Diizinkan" : "Ditolak"
                    }
                }
            } header: { Text("Semua izin yang bisa diminta aplikasi") }
            footer: { Text("HealthKit, push notification server, iCloud, dan App Groups butuh entitlement berbayar Apple Developer — tidak bisa di sideload Apple ID gratis, jadi sengaja tidak dimasukkan agar AltStore tidak gagal resign.") }

            Section {
                Button {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                } label: { Label("Buka Pengaturan iOS untuk aplikasi ini", systemImage: "gear") }
                Button {
                    Task { await requestAll() }
                } label: { Label("Minta semua izin sekaligus", systemImage: "lock.open") }
            }
            Section("Akses data penuh") {
                Text("Files > Di iPhone Saya > MandyAgent: settings.json, chats/, AgentWorkspace/. Clipboard, URL scheme aplikasi lain, jaringan lokal (Ollama), dan HTTP bebas tersedia lewat tools agent.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Izin iOS maksimal")
        .task { await refresh() }
    }

    private func row(_ icon: String, _ title: String, _ key: String,
                     action: @escaping () -> Void) -> some View {
        HStack {
            Image(systemName: icon).frame(width: 28)
            Text(title)
            Spacer()
            Text(status[key] ?? "—").font(.caption).foregroundStyle(.secondary)
            Button("Minta", action: action).font(.caption.weight(.semibold))
        }
    }

    private func requestAll() async {
        _ = await AVAudioApplication.requestRecordPermission()
        _ = await withCheckedContinuation { (cont: CheckedContinuation<SFSpeechRecognizerAuthorizationStatus, Never>) in
            SFSpeechRecognizer.requestAuthorization { cont.resume(returning: $0) }
        }
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
        _ = await locationHelper.requestWhenInUse()
        _ = try? await CNContactStore().requestAccess(for: .contacts)
        _ = try? await EKEventStore().requestFullAccessToEvents()
        _ = try? await EKEventStore().requestFullAccessToReminders()
        _ = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        _ = await AVCaptureDevice.requestAccess(for: .video)
        await refresh()
    }

    private func refresh() async {
        status["mic"] = AVAudioApplication.shared.recordPermission == .granted ? "Diizinkan" : "Belum / ditolak"
        status["speech"] = SFSpeechRecognizer.authorizationStatus() == .authorized ? "Diizinkan" : "Belum / ditolak"
        let notif = await UNUserNotificationCenter.current().notificationSettings()
        status["notif"] = notif.authorizationStatus == .authorized ? "Diizinkan" : "Belum / ditolak"
        switch locationHelper.authorizationStatus {
        case .authorizedWhenInUse, .authorizedAlways: status["location"] = "Diizinkan"
        case .denied, .restricted: status["location"] = "Ditolak"
        default: status["location"] = "Belum diminta"
        }
        status["contacts"] = CNContactStore.authorizationStatus(for: .contacts) == .authorized ? "Diizinkan" : "Belum / ditolak"
        status["calendar"] = EKEventStore.authorizationStatus(for: .event) == .fullAccess ? "Diizinkan" : "Belum / ditolak"
        status["reminders"] = EKEventStore.authorizationStatus(for: .reminder) == .fullAccess ? "Diizinkan" : "Belum / ditolak"
        let photos = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        status["photos"] = (photos == .authorized || photos == .limited) ? "Diizinkan" : "Belum / ditolak"
        status["camera"] = AVCaptureDevice.authorizationStatus(for: .video) == .authorized ? "Diizinkan" : "Belum / ditolak"
    }
}
