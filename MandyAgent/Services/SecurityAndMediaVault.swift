import Foundation
import UIKit
import ImageIO
import CryptoKit
import Security
import os

// MARK: - 1. Logger Privat Aman (Nol print() di Release, OSLogPrivacy.private)

enum AppLogger {
    private static let coreLogger = Logger(subsystem: "com.bayybays.mandyagent", category: "core")
    private static let securityLogger = Logger(subsystem: "com.bayybays.mandyagent", category: "security")

    static func info(_ message: String, enabled: Bool = true) {
        guard enabled else { return }
        coreLogger.info("\(message, privacy: .private)")
    }

    static func security(_ message: String) {
        securityLogger.notice("\(message, privacy: .private)")
    }

    static func error(_ message: String) {
        coreLogger.error("\(message, privacy: .private)")
    }
}

// MARK: - 2. Downsampler ImageIO & LRU Disk Cache Screenshot (Anti-OOM)

enum MediaVaultHelper {
    static var screenshotCacheDir: URL {
        let dir = PersistenceStore.agentWorkspace.appendingPathComponent("screenshots", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Downsample gambar langsung dari Data mentah memakai ImageIO tanpa decode 48MP penuh ke RAM, lalu simpan ke Media/<sha256>.jpg.
    nonisolated static func downsampleAndStoreAttachment(
        rawData: Data,
        maxPixelDimension: Int = 1568,
        compressionQuality: CGFloat = 0.75
    ) -> (fileName: String, width: Int, height: Int)? {
        let sourceOpts: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithData(rawData as CFData, sourceOpts as CFDictionary) else {
            return nil
        }
        let thumbOpts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(maxPixelDimension, 320),
        ]
        guard let cgImg = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOpts as CFDictionary) else {
            return nil
        }
        let uiImg = UIImage(cgImage: cgImg)
        guard let jpegData = uiImg.jpegData(compressionQuality: compressionQuality) else {
            return nil
        }
        return PersistenceStore.saveChatAttachmentImage(jpegData)
    }

    /// Simpan screenshot PC/Browser ke cache disk berbatas LRU (maks 15 file) dengan jaminan lebar <= 1280px JPEG q=75.
    nonisolated static func storeLRUScreenshot(rawData: Data, prefix: String, maxFiles: Int = 15) -> (aliasName: String, relativePath: String, kbSize: Int)? {
        let finalJPEG: Data
        if rawData.count > 300 * 1024,
           let src = CGImageSourceCreateWithData(rawData as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
           let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, [
               kCGImageSourceCreateThumbnailFromImageAlways: true,
               kCGImageSourceCreateThumbnailWithTransform: true,
               kCGImageSourceThumbnailMaxPixelSize: 1280,
           ] as CFDictionary),
           let compressed = UIImage(cgImage: cg).jpegData(compressionQuality: 0.75) {
            finalJPEG = compressed
        } else {
            finalJPEG = rawData
        }

        let stamp = Int(Date().timeIntervalSince1970)
        let safePrefix = prefix.replacingOccurrences(of: "[^a-zA-Z0-9_-]", with: "_", options: .regularExpression)
        let fileName = "\(safePrefix)_\(stamp).jpg"
        let dir = screenshotCacheDir
        let fileURL = dir.appendingPathComponent(fileName)
        PersistenceStore.writeProtectedAtomic(finalJPEG, to: fileURL)

        let aliasName = safePrefix.hasPrefix("pc") ? "pc_screenshot.jpg" : "browser_snapshot.jpg"
        let aliasURL = PersistenceStore.agentWorkspace.appendingPathComponent(aliasName)
        PersistenceStore.writeProtectedAtomic(finalJPEG, to: aliasURL)

        // Enumerasi ber-cap: yang dihapus hanya file yang terbukti lebih
        // tua dari maxFiles file lain yang terlihat, jadi daftar parsial
        // tetap aman (tidak menghapus yang seharusnya dipertahankan).
        if let (files, _) = try? CappedEnumeration.shallowList(at: dir, maxItems: 5000),
           files.count > maxFiles {
            let sorted = files.sorted {
                let d1 = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let d2 = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return d1 > d2
            }
            for old in sorted.dropFirst(maxFiles) {
                try? FileManager.default.removeItem(at: old)
            }
        }

        return (aliasName, "screenshots/\(fileName)", max(finalJPEG.count / 1024, 1))
    }
}

// MARK: - 3. Ekspor/Impor Keychain Vault (Hanya untuk Backup Terenkripsi AES-256-GCM PBKDF2)

