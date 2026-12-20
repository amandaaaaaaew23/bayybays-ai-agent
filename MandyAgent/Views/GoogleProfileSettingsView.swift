import SwiftUI

/// Profil Google: hanya untuk auto backup/restore ke Drive folder "data bays.Ai".
/// Data utama tetap native di iPhone.
struct GoogleProfileSettingsView: View {
    @Environment(AppStore.self) private var store
    @State private var clientIDText: String = ""
    @State private var autoOn: Bool = true
    @State private var mode: String = "daily"
    @State private var every: Int = 1
    @State private var startTime: Date = Calendar.current.date(bySettingHour: 7, minute: 0, second: 0, of: Date()) ?? Date()

    private var google: GoogleBackupService { store.googleBackup }

    // ronde33-restore-blocked-while-generating
    private var restoreBlocked: Bool {
        // RONDE39_RESTORE_BLOCKED_FENCE: wipe/import/restore tidak
        // boleh jalan di tengah fence/jurnal (delete-nya di-drop).
        store.isGenerating || store.pendingToolConfirmation != nil
            || PersistenceStore.isRestoreFenced
            || PersistenceStore.bundleJournalPending
            || !store.historyLoaded // RONDE50_HISTORY_GATE
    }

    // RONDE33_C20_PROFILE_IMAGE_HOST_GATE: hanya https host publik.
    private var profileImageURL: URL? {
        guard let url = URL(string: google.profilePictureURL),
              UserscriptSecurityPolicy.isPublicHTTPSURL(url) else { return nil }
        return url
    }

