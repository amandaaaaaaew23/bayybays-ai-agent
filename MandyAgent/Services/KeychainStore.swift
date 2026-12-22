import Foundation
import Security
import UIKit

/// API key hanya disimpan di Keychain iOS, tidak pernah di file JSON / UserDefaults.
///
/// Ronde 19 (Carbon): accessibility AfterFirstUnlockThisDeviceOnly — background
/// job tetap bisa membaca sesudah first unlock pasca-reboot, tetapi secret
/// tidak ikut backup/migrasi keluar perangkat. save() update-in-place dulu
/// (gagal update tidak menghapus nilai lama), status OSStatus tidak ditelan,
/// loadStatus membedakan notFound vs terkunci sementara, account/secret
/// ber-cap, dan restore vault hanya account allowlist resmi.
enum KeychainStore {
    private static let service = "com.bayybays.mandyagent.apikeys"
    static let maxAccountBytes = 128
    static let maxSecretBytes = 16_384
    private static let migrationMarkerKey = "keychainThisDeviceOnlyMigratedV1"
    /// Account tetap resmi aplikasi (di luar profile-/connector-/pc-token-).
    static let fixedOfficialAccounts: [String] = [
        "google-refresh-token", "google-access-token", "google-client-id",
        "search-api-key", "bays-web3-local-vault-seed",
        "mcp-inbound-server-token-v2", "remote-test-pairing-code",
        "integration-layer-token",
    ]
    /// Yang boleh dipulihkan dari vault backup: persis yang diekspor
    /// makeFullBackupBundle/collectSecretsForEncryptedVault. Token Google,
    /// MCP, sentinel, dan pairing TIDAK pernah diekspor, jadi vault yang
    /// memuatnya pasti bukan vault sah dan wajib ditolak.
    private static let restoreFixedAccounts: Set<String> = [
        "search-api-key", "bays-web3-local-vault-seed",
    ]

    enum LoadStatus {
        case ok(String)
        case notFound
        case temporarilyUnavailable(OSStatus)

        /// Ronde 27: nilai hanya bila terbaca; notFound/terkunci = nil.
        /// Pemanggil runtime biasa: `loadStatus(account: x).value ?? ""`
        /// (fail-closed untuk turn itu, tanpa mutasi kredensial).
        var value: String? {
            if case .ok(let v) = self { return v }
            return nil
        }

        /// True bila item mungkin ada tetapi belum bisa dibaca (mis.
        /// sebelum first unlock). Pemanggil destruktif/ensure/editor
        /// DILARANG generate/rotate/menimpa/menghapus pada keadaan ini.
        var isTemporarilyUnavailable: Bool {
            if case .temporarilyUnavailable = self { return true }
            return false
        }
    }

    static func isValidAccount(_ account: String) -> Bool {
        !account.isEmpty && account.utf8.count <= maxAccountBytes
            && account.unicodeScalars.allSatisfy {
                ($0.value >= 48 && $0.value <= 57)          // 0-9
                    || ($0.value >= 65 && $0.value <= 90)   // A-Z
                    || ($0.value >= 97 && $0.value <= 122)  // a-z
                    || $0.value == 46 || $0.value == 95     // . _
                    || $0.value == 58 || $0.value == 45     // : -
            }
    }

    static func isRestoreAllowedAccount(_ account: String) -> Bool {
        guard isValidAccount(account) else { return false }
        if restoreFixedAccounts.contains(account) { return true }
        for prefix in ["profile-", "connector-", "pc-token-"]
        where account.hasPrefix(prefix) {
            return UUID(uuidString: String(account.dropFirst(prefix.count))) != nil
        }
        return false
    }

    private static func baseQuery(account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    /// Simpan secret. Nilai kosong = hapus. Mengembalikan false bila gagal
    /// (account/secret tidak sah atau OSStatus bukan sukses); nilai lama
    /// tidak dihapus sebelum nilai baru terbukti tersimpan.
    /// RONDE39_KEYCHAIN_BOOL: TANPA @discardableResult — compiler memaksa
    /// tiap pemanggil menangani kegagalan; klaim sukses palsu dilarang.
    /// Pengabaian sengaja wajib `_ =` + komentar alasan di titik panggil.
    static func save(_ value: String, account: String) -> Bool {
        guard isValidAccount(account), value.utf8.count <= maxSecretBytes else {
            NSLog("KeychainStore.save ditolak: account/secret tidak sah")
            return false
        }
        let query = baseQuery(account: account)
        if value.isEmpty {
            let status = SecItemDelete(query as CFDictionary)
            return status == errSecSuccess || status == errSecItemNotFound
        }
        let attributes: [String: Any] = [
            kSecValueData as String: Data(value.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        var status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var add = query
            for (k, v) in attributes { add[k] = v }
            status = SecItemAdd(add as CFDictionary, nil)
        }
        if status != errSecSuccess {
            NSLog("KeychainStore.save gagal OSStatus=%d", status)
            return false
        }
        return true
    }

    static func loadStatus(account: String) -> LoadStatus {
        guard isValidAccount(account) else { return .notFound }
        var query = baseQuery(account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        switch status {
        case errSecSuccess:
            guard let data = item as? Data else { return .notFound }
            return .ok(String(decoding: data, as: UTF8.self))
        case errSecItemNotFound:
            return .notFound
        default:
            // Termasuk errSecInteractionNotAllowed sebelum first unlock:
            // BUKAN berarti token hilang; pemanggil tidak boleh logout.
            return .temporarilyUnavailable(status)
        }
    }

    /// RONDE39_KEYCHAIN_BOOL: hasil hapus dilaporkan. Sukses = terhapus
    /// atau memang tidak ada; account tidak sah / OSStatus lain = false
    /// (secret mungkin masih ada, pemanggil tidak boleh klaim terhapus).
    static func delete(account: String) -> Bool {
        guard isValidAccount(account) else { return false }
        let status = SecItemDelete(baseQuery(account: account) as CFDictionary)
        if status != errSecSuccess && status != errSecItemNotFound {
            NSLog("KeychainStore.delete gagal OSStatus=%d", status)
            return false
        }
        return true
    }

    /// Migrasi satu-kali item lama AfterFirstUnlock ->
    /// AfterFirstUnlockThisDeviceOnly untuk account resmi. Ditunda (tanpa
    /// menghapus apa pun) sampai protected data tersedia; penanda hanya
    /// diset setelah semua item yang ada berhasil di-update. Account
    /// sentinel.<nama> tidak bisa dienumerasi; itemnya termigrasi otomatis
    /// pada save() berikutnya (update-in-place menyetel accessibility baru).
    static func migrateToThisDeviceOnly(dynamicAccounts: [String]) {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: migrationMarkerKey) else { return }
        guard UIApplication.shared.isProtectedDataAvailable else { return }
        var allOK = true
        for account in fixedOfficialAccounts + dynamicAccounts
        where isValidAccount(account) {
            let status = SecItemUpdate(
                baseQuery(account: account) as CFDictionary,
                [kSecAttrAccessible as String:
                    kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly] as CFDictionary)
            if status != errSecSuccess && status != errSecItemNotFound {
                NSLog("KeychainStore.migrasi gagal OSStatus=%d", status)
                allOK = false
            }
        }
        if allOK { defaults.set(true, forKey: migrationMarkerKey) }
    }
}
