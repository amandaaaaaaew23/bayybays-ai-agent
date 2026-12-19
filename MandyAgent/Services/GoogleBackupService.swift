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
        req.timeoutInterval = 30
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.httpBody = params.map { "\($0.key)=\($0.value.urlFormEncoded)" }.joined(separator: "&").data(using: .utf8)
        let (data, resp) = try await CappedNetwork.data(for: req, maxBytes: CappedNetwork.googleJSONMaxBytes)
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
        req.timeoutInterval = 30
        req.setValue("Bearer \(access)", forHTTPHeaderField: "Authorization")
        let (data, _) = try await CappedNetwork.data(for: req, maxBytes: CappedNetwork.googleJSONMaxBytes)
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        profileName = json["name"] as? String ?? ""
        profileEmail = json["email"] as? String ?? ""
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
    }

    private func driveJSON(_ urlString: String, access: String) async throws -> [String: Any] {
        var req = URLRequest(url: URL(string: urlString)!)
        req.timeoutInterval = 30
        req.setValue("Bearer \(access)", forHTTPHeaderField: "Authorization")
        let (data, resp) = try await CappedNetwork.data(for: req, maxBytes: CappedNetwork.googleJSONMaxBytes)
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
            var url = "https://www.googleapis.com/drive/v3/files?q=\(q)&pageSize=1000&fields=nextPageToken,files(id,name,mimeType,modifiedTime,md5Checksum,parents,appProperties)"
            if let pageToken { url += "&pageToken=\(pageToken)" }
            let list = try await driveJSON(url, access: access)
            for f in (list["files"] as? [[String: Any]] ?? []) {
                guard let id = f["id"] as? String, let name = f["name"] as? String else { continue }
                let props = f["appProperties"] as? [String: Any]
                items.append(DriveItem(
                    id: id, name: name,
                    isFolder: (f["mimeType"] as? String) == "application/vnd.google-apps.folder",
                    modified: (f["modifiedTime"] as? String).flatMap { ISO8601DateFormatter().date(from: $0) },
                    md5: f["md5Checksum"] as? String ?? "",
                    parentID: (f["parents"] as? [String])?.first ?? folderID,
                    managedByBays: (props?["managedBy"] as? String) == "bays.Ai"))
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
        req.timeoutInterval = 30
        req.httpMethod = "POST"
        req.setValue("Bearer \(access)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: [
            "name": name, "mimeType": "application/vnd.google-apps.folder", "parents": [parentID],
            "appProperties": ["managedBy": "bays.Ai"],
        ])
        let (data, _) = try await CappedNetwork.data(for: req, maxBytes: CappedNetwork.googleJSONMaxBytes)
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

    // MARK: Klasifikasi nama file secret (2 tingkat, per komponen path)

    private enum SecretTier { case none, tier1, tier2 }

    private static func tokens(of raw: String) -> [String] {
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

    private static func secretTier(relativePath: String) -> SecretTier {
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

    private static func isHiddenPath(_ relativePath: String) -> Bool {
        relativePath.split(separator: "/").contains { $0.hasPrefix(".") }
    }

    private static func isTransientSQLiteSidecar(_ relativePath: String) -> Bool {
        let base = (relativePath as NSString).lastPathComponent.lowercased()
        return base.hasSuffix(".sqlite-wal") || base.hasSuffix(".sqlite-shm")
            || base.hasSuffix(".db-wal") || base.hasSuffix(".db-shm")
    }

    // MARK: Persiapan isi file sebelum upload (redaksi/scan, tanpa mutasi biner)

    private enum Prepared {
        case upload(Data)
        /// retainRemote: salinan bersih lama di Drive jangan dihapus orphan.
        case excluded(reason: String, retainRemote: Bool)
    }

    private static let redactedSentinel = "__BAYS_REDACTED_V1__"
    private static let redactedNumberSentinel = "__BAYS_REDACTED_V1_NUM__"
    private static let jsonByteLimit = 2_097_152
    private static let textByteLimit = 1_048_576

    private static let secretContentPatterns: [(String, String)] = [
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
    ]

    private static func secretRule(in text: String) -> String? {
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
        return nil
    }

    private static func isSensitiveJSONKey(_ key: String) -> Bool {
        let toks = tokens(of: key)
        let joined = toks.joined()
        let safeJoined: Set<String> = ["maxtokens", "mintokens", "prompttokens",
            "completiontokens", "totaltokens", "cachedtokens", "reasoningtokens",
            "tokencount", "tokenlimit", "tokenbudget", "tokenspersecond",
            "pagetoken", "nextpagetoken", "synctoken", "primarykey", "foreignkey",
            "sortkey", "cachekey", "hotkey", "hotkeys", "keybinding",
            "keybindings", "publickey", "tokenenabled"]
        if safeJoined.contains(joined) || joined.hasPrefix("keyboard") { return false }
        let sensitiveJoined: Set<String> = ["apikey", "apikeys", "secret", "secrets",
            "clientsecret", "privatekey", "password", "passwd", "passphrase"]
        if sensitiveJoined.contains(joined) { return true }
        let sensitiveTokens: Set<String> = ["password", "passwd", "passphrase",
            "mnemonic", "credential", "credentials", "cookie", "authorization",
            "bearer", "keychain"]
        if toks.contains(where: { sensitiveTokens.contains($0) }) { return true }
        let pairs: Set<String> = ["api|key", "api|keys", "private|key", "private|keys",
            "client|secret", "app|secret", "jwt|secret", "webhook|secret",
            "secret|key", "access|token", "refresh|token", "auth|token",
            "bearer|token", "id|token", "session|token", "seed|phrase",
            "recovery|phrase", "signing|key", "master|key", "encryption|key"]
        for i in toks.indices.dropLast() where pairs.contains("\(toks[i])|\(toks[i + 1])") {
            return true
        }
        return false
    }

    private static func jsonDepth(_ value: Any, _ depth: Int = 0) -> Int {
        if depth > 64 { return depth }
        if let dict = value as? [String: Any] {
            return dict.values.map { jsonDepth($0, depth + 1) }.max() ?? depth
        }
        if let arr = value as? [Any] {
            return arr.map { jsonDepth($0, depth + 1) }.max() ?? depth
        }
        return depth
    }

    private static func redactJSONValue(_ value: Any, sensitive: Bool) -> Any {
        if let dict = value as? [String: Any] {
            var out: [String: Any] = [:]
            for (k, v) in dict {
                out[k] = redactJSONValue(v, sensitive: sensitive || isSensitiveJSONKey(k))
            }
            return out
        }
        if let arr = value as? [Any] {
            return arr.map { redactJSONValue($0, sensitive: sensitive) }
        }
        if value is NSNull { return value }
        if let num = value as? NSNumber {
            if CFGetTypeID(num) == CFBooleanGetTypeID() { return value }
            return sensitive ? redactedNumberSentinel : value
        }
        if let str = value as? String {
            if str.isEmpty { return str }
            if sensitive || secretRule(in: str) != nil { return redactedSentinel }
            return str
        }
        return value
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
            var out: [Any] = []; var cleared = 0
            for (i, v) in arr.enumerated() {
                let localItem = (localArr != nil && localArr!.count == arr.count)
                    ? localArr![i] : nil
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

    private func prepareForUpload(relativePath: String, url: URL) -> Prepared {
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
        let binaryExts: Set<String> = ["sqlite", "sqlite3", "db", "png", "jpg",
            "jpeg", "webp", "gif", "heic", "pdf", "mp3", "m4a", "wav", "mp4", "mov"]
        if ext == "json" {
            guard size <= Self.jsonByteLimit else {
                return .excluded(reason: "oversized_json_excluded", retainRemote: true)
            }
            guard let data = try? CappedFile.data(at: url, maxBytes: Self.jsonByteLimit),
                  let obj = try? JSONSerialization.jsonObject(with: data, options: [.allowFragments]),
                  Self.jsonDepth(obj) <= 64,
                  let cleaned = try? JSONSerialization.data(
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
            if ext == "plist" {
                do {
                    return .upload(try CappedFile.data(at: url, maxBytes: CappedFile.backupPlistMaxBytes))
                } catch let e as NSError where e.domain == "bays.file" && e.code == 413 {
                    return .excluded(reason: "oversized_plist_excluded", retainRemote: true)
                } catch {
                    return .excluded(reason: "read_error", retainRemote: true)
                }
            }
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
    private func localFiles() -> (files: [(relative: String, url: URL)],
                                  hadError: Bool, limitExceeded: Bool) {
        let root = PersistenceStore.root
        let fm = FileManager.default
        var hadError = false
        guard let en = fm.enumerator(at: root,
                includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
                options: [],
                errorHandler: { _, _ in hadError = true; return true })
        else { return ([], true, false) }
        var out: [(String, URL)] = []
        var limitExceeded = false
        while let url = en.nextObject() as? URL {
            let overLimit: Bool = autoreleasepool {
                let vals = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                guard vals?.isRegularFile == true, vals?.isSymbolicLink != true else { return false }
                let rel = String(url.path.dropFirst(root.path.count + 1))
                out.append((rel, url))
                return out.count > CappedEnumeration.backupMaxFiles
            }
            if overLimit {
                limitExceeded = true
                hadError = true
                break
            }
        }
        return (out.sorted { $0.0 < $1.0 }, hadError, limitExceeded)
    }

    private static func md5Hex(_ data: Data) -> String {
        Insecure.MD5.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func uploadFile(data: Data, name: String, parentID: String, existingID: String?, access: String) async throws {
        let boundary = "bays-\(UUID().uuidString)"
        var body = Data()
        var meta: [String: Any] = ["name": name,
                                   "appProperties": ["managedBy": "bays.Ai"]]
        if existingID == nil { meta["parents"] = [parentID] }
        body.append("--\(boundary)\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n".data(using: .utf8)!)
        body.append(try JSONSerialization.data(withJSONObject: meta))
        body.append("\r\n--\(boundary)\r\nContent-Type: application/octet-stream\r\n\r\n".data(using: .utf8)!)
        body.append(data)
        body.append("\r\n--\(boundary)--".data(using: .utf8)!)
        let urlString = existingID == nil
            ? "https://www.googleapis.com/upload/drive/v3/files?uploadType=multipart"
            : "https://www.googleapis.com/upload/drive/v3/files/\(existingID!)?uploadType=multipart"
        var req = URLRequest(url: URL(string: urlString)!)
        req.timeoutInterval = 120
        req.httpMethod = existingID == nil ? "POST" : "PATCH"
        req.setValue("Bearer \(access)", forHTTPHeaderField: "Authorization")
        req.setValue("multipart/related; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        req.httpBody = body
        let (respData, resp) = try await CappedNetwork.data(for: req, maxBytes: CappedNetwork.googleSmallMaxBytes)
        guard [200, 201].contains((resp as? HTTPURLResponse)?.statusCode ?? 0) else {
            throw NSError(domain: "bays.google", code: 9,
                          userInfo: [NSLocalizedDescriptionKey: "Upload \(name) gagal: \(String(decoding: respData, as: UTF8.self).prefix(160))"])
        }
    }

    private func deleteDriveItem(id: String, access: String) async -> Bool {
        var req = URLRequest(url: URL(string: "https://www.googleapis.com/drive/v3/files/\(id)")!)
        req.timeoutInterval = 30
        req.httpMethod = "DELETE"
        req.setValue("Bearer \(access)", forHTTPHeaderField: "Authorization")
        guard let (_, resp) = try? await CappedNetwork.truncatedData(for: req, maxBytes: CappedNetwork.googleSmallMaxBytes) else { return false }
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        return code == 200 || code == 204 || code == 404
    }

    // MARK: Jurnal swap restore (rollback-safe, deterministik)

    private struct RestoreJournal: Codable {
        var phase: String
        var manifest: [String: Int64]
    }

    private var documentsDir: URL {
        PersistenceStore.root.deletingLastPathComponent()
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

    private func writeJournal(phase: String, manifest: [String: Int64]) {
        let journal = RestoreJournal(phase: phase, manifest: manifest)
        guard let data = try? JSONEncoder().encode(journal) else { return }
        try? data.write(to: restoreJournalURL, options: .atomic)
        if let handle = try? FileHandle(forWritingTo: restoreJournalURL) {
            try? handle.synchronize(); try? handle.close()
        }
    }

    private func readJournal() -> RestoreJournal? {
        guard let data = try? CappedFile.data(at: restoreJournalURL, maxBytes: CappedFile.smallJSONMaxBytes) else { return nil }
        return try? JSONDecoder().decode(RestoreJournal.self, from: data)
    }

    private func manifestMatches(root: URL, manifest: [String: Int64]) -> Bool {
        for (path, size) in manifest {
            let url = root.appendingPathComponent(path)
            let vals = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard vals?.isRegularFile == true, vals?.isSymbolicLink != true,
                  Int64(vals?.fileSize ?? -1) == size else { return false }
        }
        return true
    }

    /// Pulihkan swap restore yang terputus (kill/crash) sebelum backup/restore.
    private func recoverInterruptedRestoreIfNeeded() {
        let fm = FileManager.default
        let root = PersistenceStore.root
        let rootExists = fm.fileExists(atPath: root.path)
        let rollbackExists = fm.fileExists(atPath: restoreRollbackDir.path)
        let journal = readJournal()
        if !rootExists && rollbackExists {
            try? fm.moveItem(at: restoreRollbackDir, to: root)
            try? fm.removeItem(at: restoreStagingDir)
            try? fm.removeItem(at: restoreJournalURL)
            setStatus("Restore terputus dipulihkan dari rollback")
            return
        }
        if rootExists && rollbackExists {
            let committed = journal?.phase == "committed"
                || (journal?.phase == "swapped_unverified"
                    && manifestMatches(root: root, manifest: journal?.manifest ?? [:]))
            if committed {
                try? fm.removeItem(at: restoreRollbackDir)
            } else {
                try? fm.removeItem(at: root)
                try? fm.moveItem(at: restoreRollbackDir, to: root)
            }
            try? fm.removeItem(at: restoreStagingDir)
            try? fm.removeItem(at: restoreJournalURL)
            return
        }
        if rootExists && !rollbackExists && fm.fileExists(atPath: restoreStagingDir.path) {
            try? fm.removeItem(at: restoreStagingDir)
            try? fm.removeItem(at: restoreJournalURL)
        }
    }

    /// Mirror: upload/update tiap file asli Documents/bays ke Drive/data bays.Ai
    /// dengan subfolder sama, setelah redaksi/scan keamanan; file Drive yang
    /// sudah tidak ada lokal dihapus hanya bila semua sirkuit aman lolos.
    /// Token/API key di Keychain tidak pernah ikut.
    func backupNow(store: AppStore) async {
        guard !isBusy else { return }
        isBusy = true; defer { isBusy = false }
        recoverInterruptedRestoreIfNeeded()
        await SQLiteStoreEngine.shared.checkpoint()
        do {
            // Scan lokal dulu: bila limit terlampaui, batal sebelum
            // menyentuh jaringan/Drive sama sekali.
            let (files, scanHadError, limitExceeded) = localFiles()
            if limitExceeded {
                setStatus("Backup dibatalkan [BACKUP_FILE_LIMIT_EXCEEDED]: file lokal melebihi \(CappedEnumeration.backupMaxFiles); periksa folder bays (cache/temp bocor?) lalu coba lagi. Tidak ada yang diunggah/dihapus di Drive.")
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
            for file in files {
                switch prepareForUpload(relativePath: file.relative, url: file.url) {
                case .excluded(_, let retainRemote):
                    excluded += 1
                    if retainRemote { keptPaths.insert(file.relative) }
                case .upload(let data):
                    keptPaths.insert(file.relative)
                    let dir = (file.relative as NSString).deletingLastPathComponent
                    let parentID = try await ensureFolderPath(dir == "." ? "" : dir)
                    if let existing = remote[file.relative], !existing.isFolder,
                       !existing.md5.isEmpty, existing.md5 == Self.md5Hex(data) {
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
            if !scanHadError && !(keptPaths.isEmpty && remoteFileCount > 0) {
                var live = remote
                // File orphan dulu. Tier-2 remote tanpa lokal dipertahankan;
                // Tier-1 remote hanya dipurge bila terkelola bays.Ai.
                for (path, item) in remote where !item.isFolder && !keptPaths.contains(path) {
                    let tier = Self.secretTier(relativePath: path)
                    if tier == .tier2 { continue }
                    if tier == .tier1 && !item.managedByBays { continue }
                    if await deleteDriveItem(id: item.id, access: access) {
                        live.removeValue(forKey: path); deletedOrphans += 1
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
            }
            lastBackupAt = Date()
            UserDefaults.standard.set(lastBackupAt, forKey: "bays_google_last_backup")
            setStatus("Backup mirror \(keptPaths.count) file (\(uploaded) berubah, \(excluded) dikecualikan keamanan, \(deletedOrphans) orphan dihapus) ke Drive/\(Self.folderName)")
        } catch {
            setStatus("Backup gagal: \(error.localizedDescription)")
        }
    }

    // MARK: Validasi path restore

    private enum RestorePathVerdict { case ok, skipPolicy, abort(String) }

    private static func restorePathVerdict(_ path: String) -> RestorePathVerdict {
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
        return .ok
    }

    /// Restore seluruh struktur Drive/data bays.Ai kembali ke Documents/bays.
    /// Path divalidasi sebelum unduh; staging diverifikasi; swap berjurnal
    /// dengan rollback; file lokal yang dikecualikan keamanan dipertahankan.
    func restoreFromDrive(store: AppStore, force: Bool = false) async {
        guard !isBusy else { return }
        isBusy = true; defer { isBusy = false }
        recoverInterruptedRestoreIfNeeded()
        do {
            let access = try await validAccessToken()
            let rootID = try await ensureRootFolder(access: access)
            let remote = try await remoteTree(rootID: rootID, access: access)
            let remoteFiles = remote.filter { !$0.value.isFolder }
            guard !remoteFiles.isEmpty else {
                setStatus("Belum ada backup di Drive/\(Self.folderName)"); return
            }
            // Validasi struktural semua path sebelum byte apa pun diunduh.
            var seenNormalized = Set<String>()
            var accepted: [(path: String, item: DriveItem)] = []
            var skippedPolicy = 0
            for (path, item) in remoteFiles.sorted(by: { $0.key < $1.key }) {
                switch Self.restorePathVerdict(path) {
                case .abort(let bad):
                    throw NSError(domain: "bays.google", code: 11,
                                  userInfo: [NSLocalizedDescriptionKey: "Restore dibatalkan: path remote tidak aman (\(bad.prefix(80)))"])
                case .skipPolicy:
                    skippedPolicy += 1
                case .ok:
                    let normalized = path.precomposedStringWithCanonicalMapping.lowercased()
                    guard seenNormalized.insert(normalized).inserted else {
                        throw NSError(domain: "bays.google", code: 12,
                                      userInfo: [NSLocalizedDescriptionKey: "Restore dibatalkan: path remote duplikat/tabrak huruf (\(path.prefix(80)))"])
                    }
                    accepted.append((path, item))
                }
            }
            let acceptedPaths = Set(accepted.map { $0.path.lowercased() })
            for entry in accepted {
                let parts = entry.path.split(separator: "/").map(String.init)
                for i in 1..<max(parts.count, 1) {
                    let prefix = parts[..<i].joined(separator: "/").lowercased()
                    if acceptedPaths.contains(prefix) {
                        throw NSError(domain: "bays.google", code: 13,
                                      userInfo: [NSLocalizedDescriptionKey: "Restore dibatalkan: tabrakan file/folder remote (\(entry.path.prefix(80)))"])
                    }
                }
            }
            guard !accepted.isEmpty else {
                setStatus("Backup Drive hanya berisi file yang dikecualikan keamanan"); return
            }
            let remoteNewest = accepted.compactMap { $0.item.modified }.max() ?? .distantPast
            let localNewest = store.chats.map(\.updatedAt).max() ?? .distantPast
            if !force && localNewest > remoteNewest && !store.chats.isEmpty {
                pendingRestore = true
                showRestoreConfirmation = true
                setStatus("Data lokal lebih baru dari backup Drive. Konfirmasi restore?")
                return
            }
            await SQLiteStoreEngine.shared.checkpoint()
            let fm = FileManager.default
            let root = PersistenceStore.root
            let staging = restoreStagingDir
            try? fm.removeItem(at: staging)
            try fm.createDirectory(at: staging, withIntermediateDirectories: true)
            try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: staging.path)
            var stagingURL = staging
            var excluded = URLResourceValues(); excluded.isExcludedFromBackup = true
            try? stagingURL.setResourceValues(excluded)
            writeJournal(phase: "staging", manifest: [:])
            var manifest: [String: Int64] = [:]
            var clearedFields = 0
            do {
                // Pertahankan file lokal yang tidak pernah ikut backup
                // (hidden/secret/sidecar) agar swap tidak menghapusnya.
                let (local, _, localLimitExceeded) = localFiles()
                if localLimitExceeded {
                    throw NSError(domain: "bays.google", code: 16,
                                  userInfo: [NSLocalizedDescriptionKey:
                                      "Restore dibatalkan [BACKUP_FILE_LIMIT_EXCEEDED]: file lokal melebihi \(CappedEnumeration.backupMaxFiles)."])
                }
                for file in local where Self.isHiddenPath(file.relative)
                    || Self.secretTier(relativePath: file.relative) != .none
                    || Self.isTransientSQLiteSidecar(file.relative) {
                    let dest = staging.appendingPathComponent(file.relative)
                    try fm.createDirectory(at: dest.deletingLastPathComponent(),
                                           withIntermediateDirectories: true)
                    try fm.copyItem(at: file.url, to: dest)
                    let size = (try? dest.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                    manifest[file.relative] = Int64(size)
                }
                for (path, item) in accepted {
                    var req = URLRequest(url: URL(string: "https://www.googleapis.com/drive/v3/files/\(item.id)?alt=media")!)
                    req.timeoutInterval = 120
                    req.setValue("Bearer \(access)", forHTTPHeaderField: "Authorization")
                    let (data, resp) = try await CappedNetwork.data(for: req, maxBytes: CappedNetwork.driveDownloadMaxBytes)
                    guard (resp as? HTTPURLResponse)?.statusCode == 200 else {
                        throw NSError(domain: "bays.google", code: 10,
                                      userInfo: [NSLocalizedDescriptionKey: "Unduh \(path) gagal"])
                    }
                    if !item.md5.isEmpty && item.md5 != Self.md5Hex(data) {
                        throw NSError(domain: "bays.google", code: 14,
                                      userInfo: [NSLocalizedDescriptionKey: "Restore dibatalkan: md5 \(path) tidak cocok"])
                    }
                    var finalData = data
                    if (path as NSString).pathExtension.lowercased() == "json" {
                        guard let remoteObj = try? JSONSerialization.jsonObject(
                                with: data, options: [.allowFragments]) else {
                            throw NSError(domain: "bays.google", code: 15,
                                          userInfo: [NSLocalizedDescriptionKey: "Restore dibatalkan: JSON remote rusak (\(path))"])
                        }
                        let localURL = root.appendingPathComponent(path)
                        let localObj = (try? CappedFile.data(at: localURL, maxBytes: Self.jsonByteLimit)).flatMap {
                            try? JSONSerialization.jsonObject(with: $0, options: [.allowFragments])
                        }
                        // Ronde 16: mergeRedactedJSON rekursif; pohon remote
                        // wajib lolos guard iteratif depth<=128 dulu.
                        guard JSONDepthGuard.validateObject(
                                remoteObj,
                                maxDepth: JSONDepthGuard.internalRecursiveMaxDepth,
                                maxNodes: 500_000,
                                maxStringBytes: Self.jsonByteLimit) else {
                            throw NSError(domain: "bays.google", code: 16,
                                          userInfo: [NSLocalizedDescriptionKey: "Restore dibatalkan: JSON remote terlalu dalam (\(path))"])
                        }
                        let (merged, cleared) = Self.mergeRedactedJSON(remote: remoteObj, local: localObj)
                        clearedFields += cleared
                        finalData = try JSONSerialization.data(
                            withJSONObject: merged,
                            options: [.sortedKeys, .withoutEscapingSlashes])
                    } else if !["sqlite", "sqlite3", "db", "png", "jpg",
                                  "jpeg", "webp", "gif", "heic", "pdf",
                                  "mp3", "m4a", "wav", "mp4", "mov"]
                                  .contains((path as NSString).pathExtension.lowercased()),
                              !data.prefix(8192).contains(0),
                              let text = String(data: data, encoding: .utf8),
                              data.count <= Self.textByteLimit,
                              Self.secretRule(in: text) != nil {
                        skippedPolicy += 1
                        continue
                    }
                    let dest = staging.appendingPathComponent(path)
                    let canonicalStaging = staging.standardizedFileURL.path
                    guard dest.standardizedFileURL.path.hasPrefix(canonicalStaging + "/") else {
                        throw NSError(domain: "bays.google", code: 16,
                                      userInfo: [NSLocalizedDescriptionKey: "Restore dibatalkan: path keluar staging (\(path))"])
                    }
                    try fm.createDirectory(at: dest.deletingLastPathComponent(),
                                           withIntermediateDirectories: true)
                    try finalData.write(to: dest, options: .atomic)
                    manifest[path] = Int64(finalData.count)
                }
            } catch {
                try? fm.removeItem(at: staging)
                try? fm.removeItem(at: restoreJournalURL)
                throw error
            }
            // Verifikasi staging utuh sebelum swap menyentuh data lokal.
            guard manifestMatches(root: staging, manifest: manifest) else {
                try? fm.removeItem(at: staging)
                try? fm.removeItem(at: restoreJournalURL)
                throw NSError(domain: "bays.google", code: 17,
                              userInfo: [NSLocalizedDescriptionKey: "Restore dibatalkan: verifikasi staging gagal"])
            }
            writeJournal(phase: "swapping", manifest: manifest)
            let rollback = restoreRollbackDir
            try? fm.removeItem(at: rollback)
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
                writeJournal(phase: "swapped_unverified", manifest: manifest)
                guard manifestMatches(root: root, manifest: manifest) else {
                    try? fm.removeItem(at: root)
                    if fm.fileExists(atPath: rollback.path) {
                        try? fm.moveItem(at: rollback, to: root)
                    }
                    throw NSError(domain: "bays.google", code: 18,
                                  userInfo: [NSLocalizedDescriptionKey: "Restore gagal verifikasi, data lokal dipulihkan dari rollback"])
                }
                writeJournal(phase: "committed", manifest: manifest)
                try? fm.removeItem(at: rollback)
                try? fm.removeItem(at: restoreJournalURL)
            } catch {
                try? fm.removeItem(at: staging)
                if !fm.fileExists(atPath: root.path) && fm.fileExists(atPath: rollback.path) {
                    try? fm.moveItem(at: rollback, to: root)
                }
                try? fm.removeItem(at: restoreJournalURL)
                throw error
            }
            store.settings = PersistenceStore.loadSettings()
            store.chats = PersistenceStore.loadChats()
            store.memoriesV3 = PersistenceStore.loadMemoriesV3()
            lastRestoreAt = Date()
            UserDefaults.standard.set(lastRestoreAt, forKey: "bays_google_last_restore")
            setStatus("Restore mirror \(accepted.count) file selesai dari Google Drive (\(skippedPolicy) dilewati keamanan, \(clearedFields) field teredaksi dikosongkan)")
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
