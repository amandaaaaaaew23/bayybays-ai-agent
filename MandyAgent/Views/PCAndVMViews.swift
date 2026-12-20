import SwiftUI
import UniformTypeIdentifiers
import UIKit

// MARK: - Panduan Instalasi Daemon PC (Ditampilkan saat PC belum terhubung)

struct PCDaemonSetupGuideCard: View {
    let accentColor: Color
    var buttonTint: Color? = nil
    var onAddPC: () -> Void
    @State private var copied = false

    static let installCommand = "cd pc-daemon && bash install.sh"

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "desktopcomputer.and.arrow.down")
                    .font(.title2)
                    .foregroundStyle(accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Hubungkan PC Ubuntu + Daemon 24/7")
                        .font(.headline)
                    Text("Kontrol terminal PTY, file, VM Incus/Docker, Ollama lokal, & cron 24/7.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("1. Pasang Tailscale gratis di Ubuntu & iPhone agar terhubung aman dari mana saja tanpa buka port router.")
                Text("2. Salin folder `pc-daemon/` dari repo aplikasi ini ke PC Ubuntu lalu jalankan:")
            }
            .font(.caption)
            .foregroundStyle(.secondary)

            HStack {
                Text(Self.installCommand)
                    .font(.caption.monospaced())
                    .lineLimit(1)
                Spacer()
                Button {
                    UIPasteboard.general.string = Self.installCommand
                    copied = true
                    Task { try? await Task.sleep(nanoseconds: 1_500_000_000); copied = false }
                } label: {
                    Label(copied ? "Tersalin" : "Salin", systemImage: copied ? "checkmark" : "doc.on.doc")
                        .font(.caption.weight(.semibold))
                }
            }
            .padding(10)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))

            Text("3. Skrip install.sh otomatis membuat systemd user service + mencetak IP & Token Pairing 256-bit.")
                .font(.caption)
                .foregroundStyle(.secondary)

            Button(action: onAddPC) {
                Label("Tambah PC Ubuntu Sekarang", systemImage: "plus.circle.fill")
                    .fontWeight(.semibold)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
            .tint(buttonTint ?? accentColor)
        }
        .padding(14)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.primary.opacity(0.08)))
    }
}

// MARK: - Tab "PC Saya" (PCDashboardView)

struct PCDashboardView: View {
    @Environment(AppStore.self) private var store
    @State private var editingPC: PCProfile?
    @State private var showAddPC = false
    @State private var showPTY = false
    @State private var showFiles = false
    @State private var showScreenshot = false
    @State private var quickExecCmd = ""
    @State private var showExecConfirm = false
    @State private var execOutput: String?
    @State private var isBusy = false
    @State private var pullModelName = ""
    @State private var ollamaNote: String?

    private var activePC: PCProfile? { store.settings.activePC }