/// Alias nama file agar pemanggil di AppStore
/// (`SecurityAndMediaVault.collectSecretsForEncryptedVault`) terhubung.
typealias SecurityAndMediaVault = KeychainVaultHelper

enum KeychainVaultHelper {
    /// Ronde 28 (C1): return tuple berlabel agar pemanggil (AppStore)
    /// bisa fail-closed: `lockedCount > 0` = vault TIDAK lengkap dan
    /// backup wajib throw, bukan diam-diam parsial. `.notFound` sah
    /// diabaikan (secret memang tidak ada); `.temporarilyUnavailable`
    /// dan error Keychain lain dihitung terkunci.
    static func collectSecretsForEncryptedVault(settings: AppSettings)
        -> (vault: [String: String], lockedCount: Int) {
        var vault: [String: String] = [:]
        var lockedCount = 0
        var seenAccounts = Set<String>()
        func collect(_ account: String) {
            guard seenAccounts.insert(account).inserted else { return }
            switch KeychainStore.loadStatus(account: account) {
            case .ok(let v):
                if !v.isEmpty { vault[account] = v }
            case .notFound:
                break
            case .temporarilyUnavailable:
                lockedCount += 1
            }
        }
        for p in settings.profiles { collect(p.keychainAccount) }
        for c in settings.connectors { collect(c.keychainAccount) }
        for pc in settings.pcProfiles { collect(pc.keychainAccount) }
        for extraAccount in ["search-api-key", "bays-web3-local-vault-seed"] {
            collect(extraAccount)
        }
        if lockedCount > 0 {
            NSLog("KeychainVaultHelper: %d secret terkunci sementara, vault tidak lengkap", lockedCount)
        }
        return (vault: vault, lockedCount: lockedCount)
    }

    @discardableResult
    static func restoreSecretsFromVault(_ map: [String: String]) -> Int {
        var restored = 0
        // Ronde 19: allowlist account ekspor sah saja (lihat KeychainStore).
        for (account, secret) in map
        where KeychainStore.isRestoreAllowedAccount(account) && !secret.isEmpty {
            if KeychainStore.save(secret, account: account) {
                restored += 1
            }
        }
        return restored
    }
}

// MARK: - 4. Policy Engine Deterministik untuk Tool PC / VM (Anti Prompt-Injection RCE)

enum PCCommandPolicyGate {
    struct PolicyAssessment {
        let allowed: Bool
        let blockReason: String?
        let riskWarnings: [String]
    }