    var body: some View {
        List {
            Section("Profil Google") {
                HStack(spacing: 14) {
                    if let url = profileImageURL {
                        AsyncImage(url: url) { image in
                            image.resizable().scaledToFill()
                        } placeholder: { Color.gray.opacity(0.3) }
                        .frame(width: 52, height: 52).clipShape(Circle())
                    } else {
                        Image(systemName: "person.crop.circle.fill")
                            .font(.system(size: 52)).foregroundStyle(.secondary)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(google.profileName.isEmpty ? "Belum login" : google.profileName).fontWeight(.semibold)
                        Text(google.profileEmail.isEmpty ? "Login hanya untuk backup/restore" : google.profileEmail)
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                if google.isKeychainLocked {
                    // Ronde 27: Keychain terkunci bukan logout; jangan
                    // tawarkan login ulang yang menimpa refresh token.
                    Label("Keychain terkunci sementara", systemImage: "lock.fill")
                        .foregroundStyle(.orange)
                    Text("Sesi Google dipertahankan. Buka kunci perangkat lalu kembali ke halaman ini; tidak perlu login ulang.")
                        .font(.caption).foregroundStyle(.secondary)
                } else if google.isLoggedIn {
                    Button("Logout", role: .destructive) { google.logout() }
                    Text("Login tidak mengubah data lokal. Restore hanya manual lewat tombol Restore dari Drive di bawah, dengan konfirmasi bila data lokal tidak kosong.")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Button {
                        // Ronde 27: login hanya OAuth, tanpa restore otomatis.
                        Task { await google.login() }
                    } label: {
                        Label("Login dengan Google", systemImage: "person.crop.circle.badge.checkmark")
                    }
                    .disabled(google.isBusy)
                }
                Text(google.statusText).font(.caption).foregroundStyle(.secondary)
            }

            Section {
                DisclosureGroup("Advanced: Client ID Custom (Opsional)") {
                    TextField("Kosong = Client ID bawaan bays.Ai", text: $clientIDText)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .font(.caption.monospaced())
                    // RONDE39_KEYCHAIN_BOOL: hasil simpan dilaporkan
                    // lewat status Google di atas.
                    Button("Simpan Client ID Custom") { google.setCustomClientID(clientIDText) }
                    if !clientIDText.isEmpty {
                        Button("Pakai Client ID Bawaan", role: .destructive) {
                            if google.setCustomClientID("") { clientIDText = "" }
                        }
                    }
                    Text("Tidak perlu diisi. Hanya untuk yang punya OAuth Client ID iOS sendiri (bundle ID com.bays.ai). Token disimpan di Keychain.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }

            if google.recoveryHeld {
                // RONDE48_RECOVERY_BANNER: konsistensi halaman detail
                // dengan banner global; pesan sama, periksa ulang
                // read-only, tanpa jalur resolve in-app.
                Section("Recovery Ditahan") {
                    Label("Penyimpanan ditahan — recovery restore ambigu",
                          systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    if let pesan = google.recoveryHeldMessage {
                        Text(pesan).font(.caption).foregroundStyle(.secondary)
                    }
                    Button("Periksa Ulang (tanpa mengubah apa pun)") {
                        google.recheckRecoveryHeld()
                    }
                    .disabled(google.isBusy)
                }
            }

            Section("Backup Google Drive") {
                LabeledContent("Folder", value: GoogleBackupService.folderName)
                LabeledContent("Backup terakhir", value: google.lastBackupAt?.formatted(date: .abbreviated, time: .shortened) ?? "Belum pernah")
                LabeledContent("Restore terakhir", value: google.lastRestoreAt?.formatted(date: .abbreviated, time: .shortened) ?? "Belum pernah")
                Button {
                    Task { await google.backupNow(store: store) }
                } label: { Label("Backup Sekarang", systemImage: "icloud.and.arrow.up") }
                .disabled(!google.isLoggedIn || google.isBusy || google.isKeychainLocked || google.recoveryHeld)
                Button {
                    // ronde33-restore-blocked-while-generating
                    guard !restoreBlocked else { return }
                    Task { await google.restoreFromDrive(store: store) }
                } label: { Label("Restore dari Drive", systemImage: "icloud.and.arrow.down") }
                .disabled(!google.isLoggedIn || google.isBusy || google.isKeychainLocked || restoreBlocked)
                if restoreBlocked {
                    Text("Restore nonaktif saat agent sedang bekerja / ada persetujuan tool menunggu.")
                        .font(.caption).foregroundStyle(.orange)
                }
                Text("Backup mirror seluruh folder Documents/bays: file asli dengan subfolder sama. API key/token Keychain tidak ikut. Data utama tetap di iPhone.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Jadwal Auto Backup") {
                Toggle("Auto backup", isOn: $autoOn)
                    .onChange(of: autoOn) { _, v in google.autoBackupEnabled = v }
                Picker("Mode", selection: $mode) {
                    Text("Tiap hari").tag("daily")
                    Text("Tiap jam").tag("hours")
                }
                .pickerStyle(.segmented)
                .onChange(of: mode) { _, v in google.scheduleMode = v }
                Stepper(mode == "daily" ? "Tiap \(every) hari" : "Tiap \(every) jam",
                        value: $every, in: 1...(mode == "daily" ? 30 : 168))
                    .onChange(of: every) { _, v in google.scheduleEvery = v }
                if mode == "daily" {
                    DatePicker("Jam mulai (WIB)", selection: $startTime, displayedComponents: .hourAndMinute)
                        .onChange(of: startTime) { _, v in
                            let c = Calendar.current.dateComponents([.hour, .minute], from: v)
                            google.scheduleHour = c.hour ?? 7
                            google.scheduleMinute = c.minute ?? 0
                        }
                }
                Text("Default tiap hari 07.00 WIB. Backup jalan saat aplikasi aktif atau background refresh iOS; iOS tidak menjamin tepat menitnya.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Profil & Backup Google")
        .onAppear {
            clientIDText = google.customClientID
            autoOn = google.autoBackupEnabled
            mode = google.scheduleMode
            every = google.scheduleEvery
            startTime = Calendar.current.date(bySettingHour: google.scheduleHour, minute: google.scheduleMinute, second: 0, of: Date()) ?? Date()
        }
        .alert("Konfirmasi Restore", isPresented: Binding(
            get: { google.showRestoreConfirmation },
            set: { google.showRestoreConfirmation = $0 })) {
            // RONDE40_MANIFEST_PHASE2: label mengikuti kelas manifest
            // (legacy/absent = "Restore Backup Lama Tanpa Manifest").
            Button(google.restoreConfirmationButtonTitle, role: .destructive) {
                // ronde33-restore-blocked-while-generating
                guard !restoreBlocked else { google.cancelPendingRestore(); return }
                google.confirmPendingRestore(store: store)
            }
            .disabled(restoreBlocked)
            Button("Batal", role: .cancel) { google.cancelPendingRestore() }
        } message: {
            // Ronde 27: domain lokal + freshness per domain, bukan generik.
            Text(google.restoreConfirmationMessage)
        }
    }
}