    var body: some View {
        @Bindable var store = store
        NavigationStack {
            List {
                if store.settings.pcProfiles.isEmpty {
                    Section {
                        PCDaemonSetupGuideCard(accentColor: store.accentColor, buttonTint: store.prominentTint) {
                            showAddPC = true
                        }
                        .listRowInsets(EdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 8))
                        .listRowBackground(Color.clear)
                    }
                } else {
                    Section("PC Terdaftar") {
                        Picker("PC Aktif", selection: Binding(
                            get: { store.settings.activePC?.id ?? UUID() },
                            set: { newID in
                                store.settings.activePCID = newID
                                if let pc = store.settings.activePC {
                                    Task {
                                        await store.pcService.refreshStatus(for: pc)
                                        await store.pcService.refreshOllamaStatus(for: pc)
                                    }
                                }
                            }
                        )) {
                            ForEach(store.settings.pcProfiles) { pc in
                                Text("\(pc.name) (\(pc.host):\(pc.port))").tag(pc.id)
                            }
                        }

                        if let pc = activePC {
                            HStack {
                                let online = store.pcService.onlineByPC[pc.id] == true
                                Circle().fill(online ? Color.green : Color.orange).frame(width: 9, height: 9)
                                Text(online ? "Online" : "Belum terhubung / Offline")
                                    .font(.subheadline.weight(.semibold))
                                if let ms = store.pcService.latencyMsByPC[pc.id], online {
                                    Text("· \(ms) ms").font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button("Edit") { editingPC = pc }.font(.caption.weight(.semibold))
                                Button {
                                    Task { await refreshActivePC() }
                                } label: {
                                    Image(systemName: "arrow.clockwise")
                                }
                            }
                            if let err = store.pcService.lastErrorByPC[pc.id], !err.isEmpty {
                                Text(err).font(.caption).foregroundStyle(.red)
                            }
                        }
                    }

                    if let pc = activePC {
                        if let st = store.pcService.statusByPC[pc.id] {
                            Section("Metrik Sistem (\(st.hostname))") {
                                LabeledContent("OS", value: st.osName)
                                LabeledContent("Uptime / Load", value: "\(st.uptimeHuman) · \(st.loadAvg)")
                                metricBar("CPU (\(st.cpuCores) core)", percent: st.cpuPercent / 100.0,
                                          detail: String(format: "%.1f%%", st.cpuPercent))
                                metricBar("RAM", percent: Double(st.ramUsedMB) / Double(max(st.ramTotalMB, 1)),
                                          detail: "\(st.ramUsedMB) / \(st.ramTotalMB) MB")
                                metricBar("Disk", percent: st.diskUsedGB / max(st.diskTotalGB, 0.1),
                                          detail: String(format: "%.1f / %.1f GB", st.diskUsedGB, st.diskTotalGB))
                                if !st.topProcesses.isEmpty {
                                    DisclosureGroup("Top Proses (\(st.topProcesses.count))") {
                                        ForEach(st.topProcesses.prefix(6)) { p in
                                            HStack {
                                                Text(p.name).font(.caption.monospaced()).lineLimit(1)
                                                Spacer()
                                                Text(String(format: "CPU %.1f%% · RAM %.1f%%", p.cpuPercent, p.memPercent))
                                                    .font(.caption2).foregroundStyle(.secondary)
                                            }
                                        }
                                    }
                                }
                            }
                        }

                        Section("Aksi Remote PC") {
                            Button { showPTY = true } label: {
                                Label("Terminal Remote (WebSocket PTY)", systemImage: "terminal.fill")
                            }
                            Button { showFiles = true } label: {
                                Label("File Browser PC (Baca/Edit/Upload/Download)", systemImage: "folder.fill")
                            }
                            Button { showScreenshot = true } label: {
                                Label("Ambil Screenshot Layar PC", systemImage: "camera.viewfinder")
                            }
                            Button { store.showJobsSheet = true } label: {
                                Label("Jobs & Cron 24/7 + Notifikasi Telegram/ntfy", systemImage: "clock.badge.checkmark")
                            }
                            Button(role: .destructive) {
                                store.triggerPCEmergencyKillSwitch()
                            } label: {
                                Label("Kill-Switch Darurat 1-Tap (Putus PTY & Kunci Tool Agent PC)", systemImage: "xmark.octagon.fill")
                            }
                        }

                        // Ollama Lokal Manager (v3)
                        Section {
                            let ollama = store.pcService.ollamaStatusByPC[pc.id]
                            HStack {
                                Label(
                                    (ollama?.running == true) ? "Ollama Aktif" : "Ollama Belum Aktif / Belum Dicek",
                                    systemImage: "brain.head.profile"
                                )
                                .foregroundStyle((ollama?.running == true) ? .green : .secondary)
                                Spacer()
                                Button("Cek") {
                                    Task { _ = await store.pcService.refreshOllamaStatus(for: pc) }
                                }
                                .font(.caption.weight(.semibold))
                            }
                            if let ollama {
                                LabeledContent("Rekomendasi RAM (\(ollama.ramTotalMB) MB)", value: ollama.recommendedModel)
                                    .font(.caption)
                                if !ollama.models.isEmpty {
                                    Picker("Model Secret / Lokal", selection: $store.settings.pcOllamaModel) {
                                        Text("Otomatis (\(ollama.models.first ?? "default"))").tag("")
                                        ForEach(ollama.models, id: \.self) { m in
                                            Text(m).tag(m)
                                        }
                                    }
                                }
                                HStack {
                                    TextField("Tarik model (mis. \(ollama.recommendedModel))", text: $pullModelName)
                                        .autocapitalization(.none).autocorrectionDisabled()
                                        .font(.caption.monospaced())
                                    Button("Pull") {
                                        let mdl = pullModelName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                            ? ollama.recommendedModel
                                            : pullModelName.trimmingCharacters(in: .whitespacesAndNewlines)
                                        Task {
                                            ollamaNote = try? await store.pcService.pullOllamaModel(pc: pc, model: mdl)
                                        }
                                    }
                                    .buttonStyle(.bordered)
                                }
                                if !ollama.pullStatus.isEmpty {
                                    Text(ollama.pullStatus).font(.caption2).foregroundStyle(.secondary)
                                }
                                if let ollamaNote {
                                    Text(ollamaNote).font(.caption2).foregroundStyle(store.accentColor)
                                }
                            }
                        } header: { Text("Ollama Lokal PC (100% Privat untuk Mode Secret)") }

                        Section("Exec Perintah Cepat (Dengan Konfirmasi)") {
                            HStack {
                                TextField("Contoh: uname -a && uptime", text: $quickExecCmd)
                                    .font(.callout.monospaced())
                                    .autocapitalization(.none).autocorrectionDisabled()
                                Button("Jalankan") {
                                    showExecConfirm = true
                                }
                                .disabled(quickExecCmd.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isBusy)
                            }
                            if let execOutput {
                                Text(execOutput)
                                    .font(.caption.monospaced())
                                    .textSelection(.enabled)
                            }
                        }
                    }
                }
            }
            .navigationTitle("PC Saya")
            .baysScrollBottomInset()
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showAddPC = true } label: {
                        Image(systemName: "plus")
                    }
                }
            }
            .task {
                await refreshActivePC()
            }
            .sheet(isPresented: $showAddPC) {
                NavigationStack {
                    PCProfileEditorSheet(existing: nil)
                }
            }
            .sheet(item: $editingPC) { pc in
                NavigationStack {
                    PCProfileEditorSheet(existing: pc)
                }
            }
            .fullScreenCover(isPresented: $showPTY) {
                if let pc = activePC {
                    RemotePTYTerminalView(pc: pc, targetContainer: "")
                }
            }
            .sheet(isPresented: $showFiles) {
                if let pc = activePC {
                    NavigationStack {
                        PCFileBrowserView(pc: pc)
                    }
                }
            }
            .sheet(isPresented: $showScreenshot) {
                if let pc = activePC {
                    NavigationStack {
                        PCScreenshotSheet(pc: pc)
                    }
                }
            }
            .confirmationDialog(
                "Jalankan perintah di PC \(activePC?.name ?? "Ubuntu")?",
                isPresented: $showExecConfirm,
                titleVisibility: .visible
            ) {
                Button("Jalankan di PC", role: .destructive) {
                    Task { await runConfirmedExec() }
                }
                Button("Batal", role: .cancel) {}
            } message: {
                Text(quickExecCmd)
            }
        }
        .tint(store.prominentTint)
    }

    private func metricBar(_ title: String, percent: Double, detail: String) -> some View {
        let clamped = min(max(percent, 0), 1)
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title).font(.caption)
                Spacer()
                Text(detail).font(.caption.monospaced()).foregroundStyle(.secondary)
            }
            ProgressView(value: clamped)
                .tint(clamped > 0.85 ? .red : (clamped > 0.65 ? .orange : store.accentColor))
        }
    }

    private func refreshActivePC() async {
        guard let pc = activePC else { return }
        _ = await store.pcService.refreshStatus(for: pc)
        _ = await store.pcService.refreshOllamaStatus(for: pc)
    }

    private func runConfirmedExec() async {
        guard let pc = activePC else { return }
        let cmd = quickExecCmd.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cmd.isEmpty else { return }
        isBusy = true
        defer { isBusy = false }
        do {
            let res = try await store.pcService.execCommand(pc: pc, command: cmd, timeoutSec: 30, origin: "user_ui")
            execOutput = "[Exit \(res.exitCode)]\n\(res.stdout)\(res.stderr.isEmpty ? "" : "\n[STDERR]\n\(res.stderr)")"
        } catch {
            execOutput = "Gagal: \(error.localizedDescription)"
        }
    }
}

// MARK: - Editor Profil PC

