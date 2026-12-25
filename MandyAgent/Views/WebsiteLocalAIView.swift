import SwiftUI
import WebKit

// Ronde168 — Live preview website builder + Local Model
// Manager + konfigurasi provider gambar. Status jujur:
// preview memuat file proyek nyata dari workspace; model
// SLM GGUF bisa diunduh/diverifikasi/dihapus tetapi runtime
// inferensi GGUF belum terintegrasi (BLOCKED); AI lokal
// NaturalLanguage Apple berjalan offline sekarang.

struct WebsiteLocalAIView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var tab = 0

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("Bagian", selection: $tab) {
                    Text("Preview Website").tag(0)
                    Text("Model Lokal").tag(1)
                    Text("Provider Gambar").tag(2)
                    Text("Vault Login").tag(3)
                }
                .pickerStyle(.segmented)
                .padding(12)
                switch tab {
                case 1: LocalModelManagerView()
                case 2: ImageProviderSettingsView()
                case 3: BrowserVaultView172()
                default: WebsitePreviewView()
                }
            }
            .navigationTitle("Website & AI Lokal")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Tutup") { dismiss() }
                }
            }
        }
    }
}

// MARK: - Live preview

struct WebsitePreviewView: View {
    @State private var project = WebsiteBuilder168.lastProject()
    @State private var mobileWidth = true
    @State private var reloadToken = 0
    @State private var shareURL: URL?
    @State private var exportError: String?

    // Ronde168 fix compile: body dipecah sub-view agar
    // type-checker tidak timeout. Perilaku tidak berubah.
    var body: some View {
        VStack(spacing: 10) {
            if let project {
                headerView(project)
                actionsView(project)
                exportErrorView
                previewView(project)
            } else {
                emptyView
            }
        }
        .onAppear {
            project = WebsiteBuilder168.lastProject()
        }
    }

    @ViewBuilder
    private func headerView(_ project: (slug: String, indexURL: URL, dirURL: URL)) -> some View {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(project.slug).font(.headline)
                        Text("websites/\(project.slug)/index.html")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Picker("Lebar", selection: $mobileWidth) {
                        Text("Mobile").tag(true)
                        Text("Desktop").tag(false)
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 170)
                }
                .padding(.horizontal, 12)

    }

    @ViewBuilder
    private func actionsView(_ project: (slug: String, indexURL: URL, dirURL: URL)) -> some View {
                HStack {
                    Button {
                        reloadToken += 1
                        self.project = WebsiteBuilder168.lastProject()
                    } label: {
                        Label("Muat Ulang", systemImage: "arrow.clockwise")
                    }
                    Spacer()
                    Button {
                        do {
                            shareURL = try WebsiteBuilder168
                                .exportZip(slug: project.slug)
                            exportError = nil
                        } catch {
                            exportError = error.localizedDescription
                        }
                    } label: {
                        Label("Export ZIP", systemImage: "archivebox")
                    }
                    if let shareURL {
                        ShareLink(item: shareURL) {
                            Label("Bagikan", systemImage: "square.and.arrow.up")
                        }
                    }
                }
                .font(.subheadline)
                .padding(.horizontal, 12)

    }

    @ViewBuilder
    private var exportErrorView: some View {
                if let exportError {
                    Text(exportError)
                        .font(.caption).foregroundStyle(.red)
                        .padding(.horizontal, 12)
                }

    }

    @ViewBuilder
    private func previewView(_ project: (slug: String, indexURL: URL, dirURL: URL)) -> some View {
                GeometryReader { geo in
                    let width = mobileWidth
                        ? min(geo.size.width, 390) : geo.size.width
                    WebsiteWebView168(
                        indexURL: project.indexURL,
                        dirURL: project.dirURL,
                        reloadToken: reloadToken)
                        .frame(width: width, height: geo.size.height)
                        .frame(maxWidth: .infinity)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                        .overlay(
                            RoundedRectangle(cornerRadius: 10)
                                .stroke(Color.secondary.opacity(0.3)))
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 8)
    }

    private var emptyView: some View {
                ContentUnavailableView(
                    "Belum ada website",
                    systemImage: "globe",
                    description: Text(
                        "Minta agent membuat website di chat, "
                        + "mis. \"buatkan website portofolio\". "
                        + "Proyek nyata ditulis ke workspace dan "
                        + "preview-nya muncul di sini."))
    }
}

