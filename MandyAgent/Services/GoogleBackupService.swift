import Foundation
import Observation
import AuthenticationServices
import CryptoKit
import UIKit

/// Login profil Google khusus backup/restore. Data utama tetap native di iPhone;
/// Google Drive hanya salinan backup di folder "data bays.Ai".
@Observable
@MainActor
final class GoogleBackupService: NSObject, ASWebAuthenticationPresentationContextProviding {
    static let folderName = "data bays.Ai"
    /// Client ID bawaan bays.Ai: user cukup Login Google, tanpa isi Client ID.
    static let defaultClientID = "278466958893-7iptec9k8ni6rf4huobp86cvjujtl315.apps.googleusercontent.com"
    static let defaultRedirectScheme = "com.googleusercontent.apps.278466958893-7iptec9k8ni6rf4huobp86cvjujtl315"
    static let backupFileName = "bays-backup.json"

    var profileName: String = UserDefaults.standard.string(forKey: "bays_google_name") ?? ""
    var profileEmail: String = UserDefaults.standard.string(forKey: "bays_google_email") ?? ""
    var profilePictureURL: String = UserDefaults.standard.string(forKey: "bays_google_picture") ?? ""
    var isBusy = false
    var statusText: String = UserDefaults.standard.string(forKey: "bays_google_status") ?? "Belum login"
    var lastBackupAt: Date? = UserDefaults.standard.object(forKey: "bays_google_last_backup") as? Date
    var lastRestoreAt: Date? = UserDefaults.standard.object(forKey: "bays_google_last_restore") as? Date
    // RONDE35_B2_RECOVERY_AT_LAUNCH: service dibuat AppStore sebelum
    // state dimuat; recovery swap terputus jalan di sini, bukan
    // menunggu backup/restore berikutnya.
    override init() {
        super.init()
        recoverInterruptedRestoreIfNeeded()
    }
    /// RONDE46_RECOVERY_HELD_FENCE: recovery ambigu (hash mismatch /
    /// jurnal hilang / promosi gagal) = tahan tertegakkan, bukan
    /// status saja. Fence membuat writer lokal di-drop dan
    /// backup/restore menolak, agar root ambigu tidak dimutasi,
    /// di-mirror ke Drive, atau jurnalnya ditimpa sebelum periksa
    /// manual. Fail-closed: tidak ada jalur resolve in-app.
    private(set) var recoveryHeld = false
    // RONDE48_RECOVERY_BANNER: detail held disimpan terpisah agar
    // tidak tertimpa status generik backup/restore/auto-backup
    // saat held; banner global membaca ini, bukan statusText.
    private var recoveryHeldDetail: String?
    private(set) var recoveryHeldMessage: String?
    // RONDE49_FENCE_TOKEN: token fence milik recoveryHeld;
    // acquire idempoten (hold berulang untuk keadaan sama tidak
    // menumpuk pemilik), tidak pernah di-release dalam sesi
    // (held terminal fail-closed; resolve masa depan wajib
    // release + recoveryHeld=false bersamaan).
    @ObservationIgnored private var recoveryFenceToken:
        PersistenceStore.RestoreFenceToken?
    private func holdRecovery(_ message: String) {
        recoveryHeld = true
        recoveryHeldDetail = message
        recoveryHeldMessage = message
        if recoveryFenceToken == nil {
            recoveryFenceToken = PersistenceStore.acquireRestoreFence()
        }
        setStatus(message)
    }
    /// RONDE48_RECOVERY_BANNER: periksa ulang READ-ONLY. Hanya
    /// fileExists + fase jurnal; tanpa hashing pohon (freeze
    /// MainActor), tanpa move/delete, tanpa menyentuh
    /// recoveryHeld/fence. Resolve tetap recovery saat launch
    /// berikutnya (sebelum state dimuat); menjalankan recovery
    /// mutatif mid-session ditolak (root berubah di bawah store
    /// termuat, fence kini ber-token RONDE49, tetap tanpa resolve in-app).
    func recheckRecoveryHeld() {
        guard recoveryHeld, !isBusy else { return }
        let fm = FileManager.default
        func ada(_ url: URL) -> String {
            fm.fileExists(atPath: url.path) ? "ada" : "tidak ada"
        }
        let fase = readJournal()?.phase ?? "tidak terbaca/tidak ada"
        let jam = Date().formatted(date: .omitted, time: .shortened)
        let ringkas = "Periksa ulang \(jam): root \(ada(PersistenceStore.rootURLWithoutCreating)), "
            + "rollback \(ada(restoreRollbackDir)), staging \(ada(restoreStagingDir)), "
            + "jurnal fase \(fase). Tidak ada yang diubah; tutup dan buka ulang "
            + "aplikasi agar recovery saat launch yang memutuskan."
        recoveryHeldMessage = [recoveryHeldDetail, ringkas]
            .compactMap { $0 }.joined(separator: "\n")
    }
    var pendingRestore = false
    var showRestoreConfirmation = false
    /// Ronde 27: isi dialog konfirmasi restore (domain lokal + freshness).
    var restoreConfirmationMessage = ""
    /// RONDE40_MANIFEST_PHASE2: kelas manifest snapshot yang menunggu
    /// konfirmasi; menentukan label tombol konfirmasi di View.
    private var pendingManifestClass: RemoteManifestClass = .generation
    var restoreConfirmationButtonTitle: String {
        pendingManifestClass == .generation
            ? "Tetap Restore"
            : "Restore Backup Lama Tanpa Manifest"
    }

    // Ronde 27: snapshot binding. Pratinjau/konfirmasi membekukan daftar
    // remote; eksekusi memakai daftar beku ini, tidak listing ulang.
    private struct RestoreSnapshotEntry {
        var path: String; var item: DriveItem
    }
    /// RONDE40_MANIFEST_PHASE2: kelas manifest remote hasil parse
    /// pratinjau. generation = manifest generasi lengkap; legacy =
    /// manifest ada tapi format lama/tidak lengkap; absent = backup
    /// lama tanpa manifest. legacy/absent wajib konfirmasi eksplisit.
    private enum RemoteManifestClass: String {
        case generation, legacy, absent
    }
    private struct ParsedRemoteManifest {
        var files: [String: (size: Int64, md5: String)]
        var kind: RemoteManifestClass
    }
    private struct RestoreSnapshot {
        var entries: [RestoreSnapshotEntry]
        var hash: String
        var createdAt: Date
        var skippedPolicy: Int
        /// Ronde 29 (C1): manifest remote beku (bila backup punya);
        /// bukan file data, tidak ikut tertulis ke staging/root.
        var manifestEntry: RestoreSnapshotEntry?
        /// RONDE40_MANIFEST_PHASE2: kelas manifest saat pratinjau.
        var manifestClass: RemoteManifestClass
        /// True hanya bila snapshot ini ditampilkan untuk konfirmasi
        /// override legacy/absent dan dieksekusi via force sesudah
        /// user mengonfirmasi; jalur langsung tidak pernah true.
        var legacyOverrideConfirmed: Bool
    }
    /// Nama manifest kelengkapan di root folder backup Drive.
    private static let remoteManifestName = ".bays-backup-manifest.json"
    private var frozenRestoreSnapshot: RestoreSnapshot?
    private static let restoreSnapshotTTL: TimeInterval = 300