struct PCProfileEditorSheet: View {
    let existing: PCProfile?
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    @State private var name = "PC Ubuntu"
    @State private var host = "100.64.0.1"
    @State private var port = 8788
    @State private var useTLS = false
    @State private var allowAgentTools = true
    @State private var token = ""
    @State private var showToken = false
    // Ronde 28 (C5): token pairing terkunci sementara -> field token
    // nonaktif dan Simpan TIDAK menulis token (kosong dari load gagal
    // bukan hapus token); host/port non-secret tetap bisa disimpan.
    // Hapus token hanya lewat tombol eksplisit saat Keychain terbaca.
    @State private var tokenTemporarilyUnavailable = false
    @State private var savedToken = ""
    @State private var pendingTokenDeletion = false
    // ronde33-confirm-delete-secret
    @State private var confirmDeletePC = false

    var body: some View {
        Form {
            Section("Identitas & Alamat (Tailscale / LAN)") {
                TextField("Nama PC", text: $name)
                TextField("Host / IP Tailscale", text: $host)
                    .autocapitalization(.none).autocorrectionDisabled()
                    .font(.callout.monospaced())
                NumberInputRow(label: "Port Daemon", unit: "", value: $port, range: 1...65535)
                Toggle("Gunakan HTTPS / WSS (Tailscale Cert)", isOn: $useTLS)
            }
            Section("Keamanan Pairing (Keychain)") {
                HStack {
                    if showToken {
                        TextField("Token Pairing Daemon", text: $token)
                            .autocapitalization(.none).autocorrectionDisabled()
                            .font(.caption.monospaced())
                    } else {
                        SecureField("Token Pairing Daemon", text: $token)
                    }
                    Button { showToken.toggle() } label: {
                        Image(systemName: showToken ? "eye.slash" : "eye")
                    }
                    .disabled(tokenTemporarilyUnavailable)
                }
                .disabled(tokenTemporarilyUnavailable)
                .onChange(of: token) { _, newValue in
                    if !newValue.isEmpty { pendingTokenDeletion = false }
                }
                if tokenTemporarilyUnavailable {
                    Text("Keychain terkunci sementara — token pairing tidak ditampilkan dan tidak akan diubah saat Simpan. Buka kunci perangkat; token dimuat ulang otomatis.")
                        .font(.caption).foregroundStyle(.secondary)
                } else if pendingTokenDeletion {
                    Text("Token pairing akan dihapus saat Simpan ditekan.")
                        .font(.caption).foregroundStyle(.secondary)
                } else if token.isEmpty, !savedToken.isEmpty {
                    Text("Token kosong tidak menghapus token lama. Gunakan tombol Hapus token pairing bila memang ingin menghapus.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if existing != nil, !savedToken.isEmpty, !pendingTokenDeletion {
                    Button(role: .destructive) {
                        pendingTokenDeletion = true
                        token = ""
                    } label: {
                        Label("Hapus token pairing", systemImage: "key.slash")
                    }
                    .disabled(tokenTemporarilyUnavailable)
                }
                Toggle("Izinkan Agent memanggil tool pc_* & vm_* (tetap wajib konfirmasi)", isOn: $allowAgentTools)
            }
            if let existing {
                Section {
                    // ronde33-confirm-delete-secret
                    Button(role: .destructive) {
                        confirmDeletePC = true
                    } label: {
                        Label("Hapus PC ini", systemImage: "trash")
                    }
                    // Terkunci: delete Keychain bisa gagal diam-diam dan
                    // token jadi yatim; tunda sampai terbaca.
                    .disabled(tokenTemporarilyUnavailable)
                }
            }
        }
        .confirmationDialog("Hapus PC \(existing?.name ?? "")?",
                            isPresented: $confirmDeletePC,
                            titleVisibility: .visible) {
            Button("Hapus PC & Token Pairing", role: .destructive) {
                guard let existing else { return }
                // RONDE39_KEYCHAIN_BOOL: token terbukti terhapus dulu.
                guard KeychainStore.delete(account: existing.keychainAccount) else {
                    store.showToast("Token pairing gagal dihapus dari Keychain; profil PC dipertahankan.",
                                    icon: "exclamationmark.triangle.fill", isError: true)
                    return
                }
                store.settings.pcProfiles.removeAll { $0.id == existing.id }
                if store.settings.activePCID == existing.id {
                    store.settings.activePCID = store.settings.pcProfiles.first?.id
                }
                dismiss()
            }
            Button("Batal", role: .cancel) {}
        } message: {
            Text("Profil PC \(existing?.name ?? "") beserta token pairing-nya di Keychain ikut terhapus permanen dan tidak bisa dipulihkan.")
        }
        .navigationTitle(existing == nil ? "Tambah PC" : "Edit PC")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button("Batal") { dismiss() }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button("Simpan") {
                    let cleanHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !cleanHost.isEmpty else { return }
                    let profile = PCProfile(
                        id: existing?.id ?? UUID(),
                        name: name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "PC Ubuntu" : name,
                        host: cleanHost,
                        port: port,
                        useTLS: useTLS,
                        allowAgentTools: allowAgentTools
                    )
                    // Ronde 28 (C5): terkunci = token tidak disentuh
                    // sama sekali. Kosong tanpa tombol eksplisit =
                    // token lama dipertahankan, bukan dihapus.
                    // RONDE39_KEYCHAIN_BOOL: token dulu; gagal = profil
                    // tidak di-commit, sheet tidak ditutup, error terang.
                    if !tokenTemporarilyUnavailable {
                        let tokenOK: Bool
                        if pendingTokenDeletion {
                            tokenOK = KeychainStore.delete(account: profile.keychainAccount)
                        } else if !token.isEmpty, token != savedToken {
                            tokenOK = store.pcService.saveToken(token, for: profile)
                        } else {
                            tokenOK = true
                        }
                        guard tokenOK else {
                            store.showToast("Token pairing gagal disimpan/dihapus di Keychain; profil PC tidak diubah.",
                                            icon: "exclamationmark.triangle.fill", isError: true)
                            return
                        }
                        savedToken = pendingTokenDeletion ? "" : (token.isEmpty ? savedToken : token)
                        pendingTokenDeletion = false
                    }
                    if let idx = store.settings.pcProfiles.firstIndex(where: { $0.id == profile.id }) {
                        store.settings.pcProfiles[idx] = profile
                    } else {
                        store.settings.pcProfiles.append(profile)
                    }
                    store.settings.activePCID = profile.id
                    Task {
                        await store.pcService.refreshStatus(for: profile)
                        await store.pcService.refreshOllamaStatus(for: profile)
                    }
                    dismiss()
                }
                .fontWeight(.semibold)
            }
        }
        .onAppear {
            if let existing {
                name = existing.name
                host = existing.host
                port = existing.port
                useTLS = existing.useTLS
                allowAgentTools = existing.allowAgentTools
                reloadTokenFromKeychain()
            }
        }
        // Reload token sesudah unlock, hanya bila draft belum disentuh.
        .onReceive(NotificationCenter.default.publisher(
            for: UIApplication.protectedDataDidBecomeAvailableNotification)) { _ in
            if tokenTemporarilyUnavailable, token == savedToken {
                reloadTokenFromKeychain()
            }
        }
    }

    private func reloadTokenFromKeychain() {
        guard let existing else { return }
        let tokenStatus = KeychainStore.loadStatus(account: existing.keychainAccount)
        tokenTemporarilyUnavailable = tokenStatus.isTemporarilyUnavailable
        savedToken = tokenStatus.value ?? ""
        token = savedToken
        pendingTokenDeletion = false
    }
}

