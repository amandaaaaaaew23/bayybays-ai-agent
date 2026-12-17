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
    var pendingRestoreBundle: FullAppBackupBundle?
    var showRestoreConfirmation = false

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

    var isLoggedIn: Bool { !KeychainStore.load(account: "google-refresh-token").isEmpty }
    /// Custom Client ID opsional (advanced); kosong = pakai bawaan.
    var customClientID: String {
        get { KeychainStore.load(account: "google-client-id") }
        set { KeychainStore.save(newValue.trimmingCharacters(in: .whitespacesAndNewlines), account: "google-client-id") }
    }
    var clientID: String { customClientID.isEmpty ? Self.defaultClientID : customClientID }
    private var redirectScheme: String {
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
        // Client ID bawaan selalu ada; user cukup Login Google.
        isBusy = true; defer { isBusy = false }
        let verifier = Self.randomURLSafe(64)
        let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64URLEncoded()
        var comps = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        comps.queryItems = [
            .init(name: "client_id", value: clientID),
            .init(name: "redirect_uri", value: "\(redirectScheme):/oauth2redirect"),
            .init(name: "response_type", value: "code"),
            .init(name: "scope", value: "openid profile email https://www.googleapis.com/auth/drive.file"),
            .init(name: "code_challenge", value: challenge),
            .init(name: "code_challenge_method", value: "S256"),
            .init(name: "access_type", value: "offline"),
            .init(name: "prompt", value: "consent"),
        ]
        do {
            let callback = try await authenticate(url: comps.url!)
            guard let code = URLComponents(url: callback, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "code" })?.value else {
                throw NSError(domain: "bays.google", code: 1, userInfo: [NSLocalizedDescriptionKey: "Kode login tidak diterima"])
            }
            let token = try await tokenRequest([
                "client_id": clientID, "code": code, "code_verifier": verifier,
                "grant_type": "authorization_code",
                "redirect_uri": "\(redirectScheme):/oauth2redirect",
            ])
            if let refresh = token["refresh_token"] as? String {
                KeychainStore.save(refresh, account: "google-refresh-token")
            }
            if let access = token["access_token"] as? String {
                KeychainStore.save(access, account: "google-access-token")
            }
            try await fetchProfile()
            setStatus("Login sebagai \(profileEmail)")
        } catch {
            setStatus("Login gagal: \(error.localizedDescription)")
        }
    }

    private func authenticate(url: URL) async throws -> URL {
        try await withCheckedThrowingContinuation { cont in
            let session = ASWebAuthenticationSession(url: url, callbackURLScheme: redirectScheme) { callback, error in
                if let callback { cont.resume(returning: callback) }
                else { cont.resume(throwing: error ?? NSError(domain: "bays.google", code: 2)) }
            }
            session.presentationContextProvider = self
            session.prefersEphemeralWebBrowserSession = false
            authSession = session
            session.start()
        }
    }

    func logout() {
        KeychainStore.delete(account: "google-refresh-token")
        KeychainStore.delete(account: "google-access-token")
        profileName = ""; profileEmail = ""; profilePictureURL = ""
        for k in ["bays_google_name", "bays_google_email", "bays_google_picture"] {
            UserDefaults.standard.removeObject(forKey: k)
        }
        setStatus("Sudah logout. Data lokal tetap utuh.")
    }

    private func tokenRequest(_ params: [String: String]) async throws -> [String: Any] {
        var req = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.httpBody = params.map { "\($0.key)=\($0.value.urlFormEncoded)" }.joined(separator: "&").data(using: .utf8)
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard (resp as? HTTPURLResponse)?.statusCode == 200,
              let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw NSError(domain: "bays.google", code: 3,
                          userInfo: [NSLocalizedDescriptionKey: String(decoding: data, as: UTF8.self).prefix(200).description])
        }
        return json
    }

    private func validAccessToken() async throws -> String {
        let refresh = KeychainStore.load(account: "google-refresh-token")
        guard !refresh.isEmpty else { throw NSError(domain: "bays.google", code: 4, userInfo: [NSLocalizedDescriptionKey: "Belum login Google"]) }
        let token = try await tokenRequest([
            "client_id": clientID, "refresh_token": refresh, "grant_type": "refresh_token",
        ])
        guard let access = token["access_token"] as? String else {
            throw NSError(domain: "bays.google", code: 5, userInfo: [NSLocalizedDescriptionKey: "Token Google tidak valid, login ulang"])
        }
        KeychainStore.save(access, account: "google-access-token")
        return access
    }

    private func fetchProfile() async throws {
        let access = try await validAccessToken()
        var req = URLRequest(url: URL(string: "https://openidconnect.googleapis.com/v1/userinfo")!)
        req.setValue("Bearer \(access)", forHTTPHeaderField: "Authorization")
        let (data, _) = try await URLSession.shared.data(for: req)
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        profileName = json["name"] as? String ?? ""
        profileEmail = json["email"] as? String ?? ""
        profilePictureURL = json["picture"] as? String ?? ""
        UserDefaults.standard.set(profileName, forKey: "bays_google_name")
        UserDefaults.standard.set(profileEmail, forKey: "bays_google_email")
        UserDefaults.standard.set(profilePictureURL, forKey: "bays_google_picture")
    }

    // MARK: - Drive

    private func driveJSON(_ urlString: String, access: String) async throws -> [String: Any] {
        var req = URLRequest(url: URL(string: urlString)!)
        req.setValue("Bearer \(access)", forHTTPHeaderField: "Authorization")
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard (resp as? HTTPURLResponse)?.statusCode == 200 else {
            throw NSError(domain: "bays.google", code: 6,
                          userInfo: [NSLocalizedDescriptionKey: "Drive error \((resp as? HTTPURLResponse)?.statusCode ?? 0)"])
        }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }

    private func ensureFolder(access: String) async throws -> String {
        let q = "name='\(Self.folderName)' and mimeType='application/vnd.google-apps.folder' and trashed=false"
        let encoded = q.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? q
        let list = try await driveJSON("https://www.googleapis.com/drive/v3/files?q=\(encoded)&fields=files(id,name)", access: access)
        if let files = list["files"] as? [[String: Any]], let id = files.first?["id"] as? String { return id }
        var req = URLRequest(url: URL(string: "https://www.googleapis.com/drive/v3/files")!)
        req.httpMethod = "POST"
        req.setValue("Bearer \(access)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: [
            "name": Self.folderName, "mimeType": "application/vnd.google-apps.folder",
        ])
        let (data, _) = try await URLSession.shared.data(for: req)
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        guard let id = json["id"] as? String else {
            throw NSError(domain: "bays.google", code: 7, userInfo: [NSLocalizedDescriptionKey: "Gagal membuat folder \(Self.folderName)"])
        }
        return id
    }

    private func findBackupFile(folderID: String, access: String) async throws -> (id: String, modified: Date?)? {
        let q = "name='\(Self.backupFileName)' and '\(folderID)' in parents and trashed=false"
        let encoded = q.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? q
        let list = try await driveJSON("https://www.googleapis.com/drive/v3/files?q=\(encoded)&fields=files(id,name,modifiedTime)", access: access)
        guard let files = list["files"] as? [[String: Any]], let first = files.first,
              let id = first["id"] as? String else { return nil }
        var modified: Date?
        if let s = first["modifiedTime"] as? String {
            modified = ISO8601DateFormatter().date(from: s)
        }
        return (id, modified)
    }

    /// Backup tanpa API key/token: keychainVault kosong, header custom dibersihkan.
    func makeBackupData(store: AppStore) -> Data? {
        var settings = store.settings
        settings.customHeadersJSON = "{}"
        settings.extraBodyJSON = "{}"
        settings.connectors = settings.connectors.map { c in
            var copy = c; copy.headersJSON = "{}"; return copy
        }
        let bundle = FullAppBackupBundle(
            settings: settings, chats: store.chats, memories: store.memoriesV3,
            evalLogs: PersistenceStore.loadEvalLogs(),
            proposals: PersistenceStore.loadProposals(),
            outbox: PersistenceStore.loadOutbox(), keychainVault: nil)
        return PersistenceStore.exportFullBundle(bundle)
    }

    func backupNow(store: AppStore) async {
        guard !isBusy else { return }
        isBusy = true; defer { isBusy = false }
        do {
            guard let data = makeBackupData(store: store) else { throw NSError(domain: "bays.google", code: 8, userInfo: [NSLocalizedDescriptionKey: "Gagal membuat file backup"]) }
            let access = try await validAccessToken()
            let folderID = try await ensureFolder(access: access)
            let existing = try await findBackupFile(folderID: folderID, access: access)
            let boundary = "bays-\(UUID().uuidString)"
            var body = Data()
            let meta: [String: Any] = existing == nil
                ? ["name": Self.backupFileName, "parents": [folderID]]
                : ["name": Self.backupFileName]
            body.append("--\(boundary)\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n".data(using: .utf8)!)
            body.append(try JSONSerialization.data(withJSONObject: meta))
            body.append("\r\n--\(boundary)\r\nContent-Type: application/json\r\n\r\n".data(using: .utf8)!)
            body.append(data)
            body.append("\r\n--\(boundary)--".data(using: .utf8)!)
            let urlString = existing == nil
                ? "https://www.googleapis.com/upload/drive/v3/files?uploadType=multipart"
                : "https://www.googleapis.com/upload/drive/v3/files/\(existing!.id)?uploadType=multipart"
            var req = URLRequest(url: URL(string: urlString)!)
            req.httpMethod = existing == nil ? "POST" : "PATCH"
            req.setValue("Bearer \(access)", forHTTPHeaderField: "Authorization")
            req.setValue("multipart/related; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
            req.httpBody = body
            let (respData, resp) = try await URLSession.shared.data(for: req)
            guard [200, 201].contains((resp as? HTTPURLResponse)?.statusCode ?? 0) else {
                throw NSError(domain: "bays.google", code: 9,
                              userInfo: [NSLocalizedDescriptionKey: "Upload gagal: \(String(decoding: respData, as: UTF8.self).prefix(160))"])
            }
            lastBackupAt = Date()
            UserDefaults.standard.set(lastBackupAt, forKey: "bays_google_last_backup")
            setStatus("Backup tersimpan ke Drive/\(Self.folderName)/\(Self.backupFileName)")
        } catch {
            setStatus("Backup gagal: \(error.localizedDescription)")
        }
    }

    /// Ambil backup Drive. Bila lebih baru dari data lokal -> langsung restore.
    /// Bila data lokal lebih baru -> minta konfirmasi user.
    func restoreFromDrive(store: AppStore, force: Bool = false) async {
        guard !isBusy else { return }
        isBusy = true; defer { isBusy = false }
        do {
            let access = try await validAccessToken()
            let folderID = try await ensureFolder(access: access)
            guard let file = try await findBackupFile(folderID: folderID, access: access) else {
                setStatus("Belum ada backup di Drive/\(Self.folderName)"); return
            }
            var req = URLRequest(url: URL(string: "https://www.googleapis.com/drive/v3/files/\(file.id)?alt=media")!)
            req.setValue("Bearer \(access)", forHTTPHeaderField: "Authorization")
            let (data, _) = try await URLSession.shared.data(for: req)
            guard let bundle = PersistenceStore.importFullBundle(data: data) else {
                setStatus("File backup Drive tidak terbaca"); return
            }
            let localNewest = store.chats.map(\.updatedAt).max() ?? .distantPast
            if !force && localNewest > bundle.exportedAt && !store.chats.isEmpty {
                pendingRestoreBundle = bundle
                showRestoreConfirmation = true
                setStatus("Data lokal lebih baru dari backup Drive. Konfirmasi restore?")
                return
            }
            apply(bundle: bundle, store: store)
        } catch {
            setStatus("Restore gagal: \(error.localizedDescription)")
        }
    }

    func confirmPendingRestore(store: AppStore) {
        guard let bundle = pendingRestoreBundle else { return }
        pendingRestoreBundle = nil
        showRestoreConfirmation = false
        apply(bundle: bundle, store: store)
    }

    private func apply(bundle: FullAppBackupBundle, store: AppStore) {
        store.settings = bundle.settings
        store.chats = bundle.chats
        store.memoriesV3 = bundle.memories
        for chat in bundle.chats { PersistenceStore.saveChat(chat) }
        PersistenceStore.saveSettings(bundle.settings)
        PersistenceStore.saveMemoriesV3(bundle.memories)
        lastRestoreAt = Date()
        UserDefaults.standard.set(lastRestoreAt, forKey: "bays_google_last_restore")
        setStatus("Restore selesai dari Google Drive")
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

    private static func randomURLSafe(_ length: Int) -> String {
        var bytes = [UInt8](repeating: 0, count: length)
        _ = SecRandomCopyBytes(kSecRandomDefault, length, &bytes)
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