struct WebsiteWebView168: UIViewRepresentable {
    var indexURL: URL
    var dirURL: URL
    var reloadToken: Int

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        // Preview lokal: JS proyek sendiri boleh jalan,
        // tanpa akses file di luar folder proyek.
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.loadFileURL(indexURL, allowingReadAccessTo: dirURL)
        context.coordinator.lastToken = reloadToken
        context.coordinator.lastIndex = indexURL
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        if context.coordinator.lastToken != reloadToken
            || context.coordinator.lastIndex != indexURL {
            context.coordinator.lastToken = reloadToken
            context.coordinator.lastIndex = indexURL
            webView.loadFileURL(indexURL,
                                allowingReadAccessTo: dirURL)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator {
        var lastToken = -1
        var lastIndex: URL?
    }
}

// MARK: - Local Model Manager

@MainActor
@Observable
final class LocalModelDownloader168: NSObject,
    URLSessionDownloadDelegate {
    var progress: [String: Double] = [:]
    var statusText: [String: String] = [:]
    var downloadingID: String?
    private var session: URLSession?
    private var currentModel: LocalModel168?

    func download(_ model: LocalModel168) {
        guard downloadingID == nil,
              let url = URL(string: model.downloadURL) else { return }
        downloadingID = model.id
        currentModel = model
        progress[model.id] = 0
        statusText[model.id] = "Mengunduh…"
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForResource = 3600
        session = URLSession(configuration: config,
                             delegate: self, delegateQueue: .main)
        session?.downloadTask(with: url).resume()
    }

    nonisolated func urlSession(
        _ session: URLSession, downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64) {
        let fraction = totalBytesExpectedToWrite > 0
            ? Double(totalBytesWritten)
                / Double(totalBytesExpectedToWrite) : 0
        Task { @MainActor in
            if let id = self.downloadingID {
                self.progress[id] = fraction
            }
        }
    }

    nonisolated func urlSession(
        _ session: URLSession, downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL) {
        // Pindahkan sinkron sebelum file temp dihapus sistem.
        let tempCopy = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "bays-model-\(UUID().uuidString).gguf")
        do {
            try FileManager.default.moveItem(at: location,
                                             to: tempCopy)
        } catch {
            Task { @MainActor in
                self.finish(status: "Gagal menyimpan unduhan: "
                    + error.localizedDescription)
            }
            return
        }
        Task { @MainActor in
            self.install(tempCopy: tempCopy)
        }
    }

    nonisolated func urlSession(
        _ session: URLSession, task: URLSessionTask,
        didCompleteWithError error: Error?) {
        guard let error else { return }
        Task { @MainActor in
            self.finish(status: "Unduhan gagal: "
                + error.localizedDescription)
        }
    }