// MARK: - Terminal Remote WebSocket PTY + Extra Keys Bar

struct RemotePTYTerminalView: View {
    let pc: PCProfile
    let targetContainer: String
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var pty = PCPTYSession()
    @State private var inputLine = ""

    private let extraKeys: [(label: String, code: String)] = [
        ("Esc", "ESC"),
        ("Tab", "TAB"),
        ("↑", "UP"),
        ("↓", "DOWN"),
        ("←", "LEFT"),
        ("→", "RIGHT"),
        ("Ctrl+C", "CTRL_C"),
        ("Ctrl+D", "CTRL_D"),
        ("Ctrl+L", "CTRL_L"),
    ]

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ptyStatusBar
                ptyScreen
                ptyExtraKeysBar
                ptyInputBar
            }
            .navigationTitle(targetContainer.isEmpty ? "PTY \(pc.name)" : "Console \(targetContainer)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(role: .destructive) {
                        store.triggerPCEmergencyKillSwitch()
                        dismiss()
                    } label: {
                        Label("Kill-Switch", systemImage: "xmark.octagon.fill")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.red)
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Tutup") {
                        pty.disconnect()
                        dismiss()
                    }
                }
            }
            .onAppear {
                store.pcService.registerPTYSession(pty)
                pty.connect(pc: pc, token: store.pcService.token(for: pc), target: targetContainer)
            }
            .onDisappear {
                pty.disconnect()
                store.pcService.unregisterPTYSession(pty)
            }
        }
    }

    // Sub-ekspresi terpisah: body utuh timeout type-check (error compile CI #2).
    private var ptyStatusBar: some View {
        // Status koneksi PTY
        HStack {
            Circle().fill(pty.isConnected ? Color.green : Color.red).frame(width: 8, height: 8)
            Text(pty.statusMessage).font(.caption.monospaced()).foregroundStyle(.gray)
            Spacer()
            Button("Reconnect") {
                pty.reconnect()
            }
            .font(.caption.weight(.semibold))
        }
        .padding(.horizontal, 12).padding(.vertical, 6)
        .background(Color(red: 0.08, green: 0.09, blue: 0.12))
    }

    // Sub-ekspresi terpisah: body utuh timeout type-check (error compile CI #2).
    private var ptyScreen: some View {
        // Layar PTY
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Text(ManualTerminalView.renderANSI(pty.screenText.isEmpty ? "(Menunggu output PTY…)\n" : pty.screenText, defaultError: false))
                        .font(.system(size: 12.5, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                    Color.clear.frame(height: 1).id("ptyBottom")
                }
                .padding(10)
            }
            .background(Color.black)
            .scrollDismissesKeyboard(.interactively)
            .onTapGesture {
                KeyboardHelper.dismiss()
            }
            .onChange(of: pty.screenText) { _, _ in
                proxy.scrollTo("ptyBottom", anchor: .bottom)
            }
        }
    }

    // Sub-ekspresi terpisah: body utuh timeout type-check (error compile CI #2).
    private var ptyExtraKeysBar: some View {
        // Extra Keys Bar (Esc, Ctrl, Tab, Panah)
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                Button {
                    pty.ctrlArmed.toggle()
                    store.haptic()
                } label: {
                    Text("Ctrl")
                        .font(.caption.monospaced().weight(.bold))
                        .foregroundStyle(pty.ctrlArmed ? .black : .white)
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(pty.ctrlArmed ? Color.yellow : Color.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 6))
                }
                ForEach(extraKeys, id: \.code) { k in
                    Button {
                        pty.sendSpecialKey(k.code)
                        store.haptic()
                    } label: {
                        Text(k.label)
                            .font(.caption.monospaced())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10).padding(.vertical, 6)
                            .background(Color.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 6))
                    }
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
        }
        .background(Color(red: 0.10, green: 0.11, blue: 0.15))
    }

    // Sub-ekspresi terpisah: body utuh timeout type-check (error compile CI #2).
    private var ptyInputBar: some View {
        // Input baris ke PTY
        HStack(spacing: 8) {
            TextField("Kirim perintah / teks ke PTY…", text: $inputLine)
                .font(.system(size: 14, design: .monospaced))
                .foregroundStyle(.white)
                .autocapitalization(.none).autocorrectionDisabled()
                .submitLabel(.send)
                .onSubmit {
                    pty.sendText(inputLine + "\n")
                    inputLine = ""
                }
            Button("Enter") {
                pty.sendText(inputLine + "\n")
                inputLine = ""
            }
            .font(.caption.weight(.bold))
            .buttonStyle(.borderedProminent)
            .tint(.green)
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(Color(red: 0.07, green: 0.08, blue: 0.11))
    }
}

// MARK: - File Browser PC (List, Read, Edit, Mkdir, Delete, Upload, Download Kecil)

struct PCFileBrowserView: View {
    let pc: PCProfile
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    @State private var currentPath = "~"
    @State private var items: [PCFileItem] = []
    @State private var statusNote: String?
    @State private var editingFilePath: String?
    @State private var editingContent = ""
    @State private var showNewFolderAlert = false
    @State private var newFolderName = ""
    @State private var showUploadImporter = false
    @State private var shareFile: ExportFile?
    @State private var pendingDeleteItem: PCFileItem?
    @State private var fileActionBusy = false
    @State private var loadGeneration = 0
    @State private var editSaving = false
    @State private var editSaveError: String?

