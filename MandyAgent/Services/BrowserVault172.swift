import Foundation

// Ronde172 — Browser Vault: kredensial situs di Keychain iOS.
// Password TIDAK pernah masuk prompt/model/log/trace/memory:
// user menyimpannya sekali lewat UI aman, agent hanya memicu
// autofill native sesudah persetujuan user. Nilai kredensial
// hanya dibaca di lapisan native saat pengisian form dan
// tidak pernah dikembalikan sebagai hasil tool.

struct BrowserCredential172: Codable, Equatable {
    var domain: String
    var username: String
    var password: String
    /// Aturan persetujuan tersimpan yang eksplisit dibuat user
    /// di UI vault: true = login domain ini boleh autofill
    /// tanpa sheet persetujuan per login.
    var autoApprove: Bool = false
}

struct BrowserCredentialSummary172: Identifiable, Equatable {
    var id: String { domain }
    var domain: String
    var maskedUsername: String
    var autoApprove: Bool
}

enum BrowserVault172 {
    private static let indexAccount = "browser-vault-index"
    private static func account(for domain: String) -> String {
        "browser-vault-" + domain
    }

    // MARK: - Validasi domain (anti phishing)

    /// Normalisasi domain persis: lowercase, tanpa skema/path/
    /// port/userinfo. Subdomain TIDAK disamakan dengan domain
    /// induk — kredensial github.com tidak berlaku di
    /// login.github.com kecuali user menyimpannya sendiri.
    static func normalizeDomain(_ raw: String) -> String? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        if s.contains("://") {
            guard let url = URL(string: s), let host = url.host
            else { return nil }
            s = host.lowercased()
        }
        s = s.split(separator: "/").first.map(String.init) ?? s
        s = s.split(separator: ":").first.map(String.init) ?? s
        while s.hasSuffix(".") { s.removeLast() }
        guard isValidDomain(s) else { return nil }
        return s
    }

    static func isValidDomain(_ domain: String) -> Bool {
        guard domain.count >= 4, domain.count <= 110,
              domain.contains("."),
              !domain.hasPrefix("."), !domain.hasPrefix("-"),
              !domain.contains(".."), !domain.contains("@"),
              !domain.contains("_"), !domain.contains(" ")
        else { return false }
        let labels = domain.split(separator: ".")
        guard labels.count >= 2,
              let tld = labels.last, tld.count >= 2,
              tld.allSatisfy({ $0.isLetter })
        else { return false }
        return labels.allSatisfy { label in
            !label.isEmpty && label.count <= 63
                && !label.hasPrefix("-") && !label.hasSuffix("-")
                && label.allSatisfy {
                    $0.isLetter || $0.isNumber || $0 == "-"
                }
        }
    }

    /// Host halaman harus PERSIS domain tersimpan.
    static func hostMatches(host: String?, domain: String) -> Bool {
        guard let host else { return false }
        return normalizeDomain(host) == domain
    }

    static func maskedUsername(_ username: String) -> String {
        let u = username.trimmingCharacters(in: .whitespaces)
        guard u.count > 2 else { return "***" }
        if let at = u.firstIndex(of: "@") {
            let local = String(u[..<at])
            let rest = String(u[at...])
            let head = local.prefix(1)
            return "\(head)***\(rest)"
        }
        return "\(u.prefix(1))***\(u.suffix(1))"
    }

    // MARK: - Keputusan persetujuan

    enum ApprovalDecision172: Equatable {
        case noCredential
        case autoApproved
        case needsUserApproval
    }

    static func approvalDecision(
        credential: BrowserCredential172?
    ) -> ApprovalDecision172 {
        guard let credential else { return .noCredential }
        return credential.autoApprove
            ? .autoApproved : .needsUserApproval
    }

    // MARK: - Penyimpanan Keychain

    private static func loadIndex() -> [String] {
        guard let raw = KeychainStore.loadStatus(
            account: indexAccount).value,
              let data = raw.data(using: .utf8),
              let list = try? JSONDecoder().decode(
                [String].self, from: data)
        else { return [] }
        return list
    }

    private static func saveIndex(_ domains: [String]) -> Bool {
        guard let data = try? JSONEncoder().encode(domains),
              let raw = String(data: data, encoding: .utf8)
        else { return false }
        return KeychainStore.save(raw, account: indexAccount)
    }

    static func summaries() -> [BrowserCredentialSummary172] {
        loadIndex().compactMap { domain in
            guard let cred = credential(forDomain: domain)
            else { return nil }
            return BrowserCredentialSummary172(
                domain: cred.domain,
                maskedUsername: maskedUsername(cred.username),
                autoApprove: cred.autoApprove)
        }
        .sorted { $0.domain < $1.domain }
    }

    static func credential(
        forDomain rawDomain: String
    ) -> BrowserCredential172? {
        guard let domain = normalizeDomain(rawDomain),
              let raw = KeychainStore.loadStatus(
                account: account(for: domain)).value,
              let data = raw.data(using: .utf8),
              let cred = try? JSONDecoder().decode(
                BrowserCredential172.self, from: data),
              cred.domain == domain
        else { return nil }
        return cred
    }

    /// Simpan/perbarui. Password kosong saat edit = pertahankan
    /// password lama (UI tidak pernah menampilkan plaintext).
    @discardableResult
    static func save(domain rawDomain: String, username: String,
                     password: String, autoApprove: Bool) -> Bool {
        guard let domain = normalizeDomain(rawDomain) else {
            return false
        }
        let user = username.trimmingCharacters(in: .whitespaces)
        guard !user.isEmpty, user.count <= 254 else { return false }
        var pass = password
        if pass.isEmpty {
            guard let existing = credential(forDomain: domain)
            else { return false }
            pass = existing.password
        }
        guard !pass.isEmpty, pass.count <= 512 else { return false }
        let cred = BrowserCredential172(
            domain: domain, username: user, password: pass,
            autoApprove: autoApprove)
        guard let data = try? JSONEncoder().encode(cred),
              let raw = String(data: data, encoding: .utf8),
              KeychainStore.save(raw, account: account(for: domain))
        else { return false }
        var index = loadIndex()
        if !index.contains(domain) {
            index.append(domain)
            if !saveIndex(index) {
                // Rollback: jangan tinggalkan kredensial yatim.
                _ = KeychainStore.save(
                    "", account: account(for: domain))
                return false
            }
        }
        return true
    }

    /// Hapus benar-benar dari Keychain + indeks.
    @discardableResult
    static func delete(domain rawDomain: String) -> Bool {
        guard let domain = normalizeDomain(rawDomain)
        else { return false }
        let removed = KeychainStore.save(
            "", account: account(for: domain))
        var index = loadIndex()
        index.removeAll { $0 == domain }
        return removed && saveIndex(index)
    }
}
