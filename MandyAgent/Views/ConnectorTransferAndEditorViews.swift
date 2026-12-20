import SwiftUI
import UIKit
import UniformTypeIdentifiers

// Ronde 23: editor draft (tulis hanya saat Simpan eksplisit, bukan tiap
// ketikan ke settings/Keychain) + import/export JSON tanpa token.

struct ConnectorExportDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    var data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws {
        data = configuration.file.regularFileContents ?? Data()
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

struct ConnectorImportExportBar: View {
    @Environment(AppStore.self) private var store
    @State private var exportDocument: ConnectorExportDocument?
    @State private var showExporter = false
    @State private var showImporter = false
    @State private var banner: String?

    var body: some View {
        Section("Impor / Ekspor") {
            HStack {
                Button {
                    do {
                        exportDocument = ConnectorExportDocument(
                            data: try ConnectorSecurityPolicy.exportConnectorsJSON(
                                store.settings.connectors))
                        showExporter = true
                    } catch {
                        banner = "⚠️ Ekspor gagal: \(error.localizedDescription)"
                    }
                } label: { Label("Ekspor JSON (Tanpa Token)", systemImage: "square.and.arrow.up") }
                Spacer()
                Button {
                    showImporter = true
                } label: { Label("Impor JSON", systemImage: "square.and.arrow.down") }
            }
            .font(.subheadline)
            if let banner {
                Text(banner).font(.caption).foregroundStyle(.secondary)
            }
        }
        .fileExporter(isPresented: $showExporter, document: exportDocument,
                      contentType: .json,
                      defaultFilename: "bays-connectors.json") { result in
            if case .failure(let error) = result {
                banner = "⚠️ Ekspor gagal: \(error.localizedDescription)"
            }
        }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.json]) { result in
            switch result {
            case .failure(let error):
                banner = "⚠️ Impor gagal: \(error.localizedDescription)"
            case .success(let url):
                importFile(url)
            }
        }
    }

    private func importFile(_ url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let data = try CappedFile.data(
                at: url, maxBytes: ConnectorLimits.maxImportFileBytes)
            let imported = try ConnectorSecurityPolicy.importConnectorsJSON(
                data, existing: store.settings.connectors)
            store.settings.connectors.append(contentsOf: imported)
            LocalTools.mcpSessions.clearAll()
            banner = "✅ \(imported.count) konektor diimpor (semua nonaktif, isi token lalu aktifkan manual)."
        } catch {
            banner = "⚠️ Impor ditolak: \(error.localizedDescription)"
        }
    }
}

struct ConnectorEditorView: View {
    let connectorID: UUID
    @Environment(AppStore.self) private var store
    @State private var draft: ConnectorProfile?
    @State private var tokenDraft = ""
    @State private var savedToken = ""
    @State private var showToken = false
    // Ronde 27: token terkunci sementara -> field dikunci, save tidak
    // menulis/menghapus token (kosong dari load gagal bukan token hilang).
    @State private var tokenTemporarilyUnavailable = false
    @State private var status: String?
    @State private var busy = false

    private var testButtonLabel: String {
        switch draft?.kind ?? .http {
        case .http: return "Tes konektor (GET /)"
        case .mcp: return "Tes MCP (POST tools/list)"
        case .webhook: return "Verifikasi URL webhook"
        }
    }