    var body: some View {
        List {
            Section {
                HStack {
                    TextField("Path direktori", text: $currentPath)
                        .font(.caption.monospaced())
                        .autocapitalization(.none).autocorrectionDisabled()
                        .onSubmit { Task { await loadDir(currentPath) } }
                    Button("Buka") { Task { await loadDir(currentPath) } }
                        .font(.caption.weight(.semibold))
                }
                HStack(spacing: 12) {
                    Button {
                        let parent = (currentPath as NSString).deletingLastPathComponent
                        Task { await loadDir(parent.isEmpty ? "/" : parent) }
                    } label: {
                        Label("Naik (..)", systemImage: "arrow.up.doc")
                    }
                    Spacer()
                    Button { showNewFolderAlert = true } label: {
                        Label("Folder", systemImage: "folder.badge.plus")
                    }
                    Button { showUploadImporter = true } label: {
                        Label("Upload", systemImage: "arrow.up.circle")
                    }
                }
                .font(.caption)
                if let statusNote {
                    Text(statusNote).font(.caption2).foregroundStyle(.secondary)
                }
            }

            Section("Isi Direktori (\(items.count))") {
                ForEach(items) { item in
                    HStack {
                        Image(systemName: item.isDir ? "folder.fill" : "doc.text")
                            .foregroundStyle(item.isDir ? store.accentColor : .secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.name).font(.callout)
                            Text(item.isDir ? "Folder" : "\(item.size) byte · \(item.modifiedAt)")
                                .font(.caption2).foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    .contentShape(Rectangle())
                    .onTapGesture {
                        if item.isDir {
                            Task { await loadDir(item.path) }
                        } else {
                            Task { await openTextFile(item.path) }
                        }
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        if !item.isDir {
                            Button {
                                Task { await downloadFile(item.path) }
                            } label: {
                                Label("Unduh", systemImage: "arrow.down.circle")
                            }
                            .tint(.blue)
                            .disabled(fileActionBusy)
                        }
                        Button(role: .destructive) {
                            pendingDeleteItem = item
                        } label: {
                            Label("Hapus", systemImage: "trash")
                        }
                        .disabled(fileActionBusy)
                    }
                }
            }
        }
        .navigationTitle("File PC (\(pc.name))")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Selesai") { dismiss() }
            }
        }
        .task { await loadDir(currentPath) }
        .confirmationDialog(
            "Hapus \(pendingDeleteItem?.name ?? "item ini") dari PC?",
            isPresented: Binding(get: { pendingDeleteItem != nil },
                                 set: { if !$0 { pendingDeleteItem = nil } }),
            titleVisibility: .visible) {
            Button("Hapus Permanen", role: .destructive) {
                guard let item = pendingDeleteItem, !fileActionBusy else { return }
                pendingDeleteItem = nil
                fileActionBusy = true
                Task {
                    do {
                        statusNote = try await store.pcService.deleteFile(pc: pc, path: item.path)
                    } catch {
                        statusNote = "Gagal menghapus \(item.name): \(error.localizedDescription)"
                    }
                    fileActionBusy = false
                    await loadDir(currentPath)
                }
            }
            Button("Batal", role: .cancel) { pendingDeleteItem = nil }
        } message: {
            Text(pendingDeleteItem?.path ?? "")
        }
        .accessibilityIdentifier("ronde31-confirm-delete-file")
        .alert("Buat Folder Baru", isPresented: $showNewFolderAlert) {
            TextField("Nama folder", text: $newFolderName)
            Button("Batal", role: .cancel) {}
            Button("Buat") {
                let target = currentPath.hasSuffix("/") ? (currentPath + newFolderName) : (currentPath + "/" + newFolderName)
                newFolderName = ""
                Task {
                    statusNote = try? await store.pcService.makeDir(pc: pc, path: target)
                    await loadDir(currentPath)
                }
            }
        }
        .fileImporter(isPresented: $showUploadImporter, allowedContentTypes: [.item]) { res in
            guard case .success(let url) = res else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let data: Data
            do {
                data = try CappedFile.data(at: url, maxBytes: CappedFile.pcUploadMaxBytes)
            } catch {
                statusNote = "Gagal upload: \(error.localizedDescription)"
                return
            }
            let target = currentPath.hasSuffix("/") ? (currentPath + url.lastPathComponent) : (currentPath + "/" + url.lastPathComponent)
            Task {
                do {
                    statusNote = try await store.pcService.uploadSmallFile(pc: pc, targetPath: target, data: data)
                    await loadDir(currentPath)
                } catch {
                    statusNote = "Gagal upload: \(error.localizedDescription)"
                }
            }
        }
        .sheet(isPresented: Binding(
            get: { editingFilePath != nil },
            set: { if !$0 { editingFilePath = nil } }
        )) {
            NavigationStack {
                VStack(spacing: 0) {
                    TextEditor(text: $editingContent)
                        .font(.caption.monospaced())
                        .padding(10)
                    if let editSaveError {
                        Text(editSaveError).font(.caption).foregroundStyle(.red)
                            .padding(.horizontal, 12).padding(.bottom, 8)
                    }
                }
                    .navigationTitle((editingFilePath as NSString?)?.lastPathComponent ?? "Edit File")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) {
                            Button("Batal") { editingFilePath = nil }
                                .disabled(editSaving)
                        }
                        ToolbarItem(placement: .topBarTrailing) {
                            // ronde31-edit-checked: sheet hanya tutup
                            // sesudah simpan sukses; gagal = error tampil.
                            Button(editSaving ? "Menyimpan…" : "Simpan ke PC") {
                                guard let path = editingFilePath, !editSaving else { return }
                                let bodyToSave = editingContent
                                editSaving = true
                                editSaveError = nil
                                Task {
                                    do {
                                        statusNote = try await store.pcService.writeFile(pc: pc, path: path, content: bodyToSave)
                                        editSaving = false
                                        editingFilePath = nil
                                        await loadDir(currentPath)
                                    } catch {
                                        editSaving = false
                                        editSaveError = "Gagal menyimpan: \(error.localizedDescription)"
                                    }
                                }
                            }
                            .fontWeight(.semibold)
                            .disabled(editSaving)
                        }
                    }
            }
        }
        .sheet(item: $shareFile) { f in ShareSheet(items: [f.url]) }
    }

    private func loadDir(_ path: String) async {
        // ronde31-loaddir-generation: respons basi tidak menimpa
        // direktori yang lebih baru diminta user.
        loadGeneration += 1
        let generation = loadGeneration
        do {
            let (resolved, list) = try await store.pcService.listFiles(pc: pc, path: path)
            guard generation == loadGeneration else { return }
            currentPath = resolved
            items = list
        } catch {
            guard generation == loadGeneration else { return }
            statusNote = "Gagal memuat direktori: \(error.localizedDescription)"
        }
    }

    private func openTextFile(_ path: String) async {
        do {
            editingContent = try await store.pcService.readFile(pc: pc, path: path)
            editingFilePath = path
        } catch {
            statusNote = "Tidak dapat membaca teks: \(error.localizedDescription)"
        }
    }

    private func downloadFile(_ path: String) async {
        do {
            let (name, data) = try await store.pcService.downloadSmallFile(pc: pc, path: path)
            try DiskGuard.requireFree(neededBytes: Int64(data.count))
            // ronde31-download-safename: nama dari daemon tidak boleh
            // mengandung path traversal.
            var safeName = (name as NSString).lastPathComponent
            if safeName.isEmpty || safeName == "." || safeName == ".." {
                safeName = "unduhan.bin"
            }
            let tempURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("\(UUID().uuidString)-\(safeName)")
            try data.write(to: tempURL, options: .atomic)
            shareFile = ExportFile(url: tempURL)
        } catch {
            statusNote = "Gagal mengunduh: \(error.localizedDescription)"
        }
    }
}