    var autoBackupEnabled: Bool {
        get { UserDefaults.standard.object(forKey: "bays_google_auto") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "bays_google_auto") }
    }
    /// "daily" (tiap X hari jam tertentu) atau "hours" (tiap X jam).
    var scheduleMode: String {
        get { UserDefaults.standard.string(forKey: "bays_google_sched_mode") ?? "daily" }
        set { UserDefaults.standard.set(newValue, forKey: "bays_google_sched_mode") }
    }
    var scheduleEvery: Int {
        get { max(1, UserDefaults.standard.object(forKey: "bays_google_sched_every") as? Int ?? 1) }
        set { UserDefaults.standard.set(max(1, newValue), forKey: "bays_google_sched_every") }
    }
    var scheduleHour: Int {
        get { UserDefaults.standard.object(forKey: "bays_google_sched_hour") as? Int ?? 7 }
        set { UserDefaults.standard.set(min(23, max(0, newValue)), forKey: "bays_google_sched_hour") }
    }
    var scheduleMinute: Int {
        get { UserDefaults.standard.object(forKey: "bays_google_sched_minute") as? Int ?? 0 }
        set { UserDefaults.standard.set(min(59, max(0, newValue)), forKey: "bays_google_sched_minute") }
    }

    /// Ronde 27: Keychain terkunci sementara (mis. perangkat belum
    /// dibuka sesudah restart) bukan berarti logout.
    var isKeychainLocked: Bool {
        KeychainStore.loadStatus(account: "google-refresh-token").isTemporarilyUnavailable
    }
    var isLoggedIn: Bool {
        let status = KeychainStore.loadStatus(account: "google-refresh-token")
        // Terkunci: jangan jatuh ke false (UI tidak boleh menawarkan
        // login ulang yang menimpa refresh token yang masih ada).
        if status.isTemporarilyUnavailable { return true }
        return !(status.value ?? "").isEmpty
    }
    /// Custom Client ID opsional (advanced); kosong = pakai bawaan.
    var customClientID: String {
        KeychainStore.loadStatus(account: "google-client-id").value ?? ""
    }
    /// RONDE39_KEYCHAIN_BOOL: setter computed property tidak bisa
    /// melaporkan gagal; fungsi ini bisa. Gagal = status terang,
    /// Client ID lama/bawaan yang tetap berlaku dinyatakan apa adanya.
    @discardableResult
    func setCustomClientID(_ raw: String) -> Bool {
        let ok = KeychainStore.save(
            raw.trimmingCharacters(in: .whitespacesAndNewlines),
            account: "google-client-id")
        setStatus(ok
            ? (raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? "Client ID bawaan dipakai lagi."
                : "Client ID custom tersimpan di Keychain.")
            : "KEYCHAIN_SAVE_FAILED: Client ID custom gagal disimpan; Client ID sebelumnya tetap berlaku.")
        return ok
    }
    var clientID: String { customClientID.isEmpty ? Self.defaultClientID : customClientID }

    // Ronde 19 (Carbon): customClientID bisa terisi dari restore vault;
    // validasi format Google iOS sebelum menurunkan redirectScheme agar
    // skema callback tidak bisa diarahkan arbitrer. Kosong = reset bawaan.
    static func isValidClientID(_ raw: String) -> Bool {
        let id = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty, id.utf8.count <= 256 else { return false }
        let pattern = "^[0-9]{6,30}-[A-Za-z0-9_-]{8,160}\\.apps\\.googleusercontent\\.com$"
        return id.range(of: pattern, options: .regularExpression) != nil
    }

    private func validatedClientID() throws -> String {
        let custom = customClientID.trimmingCharacters(in: .whitespacesAndNewlines)
        if custom.isEmpty { return Self.defaultClientID }
        guard Self.isValidClientID(custom) else {
            throw NSError(domain: "bays.google", code: 21, userInfo: [
                NSLocalizedDescriptionKey: "OAUTH_INVALID_CLIENT_ID: Client ID tidak berformat Google iOS, login dibatalkan"])
        }
        return custom
    }

    private static func redirectScheme(for clientID: String) -> String {
        clientID.split(separator: ".").reversed().joined(separator: ".")
    }
    private var authSession: ASWebAuthenticationSession?

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
            .first(where: { $0.isKeyWindow }) ?? ASPresentationAnchor()
    }

    // MARK: - Login OAuth PKCE

    func login() async {
        // Ronde 30 (B4): login ganda saat busy ditolak terang.
        guard !isBusy else {
            setStatus("AUTH_BUSY: operasi Google lain sedang berjalan, login ditolak. Tunggu selesai lalu coba lagi.")
            return
        }
        // Ronde 27: Keychain terkunci -> jangan mulai OAuth; login ulang
        // bisa menimpa refresh token lama yang sebenarnya masih sah.
        guard !isKeychainLocked else {
            setStatus("Keychain terkunci sementara. Buka kunci perangkat lalu coba lagi; refresh token lama dipertahankan, tidak perlu login ulang.")
            return
        }
        // Client ID bawaan selalu ada; user cukup Login Google.
        isBusy = true; defer { isBusy = false }
        do {
            let cid = try validatedClientID()
            let scheme = Self.redirectScheme(for: cid)
            let redirectURI = "\(scheme):/oauth2redirect"
            // Ronde 19 (Carbon): PKCE + state 32 byte sekali-pakai.
            let verifier = try Self.randomURLSafe(64)
            let state = try Self.randomURLSafe(32)
            let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64URLEncoded()
            var comps = URLComponents()
            comps.scheme = "https"
            comps.host = "accounts.google.com"
            comps.path = "/o/oauth2/v2/auth"
            comps.queryItems = [
                .init(name: "client_id", value: cid),
                .init(name: "redirect_uri", value: redirectURI),
                .init(name: "response_type", value: "code"),
                .init(name: "scope", value: "openid profile email https://www.googleapis.com/auth/drive.file"),
                .init(name: "code_challenge", value: challenge),
                .init(name: "code_challenge_method", value: "S256"),
                .init(name: "state", value: state),
                .init(name: "access_type", value: "offline"),
                .init(name: "prompt", value: "consent"),
            ]
            guard let authURL = comps.url else {
                throw NSError(domain: "bays.google", code: 22, userInfo: [
                    NSLocalizedDescriptionKey: "OAUTH_MALFORMED_AUTH_URL: URL login tidak valid, login dibatalkan"])
            }
            let callback = try await authenticate(url: authURL, callbackScheme: scheme)
            let code = try Self.validateOAuthCallback(
                callback, expectedState: state, redirectURI: redirectURI)
            let token = try await tokenRequest([
                "client_id": cid, "code": code, "code_verifier": verifier,
                "grant_type": "authorization_code",
                "redirect_uri": redirectURI,
            ])
            // RONDE39_KEYCHAIN_BOOL: refresh token wajib terbukti
            // tersimpan sebelum login diklaim; gagal = throw terang,
            // sesi akun lama tidak diam-diam bertahan di balik klaim
            // login akun baru.
            if let refresh = token["refresh_token"] as? String, !refresh.isEmpty {
                guard KeychainStore.save(refresh, account: "google-refresh-token") else {
                    throw NSError(domain: "bays.google", code: 39, userInfo: [
                        NSLocalizedDescriptionKey: "KEYCHAIN_SAVE_FAILED: refresh token gagal disimpan ke Keychain; login dibatalkan, sesi sebelumnya tidak diubah"])
                }
            }
            if let access = token["access_token"] as? String {
                // Cache saja: nilai dipakai in-memory/fetchProfile
                // memvalidasi lewat refresh; gagal simpan = refresh
                // ulang berikutnya, bukan klaim palsu.
                _ = KeychainStore.save(access, account: "google-access-token")
            }
            try await fetchProfile()
            // Ronde 27: login HANYA menyelesaikan OAuth, tanpa restore
            // otomatis. Restore selalu manual lewat tombol Restore.
            setStatus("Login sebagai \(profileEmail). Data lokal tidak diubah; tekan Restore dari Drive bila ingin restore manual.")
        } catch {
            setStatus("Login gagal: \(error.localizedDescription)")
        }
    }

    /// Ronde 19 (Carbon): ASWebAuthenticationSession hanya memfilter
    /// skema; host/path/state/error/code divalidasi ketat di sini.
    /// Mengembalikan authorization code sah atau throw fail-closed.
    static func validateOAuthCallback(_ callback: URL, expectedState: String,
                                      redirectURI: String) throws -> String {
        func fail(_ message: String) -> NSError {
            NSError(domain: "bays.google", code: 23,
                    userInfo: [NSLocalizedDescriptionKey: message])
        }
        guard callback.absoluteString.utf8.count <= 4_096,
              let comps = URLComponents(url: callback, resolvingAgainstBaseURL: false),
              comps.user == nil, comps.password == nil,
              let expected = URLComponents(string: redirectURI),
              comps.scheme?.lowercased() == expected.scheme?.lowercased(),
              (comps.host ?? "") == (expected.host ?? ""),
              comps.path == expected.path else {
            throw fail("OAUTH_CALLBACK_MISMATCH: callback login tidak cocok, login dibatalkan")
        }
        let items = comps.queryItems ?? []
        func values(_ name: String) -> [String] {
            items.filter { $0.name == name }.compactMap { $0.value }
        }
        for name in ["state", "code", "error"] where values(name).count > 1 {
            throw fail("OAUTH_CALLBACK_DUPLICATE_PARAM: parameter \(name) duplikat, login dibatalkan")
        }
        let states = values("state")
        guard states.count == 1, (1...128).contains(states[0].utf8.count),
              constantTimeEqual(states[0], expectedState) else {
            throw fail("OAUTH_STATE_MISMATCH: state login tidak cocok, login dibatalkan")
        }
        if let error = values("error").first {
            let detail = values("error_description").first ?? ""
            throw fail("Login ditolak Google: \(PersistenceStore.capUTF8(error, maxBytes: 128)) \(PersistenceStore.capUTF8(detail, maxBytes: 256))")
        }
        let codes = values("code")
        guard codes.count == 1, (1...2_048).contains(codes[0].utf8.count),
              !codes[0].unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F })
        else {
            throw fail("Kode login tidak diterima")
        }
        return codes[0]
    }

    private static func constantTimeEqual(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8), y = Array(b.utf8)
        guard x.count == y.count else { return false }
        var diff: UInt8 = 0
        for i in x.indices { diff |= x[i] ^ y[i] }
        return diff == 0
    }

    private func authenticate(url: URL, callbackScheme: String) async throws -> URL {
        try await withCheckedThrowingContinuation { cont in
            let session = ASWebAuthenticationSession(url: url, callbackURLScheme: callbackScheme) { callback, error in
                if let callback { cont.resume(returning: callback) }
                else { cont.resume(throwing: error ?? NSError(domain: "bays.google", code: 2)) }
            }
            session.presentationContextProvider = self
            session.prefersEphemeralWebBrowserSession = false
            authSession = session
            // Ronde 30 (B4): start() false = callback tidak akan datang;
            // resume-throw agar continuation tidak menggantung.
            if !session.start() {
                authSession = nil
                cont.resume(throwing: NSError(domain: "bays.google", code: 29, userInfo: [
                    NSLocalizedDescriptionKey: "AUTH_SESSION_START_FAILED: sesi login tidak bisa dimulai, coba lagi"]))
            }
        }
    }

    func logout() {
        // Ronde 30 (B4): logout saat busy ditolak; sesi auth dibatalkan
        // dan snapshot restore beku dibersihkan agar tidak dieksekusi
        // sesudah logout.
        frozenRestoreSnapshot = nil
        pendingRestore = false
        showRestoreConfirmation = false
        guard !isBusy else {
            authSession?.cancel()
            authSession = nil
            setStatus("AUTH_BUSY: operasi Google sedang berjalan, logout ditolak. Tunggu selesai lalu coba lagi.")
            return
        }
        // RONDE39_KEYCHAIN_BOOL: "Sudah logout" hanya bila kedua token
        // terbukti terhapus. Gagal = sesi dinyatakan masih ada terang.
        let refreshDeleted = KeychainStore.delete(account: "google-refresh-token")
        let accessDeleted = KeychainStore.delete(account: "google-access-token")
        guard refreshDeleted && accessDeleted else {
            setStatus("KEYCHAIN_DELETE_FAILED: token Google gagal dihapus dari Keychain; sesi masih ada, buka kunci perangkat lalu logout lagi.")
            return
        }
        profileName = ""; profileEmail = ""; profilePictureURL = ""
        for k in ["bays_google_name", "bays_google_email", "bays_google_picture"] {
            UserDefaults.standard.removeObject(forKey: k)
        }
        setStatus("Sudah logout. Data lokal tetap utuh.")
    }

    private func tokenRequest(_ params: [String: String]) async throws -> [String: Any] {
        var req = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!)
        req.timeoutInterval = 30
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.httpBody = params.map { "\($0.key)=\($0.value.urlFormEncoded)" }.joined(separator: "&").data(using: .utf8)
        // RONDE33_C18_GOOGLE_REDIRECT_ALLOWLIST: token endpoint tanpa
        // redirect sama sekali + host wajib publik murni.
        let (data, resp) = try await CappedNetwork.data(for: req, maxBytes: CappedNetwork.googleJSONMaxBytes,
            maxRedirectHops: 0, hostPolicy: .publicOnly)
        let statusCode = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard statusCode == 200,
              let json = try CappedJSON.parseObject(with: data) as? [String: Any] else {
            // Ronde 27: HTTP 5xx = gangguan server sementara, ditandai
            // khusus agar pemanggil tidak menghapus refresh token.
            throw NSError(domain: "bays.google", code: statusCode >= 500 ? 503 : 3,
                          userInfo: [NSLocalizedDescriptionKey: String(decoding: data, as: UTF8.self).prefix(200).description])
        }
        return json
    }

    private func validAccessToken() async throws -> String {
        let refreshStatus = KeychainStore.loadStatus(account: "google-refresh-token")
        if refreshStatus.isTemporarilyUnavailable {
            throw NSError(domain: "bays.google", code: 27, userInfo: [
                NSLocalizedDescriptionKey: "KEYCHAIN_LOCKED: Keychain terkunci sementara; refresh token dipertahankan, buka kunci perangkat lalu coba lagi"])
        }
        let refresh = refreshStatus.value ?? ""
        guard !refresh.isEmpty else { throw NSError(domain: "bays.google", code: 4, userInfo: [NSLocalizedDescriptionKey: "Belum login Google"]) }
        let token: [String: Any]
        do {
            token = try await tokenRequest([
                "client_id": try validatedClientID(), "refresh_token": refresh, "grant_type": "refresh_token",
            ])
        } catch {
            // Ronde 27: offline/error jaringan/HTTP 5xx saat refresh
            // TIDAK menghapus refresh token dan TIDAK membuat logout;
            // sesi dipertahankan untuk percobaan berikutnya.
            let ns = error as NSError
            let isOffline = ns.domain == NSURLErrorDomain
            if isOffline || ns.code == 503 {
                throw NSError(domain: "bays.google", code: 28, userInfo: [
                    NSLocalizedDescriptionKey: "TOKEN_REFRESH_TRANSIENT: refresh token gagal sementara (offline/server); sesi Google dipertahankan, coba lagi nanti"])
            }
            throw error
        }
        guard let access = token["access_token"] as? String else {
            throw NSError(domain: "bays.google", code: 5, userInfo: [NSLocalizedDescriptionKey: "Token Google tidak valid, login ulang"])
        }
        // Cache access token: nilai dikembalikan in-memory; gagal
        // simpan hanya berarti refresh ulang berikutnya.
        _ = KeychainStore.save(access, account: "google-access-token")
        return access
    }

    private func fetchProfile() async throws {
        let access = try await validAccessToken()
        var req = URLRequest(url: URL(string: "https://openidconnect.googleapis.com/v1/userinfo")!)
        req.timeoutInterval = 30
        req.setValue("Bearer \(access)", forHTTPHeaderField: "Authorization")
        let (data, resp) = try await CappedNetwork.data(for: req, maxBytes: CappedNetwork.googleJSONMaxBytes, maxRedirectHops: 0, hostPolicy: .publicOnly) // RONDE59_GOOGLE_NO_REDIRECT
        // RONDE108_SCAN_PARSIAL_FAIL_CLOSED: profil rusak/non-200
        // dulu ditelan jadi profil kosong lalu login diklaim sukses
        // dan profil tersimpan tertimpa kosong. Gagal = throw,
        // profil lama utuh.
        guard (resp as? HTTPURLResponse)?.statusCode == 200,
              let json = (try? CappedJSON.parseObject(with: data)) as? [String: Any],
              let email108 = json["email"] as? String, !email108.isEmpty else {
            throw NSError(domain: "bays.google", code: 40, userInfo: [
                NSLocalizedDescriptionKey: "PROFILE_INVALID: profil Google tidak terbaca (HTTP \((resp as? HTTPURLResponse)?.statusCode ?? 0)); login dibatalkan, profil tersimpan tidak diubah"])
        }
        profileName = json["name"] as? String ?? ""
        profileEmail = email108
        profilePictureURL = json["picture"] as? String ?? ""
        UserDefaults.standard.set(profileName, forKey: "bays_google_name")
        UserDefaults.standard.set(profileEmail, forKey: "bays_google_email")
        UserDefaults.standard.set(profilePictureURL, forKey: "bays_google_picture")
    }

    // MARK: - Drive mirror folder Documents/bays (file asli, struktur sama)
    //
    // Kontrak keamanan (audit paritas emulator 18 Des 2026, diskusi
    // Gemini Neon->Carbon): file secret tidak pernah diupload, field
    // sensitif JSON diredaksi sentinel bertipe sebelum upload dan
    // digabung balik dari lokal saat restore, path restore divalidasi
    // sebelum unduh, swap restore rollback-safe berjurnal, dan hapus
    // orphan Drive tidak boleh menyapu folder induk/isi yang masih
    // dipertahankan. Token/API key di Keychain tidak pernah ikut.

    private struct DriveItem {
        var id: String; var name: String; var isFolder: Bool
        var modified: Date?; var md5: String
        var parentID: String = ""; var managedByBays: Bool = false
        var sizeBytes: Int64 = 0
    }

    // Ronde 18 (Carbon): permukaan remote Drive tidak dipercaya. ID
    // divalidasi sebelum masuk URL/query, paginasi/rekursi ber-cap,
    // nama segmen dan tabrakan path fail-closed (abort, bukan skip/
    // truncate diam-diam) agar orphan-delete tidak menyapu Drive
    // berdasarkan daftar parsial/tertimpa.
    private static let maxPagesPerFolder = 250
    private static let drivePageSize = 1_000
    private static let maxRemoteDepth = 16
    private static let maxRemoteItems = 20_000
    private static let maxRestoreFiles = 20_000
    private static let maxRestoreTotalBytes: Int64 = 2_147_483_648
    private static let maxPageTokenBytes = 2_048

    private static func isValidDriveID(_ id: String) -> Bool {
        !id.isEmpty && id.utf8.count <= 128 && id.unicodeScalars.allSatisfy {
            ($0.value >= 48 && $0.value <= 57)
                || ($0.value >= 65 && $0.value <= 90)
                || ($0.value >= 97 && $0.value <= 122)
                || $0.value == 95 || $0.value == 45
        }
    }

    private static func driveError(_ code: Int, _ message: String) -> NSError {
        NSError(domain: "bays.google", code: code,
                userInfo: [NSLocalizedDescriptionKey: message])
    }

    private static func validatedDriveID(_ id: String) throws -> String {
        guard isValidDriveID(id) else {
            throw driveError(20, "INVALID_REMOTE_IDENTIFIER: ID Drive remote tidak aman, operasi dibatalkan")
        }
        return id
    }

    /// RONDE60_REDIRECT_ALLOWLIST: tujuan redirect sah download
    /// Drive alt=media. Host awal www.googleapis.com; 302 ke
    /// subdomain *.googleusercontent.com bertanda tangan atau
    /// drive.usercontent.google.com. Bearer di-strip CappedNetwork
    /// saat host berubah. Tanpa wildcard googleapis/google.com,
    /// tanpa storage.googleapis.com (bucket siapa pun).
    private static let driveRedirectAllowlist60 = [
        "www.googleapis.com",
        "drive.usercontent.google.com",
        ".googleusercontent.com",
    ]

    /// URL Drive hanya via URLComponents; nilai query mentah (tanpa
    /// percent-encoding manual) agar tidak double-encode (%2520).
    private static func driveURL(path: String, query: [URLQueryItem] = []) throws -> URL {
        var comps = URLComponents()
        comps.scheme = "https"
        comps.host = "www.googleapis.com"
        comps.path = path
        if !query.isEmpty { comps.queryItems = query }
        guard let url = comps.url else {
            throw driveError(19, "MALFORMED_DRIVE_URL: URL Drive tidak valid, operasi dibatalkan")
        }
        return url
    }

    private static func isSafeRemoteSegmentName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && name.utf8.count <= 255
            && !name.contains("/") && !name.contains("\\")
            && !name.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F }
    }

    private func driveJSON(_ url: URL, access: String) async throws -> [String: Any] {
        var req = URLRequest(url: url)
        req.timeoutInterval = 30
        req.setValue("Bearer \(access)", forHTTPHeaderField: "Authorization")
        let (data, resp) = try await CappedNetwork.data(for: req, maxBytes: CappedNetwork.googleJSONMaxBytes, maxRedirectHops: 0, hostPolicy: .publicOnly) // RONDE59_GOOGLE_NO_REDIRECT
        guard (resp as? HTTPURLResponse)?.statusCode == 200 else {
            throw NSError(domain: "bays.google", code: 6,
                          userInfo: [NSLocalizedDescriptionKey: "Drive error \((resp as? HTTPURLResponse)?.statusCode ?? 0)"])
        }
        // RONDE108_SCAN_PARSIAL_FAIL_CLOSED: 200 non-JSON (captive
        // portal/proxy/truncation) dulu jadi [:] -> listing kosong
        // palsu -> folder root/duplikat file dibuat. Throw terang.
        guard let obj108 = (try? CappedJSON.parseObject(with: data)) as? [String: Any] else {
            throw Self.driveError(41, "DRIVE_JSON_INVALID: respons Drive bukan objek JSON; operasi dibatalkan, tidak ada folder/file yang dibuat")
        }
        return obj108
    }

    private func listChildren(folderID: String, access: String) async throws -> [DriveItem] {
        let folderID = try Self.validatedDriveID(folderID)
        var items: [DriveItem] = []
        var pageToken: String?
        var seenPageTokens = Set<String>()
        var pages = 0
        repeat {
            pages += 1
            guard pages <= Self.maxPagesPerFolder else {
                throw Self.driveError(21, "DRIVE_PAGINATION_LOOP: halaman Drive melebihi \(Self.maxPagesPerFolder), operasi dibatalkan")
            }
            var query: [URLQueryItem] = [
                .init(name: "q", value: "'\(folderID)' in parents and trashed=false"),
                .init(name: "pageSize", value: String(Self.drivePageSize)),
                .init(name: "fields", value: "nextPageToken,files(id,name,mimeType,modifiedTime,md5Checksum,parents,appProperties,size)"),
            ]
            if let pageToken { query.append(.init(name: "pageToken", value: pageToken)) }
            let url = try Self.driveURL(path: "/drive/v3/files", query: query)
            let list = try await driveJSON(url, access: access)
            // RONDE108: files hilang/tipe salah != folder kosong.
            guard let files108 = list["files"] as? [[String: Any]]
                ?? ((list["files"] == nil
                     && (list["kind"] as? String) == "drive#fileList")
                    ? [[String: Any]]() : nil) else {
                throw Self.driveError(41, "DRIVE_JSON_INVALID: daftar file Drive tidak terbaca; operasi dibatalkan, tidak ada yang dibuat/diunggah")
            }
            for f in files108 {
                guard let rawID = f["id"] as? String, let name = f["name"] as? String else {
                    throw Self.driveError(20, "INVALID_REMOTE_IDENTIFIER: item Drive tanpa id/nama, operasi dibatalkan")
                }
                let id = try Self.validatedDriveID(rawID)
                guard Self.isSafeRemoteSegmentName(name) else {
                    throw Self.driveError(22, "DRIVE_UNSAFE_ITEM_NAME: nama item remote tidak aman (\(name.prefix(80))), operasi dibatalkan")
                }
                let props = f["appProperties"] as? [String: Any]
                items.append(DriveItem(
                    id: id, name: name,
                    isFolder: (f["mimeType"] as? String) == "application/vnd.google-apps.folder",
                    modified: (f["modifiedTime"] as? String).flatMap { ISO8601DateFormatter().date(from: $0) },
                    md5: f["md5Checksum"] as? String ?? "",
                    parentID: (f["parents"] as? [String])?.first ?? folderID,
                    managedByBays: (props?["managedBy"] as? String) == "bays.Ai",
                    sizeBytes: max(0, Int64(f["size"] as? String ?? "") ?? 0)))
                guard items.count <= Self.maxRemoteItems else {
                    throw Self.driveError(23, "DRIVE_TREE_LIMIT_OR_CYCLE: item remote melebihi \(Self.maxRemoteItems), operasi dibatalkan")
                }
            }
            if let next = list["nextPageToken"] as? String {
                guard !next.isEmpty, next.utf8.count <= Self.maxPageTokenBytes,
                      seenPageTokens.insert(next).inserted else {
                    throw Self.driveError(21, "DRIVE_PAGINATION_LOOP: pageToken Drive berulang/tidak valid, operasi dibatalkan")
                }
                pageToken = next
            } else {
                pageToken = nil
            }
        } while pageToken != nil
        return items
    }

    /// Peta path relatif -> item Drive untuk seluruh isi folder backup.
    /// Fail-closed: siklus folder, kedalaman/jumlah melewati cap, dan
    /// tabrakan path (termasuk beda huruf besar/kecil, APFS umumnya
    /// case-insensitive) membatalkan operasi, tidak menimpa diam-diam.
    private func remoteTree(rootID: String, access: String) async throws -> [String: DriveItem] {
        var map: [String: DriveItem] = [:]
        var seenLowerPaths = Set<String>()
        var visitedFolderIDs = Set<String>()
        func walk(folderID: String, prefix: String, depth: Int) async throws {
            guard depth <= Self.maxRemoteDepth else {
                throw Self.driveError(23, "DRIVE_TREE_LIMIT_OR_CYCLE: kedalaman folder remote melebihi \(Self.maxRemoteDepth), operasi dibatalkan")
            }
            guard visitedFolderIDs.insert(folderID).inserted else {
                throw Self.driveError(23, "DRIVE_TREE_LIMIT_OR_CYCLE: siklus folder remote terdeteksi, operasi dibatalkan")
            }
            for item in try await listChildren(folderID: folderID, access: access) {
                let path = prefix.isEmpty ? item.name : "\(prefix)/\(item.name)"
                guard map[path] == nil,
                      seenLowerPaths.insert(path.lowercased()).inserted else {
                    throw Self.driveError(24, "DRIVE_DUPLICATE_PATH: path remote duplikat/tabrak huruf (\(path.prefix(80))), operasi dibatalkan")
                }
                map[path] = item
                guard map.count <= Self.maxRemoteItems else {
                    throw Self.driveError(23, "DRIVE_TREE_LIMIT_OR_CYCLE: item remote melebihi \(Self.maxRemoteItems), operasi dibatalkan")
                }
                if item.isFolder {
                    try await walk(folderID: item.id, prefix: path, depth: depth + 1)
                }
            }
        }
        try await walk(folderID: try Self.validatedDriveID(rootID), prefix: "", depth: 0)
        return map
    }

    private func createDriveFolder(name: String, parentID: String, access: String) async throws -> String {
        let parentID = try Self.validatedDriveID(parentID)
        var req = URLRequest(url: try Self.driveURL(path: "/drive/v3/files"))
        req.timeoutInterval = 30
        req.httpMethod = "POST"
        req.setValue("Bearer \(access)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try SafeJSON103.data(withJSONObject: [
            "name": name, "mimeType": "application/vnd.google-apps.folder", "parents": [parentID],
            "appProperties": ["managedBy": "bays.Ai"],
        ])
        let (data, _) = try await CappedNetwork.data(for: req, maxBytes: CappedNetwork.googleJSONMaxBytes, maxRedirectHops: 0, hostPolicy: .publicOnly) // RONDE59_GOOGLE_NO_REDIRECT
        let json = (try? CappedJSON.parseObject(with: data)) as? [String: Any] ?? [:]
        guard let id = json["id"] as? String else {
            throw NSError(domain: "bays.google", code: 7, userInfo: [NSLocalizedDescriptionKey: "Gagal membuat folder \(name) di Drive"])
        }
        return try Self.validatedDriveID(id)
    }

    /// Ronde 29 (C2): true bila resolusi root Drive ambigu/gagal scan;
    /// backup wajib mematikan orphan-delete pada keadaan ini.
    private(set) var rootScanHadError = false

    /// Ronde 29 (C2): root backup hanya folder bernama eksak langsung
    /// di root Drive ('root' in parents) — folder bersarang bernama
    /// sama tidak pernah terpilih. Utamakan appProperties
    /// managedBy=bays.Ai; tepat 1 legacy root tanpa appProperties
    /// diadopsi (kompatibel backup lama Bayu) lalu di-PATCH
    /// appProperties; >1 kandidat sekelas = abort ambigu, tidak
    /// menebak dan tidak menghapus orphan.
    private func ensureRootFolder(access: String) async throws -> String {
        rootScanHadError = false
        let q = "'root' in parents and mimeType='application/vnd.google-apps.folder' and trashed=false and name='\(Self.folderName)'"
        var candidates: [(id: String, managed: Bool)] = []
        var pageToken: String?
        var seenPageTokens = Set<String>()
        var pages = 0
        repeat {
            pages += 1
            guard pages <= Self.maxPagesPerFolder else {
                rootScanHadError = true
                throw Self.driveError(21, "DRIVE_PAGINATION_LOOP: halaman root Drive melebihi \(Self.maxPagesPerFolder), operasi dibatalkan")
            }
            var query: [URLQueryItem] = [
                .init(name: "q", value: q),
                .init(name: "pageSize", value: String(Self.drivePageSize)),
                .init(name: "fields", value: "nextPageToken,files(id,name,mimeType,trashed,parents,appProperties)"),
            ]
            if let pageToken { query.append(.init(name: "pageToken", value: pageToken)) }
            let url = try Self.driveURL(path: "/drive/v3/files", query: query)
            let list = try await driveJSON(url, access: access)
            // RONDE108: files hilang/tipe salah != belum ada root;
            // jangan buat folder root duplikat dari daftar rusak.
            guard let files108 = list["files"] as? [[String: Any]]
                ?? ((list["files"] == nil
                     && (list["kind"] as? String) == "drive#fileList")
                    ? [[String: Any]]() : nil) else {
                rootScanHadError = true
                throw Self.driveError(41, "DRIVE_JSON_INVALID: daftar folder root Drive tidak terbaca; operasi dibatalkan, folder root tidak dibuat")
            }
            for f in files108 {
                // Verifikasi sisi klien: nama eksak, folder, tidak
                // trashed, dan punya parent (query 'root' in parents
                // yang menjamin parent-nya root; parents berisi ID
                // root asli, bukan literal "root").
                guard (f["name"] as? String) == Self.folderName,
                      (f["mimeType"] as? String) == "application/vnd.google-apps.folder",
                      (f["trashed"] as? Bool) != true,
                      let parents = f["parents"] as? [String], !parents.isEmpty,
                      let rawID = f["id"] as? String else { continue }
                let props = f["appProperties"] as? [String: Any]
                candidates.append((id: try Self.validatedDriveID(rawID),
                                   managed: (props?["managedBy"] as? String) == "bays.Ai"))
            }
            if let next = list["nextPageToken"] as? String {
                guard !next.isEmpty, next.utf8.count <= Self.maxPageTokenBytes,
                      seenPageTokens.insert(next).inserted else {
                    rootScanHadError = true
                    throw Self.driveError(21, "DRIVE_PAGINATION_LOOP: pageToken root Drive berulang/tidak valid, operasi dibatalkan")
                }
                pageToken = next
            } else {
                pageToken = nil
            }
        } while pageToken != nil

        let managed = candidates.filter { $0.managed }
        if managed.count == 1 { return managed[0].id }
        if managed.count > 1 {
            rootScanHadError = true
            throw Self.driveError(30, "DRIVE_AMBIGUOUS_ROOT_FOLDER: \(managed.count) folder root '\(Self.folderName)' terkelola bays.Ai; operasi dibatalkan, tidak ada orphan yang dihapus. Sisakan satu folder root bernama itu di Drive.")
        }
        // 0 terkelola: adopsi tepat 1 legacy root bernama eksak.
        if candidates.count == 1 {
            let legacyID = candidates[0].id
            var req = URLRequest(url: try Self.driveURL(
                path: "/drive/v3/files/\(legacyID)",
                query: [.init(name: "fields", value: "id,appProperties")]))
            req.timeoutInterval = 30
            req.httpMethod = "PATCH"
            req.setValue("Bearer \(access)", forHTTPHeaderField: "Authorization")
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try SafeJSON103.data(withJSONObject: [
                "appProperties": ["managedBy": "bays.Ai"],
            ])
            let (_, resp) = try await CappedNetwork.data(for: req, maxBytes: CappedNetwork.googleJSONMaxBytes, maxRedirectHops: 0, hostPolicy: .publicOnly) // RONDE59_GOOGLE_NO_REDIRECT
            guard (resp as? HTTPURLResponse)?.statusCode == 200 else {
                rootScanHadError = true
                throw Self.driveError(30, "DRIVE_AMBIGUOUS_ROOT_FOLDER: adopsi folder root legacy '\(Self.folderName)' gagal menandai appProperties (HTTP \((resp as? HTTPURLResponse)?.statusCode ?? 0)); operasi dibatalkan, tidak ada orphan yang dihapus.")
            }
            return legacyID
        }
        if candidates.count > 1 {
            rootScanHadError = true
            throw Self.driveError(30, "DRIVE_AMBIGUOUS_ROOT_FOLDER: \(candidates.count) folder root legacy bernama '\(Self.folderName)'; operasi dibatalkan, tidak ada orphan yang dihapus. Sisakan satu folder root bernama itu di Drive.")
        }
        return try await createDriveFolder(name: Self.folderName, parentID: "root", access: access)
    }

    // MARK: Klasifikasi nama file secret (2 tingkat, per komponen path)

    private enum SecretTier { case none, tier1, tier2 }

    private nonisolated static func tokens(of raw: String) -> [String] {
        var out: [String] = []; var cur = ""
        var prevLower = false
        for ch in raw {
            if ch.isLetter || ch.isNumber {
                if ch.isUppercase && prevLower && !cur.isEmpty {
                    out.append(cur.lowercased()); cur = ""
                }
                cur.append(ch); prevLower = ch.isLowercase || ch.isNumber
            } else {
                if !cur.isEmpty { out.append(cur.lowercased()); cur = "" }
                prevLower = false
            }
        }
        if !cur.isEmpty { out.append(cur.lowercased()) }
        return out
    }

    private nonisolated static func secretTier(relativePath: String) -> SecretTier {
        let components = relativePath.split(separator: "/").map(String.init)
        guard let baseRaw = components.last else { return .none }
        let base = baseRaw.precomposedStringWithCanonicalMapping.lowercased()
        let tier1Names: Set<String> = [".env", "id_rsa", "id_dsa", "id_ecdsa", "id_ed25519",
            "credentials.json", "client_secret.json", "service-account.json",
            "service_account.json", "keychain.db", "keychain-2.db", "cookies.sqlite",
            "cookies.binarycookies", ".netrc", ".npmrc", ".pypirc"]
        if tier1Names.contains(base) || base.hasPrefix(".env.") { return .tier1 }
        var exts = base.split(separator: ".").dropFirst().map(String.init)
        if let last = exts.last, ["bak", "old", "orig", "tmp"].contains(last) { exts.removeLast() }
        let tier1Exts: Set<String> = ["pem", "key", "p12", "pfx", "mobileprovision",
                                      "keystore", "jks", "kdbx"]
        if let ext = exts.last, tier1Exts.contains(ext) { return .tier1 }
        let stem = (base as NSString).deletingPathExtension
        let toks = tokens(of: stem)
        if toks == ["secret"] || toks == ["secrets"] || toks == ["mnemonic"] { return .tier2 }
        let single: Set<String> = ["keychain", "credential", "credentials", "apikey",
            "apikeys", "privatekey", "privatekeys", "clientsecret", "accesstoken",
            "refreshtoken", "authtoken", "seedphrase"]
        if toks.contains(where: { single.contains($0) }) { return .tier2 }
        let pairs: Set<String> = ["api|key", "api|keys", "private|key", "private|keys",
            "signing|key", "master|key", "encryption|key", "client|secret",
            "app|secret", "jwt|secret", "webhook|secret", "access|token",
            "refresh|token", "auth|token", "bearer|token", "seed|phrase",
            "recovery|phrase"]
        for i in toks.indices.dropLast() where pairs.contains("\(toks[i])|\(toks[i + 1])") {
            return .tier2
        }
        return .none
    }

    private nonisolated static func isHiddenPath(_ relativePath: String) -> Bool {
        relativePath.split(separator: "/").contains { $0.hasPrefix(".") }
    }

    private nonisolated static func isTransientSQLiteSidecar(_ relativePath: String) -> Bool {
        let base = (relativePath as NSString).lastPathComponent.lowercased()
        return base.hasSuffix(".sqlite-wal") || base.hasSuffix(".sqlite-shm")
            || base.hasSuffix(".db-wal") || base.hasSuffix(".db-shm")
    }

    // MARK: Persiapan isi file sebelum upload (redaksi/scan, tanpa mutasi biner)

    // RONDE49_BACKUP_DETACHED: Sendable agar hasil prepare bisa
    // kembali dari Task.detached (payload Data/String/Bool).
    private enum Prepared: Sendable {

        case upload(Data)
        /// retainRemote: salinan bersih lama di Drive jangan dihapus orphan.
        case excluded(reason: String, retainRemote: Bool)
    }

    // RONDE49_BACKUP_DETACHED: bungkus hasil+MD5 satu detached.
    private struct PreparedUpload: Sendable {
        let prepared: Prepared
        let md5: String
    }

    private nonisolated static let redactedSentinel = "__BAYS_REDACTED_V1__"
    /// Ronde 30 (B1): alasan redaksi konten berlabel Secret.
    private nonisolated static let secretContentRedactedMarker = "SECRET_CONTENT_REDACTED"
    private nonisolated static let redactedNumberSentinel = "__BAYS_REDACTED_V1_NUM__"
    private nonisolated static let jsonByteLimit = 2_097_152
    private nonisolated static let textByteLimit = 1_048_576

    private nonisolated static let secretContentPatterns: [(String, String)] = [
        ("pem_private_key", #"-----BEGIN (?:RSA |EC |DSA |OPENSSH |ENCRYPTED )?PRIVATE KEY-----"#),
        ("llm_key", #"\bsk-(?:proj-|svcacct-|ant-api03-|or-v1-|live-|test-)?[A-Za-z0-9_-]{20,}"#),
        ("groq_key", #"\bgsk_[A-Za-z0-9]{20,}"#),
        ("google_key", #"\bAIza[0-9A-Za-z_-]{35}"#),
        ("google_oauth", #"\bya29\.[0-9A-Za-z_-]{20,}"#),
        ("github_token", #"\b(?:ghp|gho|ghu|ghs|ghr)_[A-Za-z0-9]{36,}|\bgithub_pat_[A-Za-z0-9_]{50,}"#),
        ("gitlab_token", #"\bglpat-[A-Za-z0-9_-]{20,}"#),
        ("slack_token", #"\bxox[baprs]-[0-9A-Za-z-]{20,}"#),
        ("hf_token", #"\bhf_[A-Za-z0-9]{30,}"#),
        ("aws_key", #"\b(?:AKIA|ASIA)[0-9A-Z]{16}\b"#),
        ("telegram_token", #"\b[0-9]{8,10}:AA[A-Za-z0-9_-]{33}\b"#),
        ("jwt", #"\beyJ[A-Za-z0-9_-]{10,}\.eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{16,}"#),
        ("bearer", #"(?i)authorization\s*:\s*bearer\s+[A-Za-z0-9._-]{16,}"#),
        ("env_assignment", #"\b[A-Z0-9_]*(?:API_KEY|CLIENT_SECRET|PRIVATE_KEY|ACCESS_TOKEN|REFRESH_TOKEN|AUTH_TOKEN|SECRET_KEY)\s*=\s*[^\s\"']{12,}"#),
        // Ronde 30 (B1): assignment password lowercase (password=...,
        // "password": "...") yang lolos pola env uppercase di atas.
        ("password_assignment", #"(?i)\b(?:password|passwd|pwd)\"?\s*[:=]\s*[\"']?[^\s\"']{4,}"#),
    ]

    private nonisolated static func secretRule(in text: String) -> String? {
        let placeholders = ["__bays_redacted", "your_", "your-", "example",
                            "placeholder", "changeme", "replace_me", "dummy",
                            "todo", "xxx"]
        for (rule, pattern) in secretContentPatterns {
            guard let re = try? NSRegularExpression(pattern: pattern) else { continue }
            let range = NSRange(text.startIndex..., in: text)
            for match in re.matches(in: text, range: range) {
                guard let r = Range(match.range, in: text) else { continue }
                let hit = text[r].lowercased()
                if placeholders.contains(where: { hit.contains($0) }) { continue }
                return rule
            }
        }
        // Ronde 30 (B1): seed phrase 12/24 kata lowercase berurutan.
        if containsSeedPhrase(text) { return "seed_phrase" }
        return nil
    }

    /// Ronde 30 (B1): deteksi sederhana seed phrase — run >=12 kata
    /// lowercase ASCII 3-8 huruf berurutan, jendela 12 kata semua
    /// berbeda (kalimat biasa hampir selalu mengulang kata fungsi).
    private nonisolated static func containsSeedPhrase(_ text: String) -> Bool {
        guard text.count >= 47 else { return false }
        let words = text.split(whereSeparator: {
            $0 == " " || $0 == "\n" || $0 == "\t" || $0 == "\r"
        })
        guard words.count >= 12 else { return false }
        var run: [String] = []
        for raw in words {
            let w = String(raw).trimmingCharacters(
                in: CharacterSet(charactersIn: "\"'`,;:()[]{}"))
            let isWord = (3...8).contains(w.count)
                && w.allSatisfy { $0.isASCII && $0.isLetter && $0.isLowercase }
            if isWord {
                run.append(w)
                if run.count >= 12, Set(run.suffix(12)).count == 12 {
                    return true
                }
            } else {
                run.removeAll()
            }
        }
        return false
    }

    private nonisolated static func isSensitiveJSONKey(_ key: String) -> Bool {
        let toks = tokens(of: key)
        let joined = toks.joined()
        let safeJoined: Set<String> = ["maxtokens", "mintokens", "prompttokens",
            "completiontokens", "totaltokens", "cachedtokens", "reasoningtokens",
            "tokencount", "tokenlimit", "tokenbudget", "tokenspersecond",
            "pagetoken", "nextpagetoken", "synctoken", "primarykey", "foreignkey",
            "sortkey", "cachekey", "hotkey", "hotkeys", "keybinding",
            "keybindings", "publickey", "tokenenabled"]
        if safeJoined.contains(joined) || joined.hasPrefix("keyboard") { return false }
        // Ronde 26: token tunggal, api_token, secret_access_key, auth,
        // seed ikut sensitif (safeJoined di atas tetap melindungi
        // maxtokens/tokencount/dll).
        let sensitiveJoined: Set<String> = ["apikey", "apikeys", "secret", "secrets",
            "clientsecret", "privatekey", "password", "passwd", "passphrase",
            "token", "apitoken", "secretaccesskey", "auth", "seed"]
        if sensitiveJoined.contains(joined) { return true }
        let sensitiveTokens: Set<String> = ["password", "passwd", "passphrase",
            "mnemonic", "credential", "credentials", "cookie", "authorization",
            "bearer", "keychain", "auth", "seed"]
        if toks.contains(where: { sensitiveTokens.contains($0) }) { return true }
        let pairs: Set<String> = ["api|key", "api|keys", "private|key", "private|keys",
            "client|secret", "app|secret", "jwt|secret", "webhook|secret",
            "secret|key", "access|token", "refresh|token", "auth|token",
            "bearer|token", "id|token", "session|token", "seed|phrase",
            "recovery|phrase", "signing|key", "master|key", "encryption|key",
            "api|token", "secret|access"]
        for i in toks.indices.dropLast() where pairs.contains("\(toks[i])|\(toks[i + 1])") {
            return true
        }
        return false
    }

    private nonisolated static func jsonDepth(_ value: Any, _ depth: Int = 0) -> Int {
        // RONDE40_JSON_DEPTH: ukur sampai persistenceMaxDepth (128);
        // rekursi berhenti di cap itu, aman untuk stack.
        if depth > JSONDepthGuard.persistenceMaxDepth { return depth }
        if let dict = value as? [String: Any] {
            return dict.values.map { jsonDepth($0, depth + 1) }.max() ?? depth
        }
        if let arr = value as? [Any] {
            return arr.map { jsonDepth($0, depth + 1) }.max() ?? depth
        }
        return depth
    }


    // Ronde 32 (temuan 2): denylist field stringified-JSON + URL.
    // ronde32-backup-denylist-stringified-json: customHeadersJSON /
    // extraBodyJSON / headersJSON selalu sentinel (isi header/body
    // bisa membawa kredensial apa pun); string JSON lain di-parse
    // rekursif dan diredaksi per kunci. ronde32-backup-strip-url-query:
    // baseURL/searchEndpoint/customRPCByChain dibuang query sensitif,
    // userinfo, dan fragment sebelum upload Drive.
    private nonisolated static func joinedKey(_ key: String) -> String {
        tokens(of: key).joined()
    }

    private nonisolated static func stripURLSecrets(_ raw: String,
                                        stripAllQuery: Bool) -> String {
        guard var c = URLComponents(string: raw),
              let scheme = c.scheme?.lowercased(),
              ["http", "https", "ws", "wss"].contains(scheme),
              c.host != nil else { return raw }
        let sensitiveNames: Set<String> = ["api_key", "apikey", "key",
            "token", "access_token", "refresh_token", "auth", "secret",
            "password", "passwd", "client_secret", "signature", "sig"]
        let items = c.queryItems ?? []
        let hasSensitive = items.contains {
            sensitiveNames.contains($0.name.lowercased())
        }
        // RONDE55_WEBHOOK_REDACT: token webhook di path URL wajib
        // diredaksi walau tanpa query/userinfo sensitif.
        let isWebhook55 = c.path.contains("/webhooks/")
            || c.path.contains("/services/")
        guard stripAllQuery || hasSensitive || isWebhook55
                || c.user != nil || c.password != nil else { return raw }
        c.user = nil; c.password = nil; c.fragment = nil
        if isWebhook55 {
            var segments55 = c.path.split(separator: "/").map(String.init)
            if segments55.count >= 2 {
                segments55[segments55.count - 1] = redactedSentinel
                c.path = "/" + segments55.joined(separator: "/")
            }
        }
        if stripAllQuery {
            // Placeholder templat ({query}) tanpa nama sensitif boleh
            // dipertahankan agar searchEndpoint tetap berfungsi.
            let kept = items.filter {
                !sensitiveNames.contains($0.name.lowercased())
                    && ($0.value ?? "").contains("{")
            }
            c.queryItems = kept.isEmpty ? nil : kept
        } else if hasSensitive {
            c.queryItems = nil
        }
        return c.string ?? redactedSentinel
    }

    private nonisolated static func redactStringifiedJSON(_ str: String,
                                              depth: Int = 0) -> String? {
        // RONDE40_JSON_DEPTH: batas persistenceMaxDepth (128);
        // kegagalan karena kedalaman = sentinel fail-closed,
        // bukan jatuh ke strip-URL saja di pemanggil.
        guard depth <= JSONDepthGuard.persistenceMaxDepth else {
            return redactedSentinel
        }
        let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("{") || trimmed.hasPrefix("["),
              trimmed.utf8.count <= jsonByteLimit else { return nil }
        guard let obj = try? CappedJSON.parseObject(
                  with: Data(trimmed.utf8), options: [.allowFragments],
                  maxDepth: JSONDepthGuard.persistenceMaxDepth) else {
            // Parse gagal karena kedalaman >128 (validateData false)
            // = sentinel; JSON rusak dangkal tetap nil (strip-URL).
            return JSONDepthGuard.validateData(
                Data(trimmed.utf8), maxBytes: jsonByteLimit,
                maxDepth: JSONDepthGuard.persistenceMaxDepth)
                ? nil : redactedSentinel
        }
        guard jsonDepth(obj) <= JSONDepthGuard.persistenceMaxDepth else {
            return redactedSentinel
        }
        guard let original = try? SafeJSON103.data(
                  withJSONObject: obj,
                  options: [.sortedKeys, .withoutEscapingSlashes]),
              let cleaned = try? SafeJSON103.data(
                  withJSONObject: redactJSONValue(obj, sensitive: false,
                                                  depth: depth + 1),
                  options: [.sortedKeys, .withoutEscapingSlashes])
        else { return redactedSentinel }
        if original == cleaned { return str }
        return String(decoding: cleaned, as: UTF8.self)
    }

    private nonisolated static func redactJSONValue(_ value: Any, sensitive: Bool,
                                        key: String = "",
                                        depth: Int = 0) -> Any {
        // RONDE40_JSON_DEPTH: rekursi redact total dibatasi 128,
        // termasuk stringified-JSON bersarang.
        if depth > JSONDepthGuard.persistenceMaxDepth {
            return redactedSentinel
        }
        if let dict = value as? [String: Any] {
            // Ronde 30 (B1): sibling sensitivity/privacyLevel == "secret"
            // (MemoryItem.sensitivity, Chat.privacyLevel) merambat ke
            // seluruh dict fail-closed; field labelnya sendiri
            // dipertahankan agar restore tidak menurunkan level diam-diam.
            let secretSibling = ["sensitivity", "privacyLevel"].contains {
                (dict[$0] as? String)?.lowercased() == "secret"
            }
            if secretSibling {
                NSLog("GoogleBackupService: %@ konten berlabel Secret diredaksi sebelum upload",
                      Self.secretContentRedactedMarker)
            }
            var out: [String: Any] = [:]
            for (k, v) in dict {
                let force = secretSibling
                    && k != "sensitivity" && k != "privacyLevel"
                // Ronde 32: nilai map customRPCByChain = URL per chain.
                let childKey = (joinedKey(k) == "customrpcbychain"
                    || key == "customRPCByChain") ? "customRPCByChain" : k
                out[k] = redactJSONValue(
                    v, sensitive: sensitive || force || isSensitiveJSONKey(k),
                    key: childKey, depth: depth + 1)
            }
            return out
        }
        if let arr = value as? [Any] {
            return arr.map {
                redactJSONValue($0, sensitive: sensitive, key: key,
                                depth: depth + 1)
            }
        }
        if value is NSNull { return value }
        if let num = value as? NSNumber {
            if CFGetTypeID(num) == CFBooleanGetTypeID() { return value }
            return sensitive ? redactedNumberSentinel : value
        }
        if let str = value as? String {
            if str.isEmpty { return str }
            if sensitive || secretRule(in: str) != nil { return redactedSentinel }
            let joined = joinedKey(key)
            if ["customheadersjson", "extrabodyjson", "headersjson"]
                .contains(joined) {
                return redactedSentinel
            }
            if ["baseurl", "searchendpoint", "relaywebsocketurl",
                "misescloudurl", "custommarketplaceurl", "customrpcbychain"]
                .contains(joined) {
                return stripURLSecrets(str, stripAllQuery: true)
            }
            if let nested = redactStringifiedJSON(str, depth: depth + 1) {
                return nested
            }
            return stripURLSecrets(str, stripAllQuery: false)
        }
        return value
    }

    /// Ronde 30 (B3): identitas stabil elemen array dict untuk merge
    /// sentinel (id/keychainAccount/name), nil bila tidak ada.
    private static func mergeIdentityKey(_ value: Any) -> String? {
        guard let dict = value as? [String: Any] else { return nil }
        for field in ["id", "keychainAccount", "name"] {
            if let s = dict[field] as? String, !s.isEmpty {
                return "\(field):\(s)"
            }
            if let n = dict[field] as? NSNumber,
               CFGetTypeID(n) != CFBooleanGetTypeID() {
                return "\(field):\(n.stringValue)"
            }
        }
        return nil
    }

    /// Gabung sentinel remote dengan nilai lokal; sentinel sisa dibersihkan
    /// jadi kosong/0 agar tidak pernah tertulis ke disk. Mengembalikan
    /// (nilai, jumlah field yang dikosongkan).
    private static func mergeRedactedJSON(remote: Any, local: Any?) -> (Any, Int) {
        if let dict = remote as? [String: Any] {
            let localDict = local as? [String: Any]
            var out: [String: Any] = [:]; var cleared = 0
            for (k, v) in dict {
                let (merged, n) = mergeRedactedJSON(remote: v, local: localDict?[k])
                out[k] = merged; cleared += n
            }
            return (out, cleared)
        }
        if let arr = remote as? [Any] {
            let localArr = local as? [Any]
            // Ronde 30 (B3): dict beridentitas dicocokkan via
            // mergeIdentityKey, bukan indeks (urutan berubah tidak
            // menukar pemilik kredensial). Identitas lokal duplikat =
            // ambigu, diperlakukan tanpa match (fail-closed).
            var localByIdentity: [String: Any] = [:]
            var duplicateIdentities = Set<String>()
            for item in localArr ?? [] {
                guard let key = mergeIdentityKey(item) else { continue }
                if localByIdentity[key] != nil {
                    duplicateIdentities.insert(key)
                } else {
                    localByIdentity[key] = item
                }
            }
            var out: [Any] = []; var cleared = 0
            for (i, v) in arr.enumerated() {
                let localItem: Any?
                if let key = mergeIdentityKey(v) {
                    localItem = duplicateIdentities.contains(key)
                        ? nil : localByIdentity[key]
                } else if v is [String: Any] || v is [Any] {
                    // Dict/array tanpa identitas: sentinel dikosongkan.
                    localItem = nil
                } else {
                    // Primitif tanpa identitas: per-indeks hanya bila
                    // jumlah elemen sama persis.
                    localItem = (localArr != nil && localArr!.count == arr.count)
                        ? localArr![i] : nil
                }
                let (merged, n) = mergeRedactedJSON(remote: v, local: localItem)
                out.append(merged); cleared += n
            }
            return (out, cleared)
        }
        if let str = remote as? String {
            if str == redactedSentinel {
                if let localStr = local as? String, !localStr.isEmpty,
                   localStr != redactedSentinel { return (localStr, 0) }
                return ("", 1)
            }
            if str == redactedNumberSentinel {
                if let num = local as? NSNumber,
                   CFGetTypeID(num) != CFBooleanGetTypeID() { return (num, 0) }
                return (0, 1)
            }
        }
        return (remote, 0)
    }


    /// Ronde 32 (temuan 3): ronde32-restore-host-swap-guard.
    /// Profil provider/PC/MCP/free-model hasil restore eksternal
    /// yang UUID/id-nya sama dengan lokal tetapi origin/host berubah
    /// TIDAK mewarisi Keychain/izin lokal: UUID baru (akun Keychain
    /// baru yang kosong), allowSecretMode/allowInsecureLocalHTTP/
    /// allowAgentTools dicabut, relay MCP dimatikan, sampai user
    /// mengonfirmasi ulang manual. Profil baru dari restore juga
    /// tidak membawa izin secret/insecure. Konektor sudah ditangani
    /// ConnectorSecurityPolicy.sanitizeStoredConnectors.
    private static func canonicalOrigin(_ raw: String) -> String {
        guard let c = URLComponents(string: raw),
              let scheme = c.scheme?.lowercased(),
              let host = c.host?.lowercased(), !host.isEmpty else {
            return "invalid:" + raw.lowercased()
        }
        let port = c.port.map { ":\($0)" } ?? ""
        return "\(scheme)://\(host)\(port)"
    }

    private static func applyRestoreHostSwapGuard(
        _ settings: inout AppSettings, previous: AppSettings
    ) {
        let prevProfiles = Dictionary(
            previous.profiles.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first })
        for i in settings.profiles.indices {
            let p = settings.profiles[i]
            if let prev = prevProfiles[p.id],
               prev.kind == p.kind,
               canonicalOrigin(prev.baseURL) == canonicalOrigin(p.baseURL),
               prev.customPath == p.customPath {
                continue // identitas+origin sama: izin lokal dipertahankan
            }
            settings.profiles[i].allowSecretMode = false
            settings.profiles[i].allowInsecureLocalHTTP = false
            if prevProfiles[p.id] != nil {
                let oldID = p.id
                settings.profiles[i].id = UUID()
                if settings.activeProfileID == oldID {
                    settings.activeProfileID = nil
                }
            }
        }
        let prevPCs = Dictionary(
            previous.pcProfiles.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first })
        for i in settings.pcProfiles.indices {
            let pc = settings.pcProfiles[i]
            if let prev = prevPCs[pc.id],
               prev.host.lowercased() == pc.host.lowercased(),
               prev.port == pc.port, prev.useTLS == pc.useTLS {
                continue
            }
            settings.pcProfiles[i].allowAgentTools = false
            if prevPCs[pc.id] != nil {
                let oldID = pc.id
                settings.pcProfiles[i].id = UUID()
                if settings.activePCID == oldID {
                    settings.activePCID = nil
                }
            }
        }
        if canonicalOrigin(settings.mcpServer.relayWebSocketURL)
            != canonicalOrigin(previous.mcpServer.relayWebSocketURL) {
            settings.mcpServer.relayEnabled = false
        }
        let prevFree = Dictionary(
            previous.freeModels.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first })
        for i in settings.freeModels.indices {
            let f = settings.freeModels[i]
            if let prev = prevFree[f.id],
               canonicalOrigin(prev.baseURL) != canonicalOrigin(f.baseURL) {
                settings.freeModels[i].enabled = false
            }
        }
    }

    // RONDE49_BACKUP_DETACHED: nonisolated static murni (tanpa
    // state instance) agar baca+redaksi+scan per file jalan di
    // Task.detached, bukan membekukan MainActor/UI. Pemanggil
    // restore preserved tetap sinkron di MainActor (di dalam
    // fence, dicatat utang) tetapi kini bisa ikut detached.
    private nonisolated static func prepareForUpload(
        relativePath: String, url: URL) -> Prepared {
        let tier = Self.secretTier(relativePath: relativePath)
        if tier == .tier1 { return .excluded(reason: "nama_file_secret_tier1", retainRemote: false) }
        if tier == .tier2 { return .excluded(reason: "nama_file_secret_tier2", retainRemote: true) }
        if Self.isHiddenPath(relativePath) {
            return .excluded(reason: "hidden", retainRemote: false)
        }
        if Self.isTransientSQLiteSidecar(relativePath) {
            return .excluded(reason: "sqlite_sidecar_transient", retainRemote: false)
        }
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        let ext = (relativePath as NSString).pathExtension.lowercased()
        // Ronde 26: sqlite/db/plist tidak bisa di-scan/redaksi andal ->
        // exclude fail-closed (salinan bersih lama di Drive dipertahankan).
        if ["sqlite", "sqlite3", "db", "plist"].contains(ext) {
            return .excluded(reason: "binary_db_plist_excluded", retainRemote: true)
        }
        let binaryExts: Set<String> = ["png", "jpg",
            "jpeg", "webp", "gif", "heic", "pdf", "mp3", "m4a", "wav", "mp4", "mov"]
        // Ronde 26: turunan JSON (.json.bak/.json.old/.json.tmp/.jsonl/
        // .ndjson) diperlakukan JSON teredaksi, bukan teks mentah.
        let nameParts = (relativePath as NSString).lastPathComponent
            .lowercased().split(separator: ".").map(String.init)
        let isJSONDerived = nameParts.dropFirst().contains("json")
        let isJSONLines = ext == "jsonl" || ext == "ndjson"
            || nameParts.dropFirst().contains("jsonl")
            || nameParts.dropFirst().contains("ndjson")
        if isJSONLines {
            guard size <= Self.jsonByteLimit,
                  let data = try? CappedFile.data(at: url, maxBytes: Self.jsonByteLimit),
                  let text = String(data: data, encoding: .utf8) else {
                return .excluded(reason: "malformed_jsonl_excluded", retainRemote: true)
            }
            var cleanedLines: [String] = []
            for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
                if line.trimmingCharacters(in: .whitespaces).isEmpty {
                    cleanedLines.append("")
                    continue
                }
                guard let obj = try? CappedJSON.parseObject(
                        with: Data(line.utf8), options: [.allowFragments],
                        maxDepth: JSONDepthGuard.persistenceMaxDepth),
                      Self.jsonDepth(obj)
                        <= JSONDepthGuard.persistenceMaxDepth, // RONDE40_JSON_DEPTH
                      let cleaned = try? SafeJSON103.data(
                        withJSONObject: Self.redactJSONValue(obj, sensitive: false),
                        options: [.sortedKeys, .withoutEscapingSlashes]) else {
                    return .excluded(reason: "malformed_jsonl_excluded",
                                     retainRemote: true)
                }
                cleanedLines.append(String(decoding: cleaned, as: UTF8.self))
            }
            return .upload(Data(cleanedLines.joined(separator: "\n").utf8))
        }
        if ext == "json" || isJSONDerived {
            guard size <= Self.jsonByteLimit else {
                return .excluded(reason: "oversized_json_excluded", retainRemote: true)
            }
            guard let data = try? CappedFile.data(at: url, maxBytes: Self.jsonByteLimit),
                  let obj = try? CappedJSON.parseObject(
                      with: data, options: [.allowFragments],
                      maxDepth: JSONDepthGuard.persistenceMaxDepth),
                  Self.jsonDepth(obj)
                    <= JSONDepthGuard.persistenceMaxDepth, // RONDE40_JSON_DEPTH
                  let cleaned = try? SafeJSON103.data(
                    withJSONObject: Self.redactJSONValue(obj, sensitive: false),
                    options: [.sortedKeys, .withoutEscapingSlashes])
            else { return .excluded(reason: "malformed_json_excluded", retainRemote: true) }
            return .upload(cleaned)
        }
        if binaryExts.contains(ext) {
            do {
                return .upload(try CappedFile.data(at: url, maxBytes: CappedFile.backupBinaryMaxBytes))
            } catch let e as NSError where e.domain == "bays.file" && e.code == 413 {
                return .excluded(reason: "oversized_binary_excluded", retainRemote: true)
            } catch {
                return .excluded(reason: "read_error", retainRemote: true)
            }
        }
        // Non-JSON non-biner dikenal: stat dulu, baca header 8 KiB.
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            return .excluded(reason: "read_error", retainRemote: true)
        }
        let header = (try? handle.read(upToCount: 8192)) ?? Data()
        try? handle.close()
        let looksBinary = header.contains(0)
            || header.starts(with: [0x89, 0x50, 0x4E, 0x47])
            || header.starts(with: [0xFF, 0xD8, 0xFF])
            || header.starts(with: Array("%PDF".utf8))
            || header.starts(with: Array("PK\u{03}\u{04}".utf8))
            || header.starts(with: Array("SQLite format 3".utf8))
            || header.starts(with: Array("bplist00".utf8))
        if looksBinary {
            // Ronde 26: biner tak terklasifikasi (termasuk plist/sqlite
            // berkedok ekstensi lain) exclude fail-closed.
            return .excluded(reason: "unclassified_binary_skipped", retainRemote: true)
        }
        let textExts: Set<String> = ["txt", "md", "markdown", "jsonl", "ndjson",
            "yaml", "yml", "toml", "ini", "cfg", "conf", "xml", "plist", "csv",
            "tsv", "log", "sh", "zsh", "bash", "py", "js", "ts", "jsx", "tsx",
            "swift", "html", "css", "sql", "graphql", "bak", "old", "orig", "tmp", ""]
        guard textExts.contains(ext) else {
            return .excluded(reason: "unclassified_binary_skipped", retainRemote: true)
        }
        guard size <= Self.textByteLimit else {
            return .excluded(reason: "oversized_text_excluded", retainRemote: true)
        }
        guard let data = try? CappedFile.data(at: url, maxBytes: Self.textByteLimit),
              let text = String(data: data, encoding: .utf8) else {
            return .excluded(reason: "unclassified_binary_skipped", retainRemote: true)
        }
        if let rule = Self.secretRule(in: text) {
            return .excluded(reason: "secret_dalam_file:\(rule)", retainRemote: true)
        }
        return .upload(data)
    }

    /// Seluruh file reguler non-symlink Documents/bays + flag error enumerasi.
    /// Ronde 15 fail-closed: >backupMaxFiles file = limitExceeded (hadError
    /// ikut true sehingga orphan-delete Drive nonaktif) dan pemanggil WAJIB
    /// membatalkan backup/restore — daftar parsial tidak pernah dipakai,
    /// karena backup parsial yang terlihat sukses lebih berbahaya daripada
    /// gagal terang-terangan. >20.000 file di sandbox pribadi hampir pasti
    /// anomali (cache/temp bocor).
    // RONDE50_LOCAL_SCAN_DETACHED: hasil scan Sendable (tuple tidak
    // conform Sendable) agar enumerasi s.d. 20.001 entri + stat
    // snapshot jalan di Task.detached, bukan membekukan MainActor.
    // Root ditangkap pemanggil di MainActor (semantik migrasi/
    // create-dir + murni-saat-fence getter root dipertahankan).
    private struct LocalFileEntry: Sendable {
        let relative: String
        let url: URL
    }
    private struct LocalScan: Sendable {
        let files: [LocalFileEntry]
        let hadError: Bool
        let limitExceeded: Bool
    }
    private struct ScanWithSnapshot50: Sendable {
        let scan: LocalScan
        let snapshot: [String: String]
    }
    private nonisolated static func localFiles(root: URL) -> LocalScan {
        let fm = FileManager()
        var hadError = false
        guard let en = fm.enumerator(at: root,
                includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
                options: [],
                errorHandler: { _, _ in hadError = true; return true })
        else { return LocalScan(files: [], hadError: true, limitExceeded: false) }
        var out: [LocalFileEntry] = []
        var limitExceeded = false
        while let url = en.nextObject() as? URL {
            let overLimit: Bool = autoreleasepool {
                let vals = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                // RONDE108_SCAN_PARSIAL_FAIL_CLOSED: entri yang
                // gagal di-stat tidak terklasifikasi; dulu di-skip
                // senyap sehingga scan parsial terlihat bersih.
                if vals == nil { hadError = true; return false }
                guard vals?.isRegularFile == true, vals?.isSymbolicLink != true else { return false }
                let rel = String(url.path.dropFirst(root.path.count + 1))
                out.append(LocalFileEntry(relative: rel, url: url))
                return out.count > CappedEnumeration.backupMaxFiles
            }
            if overLimit {
                limitExceeded = true
                hadError = true
                break
            }
        }
        return LocalScan(files: out.sorted { $0.relative < $1.relative },
                         hadError: hadError, limitExceeded: limitExceeded)
    }

    /// RONDE50_LOCAL_SCAN_DETACHED: snapshot (size,mtime) file verdict
    /// .ok (dulu nested di backupNow, stat s.d. 20.000 di MainActor
    /// 2x per backup). Satu pass detached bersama scan agar jendela
    /// scan->snapshot tidak melebar.
    private nonisolated static func okSnapshot45(
        _ list: [LocalFileEntry]) -> [String: String] {
        var snap: [String: String] = [:]
        for f in list {
            guard case .ok = restorePathVerdict(f.relative)
            else { continue }
            let vals = try? f.url.resourceValues(
                forKeys: [.fileSizeKey, .contentModificationDateKey])
            snap[f.relative] = "\(vals?.fileSize ?? -1)|\(vals?.contentModificationDate?.timeIntervalSince1970 ?? -1)"
        }
        return snap
    }

    // RONDE50_PRESERVED_DETACHED: hasil/kegagalan Sendable; error
    // menyeberang batas sebagai domain/code/message, di-rethrow
    // pemanggil di MainActor dengan identitas sama.
    private struct PreservedStageResult: Sendable {
        let manifest: [String: Int64]
        let hashes: [String: String]
        let totalStagedBytes: Int64
    }
    private struct PreservedStageFailure: Sendable, Error {
        let domain: String
        let code: Int
        let message: String
    }
    private nonisolated static func stagePreservedFiles(
        local: [LocalFileEntry], acceptedLower: Set<String>,
        staging: URL, maxTotalBytes: Int64
    ) -> Result<PreservedStageResult, PreservedStageFailure> {
        func fail(_ code: Int, _ message: String) -> PreservedStageFailure {
            PreservedStageFailure(domain: "bays.google", code: code,
                                  message: message)
        }
        let fm = FileManager()
        var manifest: [String: Int64] = [:]
        var manifestHashes: [String: String] = [:]
        var totalStagedBytes: Int64 = 0
        do {
            for file in local where !acceptedLower.contains(file.relative.lowercased())
                && !isTransientSQLiteSidecar(file.relative)
                && (isHiddenPath(file.relative)
                    || secretTier(relativePath: file.relative) != .none
                    || { if case .excluded = prepareForUpload(
                            relativePath: file.relative, url: file.url) {
                            return true } else { return false } }())
                && !(isHiddenPath(file.relative)
                     && (file.relative as NSString).lastPathComponent
                        .lowercased().contains("manifest")) {
                let srcSize = Int64((try? file.url.resourceValues(
                    forKeys: [.fileSizeKey]).fileSize) ?? 0)
                guard totalStagedBytes + srcSize <= maxTotalBytes else {
                    return .failure(fail(26, "Restore dibatalkan: total staging melebihi \(maxTotalBytes / 1024 / 1024)MB"))
                }
                try DiskGuard.requireFree(neededBytes: srcSize)
                let dest = staging.appendingPathComponent(file.relative)
                // RONDE36_STAGING_SANITIZE: jalur preserved sama
                // ketatnya dengan jalur remote (prefix kanonik,
                // bukan symlink).
                let srcVals = try? file.url.resourceValues(
                    forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                guard srcVals?.isRegularFile == true,
                      srcVals?.isSymbolicLink != true,
                      dest.standardizedFileURL.path.hasPrefix(
                          staging.standardizedFileURL.path + "/") else {
                    return .failure(fail(31, "RESTORE_STAGING_INCOMPLETE: file lokal terpertahankan \(file.relative) bukan file reguler aman; restore dibatalkan sebelum swap, data lokal utuh"))
                }
                try fm.createDirectory(at: dest.deletingLastPathComponent(),
                                       withIntermediateDirectories: true)
                try fm.copyItem(at: file.url, to: dest)
                let size = (try? dest.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                totalStagedBytes += Int64(size)
                manifest[file.relative] = Int64(size)
                // RONDE41_04_JOURNAL_FILE_HASH: hash hasil salinan di
                // staging (streaming); gagal hash = abort sebelum
                // swap, data lokal utuh.
                guard let preservedMD5 = md5Hex(fileAt: dest) else {
                    return .failure(fail(31, "RESTORE_STAGING_INCOMPLETE: file lokal terpertahankan \(file.relative) gagal di-hash di staging; restore dibatalkan sebelum swap, data lokal utuh"))
                }
                manifestHashes[file.relative] = preservedMD5
            }
        } catch {
            let e = error as NSError
            return .failure(PreservedStageFailure(
                domain: e.domain, code: e.code,
                message: e.localizedDescription))
        }
        return .success(PreservedStageResult(
            manifest: manifest, hashes: manifestHashes,
            totalStagedBytes: totalStagedBytes))
    }

    // RONDE47_HASH_DETACHED: nonisolated agar bisa di-hash di
    // Task.detached, bukan MainActor (kelas ini @MainActor).
    private nonisolated static func md5Hex(_ data: Data) -> String {
        Insecure.MD5.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func uploadFile(data: Data, name: String, parentID: String, existingID: String?, access: String) async throws {
        let boundary = "bays-\(UUID().uuidString)"
        var body = Data()
        var meta: [String: Any] = ["name": name,
                                   "appProperties": ["managedBy": "bays.Ai"]]
        if existingID == nil { meta["parents"] = [parentID] }
        body.append("--\(boundary)\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n".data(using: .utf8)!)
        body.append(try SafeJSON103.data(withJSONObject: meta))
        body.append("\r\n--\(boundary)\r\nContent-Type: application/octet-stream\r\n\r\n".data(using: .utf8)!)
        body.append(data)
        body.append("\r\n--\(boundary)--".data(using: .utf8)!)
        let uploadPath: String
        if let existingID {
            uploadPath = "/upload/drive/v3/files/\(try Self.validatedDriveID(existingID))"
        } else {
            _ = try Self.validatedDriveID(parentID)
            uploadPath = "/upload/drive/v3/files"
        }
        // RONDE57_DRIVE_UPLOAD_VERIFY: minta md5Checksum/size/id
        // agar byte yang diterima Drive bisa diverifikasi, bukan
        // hanya status 200 (manifest dulu mengklaim md5 lokal
        // tanpa bukti Drive memegang byte itu).
        var req = URLRequest(url: try Self.driveURL(
            path: uploadPath, query: [.init(name: "uploadType", value: "multipart"),
                                      .init(name: "fields", value: "id,name,md5Checksum,size")]))
        req.timeoutInterval = 120
        req.httpMethod = existingID == nil ? "POST" : "PATCH"
        req.setValue("Bearer \(access)", forHTTPHeaderField: "Authorization")
        req.setValue("multipart/related; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        req.httpBody = body
        let (respData, resp) = try await CappedNetwork.data(for: req, maxBytes: CappedNetwork.googleSmallMaxBytes, maxRedirectHops: 0, hostPolicy: .publicOnly) // RONDE59_GOOGLE_NO_REDIRECT
        guard [200, 201].contains((resp as? HTTPURLResponse)?.statusCode ?? 0) else {
            throw NSError(domain: "bays.google", code: 9,
                          userInfo: [NSLocalizedDescriptionKey: "Upload \(name) gagal: \(String(decoding: respData, as: UTF8.self).prefix(160))"])
        }
        // RONDE57_DRIVE_UPLOAD_VERIFY: field yang DIKEMBALIKAN wajib
        // cocok persis; mismatch = throw (manifest/lastBackupAt
        // tidak naik). Field absen tidak menggagalkan (perilaku
        // fields multipart belum terverifikasi device) — sisa
        // dicatat di evaluasi, bukan diklaim terverifikasi penuh.
        if let obj57 = (try? CappedJSON.parseObject(with: respData)) as? [String: Any] {
            if let md5Remote57 = obj57["md5Checksum"] as? String,
               md5Remote57.lowercased() != Self.md5Hex(data) {
                throw NSError(domain: "bays.google", code: 57,
                              userInfo: [NSLocalizedDescriptionKey: "Upload \(name) md5 Drive tidak cocok dengan byte lokal, backup tidak diklaim sukses."])
            }
            if let sizeRemote57 = obj57["size"] as? String,
               Int64(sizeRemote57) != Int64(data.count) {
                throw NSError(domain: "bays.google", code: 57,
                              userInfo: [NSLocalizedDescriptionKey: "Upload \(name) size Drive tidak cocok dengan byte lokal, backup tidak diklaim sukses."])
            }
            if let existingID, let idRemote57 = obj57["id"] as? String,
               idRemote57 != existingID {
                throw NSError(domain: "bays.google", code: 57,
                              userInfo: [NSLocalizedDescriptionKey: "Upload \(name) id Drive berubah dari target PATCH, backup tidak diklaim sukses."])
            }
        }
    }

    private func deleteDriveItem(id: String, access: String) async -> Bool {
        guard Self.isValidDriveID(id),
              let url = try? Self.driveURL(path: "/drive/v3/files/\(id)") else { return false }
        var req = URLRequest(url: url)
        req.timeoutInterval = 30
        req.httpMethod = "DELETE"
        req.setValue("Bearer \(access)", forHTTPHeaderField: "Authorization")
        guard let (_, resp) = try? await CappedNetwork.truncatedData(for: req, maxBytes: CappedNetwork.googleSmallMaxBytes, maxRedirectHops: 0, hostPolicy: .publicOnly) else { return false } // RONDE59_GOOGLE_NO_REDIRECT
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        return code == 200 || code == 204 || code == 404
    }

    // MARK: Jurnal swap restore (rollback-safe, deterministik)

    private struct RestoreJournal: Codable {
        var phase: String
        var manifest: [String: Int64]
        /// RONDE36_JOURNAL_HASH: SHA-256 phase+manifest. RONDE40:
        /// opsional hanya agar ter-decode; readJournal mewajibkan
        /// hash ada + cocok (tanpa hash = tidak dipercaya).
        var hash: String?
        /// RONDE41_04_JOURNAL_FILE_HASH: MD5 per file (pola md5
        /// manifest Drive existing) untuk file staging/root hasil
        /// swap; kunci wajib sama persis dengan manifest. Opsional
        /// agar jurnal lama (ronde36-40, ukuran-saja) tetap
        /// ter-decode dan recovery legacy tidak terkunci: tanpa
        /// fileHashes verifikasi tetap ukuran-saja seperti dulu,
        /// dengan fileHashes mismatch = jangan commit/promosi.
        var fileHashes: [String: String]?
        /// RONDE41_04_JOURNAL_FILE_HASH: MD5 per file root lama
        /// yang akan jadi rollback, ditangkap sesudah checkpoint+
        /// close SQLite tepat sebelum swap. Opsional/legacy sama
        /// seperti fileHashes; bila ada dan mismatch, rollback
        /// tidak boleh menimpa/menghapus root yang masih ada.
        var rollbackHashes: [String: String]?
    }

    /// RONDE41_04_JOURNAL_FILE_HASH: hash jurnal mengikat juga
    /// fileHashes/rollbackHashes bila ada. Tanpa keduanya rumus
    /// identik ronde36-40, jadi jurnal lama tetap terverifikasi;
    /// jurnal baru dibaca versi lama akan mismatch hash dan jatuh
    /// ke rollback aman (tidak dipercaya), bukan commit buta.
    private static func journalHash(
        phase: String, manifest: [String: Int64],
        fileHashes: [String: String]? = nil,
        rollbackHashes: [String: String]? = nil) -> String {
        var lines = manifest.sorted { $0.key < $1.key }.map {
            "\($0.key)\u{1f}\($0.value)"
        }
        if let fileHashes, !fileHashes.isEmpty {
            lines += fileHashes.sorted { $0.key < $1.key }.map {
                "file\u{1f}\($0.key)\u{1f}\($0.value.lowercased())"
            }
        }
        if let rollbackHashes, !rollbackHashes.isEmpty {
            lines += rollbackHashes.sorted { $0.key < $1.key }.map {
                "rollback\u{1f}\($0.key)\u{1f}\($0.value.lowercased())"
            }
        }
        return SHA256.hash(data: Data(
            ([phase] + lines).joined(separator: "\n").utf8))
            .map { String(format: "%02x", $0) }.joined()
    }

    /// RONDE41_04_JOURNAL_FILE_HASH: MD5 streaming per file agar
    /// file besar (DB/media) tidak dimuat utuh ke memori saat
    /// capture/verifikasi. nil = bukan reguler/symlink/gagal baca.
    private nonisolated static func md5Hex(fileAt url: URL) -> String? { // RONDE47_HASH_DETACHED
        let vals = try? url.resourceValues(
            forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard vals?.isRegularFile == true,
              vals?.isSymbolicLink != true,
              let handle = try? FileHandle(forReadingFrom: url)
        else { return nil }
        defer { try? handle.close() }
        var hasher = Insecure.MD5()
        while true {
            let chunk: Data?
            do { chunk = try handle.read(upToCount: 1_048_576) }
            catch { return nil }
            guard let chunk, !chunk.isEmpty else { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize()
            .map { String(format: "%02x", $0) }.joined()
    }

    /// RONDE41_04_JOURNAL_FILE_HASH: tangkap MD5 semua file
    /// reguler non-symlink di pohon (kecuali .DS_Store/sidecar
    /// SQLite transien, sama dengan pengecualian manifestMatches).
    /// nil = ada file gagal di-hash / jumlah melebihi cap.
    private nonisolated static func captureTreeHashes(root: URL) -> [String: String]? { // RONDE47_HASH_DETACHED
        let fm = FileManager.default
        guard let en = fm.enumerator(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
            options: [], errorHandler: { _, _ in false }) else { return nil }
        var out: [String: String] = [:]
        while let url = en.nextObject() as? URL {
            let vals = try? url.resourceValues(
                forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard vals?.isRegularFile == true,
                  vals?.isSymbolicLink != true else { continue }
            let rel = String(url.path.dropFirst(root.path.count + 1))
            if url.lastPathComponent == ".DS_Store"
                || Self.isTransientSQLiteSidecar(rel) { continue }
            guard out.count < Self.maxRestoreFiles,
                  let md5 = Self.md5Hex(fileAt: url) else { return nil }
            out[rel] = md5
        }
        return out
    }

    /// RONDE41_04_JOURNAL_FILE_HASH: verifikasi ketat pohon vs
    /// hash yang diharapkan (himpunan file + MD5 tiap file).
    /// Enumerasi dari disk, kunci jurnal tidak pernah dijadikan
    /// path. Pengecualian .DS_Store/sidecar hanya bila tidak ada
    /// di expected, sama seperti manifestMatches.
    private nonisolated static func treeHashesMatch(root: URL, // RONDE47_HASH_DETACHED
                                 expected: [String: String]) -> Bool {
        guard !expected.isEmpty,
              expected.count <= Self.maxRestoreFiles else { return false }
        let fm = FileManager.default
        guard let en = fm.enumerator(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
            options: [], errorHandler: { _, _ in false }) else { return false }
        // RONDE42_RECOVERY_HASH_EARLY_EXIT: kumpulkan path dulu
        // (murah), himpunan kunci wajib sama persis sebelum hashing
        // apa pun; lalu hash satu-satu dan berhenti di mismatch
        // pertama. Dulu seluruh pohon di-hash walau file pertama
        // sudah mismatch — recovery init sinkron menahan launch.
        var urlsByRel: [String: URL] = [:]
        while let url = en.nextObject() as? URL {
            let vals = try? url.resourceValues(
                forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard vals?.isRegularFile == true,
                  vals?.isSymbolicLink != true else { continue }
            let rel = String(url.path.dropFirst(root.path.count + 1))
            if expected[rel] == nil,
               (url.lastPathComponent == ".DS_Store"
                   || Self.isTransientSQLiteSidecar(rel)) { continue }
            guard urlsByRel.count < Self.maxRestoreFiles,
                  urlsByRel[rel] == nil else { return false }
            urlsByRel[rel] = url
        }
        guard Set(urlsByRel.keys) == Set(expected.keys) else { return false }
        for (rel, url) in urlsByRel {
            guard Self.md5Hex(fileAt: url)
                    == expected[rel]?.lowercased() else { return false }
        }
        return true
    }

    private var documentsDir: URL {
        // RONDE35_B2_ROOT_PURE
        PersistenceStore.rootURLWithoutCreating.deletingLastPathComponent()
    }
    private var restoreStagingDir: URL {
        documentsDir.appendingPathComponent(".bays-restore-staging", isDirectory: true)
    }
    private var restoreRollbackDir: URL {
        documentsDir.appendingPathComponent(".bays-restore-rollback", isDirectory: true)
    }
    private var restoreJournalURL: URL {
        documentsDir.appendingPathComponent(".bays-restore-journal.json")
    }

    /// RONDE36_JOURNAL_HASH: mengembalikan keberhasilan tulis; fase
    /// swapping WAJIB abort bila jurnal tidak tertulis (swap tanpa
    /// jurnal = recovery buta).
    @discardableResult
    private func writeJournal(
        phase: String, manifest: [String: Int64],
        fileHashes: [String: String]? = nil,
        rollbackHashes: [String: String]? = nil) -> Bool {
        // RONDE41_04_JOURNAL_FILE_HASH: kosong dinormalisasi nil
        // (legacy ukuran-saja), nilai selalu lowercase.
        let files = (fileHashes?.isEmpty ?? true) ? nil
            : fileHashes?.mapValues { $0.lowercased() }
        let rollback = (rollbackHashes?.isEmpty ?? true) ? nil
            : rollbackHashes?.mapValues { $0.lowercased() }
        let journal = RestoreJournal(
            phase: phase, manifest: manifest,
            hash: Self.journalHash(phase: phase, manifest: manifest,
                                   fileHashes: files,
                                   rollbackHashes: rollback),
            fileHashes: files, rollbackHashes: rollback)
        guard let data = try? JSONEncoder().encode(journal),
              // RONDE39_CAP_TULIS_BACA: jurnal wajib terbaca cap 8MB.
              data.count <= CappedFile.smallJSONMaxBytes else { return false }
        do {
            try data.write(to: restoreJournalURL, options: .atomic)
        } catch { return false }
        if let handle = try? FileHandle(forWritingTo: restoreJournalURL) {
            try? handle.synchronize(); try? handle.close()
        }
        return FileManager.default.fileExists(atPath: restoreJournalURL.path)
    }

    private func readJournal() -> RestoreJournal? {
        guard let data = try? CappedFile.data(at: restoreJournalURL, maxBytes: CappedFile.smallJSONMaxBytes) else { return nil }
        guard let journal = try? CappedJSON.decode(
                  RestoreJournal.self, from: data,
                  maxDepth: JSONDepthGuard.persistenceMaxDepth) // RONDE40_JSON_DEPTH
        else { return nil }
        // RONDE40_MANIFEST_PHASE2: hash wajib; tanpa hash / tidak
        // cocok = jurnal korup/diutak-atik/legacy, tidak dipercaya
        // (nil -> recovery rollback aman), bukan diterima diam-diam.
        // RONDE41_04_JOURNAL_FILE_HASH: hash jurnal kini juga
        // mengikat fileHashes/rollbackHashes; jurnal lama tanpa
        // keduanya tetap lolos dengan rumus lama (legacy).
        guard let hash = journal.hash,
              hash == Self.journalHash(
                  phase: journal.phase, manifest: journal.manifest,
                  fileHashes: journal.fileHashes,
                  rollbackHashes: journal.rollbackHashes)
        else { return nil }
        // RONDE41_04_JOURNAL_FILE_HASH: hash per file yang ada
        // wajib utuh dan berformat MD5; parsial/malformed =
        // tidak dipercaya (nil -> rollback aman, jangan commit),
        // bukan diterima sebagian. fileHashes wajib menutup
        // persis himpunan manifest.
        func validHashes(_ hashes: [String: String]?) -> Bool {
            guard let hashes else { return true }
            guard !hashes.isEmpty,
                  hashes.count <= Self.maxRestoreFiles else { return false }
            return hashes.values.allSatisfy {
                $0.count == 32 && $0.allSatisfy { $0.isHexDigit }
            }
        }
        guard validHashes(journal.fileHashes),
              validHashes(journal.rollbackHashes),
              journal.fileHashes == nil
                || Set(journal.fileHashes!.keys)
                    == Set(journal.manifest.keys)
        else { return nil }
        return journal
    }

    /// Ronde 18: bi-implikasi penuh — manifest kosong tidak pernah
    /// lolos vakum (restore sah selalu >=1 file diterima), dan file
    /// reguler ekstra di root di luar manifest menggagalkan verifikasi.
    /// Pengecualian sempit: .DS_Store dan sidecar SQLite transien yang
    /// TIDAK ada di manifest diabaikan (metadata sistem bisa muncul
    /// sesudah swap); bila ada di manifest, tetap wajib cocok persis.
    /// RONDE41_04_JOURNAL_FILE_HASH: fileHashes nil/kosong =
    /// legacy ukuran-saja (jurnal lama tetap bisa recovery);
    /// bila ada, kunci wajib sama persis manifest dan MD5 tiap
    /// file wajib cocok — mismatch/gagal baca = false terang
    /// (pemanggil abort/rollback, jangan commit/promosi).
    private nonisolated static func manifestMatches( // RONDE47_HASH_DETACHED
        root: URL, manifest: [String: Int64],
        fileHashes: [String: String]? = nil) -> Bool {
        guard !manifest.isEmpty, manifest.count <= Self.maxRestoreFiles else { return false }
        if let fileHashes, !fileHashes.isEmpty,
           Set(fileHashes.keys) != Set(manifest.keys) { return false }
        let fm = FileManager.default
        guard let en = fm.enumerator(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey],
            options: [], errorHandler: { _, _ in false }) else { return false }
        var actual: [String: Int64] = [:]
        var actualURLs: [String: URL] = [:]
        while let url = en.nextObject() as? URL {
            let vals = try? url.resourceValues(
                forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard vals?.isRegularFile == true, vals?.isSymbolicLink != true else { continue }
            let rel = String(url.path.dropFirst(root.path.count + 1))
            if manifest[rel] == nil,
               (url.lastPathComponent == ".DS_Store"
                   || Self.isTransientSQLiteSidecar(rel)) { continue }
            actual[rel] = Int64(vals?.fileSize ?? -1)
            actualURLs[rel] = url
            guard actual.count <= Self.maxRestoreFiles else { return false }
        }
        guard actual == manifest else { return false }
        guard let fileHashes, !fileHashes.isEmpty else { return true }
        for (rel, expected) in fileHashes {
            guard let url = actualURLs[rel],
                  Self.md5Hex(fileAt: url) == expected.lowercased()
            else { return false }
        }
        return true
    }

    /// Pulihkan swap restore yang terputus (kill/crash) sebelum backup/restore.
    private func recoverInterruptedRestoreIfNeeded() {
        let fm = FileManager.default
        let root = PersistenceStore.rootURLWithoutCreating // RONDE35_B2_ROOT_PURE
        let rootExists = fm.fileExists(atPath: root.path)
        let rollbackExists = fm.fileExists(atPath: restoreRollbackDir.path)
        // RONDE42_RECOVERY_FAST_PATH: launch normal tanpa artefak
        // restore terputus (tanpa rollback/staging/jurnal) keluar
        // sebelum baca jurnal/hashing apa pun. Recovery tetap
        // sinkron bila artefak ada: AppStore memuat state tepat
        // sesudah service ini dibuat, async = state termuat dari
        // root yang belum dipulihkan (ditolak, bukan dioptimasi).
        if rootExists, !rollbackExists,
           !fm.fileExists(atPath: restoreStagingDir.path),
           !fm.fileExists(atPath: restoreJournalURL.path) {
            return
        }
        let journal = readJournal()
        if !rootExists && rollbackExists {
            // RONDE41_04_JOURNAL_FILE_HASH: rollback ber-hash wajib
            // lolos MD5 sebelum dipromosikan; mismatch = tahan
            // semua (rollback+jurnal+staging utuh) untuk periksa
            // manual, jangan promosikan data korup. Legacy tanpa
            // rollbackHashes tetap jalan seperti dulu.
            if let rollbackHashes = journal?.rollbackHashes,
               !Self.treeHashesMatch(root: restoreRollbackDir,
                                expected: rollbackHashes) {
                holdRecovery("Recovery restore ditahan: hash rollback tidak cocok jurnal (RONDE41_04_JOURNAL_FILE_HASH); rollback dan jurnal dipertahankan, periksa manual sebelum lanjut")
                return
            }
            // RONDE46_PROMOTION_VERIFIED: jurnal hanya dihapus
            // sesudah promosi terbukti di disk; move gagal = tahan
            // rollback+jurnal (satu-satunya salinan) untuk manual.
            try? fm.moveItem(at: restoreRollbackDir, to: root)
            guard fm.fileExists(atPath: root.path),
                  !fm.fileExists(atPath: restoreRollbackDir.path) else {
                holdRecovery("Recovery restore ditahan: promosi rollback gagal (RONDE46_PROMOTION_VERIFIED); rollback dan jurnal dipertahankan, periksa manual sebelum lanjut")
                return
            }
            try? fm.removeItem(at: restoreStagingDir)
            try? fm.removeItem(at: restoreJournalURL)
            setStatus("Restore terputus dipulihkan dari rollback")
            return
        }
        if rootExists && rollbackExists {
            // RONDE45_COMMITTED_ROOT_WINS: fase committed berarti
            // keputusan commit sudah dibuat sesudah verifikasi
            // pasca-swap + reload; root menang TANPA manifestMatches.
            // Sebelumnya cleanup rollback yang gagal + mutasi sah
            // root sesudahnya membuat launch berikut menilai tidak
            // committed lalu MENGHAPUS root baru dan mempromosikan
            // rollback lama (kehilangan data). swapped_unverified
            // tetap wajib manifestMatches (belum ada keputusan).
            // Jurnal hilang/tidak terbaca + root+rollback = tahan,
            // jangan pernah auto-hapus root tanpa bukti fase.
            if journal == nil {
                holdRecovery("Recovery restore ditahan: jurnal hilang/tidak terbaca tetapi root dan rollback sama-sama ada (RONDE45_COMMITTED_ROOT_WINS); keduanya dipertahankan, periksa manual sebelum lanjut")
                return
            }
            let committed = journal?.phase == "committed"
                || (journal?.phase == "swapped_unverified"
                    && Self.manifestMatches(root: root,
                                       manifest: journal?.manifest ?? [:],
                                       fileHashes: journal?.fileHashes))
            // RONDE41_04_JOURNAL_FILE_HASH: sebelum rollback
            // menimpa root, rollback ber-hash wajib lolos MD5;
            // mismatch = tahan root+rollback+jurnal apa adanya
            // (jangan hapus root demi rollback korup).
            if !committed, let rollbackHashes = journal?.rollbackHashes,
               !Self.treeHashesMatch(root: restoreRollbackDir,
                                expected: rollbackHashes) {
                holdRecovery("Recovery restore ditahan: root hasil swap tidak terverifikasi dan hash rollback tidak cocok jurnal (RONDE41_04_JOURNAL_FILE_HASH); root, rollback, dan jurnal dipertahankan, periksa manual sebelum lanjut")
                return
            }
            // RONDE35_B3_JOURNAL_KEPT_ON_CLEANUP_FAIL: jurnal hanya
            // dihapus sesudah keadaan akhir terverifikasi di disk;
            // cleanup gagal = jurnal dipertahankan agar recovery
            // berikutnya tidak me-rollback restore yang sah.
            var cleanupOK = true
            if committed {
                try? fm.removeItem(at: restoreRollbackDir)
                cleanupOK = !fm.fileExists(atPath: restoreRollbackDir.path)
            } else {
                try? fm.removeItem(at: root)
                if !fm.fileExists(atPath: root.path) {
                    try? fm.moveItem(at: restoreRollbackDir, to: root)
                }
                cleanupOK = fm.fileExists(atPath: root.path)
                    && !fm.fileExists(atPath: restoreRollbackDir.path)
            }
            if cleanupOK {
                try? fm.removeItem(at: restoreStagingDir)
                try? fm.removeItem(at: restoreJournalURL)
            } else if committed {
                // Root sah hasil commit; rollback saja yang gagal
                // dihapus. Jurnal dipertahankan, aman diteruskan.
                setStatus("Recovery restore belum bersih: jurnal dipertahankan, periksa ruang/file lalu buka lagi aplikasi")
            } else {
                // RONDE47_RECOVERY_CLEANUP_HOLD: cleanup gagal fase
                // non-committed (root hilang/rollback gagal promosi)
                // WAJIB menahan fence + menolak backup/restore. Dulu
                // hanya setStatus: sesi berjalan di atas root ambigu
                // dan backup bisa me-mirror root kosong ke Drive,
                // menimpa backup bagus + orphan-delete remote.
                holdRecovery("Recovery restore ditahan: cleanup rollback gagal dan keadaan root ambigu (RONDE47_RECOVERY_CLEANUP_HOLD); root, rollback, dan jurnal dipertahankan, periksa manual sebelum lanjut")
            }
            return
        }
        if rootExists && !rollbackExists && fm.fileExists(atPath: restoreStagingDir.path) {
            try? fm.removeItem(at: restoreStagingDir)
            try? fm.removeItem(at: restoreJournalURL)
            return
        }
        if !rootExists && !rollbackExists
            && (fm.fileExists(atPath: restoreStagingDir.path)
                || fm.fileExists(atPath: restoreJournalURL.path)) {
            // Ronde 18: staging yatim tanpa root/rollback tidak boleh
            // menggantung. Promosikan hanya bila jurnal fase swap dan
            // staging lolos manifest ketat; selain itu bersihkan.
            // RONDE41_04_JOURNAL_FILE_HASH: promosi staging yatim
            // wajib lolos MD5 per file bila jurnal menyimpannya.
            let promotable = ["swapping", "swapped_unverified", "committed"]
                .contains(journal?.phase ?? "")
                && Self.manifestMatches(root: restoreStagingDir,
                                   manifest: journal?.manifest ?? [:],
                                   fileHashes: journal?.fileHashes)
            if promotable {
                // RONDE46_PROMOTION_VERIFIED: move gagal = jurnal
                // dipertahankan; menghapusnya membuat launch berikut
                // menghapus staging (satu-satunya salinan).
                try? fm.moveItem(at: restoreStagingDir, to: root)
                guard fm.fileExists(atPath: root.path),
                      !fm.fileExists(atPath: restoreStagingDir.path) else {
                    holdRecovery("Recovery restore ditahan: promosi staging gagal (RONDE46_PROMOTION_VERIFIED); staging dan jurnal dipertahankan, periksa manual sebelum lanjut")
                    return
                }
                setStatus("Restore terputus dipulihkan dari staging terverifikasi")
            } else {
                try? fm.removeItem(at: restoreStagingDir)
                guard !fm.fileExists(atPath: restoreStagingDir.path) else {
                    holdRecovery("Recovery restore ditahan: staging yatim gagal dibersihkan (RONDE46_PROMOTION_VERIFIED); staging dan jurnal dipertahankan, periksa manual sebelum lanjut")
                    return
                }
                setStatus("Staging restore yatim tidak terverifikasi dibersihkan")
            }
            try? fm.removeItem(at: restoreJournalURL)
            return
        }
        if rootExists && !rollbackExists
            && !fm.fileExists(atPath: restoreStagingDir.path)
            && fm.fileExists(atPath: restoreJournalURL.path) {
            // Jurnal basi (crash sesudah commit, sebelum jurnal dihapus).
            try? fm.removeItem(at: restoreJournalURL)
        }
    }

    /// Mirror: upload/update tiap file asli Documents/bays ke Drive/data bays.Ai
    /// dengan subfolder sama, setelah redaksi/scan keamanan; file Drive yang
    /// sudah tidak ada lokal dihapus hanya bila semua sirkuit aman lolos.
    /// Token/API key di Keychain tidak pernah ikut.
    func backupNow(store: AppStore) async {
        guard !isBusy else { return }
        // RONDE38_BUNDLE_JOURNAL: jangan mirror keadaan campuran
        // selama jurnal restore bundle belum terselesaikan.
        guard !PersistenceStore.bundleJournalPending else {
            setStatus("Backup ditahan: jurnal restore bundle belum terselesaikan (RONDE38_BUNDLE_JOURNAL); buka ulang aplikasi untuk menyelesaikannya")
            return
        }
        isBusy = true; defer { isBusy = false }
        // RONDE49_HELD_BEFORE_RECOVERY: held = jangan jalankan
        // recovery mutatif lagi mid-session di bawah store
        // termuat (dulu recover jalan sebelum guard held tiap
        // percobaan backup/restore, hasilnya pun tetap stuck).
        guard !recoveryHeld else {
            setStatus("Backup ditahan: recovery restore ambigu belum terselesaikan (RONDE46_RECOVERY_HELD_FENCE); periksa manual sebelum lanjut")
            return
        }
        recoverInterruptedRestoreIfNeeded()
        guard !recoveryHeld else {
            setStatus("Backup ditahan: recovery restore ambigu belum terselesaikan (RONDE46_RECOVERY_HELD_FENCE); periksa manual sebelum lanjut")
            return
        }
        // RONDE49_FENCE_TOKEN: fence pemilik asing (masa depan)
        // = keadaan campuran, jangan mirror.
        guard !PersistenceStore.isRestoreFenced else {
            setStatus("Backup ditahan: penyimpanan sedang ditahan fence restore (RONDE49_FENCE_TOKEN); coba lagi sesudah selesai")
            return
        }
        await SQLiteStoreEngine.shared.checkpoint()
        do {
            // Scan lokal dulu: bila limit terlampaui, batal sebelum
            // menyentuh jaringan/Drive sama sekali.
            // RONDE45_BACKUP_RESCAN: snapshot (size,mtime) file
            // verdict .ok saat scan awal; dibandingkan lagi sebelum
            // orphan-delete/manifest. Backup tanpa snapshot bisa
            // mengklaim satu generasi padahal isinya campuran waktu
            // baca, dan orphan-delete bisa menghapus file yang baru
            // dibuat ulang sesudah scan.
            // RONDE50_LOCAL_SCAN_DETACHED: scan+snapshot satu pass
            // detached; isBusy menahan re-entry selama await.
            let scanRoot50 = PersistenceStore.root
            let scanSnap50 = await Task.detached(priority: .utility) {
                let s = Self.localFiles(root: scanRoot50)
                return ScanWithSnapshot50(scan: s,
                                          snapshot: Self.okSnapshot45(s.files))
            }.value
            let files = scanSnap50.scan.files
            let scanHadError = scanSnap50.scan.hadError
            let limitExceeded = scanSnap50.scan.limitExceeded
            let scanSnapshot45 = scanSnap50.snapshot
            if limitExceeded {
                setStatus("Backup dibatalkan [BACKUP_FILE_LIMIT_EXCEEDED]: file lokal melebihi \(CappedEnumeration.backupMaxFiles); periksa folder bays (cache/temp bocor?) lalu coba lagi. Tidak ada yang diunggah/dihapus di Drive.")
                return
            }
            // RONDE108_SCAN_PARSIAL_FAIL_CLOSED: kontrak ronde15 —
            // daftar parsial tidak pernah dipakai. Dulu scan error
            // hanya mematikan orphan-delete; manifest generasi +
            // lastBackupAt tetap naik bila tak ada orphan .ok,
            // mengklaim utuh padahal file tak ter-scan hilang dari
            // manifest. Abort sebelum menyentuh Drive.
            if scanHadError {
                setStatus("Backup dibatalkan [BACKUP_SCAN_PARSIAL]: sebagian file lokal gagal di-scan sehingga daftar tidak bisa dipastikan lengkap; tidak ada yang diunggah/dihapus di Drive dan waktu backup terakhir tidak diperbarui. Coba lagi; bila berulang periksa folder bays.")
                return
            }
            let access = try await validAccessToken()
            let rootID = try await ensureRootFolder(access: access)
            let remote = try await remoteTree(rootID: rootID, access: access)
            var folderIDs: [String: String] = ["": rootID]
            for (path, item) in remote where item.isFolder { folderIDs[path] = item.id }

            func ensureFolderPath(_ dir: String) async throws -> String {
                if let id = folderIDs[dir] { return id }
                let parent = (dir as NSString).deletingLastPathComponent
                let parentID = try await ensureFolderPath(parent == "." ? "" : parent)
                let id = try await createDriveFolder(name: (dir as NSString).lastPathComponent, parentID: parentID, access: access)
                folderIDs[dir] = id
                return id
            }

            var uploaded = 0; var excluded = 0
            var keptPaths = Set<String>()
            // RONDE36_MANIFEST_GENERATION: catat size/md5 byte yang
            // benar-benar ada di Drive sesudah backup ini, hanya untuk
            // path yang restore terima (verdict .ok), agar gerbang
            // 1:1 + verifikasi generasi restore bisa jalan.
            var manifestFiles: [String: [String: Any]] = [:]
            // RONDE40_MANIFEST_PHASE2: kegagalan konsistensi (hapus
            // orphan verdict .ok gagal, manifest basi gagal dihapus,
            // entri retained tak terverifikasi, orphan .ok tertinggal
            // karena cleanup dilewati) = jangan unggah manifest baru
            // + jangan naikkan lastBackupAt + status terang.
            var consistencyFailures: [String] = []
            for file in files {
                // RONDE49_BACKUP_DETACHED: prepare (baca s.d.
                // 64 MiB + parse/redaksi/scan) + MD5 di luar
                // MainActor; tetap sekuensial per file agar
                // urutan upload/keptPaths/manifest identik.
                // Dulu pohon unchanged = satu blok sinkron tanpa
                // yield yang membekukan UI.
                let prepared49 = await Task.detached(
                    priority: .utility, operation: {
                        let p = Self.prepareForUpload(
                            relativePath: file.relative, url: file.url)
                        if case .upload(let d) = p {
                            return PreparedUpload(
                                prepared: p, md5: Self.md5Hex(d))
                        }
                        return PreparedUpload(prepared: p, md5: "")
                    }).value
                switch prepared49.prepared {
                case .excluded(_, let retainRemote):
                    excluded += 1
                    if retainRemote {
                        keptPaths.insert(file.relative)
                        if case .ok = Self.restorePathVerdict(file.relative),
                           let existing = remote[file.relative],
                           !existing.isFolder {
                            // RONDE40_MANIFEST_PHASE2: entri retained
                            // hanya masuk manifest bila md5 non-kosong
                            // dan size terverifikasi (>0, atau 0-byte
                            // terbukti dari md5 data kosong); selain
                            // itu gagal-konsistensi.
                            let emptyMD5 = "d41d8cd98f00b204e9800998ecf8427e"
                            // RONDE56_MANIFEST_SIZE_CAP: retained
                            // > cap unduh restore tidak boleh masuk
                            // manifest (backup sukses palsu).
                            if !existing.md5.isEmpty,
                               existing.sizeBytes <= Int64(CappedNetwork.driveDownloadMaxBytes),
                               existing.sizeBytes > 0
                                || (existing.sizeBytes == 0
                                    && existing.md5.lowercased() == emptyMD5) {
                                manifestFiles[file.relative] = [
                                    "size": existing.sizeBytes,
                                    "md5": existing.md5]
                            } else {
                                consistencyFailures.append(
                                    "entri retained \(file.relative) tanpa size/md5 terverifikasi")
                            }
                        }
                    }
                case .upload(let data):
                    keptPaths.insert(file.relative)
                    // RONDE46_BACKUP_MD5_ONCE + RONDE49_BACKUP_DETACHED:
                    // satu MD5 per file, kini dihitung detached
                    // bersama prepare, bukan di MainActor.
                    let uploadMD5 = prepared49.md5
                    if case .ok = Self.restorePathVerdict(file.relative) {
                        manifestFiles[file.relative] = [
                            "size": data.count,
                            "md5": uploadMD5]
                    }
                    let dir = (file.relative as NSString).deletingLastPathComponent
                    let parentID = try await ensureFolderPath(dir == "." ? "" : dir)
                    if let existing = remote[file.relative], !existing.isFolder,
                       !existing.md5.isEmpty, existing.md5 == uploadMD5 {
                        continue // tidak berubah (md5 atas byte teredaksi)
                    }
                    try await uploadFile(data: data,
                                         name: (file.relative as NSString).lastPathComponent,
                                         parentID: parentID,
                                         existingID: remote[file.relative]?.id,
                                         access: access)
                    uploaded += 1
                }
            }
            // Hapus orphan hanya bila aman: scan bersih, ada file dipertahankan,
            // dan tidak ada upload gagal (kegagalan upload melempar sebelum sini).
            let remoteFileCount = remote.values.filter { !$0.isFolder }.count
            var deletedOrphans = 0
            // RONDE45_BACKUP_RESCAN: data .ok berubah selama backup =
            // generasi campuran; lewati orphan-delete (gerbang di
            // bawah membaca scanHadError) + gagal-konsistensi agar
            // manifest/lastBackupAt tidak naik.
            // RONDE50_LOCAL_SCAN_DETACHED: re-scan+snapshot detached.
            let rescanRoot50 = PersistenceStore.root
            let rescanSnap50 = await Task.detached(priority: .utility) {
                let s = Self.localFiles(root: rescanRoot50)
                return ScanWithSnapshot50(scan: s,
                                          snapshot: Self.okSnapshot45(s.files))
            }.value
            // RONDE108: re-scan error juga menggugurkan klaim
            // generasi (snapshot file yang hilang dari scan bisa
            // kebetulan sama).
            let localChanged45 = rescanSnap50.scan.limitExceeded
                || rescanSnap50.scan.hadError
                || rescanSnap50.snapshot != scanSnapshot45
            if rescanSnap50.scan.hadError && !rescanSnap50.scan.limitExceeded {
                consistencyFailures.append(
                    "re-scan lokal parsial selama backup (RONDE108_SCAN_PARSIAL); orphan tidak dihapus")
            }
            if localChanged45 {
                consistencyFailures.append(
                    "data lokal berubah selama backup (re-scan RONDE45_BACKUP_RESCAN); orphan tidak dihapus")
            }
            // Ronde 29 (C2): root ambigu (rootScanHadError) = 0 orphan-delete.
            if !scanHadError && !rootScanHadError && !localChanged45 && !(keptPaths.isEmpty && remoteFileCount > 0) { // RONDE45_BACKUP_RESCAN
                var live = remote
                // File orphan dulu. Tier-2 remote tanpa lokal dipertahankan;
                // Tier-1 remote hanya dipurge bila terkelola bays.Ai.
                for (path, item) in remote where !item.isFolder && !keptPaths.contains(path)
                    && path != Self.remoteManifestName { // RONDE36_MANIFEST_GENERATION
                    let tier = Self.secretTier(relativePath: path)
                    if tier == .tier2 { continue }
                    if tier == .tier1 && !item.managedByBays { continue }
                    if await deleteDriveItem(id: item.id, access: access) {
                        live.removeValue(forKey: path); deletedOrphans += 1
                    } else if case .ok = Self.restorePathVerdict(path) {
                        // RONDE40_MANIFEST_PHASE2: orphan .ok gagal
                        // dihapus = isi Drive != manifest baru.
                        consistencyFailures.append(
                            "orphan \(path) gagal dihapus dari Drive")
                    }
                }
                // Folder: lindungi semua ancestor path yang dipertahankan,
                // hapus terdalam dulu, dan hanya bila tidak ada anak hidup.
                var protectedFolders = Set<String>()
                for path in keptPaths {
                    let parts = path.split(separator: "/").map(String.init)
                    for i in 1..<max(parts.count, 1) {
                        protectedFolders.insert(parts[..<i].joined(separator: "/"))
                    }
                }
                let orphanFolders = live.filter { $0.value.isFolder && !protectedFolders.contains($0.key) }
                    .sorted {
                        let da = $0.key.split(separator: "/").count
                        let db = $1.key.split(separator: "/").count
                        return da != db ? da > db : $0.key.utf8.count > $1.key.utf8.count
                    }
                for (path, item) in orphanFolders {
                    let hasLiveChild = live.keys.contains { $0.hasPrefix(path + "/") }
                    if hasLiveChild { continue }
                    if await deleteDriveItem(id: item.id, access: access) {
                        live.removeValue(forKey: path); deletedOrphans += 1
                    }
                }
            } else {
                // RONDE40_MANIFEST_PHASE2: cleanup orphan dilewati
                // (scan tidak bersih / kept kosong) tapi orphan
                // verdict .ok masih ada di Drive = manifest baru
                // akan bohong soal isi backup.
                let leftoverOK = remote.filter { path, item in
                    !item.isFolder && !keptPaths.contains(path)
                        && path != Self.remoteManifestName
                        && { if case .ok = Self.restorePathVerdict(path) {
                                 return true } else { return false } }()
                }
                if !leftoverOK.isEmpty {
                    consistencyFailures.append(
                        "\(leftoverOK.count) orphan verdict .ok tidak dibersihkan (scan lokal/remote tidak bersih)")
                }
            }
            // RONDE36_MANIFEST_GENERATION: manifest diunggah paling
            // akhir sebagai commit point. Crash/putus sebelum ini =
            // manifest generasi lama + file campuran, terdeteksi
            // restore sebagai RESTORE_GENERATION_MISMATCH. Manifest
            // kosong: hapus manifest lama agar tidak basi mengklaim.
            // RONDE40_MANIFEST_PHASE2: ada gagal-konsistensi =
            // manifest generasi baru TIDAK diunggah (manifest lama
            // tertinggal -> restore mendeteksi mismatch, fail-closed)
            // dan lastBackupAt tidak naik.
            if consistencyFailures.isEmpty {
                if manifestFiles.isEmpty {
                    if let stale = remote[Self.remoteManifestName], !stale.isFolder {
                        if await deleteDriveItem(id: stale.id, access: access) == false {
                            consistencyFailures.append(
                                "manifest basi gagal dihapus dari Drive")
                        }
                    }
                } else {
                    let manifestObj: [String: Any] = [
                        "generation": UUID().uuidString,
                        "createdAt": Int(Date().timeIntervalSince1970),
                        "files": manifestFiles]
                    let manifestData = try SafeJSON103.data(
                        withJSONObject: manifestObj, options: [.sortedKeys])
                    try await uploadFile(
                        data: manifestData, name: Self.remoteManifestName,
                        parentID: rootID,
                        existingID: remote[Self.remoteManifestName]?.id,
                        access: access)
                }
            }
            if consistencyFailures.isEmpty {
                lastBackupAt = Date()
                UserDefaults.standard.set(lastBackupAt, forKey: "bays_google_last_backup")
                // RONDE45_MANIFEST_CLASS_MARKER: catat kelas manifest
                // backup/restore sukses terakhir agar syarat
                // pengerasan manifest ronde40 (1 backup generasi +
                // 1 restore generasi terbukti device) bisa
                // diverifikasi dari data, bukan ingatan. Pengerasan
                // sendiri TIDAK dilakukan sebelum bukti device.
                UserDefaults.standard.set(
                    manifestFiles.isEmpty ? "absent" : "generation",
                    forKey: "bays_google_last_backup_manifest_class")
                setStatus("Backup mirror \(keptPaths.count) file (\(uploaded) berubah, \(excluded) dikecualikan keamanan, \(deletedOrphans) orphan dihapus) ke Drive/\(Self.folderName)")
            } else {
                let reasons = consistencyFailures.prefix(3)
                    .joined(separator: "; ")
                let more = consistencyFailures.count > 3
                    ? " (+\(consistencyFailures.count - 3) lainnya)" : ""
                setStatus("Backup belum konsisten: \(reasons)\(more). Manifest generasi baru TIDAK diunggah dan waktu backup terakhir tidak diperbarui (\(uploaded) file berubah, \(excluded) dikecualikan keamanan, \(deletedOrphans) orphan dihapus); jalankan Backup lagi sampai bersih sebelum mengandalkan backup ini untuk Restore.")
            }
        } catch {
            setStatus("Backup gagal: \(error.localizedDescription)")
        }
    }

    // MARK: Validasi path restore

    private enum RestorePathVerdict: Sendable { case ok, skipPolicy, abort(String) }

    // RONDE50_LOCAL_SCAN_DETACHED: nonisolated (semua callee sudah
    // nonisolated static, badan murni string) agar okSnapshot45
    // detached bisa memanggilnya; pemanggil MainActor tak berubah.
    private nonisolated static func restorePathVerdict(_ path: String) -> RestorePathVerdict {
        if path.isEmpty || path.hasPrefix("/") || path.hasSuffix("/")
            || path.hasPrefix("~") || path.contains("\\") { return .abort(path) }
        if path.unicodeScalars.contains(where: { $0.value < 0x20 }) { return .abort(path) }
        if path.range(of: #"^[A-Za-z][A-Za-z0-9+.-]*:"#, options: .regularExpression) != nil {
            return .abort(path)
        }
        if let decoded = path.removingPercentEncoding, decoded != path {
            let bad = decoded.contains("/") && decoded.split(separator: "/").count
                    != path.split(separator: "/").count
                || decoded.contains("\\")
                || decoded.split(separator: "/").contains { $0 == "." || $0 == ".." }
            if bad { return .abort(path) }
        }
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        for part in parts {
            if part.isEmpty || part == "." || part == ".." || part.utf8.count > 255 {
                return .abort(path)
            }
        }
        if isHiddenPath(path) || secretTier(relativePath: path) != .none
            || isTransientSQLiteSidecar(path) { return .skipPolicy }
        // RONDE35_B1_REMOTE_DB_REJECT: sqlite/db/plist tidak pernah
        // di-upload backup sendiri; remote tidak boleh menanam DB.
        let ext = (path as NSString).pathExtension.lowercased()
        if ["sqlite", "sqlite3", "db", "plist"].contains(ext) {
            return .skipPolicy
        }
        return .ok
    }


    // MARK: Ronde 27 — snapshot binding + domain lokal/freshness

    /// Hash SHA-256 atas daftar snapshot terurut (path, fileID, md5,
    /// modifiedTime, size) agar daftar beku tidak bisa berubah diam-diam.
    private static func snapshotHash(
        _ entries: [RestoreSnapshotEntry],
        manifestEntry: RestoreSnapshotEntry?,
        manifestClass: RemoteManifestClass,
        legacyOverrideConfirmed: Bool) -> String {
        // RONDE40_MANIFEST_PHASE2: manifestEntry + kelas manifest +
        // override legacy ikut terikat hash snapshot.
        var lines = entries.sorted { $0.path < $1.path }.map { e in
            [e.path, e.item.id, e.item.md5,
             e.item.modified.map { String(Int64($0.timeIntervalSince1970)) } ?? "-",
             String(e.item.sizeBytes)].joined(separator: "\u{1f}")
        }
        if let m = manifestEntry {
            lines.append(["manifest", m.path, m.item.id, m.item.md5,
                          m.item.modified.map {
                              String(Int64($0.timeIntervalSince1970)) } ?? "-",
                          String(m.item.sizeBytes), manifestClass.rawValue,
                          String(legacyOverrideConfirmed)]
                .joined(separator: "\u{1f}"))
        } else {
            lines.append(["manifest-absent", manifestClass.rawValue,
                          String(legacyOverrideConfirmed)]
                .joined(separator: "\u{1f}"))
        }
        return SHA256.hash(data: Data(lines.joined(separator: "\n").utf8))
            .map { String(format: "%02x", $0) }.joined()
    }

    private nonisolated static func restoreDomain(of relativePath: String) -> String { // RONDE51_REPORT_STAT_DETACHED
        if relativePath.hasPrefix("chats/") { return "Chat" }
        if relativePath == "settings.json" { return "Pengaturan" }
        if relativePath == "memories_v3.json" { return "Memori" }
        if relativePath.hasPrefix("Media/") { return "Media" }
        if relativePath == "browser_userscripts.json" { return "Userscript browser" }
        if relativePath.hasPrefix("AgentWorkspace/")
            || relativePath.hasPrefix("Downloads/") { return "File workspace" }
        return "File lokal lain"
    }

    /// Laporan domain lokal tidak kosong + freshness vs snapshot remote.
    /// Konfirmasi wajib bila domain mana pun tidak kosong (bukan hanya
    /// chat); domain lokal lebih baru dari padanan remotenya ditandai
    /// eksplisit per domain dengan jumlah/tanggal.
    /// RONDE51_REPORT_STAT_DETACHED: agregat domain laporan
    /// restore; Sendable agar loop stat (maks 20.001 file) jalan
    /// detached, bukan membekukan MainActor.
    private struct RestoreDomainStat51: Sendable {
        var count = 0; var newest: Date?; var detail = ""
    }
    /// Loop stat verbatim pra-ronde51: filter skip sebelum stat,
    /// size>4 hanya domain JSON, Pengaturan digerbangi non-default,
    /// stat gagal = mtime nil/size 0 tetap bump domain default.
    private nonisolated static func localDomainStats51(
        files: [LocalFileEntry], settingsNonDefault: Bool
    ) -> [String: RestoreDomainStat51] {
        var local: [String: RestoreDomainStat51] = [:]
        func bump(_ name: String, _ mtime: Date?) {
            var d = local[name] ?? RestoreDomainStat51()
            d.count += 1
            if let mtime, mtime > (d.newest ?? .distantPast) { d.newest = mtime }
            local[name] = d
        }
        for file in files {
            let rel = file.relative
            if isHiddenPath(rel) || secretTier(relativePath: rel) != .none
                || isTransientSQLiteSidecar(rel)
                || (rel as NSString).lastPathComponent == ".DS_Store" { continue }
            let vals = try? file.url.resourceValues(
                forKeys: [.contentModificationDateKey, .fileSizeKey])
            let mtime = vals?.contentModificationDate
            let size = vals?.fileSize ?? 0
            let domain = restoreDomain(of: rel)
            switch domain {
            case "Pengaturan":
                if settingsNonDefault { bump(domain, mtime) }
            case "Memori", "Userscript browser", "File lokal lain":
                if size > 4 { bump(domain, mtime) }
            default:
                bump(domain, mtime)
            }
        }
        return local
    }

    private func localRestoreReport(
        store: AppStore, entries: [RestoreSnapshotEntry]
    ) async -> (hasLocalData: Bool, message: String) {
        // RONDE50_LOCAL_SCAN_DETACHED + RONDE51_REPORT_STAT_DETACHED:
        // scan + loop stat detached; baca store + merge + format
        // tetap MainActor (chats ditangkap sesudah await, seperti
        // sebelumnya, agar jendela race tidak bergeser).
        let reportRoot50 = PersistenceStore.root
        let reportScan50 = await Task.detached(priority: .utility) {
            Self.localFiles(root: reportRoot50)
        }.value
        let files = reportScan50.files
        let limitExceeded = reportScan50.limitExceeded
        // Pengaturan hanya dihitung bila non-default.
        var nonDefault: [String] = []
        if store.settings.profiles != ProviderProfile.defaults { nonDefault.append("profiles") }
        if store.settings.connectors != ConnectorProfile.presets { nonDefault.append("connectors") }
        if store.settings.personas != Persona.defaults { nonDefault.append("personas") }
        if store.settings.skills != AgentSkill.defaults { nonDefault.append("skills") }
        if store.settings.theme != ThemeConfig() { nonDefault.append("tema") }
        if nonDefault.isEmpty, store.settings != AppSettings() {
            nonDefault.append("pengaturan lain")
        }
        let settingsNonDefault51 = !nonDefault.isEmpty
        var local = await Task.detached(priority: .utility) {
            Self.localDomainStats51(files: files,
                                    settingsNonDefault: settingsNonDefault51)
        }.value
        if !store.chats.isEmpty {
            var d = local["Chat"] ?? RestoreDomainStat51()
            d.count = max(d.count, store.chats.count)
            if let newest = store.chats.map(\.updatedAt).max(),
               newest > (d.newest ?? .distantPast) { d.newest = newest }
            local["Chat"] = d
        }
        if !nonDefault.isEmpty {
            var d = local["Pengaturan"] ?? RestoreDomainStat51()
            d.count = max(d.count, 1)
            d.detail = nonDefault.joined(separator: ", ")
            local["Pengaturan"] = d
        }
        var remote: [String: RestoreDomainStat51] = [:]
        for e in entries {
            let domain = Self.restoreDomain(of: e.path)
            var d = remote[domain] ?? RestoreDomainStat51()
            d.count += 1
            if let m = e.item.modified, m > (d.newest ?? .distantPast) { d.newest = m }
            remote[domain] = d
        }
        func fmt(_ date: Date?) -> String {
            date?.formatted(date: .abbreviated, time: .shortened) ?? "tanggal tidak diketahui"
        }
        let order = ["Chat", "Pengaturan", "Memori", "File workspace",
                     "Media", "Userscript browser", "File lokal lain"]
        var lines: [String] = []
        for name in order {
            guard let d = local[name], d.count > 0 else { continue }
            var line = "• \(name): \(d.count) item lokal, terbaru \(fmt(d.newest))"
            if !d.detail.isEmpty { line += " (\(d.detail))" }
            if let r = remote[name] {
                line += "; backup Drive \(r.count) file, terbaru \(fmt(r.newest))"
                if let ln = d.newest, let rn = r.newest, ln > rn {
                    line += " — LOKAL LEBIH BARU"
                }
            } else {
                line += "; tidak ada padanan di backup Drive (akan hilang)"
            }
            lines.append(line)
        }
        if limitExceeded {
            lines.append("• File lokal melebihi batas scan; isi lokal tidak bisa dipastikan kosong")
        }
        // RONDE108: scan parsial = isi lokal tak terbukti kosong;
        // wajib masuk laporan agar konfirmasi restore tidak
        // dilewati atas dasar daftar yang bolong.
        if reportScan50.hadError && !limitExceeded {
            lines.append("• Sebagian file lokal gagal di-scan; isi lokal tidak bisa dipastikan lengkap/kosong")
        }
        let hasLocal = !lines.isEmpty
        let message = hasLocal
            ? "Restore akan menimpa data lokal berikut:\n" + lines.joined(separator: "\n")
            : "Data lokal kosong; restore langsung dari snapshot Drive."
        return (hasLocal, message)
    }

    /// Verifikasi metadata file remote masih sama persis dengan snapshot
    /// beku sebelum unduh; berubah = batal fail-closed.
    private func verifySnapshotEntry(path: String, item: DriveItem, access: String) async throws {
        let url = try Self.driveURL(
            path: "/drive/v3/files/\(try Self.validatedDriveID(item.id))",
            query: [.init(name: "fields", value: "id,name,md5Checksum,modifiedTime,size")])
        let meta: [String: Any]
        do {
            meta = try await driveJSON(url, access: access)
        } catch {
            // File hilang/tidak terbaca sejak pratinjau = snapshot berubah.
            throw Self.driveError(29, "RESTORE_SNAPSHOT_CHANGED: file \(path) tidak lagi sama/ada di Drive sejak pratinjau; restore dibatalkan sebelum menimpa data lokal, ulangi Restore untuk pratinjau baru")
        }
        let metaMD5 = meta["md5Checksum"] as? String ?? ""
        let metaSize = Int64(meta["size"] as? String ?? "") ?? -1
        let metaModified = (meta["modifiedTime"] as? String)
            .flatMap { ISO8601DateFormatter().date(from: $0) }
        let modifiedMismatch: Bool = {
            switch (item.modified, metaModified) {
            case (nil, nil): return false
            case let (a?, b?): return abs(a.timeIntervalSince(b)) > 1
            default: return true
            }
        }()
        guard (meta["id"] as? String) == item.id,
              (meta["name"] as? String) == (path as NSString).lastPathComponent,
              metaMD5 == item.md5,
              metaSize == item.sizeBytes,
              !modifiedMismatch else {
            throw Self.driveError(29, "RESTORE_SNAPSHOT_CHANGED: file \(path) berubah di Drive sejak pratinjau; restore dibatalkan sebelum menimpa data lokal, ulangi Restore untuk pratinjau baru")
        }
    }

    /// Ronde 29 (C1): parse manifest kelengkapan remote. Format
    /// diterima: {"files": {"path": ukuran, ...}},
    /// {"files": ["path", ...]}, atau objek path->ukuran di root.
    /// Path wajib lolos verdict restore yang sama; selain itu nil
    /// (fail-closed, bukan menebak).
    /// RONDE36_MANIFEST_GENERATION: manifest generasi memuat
    /// files: {path: {size, md5}}; format lama (array path / map
    /// tanpa size-md5) diterima sebagai entri legacy size=-1.
    private static func parseRemoteManifest(
        _ data: Data) -> ParsedRemoteManifest? {
        // RONDE40_MANIFEST_PHASE2 opsi B: klasifikasikan generation
        // vs legacy. generation wajib: generation String non-kosong
        // + createdAt NSNumber (bukan bool) + tiap entri dict dengan
        // size >= 0 + md5 32-hex. Format array / tanpa-files / entri
        // tak lengkap / format path:ukuran = legacy (ukuran di-parse
        // bila ada). Path verdict + cap + tabrakan lowercased
        // fail-closed untuk kedua kelas (nil, bukan menebak).
        guard let obj = try? CappedJSON.parseObject(with: data) as? [String: Any] else {
            return nil
        }
        func isBool(_ v: Any?) -> Bool {
            if let n = v as? NSNumber {
                return CFGetTypeID(n) == CFBooleanGetTypeID()
            }
            return false
        }
        func numberSize(_ v: Any?) -> Int64? {
            guard let n = v as? NSNumber, !isBool(v) else { return nil }
            let d = n.doubleValue
            // RONDE56_MANIFEST_SIZE_CAP: entri > cap unduh restore
            // bukan generasi sah (juga menutup tepi 2^63 int64Value).
            guard d.isFinite, d >= 0, d == d.rounded(),
                  d <= Double(CappedNetwork.driveDownloadMaxBytes) else { return nil }
            return n.int64Value
        }
        func isMD5Hex(_ s: String) -> Bool {
            s.utf8.count == 32 && s.unicodeScalars.allSatisfy {
                ($0.value >= 48 && $0.value <= 57)
                    || ($0.value >= 97 && $0.value <= 102)
                    || ($0.value >= 65 && $0.value <= 70)
            }
        }
        func legacyEntry(_ value: Any) -> (size: Int64, md5: String) {
            if let entry = value as? [String: Any] {
                return (numberSize(entry["size"]) ?? -1,
                        ((entry["md5"] as? String) ?? "").lowercased())
            }
            if let size = numberSize(value) { return (size, "") }
            if let s = value as? String, let size = Int64(s), size >= 0 {
                return (size, "")
            }
            return (-1, "")
        }
        var out: [String: (size: Int64, md5: String)] = [:]
        var generationShape = false
        if let files = obj["files"] as? [String: Any] {
            var allComplete = !files.isEmpty
            for (path, value) in files {
                if let entry = value as? [String: Any] {
                    let size = numberSize(entry["size"])
                    let md5 = (entry["md5"] as? String) ?? ""
                    if size == nil || !isMD5Hex(md5) { allComplete = false }
                    out[path] = (size ?? -1, md5.lowercased())
                } else {
                    // Format path:ukuran / entri bukan dict = legacy.
                    allComplete = false
                    out[path] = legacyEntry(value)
                }
            }
            let generation = (obj["generation"] as? String) ?? ""
            let createdOK = (obj["createdAt"] as? NSNumber) != nil
                && !isBool(obj["createdAt"])
            generationShape = allComplete
                && !generation.trimmingCharacters(
                    in: .whitespacesAndNewlines).isEmpty
                && createdOK
        } else if let files = obj["files"] as? [Any] {
            for value in files {
                guard let path = value as? String else { return nil }
                out[path] = (-1, "")
            }
        } else if obj["files"] == nil {
            for (path, value) in obj
            where path != "generation" && path != "createdAt" {
                out[path] = legacyEntry(value)
            }
        } else {
            return nil
        }
        guard !out.isEmpty, out.count <= maxRestoreFiles else { return nil }
        var seenNormalized = Set<String>()
        for path in out.keys {
            guard case .ok = restorePathVerdict(path) else { return nil }
            let normalized = path.precomposedStringWithCanonicalMapping
                .lowercased()
            guard seenNormalized.insert(normalized).inserted else {
                return nil
            }
        }
        return ParsedRemoteManifest(
            files: out, kind: generationShape ? .generation : .legacy)
    }

    /// RONDE40_MANIFEST_PHASE2: unduh+parse manifest terikat snapshot
    /// entry; jalur sama untuk pratinjau dan eksekusi.
    private func downloadAndParseRemoteManifest(
        _ entry: RestoreSnapshotEntry, access: String
    ) async throws -> ParsedRemoteManifest {
        try await verifySnapshotEntry(path: entry.path,
                                      item: entry.item, access: access)
        var req = URLRequest(url: try Self.driveURL(
            path: "/drive/v3/files/\(try Self.validatedDriveID(entry.item.id))",
            query: [.init(name: "alt", value: "media")]))
        req.timeoutInterval = 60
        req.setValue("Bearer \(access)", forHTTPHeaderField: "Authorization")
        let (data, resp) = try await CappedNetwork.data(
            for: req, maxBytes: CappedNetwork.driveDownloadMaxBytes,
            maxRedirectHops: 3, hostPolicy: .publicOnly,
            redirectAllowlist60: Self.driveRedirectAllowlist60) // RONDE60_REDIRECT_ALLOWLIST
        guard (resp as? HTTPURLResponse)?.statusCode == 200,
              Int64(data.count) == entry.item.sizeBytes,
              entry.item.md5.isEmpty
                || entry.item.md5 == Self.md5Hex(data),
              let parsed = Self.parseRemoteManifest(data) else {
            throw Self.driveError(31, "RESTORE_STAGING_INCOMPLETE: manifest remote tidak terbaca/tidak cocok snapshot; restore dibatalkan sebelum swap, data lokal utuh")
        }
        return parsed
    }

    /// Ronde 29 (C1): pra-decode staging/settings.json (AppSettings)
    /// dan staging/chats/*.json (Chat) yang tertulis dari remote,
    /// sebelum swap. Return ID chat yang akan termuat (pesan tidak
    /// kosong), atau nil bila ada yang gagal decode (restore wajib
    /// abort sebelum swap). File lokal terpertahankan tidak dinilai.
    private static func preDecodeStagingState(staging: URL,
                                              writtenPaths: Set<String>) -> Set<UUID>? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if writtenPaths.contains("settings.json") {
            let settingsURL = staging.appendingPathComponent("settings.json")
            guard let data = try? CappedFile.data(at: settingsURL,
                                                  maxBytes: CappedFile.stateJSONMaxBytes),
                  (try? CappedJSON.decode(AppSettings.self, from: data, using: decoder,
                                          maxDepth: JSONDepthGuard.persistenceMaxDepth)) != nil
            else { return nil }
        }
        // RONDE36_STAGING_SANITIZE: memories_v3 korup tidak boleh
        // ke-swap lalu jatuh ke fallback kosong diam-diam.
        if writtenPaths.contains("memories_v3.json") {
            let memURL = staging.appendingPathComponent("memories_v3.json")
            guard let data = try? CappedFile.data(
                      at: memURL, maxBytes: CappedFile.stateJSONMaxBytes)
            else { return nil }
            // RONDE59_MEMORY_INGRESS_CAPS: decode ke nilai lalu cap
            // divalidasi sebelum swap (dulu hanya terbukti ter-decode).
            var decoded59 = try? CappedJSON.decode(
                [MemoryItem].self, from: data, using: decoder,
                maxDepth: JSONDepthGuard.persistenceMaxDepth)
            if decoded59 == nil {
                let frac = JSONDecoder()
                frac.dateDecodingStrategy = .custom { dec in
                    let c = try dec.singleValueContainer()
                    let s = try c.decode(String.self)
                    let f = ISO8601DateFormatter()
                    f.formatOptions = [.withInternetDateTime,
                                       .withFractionalSeconds]
                    if let v = f.date(from: s) { return v }
                    let p = ISO8601DateFormatter()
                    p.formatOptions = [.withInternetDateTime]
                    if let v = p.date(from: s) { return v }
                    throw DecodingError.dataCorruptedError(
                        in: c, debugDescription: "tanggal tidak dikenal")
                }
                decoded59 = try? CappedJSON.decode(
                    [MemoryItem].self, from: data, using: frac,
                    maxDepth: JSONDepthGuard.persistenceMaxDepth)
            }
            guard let items59 = decoded59,
                  PersistenceStore.memoryIngressValid59(
                      PersistenceStore.dedupeMemories(items59))
            else { return nil }
        }
        var loadableChatIDs = Set<UUID>()
        for path in writtenPaths where path.hasPrefix("chats/")
            && (path as NSString).pathExtension.lowercased() == "json" {
            let url = staging.appendingPathComponent(path)
            guard let data = try? CappedFile.data(at: url,
                                                  maxBytes: CappedFile.stateJSONMaxBytes),
                  let chat = try? CappedJSON.decode(Chat.self, from: data, using: decoder,
                                                    maxDepth: JSONDepthGuard.persistenceMaxDepth)
            else { return nil }
            if !chat.messages.isEmpty { loadableChatIDs.insert(chat.id) }
        }
        return loadableChatIDs
    }

    /// RONDE36_STAGING_SANITIZE: klasifikasi isi staging mencerminkan
    /// prepareForUpload. Dulu restore longgar: .json.bak/.jsonl lolos
    /// mentah, teks >1MB/ber-NUL melewati scan secret, ekstensi tak
    /// dikenal + biner berkedok diterima apa adanya. Pelanggaran =
    /// abort sebelum swap (konsisten ronde29), bukan skip parsial.
    /// Return (data final siap tulis, field teredaksi dikosongkan).
    private static func validateStagingContent(
        path: String, data: Data, root: URL) throws -> (Data, Int) {
        func abort(_ why: String) -> NSError {
            driveError(31, "RESTORE_STAGING_INCOMPLETE: file remote \(path) \(why); restore dibatalkan sebelum swap, data lokal utuh")
        }
        let ext = (path as NSString).pathExtension.lowercased()
        let nameParts = (path as NSString).lastPathComponent
            .lowercased().split(separator: ".").map(String.init)
        let isJSONDerived = nameParts.dropFirst().contains("json")
        let isJSONLines = ext == "jsonl" || ext == "ndjson"
            || nameParts.dropFirst().contains("jsonl")
            || nameParts.dropFirst().contains("ndjson")
        if ["sqlite", "sqlite3", "db", "plist"].contains(ext) {
            throw abort("bertipe db/plist yang tidak pernah direstore")
        }
        if isJSONLines {
            guard data.count <= jsonByteLimit,
                  let text = String(data: data, encoding: .utf8) else {
                throw abort("jsonl melebihi cap/bukan UTF-8")
            }
            var cleanedLines: [String] = []
            for line in text.split(separator: "\n",
                                   omittingEmptySubsequences: false) {
                if line.trimmingCharacters(in: .whitespaces).isEmpty {
                    cleanedLines.append("")
                    continue
                }
                guard let obj = try? CappedJSON.parseObject(
                          with: Data(line.utf8), options: [.allowFragments],
                          maxDepth: JSONDepthGuard.persistenceMaxDepth),
                      jsonDepth(obj)
                        <= JSONDepthGuard.persistenceMaxDepth, // RONDE40_JSON_DEPTH
                      let cleaned = try? SafeJSON103.data(
                          withJSONObject: redactJSONValue(obj, sensitive: false),
                          options: [.sortedKeys, .withoutEscapingSlashes])
                else { throw abort("jsonl rusak") }
                cleanedLines.append(String(decoding: cleaned, as: UTF8.self))
            }
            return (Data(cleanedLines.joined(separator: "\n").utf8), 0)
        }
        if ext == "json" || isJSONDerived {
            guard let remoteObj = try? CappedJSON.parseObject(
                      with: data, options: [.allowFragments],
                      maxDepth: JSONDepthGuard.persistenceMaxDepth) // RONDE40_JSON_DEPTH
            else {
                throw NSError(domain: "bays.google", code: 15,
                              userInfo: [NSLocalizedDescriptionKey: "Restore dibatalkan: JSON remote rusak (\(path))"])
            }
            let localURL = root.appendingPathComponent(path)
            let localObj = (try? CappedFile.data(
                at: localURL, maxBytes: jsonByteLimit)).flatMap {
                try? CappedJSON.parseObject(
                    with: $0, options: [.allowFragments],
                    maxDepth: JSONDepthGuard.persistenceMaxDepth) // RONDE40_JSON_DEPTH
            }
            guard JSONDepthGuard.validateObject(
                      remoteObj,
                      maxDepth: JSONDepthGuard.persistenceMaxDepth, // RONDE40_JSON_DEPTH
                      maxNodes: 500_000,
                      maxStringBytes: jsonByteLimit) else {
                throw NSError(domain: "bays.google", code: 16,
                              userInfo: [NSLocalizedDescriptionKey: "Restore dibatalkan: JSON remote terlalu dalam (\(path))"])
            }
            let (merged, cleared) = mergeRedactedJSON(
                remote: remoteObj, local: localObj)
            let finalData = try SafeJSON103.data(
                withJSONObject: merged,
                options: [.sortedKeys, .withoutEscapingSlashes])
            return (finalData, cleared)
        }
        let binaryExts: Set<String> = ["png", "jpg", "jpeg", "webp",
            "gif", "heic", "pdf", "mp3", "m4a", "wav", "mp4", "mov"]
        if binaryExts.contains(ext) {
            guard data.count <= CappedFile.backupBinaryMaxBytes else {
                throw abort("biner melebihi cap backup")
            }
            if data.isEmpty { return (data, 0) }
            let head = [UInt8](data.prefix(16))
            func starts(_ bytes: [UInt8]) -> Bool {
                head.count >= bytes.count
                    && Array(head.prefix(bytes.count)) == bytes
            }
            // Header berbahaya berkedok media selalu ditolak.
            if starts(Array("SQLite format 3".utf8))
                || starts(Array("bplist00".utf8))
                || starts([0x50, 0x4B, 0x03, 0x04]) {
                throw abort("biner berkedok (header db/plist/zip)")
            }
            let magicOK: Bool
            switch ext {
            case "png": magicOK = starts([0x89, 0x50, 0x4E, 0x47])
            case "jpg", "jpeg": magicOK = starts([0xFF, 0xD8, 0xFF])
            case "gif": magicOK = starts(Array("GIF8".utf8))
            case "pdf": magicOK = starts(Array("%PDF".utf8))
            case "webp":
                magicOK = starts(Array("RIFF".utf8)) && head.count >= 12
                    && Array(head[8..<12]) == Array("WEBP".utf8)
            case "wav":
                magicOK = starts(Array("RIFF".utf8)) && head.count >= 12
                    && Array(head[8..<12]) == Array("WAVE".utf8)
            case "mp4", "mov", "m4a", "heic":
                magicOK = head.count >= 8
                    && Array(head[4..<8]) == Array("ftyp".utf8)
            case "mp3":
                magicOK = starts(Array("ID3".utf8))
                    || starts([0xFF, 0xFB]) || starts([0xFF, 0xF3])
                    || starts([0xFF, 0xF2])
            default: magicOK = false
            }
            guard magicOK else {
                throw abort("magic byte tidak cocok ekstensi .\(ext)")
            }
            return (data, 0)
        }
        let textExts: Set<String> = ["txt", "md", "markdown", "yaml",
            "yml", "toml", "ini", "cfg", "conf", "xml", "csv", "tsv",
            "log", "sh", "zsh", "bash", "py", "js", "ts", "jsx", "tsx",
            "swift", "html", "css", "sql", "graphql", "bak", "old",
            "orig", "tmp", ""]
        guard textExts.contains(ext) else {
            throw abort("ekstensi tidak terklasifikasi")
        }
        guard data.count <= textByteLimit else {
            throw abort("teks melebihi cap \(textByteLimit / 1024)KB (hapus/perkecil file itu di Drive lalu ulangi)")
        }
        guard !data.contains(0),
              let text = String(data: data, encoding: .utf8) else {
            throw abort("teks bukan UTF-8 bersih")
        }
        if secretRule(in: text) != nil {
            throw abort("terdeteksi mengandung secret dan tidak bisa ditulis")
        }
        return (data, 0)
    }

    /// Restore seluruh struktur Drive/data bays.Ai kembali ke Documents/bays.
    /// Path divalidasi sebelum unduh; staging diverifikasi; swap berjurnal
    /// dengan rollback; file lokal yang dikecualikan keamanan dipertahankan.
    func restoreFromDrive(store: AppStore, force: Bool = false) async {
        // RONDE38_BUNDLE_JOURNAL: swap Drive tidak boleh menimpa
        // replay jurnal bundle yang belum terselesaikan.
        guard !PersistenceStore.bundleJournalPending else {
            setStatus("Restore Drive ditahan: jurnal restore bundle belum terselesaikan (RONDE38_BUNDLE_JOURNAL); buka ulang aplikasi untuk menyelesaikannya")
            return
        }
        // RONDE125_RESTORE_ACTIVITY_GATE: guard di service, bukan
        // hanya tombol UI yang bisa dilewati jalur pemanggil lain
        // atau keadaan berubah sesudah pratinjau. Swap tidak
        // boleh menimpa run/approval yang sedang hidup.
        guard !store.isGenerating,
              !store.hasPendingToolApprovals125,
              store.historyLoaded else {
            setStatus("Restore Drive ditahan: agent sedang berjalan / ada persetujuan tool menunggu / riwayat belum termuat (RONDE125_RESTORE_ACTIVITY_GATE); hentikan dulu lalu coba lagi")
            return
        }
        guard !isBusy else { return }
        isBusy = true; defer { isBusy = false }
        // RONDE49_HELD_BEFORE_RECOVERY: lihat backupNow.
        guard !recoveryHeld else {
            setStatus("Restore ditahan: recovery restore ambigu belum terselesaikan (RONDE46_RECOVERY_HELD_FENCE); periksa manual sebelum lanjut")
            return
        }
        recoverInterruptedRestoreIfNeeded()
        // RONDE46_RECOVERY_HELD_FENCE: restore tidak menimpa jurnal
        // tertahan / root ambigu.
        guard !recoveryHeld else {
            setStatus("Restore ditahan: recovery restore ambigu belum terselesaikan (RONDE46_RECOVERY_HELD_FENCE); periksa manual sebelum lanjut")
            return
        }
        // RONDE49_FENCE_TOKEN: token fence restore ini; defer
        // safety-net throw tak terduga (no-op sesudah release
        // eksplisit/transfer preserve karena token di-nil-kan).
        var restoreFenceToken: PersistenceStore.RestoreFenceToken?
        defer { PersistenceStore.releaseRestoreFence(restoreFenceToken) }
        do {
            let access = try await validAccessToken()
            let accepted: [(path: String, item: DriveItem)]
            var skippedPolicy: Int
            var remoteManifestEntry: RestoreSnapshotEntry?
            // RONDE40_MANIFEST_PHASE2: kelas manifest + override
            // legacy terkonfirmasi dari snapshot/pratinjau.
            var manifestClass: RemoteManifestClass = .absent
            var legacyOverrideConfirmed = false
            if force {
                // Ronde 27: force HANYA berarti user sudah mengonfirmasi
                // snapshot beku ini. Tanpa snapshot sah/belum kedaluwarsa,
                // fail-closed: force tidak melewati konfirmasi konflik
                // maupun snapshot binding, dan tidak listing ulang.
                guard let snapshot = frozenRestoreSnapshot,
                      Date().timeIntervalSince(snapshot.createdAt) <= Self.restoreSnapshotTTL,
                      Self.snapshotHash(
                          snapshot.entries,
                          manifestEntry: snapshot.manifestEntry,
                          manifestClass: snapshot.manifestClass,
                          legacyOverrideConfirmed:
                              snapshot.legacyOverrideConfirmed)
                        == snapshot.hash else {
                    frozenRestoreSnapshot = nil
                    pendingRestore = false
                    showRestoreConfirmation = false
                    pendingManifestClass = .generation
                    throw Self.driveError(29, "RESTORE_SNAPSHOT_CHANGED: pratinjau restore tidak ada/kedaluwarsa (maks 300 detik); tekan Restore dari Drive untuk pratinjau dan konfirmasi baru")
                }
                frozenRestoreSnapshot = nil // snapshot sekali pakai
                accepted = snapshot.entries.map { (path: $0.path, item: $0.item) }
                skippedPolicy = snapshot.skippedPolicy
                remoteManifestEntry = snapshot.manifestEntry
                manifestClass = snapshot.manifestClass
                legacyOverrideConfirmed = snapshot.legacyOverrideConfirmed
            } else {
                let rootID = try await ensureRootFolder(access: access)
                let remote = try await remoteTree(rootID: rootID, access: access)
                let remoteFiles = remote.filter { !$0.value.isFolder }
                guard !remoteFiles.isEmpty else {
                    setStatus("Belum ada backup di Drive/\(Self.folderName)"); return
                }
                // Validasi struktural semua path sebelum byte apa pun diunduh.
                var seenNormalized = Set<String>()
                var validated: [(path: String, item: DriveItem)] = []
                var skipped = 0
                var foundManifest: RestoreSnapshotEntry?
                for (path, item) in remoteFiles.sorted(by: { $0.key < $1.key }) {
                    // Ronde 29 (C1): manifest remote ditangkap terpisah
                    // (hidden -> bukan skipPolicy biasa, bukan data).
                    if path == Self.remoteManifestName {
                        foundManifest = RestoreSnapshotEntry(path: path, item: item)
                        continue
                    }
                    switch Self.restorePathVerdict(path) {
                    case .abort(let bad):
                        throw NSError(domain: "bays.google", code: 11,
                                      userInfo: [NSLocalizedDescriptionKey: "Restore dibatalkan: path remote tidak aman (\(bad.prefix(80)))"])
                    case .skipPolicy:
                        skipped += 1
                    case .ok:
                        let normalized = path.precomposedStringWithCanonicalMapping.lowercased()
                        guard seenNormalized.insert(normalized).inserted else {
                            throw NSError(domain: "bays.google", code: 12,
                                          userInfo: [NSLocalizedDescriptionKey: "Restore dibatalkan: path remote duplikat/tabrak huruf (\(path.prefix(80)))"])
                        }
                        validated.append((path, item))
                    }
                }
                let acceptedPaths = Set(validated.map { $0.path.lowercased() })
                for entry in validated {
                    let parts = entry.path.split(separator: "/").map(String.init)
                    for i in 1..<max(parts.count, 1) {
                        let prefix = parts[..<i].joined(separator: "/").lowercased()
                        if acceptedPaths.contains(prefix) {
                            throw NSError(domain: "bays.google", code: 13,
                                          userInfo: [NSLocalizedDescriptionKey: "Restore dibatalkan: tabrakan file/folder remote (\(entry.path.prefix(80)))"])
                        }
                    }
                }
                guard !validated.isEmpty else {
                    setStatus("Backup Drive hanya berisi file yang dikecualikan keamanan"); return
                }
                guard validated.count <= Self.maxRestoreFiles else {
                    throw Self.driveError(25, "Restore dibatalkan: file remote melebihi \(Self.maxRestoreFiles)")
                }
                // RONDE40_MANIFEST_PHASE2: unduh+parse manifest di
                // fase pratinjau (sebelum konfirmasi) agar kelasnya
                // menentukan konfirmasi + label tombol. Manifest ada
                // tapi tidak terbaca = abort fail-closed di sini,
                // bukan override legacy diam-diam.
                let previewClass: RemoteManifestClass
                if let foundManifest {
                    previewClass = try await downloadAndParseRemoteManifest(
                        foundManifest, access: access).kind
                } else {
                    previewClass = .absent
                }
                let entries = validated.map {
                    RestoreSnapshotEntry(path: $0.path, item: $0.item)
                }
                // Konfirmasi wajib bila data lokal tidak kosong ATAU
                // kelas manifest bukan generation (legacy/absent tidak
                // langsung jalan walau lokal kosong).
                let report = await localRestoreReport(store: store, entries: entries)
                let needsConfirmation = report.hasLocalData
                    || previewClass != .generation
                let legacyOverride = needsConfirmation
                    && previewClass != .generation
                // Bekukan snapshot (path, fileID, md5/modifiedTime,
                // size, manifestEntry, kelas, override) + hash SHA-256
                // + kedaluwarsa 300 detik.
                let snapshot = RestoreSnapshot(
                    entries: entries,
                    hash: Self.snapshotHash(
                        entries, manifestEntry: foundManifest,
                        manifestClass: previewClass,
                        legacyOverrideConfirmed: legacyOverride),
                    createdAt: Date(), skippedPolicy: skipped,
                    manifestEntry: foundManifest,
                    manifestClass: previewClass,
                    legacyOverrideConfirmed: legacyOverride)
                frozenRestoreSnapshot = snapshot
                if needsConfirmation {
                    pendingRestore = true
                    pendingManifestClass = previewClass
                    let classNote: String
                    switch previewClass {
                    case .generation:
                        classNote = "Kelas manifest: generation (manifest generasi lengkap terverifikasi di pratinjau)."
                    case .legacy:
                        classNote = "Kelas manifest: legacy (manifest format lama/tidak lengkap, kelengkapan backup tidak terjamin manifest generasi). Restore hanya bila Anda yakin backup ini utuh; sesudah restore segera Backup lagi agar manifest generasi terbentuk."
                    case .absent:
                        classNote = "Kelas manifest: absent (backup lama tanpa manifest, kelengkapan backup tidak terjamin). Restore hanya bila Anda yakin backup ini utuh; sesudah restore segera Backup lagi agar manifest generasi terbentuk."
                    }
                    let base = report.hasLocalData
                        ? report.message : "Data lokal kosong."
                    restoreConfirmationMessage = base + "\n" + classNote
                        + "\nSnapshot \(String(snapshot.hash.prefix(12)))… berlaku 300 detik; bila Drive berubah, restore batal otomatis."
                    showRestoreConfirmation = true
                    setStatus(report.hasLocalData
                        ? "Restore menunggu konfirmasi: data lokal tidak kosong."
                        : "Restore menunggu konfirmasi: backup lama tanpa manifest generasi.")
                    return
                }
                // Lokal kosong + manifest generation: restore langsung
                // dari snapshot yang sama (tetap terikat binding,
                // tanpa listing ulang).
                frozenRestoreSnapshot = nil
                pendingManifestClass = .generation
                accepted = validated
                skippedPolicy = skipped
                remoteManifestEntry = foundManifest
                manifestClass = previewClass
                legacyOverrideConfirmed = false
            }
            // RONDE40_MANIFEST_PHASE2 gerbang akhir: tanpa manifest
            // hanya lolos bila override legacy/absent terkonfirmasi
            // di snapshot; selain itu wajib backup ulang dulu.
            if remoteManifestEntry == nil && !legacyOverrideConfirmed {
                throw Self.driveError(33, "RESTORE_MANIFEST_REQUIRED: backup Drive tidak punya manifest generasi dan override backup lama belum terkonfirmasi; restore dibatalkan, data lokal utuh. Jalankan Backup dari aplikasi sampai selesai untuk membentuk manifest generasi, atau ulangi Restore dan konfirmasi backup lama secara eksplisit.")
            }
            await SQLiteStoreEngine.shared.checkpoint()
            let fm = FileManager.default
            let root = PersistenceStore.root
            let staging = restoreStagingDir
            // RONDE47_JOURNAL_FAIL_CLOSED: jurnal lama fase
            // swapping/swapped_unverified/committed yang masih ada
            // sesudah recovery = bukti ambiguitas; jangan hapus
            // staging/timpa jurnal, batalkan restore terang.
            if let oldJournal = readJournal(),
               ["swapping", "swapped_unverified", "committed"].contains(oldJournal.phase) {
                throw Self.driveError(34, "RESTORE_JOURNAL_PENDING: jurnal restore fase \(oldJournal.phase) belum terselesaikan (RONDE47_JOURNAL_FAIL_CLOSED); restore dibatalkan, data lokal dan jurnal dipertahankan, buka ulang aplikasi untuk recovery")
            }
            try? fm.removeItem(at: staging)
            try fm.createDirectory(at: staging, withIntermediateDirectories: true)
            try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: staging.path)
            var stagingURL = staging
            var excluded = URLResourceValues(); excluded.isExcludedFromBackup = true
            try? stagingURL.setResourceValues(excluded)
            // RONDE47_JOURNAL_FAIL_CLOSED: jurnal staging wajib
            // tertulis; gagal = batal sebelum unduh/swap apa pun.
            guard writeJournal(phase: "staging", manifest: [:]) else {
                throw Self.driveError(35, "RESTORE_JOURNAL_WRITE_FAILED: jurnal staging gagal ditulis (RONDE47_JOURNAL_FAIL_CLOSED); restore dibatalkan sebelum swap, data lokal utuh")
            }
            var manifest: [String: Int64] = [:]
            // RONDE41_04_JOURNAL_FILE_HASH: MD5 byte persis yang
            // tertulis di staging, sejajar manifest ukuran.
            var manifestHashes: [String: String] = [:]
            var totalStagedBytes: Int64 = 0
            var clearedFields = 0
            // Ronde 29 (C1): kelengkapan dihitung dari file yang
            // benar-benar tertulis + terverifikasi di staging
            // (writtenRegularFiles), bukan dari daftar accepted.
            var writtenRegularFiles = 0
            var writtenRemotePaths = Set<String>()
            let expectedDownloadable = accepted.filter {
                ($0.path as NSString).lastPathComponent != ".DS_Store"
            }.count
            var remoteManifest: [String: (size: Int64, md5: String)]?
            // RONDE36_RESTORE_FENCE: writer lokal di-drop + SQLite
            // ditutup sejak sebelum salinan preserved/unduh sampai
            // reload pasca-swap terverifikasi. Semua jalur keluar di
            // bawah wajib release token fence + reopen.
            restoreFenceToken = PersistenceStore.acquireRestoreFence() // RONDE49_FENCE_TOKEN
            await SQLiteStoreEngine.shared.close()
            do {
                // Manifest remote (bila ada): unduh + parse dulu;
                // himpunan tertulis wajib cocok 1:1 dengannya.
                if let manifestEntry = remoteManifestEntry {
                    let parsed = try await downloadAndParseRemoteManifest(
                        manifestEntry, access: access)
                    // RONDE40_MANIFEST_PHASE2: kelas eksekusi wajib
                    // sama dengan kelas pratinjau yang dikonfirmasi.
                    guard parsed.kind == manifestClass else {
                        throw Self.driveError(29, "RESTORE_SNAPSHOT_CHANGED: kelas manifest berubah sejak pratinjau; restore dibatalkan sebelum swap, data lokal utuh, ulangi Restore untuk pratinjau baru")
                    }
                    remoteManifest = parsed.files
                    // RONDE40_MANIFEST_PHASE2 pra-cek himpunan path
                    // manifest vs accepted (tanpa .DS_Store yang
                    // memang tidak ditulis ke staging) tepat sesudah
                    // parse eksekusi; selisih = abort pra-unduh data.
                    let acceptedPaths = Set(accepted.filter {
                        ($0.path as NSString).lastPathComponent != ".DS_Store"
                    }.map { $0.path })
                    let manifestPaths = Set(parsed.files.keys)
                    if manifestPaths != acceptedPaths {
                        let diff = manifestPaths
                            .symmetricDifference(acceptedPaths).sorted()
                        throw Self.driveError(31, "RESTORE_GENERATION_MISMATCH: himpunan path manifest tidak sama dengan file backup di Drive (selisih \(diff.count), contoh: \(diff.prefix(3).joined(separator: ", "))); restore dibatalkan sebelum unduh/swap, data lokal utuh. Jalankan Backup lagi sampai selesai lalu ulangi Restore.")
                    }
                }
                // RONDE40_MANIFEST_PHASE2 gerbang akhir di dalam fence:
                // remoteManifest nil hanya lolos dengan override
                // legacy/absent terkonfirmasi di snapshot.
                if remoteManifest == nil && !legacyOverrideConfirmed {
                    throw Self.driveError(33, "RESTORE_MANIFEST_REQUIRED: backup Drive tidak punya manifest generasi dan override backup lama belum terkonfirmasi; restore dibatalkan, data lokal utuh. Jalankan Backup dari aplikasi sampai selesai untuk membentuk manifest generasi, atau ulangi Restore dan konfirmasi backup lama secara eksplisit.")
                }
                // Pertahankan file lokal yang tidak pernah ikut backup
                // (hidden/secret/sidecar) agar swap tidak menghapusnya.
                // RONDE50_PRESERVED_DETACHED: scan detached (root
                // ditangkap di MainActor, di dalam fence).
                let preservedRoot50 = PersistenceStore.root
                let preservedScan50 = await Task.detached(priority: .utility) {
                    Self.localFiles(root: preservedRoot50)
                }.value
                let local = preservedScan50.files
                let localLimitExceeded = preservedScan50.limitExceeded
                if localLimitExceeded {
                    throw NSError(domain: "bays.google", code: 16,
                                  userInfo: [NSLocalizedDescriptionKey:
                                      "Restore dibatalkan [BACKUP_FILE_LIMIT_EXCEEDED]: file lokal melebihi \(CappedEnumeration.backupMaxFiles)."])
                }
                // RONDE108_SCAN_PARSIAL_FAIL_CLOSED: scan preserved
                // parsial = file hidden/secret di subfolder error
                // tidak ter-preserve dan swap akan menghapusnya
                // permanen. Abort sebelum staging/swap, data utuh.
                if preservedScan50.hadError {
                    throw Self.driveError(42, "RESTORE_SCAN_PARSIAL: sebagian file lokal gagal di-scan sehingga file yang wajib dipertahankan tidak bisa dipastikan lengkap; restore dibatalkan sebelum swap, data lokal utuh. Coba lagi; bila berulang periksa folder bays.")
                }
                // Ronde 29 (C1): manifest hidden lokal tidak pernah
                // disalin ke staging (bukan data, bisa mengklaim
                // kelengkapan palsu sesudah swap).
                // RONDE35_B1_PRESERVE_EXCLUDED: set terpertahankan =
                // hidden/secret + SEMUA yang prepareForUpload kecualikan
                // (sqlite/db/plist, JSON/biner/teks oversize-malformed-
                // secret) yang tidak diterima dari remote. Sidecar
                // wal/shm basi TIDAK dipertahankan (DB utama utuh +
                // checkpoint sebelum swap).
                let acceptedLower35 = Set(accepted.map { $0.path.lowercased() })
                // RONDE35_B1_PRESERVE_EXCLUDED: set terpertahankan =
                // hidden/secret + semua yang prepareForUpload
                // kecualikan, tidak diterima remote; sidecar wal/shm
                // basi tidak dipertahankan (detail di
                // stagePreservedFiles).
                // RONDE50_PRESERVED_DETACHED: prepare (baca s.d.
                // 64 MiB + parse/redaksi/scan) + copy + hash preserved
                // dulu sinkron MainActor di dalam fence (freeze UI;
                // fence tetap terpasang selama await, writer lokal
                // tetap di-drop). Loop verbatim sekuensial di
                // stagePreservedFiles; merge manifest/hashes/total di
                // MainActor sebelum loop unduh, urutan commit utuh.
                let preservedStaging50 = staging
                let preservedMax50 = Self.maxRestoreTotalBytes
                let preservedResult50 = await Task.detached(priority: .utility) {
                    Self.stagePreservedFiles(local: local,
                                             acceptedLower: acceptedLower35,
                                             staging: preservedStaging50,
                                             maxTotalBytes: preservedMax50)
                }.value
                switch preservedResult50 {
                case .success(let staged50):
                    totalStagedBytes = staged50.totalStagedBytes
                    for (k, v) in staged50.manifest { manifest[k] = v }
                    for (k, v) in staged50.hashes { manifestHashes[k] = v }
                case .failure(let f50):
                    throw NSError(domain: f50.domain, code: f50.code,
                                  userInfo: [NSLocalizedDescriptionKey: f50.message])
                }
                for (path, item) in accepted {
                    let expectedBytes = item.sizeBytes > 0
                        ? min(item.sizeBytes, Int64(CappedNetwork.driveDownloadMaxBytes))
                        : Int64(CappedNetwork.driveDownloadMaxBytes)
                    guard totalStagedBytes + expectedBytes <= Self.maxRestoreTotalBytes else {
                        throw Self.driveError(26, "Restore dibatalkan: total staging melebihi \(Self.maxRestoreTotalBytes / 1024 / 1024)MB")
                    }
                    try DiskGuard.requireFree(neededBytes: expectedBytes)
                    // Ronde 27: metadata remote wajib sama dengan
                    // snapshot beku sebelum byte diunduh.
                    try await verifySnapshotEntry(path: path, item: item, access: access)
                    var req = URLRequest(url: try Self.driveURL(
                        path: "/drive/v3/files/\(try Self.validatedDriveID(item.id))",
                        query: [.init(name: "alt", value: "media")]))
                    req.timeoutInterval = 120
                    req.setValue("Bearer \(access)", forHTTPHeaderField: "Authorization")
                    let (data, resp) = try await CappedNetwork.data(for: req, maxBytes: CappedNetwork.driveDownloadMaxBytes, maxRedirectHops: 3, hostPolicy: .publicOnly, redirectAllowlist60: Self.driveRedirectAllowlist60) // RONDE60_REDIRECT_ALLOWLIST
                    guard (resp as? HTTPURLResponse)?.statusCode == 200 else {
                        throw NSError(domain: "bays.google", code: 10,
                                      userInfo: [NSLocalizedDescriptionKey: "Unduh \(path) gagal"])
                    }
                    // Ronde 27: ukuran + md5 hasil unduh wajib sama
                    // dengan snapshot; mismatch batal sebelum swap.
                    // RONDE45_HASH_DEDUPE: MD5 unduhan dihitung sekali
                    // untuk cek snapshot + manifest (sebelumnya byte
                    // sama di-hash 2x di memori, total s.d. 5x).
                    let downloadMD5 = Self.md5Hex(data)
                    if Int64(data.count) != item.sizeBytes
                        || (!item.md5.isEmpty && item.md5 != downloadMD5) {
                        throw Self.driveError(29, "RESTORE_SNAPSHOT_CHANGED: isi \(path) berubah sejak pratinjau; restore dibatalkan sebelum menimpa data lokal, ulangi Restore untuk pratinjau baru")
                    }
                    // RONDE36_MANIFEST_GENERATION: byte unduhan wajib
                    // cocok manifest generasi (sebelum merge JSON
                    // mengubah byte); campuran dua generasi = abort.
                    // RONDE40_MANIFEST_PHASE2: md5 dicek independen
                    // dari size (size=-1 tidak membatalkan cek md5);
                    // kelas generation wajib size+md5 cocok lengkap.
                    if let entry = remoteManifest?[path],
                       (entry.size >= 0 && Int64(data.count) != entry.size)
                        || (!entry.md5.isEmpty
                            && entry.md5 != downloadMD5) // RONDE45_HASH_DEDUPE
                        || (manifestClass == .generation
                            && (entry.size < 0 || entry.md5.isEmpty)) {
                        throw Self.driveError(31, "RESTORE_GENERATION_MISMATCH: isi \(path) tidak cocok manifest generasi backup (backup mungkin terputus di tengah); restore dibatalkan sebelum swap, data lokal utuh. Jalankan Backup lagi sampai selesai lalu ulangi Restore.")
                    }
                    if (path as NSString).lastPathComponent == ".DS_Store" {
                        skippedPolicy += 1
                        continue
                    }
                    // RONDE36_STAGING_SANITIZE
                    let (finalData, clearedNow) = try Self
                        .validateStagingContent(path: path, data: data,
                                                root: root)
                    clearedFields += clearedNow
                    guard totalStagedBytes + Int64(finalData.count)
                            <= Self.maxRestoreTotalBytes else {
                        throw Self.driveError(26, "Restore dibatalkan: total staging melebihi \(Self.maxRestoreTotalBytes / 1024 / 1024)MB")
                    }
                    try DiskGuard.requireFree(neededBytes: Int64(finalData.count))
                    totalStagedBytes += Int64(finalData.count)
                    let dest = staging.appendingPathComponent(path)
                    let canonicalStaging = staging.standardizedFileURL.path
                    guard dest.standardizedFileURL.path.hasPrefix(canonicalStaging + "/") else {
                        throw NSError(domain: "bays.google", code: 16,
                                      userInfo: [NSLocalizedDescriptionKey: "Restore dibatalkan: path keluar staging (\(path))"])
                    }
                    try fm.createDirectory(at: dest.deletingLastPathComponent(),
                                           withIntermediateDirectories: true)
                    try finalData.write(
                        to: dest,
                        options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
                    // Ronde 29 (C1): hitung hanya sesudah tertulis
                    // dan terverifikasi ulang dari staging (reguler,
                    // bukan symlink, ukuran persis).
                    let writtenVals = try? dest.resourceValues(
                        forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
                    guard writtenVals?.isRegularFile == true,
                          writtenVals?.isSymbolicLink != true,
                          Int64(writtenVals?.fileSize ?? -1) == Int64(finalData.count) else {
                        throw Self.driveError(31, "RESTORE_STAGING_INCOMPLETE: file \(path) tidak terverifikasi tertulis di staging; restore dibatalkan sebelum swap, data lokal utuh")
                    }
                    writtenRegularFiles += 1
                    writtenRemotePaths.insert(path)
                    manifest[path] = Int64(finalData.count)
                    // RONDE41_04_JOURNAL_FILE_HASH: MD5 finalData
                    // (byte sesudah validasi/redaksi staging, yang
                    // persis tertulis), bukan MD5 unduhan mentah.
                    // RONDE45_HASH_DEDUPE: finalData == data (tanpa
                    // redaksi) memakai downloadMD5; gerbang disk
                    // staging + pasca-swap tetap hash ulang penuh.
                    manifestHashes[path] = finalData == data
                        ? downloadMD5 : Self.md5Hex(finalData)
                }
            } catch {
                try? fm.removeItem(at: staging)
                try? fm.removeItem(at: restoreJournalURL)
                // RONDE40_MANIFEST_PHASE2: reopen sebelum release fence.
                await SQLiteStoreEngine.shared.reopen()
                PersistenceStore.releaseRestoreFence(restoreFenceToken); restoreFenceToken = nil // RONDE49_FENCE_TOKEN
                throw error
            }
            // Verifikasi staging utuh sebelum swap menyentuh data lokal.
            // RONDE41_04_JOURNAL_FILE_HASH: termasuk MD5 per file.
            // RONDE47_HASH_DETACHED: verifikasi staging di luar
            // MainActor; fence tetap terpasang selama hashing.
            guard await Task.detached(priority: .utility, operation: {
                Self.manifestMatches(root: staging, manifest: manifest,
                                     fileHashes: manifestHashes)
            }).value else {
                try? fm.removeItem(at: staging)
                try? fm.removeItem(at: restoreJournalURL)
                // RONDE40_MANIFEST_PHASE2: reopen sebelum release fence.
                await SQLiteStoreEngine.shared.reopen()
                PersistenceStore.releaseRestoreFence(restoreFenceToken); restoreFenceToken = nil // RONDE49_FENCE_TOKEN
                throw NSError(domain: "bays.google", code: 17,
                              userInfo: [NSLocalizedDescriptionKey: "Restore dibatalkan: verifikasi staging gagal"])
            }
            // Ronde 29 (C1) gerbang kelengkapan sebelum swap:
            // manifest remote ada -> himpunan tertulis cocok 1:1;
            // backup lama tanpa manifest -> writtenRegularFiles ==
            // expectedDownloadable dan >= 1. Lalu pra-decode state.
            let stagingComplete: Bool
            if let remoteManifest {
                stagingComplete = writtenRemotePaths == Set(remoteManifest.keys)
                    && writtenRegularFiles == remoteManifest.count
            } else {
                stagingComplete = writtenRegularFiles == expectedDownloadable
                    && writtenRegularFiles >= 1
            }
            guard stagingComplete,
                  let expectedLoadedChatIDs = Self.preDecodeStagingState(
                      staging: staging, writtenPaths: writtenRemotePaths) else {
                try? fm.removeItem(at: staging)
                try? fm.removeItem(at: restoreJournalURL)
                // RONDE40_MANIFEST_PHASE2: reopen sebelum release fence.
                await SQLiteStoreEngine.shared.reopen()
                PersistenceStore.releaseRestoreFence(restoreFenceToken); restoreFenceToken = nil // RONDE49_FENCE_TOKEN
                throw Self.driveError(31, "RESTORE_STAGING_INCOMPLETE: staging tidak lengkap/terverifikasi (tertulis \(writtenRegularFiles) dari \(expectedDownloadable) file wajib) atau settings/chat staging gagal pra-decode; restore dibatalkan sebelum swap, data lokal utuh")
            }
            // RONDE35_B1_SQLITE_CLOSE_REOPEN: tutup handle agar tulisan
            // tidak masuk inode rollback yang akan dihapus.
            // RONDE41_04_JOURNAL_FILE_HASH: checkpoint+close kini
            // sebelum jurnal swapping agar hash rollback menangkap
            // byte DB final (WAL sudah ter-checkpoint), bukan byte
            // yang masih akan berubah sesudah capture.
            await SQLiteStoreEngine.shared.checkpoint()
            await SQLiteStoreEngine.shared.close()
            // RONDE41_04_JOURNAL_FILE_HASH: tangkap MD5 root lama
            // (calon rollback) + pastikan hash staging menutup
            // persis manifest; gagal = abort terang sebelum swap,
            // data lokal utuh, bukan swap dengan jurnal parsial.
            let rollbackHashes: [String: String]?
            if fm.fileExists(atPath: root.path) {
                // RONDE47_HASH_DETACHED
                rollbackHashes = await Task.detached(priority: .utility, operation: {
                    Self.captureTreeHashes(root: root)
                }).value
            } else {
                rollbackHashes = [:]
            }
            guard let rollbackHashes,
                  Set(manifestHashes.keys) == Set(manifest.keys) else {
                try? fm.removeItem(at: staging)
                try? fm.removeItem(at: restoreJournalURL)
                await SQLiteStoreEngine.shared.reopen()
                PersistenceStore.releaseRestoreFence(restoreFenceToken); restoreFenceToken = nil // RONDE49_FENCE_TOKEN
                throw Self.driveError(31, "RESTORE_STAGING_INCOMPLETE: hash per file staging/rollback gagal ditangkap lengkap (RONDE41_04_JOURNAL_FILE_HASH); swap dibatalkan, data lokal utuh")
            }
            // RONDE125_RESTORE_ACTIVITY_GATE: unduh staging bisa
            // lama; aktivitas yang mulai sesudah guard awal
            // (voice/headless/run pra-fence yang baru generating)
            // membatalkan swap sebelum jurnal swapping, data
            // lokal utuh, staging+jurnal dibersihkan.
            guard !store.isGenerating,
                  !store.hasPendingToolApprovals125 else {
                try? fm.removeItem(at: staging)
                try? fm.removeItem(at: restoreJournalURL)
                await SQLiteStoreEngine.shared.reopen()
                PersistenceStore.releaseRestoreFence(restoreFenceToken); restoreFenceToken = nil // RONDE49_FENCE_TOKEN
                throw Self.driveError(31, "RESTORE_ABORTED_AGENT_ACTIVE_RONDE125: agent/approval menjadi aktif selama unduh restore; swap dibatalkan sebelum menyentuh data lokal, hentikan agent lalu ulangi Restore")
            }
            // RONDE36_JOURNAL_HASH: swap tanpa jurnal tertulis dilarang.
            guard writeJournal(phase: "swapping", manifest: manifest,
                               fileHashes: manifestHashes,
                               rollbackHashes: rollbackHashes) else {
                try? fm.removeItem(at: staging)
                // RONDE40_MANIFEST_PHASE2: reopen sebelum release fence.
                await SQLiteStoreEngine.shared.reopen()
                PersistenceStore.releaseRestoreFence(restoreFenceToken); restoreFenceToken = nil // RONDE49_FENCE_TOKEN
                throw Self.driveError(31, "RESTORE_STAGING_INCOMPLETE: jurnal restore tidak bisa ditulis; swap dibatalkan, data lokal utuh")
            }
            let rollback = restoreRollbackDir
            try? fm.removeItem(at: rollback)
            // Ronde 29 (C1): rollback hanya dihapus sesudah reload
            // store pasca-swap terverifikasi. Reload gagal ->
            // kembalikan rollback (RESTORE_RELOAD_ROLLED_BACK).
            var restoredSettings: AppSettings?
            // RONDE66_ORPHAN_DEFER: dihapus hanya di ekor sukses
            // commit; jalur rollback di bawah tidak menyentuhnya.
            var orphanTokenAccounts66: [String] = []
            var journalWriteWarning = ""
            // RONDE102_COMMIT_JOURNAL_HOLD: rollback tertinggal +
            // jurnal committed tidak terbukti tertulis = tahan
            // recovery (fence) di ekor sukses, bukan lepas bebas.
            var commitJournalHeld102 = false
            // RONDE41_04_JOURNAL_FILE_HASH: mismatch ganda root+
            // rollback = jurnal dipertahankan untuk recovery
            // manual, catch tidak boleh menghapusnya.
            var preserveJournalForRecovery = false
            do {
                if fm.fileExists(atPath: root.path) {
                    try fm.moveItem(at: root, to: rollback)
                }
                do {
                    try fm.moveItem(at: staging, to: root)
                } catch {
                    if fm.fileExists(atPath: rollback.path) {
                        try? fm.removeItem(at: root)
                        try? fm.moveItem(at: rollback, to: root)
                    }
                    throw error
                }
                if !writeJournal(phase: "swapped_unverified", manifest: manifest,
                                 fileHashes: manifestHashes,
                                 rollbackHashes: rollbackHashes) {
                    // RONDE40_MANIFEST_PHASE2: kegagalan jurnal fase
                    // ini minimal ter-log + masuk status akhir.
                    NSLog("GoogleBackupService: jurnal swapped_unverified gagal ditulis")
                    journalWriteWarning += " Peringatan: jurnal swapped_unverified gagal ditulis."
                }
                // RONDE41_04_JOURNAL_FILE_HASH: commit-check
                // pasca-swap termasuk MD5 per file; mismatch =
                // rollback terang, jangan commit. Rollback sendiri
                // diverifikasi hash-nya dulu sebelum root dihapus;
                // mismatch ganda = tahan ketiganya + jurnal.
                // RONDE47_HASH_DETACHED: commit-check pasca-swap
                // + verifikasi rollback di luar MainActor.
                let rootMatches47 = await Task.detached(priority: .utility, operation: {
                    Self.manifestMatches(root: root, manifest: manifest,
                                         fileHashes: manifestHashes)
                }).value
                guard rootMatches47 else {
                    var rollbackMatches47 = rollbackHashes.isEmpty
                        || !fm.fileExists(atPath: rollback.path)
                    if !rollbackMatches47 {
                        rollbackMatches47 = await Task.detached(priority: .utility, operation: {
                            Self.treeHashesMatch(root: rollback,
                                                 expected: rollbackHashes)
                        }).value
                    }
                    if !rollbackHashes.isEmpty,
                       fm.fileExists(atPath: rollback.path),
                       !rollbackMatches47 {
                        preserveJournalForRecovery = true
                        throw Self.driveError(32, "RESTORE_HASH_MISMATCH: hash root hasil swap dan hash rollback sama-sama tidak cocok jurnal (RONDE41_04_JOURNAL_FILE_HASH); root, rollback, dan jurnal dipertahankan untuk periksa manual, restore tidak di-commit")
                    }
                    try? fm.removeItem(at: root)
                    if fm.fileExists(atPath: rollback.path) {
                        try? fm.moveItem(at: rollback, to: root)
                    }
                    throw NSError(domain: "bays.google", code: 18,
                                  userInfo: [NSLocalizedDescriptionKey: "Restore gagal verifikasi (ukuran/hash per file), data lokal dipulihkan dari rollback"])
                }
                // Reload store dari root hasil swap + verifikasi:
                // state tertulis wajib ter-decode lagi dan semua chat
                // tertulis yang loadable wajib termuat di store.
                let previousConnectors = store.settings.connectors
                let previousSettings = store.settings
                var reloaded = PersistenceStore.loadSettings()
                let reloadedChats = PersistenceStore.loadChats()
                let reloadedMemories = PersistenceStore.loadMemoriesV3()
                guard Self.preDecodeStagingState(staging: root,
                                                 writtenPaths: writtenRemotePaths) != nil,
                      expectedLoadedChatIDs.isSubset(of: Set(reloadedChats.map(\.id))) else {
                    try? fm.removeItem(at: root)
                    if fm.fileExists(atPath: rollback.path) {
                        try? fm.moveItem(at: rollback, to: root)
                    }
                    // Store kembali ke data lokal sebelum restore.
                    store.settings = PersistenceStore.loadSettings()
                    store.chats = PersistenceStore.loadChats()
                    store.memoriesV3 = PersistenceStore.loadMemoriesV3()
                    throw Self.driveError(32, "RESTORE_RELOAD_ROLLED_BACK: reload store sesudah swap gagal terverifikasi; data lokal dipulihkan dari rollback")
                }
                // Ronde 23: restore eksternal = semua konektor nonaktif +
                // host-swap UUID sama tidak mewarisi token Keychain lama.
                let sanitized66 = ConnectorSecurityPolicy
                    .sanitizeStoredConnectors66(
                        reloaded.connectors, isExternalRestore: true,
                        previousLocal: previousConnectors)
                reloaded.connectors = sanitized66.connectors
                orphanTokenAccounts66 = sanitized66.orphanTokenAccounts
                // Ronde 24: tema/avatar/preset restore disanitasi; media yang
                // tidak ada di lokal dikosongkan, wallpaper -> solid.
                reloaded.theme = ThemeSecurityPolicy.sanitizedTheme(
                    reloaded.theme, mode: .local,
                    mediaExists: { PersistenceStore.mediaImageExists(fileName: $0) })
                reloaded.avatarConfig = ThemeSecurityPolicy.sanitizedAvatar(reloaded.avatarConfig)
                reloaded.savedThemes = ThemeSecurityPolicy.sanitizedSavedThemes(
                    reloaded.savedThemes,
                    mediaExists: { PersistenceStore.mediaImageExists(fileName: $0) })
                // Ronde 25: persona/skill/JS tool restore tersanitasi; JS tool
                // + userscript user hasil restore eksternal nonaktif.
                PersonaAndCatalogPolicy.sanitizeSettings(&reloaded, externalRestore: true)
                // Ronde 32: host-swap provider/PC/MCP tidak mewarisi
                // Keychain + izin secret/insecure lokal.
                Self.applyRestoreHostSwapGuard(&reloaded,
                                               previous: previousSettings)
                // RONDE54_RESTORE_SETTINGS_DURABLE: settings tersanitasi
                // wajib durable SEBELUM jurnal committed/rollback
                // dihapus/fence lepas; gagal = rollback terang, bukan
                // commit dengan settings mentah di disk.
                guard PersistenceStore.saveSettingsAsRestoreOwner54(
                        reloaded, token: restoreFenceToken) else {
                    try? fm.removeItem(at: root)
                    if fm.fileExists(atPath: rollback.path) {
                        try? fm.moveItem(at: rollback, to: root)
                    }
                    store.settings = PersistenceStore.loadSettings()
                    store.chats = PersistenceStore.loadChats()
                    store.memoriesV3 = PersistenceStore.loadMemoriesV3()
                    throw Self.driveError(32, "RESTORE_SANITIZED_SETTINGS_NOT_DURABLE: settings tersanitasi gagal ditulis sebelum commit (RONDE54_RESTORE_SETTINGS_DURABLE); data lokal dipulihkan dari rollback")
                }
                store.settings = reloaded
                store.chats = reloadedChats
                store.memoriesV3 = reloadedMemories
                V3SubmitJournal.shared.reloadFromDisk() // RONDE38_RESERVE_FENCE
                // RONDE39_RELOAD_ALL_RESTORE: semua domain lain ikut
                // dimuat ulang sebelum fence dibuka.
                store.reloadAllDomainsAfterRestore()
                restoredSettings = reloaded
                // Reload sukses terverifikasi: baru commit + hapus rollback.
                // RONDE102_COMMIT_JOURNAL_HOLD: hasil tulis jurnal
                // committed menentukan aman/tidaknya rollback yang
                // tertinggal; dicatat, bukan hanya warning.
                var committedJournalOK102 = writeJournal(phase: "committed", manifest: manifest,
                    fileHashes: manifestHashes,
                    rollbackHashes: rollbackHashes)
                if !committedJournalOK102 {
                    // RONDE40_MANIFEST_PHASE2: kegagalan jurnal
                    // committed minimal ter-log + masuk status akhir.
                    NSLog("GoogleBackupService: jurnal committed gagal ditulis")
                    journalWriteWarning += " Peringatan: jurnal committed gagal ditulis."
                }
                // RONDE40_MANIFEST_PHASE2 RONDE40_RESTORE_GENERATION:
                // bump tepat sebelum reopen() sukses commit, sesudah
                // reloadAllDomainsAfterRestore; tidak di jalur abort.
                PersistenceStore.bumpRestoreGeneration()
                await SQLiteStoreEngine.shared.reopen() // RONDE35_B1_SQLITE_CLOSE_REOPEN
                try? fm.removeItem(at: rollback)
                // RONDE45_COMMITTED_ROOT_WINS: hapus rollback/jurnal
                // diverifikasi, bukan try? diam-diam. Rollback yang
                // tertinggal wajib berpasangan jurnal committed agar
                // recovery launch berikut membersihkannya (root
                // menang), bukan me-rollback data baru.
                if fm.fileExists(atPath: rollback.path) {
                    // RONDE102_COMMIT_JOURNAL_HOLD: retry dinilai.
                    // Rollback tertinggal hanya aman berpasangan
                    // jurnal committed terbukti; tanpa itu root
                    // yang bermutasi sah membuat manifestMatches
                    // false di launch berikut dan recovery
                    // menghapus root baru demi rollback lama.
                    if !committedJournalOK102 {
                        committedJournalOK102 = writeJournal(
                            phase: "committed", manifest: manifest,
                            fileHashes: manifestHashes,
                            rollbackHashes: rollbackHashes)
                    }
                    if committedJournalOK102 {
                        journalWriteWarning += " Peringatan: rollback lama belum terhapus; jurnal committed dipertahankan agar dibersihkan saat aplikasi dibuka lagi."
                    } else {
                        commitJournalHeld102 = true
                        journalWriteWarning += " Peringatan serius: rollback lama belum terhapus dan jurnal committed gagal ditulis; recovery ditahan, tutup dan buka ulang aplikasi sebelum mengubah data/backup."
                    }
                } else {
                    try? fm.removeItem(at: restoreJournalURL)
                }
            } catch {
                try? fm.removeItem(at: staging)
                if !fm.fileExists(atPath: root.path) && fm.fileExists(atPath: rollback.path) {
                    try? fm.moveItem(at: rollback, to: root)
                }
                await SQLiteStoreEngine.shared.reopen() // RONDE35_B1_SQLITE_CLOSE_REOPEN
                // RONDE41_04_JOURNAL_FILE_HASH: mismatch ganda
                // mempertahankan jurnal untuk recovery manual.
                // RONDE46_RECOVERY_HELD_FENCE: keadaan itu juga
                // menahan fence + backup/restore berikutnya.
                if preserveJournalForRecovery {
                    // RONDE48_RECOVERY_BANNER: jalur mid-session
                    // mengisi pesan held juga (fence sudah terpasang
                    // sejak restore mulai), agar banner global
                    // muncul dengan detail, bukan status generik.
                    recoveryHeld = true
                    // RONDE49_FENCE_TOKEN: transfer kepemilikan
                    // eksplisit restore -> recoveryHeld; fence
                    // tetap terpasang, defer jadi no-op.
                    if recoveryFenceToken == nil {
                        recoveryFenceToken = restoreFenceToken
                    } else {
                        PersistenceStore.releaseRestoreFence(restoreFenceToken)
                    }
                    restoreFenceToken = nil
                    recoveryHeldDetail = "Recovery restore ditahan: verifikasi pasca-swap gagal dan jurnal dipertahankan untuk recovery manual (RONDE41_04_JOURNAL_FILE_HASH); root, rollback, dan jurnal dipertahankan, periksa manual sebelum lanjut"
                    recoveryHeldMessage = recoveryHeldDetail
                } else {
                    try? fm.removeItem(at: restoreJournalURL)
                    PersistenceStore.releaseRestoreFence(restoreFenceToken); restoreFenceToken = nil // RONDE49_FENCE_TOKEN
                }
                throw error
            }
            // RONDE102_COMMIT_JOURNAL_HOLD: held meneruskan fence
            // ke recoveryHeld sebelum token restore dilepas;
            // root beku menjaga manifestMatches tetap benar
            // sampai recovery launch berikut memutuskan.
            if commitJournalHeld102 {
                // Transfer kepemilikan fence eksplisit seperti
                // jalur preserveJournalForRecovery (ronde49):
                // token restore jadi token recoveryHeld, release
                // di bawah jadi no-op.
                recoveryHeld = true
                recoveryHeldDetail = "Recovery restore ditahan: restore sudah commit tetapi rollback lama belum terhapus dan jurnal committed gagal ditulis (RONDE102_COMMIT_JOURNAL_HOLD); root, rollback, dan jurnal dipertahankan, tutup dan buka ulang aplikasi sebelum mengubah data/backup"
                recoveryHeldMessage = recoveryHeldDetail
                if recoveryFenceToken == nil {
                    recoveryFenceToken = restoreFenceToken
                } else {
                    PersistenceStore.releaseRestoreFence(restoreFenceToken)
                }
                restoreFenceToken = nil
            }
            PersistenceStore.releaseRestoreFence(restoreFenceToken); restoreFenceToken = nil // RONDE49_FENCE_TOKEN
            if let restoredSettings {
                store.browser.reloadUserscriptsAfterRestore()
                // RONDE54_RESTORE_SETTINGS_DURABLE: hasil simpan akhir
                // dicek; gagal ditandai dirty agar flush berikutnya
                // mencoba lagi, bukan sukses palsu.
                store.settingsPersistDirty =
                    !PersistenceStore.saveSettings(restoredSettings)
                // RONDE66_ORPHAN_DEFER: restore Drive sudah commit;
                // token yatim host-swap baru dihapus sekarang.
                // RONDE102_COMMIT_JOURNAL_HOLD: gagal hapus tidak
                // senyap di balik status sukses; token lama yang
                // tertinggal dinyatakan apa adanya.
                var orphanDeleteFailed102 = 0
                for account in orphanTokenAccounts66 {
                    if !KeychainStore.delete(account: account) {
                        orphanDeleteFailed102 += 1
                    }
                }
                if orphanDeleteFailed102 > 0 {
                    journalWriteWarning += " Peringatan: \(orphanDeleteFailed102) token yatim host-swap gagal dihapus dari Keychain; buka kunci perangkat lalu periksa konektor terkait."
                }
                LocalTools.mcpSessions.clearAll()
            }
            lastRestoreAt = Date()
            UserDefaults.standard.set(lastRestoreAt, forKey: "bays_google_last_restore")
            // RONDE45_MANIFEST_CLASS_MARKER (lihat backupNow).
            UserDefaults.standard.set(
                manifestClass.rawValue,
                forKey: "bays_google_last_restore_manifest_class")
            // Ronde 29 (C1): status melaporkan writtenRegularFiles
            // (tertulis+terverifikasi), bukan accepted.
            // RONDE40_MANIFEST_PHASE2: restore legacy/absent sukses
            // wajib disuruh backup ulang segera agar manifest
            // generasi terbentuk.
            let legacySuffix = manifestClass == .generation ? ""
                : " Backup lama tanpa manifest generasi berhasil direstore — segera jalankan Backup Sekarang agar manifest generasi terbentuk untuk restore berikutnya."
            setStatus("Restore mirror \(writtenRegularFiles) file selesai dari Google Drive (\(skippedPolicy) dilewati keamanan, \(clearedFields) field teredaksi dikosongkan)\(legacySuffix)\(journalWriteWarning)")
        } catch {
            setStatus("Restore gagal: \(error.localizedDescription)")
        }
    }

    /// Konfirmasi user atas snapshot beku yang ditampilkan; eksekusi
    /// tetap terikat snapshot itu (force bukan jalan pintas).
    func confirmPendingRestore(store: AppStore) {
        pendingRestore = false
        showRestoreConfirmation = false
        Task { await restoreFromDrive(store: store, force: true) }
    }

    func cancelPendingRestore() {
        pendingRestore = false
        showRestoreConfirmation = false
        frozenRestoreSnapshot = nil
        pendingManifestClass = .generation
        setStatus("Restore dibatalkan; data lokal tidak diubah.")
    }

    // MARK: - Jadwal auto backup

    /// Default tiap hari 07.00 WIB. Custom: tiap X jam, atau tiap X hari + jam mulai.
    func isBackupDue(now: Date = Date()) -> Bool {
        guard autoBackupEnabled, isLoggedIn else { return false }
        guard let last = lastBackupAt else { return true }
        if scheduleMode == "hours" {
            return now.timeIntervalSince(last) >= Double(scheduleEvery) * 3600
        }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Jakarta") ?? .current
        // Jadwal hari ini jam scheduleHour:scheduleMinute WIB; mundur per X hari.
        var comps = cal.dateComponents([.year, .month, .day], from: now)
        comps.hour = scheduleHour; comps.minute = scheduleMinute; comps.second = 0
        guard var slot = cal.date(from: comps) else { return false }
        if slot > now { slot = cal.date(byAdding: .day, value: -scheduleEvery, to: slot) ?? slot }
        return last < slot
    }

    func checkAutoBackup(store: AppStore) async {
        if isBackupDue() { await backupNow(store: store) }
    }

    private func setStatus(_ text: String) {
        statusText = text
        UserDefaults.standard.set(text, forKey: "bays_google_status")
    }

    /// Acak kriptografis fail-closed: kegagalan SecRandomCopyBytes
    /// membatalkan login, tanpa fallback generator non-kriptografis.
    private static func randomURLSafe(_ length: Int) throws -> String {
        var bytes = [UInt8](repeating: 0, count: length)
        guard SecRandomCopyBytes(kSecRandomDefault, length, &bytes) == errSecSuccess else {
            throw NSError(domain: "bays.google", code: 24, userInfo: [
                NSLocalizedDescriptionKey: "OAUTH_RANDOM_FAILED: generator acak gagal, login dibatalkan"])
        }
        return Data(bytes).base64URLEncoded()
    }
}

private extension Data {
    func base64URLEncoded() -> String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

private extension String {
    var urlFormEncoded: String {
        addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-._~"))) ?? self
    }
}