    private func install(tempCopy: URL) {
        guard let model = currentModel else { return }
        defer { try? FileManager.default.removeItem(at: tempCopy) }
        do {
            let attrs = try FileManager.default
                .attributesOfItem(atPath: tempCopy.path)
            let bytes = (attrs[.size] as? NSNumber)?.int64Value ?? 0
            guard bytes >= model.minBytes,
                  bytes <= model.maxBytes else {
                finish(status: "Ditolak: ukuran \(bytes) byte di "
                    + "luar rentang wajar model ini.")
                return
            }
            let head = try FileHandle(forReadingFrom: tempCopy)
                .readData(ofLength: 4)
            guard head == Data("GGUF".utf8) else {
                finish(status: "Ditolak: bukan file GGUF valid.")
                return
            }
            guard let sha = LocalModelCatalog168
                    .sha256Hex(ofFile: tempCopy) else {
                finish(status: "Gagal menghitung SHA-256.")
                return
            }
            let generation = PersistenceStore
                .currentRestoreGeneration
            let dir = try LocalModelCatalog168.modelsDirectory()
            let target = try LocalModelCatalog168.fileURL(for: model)
            try WorkspaceFS.mutate(generation: generation) {
                try FileManager.default.createDirectory(
                    at: dir, withIntermediateDirectories: true)
                if FileManager.default.fileExists(
                    atPath: target.path) {
                    try FileManager.default.removeItem(at: target)
                }
                try FileManager.default.moveItem(at: tempCopy,
                                                 to: target)
            }
            UserDefaults.standard.set(
                sha, forKey: "bays_local_model_sha168_\(model.id)")
            LocalModelCatalog168.selectedModelID = model.id
            finish(status: "Terunduh & terverifikasi GGUF, "
                + "SHA-256 \(String(sha.prefix(16)))… "
                + "Runtime inferensi GGUF belum terintegrasi "
                + "(BLOCKED).")
        } catch {
            finish(status: "Gagal memasang model: "
                + error.localizedDescription)
        }
    }

    private func finish(status: String) {
        if let id = downloadingID { statusText[id] = status }
        downloadingID = nil
        currentModel = nil
        session?.finishTasksAndInvalidate()
        session = nil
    }
}

struct LocalModelManagerView: View {
    @State private var downloader = LocalModelDownloader168()
    @State private var refreshToken = 0
    @State private var selectedID =
        LocalModelCatalog168.selectedModelID

    var body: some View {
        List {
            Section {
                Label("AI lokal aktif sekarang: NaturalLanguage "
                    + "Apple (embedding, sentimen, ringkasan, "
                    + "keyword) — offline, tanpa unduhan, lewat "
                    + "tool local_ai.",
                      systemImage: "checkmark.circle.fill")
                    .font(.subheadline)
                Label("Chat SLM GGUF: BLOCKED — model bisa "
                    + "diunduh & diverifikasi di sini, tetapi "
                    + "runtime llama.cpp belum terintegrasi, "
                    + "jadi model belum bisa menjawab chat. "
                    + "Tidak diklaim sebaliknya.",
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.subheadline)
                Text("Ukuran IPA tetap kecil (±8 MB); model "
                    + "diunduh terpisah sesudah install dan "
                    + "tersimpan di workspace local-models/.")
                    .font(.caption).foregroundStyle(.secondary)
            } header: {
                Text("Status inferensi lokal")
            }

            Section {
                ForEach(LocalModelCatalog168.models) { model in
                    modelRow(model)
                }
            } header: {
                Text("Katalog model SLM (unduhan terpisah)")
            }
        }
        .id(refreshToken)
    }