// MARK: - Screenshot PC Sheet

struct PCScreenshotSheet: View {
    let pc: PCProfile
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var image: UIImage?
    @State private var status = "Mengambil tangkapan layar PC…"

    var body: some View {
        VStack(spacing: 14) {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .padding()
                Button {
                    // ronde31-screenshot-checked
                    do {
                        guard let data = image.jpegData(compressionQuality: 0.85) else {
                            status = "Gagal membuat JPEG screenshot."
                            return
                        }
                        // RONDE40_WORKSPACE_EPOCH: generasi sebelum resolve.
                        let generation = PersistenceStore.currentRestoreGeneration
                        let url = try WorkspaceFS.resolveSafeURL("pc_capture.jpg")
                        // RONDE40_FILE_WRITE_GATE: mutasi atomik terhadap
                        // fence restore (pola JSRuntimeEngine fs.write).
                        try WorkspaceFS.mutate(generation: generation) {
                            try data.write(to: url, options: .atomic)
                        }
                        status = "Tersimpan di AgentWorkspace/pc_capture.jpg"
                    } catch {
                        status = "Gagal menyimpan: \(error.localizedDescription)"
                    }
                } label: {
                    Label("Simpan ke Workspace", systemImage: "square.and.arrow.down")
                }
                .buttonStyle(.borderedProminent)
            } else {
                Spacer()
                ProgressView()
                Text(status).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).padding()
                Spacer()
            }
            Text(status).font(.caption).foregroundStyle(.secondary)
        }
        .navigationTitle("Screenshot \(pc.name)")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button(" Segarkan") { Task { await capture() } }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button("Tutup") { dismiss() }
            }
        }
        .task { await capture() }
    }

    private func capture() async {
        status = "Meminta screenshot dari daemon…"
        do {
            let res = try await store.pcService.captureScreenshot(pc: pc)
            if res.ok, let b64 = res.imageBase64,
               let data = CappedBase64.decode(b64, maxDecodedBytes: CappedBase64.pcMaxBytes),
               let ui = CappedImage.decode(data, maxPixelSize: CappedImage.pcScreenshotMaxPixel,
                                           maxInputBytes: CappedBase64.pcMaxBytes) {
                image = ui
                status = "Tangkapan layar berhasil (\(data.count / 1024) KB)"
            } else {
                status = res.errorMessage ?? "Layar PC headless atau terkunci (\(res.status))."
            }
        } catch {
            status = "Gagal: \(error.localizedDescription)"
        }
    }
}

// MARK: - Tab "VM" (Incus KVM/LXC & Docker Orchestrator + Ephemeral Sandbox)

struct VMOrchestratorView: View {
    @Environment(AppStore.self) private var store
    @State private var showCreateVM = false
    @State private var showAddPC = false
    @State private var consoleTarget: String?
    @State private var snapshotVM: VMInstanceInfo?
    @State private var sandboxCmd = "uname -a && cat /etc/os-release | head -n 3"
    @State private var sandboxTemplate = "alpine"
    @State private var sandboxAirgap = true
    @State private var sandboxResult: String?
    @State private var isRunningSandbox = false
    @State private var statusBanner: String?
    @State private var pendingDeleteVM: VMInstanceInfo?
    @State private var vmBusyKeys: Set<String> = []
    // ronde33-confirm-vm-stop
    @State private var pendingVMAction: (vm: VMInstanceInfo, action: String)?

    private var activePC: PCProfile? { store.settings.activePC }
    private var instances: [VMInstanceInfo] {
        guard let pc = activePC else { return [] }
        return store.pcService.vmInstancesByPC[pc.id] ?? []
    }