    var body: some View {
        Form {
            if draft != nil {
                Section("Konektor") {
                    TextField("Nama", text: draftBinding(\.name, fallback: ""))
                    Picker("Jenis", selection: draftBinding(\.kind, fallback: .http)) {
                        ForEach(ConnectorKind.allCases) { kind in
                            Text(kind.label).tag(kind)
                        }
                    }
                    Toggle("Aktif", isOn: draftBinding(\.enabled, fallback: false))
                    if draft?.kind == .mcp {
                        Toggle("Ekspos tool MCP ke Agent",
                               isOn: draftBinding(\.exposeMCPToolsToAgent, fallback: false))
                    }
                }
                Section("Endpoint") {
                    TextField("Base URL", text: draftBinding(\.baseURL, fallback: ""))
                        .autocapitalization(.none).autocorrectionDisabled()
                        .keyboardType(.URL).font(.callout.monospaced())
                    TextField("Default target (mis. Telegram chat_id)",
                              text: draftBinding(\.defaultTarget, fallback: ""))
                        .autocapitalization(.none).autocorrectionDisabled()
                    TextField("Catatan (path contoh, dll)",
                              text: draftBinding(\.notes, fallback: ""), axis: .vertical)
                }
                Section("Auth") {
                    Picker("Jenis auth", selection: draftBinding(\.auth, fallback: .bearer)) {
                        ForEach(ConnectorAuth.allCases) { auth in
                            Text(auth.label).tag(auth)
                        }
                    }
                    TextField("Nama header API key",
                              text: draftBinding(\.authHeaderName, fallback: "X-API-Key"))
                        .autocapitalization(.none).autocorrectionDisabled()
                    HStack {
                        if showToken {
                            TextField("Token / API key", text: $tokenDraft)
                                .autocapitalization(.none).autocorrectionDisabled()
                        } else {
                            SecureField("Token / API key", text: $tokenDraft)
                        }
                        Button { showToken.toggle() } label: {
                            Image(systemName: showToken ? "eye.slash" : "eye")
                        }
                        .disabled(tokenTemporarilyUnavailable)
                    }
                    .disabled(tokenTemporarilyUnavailable)
                    Text(tokenTemporarilyUnavailable
                         ? "Keychain terkunci sementara — token tidak ditampilkan dan tidak akan diubah saat Simpan."
                         : tokenDraft.isEmpty
                         ? "Belum ada token."
                         : "Token \(tokenDraft.count) karakter (tersimpan di Keychain saat Simpan).")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section("Header tambahan (JSON)") {
                    TextEditor(text: draftBinding(\.headersJSON, fallback: "{}"))
                        .frame(height: 80).font(.callout.monospaced())
                        .autocapitalization(.none).autocorrectionDisabled()
                }
                Section {
                    Button { save() } label: {
                        Label("Simpan", systemImage: "checkmark.shield")
                    }
                    Button { Task { await test() } } label: {
                        if busy {
                            ProgressView()
                        } else {
                            Label(testButtonLabel,
                                  systemImage: "antenna.radiowaves.left.and.right")
                        }
                    }
                    .disabled(busy || tokenTemporarilyUnavailable)
                    if let status {
                        Text(status).font(.caption).foregroundStyle(.secondary)
                    }
                }
            } else {
                Text("Konektor tidak ditemukan.").foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Edit konektor")
        .onAppear {
            guard draft == nil else { return }
            ronde31MigrateWebhookSecrets(&store.settings.connectors)
            guard let current = store.settings.connectors.first(
                      where: { $0.id == connectorID }) else { return }
            draft = current
            let tokenStatus = KeychainStore.loadStatus(account: current.keychainAccount)
            tokenTemporarilyUnavailable = tokenStatus.isTemporarilyUnavailable
            savedToken = tokenStatus.value ?? ""
            tokenDraft = savedToken
        }
        // Ronde 28 (C5): reload token sesudah unlock, hanya bila draft
        // token belum disentuh user (tokenDraft == savedToken); field
        // non-secret lain tidak diubah.
        .onReceive(NotificationCenter.default.publisher(
            for: UIApplication.protectedDataDidBecomeAvailableNotification)) { _ in
            guard tokenTemporarilyUnavailable, tokenDraft == savedToken,
                  let current = store.settings.connectors.first(
                      where: { $0.id == connectorID }) else { return }
            let tokenStatus = KeychainStore.loadStatus(account: current.keychainAccount)
            tokenTemporarilyUnavailable = tokenStatus.isTemporarilyUnavailable
            savedToken = tokenStatus.value ?? ""
            tokenDraft = savedToken
        }
    }

    private func draftBinding<T>(_ keyPath: WritableKeyPath<ConnectorProfile, T>,
                                 fallback: T) -> Binding<T> {
        Binding(
            get: { draft?[keyPath: keyPath] ?? fallback },
            set: { draft?[keyPath: keyPath] = $0 })
    }

    private func save() {
        guard let draft else { return }
        do {
            let validated = try ConnectorSecurityPolicy.validateDraftForSave(
                draft, existing: store.settings.connectors,
                // Terkunci: token tidak ikut divalidasi/ditulis sama sekali.
                pendingToken: tokenTemporarilyUnavailable ? nil : tokenDraft)
            guard let i = store.settings.connectors.firstIndex(
                where: { $0.id == connectorID }) else { return }
            let old = store.settings.connectors[i]
            var next = validated
            // Endpoint/auth berubah: schema tool server lama tidak menempel.
            if old.baseURL != next.baseURL || old.auth != next.auth {
                next.discoveredTools = []
            }
            // RONDE39_KEYCHAIN_BOOL: token dulu, settings sesudahnya.
            // Gagal = tidak ada yang di-commit, savedToken tidak
            // disamakan (Simpan berikutnya mencoba ulang), status error.
            if !tokenTemporarilyUnavailable && tokenDraft != savedToken {
                let tokenOK = tokenDraft.isEmpty
                    ? KeychainStore.delete(account: next.keychainAccount)
                    : KeychainStore.save(tokenDraft, account: next.keychainAccount)
                guard tokenOK else {
                    status = "⚠️ KEYCHAIN_SAVE_FAILED: token gagal disimpan/dihapus; perubahan konektor tidak diterapkan. Coba Simpan lagi."
                    return
                }
                savedToken = tokenDraft
            }
            store.settings.connectors[i] = next
            if old.name != next.name || old.baseURL != next.baseURL
                || old.auth != next.auth
                || old.authHeaderName != next.authHeaderName
                || old.headersJSON != next.headersJSON
                || !next.enabled || !next.exposeMCPToolsToAgent {
                LocalTools.mcpSessions.clearConnector(next.id)
            }
            self.draft = next
            status = tokenTemporarilyUnavailable
                ? "✅ Tersimpan (token Keychain tidak diubah: terkunci sementara)."
                : "✅ Tersimpan."
        } catch {
            status = "⚠️ \(error.localizedDescription)"
        }
    }

    private func test() async {
        guard var connector = draft else { return }
        connector.enabled = true
        busy = true
        status = nil
        let adv = store.settings.advanced
        let context = ToolContext(
            outputLimit: 2000, timeoutSeconds: 20, connectors: [connector],
            connectorTokenOverrides: [connector.id: tokenDraft],
            searchEngine: adv.searchEngine, searchEndpoint: adv.searchEndpoint,
            blockPrivateHosts: adv.blockPrivateHosts, maxFetchKB: adv.maxFetchKB,
            webUserAgent: adv.webUserAgent)
        switch connector.kind {
        case .webhook:
            do {
                try ConnectorSecurityPolicy.validateBaseURL(
                    connector.baseURL, requireValue: true)
                status = "✅ URL webhook valid. Webhook tidak diuji dengan GET / agar tidak mengirim pesan kosong; gunakan langsung lewat chat agent."
            } catch {
                status = "⚠️ \(error.localizedDescription)"
            }
        case .mcp:
            do {
                let result = try await LocalTools.mcpCall(
                    args: ["connector": connector.name, "method": "tools/list",
                           "params": [String: Any]()], context: context)
                status = String(result.prefix(500))
            } catch {
                status = "Gagal MCP: \(error.localizedDescription)"
            }
        case .http:
            do {
                let result = try await LocalTools.connectorRequest(
                    args: ["connector": connector.name, "method": "GET", "path": "/"],
                    context: context)
                status = String(result.prefix(400))
            } catch {
                status = "Gagal: \(error.localizedDescription)"
            }
        }
        busy = false
    }
}