    // Ronde168 fix compile: modelRow dipecah sub-view.
    @ViewBuilder
    private func modelRow(_ model: LocalModel168) -> some View {
        let info = LocalModelCatalog168.installedInfo(model)
        VStack(alignment: .leading, spacing: 6) {
            modelHeaderView(model, info: info)
            modelStatusView(model, info: info)
            modelActionsView(model, info: info)
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private func modelHeaderView(
        _ model: LocalModel168, info: (installed: Bool, bytes: Int64, valid: Bool)) -> some View {
            HStack {
                Text(model.name).font(.headline)
                Spacer()
                if selectedID == model.id, info.installed {
                    Label("Dipilih", systemImage: "checkmark")
                        .font(.caption.weight(.semibold))
                }
            }
            Text("\(model.sizeLabel) · \(model.ramLabel)")
                .font(.caption)
            Text("Lisensi \(model.license) · \(model.sourceLabel)")
                .font(.caption).foregroundStyle(.secondary)
            Text(model.note)
                .font(.caption).foregroundStyle(.secondary)
    }

    @ViewBuilder
    private func modelStatusView(
        _ model: LocalModel168, info: (installed: Bool, bytes: Int64, valid: Bool)) -> some View {
            if info.installed {
                Text(info.valid
                    ? "Terpasang: \(info.bytes / 1_000_000) MB, "
                        + "GGUF valid. Runtime BLOCKED."
                    : "File ada (\(info.bytes / 1_000_000) MB) "
                        + "tetapi TIDAK valid; unduh ulang.")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(info.valid ? .green : .red)
            }
            if downloader.downloadingID == model.id {
                ProgressView(value: downloader.progress[model.id] ?? 0)
            }
            if let status = downloader.statusText[model.id] {
                Text(status).font(.caption)
            }
    }

    @ViewBuilder
    private func modelActionsView(
        _ model: LocalModel168, info: (installed: Bool, bytes: Int64, valid: Bool)) -> some View {
            HStack(spacing: 12) {
                Button(info.installed ? "Perbarui" : "Unduh") {
                    downloader.download(model)
                }
                .disabled(downloader.downloadingID != nil)
                if info.installed {
                    Button("Pilih") {
                        LocalModelCatalog168.selectedModelID = model.id
                        selectedID = model.id
                    }
                    Button("Hapus", role: .destructive) {
                        deleteModel(model)
                    }
                }
            }
            .font(.subheadline.weight(.semibold))
    }

    private func deleteModel(_ model: LocalModel168) {
        if let url = try? LocalModelCatalog168.fileURL(for: model) {
            try? FileManager.default.removeItem(at: url)
        }
        if selectedID == model.id {
            LocalModelCatalog168.selectedModelID = ""
            selectedID = ""
        }
        refreshToken += 1
    }
}

// MARK: - Provider gambar

struct ImageProviderSettingsView: View {
    @State private var apiKey = ""
    @State private var baseURL = ImageProvider168.baseURL
    @State private var modelName = ImageProvider168.modelName
    @State private var status = ImageProvider168.hasAPIKey
        ? "API key tersimpan di Keychain."
        : "Belum ada API key — tool image_generate akan "
            + "menjawab unavailable jujur."

    var body: some View {
        Form {
            Section {
                Text("Adapter OpenAI-compatible "
                    + "(/images/generations). Tanpa API key "
                    + "tidak ada gambar yang dibuat dan agent "
                    + "tidak akan mengklaim sebaliknya. Video "
                    + "generation belum ada providernya "
                    + "(BLOCKED).")
                    .font(.subheadline)
            }
            Section("Konfigurasi") {
                SecureField("API key provider gambar", text: $apiKey)
                TextField("Base URL (https)", text: $baseURL)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                TextField("Nama model gambar", text: $modelName)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                Button("Simpan") { save() }
                if ImageProvider168.hasAPIKey {
                    Button("Hapus API Key", role: .destructive) {
                        _ = KeychainStore.delete(
                            account: ImageProvider168.keychainAccount)
                        status = "API key dihapus dari Keychain."
                    }
                }
                Text(status).font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func save() {
        UserDefaults.standard.set(
            baseURL.trimmingCharacters(in: .whitespaces),
            forKey: ImageProvider168.baseURLKey)
        UserDefaults.standard.set(
            modelName.trimmingCharacters(in: .whitespaces),
            forKey: ImageProvider168.modelKey)
        let key = apiKey.trimmingCharacters(in: .whitespaces)
        if !key.isEmpty {
            let ok = KeychainStore.save(
                key, account: ImageProvider168.keychainAccount)
            status = ok
                ? "Tersimpan. API key di Keychain, "
                    + "konfigurasi provider aktif."
                : "Gagal menyimpan API key ke Keychain."
            apiKey = ""
        } else {
            status = "Konfigurasi disimpan (API key tidak diubah)."
        }
    }
}