    var body: some View {
        NavigationStack {
            List {
                if let pc = activePC {
                    if let statusBanner {
                        Section {
                            Text(statusBanner).font(.caption).foregroundStyle(store.accentColor)
                        }
                    }

                    Section("Instance VM & Container (\(pc.name))") {
                        if instances.isEmpty {
                            Text("Belum ada instance Incus/Docker atau tekan tombol segarkan di kanan atas.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        ForEach(instances) { vm in
                            VStack(alignment: .leading, spacing: 8) {
                                HStack {
                                    Text(vm.name).font(.headline)
                                    Text(vm.engine)
                                        .font(.caption2.weight(.semibold))
                                        .padding(.horizontal, 6).padding(.vertical, 2)
                                        .background(Color.primary.opacity(0.08), in: Capsule())
                                    Spacer()
                                    Text(vm.status)
                                        .font(.caption.weight(.bold))
                                        .foregroundStyle(vm.status.lowercased().contains("run") ? .green : .secondary)
                                }
                                Text("IP: \(vm.ipv4) · CPU: \(vm.cpuLimit) · RAM: \(vm.ramLimit)")
                                    .font(.caption).foregroundStyle(.secondary)

                                // ronde31-vm-inflight: aksi VM nonaktif
                                // selama aksi VM yang sama berjalan.
                                let vmBusy = vmBusyKeys.contains("\(vm.engine):\(vm.name)")
                                HStack(spacing: 10) {
                                    Button("Start") { vmAct(vm, "start") }
                                    // ronde33-confirm-vm-stop
                                    Button("Stop") { pendingVMAction = (vm, "stop") }
                                    Button("Restart") { pendingVMAction = (vm, "restart") }
                                    Button("Console") {
                                        consoleTarget = "\(vm.engine):\(vm.name)"
                                    }
                                    Button("Snapshot") {
                                        snapshotVM = vm
                                    }
                                    Spacer()
                                    Button(role: .destructive) {
                                        pendingDeleteVM = vm
                                    } label: {
                                        Image(systemName: "trash")
                                    }
                                }
                                .disabled(vmBusy)
                                .font(.caption.weight(.semibold))
                                .buttonStyle(.borderless)
                            }
                            .padding(.vertical, 4)
                        }

                        Button {
                            showCreateVM = true
                        } label: {
                            Label("Buat VM / Container Baru", systemImage: "plus.circle.fill")
                        }
                    }

                    Section {
                        Picker("Template Cepat", selection: $sandboxTemplate) {
                            Text("Alpine (Cepat)").tag("alpine")
                            Text("Ubuntu 24.04").tag("ubuntu")
                            Text("Debian 12").tag("debian")
                            Text("Python 3.12").tag("python")
                        }
                        Toggle("Airgap (Tanpa Akses Jaringan)", isOn: $sandboxAirgap)
                        TextField("Perintah sekali pakai", text: $sandboxCmd, axis: .vertical)
                            .font(.caption.monospaced())
                            .autocapitalization(.none).autocorrectionDisabled()
                        Button {
                            Task { await executeSandbox(pc: pc) }
                        } label: {
                            if isRunningSandbox {
                                HStack { ProgressView(); Text("Menjalankan & menghapus sandbox…") }
                            } else {
                                Label("Jalankan di Sandbox Sekali Pakai", systemImage: "cube.transparent")
                            }
                        }
                        .disabled(isRunningSandbox || sandboxCmd.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                        if let sandboxResult {
                            Text(sandboxResult)
                                .font(.caption.monospaced())
                                .textSelection(.enabled)
                        }
                    } header: { Text("Sandbox Sekali Pakai (Buat -> Exec -> Hapus Otomatis)") }
                } else {
                    Section {
                        PCDaemonSetupGuideCard(accentColor: store.accentColor, buttonTint: store.prominentTint) {
                            showAddPC = true
                        }
                        .listRowInsets(EdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 8))
                        .listRowBackground(Color.clear)
                    }
                }
            }
            .navigationTitle("VM & Container")
            .baysScrollBottomInset()
            .toolbar {
                if let pc = activePC {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            Task { _ = try? await store.pcService.refreshVMs(for: pc) }
                        } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                    }
                }
            }
            .task {
                if let pc = activePC {
                    _ = try? await store.pcService.refreshVMs(for: pc)
                }
            }
            .confirmationDialog(
                "Hapus VM \(pendingDeleteVM?.name ?? "")?",
                isPresented: Binding(get: { pendingDeleteVM != nil },
                                     set: { if !$0 { pendingDeleteVM = nil } }),
                titleVisibility: .visible) {
                Button("Hapus Permanen", role: .destructive) {
                    if let vm = pendingDeleteVM {
                        pendingDeleteVM = nil
                        vmAct(vm, "delete")
                    }
                }
                Button("Batal", role: .cancel) { pendingDeleteVM = nil }
            } message: {
                Text("Instance \(pendingDeleteVM?.engine ?? "") \(pendingDeleteVM?.name ?? "") akan dihapus permanen dari PC.")
            }
            .accessibilityIdentifier("ronde31-confirm-delete-vm")
            .confirmationDialog(
                "\(pendingVMAction?.action == "restart" ? "Restart" : "Stop") VM \(pendingVMAction?.vm.name ?? "")?",
                isPresented: Binding(get: { pendingVMAction != nil },
                                     set: { if !$0 { pendingVMAction = nil } }),
                titleVisibility: .visible) {
                Button(pendingVMAction?.action == "restart" ? "Restart Sekarang" : "Stop Sekarang",
                       role: .destructive) {
                    if let pending = pendingVMAction {
                        pendingVMAction = nil
                        vmAct(pending.vm, pending.action)
                    }
                }
                Button("Batal", role: .cancel) { pendingVMAction = nil }
            } message: {
                Text("Instance \(pendingVMAction?.vm.engine ?? "") \(pendingVMAction?.vm.name ?? "") akan di-\(pendingVMAction?.action ?? "stop"); proses di dalamnya terputus.")
            }
            .sheet(isPresented: $showAddPC) {
                NavigationStack { PCProfileEditorSheet(existing: nil) }
            }
            .sheet(isPresented: $showCreateVM) {
                if let pc = activePC {
                    NavigationStack {
                        VMCreateSheet(pc: pc) { msg in statusBanner = msg }
                    }
                }
            }
            .sheet(item: $snapshotVM) { vm in
                if let pc = activePC {
                    NavigationStack { VMSnapshotSheet(pc: pc, vm: vm) }
                }
            }
            .fullScreenCover(isPresented: Binding(
                get: { consoleTarget != nil },
                set: { if !$0 { consoleTarget = nil } }
            )) {
                if let pc = activePC, let target = consoleTarget {
                    RemotePTYTerminalView(pc: pc, targetContainer: target)
                }
            }
        }
        .tint(store.prominentTint)
    }

    private func vmAct(_ vm: VMInstanceInfo, _ action: String) {
        guard let pc = activePC else { return }
        let key = "\(vm.engine):\(vm.name)"
        guard !vmBusyKeys.contains(key) else { return }
        vmBusyKeys.insert(key)
        Task {
            do {
                statusBanner = try await store.pcService.vmAction(pc: pc, engine: vm.engine, name: vm.name, action: action)
            } catch {
                statusBanner = "Gagal \(action): \(error.localizedDescription)"
            }
            vmBusyKeys.remove(key)
        }
    }

    private func executeSandbox(pc: PCProfile) async {
        isRunningSandbox = true
        defer { isRunningSandbox = false }
        do {
            sandboxResult = try await store.pcService.runEphemeralSandbox(
                pc: pc,
                engine: "auto",
                template: sandboxTemplate,
                command: sandboxCmd,
                airgap: sandboxAirgap
            )
        } catch {
            sandboxResult = "Gagal sandbox: \(error.localizedDescription)"
        }
    }
}