    private static let fatalDestructivePatterns: [(regex: String, reason: String)] = [
        (#"(?:^|[;&|]\s*)(?:sudo\s+)?rm\s+-[a-zA-Z]*r[a-zA-Z]*f?[a-zA-Z]*\s+(?:/|/\*|~|\$HOME|\.\.)(?:\s|$|[;&|])"#, "Penghapusan rekursif root atau home utama diblokir keras oleh Policy Gate."),
        (#"\bmkfs(?:\.[a-z0-9]+)?\b"#, "Perintah format filesystem (mkfs) diblokir dari eksekusi agent."),
        (#"\bdd\s+.*of=/dev/(?:sd|nvme|vd|mmcblk|disk)"#, "Penulisan blok mentah ke device disk diblokir dari eksekusi agent."),
        (#":\(\)\s*\{\s*:\s*\|\s*:\s*&\s*\}\s*;?\s*:"#, "Pola fork-bomb terdeteksi dan diblokir."),
        (#"bays-daemon/config\.json"#, "Akses ke file konfigurasi token rahasia bays-daemon diblokir dari agent."),
        (#"(?:\.ssh/id_[a-z0-9_]+|\.ssh/authorized_keys|/etc/shadow)"#, "Akses langsung ke private key SSH atau /etc/shadow oleh agent diblokir."),
    ]

    private static let highRiskIndicators: [(regex: String, warning: String)] = [
        (#"\bsudo\b"#, "Menggunakan hak akses root (sudo)."),
        (#"(?:curl|wget)\b[^|]*\|\s*(?:sudo\s+)?(?:ba)?sh\b"#, "Mengunduh & langsung mengeksekusi skrip jarak jauh (curl | sh)."),
        (#"\brm\s+-[a-zA-Z]*[rf]"#, "Menghapus file/folder secara paksa (rm -r/-f)."),
        (#"[;&|`$()]"#, "Mengandung chaining atau substitusi sub-shell (; && | $() backtick)."),
        (#"\b(?:systemctl|reboot|shutdown|poweroff|ufw|iptables)\b"#, "Mengubah layanan sistem, firewall, atau daya host."),
    ]

    /// Ronde 29 (C8): normalisasi salinan perintah sebelum regex —
    /// buka kutip pembungkus, ~/$HOME/${HOME}/"/Users/<u>"/"/home/<u>"
    /// menjadi <HOME>, // menjadi /, selesaikan /./ dan /../.
    /// Perintah asli tidak diubah; hanya salinan ini yang dinilai,
    /// jadi `cat "~/.ssh/id_rsa"`, `rm -rf $HOME/../..`-style dan
    /// `/Users/bayu//.aws/./credentials` tidak lolos dari pola.
    static func canonicalizePCExecCommand(_ raw: String) -> String {
        var cmd = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // Buka kutip pembungkus keseluruhan (berulang, maks 3 lapis).
        for _ in 0..<3 {
            if cmd.count >= 2,
               (cmd.hasPrefix("\"") && cmd.hasSuffix("\""))
                || (cmd.hasPrefix("'") && cmd.hasSuffix("'")) {
                cmd = String(cmd.dropFirst().dropLast())
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            } else { break }
        }
        // Kutip pembungkus token dibuka (isi tetap): "~/.ssh" -> ~/.ssh.
        cmd = cmd.replacingOccurrences(of: "\"", with: "")
            .replacingOccurrences(of: "'", with: "")
        cmd = cmd.replacingOccurrences(of: "${HOME}", with: "<HOME>")
            .replacingOccurrences(of: "$HOME", with: "<HOME>")
        cmd = cmd.replacingOccurrences(
            of: #"/(?:Users|home)/[^/\s;|&()<>`]+"#,
            with: "<HOME>", options: .regularExpression)
        cmd = cmd.replacingOccurrences(
            of: #"(^|[\s=:(])~(?=/|\s|$|[;&|)`])"#,
            with: "$1<HOME>", options: .regularExpression)
        while cmd.contains("//") {
            cmd = cmd.replacingOccurrences(of: "//", with: "/")
        }
        // Selesaikan /./ dan /../ per segmen path (iteratif).
        for _ in 0..<16 {
            let before = cmd
            cmd = cmd.replacingOccurrences(of: "/./", with: "/")
            cmd = cmd.replacingOccurrences(
                of: #"/[^/\s;|&()<>`]+/\.\.(?=/|\s|$|[;&|)`])"#,
                with: "", options: .regularExpression)
            if cmd.hasSuffix("/.") { cmd = String(cmd.dropLast(2)) }
            if cmd == before { break }
        }
        return cmd
    }

    /// Target sensitif pada perintah terkanonik: direktori kredensial
    /// di <HOME> dan rm rekursif / atau <HOME> (termasuk di dalam
    /// $(...)/backtick) = hard-block PC_EXEC_FORBIDDEN_TARGET,
    /// bukan sekadar warning.
    static func pcExecForbiddenTarget(inCanonical cmd: String) -> Bool {
        let sensitive = #"<HOME>/\.(?:ssh|aws|gnupg|kube|docker|azure)(?:/|\s|$|[;&|)`])|<HOME>/\.config/(?:bays-daemon|gcloud)(?:/|\s|$|[;&|)`])|/etc/(?:shadow|sudoers)(?:\s|$|[;&|)`])"#
        if cmd.range(of: sensitive, options: [.regularExpression, .caseInsensitive]) != nil {
            return true
        }
        // Pindai token: rm rekursif dengan target / atau <HOME>.
        let separators = CharacterSet(charactersIn: " \t\n;&|")
        let tokens = cmd.components(separatedBy: separators)
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "()`$")) }
            .filter { !$0.isEmpty }
        var idx = 0
        while idx < tokens.count {
            let base = (tokens[idx] as NSString).lastPathComponent.lowercased()
            if base == "rm" {
                var recursive = false
                var j = idx + 1
                while j < tokens.count {
                    let tok = tokens[j]
                    if tok == "--recursive" { recursive = true }
                    else if tok.hasPrefix("-"), tok.count > 1,
                            tok.dropFirst().contains(where: { $0 == "r" || $0 == "R" }) {
                        recursive = true
                    } else if ["/", "/*", "<HOME>", "<HOME>/", "<HOME>/*"].contains(tok),
                              recursive {
                        return true
                    }
                    j += 1
                }
            }
            idx += 1
        }
        return false
    }

    static func evaluateAgentCall(toolName: String, argumentsJSON: String) -> PolicyAssessment {
        guard case .success(let args) = LocalTools.parseArguments(argumentsJSON) else {
            return PolicyAssessment(allowed: false, blockReason: "Argumen JSON tidak valid.", riskWarnings: [])
        }

        if toolName == "pc_exec" || toolName == "vm_sandbox_exec" {
            let cmd = (args["command"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if cmd.isEmpty {
                return PolicyAssessment(allowed: false, blockReason: "Perintah kosong.", riskWarnings: [])
            }
            // Ronde 29 (C8): nilai salinan terkanonik, bukan mentah.
            let canonical = canonicalizePCExecCommand(cmd)
            if pcExecForbiddenTarget(inCanonical: canonical) {
                return PolicyAssessment(
                    allowed: false,
                    blockReason: "PC_EXEC_FORBIDDEN_TARGET: perintah menyentuh target sensitif (kredensial <HOME> atau rm rekursif / / <HOME>) dan diblokir keras oleh Policy Gate.",
                    riskWarnings: [])
            }
            for rule in fatalDestructivePatterns {
                if canonical.range(of: rule.regex, options: [.regularExpression, .caseInsensitive]) != nil {
                    return PolicyAssessment(allowed: false, blockReason: rule.reason, riskWarnings: [])
                }
            }
            var warnings: [String] = []
            for ind in highRiskIndicators {
                if canonical.range(of: ind.regex, options: [.regularExpression, .caseInsensitive]) != nil {
                    warnings.append(ind.warning)
                }
            }
            return PolicyAssessment(allowed: true, blockReason: nil, riskWarnings: warnings)
        }

        if toolName == "pc_file" {
            let op = (args["op"] as? String ?? "").lowercased()
            let path = (args["path"] as? String ?? "")
            let lowerPath = canonicalizePCExecCommand(path).lowercased()
            if lowerPath.contains("bays-daemon/config.json")
                || lowerPath.contains("<home>/.ssh")
                || lowerPath.contains("<home>/.aws")
                || lowerPath.contains("<home>/.gnupg")
                || lowerPath.contains("<home>/.kube")
                || lowerPath.contains(".ssh/id_")
                || lowerPath.contains(".ssh/authorized_keys")
                || lowerPath == "/etc/shadow" {
                return PolicyAssessment(
                    allowed: false,
                    blockReason: "Path sensitif '\(path)' dilindungi oleh Policy Gate dan tidak boleh disentuh agent.",
                    riskWarnings: []
                )
            }
            var warnings: [String] = []
            if op == "delete" {
                warnings.append("Menghapus file/direktori di PC Ubuntu (\(path)).")
            } else if op == "write" {
                warnings.append("Menulis/menimpa file di PC Ubuntu (\(path)).")
            }
            return PolicyAssessment(allowed: true, blockReason: nil, riskWarnings: warnings)
        }

        if toolName == "vm_action" {
            let act = (args["action"] as? String ?? "").lowercased()
            let vmName = args["name"] as? String ?? ""
            var warnings: [String] = []
            if act == "delete" || act == "stop" {
                warnings.append("Aksi '\(act)' pada instance VM/Container '\(vmName)'.")
            }
            return PolicyAssessment(allowed: true, blockReason: nil, riskWarnings: warnings)
        }

        return PolicyAssessment(allowed: true, blockReason: nil, riskWarnings: [])
    }
}

// MARK: - 5. Pelacak Umur Sertifikat Sideload 7 Hari AltStore / SideStore (Peringatan H-2)

enum SideloadExpiryTracker {
    private static let lastExecMtimeKey = "bays_sideload_last_exec_mtime"

    /// Sinkronkan tanggal modifikasi binary executable (otomatis terbarui setiap resign/install via AltStore).
    static func syncedRefreshDate(storedDate: Date?) -> Date {
        var execDate: Date? = nil
        if let execURL = Bundle.main.executableURL,
           let attrs = try? FileManager.default.attributesOfItem(atPath: execURL.path),
           let modDate = attrs[.modificationDate] as? Date {
            execDate = modDate
        }
        let defaults = UserDefaults.standard
        if let execDate {
            let prevMtime = defaults.double(forKey: lastExecMtimeKey)
            let curMtime = execDate.timeIntervalSince1970
            if abs(curMtime - prevMtime) > 60 {
                defaults.set(curMtime, forKey: lastExecMtimeKey)
                if let storedDate, execDate > storedDate {
                    return execDate
                }
            }
        }
        return storedDate ?? execDate ?? Date()
    }

    static func daysRemaining(from refreshedAt: Date) -> Int {
        let elapsedDays = Int(floor(max(Date().timeIntervalSince(refreshedAt), 0) / 86_400.0))
        return max(7 - elapsedDays, 0)
    }

    static func isHMinus2OrLess(refreshedAt: Date) -> Bool {
        daysRemaining(from: refreshedAt) <= 2
    }
}
