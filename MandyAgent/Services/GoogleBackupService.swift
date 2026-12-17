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
    var pendingRestore = false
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

    // MARK: - Drive mirror folder Documents/bays (file asli, struktur sama)

    private struct DriveItem {
        var id: String; var name: String; var isFolder: Bool
        var modified: Date?; var md5: String
    }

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

    private func listChildren(folderID: String, access: String) async throws -> [DriveItem] {
        var items: [DriveItem] = []
        var pageToken: String?
        repeat {
            var q = "'\(folderID)' in parents and trashed=false"
            q = q.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? q
            var url = "https://www.googleapis.com/drive/v3/files?q=\(q)&pageSize=1000&fields=nextPageToken,files(id,name,mimeType,modifiedTime,md5Checksum)"
            if let pageToken { url += "&pageToken=\(pageToken)" }
            let list = try await driveJSON(url, access: access)
            for f in (list["files"] as? [[String: Any]] ?? []) {
                guard let id = f["id"] as? String, let name = f["name"] as? String else { continue }
                items.append(DriveItem(
                    id: id, name: name,
                    isFolder: (f["mimeType"] as? String) == "application/vnd.google-apps.folder",
                    modified: (f["modifiedTime"] as? String).flatMap { ISO8601DateFormatter().date(from: $0) },
                    md5: f["md5Checksum"] as? String ?? ""))
            }
            pageToken = list["nextPageToken"] as? String
        } while pageToken != nil
        return items
    }

    /// Peta path relatif -> item Drive untuk seluruh isi folder backup.
    private func remoteTree(rootID: String, access: String) async throws -> [String: DriveItem] {
        var map: [String: DriveItem] = [:]
        func walk(folderID: String, prefix: String) async throws {
            for item in try await listChildren(folderID: folderID, access: access) {
                let path = prefix.isEmpty ? item.name : "\(prefix)/\(item.name)"
                map[path] = item
                if item.isFolder { try await walk(folderID: item.id, prefix: path) }
            }
        }
        try await walk(folderID: rootID, prefix: "")
        return map
    }

    private func createDriveFolder(name: String, parentID: String, access: String) async throws -> String {
        var req = URLRequest(url: URL(string: "https://www.googleapis.com/drive/v3/files")!)
        req.httpMethod = "POST"
        req.setValue("Bearer \(access)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: [
            "name": name, "mimeType": "application/vnd.google-apps.folder", "parents": [parentID],
        ])
        let (data, _) = try await URLSession.shared.data(for: req)
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        guard let id = json["id"] as? String else {
            throw NSError(domain: "bays.google", code: 7, userInfo: [NSLocalizedDescriptionKey: "Gagal membuat folder \(name) di Drive"])
        }
        return id
    }

    private func ensureRootFolder(access: String) async throws -> String {
        let q = "name='\(Self.folderName)' and mimeType='application/vnd.google-apps.folder' and trashed=false"
        let encoded = q.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? q
        let list = try await driveJSON("https://www.googleapis.com/drive/v3/files?q=\(encoded)&fields=files(id,name)", access: access)
        if let files = list["files"] as? [[String: Any]], let id = files.first?["id"] as? String { return id }
        return try await createDriveFolder(name: Self.folderName, parentID: "root", access: access)
    }

    /// Seluruh file asli Documents/bays dengan path relatifnya.
    private func localFiles() -> [(relative: String, url: URL)] {
        let root = PersistenceStore.root
        let fm = FileManager.default
        guard let en = fm.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey]) else { return [] }
        var out: [(String, URL)] = []
        for case let url as URL in en {
            let vals = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard vals?.isRegularFile == true, vals?.isSymbolicLink != true else { continue }
            let rel = String(url.path.dropFirst(root.path.count + 1))
            if rel.hasPrefix(".") || rel.contains("/.") { continue }
            out.append((rel, url))
        }
        return out.sorted { $0.0 < $1.0 }
    }

    private func localMD5(_ url: URL) -> String {
        guard let data = try? Data(contentsOf: url) else { return "" }
        return Insecure.MD5.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func uploadFile(local: URL, name: String, parentID: String, existingID: String?, access: String) async throws {
        let data = try Data(contentsOf: local)
        let boundary = "bays-\(UUID().uuidString)"
        var body = Data()
        let meta: [String: Any] = existingID == nil ? ["name": name, "parents": [parentID]] : ["name": name]
        body.append("--\(boundary)\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n".data(using: .utf8)!)
        body.append(try JSONSerialization.data(withJSONObject: meta))
        body.append("\r\n--\(boundary)\r\nContent-Type: application/octet-stream\r\n\r\n".data(using: .utf8)!)
        body.append(data)
        body.append("\r\n--\(boundary)--".data(using: .utf8)!)
        let urlString = existingID == nil
            ? "https://www.googleapis.com/upload/drive/v3/files?uploadType=multipart"
            : "https://www.googleapis.com/upload/drive/v3/files/\(existingID!)?uploadType=multipart"
        var req = URLRequest(url: URL(string: urlString)!)
        req.httpMethod = existingID == nil ? "POST" : "PATCH"
        req.setValue("Bearer \(access)", forHTTPHeaderField: "Authorization")
        req.setValue("multipart/related; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        let (respData, resp) = try await URLSession.shared.upload(for: req, from: body)
        guard [200, 201].contains((resp as? HTTPURLResponse)?.statusCode ?? 0) else {
            throw NSError(domain: "bays.google", code: 9,
                          userInfo: [NSLocalizedDescriptionKey: "Upload \(name) gagal: \(String(decoding: respData, as: UTF8.self).prefix(160))"])
        }
    }

    private func deleteDriveItem(id: String, access: String) async {
        var req = URLRequest(url: URL(string: "https://www.googleapis.com/drive/v3/files/\(id)")!)
        req.httpMethod = "DELETE"
        req.setValue("Bearer \(access)", forHTTPHeaderField: "Authorization")
        _ = try? await URLSession.shared.data(for: req)
    }

    /// Mirror: upload/update tiap file asli Documents/bays ke Drive/data bays.Ai
    /// dengan subfolder sama; file Drive yang sudah tidak ada lokal dihapus.
    /// Token/API key di Keychain tidak pernah ikut.
    func backupNow(store: AppStore) async {
        guard !isBusy else { return }
        isBusy = true; defer { isBusy = false }
        do {
            let access = try await validAccessToken()
            let rootID = try await ensureRootFolder(access: access)
            var remote = try await remoteTree(rootID: rootID, access: access)
            let files = localFiles()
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

            var uploaded = 0
            for file in files {
                let dir = (file.relative as NSString).deletingLastPathComponent
                let parentID = try await ensureFolderPath(dir == "." ? "" : dir)
                if let existing = remote[file.relative], !existing.isFolder,
                   !existing.md5.isEmpty, existing.md5 == localMD5(file.url) {
                    continue // tidak berubah
                }
                try await uploadFile(local: file.url, name: (file.relative as NSString).lastPathComponent,
                                     parentID: parentID, existingID: remote[file.relative]?.id, access: access)
                uploaded += 1
            }
            // Hapus sisa Drive yang tidak ada lagi lokal (termasuk bays-backup.json lama).
            let localPaths = Set(files.map(\.relative))
            let localDirs = Set(files.map { ($0.relative as NSString).deletingLastPathComponent })
            for (path, item) in remote.sorted(by: { $0.key.count > $1.key.count }) {
                if item.isFolder {
                    if !localDirs.contains(path) { await deleteDriveItem(id: item.id, access: access) }
                } else if !localPaths.contains(path) {
                    await deleteDriveItem(id: item.id, access: access)
                }
            }
            remote = [:]
            lastBackupAt = Date()
            UserDefaults.standard.set(lastBackupAt, forKey: "bays_google_last_backup")
            setStatus("Backup mirror \(files.count) file (\(uploaded) berubah) ke Drive/\(Self.folderName)")
        } catch {
            setStatus("Backup gagal: \(error.localizedDescription)")
        }
    }

    /// Restore seluruh struktur Drive/data bays.Ai kembali ke Documents/bays.
    func restoreFromDrive(store: AppStore, force: Bool = false) async {
        guard !isBusy else { return }
        isBusy = true; defer { isBusy = false }
        do {
            let access = try await validAccessToken()
            let rootID = try await ensureRootFolder(access: access)
            let remote = try await remoteTree(rootID: rootID, access: access)
            let remoteFiles = remote.filter { !$0.value.isFolder }
            guard !remoteFiles.isEmpty else {
                setStatus("Belum ada backup di Drive/\(Self.folderName)"); return
            }
            let remoteNewest = remoteFiles.values.compactMap(\.modified).max() ?? .distantPast
            let localNewest = store.chats.map(\.updatedAt).max() ?? .distantPast
            if !force && localNewest > remoteNewest && !store.chats.isEmpty {
                pendingRestore = true
                showRestoreConfirmation = true
                setStatus("Data lokal lebih baru dari backup Drive. Konfirmasi restore?")
                return
            }
            // Unduh ke folder staging dulu; data lokal hanya diganti bila semua sukses.
            let fm = FileManager.default
            let docs = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
            let staging = docs.appendingPathComponent("bays-restore-staging", isDirectory: true)
            try? fm.removeItem(at: staging)
            try fm.createDirectory(at: staging, withIntermediateDirectories: true)
            for (path, item) in remoteFiles.sorted(by: { $0.key < $1.key }) {
                var req = URLRequest(url: URL(string: "https://www.googleapis.com/drive/v3/files/\(item.id)?alt=media")!)
                req.setValue("Bearer \(access)", forHTTPHeaderField: "Authorization")
                let (data, resp) = try await URLSession.shared.data(for: req)
                guard (resp as? HTTPURLResponse)?.statusCode == 200 else {
                    throw NSError(domain: "bays.google", code: 10,
                                  userInfo: [NSLocalizedDescriptionKey: "Unduh \(path) gagal"])
                }
                let dest = staging.appendingPathComponent(path)
                try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: dest, options: .atomic)
            }
            let root = PersistenceStore.root
            for item in (try? fm.contentsOfDirectory(atPath: root.path)) ?? [] {
                try? fm.removeItem(at: root.appendingPathComponent(item))
            }
            for item in (try? fm.contentsOfDirectory(atPath: staging.path)) ?? [] {
                try fm.moveItem(at: staging.appendingPathComponent(item), to: root.appendingPathComponent(item))
            }
            try? fm.removeItem(at: staging)
            store.settings = PersistenceStore.loadSettings()
            store.chats = PersistenceStore.loadChats()
            store.memoriesV3 = PersistenceStore.loadMemoriesV3()
            lastRestoreAt = Date()
            UserDefaults.standard.set(lastRestoreAt, forKey: "bays_google_last_restore")
            setStatus("Restore mirror \(remoteFiles.count) file selesai dari Google Drive")
        } catch {
            setStatus("Restore gagal: \(error.localizedDescription)")
        }
    }

    func confirmPendingRestore(store: AppStore) {
        pendingRestore = false
        showRestoreConfirmation = false
        Task { await restoreFromDrive(store: store, force: true) }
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