struct VMCreateSheet: View {
    let pc: PCProfile
    var onCreated: (String) -> Void
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    @State private var name = "bays-box-1"
    @State private var engine = "docker"
    @State private var template = "ubuntu"
    @State private var customImage = ""
    @State private var cpus = 2
    @State private var ramMB = 2048
    @State private var diskGB = 15
    @State private var networkMode = "bridge"
    @State private var isCreating = false
    @State private var errText: String?

    var body: some View {
        Form {
            Section("Engine & Template") {
                TextField("Nama Instance", text: $name)
                    .autocapitalization(.none).autocorrectionDisabled()
                Picker("Engine", selection: $engine) {
                    Text("Docker Container (Cepat)").tag("docker")
                    Text("Incus LXC System Container").tag("incus-lxc")
                    Text("Incus KVM Full VM").tag("incus-vm")
                }
                Picker("Template OS", selection: $template) {
                    Text("Ubuntu 24.04 LTS").tag("ubuntu")
                    Text("Debian 12").tag("debian")
                    Text("Alpine Linux").tag("alpine")
                    Text("Python 3.12").tag("python")
                    Text("Node.js 22").tag("node")
                    Text("Custom Image").tag("custom")
                }
                if template == "custom" {
                    TextField("Nama image (mis. ubuntu:24.04)", text: $customImage)
                        .autocapitalization(.none).autocorrectionDisabled()
                }
            }
            Section("Resource Custom") {
                Stepper("CPU: \(cpus) Core", value: $cpus, in: 1...16)
                NumberInputRow(label: "RAM", unit: "MB", value: $ramMB, range: 256...65536)
                NumberInputRow(label: "Disk", unit: "GB", value: $diskGB, range: 2...500)
                Picker("Jaringan", selection: $networkMode) {
                    Text("Bridge (Internet Aktif)").tag("bridge")
                    Text("Isolated / Airgap").tag("none")
                }
            }
            if let errText {
                Section { Text(errText).font(.caption).foregroundStyle(.red) }
            }
        }
        .navigationTitle("Buat VM / Container")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) { Button("Batal") { dismiss() } }
            ToolbarItem(placement: .topBarTrailing) {
                Button(isCreating ? "Membuat…" : "Buat") {
                    Task { await create() }
                }
                .disabled(isCreating || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .fontWeight(.semibold)
            }
        }
    }

    private func create() async {
        isCreating = true
        errText = nil
        do {
            let msg = try await store.pcService.createVM(
                pc: pc,
                engine: engine,
                name: name.trimmingCharacters(in: .whitespacesAndNewlines),
                template: template,
                customImage: customImage,
                cpus: cpus,
                ramMB: ramMB,
                diskGB: diskGB,
                networkMode: networkMode,
                ttlMinutes: 0
            )
            onCreated(msg)
            dismiss()
        } catch {
            errText = error.localizedDescription
        }
        isCreating = false
    }
}

struct VMSnapshotSheet: View {
    let pc: PCProfile
    let vm: VMInstanceInfo
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var snapshots: [VMSnapshotInfo] = []
    @State private var newSnapName = "snap1"
    @State private var status: String?
    @State private var pendingRestore: VMSnapshotInfo?
    @State private var snapshotBusy = false

    var body: some View {
        List {
            Section("Buat Snapshot Baru") {
                HStack {
                    TextField("Nama snapshot", text: $newSnapName)
                        .autocapitalization(.none).autocorrectionDisabled()
                    Button("Simpan") {
                        guard !snapshotBusy else { return }
                        snapshotBusy = true
                        Task {
                            do {
                                let (list, msg) = try await store.pcService.vmSnapshots(
                                    pc: pc, engine: vm.engine, name: vm.name, op: "create", snapshotName: newSnapName)
                                snapshots = list
                                status = msg
                            } catch {
                                status = "Gagal membuat snapshot: \(error.localizedDescription)"
                            }
                            snapshotBusy = false
                        }
                    }
                    .disabled(snapshotBusy)
                }
                if let status { Text(status).font(.caption).foregroundStyle(.secondary) }
            }
            Section("Daftar Snapshot (\(snapshots.count))") {
                if snapshots.isEmpty {
                    Text("Belum ada snapshot.").font(.caption).foregroundStyle(.secondary)
                }
                ForEach(snapshots) { s in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(s.name).fontWeight(.semibold)
                            Text(s.createdAt).font(.caption2).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Restore") { pendingRestore = s }
                            .font(.caption.weight(.semibold))
                            .disabled(snapshotBusy)
                    }
                }
            }
        }
        .navigationTitle("Snapshot \(vm.name)")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog(
            "Restore snapshot \(pendingRestore?.name ?? "")?",
            isPresented: Binding(get: { pendingRestore != nil },
                                 set: { if !$0 { pendingRestore = nil } }),
            titleVisibility: .visible) {
            Button("Restore (Timpa State VM)", role: .destructive) {
                guard let snap = pendingRestore, !snapshotBusy else { return }
                pendingRestore = nil
                snapshotBusy = true
                Task {
                    do {
                        let (_, msg) = try await store.pcService.vmSnapshots(
                            pc: pc, engine: vm.engine, name: vm.name,
                            op: "restore", snapshotName: snap.name)
                        status = msg
                    } catch {
                        status = "Gagal restore: \(error.localizedDescription)"
                    }
                    snapshotBusy = false
                }
            }
            Button("Batal", role: .cancel) { pendingRestore = nil }
        } message: {
            Text("State VM \(vm.name) saat ini akan ditimpa snapshot \(pendingRestore?.name ?? "").")
        }
        .accessibilityIdentifier("ronde31-confirm-restore-snapshot")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { Button("Tutup") { dismiss() } }
        }
        .task {
            if let (list, _) = try? await store.pcService.vmSnapshots(pc: pc, engine: vm.engine, name: vm.name, op: "list") {
                snapshots = list
            }
        }
    }
}
